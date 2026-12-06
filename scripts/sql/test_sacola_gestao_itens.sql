-- Gestão de sacola pelo gestor (20261206100000): cancelar, tirar item, mover de sacola vencida e reabrir.
-- JWT simulado com set_config('request.jwt.claims') + set role authenticated. Cenários do dia a dia da venda no WhatsApp.
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
-- montagem como gestor (as travas de 20261124150000 valem para qualquer papel sem JWT de gestor)
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);

insert into itens (sku, produto, status, preco_ideal) values
  ('G1','A','PRONTO',10),('G2','B','PRONTO',20),('G3','C','PRONTO',30),('G4','D','PRONTO',30),('G5','E','PRONTO',20),
  ('G6','F','VENDIDO',40),('G7','G','PRONTO',50),('G8','H','PRONTO',60),('G9','I','PRONTO',15),('G10','J','PRONTO',25),
  ('G11','K','PRONTO',35),('G12','L','PRONTO',45),('G13','M','PRONTO',12),('G14','N','PRONTO',18),('G15','O','PRONTO',22),('G16','P','PRONTO',33);
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome, desconto_pct) values
  ('ORC-0001','g1','EXPIRADO','[{"sku":"G1","preco":10},{"sku":"G2","preco":20}]',30, now()-interval '2 days','whatsapp','Ana',0),
  ('ORC-0002','g2','ABERTA','[{"sku":"G2","preco":20}]',20, now()+interval '2 days','whatsapp','Ana',0),
  ('ORC-0003','g3','EXPIRADO','[{"sku":"G3","preco":30}]',30, now()-interval '1 day','whatsapp','Bia',0),
  ('ORC-0004','g4','ABERTA','[{"sku":"G4","preco":30},{"sku":"G5","preco":20}]',50, now()+interval '1 day','whatsapp','Caio',0),
  ('ORC-0005','g5','EXPIRADO','[{"sku":"G6","preco":40},{"sku":"G3","preco":30}]',70, now()-interval '3 days','whatsapp','Dani',0),
  ('ORC-0006','g6','ABERTA','[{"sku":"G7","preco":50}]',50, now()+interval '1 day','whatsapp','Eva',0),
  ('ORC-0007','g7','EXPIRADO','[{"sku":"G8","preco":60}]',60, now()-interval '1 day','whatsapp','Fábio',0),
  ('ORC-0008','g8','EXPIRADO','[{"sku":"G9","preco":15},{"sku":"G10","preco":25}]',40, now()-interval '1 day','whatsapp','Ana',0),
  ('ORC-0009','g9','EXPIRADO','[{"sku":"G2","preco":20}]',20, now()-interval '1 day','whatsapp','Gil',0),
  ('ORC-0010','g10','EXPIRADO','[{"sku":"G11","preco":35}]',35, now()-interval '1 day','whatsapp','Hugo',0),
  ('ORC-0011','g11','EXPIRADO','[{"sku":"G12","preco":45}]',45, now()-interval '1 day','whatsapp','Iris',0),
  ('ORC-0012','g12','EXPIRADO','[{"sku":"G13","preco":12},{"sku":"G14","preco":18}]',30, now()-interval '4 days','whatsapp','Joana',0),
  ('ORC-0020','g20','EXPIRADO','[{"sku":"G15","preco":22}]',22, now()-interval '1 day','whatsapp','Kátia',0),
  ('ORC-0021','g21','EXPIRADO','[{"sku":"G16","preco":33}]',33, now()-interval '1 day','whatsapp','Lia',0),
  ('ORC-0022','g22','ABERTA','[{"sku":"G17","preco":11}]',11, now()-interval '1 minute','whatsapp','Mel',0);
insert into itens (sku, produto, status, preco_ideal) values ('G17','Q','PRONTO',11);
update orcamentos set cliente_whatsapp = '5591999990001' where codigo = 'ORC-0020';
update orcamentos set cliente_whatsapp = '(91) 99999-0002' where codigo = 'ORC-0021';
-- separações do bot: G15 é da própria cliente da ORC-0020; G16 é de outro WhatsApp
insert into reservas (sku, canal, origem_tipo, origem_ref, expira_em, criado_por) values
  ('G15', 'whatsapp', 'carrinho_wa', 'wa-cart-1', now() + interval '2 hours', 'wa:5591999990001'),
  ('G16', 'whatsapp', 'carrinho_wa', 'wa-cart-2', now() + interval '2 hours', 'wa:5591999990009');
update itens set pedido_ref = 'ORC-0099' where sku = 'G6';
select reservar_itens(array['G2'], 'whatsapp', 'sacola', 'ORC-0002', now()+interval '2 days', 'sistema');
select reservar_itens(array['G4','G5'], 'whatsapp', 'sacola', 'ORC-0004', now()+interval '1 day', 'sistema');
select reservar_itens(array['G7'], 'whatsapp', 'sacola', 'ORC-0006', now()+interval '1 day', 'sistema');
select pagamento_registrar((select id from orcamentos where codigo='ORC-0004'), 10, 'Pix', null, null, null, 'g4-a', now(), 'sistema') is not null;

create or replace function pg_temp.sid(c text) returns uuid language sql as $$ select id from orcamentos where codigo = c $$;
create or replace function pg_temp.erro(sql text) returns text language plpgsql as $$
begin execute sql; return null; exception when others then return sqlerrm; end $$;
grant execute on function pg_temp.sid(text), pg_temp.erro(text) to authenticated;

-- ---- quem NÃO pode -----------------------------------------------------------------------------------------------------
insert into res select 'anon e service_role não executam as novas RPCs',
  not has_function_privilege('anon','sacola_cancelar(uuid)','execute') and not has_function_privilege('service_role','sacola_cancelar(uuid)','execute')
  and not has_function_privilege('anon','sacola_tirar_item(uuid,text)','execute') and not has_function_privilege('service_role','sacola_tirar_item(uuid,text)','execute'), null;

select set_config('request.jwt.claims', '{"role":"authenticated","email":"operador@nogaria.com.br"}', false);
set role authenticated;
insert into res select 'operador não cancela sacola', e like '%podem cancelar sacola%', e from pg_temp.erro(format('select sacola_cancelar(%L)', pg_temp.sid('ORC-0006'))) e;
insert into res select 'operador não tira item', e like '%podem tirar item%', e from pg_temp.erro(format('select sacola_tirar_item(%L, %L)', pg_temp.sid('ORC-0006'), 'G7')) e;
insert into res select 'operador não reabre sacola vencida', e like '%podem reabrir%', e from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0003'))) e;
insert into res select 'operador não move item de sacola vencida', e like '%podem mover%', e from pg_temp.erro(format('select sacola_mover_item(%L, %L, %L)', pg_temp.sid('ORC-0008'), 'G9', pg_temp.sid('ORC-0002'))) e;
insert into res select 'operador não "estende" ABERTA já fora do prazo (ainda não marcada pelo cron)', e like '%podem reabrir%', e
  from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0022'))) e;
insert into res select 'operador ainda estende sacola a pagar', e is null, e from pg_temp.erro(format('select renovar_sacola(%L, 7)', pg_temp.sid('ORC-0006'))) e;
reset role;
insert into res select 'estender renova o prazo da reserva',
  (select expira_em > now() + interval '6 days' from reservas where sku='G7' and status='ATIVA' and origem_ref='ORC-0006'), null;

-- ---- gestor ------------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
-- reabrir com item em outra sacola: recusa listando onde está; nada muda
insert into res select 'reabrir com item em outra sacola: lista o item e a sacola', e like '%G2 (está na sacola ORC-0002)%', e
  from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0001'))) e;
insert into res select 'recusa não muda a sacola vencida', status = 'EXPIRADO' and jsonb_array_length(itens) = 2, null from orcamentos where codigo='ORC-0001';
insert into res select 'reabrir lista TODOS os indisponíveis (vendido e livre)', e like '%G6 (vendido em ORC-0099)%' and e not like '%G3%', e
  from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0005'))) e;
-- o fluxo pedido: tirar o item que está em outra sacola e reabrir com o resto
insert into res select 'tirar item de sacola vencida', (r->>'total')::numeric = 10 and not (r->>'cancelada')::boolean, r::text
  from (select sacola_tirar_item(pg_temp.sid('ORC-0001'), 'G2') r) x;
insert into res select 'tirar da vencida não solta a reserva da outra sacola', exists (select 1 from reservas where sku='G2' and status='ATIVA' and origem_ref='ORC-0002'), null;
insert into res select 'reabre depois de tirar o item', e is null, e from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0001'))) e;
insert into res select 'reaberta: ABERTA e item reservado de novo',
  (select status = 'ABERTA' and validade > now() + interval '2 days' from orcamentos where codigo='ORC-0001')
  and exists (select 1 from reservas where sku='G1' and status='ATIVA' and origem_ref='ORC-0001'), null;
insert into res select 'reabrir sacola vencida livre', e is null, e from pg_temp.erro(format('select renovar_sacola(%L, 1, %L)', pg_temp.sid('ORC-0003'), 'falso@exemplo.test')) e;
insert into res select 'autor da reserva vem do login, não do p_user',
  (select criado_por = 'financeiro@nogaria.com.br' from reservas where sku='G3' and status='ATIVA' and origem_ref='ORC-0003'), null;
-- mover de sacola vencida
insert into res select 'mover de vencida para sacola a pagar', r->>'destino' = 'ORC-0002' and (r->>'total_destino')::numeric = 35, r::text
  from (select sacola_mover_item(pg_temp.sid('ORC-0008'), 'G9', pg_temp.sid('ORC-0002')) r) x;
insert into res select 'item movido fica reservado no destino com o prazo dele',
  (select r.expira_em = o.validade from reservas r, orcamentos o where r.sku='G9' and r.status='ATIVA' and r.origem_ref='ORC-0002' and o.codigo='ORC-0002'), null;
insert into res select 'único item da vencida não vira sacola nova', e like '%único item%', e
  from pg_temp.erro(format('select sacola_mover_item(%L, %L, null)', pg_temp.sid('ORC-0008'), 'G10')) e;
insert into res select 'último item movido cancela a vencida', (r->>'origem_cancelada')::boolean, r::text
  from (select sacola_mover_item(pg_temp.sid('ORC-0008'), 'G10', pg_temp.sid('ORC-0001')) r) x;
insert into res select 'mover de vencida item que está em outra sacola: recusado', e like '%já separado em ORC-0002%', e
  from pg_temp.erro(format('select sacola_mover_item(%L, %L, %L)', pg_temp.sid('ORC-0009'), 'G2', pg_temp.sid('ORC-0003'))) e;
insert into res select 'recusa do mover não deixa resto no destino', not (itens @> '[{"sku":"G2"}]') , null from orcamentos where codigo='ORC-0003';
insert into res select 'último item livre da vencida vai para sacola reaberta', r->>'destino' = 'ORC-0003' and (r->>'origem_cancelada')::boolean, r::text
  from (select sacola_mover_item(pg_temp.sid('ORC-0011'), 'G12', pg_temp.sid('ORC-0003')) r) x;
create temp table mv_nova as select sacola_mover_item(pg_temp.sid('ORC-0012'), 'G13', null) r;  -- outro comando: a checagem precisa ver a sacola criada
insert into res select 'vencida separa item em sacola nova com prazo de 3 dias',
  (r->>'criada')::boolean and (select status = 'ABERTA' and validade > now() + interval '2 days' and cliente_nome = 'Joana' from orcamentos where id = (r->>'destino_id')::uuid)
  and exists (select 1 from reservas where sku = 'G13' and status = 'ATIVA' and origem_ref = r->>'destino'), r::text
  from mv_nova;
-- cancelar
insert into res select 'cancelar sacola com pagamento: recusado', e like '%Estorne os pagamentos%', e from pg_temp.erro(format('select sacola_cancelar(%L)', pg_temp.sid('ORC-0004'))) e;
insert into res select 'tirar item de sacola paga mantendo total >= recebido', (r->>'total')::numeric = 30, r::text from (select sacola_tirar_item(pg_temp.sid('ORC-0004'), 'G5') r) x;
insert into res select 'tirar item que deixa total < recebido: recusado', e like '%Estorne o excedente%', e from pg_temp.erro(format('select sacola_tirar_item(%L, %L)', pg_temp.sid('ORC-0004'), 'G4')) e;
insert into res select 'item tirado da paga fica livre', not exists (select 1 from reservas where sku='G5' and status='ATIVA'), null;
insert into res select 'cancelar sacola vencida (o bug do botão)', (r->>'de') = 'EXPIRADO', r::text from (select sacola_cancelar(pg_temp.sid('ORC-0007')) r) x;
insert into res select 'cancelar de novo: recusado', e like '%está CANCELADO%', e from pg_temp.erro(format('select sacola_cancelar(%L)', pg_temp.sid('ORC-0007'))) e;
insert into res select 'cancelar sacola a pagar libera a reserva', (r->>'reservas_liberadas')::int = 1, r::text from (select sacola_cancelar(pg_temp.sid('ORC-0006')) r) x;
insert into res select 'tirar o último item da vencida cancela a sacola', (r->>'cancelada')::boolean, r::text from (select sacola_tirar_item(pg_temp.sid('ORC-0010'), 'G11') r) x;
insert into res select 'item fora da sacola: recusado', e like '%não está na sacola%', e from pg_temp.erro(format('select sacola_tirar_item(%L, %L)', pg_temp.sid('ORC-0002'), 'G1')) e;
-- estender sacola com recebimento: reserva sem prazo (não vence)
insert into res select 'estender sacola paga deixa a reserva sem prazo', e is null and (select expira_em is null from reservas where sku='G4' and status='ATIVA' and origem_ref='ORC-0004'), e
  from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0004'))) e;
-- separação do bot
insert into res select 'reabrir assume a separação do bot da mesma cliente', e is null, e from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0020'))) e;
insert into res select 'reserva do bot passa para a sacola', exists (select 1 from reservas where sku='G15' and status='ATIVA' and origem_tipo='sacola' and origem_ref='ORC-0020'), null;
insert into res select 'reabrir com item do bot de outro cliente: recusa e lista', e like '%G16 (separado pelo bot para outro cliente)%', e
  from pg_temp.erro(format('select renovar_sacola(%L, 3)', pg_temp.sid('ORC-0021'))) e;
insert into res select 'mover da vencida item do bot de outro cliente: recusado', e like '%bot para outro cliente%', e
  from pg_temp.erro(format('select sacola_mover_item(%L, %L, %L)', pg_temp.sid('ORC-0021'), 'G16', pg_temp.sid('ORC-0002'))) e;
insert into res select 'recusa mantém a separação do bot', exists (select 1 from reservas where sku='G16' and status='ATIVA' and origem_tipo='carrinho_wa'), null;
reset role;

insert into res select 'status finais', (select string_agg(codigo || '=' || status, ',' order by codigo) from orcamentos where codigo in ('ORC-0006','ORC-0007','ORC-0008','ORC-0010','ORC-0011'))
  = 'ORC-0006=CANCELADO,ORC-0007=CANCELADO,ORC-0008=CANCELADO,ORC-0010=CANCELADO,ORC-0011=CANCELADO', null;
insert into res select 'eventos com o gestor como autor', (select count(*) >= 5 from eventos where usuario = 'financeiro@nogaria.com.br' and acao like 'sacola:%'), null;

select case when ok then 'PASS' else 'FAIL' end, teste, coalesce(detalhe, '') from res order by ok, teste;
