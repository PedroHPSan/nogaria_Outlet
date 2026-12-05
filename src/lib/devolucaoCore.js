// Parte pura (sem Supabase) do estorno de venda, testável em Node.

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
  return t;
}
