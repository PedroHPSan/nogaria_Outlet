// Estorno de venda (devolução). Só a Bárbara (gestores_venda.pode_estornar): a trava é no banco, nas RPCs
// `venda_devolver_item` / `venda_devolver_sacola` (migration 20261205100000). O item volta sempre para PRONTO, sem
// republicar em canal nenhum. Os pagamentos da sacola são estornados ANTES, à mão (pagamento_estornar).
import { supabase } from "./supabase";

// Devolve uma venda avulsa (sem sacola). `recebidoFisicamente` é obrigatório se o item já foi ENTREGUE.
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

export { resumoDevolucao } from "./devolucaoCore.js";
