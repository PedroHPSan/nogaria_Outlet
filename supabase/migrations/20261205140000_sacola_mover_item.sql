-- Mover item entre sacolas do WhatsApp abertas (cliente com mais de uma negociação), inclusive separando numa sacola nova.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).
--
-- Regras (decididas com Pedro em 2026-12-05):
--  · Só gestor de venda logado (gestores_venda: Bárbara, Valentina e Pedro). service_role/anon não executam.
--  · Só entre sacolas do WhatsApp ABERTAS e dentro do prazo. Venda concluída/vencida não é mexida.
--  · Se a origem tem pagamento e o novo total ficaria abaixo do recebido, recusa (estorne antes). Dinheiro não se move.
--  · O item leva o snapshot como está (preço/campanha negociados); o desconto % é o da sacola de destino.
--  · A reserva só troca de sacola (nunca é liberada no caminho) e passa a valer pelo prazo do destino.
--  · p_destino nulo = sacola nova para o mesmo cliente. Origem que fica sem item vira CANCELADO.
--  · Plano de parcelas não é apagado: a tela já avisa quando a soma deixa de bater com o total.
--  · Depende de 20261205120000 (orc_total_dos_itens).
create or replace function public.sacola_mover_item(p_origem uuid, p_sku text, p_destino uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a orcamentos%rowtype; b orcamentos%rowtype; v_ator text; v_item jsonb; v_restantes jsonb;
        v_total_a numeric; v_pago_a numeric; v_pago_b numeric := 0; v_criada boolean := false; v_vazia boolean; v_seq int;
begin
  if coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') <> 'authenticated'
     or not public.pode_gerir_venda() then
    raise exception 'Só Bárbara, Valentina e Pedro podem mover itens entre sacolas.' using errcode = '42501';
  end if;
  v_ator := lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email');
  if p_destino = p_origem then raise exception 'Escolha uma sacola diferente da origem.' using errcode = 'P0001'; end if;

  perform 1 from orcamentos where id in (p_origem, p_destino) order by id for update;  -- ordem fixa evita deadlock
  select * into a from orcamentos where id = p_origem;
  if not found then raise exception 'Sacola de origem não encontrada.' using errcode = 'P0002'; end if;
  if a.origem <> 'whatsapp' or a.status <> 'ABERTA' or a.validade <= now() then
    raise exception 'Sacola %: só sacola a pagar e dentro do prazo tem item movido.', a.codigo using errcode = 'P0001'; end if;
  select e into v_item from jsonb_array_elements(a.itens) e where e->>'sku' = p_sku limit 1;
  if v_item is null then raise exception '%: não está na sacola %.', p_sku, a.codigo using errcode = 'P0001'; end if;

  perform pg_advisory_xact_lock(hashtext('item:' || p_sku));
  if not exists (select 1 from reservas where sku = p_sku and status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = a.codigo) then
    raise exception '%: sem reserva ativa na sacola %. Estenda o prazo da sacola e tente de novo.', p_sku, a.codigo using errcode = 'P0001'; end if;

  select coalesce(jsonb_agg(e order by n), '[]'::jsonb) into v_restantes
    from jsonb_array_elements(a.itens) with ordinality as t(e, n) where e->>'sku' <> p_sku;
  v_vazia := jsonb_array_length(v_restantes) = 0;
  v_total_a := orc_total_dos_itens(v_restantes, a.desconto_pct);
  select coalesce(sum(valor), 0) into v_pago_a from orcamento_pagamentos where orcamento_id = a.id and estornado_em is null;
  if v_pago_a > v_total_a + 0.004 then
    raise exception 'Sacola %: já foram recebidos R$ % e o novo total seria R$ %. Estorne o excedente antes de mover o item.',
      a.codigo, to_char(v_pago_a, 'FM999G990D00'), to_char(v_total_a, 'FM999G990D00') using errcode = 'P0001';
  end if;

  if p_destino is null then
    if v_vazia then raise exception '%: é o único item da sacola %; não há o que separar.', p_sku, a.codigo using errcode = 'P0001'; end if;
    for tentativa in 1..3 loop
      select coalesce(max((substring(codigo from '^ORC-([0-9]+)$'))::int), 0) + 1 into v_seq from orcamentos;
      begin
        insert into orcamentos (codigo, slug, status, origem, itens, desconto_pct, total, validade, criado_por,
                                cliente_nome, cliente_whatsapp, vendedor_nome, vendedor_whatsapp)
          values ('ORC-' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0'),
                  substr(replace(gen_random_uuid()::text, '-', ''), 1, 20), 'ABERTA', 'whatsapp', '[]'::jsonb,
                  a.desconto_pct, 0, case when v_pago_a > 0 then now() + interval '3 days' else a.validade end, v_ator,
                  a.cliente_nome, a.cliente_whatsapp, a.vendedor_nome, a.vendedor_whatsapp)
          returning * into b;
        v_criada := true;
        exit;
      exception when unique_violation then
        if tentativa = 3 then raise; end if;
      end;
    end loop;
  else
    select * into b from orcamentos where id = p_destino;
    if not found then raise exception 'Sacola de destino não encontrada.' using errcode = 'P0002'; end if;
    if b.origem <> 'whatsapp' or b.status <> 'ABERTA' or b.validade <= now() then
      raise exception 'Sacola %: o destino precisa ser uma sacola a pagar e dentro do prazo.', b.codigo using errcode = 'P0001'; end if;
    if exists (select 1 from jsonb_array_elements(b.itens) e where e->>'sku' = p_sku) then
      raise exception '%: já está na sacola %.', p_sku, b.codigo using errcode = 'P0001'; end if;
    select coalesce(sum(valor), 0) into v_pago_b from orcamento_pagamentos where orcamento_id = b.id and estornado_em is null;
  end if;

  update orcamentos set itens = b.itens || jsonb_build_array(v_item),
         total = orc_total_dos_itens(b.itens || jsonb_build_array(v_item), b.desconto_pct), atualizado_em = now()
   where id = b.id returning * into b;

  update reservas set origem_ref = b.codigo, expira_em = case when v_pago_b > 0 then null else b.validade end
   where sku = p_sku and status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = a.codigo;
  update itens set reservado_por_orc = b.codigo where sku = p_sku and reservado_por_orc = a.codigo;  -- resíduo legado

  update orcamentos set itens = v_restantes, total = v_total_a, atualizado_em = now(),
         status = case when v_vazia then 'CANCELADO' else status end
   where id = a.id;

  insert into eventos (sku, acao, usuario, detalhe)
    values (p_sku, 'sacola:movida', v_ator, 'da sacola ' || a.codigo || ' para ' || b.codigo || case when v_criada then ' (nova)' else '' end);

  return jsonb_build_object('sku', p_sku, 'origem', a.codigo, 'destino', b.codigo, 'destino_id', b.id,
    'criada', v_criada, 'origem_cancelada', v_vazia, 'total_origem', v_total_a, 'total_destino', b.total);
end $$;
revoke all on function public.sacola_mover_item(uuid, text, uuid) from public, anon, service_role;
grant execute on function public.sacola_mover_item(uuid, text, uuid) to authenticated;

-- ROLLBACK (manual):
--   drop function if exists public.sacola_mover_item(uuid, text, uuid);
