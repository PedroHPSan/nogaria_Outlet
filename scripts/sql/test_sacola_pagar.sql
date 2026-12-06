-- Pagamento atômico da sacola (20261206120000, #161): rateio do desconto com resíduo de centavos, quitação na mesma
-- transação (baixa + VENDIDO + reserva), tudo ou nada, repetição pela chave, decisão de campanha e ledger.
-- Roda depois dos testes de pagamentos, no mesmo banco. Chamadas como operador (JWT de não-gestor) quando importa.
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
grant select on itens, orcamentos, reservas, orcamento_pagamentos, campanha_vendas to authenticated;

-- rateio (porta de valoresPorItem) -------------------------------------------------------------------------------
insert into res select 'rateio: resíduo de centavos vai para o último (25,63 = 8,54 + 8,54 + 8,55)',
  orc_valores_por_item('[{"sku":"A","preco":10.05},{"sku":"B","preco":10.05},{"sku":"C","preco":10.05}]', 15)
    = '[{"sku":"A","valor":8.54},{"sku":"B","valor":8.54},{"sku":"C","valor":8.55}]'::jsonb,
  orc_valores_por_item('[{"sku":"A","preco":10.05},{"sku":"B","preco":10.05},{"sku":"C","preco":10.05}]', 15)::text;
insert into res select 'rateio: soma bate com o total da sacola',
  (select sum((v->>'valor')::numeric) from jsonb_array_elements(orc_valores_por_item('[{"sku":"A","preco":33.33},{"sku":"B","preco":19.99},{"sku":"C","preco":7.01}]', 7)) v)
    = orc_total_itens('[{"sku":"A","preco":33.33},{"sku":"B","preco":19.99},{"sku":"C","preco":7.01}]', 7), null;
insert into res select 'rateio: sem desconto, valor = preço; item sem preço fica fora',
  orc_valores_por_item('[{"sku":"A","preco":50},{"sku":"X","preco":0},{"sku":"Y"},{"sku":"B","preco":20}]', 0)
    = '[{"sku":"A","valor":50},{"sku":"B","valor":20}]'::jsonb, null;
insert into res select 'rateio: desconto acima de 90% é limitado a 90%',
  orc_valores_por_item('[{"sku":"A","preco":100}]', 95) = '[{"sku":"A","valor":10.00}]'::jsonb, null;
insert into res select 'rateio: lista vazia', orc_valores_por_item('[]', 10) = '[]'::jsonb, null;

-- montagem (sem JWT = papel de sistema; as travas de operador valem depois do set role) ---------------------------
insert into itens (sku, produto, status, preco_ideal) values
  ('PZ1','A','PRONTO',10.05),('PZ2','B','PRONTO',10.05),('PZ3','C','PRONTO',10.05),
  ('PZ4','D','PRONTO',40),('PZ5','E','VENDIDO',30),
  ('PZ6','F','PRONTO',100),('PZ7','G','PRONTO',80),('PZ8','H','PRONTO',60);
insert into campanhas (id, status, inicio_em, fim_em) values
  ('11111111-1111-1111-1111-111111111111','PUBLICADA', now() - interval '1 day', now() + interval '2 days'),
  ('22222222-2222-2222-2222-222222222222','ENCERRADA', now() - interval '3 days', now() - interval '1 day');
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome, desconto_pct) values
  ('PZ-1','pz1','ABERTA','[{"sku":"PZ1","preco":10.05},{"sku":"PZ2","preco":10.05},{"sku":"PZ3","preco":10.05}]',0, now()+interval '1 day','whatsapp','Ana',15),
  ('PZ-2','pz2','ABERTA','[{"sku":"PZ4","preco":40},{"sku":"PZ5","preco":30}]',0, now()+interval '1 day','whatsapp','Bia',0),
  ('PZ-3','pz3','ABERTA','[{"sku":"PZ6","preco":80,"preco_cheio":100,"preco_promo":80,"campanha_id":"22222222-2222-2222-2222-222222222222","campanha_nome":"Fim"}]',0, now()+interval '1 day','whatsapp','Caio',0),
  ('PZ-4','pz4','ABERTA','[{"sku":"PZ7","preco":64,"preco_cheio":80,"preco_promo":64,"campanha_id":"11111111-1111-1111-1111-111111111111","campanha_nome":"Ativa"}]',0, now()+interval '1 day','whatsapp','Dani',0),
  ('PZ-5','pz5','ABERTA','[{"sku":"PZ8","preco":60}]',0, now()+interval '1 day','whatsapp','Eva',0);
insert into reservas (sku, canal, origem_tipo, origem_ref, status, expira_em) values
  ('PZ1','whatsapp','sacola','PZ-1','ATIVA', now()+interval '1 day'),('PZ2','whatsapp','sacola','PZ-1','ATIVA', now()+interval '1 day'),
  ('PZ3','whatsapp','sacola','PZ-1','ATIVA', now()+interval '1 day'),('PZ4','whatsapp','sacola','PZ-2','ATIVA', now()+interval '1 day'),
  ('PZ6','whatsapp','sacola','PZ-3','ATIVA', now()+interval '1 day'),('PZ7','whatsapp','sacola','PZ-4','ATIVA', now()+interval '1 day'),
  ('PZ8','whatsapp','sacola','PZ-5','ATIVA', now()+interval '1 day');

set role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"vendedor@nogaria.com.br"}', false) \gset
do $$ declare o orcamentos; v1 uuid; m text; d text; begin
  select id into v1 from orcamentos where codigo = 'PZ-1';

  -- parcial: grava o recebimento, sacola segue ABERTA, itens reservados (sem prazo)
  o := sacola_pagar(v1, 10, 'Pix', null, null, null, 'pg1-a', null, null, 'x');
  insert into res values ('parcial: sacola segue ABERTA', o.status = 'ABERTA' and o.total = 25.63, o.status || ' ' || o.total);
  insert into res values ('parcial: itens não baixados', not exists (select 1 from itens where sku in ('PZ1','PZ2','PZ3') and status = 'VENDIDO'), null);
  insert into res values ('parcial: reservas ativas sem prazo', (select count(*) from reservas where origem_ref = 'PZ-1' and status = 'ATIVA' and expira_em is null) = 3, null);

  -- quitação: baixa + VENDIDO + reserva na mesma chamada
  o := sacola_pagar(v1, 15.63, 'Crédito', null, 2, 4.5, 'pg1-b', null, null, 'x');
  insert into res values ('quitou: sacola VENDIDO', o.status = 'VENDIDO', o.status);
  insert into res values ('quitou: valores rateados com resíduo no último',
    (select array_agg(valor_vendido order by sku) from itens where sku in ('PZ1','PZ2','PZ3')) = array[8.54, 8.54, 8.55]::numeric[],
    (select array_agg(valor_vendido order by sku)::text from itens where sku in ('PZ1','PZ2','PZ3')));
  insert into res values ('quitou: soma vendida = total da sacola', (select sum(valor_vendido) from itens where sku in ('PZ1','PZ2','PZ3')) = 25.63, null);
  insert into res values ('quitou: itens VENDIDO sob a sacola, canal WhatsApp e comprador',
    (select bool_and(status = 'VENDIDO' and pedido_ref = 'PZ-1' and canal_venda = 'WhatsApp' and comprador = 'Ana') from itens where sku in ('PZ1','PZ2','PZ3')), null);
  insert into res values ('quitou: nenhuma reserva ATIVA da sacola', not exists (select 1 from reservas where origem_ref = 'PZ-1' and status = 'ATIVA'), null);
  insert into res values ('quitou: autor da baixa vem do JWT', (select bool_and(upd_by = 'vendedor@nogaria.com.br') from itens where sku in ('PZ1','PZ2','PZ3')), null);

  -- repetição com a mesma chave: sem pagamento duplicado e sem erro
  o := sacola_pagar(v1, 15.63, 'Crédito', null, 2, 4.5, 'pg1-b', null, null, 'x');
  insert into res values ('repetição pela chave: inofensiva', o.status = 'VENDIDO' and (select count(*) from orcamento_pagamentos where orcamento_id = v1) = 2, null);

  -- tudo ou nada: item já vendido faz a quitação falhar e o pagamento NÃO fica gravado
  m := null; begin perform sacola_pagar((select id from orcamentos where codigo = 'PZ-2'), 70, 'Pix', null, null, null, 'pg2-a', null, null, 'x');
  exception when others then m := sqlerrm; end;
  insert into res values ('falha na baixa: erro devolvido', m like '%PZ5%vendido%', m);
  insert into res values ('falha na baixa: pagamento desfeito', not exists (select 1 from orcamento_pagamentos where chave = 'pg2-a'), null);
  insert into res values ('falha na baixa: sacola e item intactos', (select status from orcamentos where codigo = 'PZ-2') = 'ABERTA'
    and (select status from itens where sku = 'PZ4') = 'PRONTO' and exists (select 1 from reservas where sku = 'PZ4' and status = 'ATIVA'), null);

  -- campanha encerrada: sem decisão recusa e nada muda; com decisão paga, baixa e registra no ledger
  m := null; d := null;
  begin perform sacola_pagar((select id from orcamentos where codigo = 'PZ-3'), 80, 'Pix', null, null, null, 'pg3-a', null, null, 'x');
  exception when others then get stacked diagnostics d = pg_exception_detail; m := sqlerrm; end;
  insert into res values ('campanha encerrada: exige decisão', m = 'DECISAO_CAMPANHA' and d::jsonb->0->>'sku' = 'PZ6', m);
  insert into res values ('campanha encerrada: recusa não grava pagamento', not exists (select 1 from orcamento_pagamentos where chave = 'pg3-a'), null);
  o := sacola_pagar((select id from orcamentos where codigo = 'PZ-3'), 80, 'Pix', null, null, null, 'pg3-a', null, true, 'x');
  insert into res values ('manteve promo: VENDIDO por 80', o.status = 'VENDIDO' and (select valor_vendido from itens where sku = 'PZ6') = 80, o.status);
  insert into res values ('autor da decisão vem do JWT, não do parâmetro',
    (select decidido_por = 'vendedor@nogaria.com.br' from campanha_vendas where sku = 'PZ6'), (select decidido_por from campanha_vendas where sku = 'PZ6'));
  insert into res values ('ledger: manteve_promo com valor vendido', (select decisao = 'manteve_promo' and valor_vendido = 80 and origem_ref = 'PZ-3' from campanha_vendas where sku = 'PZ6'), null);

  -- campanha ativa: paga direto e o trigger registra no_prazo
  o := sacola_pagar((select id from orcamentos where codigo = 'PZ-4'), 64, 'Pix', null, null, null, 'pg4-a', null, null, 'x');
  insert into res values ('ledger: venda no prazo', o.status = 'VENDIDO' and (select decisao = 'no_prazo' and valor_vendido = 64 from campanha_vendas where sku = 'PZ7'), null);

  -- valor acima do saldo: recusado, nada muda
  m := null; begin perform sacola_pagar((select id from orcamentos where codigo = 'PZ-5'), 61, 'Pix', null, null, null, 'pg5-x', null, null, 'x');
  exception when others then m := sqlerrm; end;
  insert into res values ('acima do saldo: recusado', m like 'Valor maior que o saldo%', m);
end $$;
reset role;
select set_config('request.jwt.claims', '', false) \gset

-- sacola_quitar: conclui a baixa de sacola quitada pelo fluxo antigo (pagamento sem baixa); com saldo não faz nada
do $$ declare o orcamentos; v5 uuid; begin
  select id into v5 from orcamentos where codigo = 'PZ-5';
  perform pagamento_registrar(v5, 20, 'Pix', null, null, null, 'pg5-a', null, 'sistema');
  o := sacola_quitar(v5, 'sistema');
  insert into res values ('quitar com saldo: nada muda', o.status = 'ABERTA' and (select status from itens where sku = 'PZ8') = 'PRONTO', o.status);
  perform pagamento_registrar(v5, 40, 'Pix', null, null, null, 'pg5-b', null, 'sistema');
  insert into res values ('fluxo antigo: quitada sem baixa', (select status from orcamentos where id = v5) = 'ABERTA', null);
end $$;
set role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"vendedor@nogaria.com.br"}', false) \gset
do $$ declare o orcamentos; begin
  o := sacola_quitar((select id from orcamentos where codigo = 'PZ-5'), 'x');
  insert into res values ('quitar: conclui a baixa (operador)', o.status = 'VENDIDO' and (select status = 'VENDIDO' and valor_vendido = 60 from itens where sku = 'PZ8')
    and not exists (select 1 from reservas where origem_ref = 'PZ-5' and status = 'ATIVA'), o.status);
  o := sacola_quitar((select id from orcamentos where codigo = 'PZ-5'), 'x');
  insert into res values ('quitar de novo: inofensivo', o.status = 'VENDIDO', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false) \gset

insert into res select 'anon não executa sacola_pagar', not has_function_privilege('anon','sacola_pagar(uuid,numeric,text,text,integer,numeric,text,timestamptz,boolean,text)','execute'), null;
insert into res select 'anon não executa sacola_quitar', not has_function_privilege('anon','sacola_quitar(uuid,text)','execute'), null;
insert into res select 'authenticated executa sacola_pagar', has_function_privilege('authenticated','sacola_pagar(uuid,numeric,text,text,integer,numeric,text,timestamptz,boolean,text)','execute'), null;
select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res;
