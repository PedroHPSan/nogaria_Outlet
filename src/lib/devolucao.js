// Estorno de venda (devolução). Só a Bárbara (gestores_venda.pode_estornar): a trava é no banco, nas RPCs
// `venda_devolver_item` / `venda_devolver_sacola` (migration 20261205100000). O item volta sempre para PRONTO, sem
// republicar em canal nenhum. Os pagamentos da sacola são estornados ANTES, à mão (pagamento_estornar).
import { supabase } from "./supabase";

// Devolve uma venda avulsa. Item vendido numa sacola VENDIDO/ENTREGUE é encaminhado pela RPC para a devolução parcial
// (só ele sai da sacola). `recebidoFisicamente` é obrigatório se o item já foi ENTREGUE.
// Resolve com { sku, canais: [{ canal, estado }] } — canais onde a peça estava anunciada, para a equipe republicar.
export async function devolverItem(sku, motivo, recebidoFisicamente = false) {
  const { data, error } = await supabase.rpc("venda_devolver_item", {
    p_sku: sku, p_motivo: motivo, p_recebido_fisicamente: recebidoFisicamente,
  });
  if (error) throw error;
  return data;
}

// Devolve a sacola/orçamento inteiro (todos os itens vendidos dela). Recusa se ainda houver pagamento ativo.
// Resolve com { orcamento, itens: [{ sku, canais }] }.
export async function devolverSacola(orcamentoId, motivo, recebidoFisicamente = false) {
  const { data, error } = await supabase.rpc("venda_devolver_sacola", {
    p_orcamento: orcamentoId, p_motivo: motivo, p_recebido_fisicamente: recebidoFisicamente,
  });
  if (error) throw error;
  return data;
}

// Devolve UM item de uma sacola/orçamento vendido. Se o recebido passar do novo total, a RPC estorna o excedente sozinha
// (mais recente primeiro; o pagamento cortado é relançado com o restante). Resolve com
// { orcamento, itens: [{ sku, canais }], novo_total, reembolso, pagamentos_estornados, parcelas_apagadas, sacola_devolvida }.
export async function devolverItemDaSacola(orcamentoId, sku, motivo, recebidoFisicamente = false) {
  const { data, error } = await supabase.rpc("venda_devolver_item_da_sacola", {
    p_orcamento: orcamentoId, p_sku: sku, p_motivo: motivo, p_recebido_fisicamente: recebidoFisicamente,
  });
  if (error) throw error;
  return data;
}

// Sacola/orçamento vendido do item, com os pagamentos, para a prévia do estorno. Lê o `pedido_ref` do banco (o mesmo que
// a RPC usa, não o campo editado na tela). null = venda avulsa ou sacola em status que a RPC não devolve.
export async function buscarSacolaDaDevolucao(sku) {
  const item = await supabase.from("itens").select("pedido_ref").eq("sku", sku).single();
  if (item.error) throw item.error;
  if (!item.data.pedido_ref) return null;
  const orc = await supabase.from("orcamentos").select("*").eq("codigo", item.data.pedido_ref).maybeSingle();
  if (orc.error) throw orc.error;
  if (!orc.data || !["VENDIDO", "ENTREGUE"].includes(orc.data.status)) return null;
  const pag = await supabase.from("orcamento_pagamentos").select("*").eq("orcamento_id", orc.data.id);
  if (pag.error) throw pag.error;
  return { ...orc.data, pagamentos: pag.data };
}

export { resumoDevolucao, descricaoDevolucaoItem } from "./devolucaoCore.js";
