-- Stubs mínimos do que 20261205100000_devolucao_venda.sql espera de migrations que não reaplicam do zero:
-- colunas de venda em € de itens e as tabelas de campanha (só o necessário para campanha_vendas/campanha_resultado).
alter table itens add column if not exists taxa_venda numeric, add column if not exists frete_pago numeric,
  add column if not exists valor_vendido_eur numeric(12,2), add column if not exists cotacao_eur_brl numeric(10,4),
  add column if not exists cotacao_eur_em timestamptz;

create table if not exists public.campanhas (
  id uuid primary key default gen_random_uuid(), nome text, status text not null default 'PUBLICADA',
  inicio_em timestamptz not null default now() - interval '1 day', fim_em timestamptz not null default now() + interval '7 days'
);
create table if not exists public.campanha_itens (
  campanha_id uuid not null references public.campanhas(id), sku text not null, desconto_pct numeric not null default 0,
  primary key (campanha_id, sku)
);
create table if not exists public.campanha_vendas (
  id bigint generated always as identity primary key,
  campanha_id uuid not null references public.campanhas(id), sku text not null references public.itens(sku),
  origem_ref text not null, canal text, preco_cheio numeric(12,2), preco_promo numeric(12,2) not null, valor_vendido numeric(12,2),
  entrou_em timestamptz, fechado_em timestamptz not null default now(),
  decisao text not null check (decisao in ('no_prazo','manteve_promo','preco_cheio','sem_decisao')), decidido_por text,
  unique (campanha_id, sku)
);

-- item_disponivel igual à de 20261102170000_catalogo_meta.sql (a migration completa precisa de storage do Supabase)
create or replace function public.item_disponivel(p_sku text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from itens i where i.sku = p_sku and i.status not in ('VENDIDO','ENTREGUE','DESCARTE'))
     and not exists (select 1 from reservas r where r.sku = p_sku and r.status = 'ATIVA'
                       and (r.expira_em is null or r.expira_em > now()));
$$;

-- enfileirar_job igual à de 20261102140000_omnichannel_worker.sql (a migration completa agenda pg_cron/pg_net)
create or replace function public.enfileirar_job(
  p_tipo text, p_payload jsonb, p_idem_key text, p_proximo_em timestamptz default now()
) returns bigint language sql security definer set search_path = public as $$
  insert into integracao_jobs (tipo, payload, idem_key, proximo_em)
  values (p_tipo, coalesce(p_payload, '{}'::jsonb), p_idem_key, coalesce(p_proximo_em, now()))
  on conflict (idem_key) do nothing
  returning id;
$$;
