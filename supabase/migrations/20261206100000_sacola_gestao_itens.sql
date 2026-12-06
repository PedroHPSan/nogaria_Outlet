-- Gestão de sacola pelo gestor (Bárbara, Valentina e Pedro): cancelar, tirar item, mover item de sacola vencida e reabrir.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).
--
-- Por quê (2026-12-06): "Cancelar" de sacola vencida falhava no navegador (a transição EXPIRADO → CANCELADO não existia) e
-- "Reabrir" era recusado sem saída quando um item já tinha sido separado em outra sacola. Agora tudo que muda status e
-- reserva acontece numa transação no banco, e a regra de quem pode fica aqui, não só na tela.
--
-- Regras (decididas com Pedro em 2026-12-06):
--  · sacola_cancelar, sacola_tirar_item e reabrir (EXPIRADO → ABERTA): só gestor logado. Estender (ABERTA) segue para todos.
--  · Cancelar: sacola do WhatsApp ABERTA ou EXPIRADO, sem recebimento ativo (estorne antes). Libera as reservas DESTA sacola.
--  · Tirar item: ABERTA ou EXPIRADO; libera só a reserva do item nesta sacola; recusa se o recebido passar do novo total;
--    o último item cancela a sacola.
--  · Mover: além de ABERTA no prazo, aceita origem EXPIRADO — o item é reservado de novo para o destino (recusa se já
--    estiver separado em outra sacola, vendido, ou separado pelo bot para outro WhatsApp).
--  · Reabrir com item indisponível: recusa e lista TODOS os itens que impedem e onde estão. Nada muda.
--  · Depende de 20261205120000 (orc_total_dos_itens) e 20261205140000 (sacola_mover_item).

create or replace function public.sacola_exigir_gestor(p_acao text) returns text
language plpgsql stable security definer set search_path = public as $$
begin
  if coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') <> 'authenticated'
     or not public.pode_gerir_venda() then
    raise exception 'Só Bárbara, Valentina e Pedro podem %.', p_acao using errcode = '42501';
  end if;
  return lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email');
end $$;
revoke all on function public.sacola_exigir_gestor(text) from public, anon, service_role;
grant execute on function public.sacola_exigir_gestor(text) to authenticated;

-- Itens da sacola que não podem voltar a ser reservados para ela: "SKU (motivo)", um por item. Vazio = todos livres.
create or replace function public.sacola_itens_indisponiveis(p_id uuid) returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(x.sku || ' (' || x.motivo || ')' order by x.sku), '{}')
    from (select e->>'sku' as sku,
                 case when it.sku is null then 'item não encontrado'
                      when it.status::text in ('VENDIDO', 'ENTREGUE') then 'vendido' || coalesce(' em ' || nullif(it.pedido_ref, ''), '')
                      when it.status::text = 'DESCARTE' then 'descartado'
                      when r.origem_tipo = 'sacola' then 'está na sacola ' || r.origem_ref
                      when r.origem_tipo in ('carrinho_wa', 'interesse')
                           and (wa.n = '' or r.criado_por is distinct from 'wa:' || wa.n) then 'separado pelo bot para outro cliente'
                      when r.id is not null and r.origem_tipo not in ('carrinho_wa', 'interesse') then 'separado em ' || coalesce(r.origem_ref, r.origem_tipo)
                 end as motivo
            from orcamentos o
            cross join lateral (select regexp_replace(coalesce(o.cliente_whatsapp, ''), '\D', '', 'g') as n) wa
            cross join lateral jsonb_array_elements(o.itens) e
            left join itens it on it.sku = e->>'sku'
            left join lateral (select * from reservas rs where rs.sku = e->>'sku' and rs.status = 'ATIVA'
                                 and (rs.expira_em is null or rs.expira_em > now())
                                 and not (rs.origem_tipo = 'sacola' and rs.origem_ref = o.codigo) limit 1) r on true
           where o.id = p_id) x
   where x.motivo is not null
$$;
revoke all on function public.sacola_itens_indisponiveis(uuid) from public, anon, service_role;
grant execute on function public.sacola_itens_indisponiveis(uuid) to authenticated;

create or replace function public.sacola_cancelar(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; v_ator text; v_pago numeric; v_liberadas int;
begin
  v_ator := public.sacola_exigir_gestor('cancelar sacola');
  select * into o from orcamentos where id = p_id for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.origem <> 'whatsapp' or o.status not in ('ABERTA', 'EXPIRADO') then
    raise exception 'Sacola %: só sacola a pagar ou vencida pode ser cancelada (está %).', o.codigo, o.status using errcode = 'P0001'; end if;
  select coalesce(sum(valor), 0) into v_pago from orcamento_pagamentos where orcamento_id = o.id and estornado_em is null;
  if v_pago > 0 then
    raise exception 'Sacola %: já há R$ % recebido. Estorne os pagamentos antes de cancelar.', o.codigo, to_char(v_pago, 'FM999G990D00') using errcode = 'P0001'; end if;

  update reservas set status = 'LIBERADA' where status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = o.codigo;
  get diagnostics v_liberadas = row_count;
  update itens set reservado_ate = null, reservado_por_orc = null where reservado_por_orc = o.codigo;  -- resíduo legado
  update orcamentos set status = 'CANCELADO', atualizado_em = now() where id = o.id;
  insert into eventos (sku, acao, usuario, detalhe)
    select e->>'sku', 'sacola:cancelada', v_ator, 'sacola ' || o.codigo || ' cancelada (estava ' || o.status || ')'
      from jsonb_array_elements(o.itens) e where e->>'sku' is not null;
  return jsonb_build_object('codigo', o.codigo, 'de', o.status, 'reservas_liberadas', v_liberadas);
end $$;
revoke all on function public.sacola_cancelar(uuid) from public, anon, service_role;
grant execute on function public.sacola_cancelar(uuid) to authenticated;

create or replace function public.sacola_tirar_item(p_id uuid, p_sku text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; v_ator text; v_restantes jsonb; v_total numeric; v_pago numeric; v_vazia boolean;
begin
  v_ator := public.sacola_exigir_gestor('tirar item da sacola');
  select * into o from orcamentos where id = p_id for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.origem <> 'whatsapp' or o.status not in ('ABERTA', 'EXPIRADO') then
    raise exception 'Sacola %: só sacola a pagar ou vencida tem item tirado (está %).', o.codigo, o.status using errcode = 'P0001'; end if;
  if not exists (select 1 from jsonb_array_elements(o.itens) e where e->>'sku' = p_sku) then
    raise exception '%: não está na sacola %.', p_sku, o.codigo using errcode = 'P0001'; end if;

  select coalesce(jsonb_agg(e order by n), '[]'::jsonb) into v_restantes
    from jsonb_array_elements(o.itens) with ordinality as t(e, n) where e->>'sku' <> p_sku;
  v_vazia := jsonb_array_length(v_restantes) = 0;
  v_total := orc_total_dos_itens(v_restantes, o.desconto_pct);
  select coalesce(sum(valor), 0) into v_pago from orcamento_pagamentos where orcamento_id = o.id and estornado_em is null;
  if v_pago > v_total + 0.004 then
    raise exception 'Sacola %: já foram recebidos R$ % e o novo total seria R$ %. Estorne o excedente antes de tirar o item.',
      o.codigo, to_char(v_pago, 'FM999G990D00'), to_char(v_total, 'FM999G990D00') using errcode = 'P0001'; end if;

  perform pg_advisory_xact_lock(hashtext('item:' || p_sku));
  update reservas set status = 'LIBERADA' where status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = o.codigo and sku = p_sku;
  update itens set reservado_ate = null, reservado_por_orc = null where sku = p_sku and reservado_por_orc = o.codigo;
  update orcamentos set itens = v_restantes, total = v_total, atualizado_em = now(),
         status = case when v_vazia then 'CANCELADO' else status end
   where id = o.id;
  insert into eventos (sku, acao, usuario, detalhe)
    values (p_sku, 'sacola:item_tirado', v_ator, 'tirado da sacola ' || o.codigo || case when v_vazia then ' (sacola cancelada)' else '' end);
  return jsonb_build_object('codigo', o.codigo, 'sku', p_sku, 'total', v_total, 'cancelada', v_vazia);
end $$;
revoke all on function public.sacola_tirar_item(uuid, text) from public, anon, service_role;
grant execute on function public.sacola_tirar_item(uuid, text) to authenticated;

-- Reabrir (EXPIRADO) só gestor; estender (ABERTA) qualquer login. Recusa listando TODOS os itens indisponíveis.
-- Sacola com recebimento não vence: as reservas ficam sem prazo (expira_em nulo), como em pagamento_registrar.
create or replace function public.renovar_sacola(p_id uuid, p_dias integer, p_user text default null)
returns public.orcamentos language plpgsql security definer set search_path = public as $$
declare o orcamentos%rowtype; v_validade timestamptz; v_sku text; v_bloq text[]; v_pago numeric; v_ator text;
begin
  if p_dias not in (1, 3, 7, 15, 30) then raise exception 'Prazo inválido.' using errcode = 'P0001'; end if;
  select * into o from orcamentos where id = p_id for update;
  if not found then raise exception 'Sacola não encontrada.' using errcode = 'P0002'; end if;
  if o.status not in ('ABERTA', 'EXPIRADO') then
    raise exception 'Só sacola a pagar pode ser reaberta ou estendida.' using errcode = 'P0001';
  end if;
  select coalesce(sum(valor), 0) into v_pago from orcamento_pagamentos where orcamento_id = o.id and estornado_em is null;
  -- vencida de fato (o cron só marca EXPIRADO a cada 2 min): "estender" uma ABERTA sem pagamento e fora do prazo é reabrir
  if o.status = 'EXPIRADO' or (v_pago = 0 and o.validade <= now()) then
    perform public.sacola_exigir_gestor('reabrir sacola vencida'); end if;
  -- autor da reserva vem do login, não do parâmetro (p_user só vale para chamada de serviço, sem JWT)
  v_ator := coalesce(lower(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email'), p_user);
  if jsonb_array_length(o.itens) = 0 then raise exception 'Sacola %: não tem itens; cancele em vez de reabrir.', o.codigo using errcode = 'P0001'; end if;
  for v_sku in select distinct x->>'sku' from jsonb_array_elements(o.itens) x order by 1 loop
    perform pg_advisory_xact_lock(hashtext('item:' || v_sku));
  end loop;
  v_bloq := public.sacola_itens_indisponiveis(p_id);
  if cardinality(v_bloq) > 0 then
    raise exception 'Sacola %: não dá para % — %. Tire ou mova esses itens e tente de novo.',
      o.codigo, case when o.status = 'EXPIRADO' then 'reabrir' else 'estender' end, array_to_string(v_bloq, '; ') using errcode = 'P0001';
  end if;
  v_validade := now() + make_interval(days => p_dias);
  perform reservar_itens(array(select x->>'sku' from jsonb_array_elements(o.itens) x),
                         'whatsapp', 'sacola', o.codigo, case when v_pago > 0 then null else v_validade end, v_ator);
  update orcamentos set status = 'ABERTA', validade = v_validade, atualizado_em = now()
   where id = p_id returning * into o;
  return o;
end $$;
revoke all on function public.renovar_sacola(uuid, integer, text) from public, anon;
grant execute on function public.renovar_sacola(uuid, integer, text) to authenticated, service_role;

-- Mover: igual a 20261205140000, mais origem EXPIRADO (o item é reservado de novo para o destino).
create or replace function public.sacola_mover_item(p_origem uuid, p_sku text, p_destino uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a orcamentos%rowtype; b orcamentos%rowtype; v_ator text; v_item jsonb; v_restantes jsonb;
        v_total_a numeric; v_pago_a numeric; v_pago_b numeric := 0; v_criada boolean := false; v_vazia boolean; v_seq int;
        v_vencida boolean;
begin
  v_ator := public.sacola_exigir_gestor('mover itens entre sacolas');
  if p_destino = p_origem then raise exception 'Escolha uma sacola diferente da origem.' using errcode = 'P0001'; end if;

  perform 1 from orcamentos where id in (p_origem, p_destino) order by id for update;  -- ordem fixa evita deadlock
  select * into a from orcamentos where id = p_origem;
  if not found then raise exception 'Sacola de origem não encontrada.' using errcode = 'P0002'; end if;
  v_vencida := a.status = 'EXPIRADO';
  if a.origem <> 'whatsapp' or not (v_vencida or (a.status = 'ABERTA' and a.validade > now())) then
    raise exception 'Sacola %: só sacola a pagar (no prazo) ou vencida tem item movido.', a.codigo using errcode = 'P0001'; end if;
  select e into v_item from jsonb_array_elements(a.itens) e where e->>'sku' = p_sku limit 1;
  if v_item is null then raise exception '%: não está na sacola %.', p_sku, a.codigo using errcode = 'P0001'; end if;

  perform pg_advisory_xact_lock(hashtext('item:' || p_sku));
  if not v_vencida and not exists (select 1 from reservas where sku = p_sku and status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = a.codigo) then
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
                  a.desconto_pct, 0, case when v_pago_a > 0 or v_vencida then now() + interval '3 days' else a.validade end, v_ator,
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

  if v_vencida then  -- origem vencida não segura o item: reserva nova para o destino (recusa se separado/vendido em outro lugar)
    -- separação do bot só passa para a sacola do mesmo WhatsApp (mesma regra do reabrir)
    if exists (select 1 from reservas rs where rs.sku = p_sku and rs.status = 'ATIVA' and rs.origem_tipo in ('carrinho_wa', 'interesse')
                 and (regexp_replace(coalesce(b.cliente_whatsapp, ''), '\D', '', 'g') = ''
                      or rs.criado_por is distinct from 'wa:' || regexp_replace(coalesce(b.cliente_whatsapp, ''), '\D', '', 'g'))) then
      raise exception '%: separado pelo bot para outro cliente.', p_sku using errcode = 'P0001'; end if;
    perform reservar_item(p_sku, 'whatsapp', 'sacola', b.codigo, case when v_pago_b > 0 then null else b.validade end, v_ator);
  else
    update reservas set origem_ref = b.codigo, expira_em = case when v_pago_b > 0 then null else b.validade end
     where sku = p_sku and status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = a.codigo;
  end if;
  update itens set reservado_por_orc = b.codigo where sku = p_sku and reservado_por_orc = a.codigo;  -- resíduo legado

  update orcamentos set itens = v_restantes, total = v_total_a, atualizado_em = now(),
         status = case when v_vazia then 'CANCELADO' else status end
   where id = a.id;

  insert into eventos (sku, acao, usuario, detalhe)
    values (p_sku, 'sacola:movida', v_ator, 'da sacola ' || a.codigo || case when v_vencida then ' (vencida)' else '' end
                                            || ' para ' || b.codigo || case when v_criada then ' (nova)' else '' end);

  return jsonb_build_object('sku', p_sku, 'origem', a.codigo, 'destino', b.codigo, 'destino_id', b.id,
    'criada', v_criada, 'origem_cancelada', v_vazia, 'total_origem', v_total_a, 'total_destino', b.total);
end $$;
revoke all on function public.sacola_mover_item(uuid, text, uuid) from public, anon, service_role;
grant execute on function public.sacola_mover_item(uuid, text, uuid) to authenticated;

-- ROLLBACK (manual):
--   drop function if exists public.sacola_cancelar(uuid);
--   drop function if exists public.sacola_tirar_item(uuid, text);
--   drop function if exists public.sacola_itens_indisponiveis(uuid);
--   recriar renovar_sacola de 20261103120000 e sacola_mover_item de 20261205140000;
--   drop function if exists public.sacola_exigir_gestor(text);
