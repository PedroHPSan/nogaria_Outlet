-- Fecha a escrita direta de vendas pela API (#196, parte 3 de 3 — CONTRAIR; #232).
-- ⚠️ Só aplicar DEPOIS que o front que usa as RPCs (20261207100000 e 20261207110000) estiver em produção: o front antigo
--    grava orcamentos e as colunas de venda de itens direto e passaria a receber "permission denied".
-- 1) orcamentos: ninguém logado insere, altera ou apaga direto; só pelas RPCs SECURITY DEFINER (sacola_*, orcamento_*,
--    pagamento_*, venda_devolver_*). Leitura segue igual.
-- 2) itens: as colunas de venda e de custo (valor_vendido, taxa_venda, frete_pago, pedido_ref, valor_vendido_eur,
--    cotacao_eur_brl, cotacao_eur_em, custo_direto, custo_na_venda, vendido_em, comprador) saem do INSERT/UPDATE de
--    authenticated; as demais seguem livres. custo_na_venda só o gatilho trg_item_custo_na_venda grava; vendido_em é
--    carimbado pelas RPCs de venda; comprador vai pela RPC item_venda_detalhes (ficha e Planilha).
--    Permissão de coluna não vale contra permissão de tabela: por isso revoga INSERT/UPDATE da tabela e devolve, coluna a
--    coluna, todas as outras (lidas do catálogo na hora de aplicar).
--    ⚠️ Coluna NOVA em itens não herda o UPDATE/INSERT de authenticated: a migration que criar a coluna precisa de
--    `grant insert (col), update (col) on public.itens to authenticated` (ou reaplicar o bloco 2 abaixo).
-- service_role (Edge Functions) e as funções SECURITY DEFINER não mudam. anon já não escreve (20261124150000).
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).

-- 1) orcamentos -------------------------------------------------------------------------------------------------------
revoke insert, update, delete on public.orcamentos from authenticated;

-- 2) itens: colunas de venda e custo -------------------------------------------------------------------------------------
do $$
declare
  v_protegidas constant text[] := array['valor_vendido', 'taxa_venda', 'frete_pago', 'pedido_ref', 'valor_vendido_eur',
                                        'cotacao_eur_brl', 'cotacao_eur_em', 'custo_direto', 'custo_na_venda', 'vendido_em',
                                        'comprador'];
  v_cols text;
begin
  select string_agg(quote_ident(column_name), ', ' order by ordinal_position) into v_cols
    from information_schema.columns
   where table_schema = 'public' and table_name = 'itens' and column_name <> all (v_protegidas);
  -- revogar o privilégio da tabela também revoga os de coluna: reaplicar volta ao mesmo estado
  revoke insert, update on public.itens from authenticated;
  execute format('grant insert (%s), update (%s) on public.itens to authenticated', v_cols, v_cols);
end $$;

-- ROLLBACK (manual):
--   grant insert, update, delete on public.orcamentos to authenticated;
--   grant insert, update on public.itens to authenticated;
