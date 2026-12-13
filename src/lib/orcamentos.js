// Orçamentos persistidos: criar, listar, enviar, reservar, cancelar e converter em venda — toda escrita por RPC
// (orcamento_criar / orcamento_transicao). Regras puras em orcamentosCore.js.
import { supabase } from "./supabase";
import { EMPRESA } from "./empresa";
import { snapshotItens, totais, podeTransitar, cotacaoParaSalvar } from "./orcamentosCore";

export const linkOrcamento = (slug) => `${window.location.origin}/o/${slug}`;

// itens: linhas de `itens` (preço de venda é congelado no snapshot). Código, slug, validade (48 h) e autor
// são do banco (RPC orcamento_criar). cotacao { taxa, em, fonte }: a do momento em que o orçamento foi
// gerado, congelada junto (null → orçamento só em reais).
export async function criarOrcamento(itens, { clienteNome, clienteWhatsapp, descontoPct = 0, vendedorNome, vendedorWhatsapp, cotacao = null } = {}) {
  const snap = snapshotItens(itens);
  const { data, error } = await supabase.rpc("orcamento_criar", {
    p_itens: snap, p_cliente_nome: clienteNome?.trim() || null, p_cliente_whatsapp: clienteWhatsapp?.replace(/\D/g, "") || null,
    p_desconto_pct: totais(snap, descontoPct).pct, p_vendedor_nome: vendedorNome?.trim() || null,
    p_vendedor_whatsapp: vendedorWhatsapp?.replace(/\D/g, "") || EMPRESA.whatsapp,
    p_cotacao: cotacaoParaSalvar(cotacao),
  });
  if (error) throw error;
  return data;
}

export async function listarOrcamentos({ status, q } = {}) {
  let query = supabase.from("orcamentos").select("*").order("criado_em", { ascending: false }).limit(200);
  if (status) query = query.eq("status", status);
  if (q?.trim()) query = query.or(`codigo.ilike.%${q.trim()}%,cliente_nome.ilike.%${q.trim()}%`);
  const { data, error } = await query;
  if (error) throw error;
  return data || [];
}

// Muda a etapa numa transação no banco (RPC orcamento_transicao), com os efeitos de cada uma:
// RESERVADO reserva os itens por 48 h (tudo ou nada; recusa se algum já estiver reservado por OUTRA origem);
// CANCELADO libera a reserva; VENDIDO baixa os itens (baixar_vendas, desconto rateado, sem venda parcial) e libera
// a reserva; ENTREGUE marca cada item entregue. Quem pode o quê é checado no banco.
export async function mudarStatus(orc, para, { canal = null } = {}) {
  if (!podeTransitar(orc.status, para)) throw new Error(`Orçamento ${orc.codigo}: ${orc.status} → ${para} não é permitido.`);
  const { data, error } = await supabase.rpc("orcamento_transicao", { p_id: orc.id, p_para: para, p_canal: canal });
  if (error) throw error;
  return data;
}

export const marcarEnviado = (orc) => mudarStatus(orc, "ENVIADO");
export const reservarOrcamento = (orc) => mudarStatus(orc, "RESERVADO");
export const cancelarOrcamento = (orc) => mudarStatus(orc, "CANCELADO");
export const confirmarVenda = (orc, _user, { canal = "B2C / Venda direta" } = {}) => mudarStatus(orc, "VENDIDO", { canal });

// Página pública: RPC SECURITY DEFINER (orcamento_publico) devolve UM orçamento por slug
// exato, só ENVIADO/RESERVADO não vencido e sem o WhatsApp do cliente. A tabela não
// tem leitura anônima (evita listar todos os orçamentos).
export async function buscarOrcamentoPublico(slug) {
  const { data, error } = await supabase.rpc("orcamento_publico", { p_slug: slug });
  if (error || !data?.length) return null;
  return data[0];
}
