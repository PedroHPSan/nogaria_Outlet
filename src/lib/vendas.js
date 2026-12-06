// Vendas, entrega e lucratividade por lote. Lógica de dados isolada dos componentes,
// espelhando o padrão de conferencia.js/caixas.js. 1 SKU = 1 unidade → a venda é 1:1
// com o item, gravada como colunas em `itens` (sem tabela `vendas`).
import { supabase } from "./supabase";
import { lerTodas } from "./paginar.js";

// Registra a venda de um item pela RPC `baixar_venda` (atômica): grava os detalhes (valor bruto,
// canal real, taxa, frete, comprador, nº do pedido) + VENDIDO + `vendido_em` + auditoria, e recusa
// item já vendido ou reservado por outra origem.
// `dados` traz os campos do card "Venda" do ItemDetail.
export async function registrarVenda(sku, dados, user) {
  const { error } = await supabase.rpc("baixar_venda", {
    p_sku: sku,
    p_valor: dados.valor_vendido ?? null,
    p_canal_venda: dados.canal_venda || null,
    p_pedido_ref: dados.pedido_ref?.trim() || null,
    p_comprador: dados.comprador?.trim() || null,
    p_taxa: dados.taxa_venda ?? null,
    p_frete: dados.frete_pago ?? null,
    p_user: user.email,
  });
  if (error) throw error;
}

// Colunas de venda de `itens` que só mudam pela RPC item_venda_detalhes (o banco revoga a escrita direta, #196).
export const CAMPOS_VENDA = ["valor_vendido", "canal_venda", "taxa_venda", "frete_pago", "comprador", "pedido_ref",
  "valor_vendido_eur", "cotacao_eur_brl", "cotacao_eur_em"];

// Grava os detalhes da venda (só as chaves de `dados` que estão em CAMPOS_VENDA). Quem pode mudar valor já gravado,
// cotação e nº do pedido é checado no banco. Devolve a linha atualizada.
export async function salvarDetalhesVenda(sku, dados) {
  const p_dados = Object.fromEntries(CAMPOS_VENDA.filter((k) => k in dados).map((k) => [k, dados[k] ?? null]));
  const { data, error } = await supabase.rpc("item_venda_detalhes", { p_sku: sku, p_dados });
  if (error) throw error;
  return data;
}

const CAMPOS_VENDA_NUMERICOS = ["valor_vendido", "taxa_venda", "frete_pago", "valor_vendido_eur", "cotacao_eur_brl"];

// Algum campo de venda difere do que está gravado? Nos numéricos, "12.50" e 12.5 (e vazio e zero) contam como iguais.
export const vendaMudou = (dados, salvo) =>
  CAMPOS_VENDA.some((k) => k in dados && String(dados[k] ?? "") !== String(salvo?.[k] ?? "")
    && !(CAMPOS_VENDA_NUMERICOS.includes(k) && Number(dados[k] ?? 0) === Number(salvo?.[k] ?? 0)));

// Marca um item já vendido como entregue/enviado ao comprador pela RPC `marcar_entregue`
// (só VENDIDO → ENTREGUE; carimba entregue_em e grava o evento no banco).
export async function marcarEntregue(sku, user) {
  const { error } = await supabase.rpc("marcar_entregue", { p_sku: sku, p_user: user.email });
  if (error) throw error;
}

// Vendas agregadas por método (canal_venda). Inclui VENDIDO e ENTREGUE. Agrega no
// cliente (sem view): canais reais de venda são livres e poucos. "Não informado"
// agrupa vendas sem canal preenchido.
export async function carregarVendasPorCanal() {
  const rows = await lerTodas((de, ate) => supabase
    .from("itens")
    .select("canal_venda, valor_vendido")
    .in("status", ["VENDIDO", "ENTREGUE"])
    .order("sku")
    .range(de, ate));
  const map = {};
  for (const r of rows) {
    const k = r.canal_venda || "Não informado";
    const m = (map[k] = map[k] || { canal: k, n: 0, total: 0 });
    m.n++;
    m.total += Number(r.valor_vendido) || 0;
  }
  return Object.values(map).sort((a, b) => b.total - a.total);
}

// Lê o resultado realizado por lote (view vw_lote_resultado), paginando para não travar
// em 1.000 linhas caso haja muitos lotes.
export async function carregarResultadoLotes() {
  return lerTodas((de, ate) => supabase.from("vw_lote_resultado").select("*").order("lote").range(de, ate));
}
