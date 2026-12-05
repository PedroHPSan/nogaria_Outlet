-- Escrita só de gestor, trilha de eventos e valor de venda (20261205180000).
\set QUIET on
create temp table res (teste text, ok boolean, detalhe text);
grant all on res to authenticated;

-- preparo (sem JWT = contexto de sistema, liberado)
insert into gestores_venda (email, nome) values ('gestor@exemplo.test', 'Gestor de teste') on conflict do nothing;
insert into itens (sku, produto, status, valor_vendido, taxa_venda, frete_pago) values
  ('T-V','vendido avulso','VENDIDO',100,5,null), ('T-S','sem valor','VENDIDO',null,0,null), ('T-R','a renomear','PRONTO',null,null,null);
insert into destinos (v) values ('a'); insert into pricing_config (v) values ('a'); insert into empresa_config (v) values ('a');
insert into canais (codigo, nome) values ('t-canal','T') on conflict do nothing;
insert into lote_custos_extra (sku, v) values ('T-R','x');
insert into eventos (sku, acao) values ('T-R','criado');
insert into lotes (lote) values (900);
insert into res values ('sistema (sem JWT) escreve normalmente', (select count(*) from pricing_lote_custo where lote = 900) = 1, null);

-- operador
set role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","email":"operador@exemplo.test"}', false) \gset
do $$ declare t text; m text; begin
  foreach t in array array['pricing_config','pricing_v2_param','custos_globais','item_custo_snapshot','empresa_config','destinos'] loop
    m := null; begin execute format('insert into %I (v) values (%L)', t, 'op'); exception when insufficient_privilege then m := sqlerrm; end;
    insert into res values ('operador não inclui em ' || t, m like '%alteram este cadastro%', m);
  end loop;
  m := null; begin update destinos set v = 'op'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não altera destino (erro, não 0 linhas)', m like '%alteram este cadastro%', m);
  m := null; begin delete from empresa_config; exception when others then m := sqlerrm; end;
  insert into res values ('operador não apaga configuração', m like '%alteram este cadastro%', m);
  m := null; begin update canais set ativo = false where codigo = 't-canal'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não desliga canal', m like '%alteram este cadastro%', m);

  m := null; begin insert into lotes (lote) values (901); exception when others then m := sqlerrm; end;
  insert into res values ('operador cria lote e a sincronização em cascata passa', m is null and (select count(*) from pricing_lote_custo where lote = 901) = 1, m);
  m := null; begin update itens set lote = 901 where sku = 'T-S'; update itens set custo_direto = 12 where sku = 'T-S'; exception when others then m := sqlerrm; end;
  insert into res values ('operador grava custo da peça e o lote sincroniza em cascata', m is null and (select referencia from lotes where lote = 901) = 'sync' and (select v from pricing_lote_custo where lote = 901) = 'item', m);
  m := null; begin update lotes set referencia = 'op' where lote = 901; exception when others then m := sqlerrm; end;
  insert into res values ('operador não altera lote', m like '%alteram este cadastro%', m);
  m := null; begin delete from lotes where lote = 901; exception when others then m := sqlerrm; end;
  insert into res values ('operador não exclui lote', m like '%alteram este cadastro%', m);

  m := null; begin insert into eventos (sku, acao) values ('T-V','nota'); exception when others then m := sqlerrm; end;
  insert into res values ('operador inclui evento', m is null, m);
  m := null; begin update eventos set acao = 'forjado' where sku = 'T-V'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não reescreve evento', m like '%alteram ou apagam eventos%', m);
  m := null; begin delete from eventos where sku = 'T-V'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não apaga evento', m like '%alteram ou apagam eventos%', m);
  m := null; begin update eventos set sku = 'T-V' where sku = 'T-R'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não move histórico de item que existe', m like '%alteram ou apagam eventos%', m);
  -- históricos sem item (caixa, item excluído, sem sku) não podem ser pendurados em outro item
  insert into eventos (sku, acao) values ('CX-1','caixa:fechada'), ('T-APAGADO','nota'), (null,'canal:x');
  m := null; begin update eventos set sku = 'T-V' where sku = 'CX-1'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não move histórico de caixa para item', m like '%alteram ou apagam eventos%', m);
  m := null; begin update eventos set sku = 'T-V' where sku = 'T-APAGADO'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não move histórico de item excluído', m like '%alteram ou apagam eventos%', m);
  m := null; begin update eventos set sku = 'T-V' where sku is null; exception when others then m := sqlerrm; end;
  insert into res values ('operador não move evento sem sku', m like '%alteram ou apagam eventos%', m);
  m := null; begin update itens set sku = 'T-R2' where sku = 'T-R'; exception when others then m := sqlerrm; end;
  insert into res values ('troca de SKU: o banco religa o histórico e cascateia o custo extra', m is null and (select count(*) from eventos where sku = 'T-R2') >= 1 and not exists (select 1 from eventos where sku = 'T-R') and (select count(*) from lote_custos_extra where sku = 'T-R2') = 1, m);
  m := null; begin update eventos set sku = 'T-R2' where sku = 'T-R'; exception when others then m := sqlerrm; end;
  insert into res values ('religação antiga do front vira no-op sem erro', m is null, m);

  m := null; begin update itens set valor_vendido = 90 where sku = 'T-V'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não muda valor de venda avulsa', m like '%venda já registrada%', m);
  m := null; begin update itens set taxa_venda = 1 where sku = 'T-V'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não muda taxa já gravada', m like '%venda já registrada%', m);
  m := null; begin update itens set valor_vendido = null where sku = 'T-V'; exception when others then m := sqlerrm; end;
  insert into res values ('operador não apaga valor de venda', m like '%venda já registrada%', m);
  m := null; begin update itens set valor_vendido = 100.00, taxa_venda = 5, frete_pago = 0, comprador = 'x' where sku = 'T-V'; exception when others then m := sqlerrm; end;
  insert into res values ('regravar a ficha sem mudar valores passa', m is null, m);
  m := null; begin update itens set valor_vendido = 50, taxa_venda = null, frete_pago = 7 where sku = 'T-S'; exception when others then m := sqlerrm; end;
  insert into res values ('primeira gravação de valor e frete é livre', m is null, m);
end $$;

-- gestor
select set_config('request.jwt.claims', '{"role":"authenticated","email":"gestor@exemplo.test"}', false) \gset
do $$ declare m text; begin
  begin
    update destinos set v = 'g'; insert into pricing_config (v) values ('g'); update lotes set referencia = 'g' where lote = 901;
    update itens set valor_vendido = 80, taxa_venda = 2 where sku = 'T-V'; delete from eventos where sku = 'T-V';
  exception when others then m := sqlerrm; end;
  insert into res values ('gestor altera cadastro, lote, venda e eventos', m is null, m);
end $$;
reset role;
select set_config('request.jwt.claims', '', false) \gset
select case when ok then 'PASS' else 'FAIL' end, teste, coalesce(detalhe, '') from res;
