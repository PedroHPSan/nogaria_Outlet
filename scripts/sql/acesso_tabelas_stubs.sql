-- Stubs mínimos das tabelas protegidas por 20261205180000 (as migrations antigas não reaplicam do zero, #204).
-- Roda no banco do test_pagamentos_docker.sh, antes da migration.
alter table itens add column if not exists valor_vendido_eur numeric, add column if not exists lote int, add column if not exists custo_direto numeric;
do $$
declare t text;
begin
  foreach t in array array[
    'pricing_canal', 'pricing_config', 'pricing_factor_condicao', 'pricing_factor_embalagem', 'pricing_factor_risco',
    'pricing_grupo', 'pricing_markdown_idade', 'pricing_v2_canal', 'pricing_v2_param',
    'custos_globais', 'custos_globais_excecao', 'item_custo_snapshot', 'empresa_config', 'destinos'
  ] loop
    execute format('create table if not exists public.%I (id serial primary key, v text)', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
    execute format('grant usage on sequence public.%I to authenticated', t || '_id_seq');
  end loop;
end $$;
create table if not exists public.canais (codigo text primary key, nome text, ativo boolean default true, v text);
alter table public.canais add column if not exists v text;
create table if not exists public.lotes (lote int primary key, referencia text);
create table if not exists public.pricing_lote_custo (lote int primary key, v text);
create table if not exists public.lote_custos_extra (id serial primary key, sku text references public.itens(sku) on update cascade on delete cascade, v text);
-- cascata como a de produção: criar o lote grava pricing_lote_custo por gatilho
create or replace function public.stub_sync_custo() returns trigger language plpgsql as $$
begin insert into pricing_lote_custo (lote) values (new.lote) on conflict (lote) do nothing; return null; end $$;
drop trigger if exists stub_lotes_sync on public.lotes;
create trigger stub_lotes_sync after insert on public.lotes for each row execute function public.stub_sync_custo();
-- e a do custo direto da peça: o gatilho de itens (invoker) altera o lote e o pricing_lote_custo
create or replace function public.stub_custo_direto() returns trigger language plpgsql as $$
begin
  update lotes set referencia = 'sync' where lote = new.lote;
  insert into pricing_lote_custo (lote, v) values (new.lote, 'item') on conflict (lote) do update set v = excluded.v;
  return null;
end $$;
drop trigger if exists stub_item_custo_sync on public.itens;
create trigger stub_item_custo_sync after update of custo_direto on public.itens for each row execute function public.stub_custo_direto();
grant select, insert, update, delete on public.canais, public.lotes, public.pricing_lote_custo, public.lote_custos_extra to authenticated;
grant usage on sequence public.lote_custos_extra_id_seq, public.eventos_id_seq to authenticated;
