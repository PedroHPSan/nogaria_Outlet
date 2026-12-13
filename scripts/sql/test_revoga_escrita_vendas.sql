-- Escrita direta fechada (20261207140000, #196/#232): orcamentos e as colunas de venda/custo de itens só por RPC.
-- Roda depois da migration, como operador e como gestor (o privilégio é do papel authenticated, vale para os dois).
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
insert into itens (sku, produto, status, preco_ideal) values ('W1','Bolsa','PRONTO',100),('W2','Sapato','PRONTO',50);
insert into orcamentos (codigo, slug, status, itens, total, validade) values ('ORC-8001','w1','RASCUNHO','[{"sku":"W1","preco":100}]',100, now() + interval '1 day');

create or replace function pg_temp.erro(sql text) returns text language plpgsql as $$
begin execute sql; return null; exception when others then return sqlstate || ' ' || sqlerrm; end $$;
grant execute on function pg_temp.erro(text) to authenticated;

insert into res select 'authenticated não tem INSERT/UPDATE/DELETE em orcamentos',
  not has_table_privilege('authenticated','orcamentos','insert') and not has_table_privilege('authenticated','orcamentos','update')
  and not has_table_privilege('authenticated','orcamentos','delete') and has_table_privilege('authenticated','orcamentos','select'), null;
insert into res select 'colunas protegidas de itens sem INSERT/UPDATE para authenticated',
  bool_and(not has_column_privilege('authenticated','itens',c,'update') and not has_column_privilege('authenticated','itens',c,'insert')), null
  from unnest(array['valor_vendido','taxa_venda','frete_pago','pedido_ref','valor_vendido_eur','cotacao_eur_brl','cotacao_eur_em','custo_direto','custo_na_venda','vendido_em','comprador']) c;
insert into res select 'demais colunas de itens seguem graváveis',
  has_column_privilege('authenticated','itens','produto','update') and has_column_privilege('authenticated','itens','sku','insert')
  and has_column_privilege('authenticated','itens','canal_venda','update') and has_table_privilege('authenticated','itens','delete'), null;
insert into res select 'service_role segue escrevendo direto (Edge Functions)',
  has_table_privilege('service_role','orcamentos','update') and has_column_privilege('service_role','itens','valor_vendido','update'), null;

do $$
declare u text;
begin
  foreach u in array array['operador@nogaria.com.br', 'financeiro@nogaria.com.br'] loop
    perform set_config('request.jwt.claims', format('{"role":"authenticated","email":"%s"}', u), false);
    set local role authenticated;
    insert into res select u || ': insert direto em orcamentos recusado', e like '42501%', e
      from pg_temp.erro($q$insert into orcamentos (codigo, slug, status, itens, total, validade) values ('ORC-8999','w9','RASCUNHO','[]',0, now())$q$) e;
    insert into res select u || ': update direto em orcamentos recusado', e like '42501%', e
      from pg_temp.erro($q$update orcamentos set status = 'CANCELADO' where codigo = 'ORC-8001'$q$) e;
    insert into res select u || ': delete direto em orcamentos recusado', e like '42501%', e
      from pg_temp.erro($q$delete from orcamentos where codigo = 'ORC-8001'$q$) e;
    insert into res select u || ': update direto de valor_vendido recusado', e like '42501%', e
      from pg_temp.erro($q$update itens set valor_vendido = 1 where sku = 'W1'$q$) e;
    insert into res select u || ': update direto de custo_direto recusado', e like '42501%', e
      from pg_temp.erro($q$update itens set custo_direto = 1 where sku = 'W1'$q$) e;
    insert into res select u || ': update direto de custo_na_venda recusado', e like '42501%', e
      from pg_temp.erro($q$update itens set custo_na_venda = 1 where sku = 'W1'$q$) e;
    insert into res select u || ': update direto de vendido_em recusado', e like '42501%', e
      from pg_temp.erro($q$update itens set vendido_em = now() where sku = 'W1'$q$) e;
    insert into res select u || ': update direto de comprador recusado', e like '42501%', e
      from pg_temp.erro($q$update itens set comprador = 'X' where sku = 'W1'$q$) e;
    insert into res select u || ': insert de item com pedido_ref recusado', e like '42501%', e
      from pg_temp.erro($q$insert into itens (sku, produto, pedido_ref) values ('W9','X','ORC-1')$q$) e;
    insert into res select u || ': update direto de coluna livre (produto) segue', e is null, e
      from pg_temp.erro($q$update itens set produto = 'Bolsa grande' where sku = 'W2'$q$) e;
    insert into res select u || ': venda pela RPC segue', e is null, e
      from pg_temp.erro($q$select item_venda_detalhes('W2', '{"valor_vendido":45,"comprador":"Ana"}')$q$) e;
    reset role;
  end loop;
end $$;
insert into res select 'a escrita pela RPC gravou', valor_vendido = 45 and comprador = 'Ana', null from itens where sku = 'W2';

select set_config('request.jwt.claims', '', false) \gset
select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res;
