// Orçamento persistido (PURO): status, transições, totais com desconto, validade,
// mensagem para o cliente. Sem rede — importável em testes Node.
import { precoVenda } from "./export.js";
import { eurTexto, textoCotacao } from "./precoEuro.js";

export const STATUS_ORC = ["RASCUNHO", "ENVIADO", "RESERVADO", "ABERTA", "VENDIDO", "ENTREGUE", "CANCELADO", "EXPIRADO", "DEVOLVIDO"];
export const HORAS_VALIDADE = 48;
// Sacola de WhatsApp (status ABERTA): prazo para o cliente pagar.
export const DIAS_PRAZO_SACOLA = 3;

const TRANSICOES = {
  RASCUNHO: ["ENVIADO", "RESERVADO", "CANCELADO"],
  ENVIADO: ["RESERVADO", "VENDIDO", "CANCELADO", "EXPIRADO"],
  RESERVADO: ["VENDIDO", "CANCELADO", "EXPIRADO"],
  ABERTA: ["VENDIDO", "CANCELADO", "EXPIRADO"],
  VENDIDO: ["ENTREGUE"], ENTREGUE: [], CANCELADO: [], EXPIRADO: [], DEVOLVIDO: [], // DEVOLVIDO só pela RPC venda_devolver_sacola
};
export const podeTransitar = (de, para) => (TRANSICOES[de] || []).includes(para);
export const terminal = (status) => (TRANSICOES[status] || []).length === 0;

const r2 = (x) => Math.round((x + Number.EPSILON) * 100) / 100;

export const codigoOrcamento = (seq) => `ORC-${String(seq).padStart(4, "0")}`;
export function proximoSeq(ultimoCodigo) {
  const m = String(ultimoCodigo || "").match(/(\d+)$/);
  return (m ? parseInt(m[1], 10) : 0) + 1;
}

export const validadeEm = (agora = new Date(), horas = HORAS_VALIDADE) =>
  new Date(new Date(agora).getTime() + horas * 3600000).toISOString();

export const prazoSacola = (agora = new Date(), dias = DIAS_PRAZO_SACOLA) =>
  new Date(new Date(agora).getTime() + dias * 86400000).toISOString();

// ENVIADO/RESERVADO/ABERTA vencidos passam a EXPIRADO só na leitura (sem job).
export function statusEfetivo(orc, agora = new Date()) {
  if (["ENVIADO", "RESERVADO", "ABERTA"].includes(orc?.status) && orc.validade && new Date(orc.validade) < new Date(agora)) return "EXPIRADO";
  return orc?.status;
}

export const reservaAtiva = (item, agora = new Date()) =>
  !!item?.reservado_ate && new Date(item.reservado_ate) > new Date(agora);

// Snapshot do que o cliente viu: preço de venda congelado no momento do orçamento.
export const snapshotItens = (itens) =>
  (itens || []).map((it) => ({
    sku: it.sku, produto: it.produto || it.sku, marca: it.marca || "",
    preco: precoVenda(it) ?? null, estado: it.estado || "",
  }));

// Totais com desconto % global. Itens sem preço ficam fora do total ("sob consulta").
export function totais(itens, descontoPct = 0) {
  const pct = Math.min(90, Math.max(0, Number(descontoPct) || 0));
  const subtotal = r2((itens || []).reduce((s, i) => s + (Number(i.preco) > 0 ? Number(i.preco) : 0), 0));
  const desconto = r2(subtotal * (pct / 100));
  return { subtotal, desconto, total: r2(subtotal - desconto), pct, semPreco: (itens || []).filter((i) => !(Number(i.preco) > 0)).map((i) => i.sku) };
}

// Valor vendido por item (desconto proporcional); o último absorve o resíduo de
// centavos para a soma bater com o total do orçamento.
export function valoresPorItem(itens, descontoPct = 0) {
  const lista = (itens || []).filter((i) => Number(i.preco) > 0);
  const t = totais(itens, descontoPct);
  let acum = 0;
  return lista.map((i, idx) => {
    const v = idx === lista.length - 1 ? r2(t.total - acum) : r2(Number(i.preco) * (1 - t.pct / 100));
    acum = r2(acum + v);
    return { sku: i.sku, valor: v };
  });
}

// Itens cujo valor FINAL (já com o desconto do orçamento) fica abaixo do piso (custo + taxas).
// `pisos` = { sku: piso }. Sem piso conhecido para o sku, não acusa nada.
export function abaixoDoPiso(itens, descontoPct = 0, pisos = {}) {
  return valoresPorItem(itens, descontoPct)
    .filter((v) => Number(pisos[v.sku]) > 0 && v.valor < Number(pisos[v.sku]))
    .map((v) => ({ sku: v.sku, valor: v.valor, piso: Number(pisos[v.sku]) }));
}

// Cotação do euro congelada no orçamento (colunas cotacao_eur*). Sem cotação → null (orçamento só em R$).
export function cotacaoDoOrcamento(orc) {
  const taxa = Number(orc?.cotacao_eur);
  if (!(taxa > 0) || !orc?.cotacao_eur_em) return null;
  return { taxa, em: orc.cotacao_eur_em, fonte: orc.cotacao_eur_fonte || null };
}

// Parâmetro p_cotacao da RPC orcamento_criar: { taxa, em (ISO), fonte } ou null se a cotação for inválida.
export function cotacaoParaSalvar(cotacao) {
  const taxa = Number(cotacao?.taxa);
  const em = cotacao?.em != null ? new Date(cotacao.em) : null;
  if (!(taxa > 0) || !em || Number.isNaN(em.getTime())) return null;
  return { taxa, em: em.toISOString(), fonte: cotacao.fonte ? String(cotacao.fonte).slice(0, 40) : null };
}

// Valor no texto do orçamento salvo. Com cotação o € vem PRIMEIRO ("72,25 € · R$ 289"; com
// negrito: "*72,25 €* · R$ 289"), porque é o valor que o comprador na Europa lê.
// Mesma regra do modo euro (precoMisto). Sem cotação → só "R$ 289".
const valorEurPrimeiro = (valor, cotacao, { negrito = false } = {}) => {
  const e = cotacao ? eurTexto(valor, cotacao.taxa, { negrito }) : "";
  return e ? `${e} · ${brl(valor)}` : brl(valor);
};

const brl = (v) => `R$ ${Number(v).toLocaleString("pt-BR", { minimumFractionDigits: Number.isInteger(Number(v)) ? 0 : 2, maximumFractionDigits: 2 })}`;
const dataHora = (iso) => new Date(iso).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });

// Texto para o vendedor mandar ao cliente (WhatsApp). Com cotação congelada, cada valor sai também em €
// e a cotação usada (a do momento da geração) vai junto.
export function mensagemCliente(orc, link) {
  const t = totais(orc.itens, orc.desconto_pct);
  const cot = cotacaoDoOrcamento(orc);
  const linhas = (orc.itens || []).map((i) => `• ${i.produto} (${i.sku}) — ${Number(i.preco) > 0 ? valorEurPrimeiro(i.preco, cot, { negrito: true }) : "sob consulta"}`);
  const cab = `Orçamento ${orc.codigo} — Nogária Outlet${orc.cliente_nome ? ` para ${orc.cliente_nome}` : ""}`;
  const rod = [
    t.pct ? `Desconto de ${t.pct}%: -${brl(t.desconto)}` : null,
    `*Total: ${valorEurPrimeiro(t.total, cot)}*${t.semPreco.length ? " (+ itens sob consulta)" : ""}`,
    cot && t.total > 0 ? textoCotacao(cot) : null,
    orc.validade ? `Válido até ${dataHora(orc.validade)}` : null,
    link ? `Veja e reserve: ${link}` : null,
  ].filter(Boolean);
  return [cab, "", ...linhas, "", ...rod].join("\n");
}

// Mensagem que o CLIENTE envia ao tocar "Quero reservar" na página pública.
export const mensagemAceite = (orc) => {
  const total = totais(orc.itens, orc.desconto_pct).total;
  return `Olá! Quero reservar o orçamento ${orc.codigo} (${valorEurPrimeiro(total, cotacaoDoOrcamento(orc))}).`;
};
