// Parte pura (sem Supabase) do estorno de venda, testável em Node.
import { totais } from "./orcamentosCore.js";
import { valorRecebido } from "./sacolasCore.js";

const r2 = (n) => Math.round((Number(n) + Number.EPSILON) * 100) / 100;
const brl = (v) => Number(v).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });

// Prévia da devolução de UM item da sacola (mesma conta da RPC venda_devolver_item_da_sacola): novo total sem o item e
// quanto do recebido passa dele — esse excedente a RPC estorna sozinha e precisa voltar ao cliente.
export function previaDevolucaoItem(sacola, sku, pagoAtivo) {
  const restantes = (sacola?.itens || []).filter((i) => i.sku !== sku);
  const novoTotal = totais(restantes, sacola?.desconto_pct).total;
  return { novoTotal, reembolso: Math.max(0, r2((Number(pagoAtivo) || 0) - novoTotal)), ultimo: restantes.length === 0 };
}

// Descrição do modal ao devolver um item de sacola (tela de Sacolas e tela do item). `sacola` vem com `pagamentos`.
export function descricaoDevolucaoItem(sacola, sku) {
  const pago = valorRecebido(sacola);
  const pv = previaDevolucaoItem(sacola, sku, pago);
  return `Só este item sai da sacola ${sacola.codigo} de ${sacola.cliente_nome || "cliente"}. Novo total: ${brl(pv.novoTotal)}.`
    + (pv.reembolso > 0 ? ` Recebido ${brl(pago)}: ${brl(pv.reembolso)} serão estornados do pagamento e devolvidos ao cliente.` : "")
    + (pv.ultimo ? " É o último item: a sacola fica como devolvida." : "");
}

// Texto pt-BR do resultado. WhatsApp: o catálogo repõe a peça sozinho (job catalogo.repor + feed). Amazon fica pausada e
// o comentário "VENDIDO" do Instagram não se desfaz: esses canais a equipe republica à mão.
export function resumoDevolucao(res) {
  const itens = res?.itens || (res ? [res] : []);
  const todos = [...new Set(itens.flatMap((i) => (i.canais || []).map((c) => c.canal)))];
  const manuais = todos.filter((c) => c !== "whatsapp");
  const repoeWhats = itens.some((i) => i.catalogo_whatsapp_reposto);
  const um = itens.length === 1;
  let t = `${itens.length} ${um ? "item voltou" : "itens voltaram"} para PRONTO e ${um ? "está disponível" : "estão disponíveis"} para venda.`;
  if (repoeWhats) t += " O catálogo do WhatsApp repõe a peça sozinho.";
  if (manuais.length) t += ` Republique à mão onde estava anunciado: ${manuais.join(", ")}.`;
  if (manuais.includes("instagram")) t += " No Instagram o comentário \"VENDIDO\" não se desfaz: faça um novo post.";
  if (Number(res?.reembolso) > 0) t += ` ${brl(res.reembolso)} do pagamento foram estornados: devolva esse valor ao cliente.`;
  if (res?.parcelas_apagadas) t += " O plano de parcelas foi apagado: combine as parcelas de novo.";
  return t;
}
