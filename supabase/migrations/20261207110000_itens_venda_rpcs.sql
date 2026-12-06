-- Colunas de venda e de custo de `itens` só por RPC (#196, parte 2 de 3 — EXPANDIR): a ficha, a planilha e o custo da
-- peça passam a gravar valor vendido, taxa, frete, nº do pedido, venda em euro/cotação e custo direto por RPCs
-- SECURITY DEFINER. A revogação da escrita direta dessas colunas vem em PR próprio, depois do front novo no ar.
-- Regras:
--  · Valor, taxa, frete, euro e nº do pedido: as mesmas de hoje (gatilhos itens_guarda_valor_vendido e
--    itens_guarda_pedido_ref, que leem o papel do JWT e seguem valendo dentro da RPC).
--  · Cotação do euro (novo no banco; antes só na tela, vendaTrava.euroTravado): em item vendido/entregue com valor em
--    reais ou em euro já gravado, só gestor muda a cotação ou a data dela.
--  · Custo direto da peça (novo no banco; antes só na tela, CustoItemCard): qualquer login grava em lote "por peça"
--    (custo_origem = 'composto'); nos demais lotes o custo da peça muda o custo do lote, então só gestor.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).
-- Depende de 20261207100000 (orc_exigir_login).

-- Detalhes da venda de um item. p_dados: só as chaves presentes mudam (valor_vendido, canal_venda, taxa_venda,
-- frete_pago, comprador, pedido_ref, valor_vendido_eur, cotacao_eur_brl, cotacao_eur_em). Vazio = nulo.
create or replace function public.item_venda_detalhes(p_sku text, p_dados jsonb) returns public.itens
language plpgsql security definer set search_path = public as $$
declare
  v_ator text := public.orc_exigir_login();
  it itens%rowtype;
  v_cot numeric; v_cot_em timestamptz;
begin
  if jsonb_typeof(p_dados) is distinct from 'object' then raise exception 'Dados da venda inválidos.' using errcode = '22023'; end if;
  -- valores em dinheiro: número finito (texto como "NaN" ou "Infinity" é recusado)
  if exists (select 1 from unnest(array['valor_vendido', 'taxa_venda', 'frete_pago', 'valor_vendido_eur', 'cotacao_eur_brl']) k
              where nullif(trim(p_dados ->> k), '') is not null
                and (nullif(trim(p_dados ->> k), '')::numeric in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric))) then
    raise exception '%: informe valores numéricos válidos.', p_sku using errcode = '22023';
  end if;
  select * into it from itens where sku = p_sku for update;
  if not found then raise exception '%: item não encontrado.', p_sku using errcode = 'P0002'; end if;

  -- na precisão da coluna (numeric(10,4)): a cotação "Agora" vem com mais casas e não pode contar como mudança
  v_cot := case when p_dados ? 'cotacao_eur_brl' then nullif(trim(p_dados ->> 'cotacao_eur_brl'), '')::numeric(10,4) else it.cotacao_eur_brl end;
  v_cot_em := case when p_dados ? 'cotacao_eur_em' then nullif(trim(p_dados ->> 'cotacao_eur_em'), '')::timestamptz else it.cotacao_eur_em end;
  if (v_cot is distinct from it.cotacao_eur_brl or v_cot_em is distinct from it.cotacao_eur_em)
     and it.status::text in ('VENDIDO', 'ENTREGUE')
     and (coalesce(it.valor_vendido, 0) <> 0 or coalesce(it.valor_vendido_eur, 0) <> 0)
     and not public.pode_gerir_venda() then
    raise exception '%: só Bárbara, Valentina e Pedro alteram a cotação de uma venda já registrada.', p_sku using errcode = '42501';
  end if;

  update itens set
    valor_vendido     = case when p_dados ? 'valor_vendido' then nullif(trim(p_dados ->> 'valor_vendido'), '')::numeric else valor_vendido end,
    taxa_venda        = case when p_dados ? 'taxa_venda' then nullif(trim(p_dados ->> 'taxa_venda'), '')::numeric else taxa_venda end,
    frete_pago        = case when p_dados ? 'frete_pago' then nullif(trim(p_dados ->> 'frete_pago'), '')::numeric else frete_pago end,
    valor_vendido_eur = case when p_dados ? 'valor_vendido_eur' then nullif(trim(p_dados ->> 'valor_vendido_eur'), '')::numeric else valor_vendido_eur end,
    cotacao_eur_brl   = v_cot,
    cotacao_eur_em    = v_cot_em,
    pedido_ref        = case when p_dados ? 'pedido_ref' then nullif(trim(p_dados ->> 'pedido_ref'), '') else pedido_ref end,
    canal_venda       = case when p_dados ? 'canal_venda' then nullif(trim(p_dados ->> 'canal_venda'), '') else canal_venda end,
    comprador         = case when p_dados ? 'comprador' then nullif(trim(p_dados ->> 'comprador'), '') else comprador end,
    upd_by            = coalesce(v_ator, upd_by)
  where sku = p_sku
  returning * into it;
  return it;
end $$;
revoke all on function public.item_venda_detalhes(text, jsonb) from public, anon, service_role;
grant execute on function public.item_venda_detalhes(text, jsonb) to authenticated;

-- Custo direto de UMA peça (ficha do item). Nulo apaga.
create or replace function public.item_custo_definir(p_sku text, p_valor numeric) returns public.itens
language plpgsql security definer set search_path = public as $$
declare v_ator text := public.orc_exigir_login(); it itens%rowtype; v_origem text;
begin
  if p_valor is not null and (p_valor < 0 or p_valor = 'NaN'::numeric or p_valor >= 'Infinity'::numeric) then
    raise exception 'Informe um valor válido.' using errcode = '22023'; end if;
  select * into it from itens where sku = p_sku for update;
  if not found then raise exception '%: item não encontrado.', p_sku using errcode = 'P0002'; end if;
  if not public.pode_gerir_venda() then
    select custo_origem into v_origem from lotes where lote = it.lote;
    if v_origem is distinct from 'composto' then
      raise exception '%: o lote % ainda não tem custo por peça; só Bárbara, Valentina e Pedro alteram o custo da peça.',
        p_sku, coalesce(it.lote::text, '(sem lote)') using errcode = '42501';
    end if;
  end if;
  update itens set custo_direto = p_valor, upd_by = coalesce(v_ator, upd_by) where sku = p_sku returning * into it;
  return it;
end $$;
revoke all on function public.item_custo_definir(text, numeric) from public, anon, service_role;
grant execute on function public.item_custo_definir(text, numeric) to authenticated;

-- ROLLBACK (manual; só enquanto a revogação da escrita direta não foi aplicada):
--   drop function if exists public.item_venda_detalhes(text, jsonb);
--   drop function if exists public.item_custo_definir(text, numeric);
