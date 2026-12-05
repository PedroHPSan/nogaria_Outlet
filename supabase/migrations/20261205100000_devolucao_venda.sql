-- Estorno de venda (devolução): só a Bárbara devolve a venda e o item volta para PRONTO, disponível para vender de novo.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).
--
-- Regras (decididas com Pedro em 2026-12-05):
--  · Só quem tem gestores_venda.pode_estornar (hoje só a Bárbara) devolve venda. Valentina NÃO. Exige JWT de usuário
--    (service_role/cron/migration não passam); o autor vem do JWT, nunca de parâmetro.
--  · Os pagamentos são estornados ANTES, à mão, pela Bárbara (pagamento_estornar). A devolução recusa sacola com
--    pagamento ativo — não estorna dinheiro sozinha.
--  · Devolução COMPLETA: sacola/orçamento inteiro (todos os itens vendidos dele) ou item avulso (venda sem sacola).
--    Item de sacola não é devolvido sozinho (o saldo/total da sacola não ficaria coerente).
--  · O item volta sempre para PRONTO e fica disponível para vender de novo. Canais: o catálogo do WhatsApp repõe
--    sozinho (listing_state segue 'publicado' e o feed lê a disponibilidade ao vivo; esta migration ainda enfileira
--    catalogo.repor, como a liberação de reserva faz). Amazon (pausada, quantidade 0) e Instagram (comentário "VENDIDO"
--    não se desfaz) NÃO são republicados: a RPC devolve a lista de canais para a tela avisar.
--  · Depende de 20261102120000 (enfileirar_job, listing_state) e 20261102170000 (item_disponivel).
--  · Trilha: vendas_devolucoes guarda o snapshot da venda (só inserção), mais o evento do item. A reserva CONFIRMADA fica.
--  · reabrir_estoque (qualquer logado) deixa de ser chamável pela API; a única porta é venda_devolver_*.

-- 1) Permissão como dado ----------------------------------------------------------------------------------------------
alter table public.gestores_venda add column if not exists pode_estornar boolean not null default false;
update public.gestores_venda set pode_estornar = true where email = 'barbaranogueira@nogaria.com.br';

-- true = JWT de usuário logado cujo e-mail tem pode_estornar. Sem JWT de usuário (service_role, cron, migration) = false.
create or replace function public.pode_estornar_venda() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') = 'authenticated'
     and exists (select 1 from gestores_venda g
                  where g.pode_estornar
                    and g.email = lower(coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email', '')))
$$;
revoke all on function public.pode_estornar_venda() from public, anon, service_role;
grant execute on function public.pode_estornar_venda() to authenticated;

-- 2) Status DEVOLVIDO na sacola/orçamento -------------------------------------------------------------------------------
alter table public.orcamentos drop constraint if exists orcamentos_status_check;
alter table public.orcamentos add constraint orcamentos_status_check
  check (status in ('RASCUNHO','ENVIADO','RESERVADO','ABERTA','VENDIDO','ENTREGUE','CANCELADO','EXPIRADO','DEVOLVIDO'));

-- Guarda: só as RPCs de devolução (SECURITY DEFINER) entram em / saem de DEVOLVIDO. Escrita direta pela API
-- (papéis authenticated/anon) é recusada; service_role, migrations e as RPCs (donas da função) passam.
create or replace function public.orcamentos_guarda_devolvido() returns trigger
language plpgsql as $$
begin
  if current_user not in ('authenticated', 'anon') then return new; end if;
  if (tg_op = 'INSERT' and new.status = 'DEVOLVIDO')
     or (tg_op = 'UPDATE' and new.status is distinct from old.status and 'DEVOLVIDO' in (new.status, old.status)) then
    raise exception 'DEVOLVIDO só pela RPC venda_devolver_sacola (estorno de venda, só a Bárbara).' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists trg_orcamentos_guarda_devolvido on public.orcamentos;
create trigger trg_orcamentos_guarda_devolvido before insert or update of status on public.orcamentos
  for each row execute function public.orcamentos_guarda_devolvido();

-- 3) Registro das devoluções (só inserção; leitura para logados; escrita só pelas RPCs) ------------------------------------
create table if not exists public.vendas_devolucoes (
  id                 uuid primary key default gen_random_uuid(),
  sku                text not null references public.itens(sku),
  orcamento_id       uuid references public.orcamentos(id),
  orcamento_codigo   text,
  status_anterior    text not null,
  motivo             text not null check (length(trim(motivo)) >= 3),
  recebido_fisicamente boolean not null default false,
  venda              jsonb not null,                      -- snapshot: valor, canal, comprador, pedido, taxa, frete, datas
  devolvido_por      text not null,
  devolvido_em       timestamptz not null default now()
);
create index if not exists idx_vendas_devolucoes_sku on public.vendas_devolucoes (sku, devolvido_em desc);
create index if not exists idx_vendas_devolucoes_orc on public.vendas_devolucoes (orcamento_id);
alter table public.vendas_devolucoes enable row level security;
drop policy if exists vendas_devolucoes_ler on public.vendas_devolucoes;
create policy vendas_devolucoes_ler on public.vendas_devolucoes for select to authenticated using (true);
revoke all on public.vendas_devolucoes from anon;
revoke insert, update, delete on public.vendas_devolucoes from authenticated;

-- 4) Campanha: a venda devolvida deixa de contar no resultado, e uma nova venda do mesmo SKU volta a ser registrada ------
alter table public.campanha_vendas add column if not exists devolvido_em timestamptz;

create or replace function public.campanha_vendas_registrar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'VENDIDO' and old.status is distinct from 'VENDIDO' then
    begin
      insert into campanha_vendas (campanha_id, sku, origem_ref, canal, preco_cheio, preco_promo, valor_vendido, entrou_em, decisao, decidido_por)
      select (x->>'campanha_id')::uuid, x->>'sku', new.codigo, 'whatsapp', (x->>'preco_cheio')::numeric,
             coalesce((x->>'preco_promo')::numeric, (x->>'preco')::numeric), i.valor_vendido, (x->>'entrou_em')::timestamptz,
             coalesce(x->>'campanha_decisao', case when k.fim_em > now() and k.status = 'PUBLICADA' then 'no_prazo' else 'sem_decisao' end),
             x->>'decidido_por'
        from jsonb_array_elements(new.itens) x
        join itens i on i.sku = x->>'sku'
        join campanhas k on k.id = (x->>'campanha_id')::uuid
       where x->>'campanha_id' is not null
      on conflict (campanha_id, sku) do update
        set origem_ref = excluded.origem_ref, canal = excluded.canal, preco_cheio = excluded.preco_cheio,
            preco_promo = excluded.preco_promo, valor_vendido = excluded.valor_vendido, entrou_em = excluded.entrou_em,
            fechado_em = now(), decisao = excluded.decisao, decidido_por = excluded.decidido_por, devolvido_em = null
        where campanha_vendas.devolvido_em is not null;   -- só reaproveita a linha de uma venda já devolvida
    exception when others then
      raise warning 'campanha_vendas_registrar: % (sacola %)', sqlerrm, new.codigo;
    end;
  end if;
  return new;
end $$;

create or replace function public.campanha_resultado(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c campanhas; v jsonb; v_total int; v_aberta jsonb; v_vendas jsonb; v_fora jsonb; v_naovend int;
begin
  select * into c from campanhas where id = p_id;
  if not found then return null; end if;

  select count(distinct sku) into v_total from campanha_itens where campanha_id = p_id and desconto_pct > 0;

  select coalesce(jsonb_object_agg(d.decisao, jsonb_build_object('itens', d.n, 'receita', d.receita, 'desconto', d.desconto)), '{}'::jsonb)
    into v
    from (select decisao, count(*) n, coalesce(sum(valor_vendido), 0) receita,
                 coalesce(sum(preco_cheio - valor_vendido) filter (where valor_vendido is not null and preco_cheio is not null), 0) desconto
            from campanha_vendas where campanha_id = p_id and devolvido_em is null group by decisao) d;

  select jsonb_build_object('sacolas', count(distinct o.id), 'itens', count(*),
           'valor', coalesce(sum((x->>'preco')::numeric), 0),
           'desconto_comprometido', coalesce(sum((x->>'preco_cheio')::numeric - (x->>'preco')::numeric)
                                              filter (where (x->>'preco_cheio') is not null), 0))
    into v_aberta
    from orcamentos o cross join lateral jsonb_array_elements(o.itens) x
   where o.status in ('ABERTA', 'RESERVADO', 'ENVIADO') and x->>'campanha_id' = p_id::text and not (x ? 'campanha_decisao');

  select count(distinct ci.sku) into v_naovend
    from campanha_itens ci join itens i on i.sku = ci.sku
   where ci.campanha_id = p_id and ci.desconto_pct > 0 and i.status not in ('VENDIDO', 'ENTREGUE', 'DESCARTE')
     and not exists (select 1 from orcamentos o cross join lateral jsonb_array_elements(o.itens) x
                      where o.status in ('ABERTA', 'RESERVADO', 'ENVIADO') and x->>'sku' = ci.sku);

  select jsonb_build_object('itens', count(*), 'receita', coalesce(sum(i.valor_vendido), 0))
    into v_fora
    from (select distinct sku from campanha_itens where campanha_id = p_id and desconto_pct > 0) ci
    join itens i on i.sku = ci.sku
   where i.vendido_em >= c.inicio_em and i.vendido_em < c.fim_em
     and not exists (select 1 from campanha_vendas cv where cv.sku = ci.sku and cv.campanha_id = p_id and cv.devolvido_em is null);

  select coalesce(jsonb_agg(jsonb_build_object('sku', cv.sku, 'produto', i.produto, 'decisao', cv.decisao, 'preco_cheio', cv.preco_cheio,
                   'preco_promo', cv.preco_promo, 'valor_vendido', cv.valor_vendido, 'fechado_em', cv.fechado_em, 'sacola', cv.origem_ref)
                   order by cv.fechado_em desc), '[]'::jsonb)
    into v_vendas
    from (select * from campanha_vendas where campanha_id = p_id and devolvido_em is null order by fechado_em desc limit 200) cv
    join itens i on i.sku = cv.sku;

  return jsonb_build_object('agora', now(), 'itens_na_campanha', v_total, 'por_decisao', v, 'sacolas_abertas', v_aberta,
                            'nao_vendidos', v_naovend, 'fora_da_sacola', v_fora, 'vendas', v_vendas);
end $$;
revoke all on function public.campanha_resultado(uuid) from public, anon;
grant execute on function public.campanha_resultado(uuid) to authenticated, service_role;

-- 5) Núcleo: devolve UM item (interno, sem grant). Quem chama já travou/validou permissão e sacola ---------------------------
create or replace function public.venda_devolver_sku_interno(
  p_sku text, p_orcamento_id uuid, p_orcamento_codigo text, p_motivo text, p_recebido boolean, p_ator text
) returns jsonb language plpgsql security definer set search_path = public as $$
declare i itens%rowtype; v_venda jsonb; v_canais jsonb; v_repor boolean := false;
begin
  perform pg_advisory_xact_lock(hashtext('item:' || p_sku));
  select * into i from itens where sku = p_sku;
  if not found then raise exception '%: item não encontrado.', p_sku using errcode = 'P0002'; end if;
  if i.status::text not in ('VENDIDO', 'ENTREGUE') then
    raise exception '%: só item VENDIDO/ENTREGUE pode ser devolvido (status: %).', p_sku, i.status using errcode = 'P0001'; end if;
  if i.status::text = 'ENTREGUE' and not coalesce(p_recebido, false) then
    raise exception '%: item já entregue — confirme que a peça voltou fisicamente para registrar a devolução.', p_sku using errcode = 'P0001'; end if;

  v_venda := jsonb_build_object('valor_vendido', i.valor_vendido, 'valor_vendido_eur', i.valor_vendido_eur,
    'cotacao_eur_brl', i.cotacao_eur_brl, 'canal_venda', i.canal_venda, 'canal_codigo', i.canal_codigo,
    'comprador', i.comprador, 'pedido_ref', i.pedido_ref, 'taxa_venda', i.taxa_venda, 'frete_pago', i.frete_pago,
    'vendido_em', i.vendido_em, 'entregue_em', i.entregue_em, 'preco_ideal', i.preco_ideal);

  insert into vendas_devolucoes (sku, orcamento_id, orcamento_codigo, status_anterior, motivo, recebido_fisicamente, venda, devolvido_por)
    values (p_sku, p_orcamento_id, p_orcamento_codigo, i.status::text, trim(p_motivo), coalesce(p_recebido, false), v_venda, p_ator);

  update itens set status = 'PRONTO', vendido_em = null, entregue_em = null, valor_vendido = null, valor_vendido_eur = null,
         cotacao_eur_brl = null, cotacao_eur_em = null, canal_venda = null, canal_codigo = null, comprador = null,
         pedido_ref = null, taxa_venda = null, frete_pago = null, upd_by = p_ator
   where sku = p_sku;
  insert into eventos (sku, acao, usuario, detalhe)
    values (p_sku, 'status:PRONTO', p_ator, 'venda devolvida (de ' || i.status::text || ') — ' || trim(p_motivo)
            || ' | venda anterior: pedido ' || coalesce(i.pedido_ref, '—') || ', R$ ' || coalesce(i.valor_vendido::text, '—')
            || ', canal ' || coalesce(i.canal_venda, '—'));

  -- canais onde a peça estava anunciada. WhatsApp: já publicado e disponível de novo → repõe "in stock" na hora (o feed
  -- reconcilia de qualquer forma). Amazon/Instagram: NÃO republica; só informa para a equipe.
  if exists (select 1 from listing_state where sku = p_sku and canal = 'whatsapp' and estado = 'publicado') and item_disponivel(p_sku) then
    perform enfileirar_job('catalogo.repor', jsonb_build_object('sku', p_sku),
      'dev:repor:' || p_sku || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'));
    v_repor := true;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('canal', canal, 'estado', estado) order by canal), '[]'::jsonb)
    into v_canais from listing_state where sku = p_sku and estado <> 'nao_publicado';
  return jsonb_build_object('sku', p_sku, 'canais', v_canais, 'catalogo_whatsapp_reposto', v_repor);
end $$;
revoke all on function public.venda_devolver_sku_interno(text, uuid, text, text, boolean, text) from public, anon, authenticated, service_role;

-- 6) Devolução da sacola/orçamento inteiro ------------------------------------------------------------------------------------
create or replace function public.venda_devolver_sacola(p_orcamento uuid, p_motivo text, p_recebido_fisicamente boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; v_ator text; v_pago numeric; v_skus text[]; v_sku text; v_itens jsonb := '[]'::jsonb;
begin
  if not public.pode_estornar_venda() then
    raise exception 'Só a Bárbara pode estornar uma venda.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then raise exception 'Informe o motivo da devolução.' using errcode = 'P0001'; end if;
  v_ator := lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email');

  select * into o from orcamentos where id = p_orcamento for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.status not in ('VENDIDO', 'ENTREGUE') then
    raise exception 'Sacola % está % — só venda concluída (VENDIDO/ENTREGUE) pode ser devolvida.', o.codigo, o.status using errcode = 'P0001'; end if;

  select coalesce(sum(valor), 0) into v_pago from orcamento_pagamentos where orcamento_id = o.id and estornado_em is null;
  if v_pago > 0 then
    raise exception 'Sacola %: há R$ % em pagamentos ativos. Estorne os pagamentos primeiro e depois repita a devolução.',
      o.codigo, to_char(v_pago, 'FM999G990D00') using errcode = 'P0001'; end if;

  select array_agg(sku order by sku) into v_skus from itens where pedido_ref = o.codigo and status::text in ('VENDIDO', 'ENTREGUE');
  if v_skus is null then
    raise exception 'Sacola %: nenhum item vendido ligado a ela (pedido_ref).', o.codigo using errcode = 'P0001'; end if;

  foreach v_sku in array v_skus loop
    v_itens := v_itens || venda_devolver_sku_interno(v_sku, o.id, o.codigo, p_motivo, p_recebido_fisicamente, v_ator);
  end loop;
  update orcamentos set status = 'DEVOLVIDO', atualizado_em = now() where id = o.id;
  update campanha_vendas set devolvido_em = now() where origem_ref = o.codigo and sku = any (v_skus) and devolvido_em is null;
  return jsonb_build_object('orcamento', o.codigo, 'itens', v_itens);
end $$;

-- 7) Devolução de item avulso (venda sem sacola) ----------------------------------------------------------------------------
create or replace function public.venda_devolver_item(p_sku text, p_motivo text, p_recebido_fisicamente boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_ator text; v_ref text; v_orc text; v_orc_st text;
begin
  if not public.pode_estornar_venda() then
    raise exception 'Só a Bárbara pode estornar uma venda.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then raise exception 'Informe o motivo da devolução.' using errcode = 'P0001'; end if;
  v_ator := lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email');

  select pedido_ref into v_ref from itens where sku = p_sku;
  if not found then raise exception '%: item não encontrado.', p_sku using errcode = 'P0002'; end if;
  select codigo, status into v_orc, v_orc_st from orcamentos where codigo = v_ref;   -- qualquer status: pertence a uma sacola
  if found then
    raise exception '%: vendido na sacola/orçamento % (%) — devolva a sacola inteira.', p_sku, v_orc, v_orc_st using errcode = 'P0001'; end if;

  return venda_devolver_sku_interno(p_sku, null, null, p_motivo, p_recebido_fisicamente, v_ator);
end $$;

revoke all on function public.venda_devolver_sacola(uuid, text, boolean) from public, anon, service_role;
revoke all on function public.venda_devolver_item(text, text, boolean) from public, anon, service_role;
grant execute on function public.venda_devolver_sacola(uuid, text, boolean) to authenticated;
grant execute on function public.venda_devolver_item(text, text, boolean) to authenticated;

-- 8) Fecha a porta antiga: reabrir_estoque deixa de ser chamável pela API (service_role/admin seguem) -----------------------
revoke execute on function public.reabrir_estoque(text, text, text, text) from authenticated;

-- ROLLBACK (manual):
--   grant execute on function public.reabrir_estoque(text, text, text, text) to authenticated;
--   drop function if exists public.venda_devolver_item(text, text, boolean), public.venda_devolver_sacola(uuid, text, boolean);
--   drop function if exists public.venda_devolver_sku_interno(text, uuid, text, text, boolean, text), public.pode_estornar_venda();
--   drop trigger if exists trg_orcamentos_guarda_devolvido on public.orcamentos; drop function if exists public.orcamentos_guarda_devolvido();
--   (recriar campanha_vendas_registrar de 20261107180000 e campanha_resultado de 20261107190000)
--   alter table public.campanha_vendas drop column if exists devolvido_em;
--   drop table if exists public.vendas_devolucoes;
--   update public.orcamentos set status = 'CANCELADO' where status = 'DEVOLVIDO';   -- antes de recriar o check sem DEVOLVIDO
--   alter table public.orcamentos drop constraint if exists orcamentos_status_check;
--   alter table public.orcamentos add constraint orcamentos_status_check
--     check (status in ('RASCUNHO','ENVIADO','RESERVADO','ABERTA','VENDIDO','ENTREGUE','CANCELADO','EXPIRADO'));
--   alter table public.gestores_venda drop column if exists pode_estornar;
