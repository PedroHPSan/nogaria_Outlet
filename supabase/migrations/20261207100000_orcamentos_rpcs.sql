-- Orçamentos e sacolas só por RPC (#196, parte 1 de 3 — EXPANDIR): as escritas que o app fazia direto na tabela
-- `orcamentos` (criar orçamento, separar item na sacola, enviar, reservar, cancelar, confirmar venda, entregar) passam a
-- ter RPCs SECURITY DEFINER, cada uma numa só transação. A revogação da escrita direta vem em migration separada,
-- em PR próprio, aplicada só depois de o front novo estar no ar.
-- Quem pode o quê NÃO muda: os gatilhos de guarda (orcamentos_guarda_dados, _cancelamento, _saldo, _exclusao, ...) leem o
-- papel do JWT (pode_gerir_venda) e continuam valendo dentro das RPCs. As RPCs só tiram a escrita do cliente e juntam
-- passos que antes eram várias chamadas (e um "desfazer" manual quando a reserva falhava).
-- O autor vem do JWT, nunca de parâmetro.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).

-- Exige usuário logado e devolve o e-mail dele (autor das ações).
create or replace function public.orc_exigir_login() returns text
language plpgsql stable set search_path = public as $$
declare v_claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
begin
  if coalesce(v_claims ->> 'role', '') <> 'authenticated' then
    raise exception 'Entre com seu login para continuar.' using errcode = '42501';
  end if;
  return lower(nullif(v_claims ->> 'email', ''));
end $$;
revoke all on function public.orc_exigir_login() from public, anon, authenticated, service_role;

-- Próximo código ORC-NNNN. A trava transacional serializa quem cria orçamento/sacola ao mesmo tempo.
create or replace function public.orc_codigo_novo() returns text
language plpgsql volatile set search_path = public as $$
declare v_seq int;
begin
  perform pg_advisory_xact_lock(hashtext('orcamentos:codigo'));
  select coalesce(max((substring(codigo from '^ORC-([0-9]+)$'))::int), 0) + 1 into v_seq from orcamentos;
  return 'ORC-' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
end $$;
revoke all on function public.orc_codigo_novo() from public, anon, authenticated, service_role;

-- Mesmas transições de src/lib/orcamentosCore.js (TRANSICOES). EXPIRADO é do cron; DEVOLVIDO, da devolução.
create or replace function public.orc_pode_transitar(p_de text, p_para text) returns boolean
language sql immutable as $$
  select case p_de
    when 'RASCUNHO' then p_para in ('ENVIADO', 'RESERVADO', 'CANCELADO')
    when 'ENVIADO' then p_para in ('RESERVADO', 'VENDIDO', 'CANCELADO', 'EXPIRADO')
    when 'RESERVADO' then p_para in ('VENDIDO', 'CANCELADO', 'EXPIRADO')
    when 'ABERTA' then p_para in ('VENDIDO', 'CANCELADO', 'EXPIRADO')
    when 'VENDIDO' then p_para = 'ENTREGUE'
    else false
  end
$$;

-- Mesma pessoa (igual a mesmoCliente em src/lib/sacolasCore.js): WhatsApp igual se os dois têm; senão, nome igual
-- sem acento, caixa e espaços nas pontas.
create or replace function public.orc_mesmo_cliente(p_nome_a text, p_wa_a text, p_nome_b text, p_wa_b text) returns boolean
language sql immutable set search_path = public as $$
  select case
    when nullif(regexp_replace(coalesce(p_wa_a, ''), '\D', '', 'g'), '') is not null
     and nullif(regexp_replace(coalesce(p_wa_b, ''), '\D', '', 'g'), '') is not null
      then regexp_replace(p_wa_a, '\D', '', 'g') = regexp_replace(p_wa_b, '\D', '', 'g')
    else coalesce(trim(p_nome_b), '') <> ''
     and translate(lower(trim(coalesce(p_nome_a, ''))), 'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc')
       = translate(lower(trim(p_nome_b)), 'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc')
  end
$$;
revoke all on function public.orc_mesmo_cliente(text, text, text, text) from public, anon, authenticated, service_role;

-- Separa 1 item para o cliente na sacola do WhatsApp: soma na sacola escolhida (p_sacola_id) ou cria uma nova (nulo),
-- e reserva todos os itens dela até o prazo. Tudo ou nada: se a reserva falhar, nada fica gravado.
-- p_item é o snapshot montado na tela (preço de precos_efetivos); o piso de preço é checado pelo gatilho de guarda.
create or replace function public.sacola_separar(
  p_item jsonb, p_cliente_nome text, p_cliente_whatsapp text,
  p_sacola_id uuid default null, p_vendedor_whatsapp text default null
) returns public.orcamentos
language plpgsql security definer set search_path = public as $$
declare
  v_ator text := public.orc_exigir_login();
  v_sku text := nullif(trim(p_item ->> 'sku'), '');
  v_wa text := nullif(regexp_replace(coalesce(p_cliente_whatsapp, ''), '\D', '', 'g'), '');
  o orcamentos%rowtype; v_pago numeric; v_tentativa int;
begin
  if jsonb_typeof(p_item) is distinct from 'object' or v_sku is null then
    raise exception 'Item inválido para separar.' using errcode = '22023'; end if;
  if not exists (select 1 from itens where sku = v_sku) then
    raise exception '%: item não encontrado.', v_sku using errcode = 'P0002'; end if;

  if p_sacola_id is not null then
    select * into o from orcamentos where id = p_sacola_id for update;
    if not found or o.origem <> 'whatsapp' or o.status <> 'ABERTA' or (o.validade is not null and o.validade < now()) then
      raise exception 'A sacola escolhida não está mais aberta para este cliente. Escolha de novo.' using errcode = 'P0001'; end if;
    if not public.orc_mesmo_cliente(o.cliente_nome, o.cliente_whatsapp, p_cliente_nome, v_wa) then
      raise exception 'Sacola %: é de outro cliente.', o.codigo using errcode = 'P0001'; end if;
    v_pago := coalesce(o.valor_pago, 0);
    if not exists (select 1 from jsonb_array_elements(o.itens) x where x ->> 'sku' = v_sku) then
      update orcamentos
         set itens = o.itens || jsonb_build_array(p_item),
             total = public.orc_total_itens(o.itens || jsonb_build_array(p_item), o.desconto_pct),
             validade = case when v_pago > 0 then o.validade else now() + interval '3 days' end,   -- com pagamento não vence
             atualizado_em = now()
       where id = o.id returning * into o;
    elsif v_pago <= 0 then
      update orcamentos set validade = now() + interval '3 days', atualizado_em = now() where id = o.id returning * into o;
    end if;
  else
    v_pago := 0;
    -- o código vem de orc_codigo_novo; outro caminho (cron, service_role) pode ter usado o mesmo: tenta de novo
    for v_tentativa in 1..3 loop
      begin
        insert into orcamentos (codigo, slug, status, origem, itens, desconto_pct, total, validade, criado_por,
                                cliente_nome, cliente_whatsapp, vendedor_whatsapp)
          values (public.orc_codigo_novo(), substr(replace(gen_random_uuid()::text, '-', ''), 1, 20), 'ABERTA', 'whatsapp',
                  jsonb_build_array(p_item), 0, public.orc_total_itens(jsonb_build_array(p_item), 0), now() + interval '3 days', v_ator,
                  nullif(trim(p_cliente_nome), ''), v_wa, nullif(regexp_replace(coalesce(p_vendedor_whatsapp, ''), '\D', '', 'g'), ''))
          returning * into o;
        exit;
      exception when unique_violation then
        if v_tentativa = 3 then raise; end if;
      end;
    end loop;
  end if;

  -- a validade da sacola vale para todos os itens dela
  perform public.reservar_itens(array(select x ->> 'sku' from jsonb_array_elements(o.itens) x), 'whatsapp', 'sacola',
                                o.codigo, case when v_pago > 0 then null else o.validade end, v_ator);
  return o;
end $$;
revoke all on function public.sacola_separar(jsonb, text, text, uuid, text) from public, anon, service_role;
grant execute on function public.sacola_separar(jsonb, text, text, uuid, text) to authenticated;

-- Orçamento novo (RASCUNHO, validade de 48 h). p_itens: snapshot [{sku, produto, marca, preco, estado}].
create or replace function public.orcamento_criar(
  p_itens jsonb, p_cliente_nome text default null, p_cliente_whatsapp text default null, p_desconto_pct numeric default 0,
  p_vendedor_nome text default null, p_vendedor_whatsapp text default null
) returns public.orcamentos
language plpgsql security definer set search_path = public as $$
declare v_ator text := public.orc_exigir_login(); v_pct numeric := least(90, greatest(0, coalesce(p_desconto_pct, 0))); o orcamentos%rowtype; v_tentativa int;
begin
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Orçamento sem itens.' using errcode = '22023'; end if;
  for v_tentativa in 1..3 loop   -- colisão de código com outro caminho: tenta de novo
    begin
      insert into orcamentos (codigo, slug, status, itens, desconto_pct, total, cliente_nome, cliente_whatsapp,
                              vendedor_nome, vendedor_whatsapp, validade, criado_por)
        values (public.orc_codigo_novo(), substr(replace(gen_random_uuid()::text, '-', ''), 1, 20), 'RASCUNHO', p_itens, v_pct,
                public.orc_total_itens(p_itens, v_pct), nullif(trim(p_cliente_nome), ''),
                nullif(regexp_replace(coalesce(p_cliente_whatsapp, ''), '\D', '', 'g'), ''), nullif(trim(p_vendedor_nome), ''),
                nullif(regexp_replace(coalesce(p_vendedor_whatsapp, ''), '\D', '', 'g'), ''), now() + interval '48 hours', v_ator)
        returning * into o;
      exit;
    exception when unique_violation then
      if v_tentativa = 3 then raise; end if;
    end;
  end loop;
  return o;
end $$;
revoke all on function public.orcamento_criar(jsonb, text, text, numeric, text, text) from public, anon, service_role;
grant execute on function public.orcamento_criar(jsonb, text, text, numeric, text, text) to authenticated;

-- Muda a etapa de um orçamento/sacola com os efeitos de cada uma, numa transação:
--   ENVIADO · RESERVADO (reserva os itens por 48 h, tudo ou nada) · CANCELADO (libera as reservas)
--   VENDIDO (baixar_vendas com o desconto rateado por item + libera as reservas) · ENTREGUE (marca cada item entregue).
-- p_canal: canal da venda em VENDIDO (padrão "B2C / Venda direta"; a sacola do WhatsApp manda "WhatsApp").
create or replace function public.orcamento_transicao(p_id uuid, p_para text, p_canal text default null)
returns public.orcamentos
language plpgsql security definer set search_path = public as $$
declare v_ator text := public.orc_exigir_login(); o orcamentos%rowtype; v_sku text;
begin
  select * into o from orcamentos where id = p_id for update;
  if not found then raise exception 'Orçamento não encontrado.' using errcode = 'P0002'; end if;
  if p_para not in ('ENVIADO', 'RESERVADO', 'CANCELADO', 'VENDIDO', 'ENTREGUE') or not public.orc_pode_transitar(o.status, p_para) then
    raise exception 'Orçamento %: % → % não é permitido.', o.codigo, o.status, coalesce(p_para, '(vazio)') using errcode = 'P0001'; end if;

  if p_para = 'RESERVADO' then
    perform public.reservar_itens(array(select x ->> 'sku' from jsonb_array_elements(o.itens) x), 'direto', 'sacola',
                                  o.codigo, now() + interval '48 hours', v_ator);
    update orcamentos set status = 'RESERVADO', validade = now() + interval '48 hours', atualizado_em = now()
     where id = o.id returning * into o;
  elsif p_para = 'VENDIDO' then
    perform public.baixar_vendas(public.orc_valores_por_item(o.itens, o.desconto_pct),
                                 coalesce(nullif(trim(p_canal), ''), 'B2C / Venda direta'), o.codigo, o.cliente_nome, v_ator);
    update orcamentos set status = 'VENDIDO', atualizado_em = now() where id = o.id returning * into o;
    perform public.liberar_reserva('sacola', o.codigo);
  elsif p_para = 'CANCELADO' then
    update orcamentos set status = 'CANCELADO', atualizado_em = now() where id = o.id returning * into o;
    perform public.liberar_reserva('sacola', o.codigo);
  elsif p_para = 'ENTREGUE' then
    for v_sku in select x ->> 'sku' from jsonb_array_elements(o.itens) x where x ->> 'sku' is not null loop
      perform public.marcar_entregue(v_sku, v_ator);
    end loop;
    update orcamentos set status = 'ENTREGUE', entregue_em = now(), atualizado_em = now() where id = o.id returning * into o;
  else
    update orcamentos set status = p_para, atualizado_em = now() where id = o.id returning * into o;
  end if;
  return o;
end $$;
revoke all on function public.orcamento_transicao(uuid, text, text) from public, anon, service_role;
grant execute on function public.orcamento_transicao(uuid, text, text) to authenticated;

-- ROLLBACK (manual; só depois de reverter o front para a escrita direta e enquanto a revogação da escrita direta não foi aplicada):
--   drop function if exists public.orcamento_transicao(uuid, text, text);
--   drop function if exists public.orcamento_criar(jsonb, text, text, numeric, text, text);
--   drop function if exists public.sacola_separar(jsonb, text, text, uuid, text);
--   drop function if exists public.orc_pode_transitar(text, text);
--   drop function if exists public.orc_mesmo_cliente(text, text, text, text);
--   drop function if exists public.orc_codigo_novo();
--   drop function if exists public.orc_exigir_login();
