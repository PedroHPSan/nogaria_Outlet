// Valor de venda já gravado: só gestor altera (a trava de verdade é o gatilho itens_guarda_valor_vendido,
// migration 20261205180000). A primeira gravação segue livre. `salvo` é o item como está no banco.
const VENDIDOS = ["VENDIDO", "ENTREGUE"];

export function campoVendaTravado(salvo, campo, gestor) {
  if (gestor || !VENDIDOS.includes(salvo?.status)) return false;
  return Number(salvo[campo] || 0) !== 0;
}

// Euro e cotação recalculam o valor em reais: travam também quando o valor vendido já está gravado.
export const euroTravado = (salvo, gestor) =>
  campoVendaTravado(salvo, "valor_vendido", gestor) || campoVendaTravado(salvo, "valor_vendido_eur", gestor);
