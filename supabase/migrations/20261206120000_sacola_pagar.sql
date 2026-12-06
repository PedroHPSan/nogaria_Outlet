-- Pagamento atômico da sacola do WhatsApp (#161). Hoje a tela faz 3 chamadas: sacola_preparar_pagamento, pagamento_registrar e,
-- se quitou, baixar_vendas + status VENDIDO + liberar_reserva. Se a última falhava, o pagamento ficava gravado e a baixa
-- pendente (botão "Concluir baixa dos itens"). Agora tudo acontece numa transação, com a trava da sacola (for update).
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente e só aditiva. Rollback no fim (comentado).
--
--  · orc_valores_por_item: porta de valoresPorItem (src/lib/orcamentosCore.js): desconto % rateado por item, arredondado em
--    centavos; o último item absorve o resíduo para a soma bater com o total da sacola. Aritmética em numeric (sem float).
--  · sacola_quitar: se a sacola ABERTA não tem saldo, baixa os itens com esses valores, marca VENDIDO e libera a reserva.
--    Também serve para concluir a baixa de sacola que ficou quitada sem baixa (fluxo antigo em 2 etapas).
--  · sacola_pagar: preparar (decisão de campanha) + pagamento_registrar + sacola_quitar. Qualquer erro desfaz tudo.
--  · O registro em campanha_vendas segue pelo trigger trg_campanha_vendas (status → VENDIDO), depois da baixa (valor_vendido).
--  · As travas existentes valem igual (os triggers olham o JWT de quem chamou): saldo zerado, valor ≥ preço na sacola etc.
--  · Depende de 20261107180000 (sacola_preparar_pagamento), 20261124130000 (pagamento_registrar, orc_saldo) e
--    20261124150000 (orc_total_itens).

create or replace function public.orc_valores_por_item(p_itens jsonb, p_pct numeric) returns jsonb
language plpgsql immutable set search_path = public as $$
declare
  v_pct numeric := least(90, greatest(0, coalesce(p_pct, 0)));
  v_total numeric := public.orc_total_itens(p_itens, p_pct);
  v_n integer; v_idx integer := 0; v_acum numeric := 0; v_valor numeric; e jsonb; v_out jsonb := '[]'::jsonb;
begin
  -- mesmos itens que entram no total (orc_total_itens): preço numérico > 0, na ordem da sacola
  select count(*) into v_n
    from jsonb_array_elements(case when jsonb_typeof(p_itens) = 'array' then p_itens else '[]'::jsonb end) x
   where jsonb_typeof(x->'preco') = 'number' and (x->>'preco')::numeric > 0;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(p_itens) = 'array' then p_itens else '[]'::jsonb end)
             with ordinality t(x, n)
            where jsonb_typeof(x->'preco') = 'number' and (x->>'preco')::numeric > 0 order by n loop
    v_idx := v_idx + 1;
    v_valor := case when v_idx = v_n then v_total - v_acum else round((e->>'preco')::numeric * (1 - v_pct / 100), 2) end;
    v_acum := v_acum + v_valor;
    v_out := v_out || jsonb_build_object('sku', e->>'sku', 'valor', v_valor);
  end loop;
  return v_out;
end $$;
revoke all on function public.orc_valores_por_item(jsonb, numeric) from public, anon;
grant execute on function public.orc_valores_por_item(jsonb, numeric) to authenticated, service_role;

-- Baixa da sacola quitada. Sem saldo zerado (ou já vendida), não faz nada e devolve a sacola como está.
create or replace function public.sacola_quitar(p_id uuid, p_user text default null)
returns public.orcamentos language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; v_user text;
begin
  v_user := coalesce(nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email', ''), p_user);
  select * into o from orcamentos where id = p_id for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.origem <> 'whatsapp' or o.status <> 'ABERTA' then return o; end if;
  if public.orc_saldo(o.id) > 0.004 then return o; end if;   -- ainda falta receber: itens seguem reservados
  perform baixar_vendas(public.orc_valores_por_item(o.itens, o.desconto_pct), 'WhatsApp', o.codigo, o.cliente_nome, v_user);
  update orcamentos set status = 'VENDIDO', atualizado_em = now() where id = o.id returning * into o;
  perform liberar_reserva('sacola', o.codigo);
  return o;
end $$;
revoke all on function public.sacola_quitar(uuid, text) from public, anon;
grant execute on function public.sacola_quitar(uuid, text) to authenticated, service_role;

-- Recebimento (parcial ou total). Sacola ABERTA passa antes pela decisão de campanha (DECISAO_CAMPANHA desfaz tudo e a tela
-- pergunta). Sacola já VENDIDA/ENTREGUE (liberada com saldo pelo gestor) só recebe o pagamento. `p_chave` torna a repetição
-- inofensiva: o pagamento não duplica e, se a sacola ficou quitada sem baixa, a baixa acontece agora.
create or replace function public.sacola_pagar(
  p_id uuid, p_valor numeric, p_forma text, p_obs text default null, p_parcelas integer default null,
  p_taxa numeric default null, p_chave text default null, p_recebido_em timestamptz default null,
  p_manter_promo boolean default null, p_user text default null
) returns public.orcamentos language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; v_user text;
begin
  -- autor sempre do login quando houver (p_user só vale sem JWT: cron/migrations)
  v_user := coalesce(nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email', ''), p_user);
  select * into o from orcamentos where id = p_id for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.status = 'ABERTA' then perform sacola_preparar_pagamento(p_id, p_manter_promo, v_user); end if;
  perform pagamento_registrar(p_id, p_valor, p_forma, p_obs, p_parcelas, p_taxa, p_chave, p_recebido_em, v_user);
  return sacola_quitar(p_id, v_user);
end $$;
revoke all on function public.sacola_pagar(uuid, numeric, text, text, integer, numeric, text, timestamptz, boolean, text) from public, anon;
grant execute on function public.sacola_pagar(uuid, numeric, text, text, integer, numeric, text, timestamptz, boolean, text) to authenticated, service_role;

-- ROLLBACK (manual):
--   drop function if exists public.sacola_pagar(uuid, numeric, text, text, integer, numeric, text, timestamptz, boolean, text);
--   drop function if exists public.sacola_quitar(uuid, text);
--   drop function if exists public.orc_valores_por_item(jsonb, numeric);
