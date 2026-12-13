-- Orçamento com valor em euro: a cotação EUR→BRL do MOMENTO da geração fica congelada no orçamento,
-- junto com a fonte e o horário, para o PDF, a mensagem do WhatsApp e a página pública mostrarem o mesmo €.
-- O € é derivado (mesma regra do modo euro do catálogo: R$ +25% ÷ cotação, src/lib/precoEuro.js); só a
-- cotação é gravada. Orçamento sem cotação (fonte fora do ar) segue só em reais.
-- orcamento_criar ganha p_cotacao (opcional, default null): o front antigo, que não manda o parâmetro, continua
-- funcionando. orcamento_publico passa a devolver a cotação (sem o WhatsApp do cliente, como antes).
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).

alter table public.orcamentos add column if not exists cotacao_eur numeric(10,4);
alter table public.orcamentos add column if not exists cotacao_eur_em timestamptz;
alter table public.orcamentos add column if not exists cotacao_eur_fonte text;
alter table public.orcamentos drop constraint if exists orcamentos_cotacao_eur_check;
alter table public.orcamentos add constraint orcamentos_cotacao_eur_check
  check ((cotacao_eur is null and cotacao_eur_em is null) or (cotacao_eur > 0 and cotacao_eur_em is not null));

-- Orçamento novo (RASCUNHO, validade de 48 h). p_itens: snapshot [{sku, produto, marca, preco, estado}].
-- p_cotacao: {taxa, em, fonte} da consulta feita na geração; inválida ou velha (> 1 dia) → orçamento só em reais.
drop function if exists public.orcamento_criar(jsonb, text, text, numeric, text, text);
create or replace function public.orcamento_criar(
  p_itens jsonb, p_cliente_nome text default null, p_cliente_whatsapp text default null, p_desconto_pct numeric default 0,
  p_vendedor_nome text default null, p_vendedor_whatsapp text default null, p_cotacao jsonb default null
) returns public.orcamentos
language plpgsql security definer set search_path = public as $$
declare
  v_ator text := public.orc_exigir_login();
  v_pct numeric := least(90, greatest(0, coalesce(p_desconto_pct, 0)));
  v_taxa numeric; v_taxa_em timestamptz; v_fonte text;
  o orcamentos%rowtype; v_tentativa int;
begin
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Orçamento sem itens.' using errcode = '22023'; end if;
  if jsonb_typeof(p_cotacao) = 'object' then
    begin
      v_taxa := round((p_cotacao ->> 'taxa')::numeric, 4);
      v_taxa_em := (p_cotacao ->> 'em')::timestamptz;
    exception when others then v_taxa := null; v_taxa_em := null;
    end;
    v_fonte := left(nullif(trim(p_cotacao ->> 'fonte'), ''), 40);
    if v_taxa is null or v_taxa <= 0 or v_taxa_em is null
       or v_taxa_em > now() + interval '5 minutes' or v_taxa_em < now() - interval '1 day' then
      v_taxa := null; v_taxa_em := null; v_fonte := null;
    end if;
  end if;
  for v_tentativa in 1..3 loop   -- colisão de código com outro caminho: tenta de novo
    begin
      insert into orcamentos (codigo, slug, status, itens, desconto_pct, total, cliente_nome, cliente_whatsapp,
                              vendedor_nome, vendedor_whatsapp, validade, criado_por,
                              cotacao_eur, cotacao_eur_em, cotacao_eur_fonte)
        values (public.orc_codigo_novo(), substr(replace(gen_random_uuid()::text, '-', ''), 1, 20), 'RASCUNHO', p_itens, v_pct,
                public.orc_total_itens(p_itens, v_pct), nullif(trim(p_cliente_nome), ''),
                nullif(regexp_replace(coalesce(p_cliente_whatsapp, ''), '\D', '', 'g'), ''), nullif(trim(p_vendedor_nome), ''),
                nullif(regexp_replace(coalesce(p_vendedor_whatsapp, ''), '\D', '', 'g'), ''), now() + interval '48 hours', v_ator,
                v_taxa, v_taxa_em, v_fonte)
        returning * into o;
      exit;
    exception when unique_violation then
      if v_tentativa = 3 then raise; end if;
    end;
  end loop;
  return o;
end $$;
revoke all on function public.orcamento_criar(jsonb, text, text, numeric, text, text, jsonb) from public, anon, service_role;
grant execute on function public.orcamento_criar(jsonb, text, text, numeric, text, text, jsonb) to authenticated;

-- Página pública: mesma regra de antes (UM orçamento, só pelo slug exato, ENVIADO/RESERVADO não vencido, sem o
-- WhatsApp do cliente), agora com a cotação congelada para mostrar o €.
drop function if exists public.orcamento_publico(text);
create function public.orcamento_publico(p_slug text)
returns table (codigo text, status text, itens jsonb, desconto_pct numeric, total numeric,
               validade timestamptz, cliente_nome text, vendedor_nome text, vendedor_whatsapp text,
               cotacao_eur numeric, cotacao_eur_em timestamptz, cotacao_eur_fonte text)
language sql security definer set search_path = public as $$
  select o.codigo, o.status, o.itens, o.desconto_pct, o.total, o.validade,
         o.cliente_nome, o.vendedor_nome, o.vendedor_whatsapp,
         o.cotacao_eur, o.cotacao_eur_em, o.cotacao_eur_fonte
  from orcamentos o
  where o.slug = p_slug and o.status in ('ENVIADO','RESERVADO') and o.validade > now()
  limit 1;
$$;
revoke all on function public.orcamento_publico(text) from public;
grant execute on function public.orcamento_publico(text) to anon, authenticated;

-- ROLLBACK (manual; depois de reverter o front):
--   drop function if exists public.orcamento_publico(text);
--   (recriar orcamento_publico como em 20260801130000_orcamentos.sql)
--   drop function if exists public.orcamento_criar(jsonb, text, text, numeric, text, text, jsonb);
--   (recriar orcamento_criar de 6 parâmetros como em 20261207100000_orcamentos_rpcs.sql)
--   alter table public.orcamentos drop constraint if exists orcamentos_cotacao_eur_check;
--   alter table public.orcamentos drop column if exists cotacao_eur_fonte, drop column if exists cotacao_eur_em,
--     drop column if exists cotacao_eur;
