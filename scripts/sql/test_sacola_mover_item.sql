-- Mover item entre sacolas (20261205140000). JWT simulado com set_config('request.jwt.claims') + set role authenticated.
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;

insert into itens (sku, produto, status, preco_ideal) values
  ('M1','A','PRONTO',100),('M2','B','PRONTO',50),('M3','C','PRONTO',30),('M4','D','PRONTO',100),('M5','E','PRONTO',40),
  ('M6','F','PRONTO',10),('M7','G','PRONTO',20);
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome, desconto_pct) values
  ('ORC-0001','m1','ABERTA','[{"sku":"M1","preco":100},{"sku":"M2","preco":50},{"sku":"M3","preco":30}]',180, now()+interval '1 day','whatsapp','Ana',0),
  ('ORC-0002','m2','ABERTA','[{"sku":"M4","preco":100}]',90, now()+interval '5 days','whatsapp','Ana',10),
  ('ORC-0003','m3','ABERTA','[{"sku":"M5","preco":40}]',40, now()+interval '2 days','whatsapp','Bia',0),
  ('ORC-0004','m4','ABERTA','[{"sku":"M6","preco":10},{"sku":"M7","preco":20}]',30, now()-interval '1 day','whatsapp','Caio',0);
select reservar_itens(array['M1','M2','M3'], 'whatsapp', 'sacola', 'ORC-0001', now()+interval '1 day', 'sistema');
select reservar_itens(array['M4'], 'whatsapp', 'sacola', 'ORC-0002', now()+interval '5 days', 'sistema');
select reservar_itens(array['M5'], 'whatsapp', 'sacola', 'ORC-0003', now()+interval '2 days', 'sistema');
select pagamento_registrar((select id from orcamentos where codigo='ORC-0001'), 140, 'Pix', null, null, null, 'm1-a', now(), 'sistema') is not null;

-- ---- quem NÃO pode ---------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"operador@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; begin
  begin perform sacola_mover_item((select id from orcamentos where codigo='ORC-0001'), 'M3', (select id from orcamentos where codigo='ORC-0002'));
  exception when others then m := sqlerrm; end;
  insert into res values ('operador não move item', m like '%podem mover%', m);
end $$;
reset role;
insert into res select 'anon e service_role não executam',
  not has_function_privilege('anon','sacola_mover_item(uuid,text,uuid)','execute')
  and not has_function_privilege('service_role','sacola_mover_item(uuid,text,uuid)','execute'), null;

-- ---- gestor ----------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; r jsonb;
  s1 uuid := (select id from orcamentos where codigo='ORC-0001'); s2 uuid := (select id from orcamentos where codigo='ORC-0002');
  s3 uuid := (select id from orcamentos where codigo='ORC-0003'); s4 uuid := (select id from orcamentos where codigo='ORC-0004');
begin
  begin perform sacola_mover_item(s1, 'M2', s2); exception when others then m := sqlerrm; end;
  insert into res values ('pago 140 > novo total 130: recusado', m like '%Estorne o excedente%', m); m := null;
  begin perform sacola_mover_item(s1, 'M4', s2); exception when others then m := sqlerrm; end;
  insert into res values ('item que não é da origem: recusado', m like '%não está na sacola%', m); m := null;
  begin perform sacola_mover_item(s1, 'M3', s1); exception when others then m := sqlerrm; end;
  insert into res values ('destino igual à origem: recusado', m like '%diferente%', m); m := null;
  begin perform sacola_mover_item(s1, 'M3', s4); exception when others then m := sqlerrm; end;
  insert into res values ('destino vencido: recusado', m like '%dentro do prazo%', m); m := null;
  begin perform sacola_mover_item(s3, 'M5', null); exception when others then m := sqlerrm; end;
  insert into res values ('único item não vira sacola nova', m like '%único item%', m); m := null;

  r := sacola_mover_item(s1, 'M3', s2);  -- 180 → 150 (>= 140 pago); destino com 10%: 130 → 117
  insert into res values ('move M3: totais das duas sacolas', (r->>'total_origem')::numeric = 150 and (r->>'total_destino')::numeric = 117, r::text);
  r := sacola_mover_item(s3, 'M5', s1);  -- último item, sem pagamento: origem cancelada; destino pago: sem prazo
  insert into res values ('último item cancela a origem', (r->>'origem_cancelada')::boolean, r::text);
  r := sacola_mover_item(s1, 'M2', null);  -- 190 → 140 = pago: separa em sacola nova
  insert into res values ('separa em sacola nova', (r->>'criada')::boolean and r->>'destino' = 'ORC-0005' and (r->>'total_origem')::numeric = 140, r::text);
end $$;
reset role;
insert into res select 'itens migrados no snapshot',
  (select itens @> '[{"sku":"M3","preco":30}]' and jsonb_array_length(itens) = 2 from orcamentos where codigo='ORC-0002')
  and (select status = 'CANCELADO' and itens = '[]'::jsonb and total = 0 from orcamentos where codigo='ORC-0003'), null;
insert into res select 'M3: reserva aponta para o destino com o prazo dele',
  (select r.origem_ref = 'ORC-0002' and r.expira_em = o.validade from reservas r, orcamentos o where r.sku='M3' and r.status='ATIVA' and o.codigo='ORC-0002'), null;
insert into res select 'M5: destino com pagamento deixa a reserva sem prazo',
  (select origem_ref = 'ORC-0001' and expira_em is null from reservas where sku='M5' and status='ATIVA'), null;
insert into res select 'M2: sacola nova sem pagamento ganha prazo de 3 dias e mesmo cliente',
  (select o.cliente_nome = 'Ana' and o.validade between now()+interval '2 days' and now()+interval '4 days' and r.expira_em = o.validade
     from reservas r join orcamentos o on o.codigo = r.origem_ref where r.sku='M2' and r.status='ATIVA'), null;
insert into res select 'trilha em eventos com o autor do JWT',
  (select count(*) = 3 and bool_and(usuario = 'financeiro@nogaria.com.br') from eventos where acao = 'sacola:movida'), null;

select case when ok then 'PASS' else 'FAIL' end, teste, case when ok then '' else coalesce(detalhe, '') end from res;
