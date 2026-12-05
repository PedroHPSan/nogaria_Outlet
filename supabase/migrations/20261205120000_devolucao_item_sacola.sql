-- Devolução parcial: a Bárbara tira UM item de uma sacola/orçamento já vendido (VENDIDO/ENTREGUE). O item volta para
-- PRONTO, sai da sacola, o total é recalculado e, se o recebido passar do novo total, a própria função estorna o excedente.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).
--
-- Regras (decididas com Pedro em 2026-12-05):
--  · Mesma permissão do estorno de venda: pode_estornar_venda() (hoje só a Bárbara), autor sempre do JWT.
--  · O item tem de estar na sacola (itens) e vendido por ela (pedido_ref = código, VENDIDO/ENTREGUE). Item ENTREGUE exige
--    confirmar que a peça voltou. O núcleo é o mesmo da devolução completa (venda_devolver_sku_interno): snapshot em
--    vendas_devolucoes, evento, catálogo do WhatsApp reposto, canais informados.
--  · Dinheiro (exceção à regra "estorne antes, à mão" da 20261205100000, decidida por Pedro): se Σ pagamentos ativos >
--    novo total, a função estorna o excedente sozinha. Percorre os pagamentos do mais recente para o mais antigo,
--    estorna cada um (nada é apagado) e, no que cobre só parte do excedente, lança um pagamento NOVO com o restante, mesma
--    forma, data, parcelas e taxa. O valor a devolver ao cliente volta no resultado (reembolso) para a tela avisar.
--  · Plano de parcelas (orcamento_parcelas) deixa de bater com o total: é apagado e a tela pede para refazer.
--  · Último item vendido saindo: a sacola vira DEVOLVIDO (como a devolução completa).
--  · venda_devolver_item (item avulso) passa a encaminhar item de sacola VENDIDO/ENTREGUE para cá, em vez de recusar.
--  · Depende de 20261205100000_devolucao_venda.

-- Total da sacola a partir dos itens (mesma conta de totais() em src/lib/orcamentosCore.js e de orc_total_itens).
create or replace function public.orc_total_dos_itens(p_itens jsonb, p_pct numeric) returns numeric
language sql immutable set search_path = public as $$
  select round(x.s, 2) - round(x.s * least(90, greatest(0, coalesce(p_pct, 0))) / 100, 2)
    from (select coalesce(sum(v) filter (where v > 0), 0) as s
            from (select case when jsonb_typeof(e->'preco') = 'number' then (e->>'preco')::numeric end as v
                    from jsonb_array_elements(case when jsonb_typeof(p_itens) = 'array' then p_itens else '[]'::jsonb end) e) y) x
$$;
revoke all on function public.orc_total_dos_itens(jsonb, numeric) from public, anon;
grant execute on function public.orc_total_dos_itens(jsonb, numeric) to authenticated, service_role;

create or replace function public.venda_devolver_item_da_sacola(
  p_orcamento uuid, p_sku text, p_motivo text, p_recebido_fisicamente boolean default false
) returns jsonb language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; p orcamento_pagamentos%rowtype; v_ator text; v_item jsonb; v_restantes jsonb;
        v_novo_total numeric; v_pago numeric; v_excesso numeric; v_reembolso numeric := 0; v_resto numeric;
        v_estornados jsonb := '[]'::jsonb; v_parcelas int := 0; v_ultimo boolean;
begin
  if not public.pode_estornar_venda() then
    raise exception 'Só a Bárbara pode estornar uma venda.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then raise exception 'Informe o motivo da devolução.' using errcode = 'P0001'; end if;
  v_ator := lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email');

  select * into o from orcamentos where id = p_orcamento for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.status not in ('VENDIDO', 'ENTREGUE') then
    raise exception 'Sacola % está % — só venda concluída (VENDIDO/ENTREGUE) tem item devolvido.', o.codigo, o.status using errcode = 'P0001'; end if;
  if jsonb_typeof(o.itens) is distinct from 'array'
     or not exists (select 1 from jsonb_array_elements(o.itens) e where e->>'sku' = p_sku) then
    raise exception '%: não está na sacola %.', p_sku, o.codigo using errcode = 'P0001'; end if;
  if not exists (select 1 from itens where sku = p_sku and pedido_ref = o.codigo) then
    raise exception '%: não foi vendido pela sacola % (pedido_ref).', p_sku, o.codigo using errcode = 'P0001'; end if;

  -- outros itens desta sacola que seguem vendidos: sem nenhum, a devolução é da sacola inteira
  v_ultimo := not exists (select 1 from itens where pedido_ref = o.codigo and sku <> p_sku and status::text in ('VENDIDO', 'ENTREGUE'));

  -- 1) item: volta para PRONTO (antes de sair da sacola: a trava de orcamentos recusa tirar item ainda vendido)
  v_item := venda_devolver_sku_interno(p_sku, o.id, o.codigo, p_motivo, p_recebido_fisicamente, v_ator);

  -- 2) sacola: sem o item, total recalculado; último item → DEVOLVIDO
  select coalesce(jsonb_agg(e order by n), '[]'::jsonb) into v_restantes
    from jsonb_array_elements(o.itens) with ordinality as t(e, n) where e->>'sku' <> p_sku;
  v_novo_total := orc_total_dos_itens(v_restantes, o.desconto_pct);
  update orcamentos set itens = v_restantes, total = v_novo_total, atualizado_em = now(),
         status = case when v_ultimo then 'DEVOLVIDO' else status end
   where id = o.id;
  update campanha_vendas set devolvido_em = now() where origem_ref = o.codigo and sku = p_sku and devolvido_em is null;

  -- 3) dinheiro: estorna o que passou do novo total (mais recente primeiro); o pagamento cortado ao meio é relançado
  select coalesce(sum(valor), 0) into v_pago from orcamento_pagamentos where orcamento_id = o.id and estornado_em is null;
  v_excesso := round(v_pago - v_novo_total, 2);
  if v_excesso > 0.004 then
    v_reembolso := v_excesso;
    for p in select * from orcamento_pagamentos where orcamento_id = o.id and estornado_em is null
              order by recebido_em desc, criado_em desc for update loop
      exit when v_excesso <= 0.004;
      update orcamento_pagamentos set estornado_em = now(), estornado_por = v_ator,
             estorno_motivo = 'Devolução de ' || p_sku || ': ' || trim(p_motivo)
       where id = p.id;
      v_estornados := v_estornados || jsonb_build_object('id', p.id, 'valor', p.valor, 'forma', p.forma);
      if p.valor > v_excesso + 0.004 then
        v_resto := round(p.valor - v_excesso, 2);
        insert into orcamento_pagamentos (orcamento_id, valor, forma, recebido_em, observacao, parcelas_cartao, taxa_pct,
                                          valor_liquido, registrado_por)
          values (o.id, v_resto, p.forma, p.recebido_em,
                  'Restante de ' || to_char(p.valor, 'FM999G990D00') || ' após devolução de ' || p_sku,
                  p.parcelas_cartao, p.taxa_pct,
                  case when p.forma in ('Crédito', 'Débito') and p.taxa_pct is not null
                       then round(v_resto * (1 - p.taxa_pct / 100), 2) else v_resto end,
                  v_ator);
        v_excesso := 0;
      else
        v_excesso := round(v_excesso - p.valor, 2);
      end if;
    end loop;
  end if;

  -- 4) plano de parcelas somava o total antigo: apaga (a tela pede para refazer)
  delete from orcamento_parcelas where orcamento_id = o.id;
  get diagnostics v_parcelas = row_count;

  return jsonb_build_object('orcamento', o.codigo, 'itens', jsonb_build_array(v_item), 'novo_total', v_novo_total,
                            'reembolso', v_reembolso, 'pagamentos_estornados', v_estornados,
                            'parcelas_apagadas', v_parcelas > 0, 'sacola_devolvida', v_ultimo);
end $$;
revoke all on function public.venda_devolver_item_da_sacola(uuid, text, text, boolean) from public, anon, service_role;
grant execute on function public.venda_devolver_item_da_sacola(uuid, text, text, boolean) to authenticated;

-- Item avulso: se pertence a uma sacola vendida, devolve só ele por venda_devolver_item_da_sacola.
create or replace function public.venda_devolver_item(p_sku text, p_motivo text, p_recebido_fisicamente boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_ator text; v_ref text; o orcamentos%rowtype;
begin
  if not public.pode_estornar_venda() then
    raise exception 'Só a Bárbara pode estornar uma venda.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then raise exception 'Informe o motivo da devolução.' using errcode = 'P0001'; end if;
  v_ator := lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email');

  select pedido_ref into v_ref from itens where sku = p_sku;
  if not found then raise exception '%: item não encontrado.', p_sku using errcode = 'P0002'; end if;
  select * into o from orcamentos where codigo = v_ref;
  if found then
    if o.status in ('VENDIDO', 'ENTREGUE') then
      return venda_devolver_item_da_sacola(o.id, p_sku, p_motivo, p_recebido_fisicamente);
    end if;
    raise exception '%: vendido na sacola/orçamento %, que está % — não dá para devolver o item.', p_sku, o.codigo, o.status
      using errcode = 'P0001';
  end if;

  return venda_devolver_sku_interno(p_sku, null, null, p_motivo, p_recebido_fisicamente, v_ator);
end $$;
revoke all on function public.venda_devolver_item(text, text, boolean) from public, anon, service_role;
grant execute on function public.venda_devolver_item(text, text, boolean) to authenticated;

-- ROLLBACK (manual):
--   drop function if exists public.venda_devolver_item_da_sacola(uuid, text, text, boolean);
--   drop function if exists public.orc_total_dos_itens(jsonb, numeric);
--   (recriar venda_devolver_item de 20261205100000_devolucao_venda.sql)
