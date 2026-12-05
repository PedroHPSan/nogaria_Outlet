-- Regras de acesso, parte 2 (#197): escrita de parâmetros de preço, custos e configuração só para gestores
-- (gestores_venda); trilha de eventos só cresce; valor de venda já gravado só gestor altera.
-- Gatilhos (e não policies) para a recusa aparecer como erro 42501: com RLS, UPDATE/DELETE negado "salva" 0 linhas.
-- pode_gerir_venda() libera service_role, cron e migrations.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).

-- 1) Tabelas só de gestor ----------------------------------------------------------------------------------------------
-- pg_trigger_depth() > 1 = escrita em cascata de outro gatilho ou de FK (ex.: operador cria um lote ou grava o custo
-- de uma peça e o banco sincroniza pricing_lote_custo; troca de SKU cascateia em lote_custos_extra).
create or replace function public.so_gestor_escreve() returns trigger
language plpgsql set search_path = public as $$
begin
  if pg_trigger_depth() > 1 or public.pode_gerir_venda() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  raise exception '%: só Bárbara, Valentina e Pedro alteram este cadastro.', tg_table_name using errcode = '42501';
end $$;

do $$
declare t text;
begin
  foreach t in array array[
    'pricing_canal', 'pricing_config', 'pricing_factor_condicao', 'pricing_factor_embalagem', 'pricing_factor_risco',
    'pricing_grupo', 'pricing_lote_custo', 'pricing_markdown_idade', 'pricing_v2_canal', 'pricing_v2_param',
    'custos_globais', 'custos_globais_excecao', 'lote_custos_extra', 'item_custo_snapshot',
    'empresa_config', 'canais', 'destinos'
  ] loop
    execute format('drop trigger if exists trg_so_gestor on public.%I', t);
    execute format('create trigger trg_so_gestor before insert or update or delete on public.%I for each row execute function public.so_gestor_escreve()', t);
  end loop;
end $$;

-- 2) Lotes: qualquer um cria (cadastrar peça cria o lote); alterar e excluir, só gestor --------------------------------
drop trigger if exists trg_so_gestor on public.lotes;
create trigger trg_so_gestor before update or delete on public.lotes
  for each row execute function public.so_gestor_escreve();

-- 3) Eventos: qualquer um inclui; alterar e excluir, só gestor ----------------------------------------------------------
-- Na troca de SKU (atribuirLote) o próprio banco religa o histórico (em cascata, depth > 1). Não há exceção para o
-- cliente mover eventos. Alcance: operador não edita nem apaga evento existente. Não garante atribuição: incluir evento
-- para qualquer SKU segue livre, e peça criada com o SKU de uma excluída herda o histórico dela.
create or replace function public.eventos_so_cresce() returns trigger
language plpgsql set search_path = public as $$
begin
  if pg_trigger_depth() > 1 or public.pode_gerir_venda() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  raise exception 'Histórico: só Bárbara, Valentina e Pedro alteram ou apagam eventos.' using errcode = '42501';
end $$;
drop trigger if exists trg_eventos_so_cresce on public.eventos;
create trigger trg_eventos_so_cresce before update or delete on public.eventos
  for each row execute function public.eventos_so_cresce();

create or replace function public.eventos_segue_sku() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- Operador só renomeia para SKU de peça ainda sem histórico: senão juntaria (e depois levaria) o histórico de uma
  -- caixa, sala ou item excluído. 23505 faz o atribuirLote tentar o número seguinte.
  if not public.pode_gerir_venda() then
    if old.sku !~ '^NOG-([0-9]+|SL)-[0-9]+$' or new.sku !~ '^NOG-[0-9]+-[0-9]+$' then
      raise exception '% → %: troca de SKU fora do padrão NOG-lote-número.', old.sku, new.sku using errcode = '42501';
    end if;
    if exists (select 1 from eventos where sku = new.sku) then
      raise exception '%: este SKU já tem histórico.', new.sku using errcode = '23505';
    end if;
  end if;
  update eventos set sku = new.sku where sku = old.sku;
  return null;
end $$;
drop trigger if exists trg_itens_eventos_sku on public.itens;
create trigger trg_itens_eventos_sku after update of sku on public.itens
  for each row when (old.sku is distinct from new.sku) execute function public.eventos_segue_sku();

-- 4) Valor de venda: a primeira gravação segue livre; mudar valor, taxa, frete ou euro já gravados, só gestor -----------
-- Vazio e zero são equivalentes (a ficha regrava 0 como nulo). Sair do estado vendido continua pela devolução.
create or replace function public.itens_guarda_valor_vendido() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.status::text in ('VENDIDO', 'ENTREGUE') and new.status::text in ('VENDIDO', 'ENTREGUE')
     and not public.pode_gerir_venda() then
    if new.valor_vendido is distinct from old.valor_vendido
       and exists (select 1 from orcamentos o where o.codigo in (nullif(trim(old.pedido_ref), ''), nullif(trim(new.pedido_ref), ''))) then
      raise exception '%: o valor desta venda veio de uma sacola; só Bárbara, Valentina e Pedro corrigem.', old.sku using errcode = '42501';
    end if;
    if (coalesce(old.valor_vendido, 0) <> 0 and coalesce(new.valor_vendido, 0) <> old.valor_vendido)
       or (coalesce(old.taxa_venda, 0) <> 0 and coalesce(new.taxa_venda, 0) <> old.taxa_venda)
       or (coalesce(old.frete_pago, 0) <> 0 and coalesce(new.frete_pago, 0) <> old.frete_pago)
       or (coalesce(old.valor_vendido_eur, 0) <> 0 and coalesce(new.valor_vendido_eur, 0) <> old.valor_vendido_eur) then
      raise exception '%: só Bárbara, Valentina e Pedro alteram o valor de uma venda já registrada.', old.sku using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_itens_guarda_valor_vendido on public.itens;
create trigger trg_itens_guarda_valor_vendido
  before update of valor_vendido, taxa_venda, frete_pago, valor_vendido_eur on public.itens
  for each row execute function public.itens_guarda_valor_vendido();

-- ROLLBACK (manual):
--   do $$ declare t text; begin foreach t in array array['pricing_canal','pricing_config','pricing_factor_condicao',
--     'pricing_factor_embalagem','pricing_factor_risco','pricing_grupo','pricing_lote_custo','pricing_markdown_idade',
--     'pricing_v2_canal','pricing_v2_param','custos_globais','custos_globais_excecao','lote_custos_extra',
--     'item_custo_snapshot','empresa_config','canais','destinos','lotes'] loop
--     execute format('drop trigger if exists trg_so_gestor on public.%I', t); end loop; end $$;
--   drop trigger if exists trg_eventos_so_cresce on public.eventos; drop function if exists public.eventos_so_cresce();
--   drop trigger if exists trg_itens_eventos_sku on public.itens; drop function if exists public.eventos_segue_sku();
--   drop function if exists public.so_gestor_escreve();
--   (itens_guarda_valor_vendido e o gatilho dele: reaplicar o trecho de 20261124150000)
