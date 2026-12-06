-- Trilha de eventos (20261207130000, #196): autor do login em evento direto e SKU com histórico não é reaproveitado.
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
grant select, insert on eventos to authenticated;
grant usage on all sequences in schema public to authenticated;
insert into eventos (sku, acao, usuario) values ('NOG-900-1', 'criado', 'alguem@nogaria.com.br');   -- peça já excluída
insert into itens (sku, produto, status, preco_ideal) values ('NOG-900-2', 'Bolsa', 'PRONTO', 100);

create or replace function pg_temp.erro(sql text) returns text language plpgsql as $$
begin execute sql; return null; exception when others then return sqlstate || ' ' || sqlerrm; end $$;
create or replace function pg_temp.loga_por_rpc() returns void language sql security definer as $$
  insert into eventos (sku, acao, usuario) values ('NOG-900-2', 'rpc', 'autor-da-rpc') $$;
grant execute on function pg_temp.erro(text), pg_temp.loga_por_rpc() to authenticated;

select set_config('request.jwt.claims', '{"role":"authenticated","email":"Operador@nogaria.com.br"}', false);
set role authenticated;
insert into eventos (sku, acao, usuario) values ('NOG-900-2', 'foto', 'barbaranogueira@nogaria.com.br');
insert into res select 'operador: evento direto leva o autor do login (não o informado)',
  usuario = 'operador@nogaria.com.br', usuario from eventos where sku = 'NOG-900-2' and acao = 'foto';
insert into res select 'operador: criar peça com SKU que tem histórico recusa com 23505', e like '23505%', e
  from pg_temp.erro($q$insert into itens (sku, produto) values ('NOG-900-1', 'Sapato')$q$) e;
insert into res select 'operador: SKU sem histórico cria normalmente', e is null, e
  from pg_temp.erro($q$insert into itens (sku, produto) values ('NOG-900-3', 'Sapato')$q$) e;
select pg_temp.loga_por_rpc();
insert into res select 'evento gravado por função SECURITY DEFINER mantém o autor dela', usuario = 'autor-da-rpc', usuario
  from eventos where acao = 'rpc';
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
insert into eventos (sku, acao, usuario) values ('NOG-900-2', 'ajuste', 'sistema');
insert into res select 'gestor: evento direto fica como informado', usuario = 'sistema', usuario from eventos where acao = 'ajuste';
insert into res select 'gestor: pode recriar peça com SKU que tem histórico', e is null, e
  from pg_temp.erro($q$insert into itens (sku, produto) values ('NOG-900-1', 'Sapato')$q$) e;

reset role;
select set_config('request.jwt.claims', '', false) \gset
insert into eventos (sku, acao, usuario) values ('NOG-900-3', 'importado', 'script');
insert into res select 'sem JWT (cron, migration): evento fica como informado', usuario = 'script', null from eventos where acao = 'importado';
select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res;
