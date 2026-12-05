-- Estorno de venda (20261205100000_devolucao_venda.sql). Roda como supabase_admin; o JWT de cada usuário é simulado com
-- set_config('request.jwt.claims') + set role authenticated. Depois dos testes de pagamentos (mesmas migrations de base).
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;
grant select, insert, update, delete on itens, reservas, orcamentos, eventos, campanhas, campanha_itens, campanha_vendas to authenticated;
grant select on vendas_devolucoes, orcamento_pagamentos to authenticated;

-- gatilho do ledger de campanha (em produção vem de 20261107180000; aqui só liga a função recriada pela migration)
drop trigger if exists trg_campanha_vendas on public.orcamentos;
create trigger trg_campanha_vendas after update of status on public.orcamentos
  for each row execute function public.campanha_vendas_registrar();

insert into itens (sku, produto, status, preco_ideal) values
  ('D1','A','PRONTO',100),('D2','B','PRONTO',50),('D3','C','PRONTO',70),('D4','E','PRONTO',30),('D5','F','PRONTO',20);
insert into campanhas (id, nome) values ('00000000-0000-0000-0000-0000000000c1', 'Camp teste');
insert into campanha_itens (campanha_id, sku, desconto_pct) values ('00000000-0000-0000-0000-0000000000c1', 'D1', 10);
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome) values
  ('SAC-D1','sd1','ABERTA','[{"sku":"D1","preco":100,"campanha_id":"00000000-0000-0000-0000-0000000000c1","preco_cheio":110,"preco_promo":100,"campanha_decisao":"no_prazo"},{"sku":"D2","preco":50}]',150, now()+interval '1 day','whatsapp','Ze'),
  ('SAC-D2','sd2','ABERTA','[{"sku":"D5","preco":20}]',20, now()+interval '1 day','whatsapp','Bia');
insert into reservas (sku, canal, origem_tipo, origem_ref, status, expira_em) values
  ('D1','whatsapp','sacola','SAC-D1','ATIVA', now()+interval '1 day'),('D2','whatsapp','sacola','SAC-D1','ATIVA', now()+interval '1 day');

insert into listing_state (sku, canal, estado) values ('D1','whatsapp','publicado'),('D1','amazon','pausado'),('D3','instagram','publicado');
-- venda completa da SAC-D1 (pagamento + baixa + status), como o app faz; sem JWT de usuário = caminho de serviço
select pagamento_registrar((select id from orcamentos where codigo='SAC-D1'), 150, 'Pix', null, null, null, 'chave-d1', null, 'sistema') is not null;
select baixar_vendas('[{"sku":"D1","valor":100},{"sku":"D2","valor":50}]'::jsonb, 'WhatsApp', 'SAC-D1', 'Ze', 'sistema');
update orcamentos set status = 'VENDIDO' where codigo = 'SAC-D1';
-- venda avulsa (sem sacola) e uma entregue
select baixar_venda('D3', 70, 'B2C / Venda direta', 'FICHA-1', 'Maria', null, null, 'sistema');
select baixar_venda('D4', 30, 'B2C / Venda direta', 'FICHA-2', 'João', null, null, 'sistema');
select marcar_entregue('D4', 'sistema');
insert into res select 'setup: campanha_vendas registrou D1', exists (select 1 from campanha_vendas where sku='D1' and devolvido_em is null), null;

-- ---- quem NÃO pode -----------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"financeiro@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; v_orc uuid := (select id from orcamentos where codigo='SAC-D1'); begin
  insert into res values ('Valentina: pode_estornar_venda() = false', not pode_estornar_venda(), null);
  begin perform venda_devolver_sacola(v_orc, 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('Valentina NÃO devolve sacola', m like '%Só a Bárbara%', m); m := null;
  begin perform venda_devolver_item('D3', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('Valentina NÃO devolve item avulso', m like '%Só a Bárbara%', m); m := null;
end $$;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"aline@nogaria.com.br"}', false);
do $$ declare m text; begin
  insert into res values ('operador: pode_estornar_venda() = false', not pode_estornar_venda(), null);
  begin perform venda_devolver_item('D3', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('operador NÃO devolve item avulso', m like '%Só a Bárbara%', m); m := null;
  begin perform reabrir_estoque('D3', 'cliente devolveu', 'PRONTO', 'aline'); exception when others then m := sqlerrm; end;
  insert into res values ('reabrir_estoque fechado para usuário logado', m like '%permission denied%', m); m := null;
  begin update itens set status = 'PRONTO' where sku = 'D3'; exception when others then m := sqlerrm; end;
  insert into res values ('status voltando de VENDIDO por update direto: recusado', m like '%só por RPC%', m); m := null;
  begin update orcamentos set status = 'DEVOLVIDO' where codigo = 'SAC-D1'; exception when others then m := sqlerrm; end;
  insert into res values ('operador NÃO grava DEVOLVIDO direto na sacola', m like '%DEVOLVIDO só pela RPC%', m); m := null;
  begin insert into orcamentos (codigo, slug, status, itens, validade) values ('SAC-X','sx','DEVOLVIDO','[]', now()+interval '1 day'); exception when others then m := sqlerrm; end;
  insert into res values ('operador NÃO cria sacola já DEVOLVIDO', m like '%DEVOLVIDO só pela RPC%', m); m := null;
end $$;
reset role;
-- sem JWT de usuário (service_role/cron/admin): não passa, nem como superusuário
do $$ declare m text; begin
  insert into res values ('sem JWT: pode_estornar_venda() = false', not pode_estornar_venda(), null);
  begin perform venda_devolver_item('D3', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('sem JWT de usuário NÃO devolve (sem bypass de service_role)', m like '%Só a Bárbara%', m);
end $$;
insert into res select 'anon não executa as RPCs de devolução', not has_function_privilege('anon','venda_devolver_sacola(uuid,text,boolean)','execute')
  and not has_function_privilege('anon','venda_devolver_item(text,text,boolean)','execute'), null;
insert into res select 'service_role não executa as RPCs de devolução', not has_function_privilege('service_role','venda_devolver_sacola(uuid,text,boolean)','execute')
  and not has_function_privilege('service_role','venda_devolver_item(text,text,boolean)','execute'), null;
insert into res select 'service_role não executa pode_estornar_venda', not has_function_privilege('service_role','pode_estornar_venda()','execute'), null;
insert into res select 'núcleo interno não é chamável pela API', not has_function_privilege('authenticated','venda_devolver_sku_interno(text,uuid,text,text,boolean,text)','execute')
  and not has_function_privilege('service_role','venda_devolver_sku_interno(text,uuid,text,text,boolean,text)','execute'), null;
insert into res select 'só a Bárbara tem pode_estornar', (select array_agg(email order by email) from gestores_venda where pode_estornar) = array['barbaranogueira@nogaria.com.br'], null;

-- ---- Bárbara: regras -----------------------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"barbaranogueira@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; v_orc uuid := (select id from orcamentos where codigo='SAC-D1'); r jsonb; begin
  insert into res values ('Bárbara: pode_estornar_venda() = true', pode_estornar_venda(), null);
  begin perform venda_devolver_sacola(v_orc, 'x', false); exception when others then m := sqlerrm; end;
  insert into res values ('motivo curto recusado', m like '%motivo%', m); m := null;
  begin perform venda_devolver_item('D1', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('item de sacola vendida: devolve a sacola inteira', m like '%devolva a sacola inteira%', m); m := null;
  begin perform venda_devolver_sacola(v_orc, 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('sacola com pagamento ativo: estornar o pagamento primeiro', m like '%Estorne os pagamentos%', m); m := null;
  begin perform venda_devolver_item('D4', 'cliente devolveu', false); exception when others then m := sqlerrm; end;
  insert into res values ('item ENTREGUE exige confirmar que a peça voltou', m like '%voltou fisicamente%', m); m := null;
  begin perform venda_devolver_item('D5', 'cliente devolveu', true); exception when others then m := sqlerrm; end;
  insert into res values ('item que não está vendido: recusado', m like '%só item VENDIDO/ENTREGUE%', m); m := null;
  begin perform venda_devolver_sacola((select id from orcamentos where codigo='SAC-D2'), 'cliente devolveu', true); exception when others then m := sqlerrm; end;
  insert into res values ('sacola ABERTA (não vendida): recusada', m like '%só venda concluída%', m); m := null;
end $$;
-- a Bárbara estorna o pagamento (como combinado) e então devolve a sacola
select pagamento_estornar((select id from orcamento_pagamentos where chave='chave-d1'), 'cliente devolveu tudo', 'ignorado');
select venda_devolver_sacola((select id from orcamentos where codigo='SAC-D1'), 'cliente devolveu tudo', false);
select venda_devolver_item('D3', 'defeito', false);
select venda_devolver_item('D4', 'defeito', true);
reset role;

insert into res select 'sacola devolvida: itens voltam PRONTO',
  (select count(*) from itens where sku in ('D1','D2','D3','D4') and status::text = 'PRONTO') = 4, null;
insert into res select 'dados da venda zerados',
  (select count(*) from itens where sku in ('D1','D2','D3','D4') and (valor_vendido is not null or vendido_em is not null or entregue_em is not null
     or pedido_ref is not null or comprador is not null or canal_venda is not null)) = 0, null;
insert into res select 'sacola vira DEVOLVIDO', (select status from orcamentos where codigo='SAC-D1') = 'DEVOLVIDO', null;
insert into res select 'snapshot: 4 devoluções com valor, motivo e autor do JWT',
  (select count(*) from vendas_devolucoes where devolvido_por = 'barbaranogueira@nogaria.com.br') = 4
  and (select (venda->>'valor_vendido')::numeric from vendas_devolucoes where sku='D1') = 100
  and (select orcamento_codigo from vendas_devolucoes where sku='D1') = 'SAC-D1'
  and (select recebido_fisicamente from vendas_devolucoes where sku='D4') and (select status_anterior from vendas_devolucoes where sku='D4') = 'ENTREGUE', null;
insert into res select 'evento do item guarda motivo e venda anterior',
  exists (select 1 from eventos where sku='D3' and acao='status:PRONTO' and detalhe like '%defeito%' and detalhe like '%FICHA-1%'), null;
insert into res select 'reserva CONFIRMADA fica como histórico', (select count(*) from reservas where origem_ref='SAC-D1' and status='CONFIRMADA') = 2, null;
insert into res select 'pagamento estornado, sem saldo ativo', (select count(*) from orcamento_pagamentos where chave='chave-d1' and estornado_em is not null) = 1, null;
insert into res select 'WhatsApp publicado: catalogo.repor enfileirado e item_disponivel', (select count(*) from integracao_jobs where tipo = 'catalogo.repor' and payload->>'sku' = 'D1') = 1
  and item_disponivel('D1'), null;
insert into res select 'sem listing WhatsApp: nenhum repor (D3 só tinha Instagram)', (select count(*) from integracao_jobs where tipo = 'catalogo.repor' and payload->>'sku' = 'D3') = 0, null;
insert into res select 'canais informados (amazon pausada, instagram) e nada republicado', (select estado from listing_state where sku='D1' and canal='amazon') = 'pausado'
  and (select count(*) from integracao_jobs where tipo in ('amazon.quantidade') and payload->>'sku' in ('D1','D3')) = 0, null;
insert into res select 'campanha: venda devolvida some do ledger ativo', (select devolvido_em is not null from campanha_vendas where sku='D1'), null;
insert into res select 'campanha_resultado não conta a venda devolvida',
  coalesce((campanha_resultado('00000000-0000-0000-0000-0000000000c1')->'por_decisao'->'no_prazo'->>'itens')::int, 0) = 0
  and jsonb_array_length(campanha_resultado('00000000-0000-0000-0000-0000000000c1')->'vendas') = 0, null;

-- ---- devolução repetida e nova venda ------------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","email":"barbaranogueira@nogaria.com.br"}', false);
set role authenticated;
do $$ declare m text; begin
  begin perform venda_devolver_sacola((select id from orcamentos where codigo='SAC-D1'), 'de novo', false); exception when others then m := sqlerrm; end;
  insert into res values ('devolução repetida da sacola: recusada', m like '%DEVOLVIDO%', m); m := null;
  begin perform venda_devolver_item('D3', 'de novo', false); exception when others then m := sqlerrm; end;
  insert into res values ('devolução repetida do item: recusada', m like '%só item VENDIDO/ENTREGUE%', m); m := null;
  begin perform pagamento_registrar((select id from orcamentos where codigo='SAC-D1'), 10, 'Pix', null, null, null, 'chave-pos', null, 'x'); exception when others then m := sqlerrm; end;
  insert into res values ('sacola DEVOLVIDO não recebe pagamento', m like '%DEVOLVIDO%', m); m := null;
end $$;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"aline@nogaria.com.br"}', false);
do $$ declare m text; begin
  begin update orcamentos set status = 'VENDIDO' where codigo = 'SAC-D1'; exception when others then m := sqlerrm; end;
  insert into res values ('operador NÃO reabre sacola DEVOLVIDO por update direto', m like '%DEVOLVIDO só pela RPC%', m); m := null;
  begin perform baixar_venda('D3', 65, 'WhatsApp', 'FICHA-9', 'Carla', null, null, 'aline'); exception when others then m := 'ERRO: ' || sqlerrm; end;
  insert into res values ('item devolvido vende de novo (baixar_venda)', m is null, m); m := null;
end $$;
reset role;
insert into res select 'após a nova venda: D3 VENDIDO com os dados novos', (select status::text from itens where sku='D3') = 'VENDIDO'
  and (select valor_vendido from itens where sku='D3') = 65 and (select pedido_ref from itens where sku='D3') = 'FICHA-9', null;

-- nova venda de D1 numa sacola de campanha: o ledger volta a registrar (a linha devolvida é reaproveitada)
insert into orcamentos (codigo, slug, status, itens, total, validade, origem, cliente_nome) values
  ('SAC-D3','sd3','ABERTA','[{"sku":"D1","preco":100,"campanha_id":"00000000-0000-0000-0000-0000000000c1","preco_cheio":110,"preco_promo":100,"campanha_decisao":"no_prazo"}]',100, now()+interval '1 day','whatsapp','Lia');
select pagamento_registrar((select id from orcamentos where codigo='SAC-D3'), 100, 'Pix', null, null, null, 'chave-d3', null, 'sistema');
select baixar_venda('D1', 100, 'WhatsApp', 'SAC-D3', 'Lia', null, null, 'sistema');
update orcamentos set status = 'VENDIDO' where codigo = 'SAC-D3';
insert into res select 'campanha: nova venda do mesmo SKU volta a contar', (select devolvido_em is null and origem_ref = 'SAC-D3' from campanha_vendas where sku='D1')
  and (campanha_resultado('00000000-0000-0000-0000-0000000000c1')->'por_decisao'->'no_prazo'->>'itens')::int = 1, null;

-- migration idempotente: reaplicar não muda o estado (o script de teste reaplica o arquivo depois deste)
select case when ok then 'PASS' else 'FAIL' end || ' | ' || teste || coalesce(' | ' || detalhe, '') from res;
