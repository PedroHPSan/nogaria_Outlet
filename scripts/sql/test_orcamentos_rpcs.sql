-- Orçamentos e sacolas por RPC (20261207100000, #196): separar, criar orçamento e mudar etapa, cada um numa transação.
-- JWT simulado com set_config('request.jwt.claims') + set role authenticated. As travas de papel são as dos gatilhos.
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
grant select on itens, orcamentos, reservas to authenticated;
-- stub do banco de teste: campanha_itens daqui nasceu sem preco_cheio (o piso de preço do gatilho lê a coluna)
alter table campanha_itens add column if not exists preco_cheio numeric, add column if not exists canal text, add column if not exists desconto_pct numeric;
alter table campanhas add column if not exists inicio_em timestamptz, add column if not exists fim_em timestamptz;

insert into itens (sku, produto, status, preco_ideal) values
  ('R1','Bolsa','PRONTO',100),('R2','Sapato','PRONTO',50),('R3','Cinto','PRONTO',30),('R4','Relógio','PRONTO',80),
  ('R5','Óculos','PRONTO',40),('R6','Lenço','PRONTO',20),('R7','Carteira','PRONTO',60),('R8','Mochila','PRONTO',70);
-- R3 já está separado em outra sacola
select reservar_itens(array['R3'], 'whatsapp', 'sacola', 'ORC-9000', now() + interval '1 day', 'sistema');

create or replace function pg_temp.erro(sql text) returns text language plpgsql as $$
begin execute sql; return null; exception when others then return sqlerrm; end $$;
create or replace function pg_temp.reservas_de(c text) returns bigint language sql as $$
  select count(*) from reservas where status = 'ATIVA' and origem_tipo = 'sacola' and origem_ref = c $$;
grant execute on function pg_temp.erro(text), pg_temp.reservas_de(text) to authenticated;

-- ---- sem login -------------------------------------------------------------------------------------------------------
insert into res select 'anon não executa as RPCs novas',
  not has_function_privilege('anon','sacola_separar(jsonb,text,text,uuid,text)','execute')
  and not has_function_privilege('anon','orcamento_criar(jsonb,text,text,numeric,text,text,jsonb)','execute')
  and not has_function_privilege('anon','orcamento_transicao(uuid,text,text)','execute'), null;
insert into res select 'authenticated executa as RPCs novas',
  has_function_privilege('authenticated','sacola_separar(jsonb,text,text,uuid,text)','execute')
  and has_function_privilege('authenticated','orcamento_criar(jsonb,text,text,numeric,text,text,jsonb)','execute')
  and has_function_privilege('authenticated','orcamento_transicao(uuid,text,text)','execute'), null;
insert into res select 'helpers internos não são executáveis pelo app',
  not has_function_privilege('authenticated','orc_codigo_novo()','execute') and not has_function_privilege('authenticated','orc_exigir_login()','execute'), null;
insert into res select 'sem JWT de usuário a RPC recusa', e like '%login%', e
  from pg_temp.erro($q$select sacola_separar('{"sku":"R1","preco":100}', 'Ana', '91999990001')$q$) e;

-- ---- operador separa ------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"operador@nogaria.com.br"}', false);
set role authenticated;
create temp table s1 as select * from sacola_separar('{"sku":"R1","produto":"Bolsa","preco":100}', ' Ana ', '(91) 99999-0001', null, '5591900000000');
insert into res select 'separar sem sacola cria sacola ABERTA com código, autor do JWT e prazo de 3 dias',
  s.status = 'ABERTA' and s.origem = 'whatsapp' and s.codigo ~ '^ORC-[0-9]{4,}$' and s.criado_por = 'operador@nogaria.com.br'
  and s.cliente_nome = 'Ana' and s.cliente_whatsapp = '91999990001' and s.total = 100
  and s.validade between now() + interval '71 hours' and now() + interval '73 hours',
  format('%s %s %s %s', s.codigo, s.status, s.criado_por, s.total) from s1 s;
insert into res select 'separar reserva o item até o prazo da sacola', pg_temp.reservas_de(codigo) = 1, null from s1;

insert into res select 'separar soma na sacola escolhida e reserva os dois itens',
  jsonb_array_length(o.itens) = 2 and o.total = 150 and pg_temp.reservas_de(o.codigo) = 2, o.itens::text
  from s1, lateral sacola_separar('{"sku":"R2","produto":"Sapato","preco":50}', 'Ana', '91999990001', s1.id) o;
insert into res select 'separar o mesmo item de novo é inofensivo (idempotente por SKU)',
  jsonb_array_length(o.itens) = 2 and o.total = 150, null
  from s1, lateral sacola_separar('{"sku":"R2","produto":"Sapato","preco":50}', 'Ana', '91999990001', s1.id) o;

insert into res select 'item separado em outra sacola: recusa e a sacola fica como estava', e is not null
  and (select jsonb_array_length(itens) from orcamentos where id = s1.id) = 2 and pg_temp.reservas_de(s1.codigo) = 2, e
  from s1, lateral pg_temp.erro(format($q$select sacola_separar('{"sku":"R3","preco":30}', 'Ana', '91999990001', %L)$q$, s1.id)) e;
insert into res select 'item separado em outra sacola: sacola nova não é criada', e is not null
  and (select count(*) from orcamentos where cliente_nome = 'Bia') = 0, e
  from pg_temp.erro($q$select sacola_separar('{"sku":"R3","preco":30}', 'Bia', '91999990002')$q$) e;
insert into res select 'sacola de outro cliente (só pelo nome, sem WhatsApp): recusa', e like '%é de outro cliente%', e
  from s1, lateral pg_temp.erro(format($q$select sacola_separar('{"sku":"R1","preco":100}', 'Bia', null, %L)$q$, s1.id)) e;
insert into res select 'operador não separa abaixo do piso de preço', e like '%abaixo do mínimo%', e
  from pg_temp.erro($q$select sacola_separar('{"sku":"R4","preco":10}', 'Bia', '91999990002')$q$) e;
insert into res select 'separar em sacola de outro cliente recusa', e like '%outro cliente%', e
  from s1, lateral pg_temp.erro(format($q$select sacola_separar('{"sku":"R5","preco":40}', 'Bia', '91999990002', %L)$q$, s1.id)) e;
insert into res select 'item inexistente recusa', e like '%não encontrado%', e
  from pg_temp.erro($q$select sacola_separar('{"sku":"NAO-EXISTE","preco":40}', 'Bia', '91999990002')$q$) e;

-- ---- orçamento: criar e mudar etapa ------------------------------------------------------------------------------------
create temp table o1 as select * from orcamento_criar('[{"sku":"R5","produto":"Óculos","preco":40},{"sku":"R6","produto":"Lenço","preco":20}]',
  'Caio', '91 99999-0003', 0, 'Vendedora', '5591900000000');
insert into res select 'operador cria orçamento RASCUNHO (48 h, autor do JWT, total dos itens)',
  status = 'RASCUNHO' and total = 60 and criado_por = 'operador@nogaria.com.br' and cliente_whatsapp = '91999990003'
  and validade between now() + interval '47 hours' and now() + interval '49 hours', codigo from o1;
insert into res select 'operador não cria orçamento com desconto', e like '%desconto%', e
  from pg_temp.erro($q$select orcamento_criar('[{"sku":"R7","preco":60}]', 'Dani', null, 10)$q$) e;
insert into res select 'orçamento sem itens recusa', e like '%sem itens%', e from pg_temp.erro($q$select orcamento_criar('[]')$q$) e;
insert into res select 'transição inválida recusa (RASCUNHO → ENTREGUE)', e like '%não é permitido%', e
  from o1, lateral pg_temp.erro(format('select orcamento_transicao(%L, %L)', o1.id, 'ENTREGUE')) e;
insert into res select 'enviar', (select status from orcamento_transicao(o1.id, 'ENVIADO')) = 'ENVIADO', null from o1;
insert into res select 'reservar: RESERVADO e os dois itens reservados',
  x.status = 'RESERVADO' and pg_temp.reservas_de(x.codigo) = 2, null from o1, lateral orcamento_transicao(o1.id, 'RESERVADO') x;
insert into res select 'operador não cancela orçamento com separação ativa (gatilho de guarda)', e like '%cancelar%', e
  from o1, lateral pg_temp.erro(format('select orcamento_transicao(%L, %L)', o1.id, 'CANCELADO')) e;

-- ---- gestor: cancelar, vender e entregar -----------------------------------------------------------------------------
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
create temp table o2 as select * from orcamento_criar('[{"sku":"R7","produto":"Carteira","preco":60},{"sku":"R8","produto":"Mochila","preco":70}]', 'Eva', null, 10);
insert into res select 'gestor cria orçamento com desconto (total 117)', total = 117 and desconto_pct = 10, total::text from o2;
insert into res select 'gestor cancela orçamento reservado e as reservas são liberadas',
  x.status = 'CANCELADO' and pg_temp.reservas_de(x.codigo) = 0, null from o1, lateral orcamento_transicao(o1.id, 'CANCELADO') x;
select status from orcamento_transicao((select id from o2), 'RESERVADO');
-- a RPC roda numa instrução e a conferência na seguinte (a mesma instrução não enxerga o que a função gravou)
create temp table v2 as select * from orcamento_transicao((select id from o2), 'VENDIDO');
insert into res select 'vender: VENDIDO, itens baixados com o desconto rateado e reservas liberadas',
  x.status = 'VENDIDO' and pg_temp.reservas_de(x.codigo) = 0
  and (select array_agg(valor_vendido order by sku) from itens where sku in ('R7','R8')) = array[54.00, 63.00]::numeric[]
  and (select bool_and(status::text = 'VENDIDO' and pedido_ref = x.codigo and canal_venda = 'B2C / Venda direta') from itens where sku in ('R7','R8')),
  (select string_agg(sku || '=' || status || '/' || coalesce(valor_vendido::text, '-'), ', ') from itens where sku in ('R7','R8'))
  from v2 x;
create temp table e2 as select * from orcamento_transicao((select id from o2), 'ENTREGUE');
insert into res select 'entregar: ENTREGUE com data e cada item entregue',
  x.status = 'ENTREGUE' and x.entregue_em is not null
  and (select bool_and(status::text = 'ENTREGUE') from itens where sku in ('R7','R8')), null
  from e2 x;
create temp table v1 as select * from orcamento_transicao((select id from s1), 'VENDIDO', 'WhatsApp');
insert into res select 'sacola do WhatsApp vendida com canal WhatsApp', x.status = 'VENDIDO'
  and (select bool_and(canal_venda = 'WhatsApp') from itens where sku in ('R1','R2')), null
  from v1 x;

-- ---- operador: confirmar venda de orçamento e entregar sacola paga (fluxo do dia a dia) -------------------------------
reset role;
insert into itens (sku, produto, status, preco_ideal) values ('R9','Bolsa P','PRONTO',90);
select set_config('request.jwt.claims', '{"role":"authenticated","email":"operador@nogaria.com.br"}', false);
set role authenticated;
create temp table o3 as select * from orcamento_criar('[{"sku":"R9","produto":"Bolsa P","preco":90}]', 'Gil');
select status from orcamento_transicao((select id from o3), 'ENVIADO');
create temp table v3 as select * from orcamento_transicao((select id from o3), 'VENDIDO');
insert into res select 'operador confirma venda de orçamento enviado',
  x.status = 'VENDIDO' and (select status::text = 'VENDIDO' and valor_vendido = 90 from itens where sku = 'R9'), null from v3 x;
create temp table e1 as select * from orcamento_transicao((select id from s1), 'ENTREGUE');
insert into res select 'operador marca entregue a sacola do WhatsApp vendida',
  x.status = 'ENTREGUE' and (select bool_and(status::text = 'ENTREGUE') from itens where sku in ('R1','R2')), null from e1 x;

-- ---- cotação do euro congelada na geração (20261213100000) ------------------------------------------------------------
create temp table o5 as select * from orcamento_criar('[{"sku":"R4","produto":"Relógio","preco":80}]', 'Hugo', null, 0, null, null,
  jsonb_build_object('taxa', 6.35123, 'em', now() - interval '2 minutes', 'fonte', 'AwesomeAPI'));
insert into res select 'orçamento guarda a cotação do euro da geração (taxa, horário e fonte)',
  cotacao_eur = 6.3512 and cotacao_eur_fonte = 'AwesomeAPI'
  and cotacao_eur_em between now() - interval '3 minutes' and now() - interval '1 minute', cotacao_eur::text from o5;
insert into res select 'orçamento sem cotação segue só em reais',
  cotacao_eur is null and cotacao_eur_em is null and cotacao_eur_fonte is null, null from o3;
create temp table o6 as select * from orcamento_criar('[{"sku":"R4","produto":"Relógio","preco":80}]', 'Iara', null, 0, null, null,
  jsonb_build_object('taxa', 6.2, 'em', now() - interval '2 days', 'fonte', 'BCE'));
insert into res select 'cotação velha (mais de 1 dia) não é gravada', cotacao_eur is null and cotacao_eur_fonte is null, null from o6;
create temp table o7 as select * from orcamento_criar('[{"sku":"R4","produto":"Relógio","preco":80}]', 'Juca', null, 0, null, null,
  '{"taxa":"abc","em":"ontem"}'::jsonb);
insert into res select 'cotação inválida não é gravada nem derruba o orçamento',
  cotacao_eur is null and cotacao_eur_em is null and total = 80, null from o7;
create temp table o8 as select * from orcamento_criar('[{"sku":"R4","produto":"Relógio","preco":80}]', 'Kai', null, 0, null, null,
  jsonb_build_object('taxa', 0, 'em', now()));
insert into res select 'cotação zero não é gravada', cotacao_eur is null, null from o8;
select status from orcamento_transicao((select id from o5), 'ENVIADO');
insert into res select 'página pública devolve a cotação congelada',
  (select p.cotacao_eur = 6.3512 and p.cotacao_eur_fonte = 'AwesomeAPI' from orcamento_publico((select slug from o5)) p), null;

reset role;
insert into res select 'mesmo cliente pelo nome sem acento e caixa', public.orc_mesmo_cliente('José Ávila', null, ' jose avila ', null)
  and not public.orc_mesmo_cliente('Ana', '91999990001', 'Ana', '91999990002'), null;
select set_config('request.jwt.claims', '', false) \gset
select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res;
