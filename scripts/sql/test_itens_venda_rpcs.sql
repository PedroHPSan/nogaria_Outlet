-- Colunas de venda e de custo de itens por RPC (20261207110000, #196): item_venda_detalhes e item_custo_definir.
-- JWT simulado com set_config('request.jwt.claims') + set role authenticated.
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
-- stubs do banco de teste (colunas que a cadeia parcial de migrations não cria, #204)
alter table itens add column if not exists canal_venda text, add column if not exists comprador text, add column if not exists upd_by text,
  add column if not exists cotacao_eur_brl numeric(10,4), add column if not exists cotacao_eur_em timestamptz;
alter table lotes add column if not exists custo_origem text;
grant select on itens to authenticated;

insert into lotes (lote, custo_origem) values (7001, 'composto'), (7002, null);
insert into itens (sku, produto, status, preco_ideal, lote) values
  ('V1','Bolsa','PRONTO',100,7001),('V2','Sapato','VENDIDO',50,7001),('V3','Cinto','PRONTO',30,7002),('V4','Relógio','VENDIDO',80,7002);
update itens set valor_vendido = 50, taxa_venda = 5, valor_vendido_eur = 8.25, cotacao_eur_brl = 6.06, cotacao_eur_em = '2026-12-01T10:00:00Z' where sku = 'V2';
update itens set valor_vendido = 80, pedido_ref = 'ORC-7777' where sku = 'V4';
insert into orcamentos (codigo, slug, status, itens, total, validade, origem) values
  ('ORC-7777', 'v7', 'VENDIDO', '[{"sku":"V4","preco":80}]', 80, now(), 'whatsapp');

create or replace function pg_temp.erro(sql text) returns text language plpgsql as $$
begin execute sql; return null; exception when others then return sqlerrm; end $$;
grant execute on function pg_temp.erro(text) to authenticated;

insert into res select 'anon não executa as RPCs de item',
  not has_function_privilege('anon','item_venda_detalhes(text,jsonb)','execute') and not has_function_privilege('anon','item_custo_definir(text,numeric)','execute'), null;
insert into res select 'authenticated executa as RPCs de item',
  has_function_privilege('authenticated','item_venda_detalhes(text,jsonb)','execute') and has_function_privilege('authenticated','item_custo_definir(text,numeric)','execute'), null;

-- ---- operador ------------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"operador@nogaria.com.br"}', false);
set role authenticated;
insert into res select 'operador pré-preenche a venda de item ainda não vendido (só as chaves enviadas mudam)',
  x.valor_vendido = 95 and x.canal_venda = 'Instagram' and x.comprador = 'Ana' and x.taxa_venda is null and x.upd_by = 'operador@nogaria.com.br'
  and x.preco_ideal = 100, format('%s %s %s', x.valor_vendido, x.canal_venda, x.upd_by)
  from item_venda_detalhes('V1', '{"valor_vendido":"95.00","canal_venda":"Instagram","comprador":" Ana "}') x;
insert into res select 'valor NaN é recusado', e like '%valores numéricos válidos%', e
  from pg_temp.erro($q$select item_venda_detalhes('V1', '{"frete_pago":"NaN"}')$q$) e;
insert into res select 'vazio vira nulo', x.comprador is null, null from item_venda_detalhes('V1', '{"comprador":""}') x;
insert into res select 'operador não muda valor de venda já gravado', e like '%alteram o valor%', e
  from pg_temp.erro($q$select item_venda_detalhes('V2', '{"valor_vendido":40}')$q$) e;
insert into res select 'operador não muda a cotação de venda já gravada', e like '%cotação%', e
  from pg_temp.erro($q$select item_venda_detalhes('V2', '{"cotacao_eur_brl":"5.50"}')$q$) e;
insert into res select 'reenviar a mesma cotação (outro formato de data) não é mudança', e is null, e
  from pg_temp.erro($q$select item_venda_detalhes('V2', '{"valor_vendido":"50.00","cotacao_eur_brl":"6.0600","cotacao_eur_em":"2026-12-01T07:00:00-03:00","comprador":"Bia"}')$q$) e;
insert into res select 'cotação com mais casas que a coluna (arredonda igual) não é mudança', e is null, e
  from pg_temp.erro($q$select item_venda_detalhes('V2', '{"cotacao_eur_brl":"6.060049"}')$q$) e;
insert into res select 'operador não troca o nº do pedido de venda ligada a sacola', e like '%referência%', e
  from pg_temp.erro($q$select item_venda_detalhes('V4', '{"pedido_ref":"OUTRO"}')$q$) e;
insert into res select 'valor inválido recusa', e is not null, e from pg_temp.erro($q$select item_venda_detalhes('V1', '{"valor_vendido":"abc"}')$q$) e;
insert into res select 'item inexistente recusa', e like '%não encontrado%', e from pg_temp.erro($q$select item_venda_detalhes('NAO', '{}')$q$) e;

insert into res select 'operador grava custo da peça em lote por peça', x.custo_direto = 12.5, null from item_custo_definir('V1', 12.5) x;
insert into res select 'operador não grava custo da peça em lote sem custo por peça', e like '%custo por peça%', e
  from pg_temp.erro($q$select item_custo_definir('V3', 10)$q$) e;
insert into res select 'custo negativo recusa', e like '%valor válido%', e from pg_temp.erro($q$select item_custo_definir('V1', -1)$q$) e;

-- ---- gestor ---------------------------------------------------------------------------------------------------------------
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
insert into res select 'gestor corrige valor e cotação de venda já gravada', x.valor_vendido = 45 and x.cotacao_eur_brl = 5.5, null
  from item_venda_detalhes('V2', '{"valor_vendido":45,"cotacao_eur_brl":5.5}') x;
insert into res select 'gestor grava custo da peça em qualquer lote', x.custo_direto = 10, null from item_custo_definir('V3', 10) x;

reset role;
select set_config('request.jwt.claims', '', false) \gset
select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res;
