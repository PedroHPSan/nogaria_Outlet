-- Devolução parcial (20261205120000_devolucao_item_sacola.sql). Roda depois de test_devolucao_venda.sql, no mesmo banco.
-- JWT simulado com set_config('request.jwt.claims') + set role authenticated.
\set QUIET on
create temp table res2 (teste text, ok boolean, detalhe text);
grant all on res2 to authenticated;
grant select on orcamento_parcelas to authenticated;

insert into itens (sku, produto, status, preco_ideal) values
  ('P1','A','PRONTO',100),('P2','B','PRONTO',50),('P3','C','PRONTO',30),('Q1','D','PRONTO',100),('Q2','E','PRONTO',100);
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome, desconto_pct) values
  ('SAC-P1','sp1','ABERTA','[{"sku":"P1","preco":100},{"sku":"P2","preco":50},{"sku":"P3","preco":30}]',180, now()+interval '1 day','whatsapp','Ana',0),
  ('SAC-P2','sp2','ABERTA','[{"sku":"Q1","preco":100},{"sku":"Q2","preco":100}]',180, now()+interval '1 day','whatsapp','Bia',10);
-- SAC-P1: Pix 100 (antigo) + Crédito 80 com taxa 4% (recente). SAC-P2 (10% off, total 180): Pix 120 (antigo) + Pix 60 (recente).
select pagamento_registrar((select id from orcamentos where codigo='SAC-P1'), 100, 'Pix', null, null, null, 'p1-a', now() - interval '2 days', 'sistema') is not null;
select pagamento_registrar((select id from orcamentos where codigo='SAC-P1'), 80, 'Crédito', null, 3, 4, 'p1-b', now() - interval '1 day', 'sistema') is not null;
select pagamento_registrar((select id from orcamentos where codigo='SAC-P2'), 120, 'Pix', null, null, null, 'p2-a', now() - interval '2 days', 'sistema') is not null;
select pagamento_registrar((select id from orcamentos where codigo='SAC-P2'), 60, 'Pix', null, null, null, 'p2-b', now() - interval '1 day', 'sistema') is not null;
select baixar_vendas('[{"sku":"P1","valor":100},{"sku":"P2","valor":50},{"sku":"P3","valor":30}]'::jsonb, 'WhatsApp', 'SAC-P1', 'Ana', 'sistema');
select baixar_vendas('[{"sku":"Q1","valor":90},{"sku":"Q2","valor":90}]'::jsonb, 'WhatsApp', 'SAC-P2', 'Bia', 'sistema');
update orcamentos set status = 'VENDIDO' where codigo in ('SAC-P1','SAC-P2');

-- ---- quem NÃO pode ------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; begin
  begin perform venda_devolver_item_da_sacola((select id from orcamentos where codigo='SAC-P1'), 'P2', 'cliente devolveu', false);
  exception when others then m := sqlerrm; end;
  insert into res2 values ('Valentina NÃO devolve item de sacola', m like '%Só a Bárbara%', m);
end $$;
reset role;
insert into res2 select 'anon e service_role não executam a devolução parcial',
  not has_function_privilege('anon','venda_devolver_item_da_sacola(uuid,text,text,boolean)','execute')
  and not has_function_privilege('service_role','venda_devolver_item_da_sacola(uuid,text,text,boolean)','execute'), null;

-- ---- Bárbara ------------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"barbaranogueira@nogaria.com.br"}', false);
set role authenticated;
select plano_parcelas_definir((select id from orcamentos where codigo='SAC-P1'), '[{"valor":180,"vencimento":"2027-01-10"}]', 'x');
do $$ declare m text; v1 uuid := (select id from orcamentos where codigo='SAC-P1'); r jsonb; begin
  begin perform venda_devolver_item_da_sacola(v1, 'Q1', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res2 values ('item de outra sacola: recusado', m like '%não está na sacola%', m); m := null;
  begin perform venda_devolver_item_da_sacola(v1, 'P2', 'x', false); exception when others then m := sqlerrm; end;
  insert into res2 values ('motivo curto recusado', m like '%motivo%', m); m := null;
  begin perform venda_devolver_item_da_sacola((select id from orcamentos where codigo='SAC-D2'), 'D5', 'cliente devolveu', false);
  exception when others then m := sqlerrm; end;
  insert into res2 values ('sacola ABERTA: recusada', m like '%só venda concluída%', m); m := null;

  -- P2 (R$ 50) sai: total 180 → 130, excedente 50 sai do Crédito de 80 (mais recente), que vira 30 novo
  r := venda_devolver_item_da_sacola(v1, 'P2', 'cliente devolveu', false);
  insert into res2 values ('P2: reembolso 50, novo total 130, parcelas apagadas, sacola segue',
    (r->>'reembolso')::numeric = 50 and (r->>'novo_total')::numeric = 130 and (r->>'parcelas_apagadas')::boolean
    and not (r->>'sacola_devolvida')::boolean and jsonb_array_length(r->'pagamentos_estornados') = 1, r::text);
end $$;
reset role;
insert into res2 select 'P2 volta PRONTO sem dados de venda', (select status::text = 'PRONTO' and pedido_ref is null and valor_vendido is null from itens where sku='P2'), null;
insert into res2 select 'sacola: P2 fora dos itens, total 130, status VENDIDO',
  (select jsonb_array_length(itens) = 2 and total = 130 and status = 'VENDIDO' and not itens @> '[{"sku":"P2"}]' from orcamentos where codigo='SAC-P1'), null;
insert into res2 select 'pagamentos ativos somam o novo total (130) e valor_pago sincroniza',
  (select sum(valor) from orcamento_pagamentos p join orcamentos o on o.id = p.orcamento_id where o.codigo='SAC-P1' and p.estornado_em is null) = 130
  and (select valor_pago from orcamentos where codigo='SAC-P1') = 130, null;
insert into res2 select 'Crédito de 80 estornado com motivo e autor; restante 30 relançado com forma, data, parcelas e taxa',
  (select estornado_por = 'barbaranogueira@nogaria.com.br' and estorno_motivo like 'Devolução de P2:%' from orcamento_pagamentos where chave='p1-b')
  and exists (select 1 from orcamento_pagamentos p join orcamento_pagamentos a on a.chave = 'p1-b'
               where p.orcamento_id = a.orcamento_id and p.estornado_em is null and p.valor = 30 and p.forma = 'Crédito'
                 and p.recebido_em = a.recebido_em and p.parcelas_cartao = 3 and p.taxa_pct = 4 and p.valor_liquido = 28.80
                 and p.registrado_por = 'barbaranogueira@nogaria.com.br'), null;
insert into res2 select 'Pix antigo intocado', (select estornado_em is null from orcamento_pagamentos where chave='p1-a'), null;
insert into res2 select 'plano de parcelas apagado', not exists (select 1 from orcamento_parcelas p join orcamentos o on o.id = p.orcamento_id where o.codigo='SAC-P1'), null;
insert into res2 select 'snapshot da devolução ligado à sacola', exists (select 1 from vendas_devolucoes where sku='P2' and orcamento_codigo='SAC-P1'), null;

select set_config('request.jwt.claims', '{"role":"authenticated","email":"barbaranogueira@nogaria.com.br"}', false);
set role authenticated;
do $$ declare r jsonb; v1 uuid := (select id from orcamentos where codigo='SAC-P1'); v2 uuid := (select id from orcamentos where codigo='SAC-P2'); begin
  -- pela tela do item (venda_devolver_item) o item de sacola vendida é encaminhado para a devolução parcial
  r := venda_devolver_item('P3', 'tamanho errado', false);
  insert into res2 values ('venda_devolver_item encaminha item de sacola: reembolso 30 (o Crédito de 30 sai inteiro)',
    (r->>'orcamento') = 'SAC-P1' and (r->>'reembolso')::numeric = 30 and (r->>'novo_total')::numeric = 100, r::text);
  -- último item: sacola vira DEVOLVIDO e o Pix de 100 é estornado
  r := venda_devolver_item_da_sacola(v1, 'P1', 'desistiu', false);
  insert into res2 values ('último item: sacola DEVOLVIDO, reembolso 100', (r->>'sacola_devolvida')::boolean and (r->>'reembolso')::numeric = 100, r::text);
  -- desconto de 10%: Q1 sai, total 180 → 90; excedente 90 = Pix 60 inteiro + 30 do Pix 120 (relança 90)
  r := venda_devolver_item_da_sacola(v2, 'Q1', 'defeito', false);
  insert into res2 values ('com desconto: novo total 90, reembolso 90, dois pagamentos estornados',
    (r->>'novo_total')::numeric = 90 and (r->>'reembolso')::numeric = 90 and jsonb_array_length(r->'pagamentos_estornados') = 2, r::text);
end $$;
reset role;
insert into res2 select 'SAC-P1 DEVOLVIDO sem pagamento ativo e sem itens',
  (select status = 'DEVOLVIDO' and jsonb_array_length(itens) = 0 and total = 0 from orcamentos where codigo='SAC-P1')
  and not exists (select 1 from orcamento_pagamentos p join orcamentos o on o.id = p.orcamento_id where o.codigo='SAC-P1' and p.estornado_em is null), null;
insert into res2 select 'SAC-P2: só um pagamento ativo, de 90, com a data do Pix antigo',
  (select count(*) = 1 and sum(p.valor) = 90 and min(p.recebido_em) = (select recebido_em from orcamento_pagamentos where chave='p2-a')
     from orcamento_pagamentos p join orcamentos o on o.id = p.orcamento_id where o.codigo='SAC-P2' and p.estornado_em is null), null;
insert into res2 select 'Q2 segue vendido', (select status::text = 'VENDIDO' and pedido_ref = 'SAC-P2' from itens where sku='Q2'), null;

select set_config('request.jwt.claims', '{"role":"authenticated","email":"barbaranogueira@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; begin
  begin perform venda_devolver_item_da_sacola((select id from orcamentos where codigo='SAC-P2'), 'Q1', 'de novo', false);
  exception when others then m := sqlerrm; end;
  insert into res2 values ('item já devolvido: recusado (fora da sacola)', m like '%não está na sacola%', m);
end $$;
reset role;

-- ---- caso real (ORC-0024/0029): sacola ENTREGUE com todos os pagamentos já estornados à mão -------------------------------
insert into itens (sku, produto, status, preco_ideal) values ('E1','F','PRONTO',100),('E2','G','PRONTO',60);
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome) values
  ('SAC-E1','se1','ABERTA','[{"sku":"E1","preco":100},{"sku":"E2","preco":60}]',160, now()+interval '1 day','whatsapp','Eva');
select pagamento_registrar((select id from orcamentos where codigo='SAC-E1'), 160, 'Pix', null, null, null, 'e1-a', now() - interval '3 days', 'sistema') is not null;
select baixar_vendas('[{"sku":"E1","valor":100},{"sku":"E2","valor":60}]'::jsonb, 'WhatsApp', 'SAC-E1', 'Eva', 'sistema');
update orcamentos set status = 'VENDIDO' where codigo = 'SAC-E1';
select marcar_entregue('E1', 'sistema'); select marcar_entregue('E2', 'sistema');
update orcamentos set status = 'ENTREGUE' where codigo = 'SAC-E1';
select set_config('request.jwt.claims', '{"role":"authenticated","email":"barbaranogueira@nogaria.com.br"}', false);
set role authenticated;
select pagamento_estornar((select id from orcamento_pagamentos where chave='e1-a'), 'RETIRAR ITEM', null);
do $$ declare m text; r jsonb; v uuid := (select id from orcamentos where codigo='SAC-E1'); begin
  begin perform venda_devolver_item_da_sacola(v, 'E2', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res2 values ('ENTREGUE: sem confirmar que a peça voltou, recusado', m like '%voltou fisicamente%', m);
  r := venda_devolver_item_da_sacola(v, 'E2', 'cliente devolveu', true);
  insert into res2 values ('ENTREGUE sem pagamento ativo: E2 sai, reembolso 0, novo total 100, sacola segue',
    (r->>'reembolso')::numeric = 0 and (r->>'novo_total')::numeric = 100 and not (r->>'sacola_devolvida')::boolean
    and jsonb_array_length(r->'pagamentos_estornados') = 0, r::text);
  perform pagamento_registrar(v, 100, 'Pix', 'relançado após devolução', null, null, 'e1-b', now() - interval '3 days', null);
end $$;
reset role;
insert into res2 select 'ENTREGUE: status mantido, total 100, E2 PRONTO, E1 segue ENTREGUE',
  (select status = 'ENTREGUE' and total = 100 from orcamentos where codigo='SAC-E1')
  and (select status::text from itens where sku='E2') = 'PRONTO' and (select status::text from itens where sku='E1') = 'ENTREGUE', null;
insert into res2 select 'recebimento relançado no novo total (100) e quitado',
  (select valor_pago from orcamentos where codigo='SAC-E1') = 100
  and (select registrado_por from orcamento_pagamentos where chave='e1-b') = 'barbaranogueira@nogaria.com.br', null;

select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res2;
