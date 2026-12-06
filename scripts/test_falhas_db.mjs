// Erro devolvido pelo banco não pode virar sucesso nem total parcial. Rode: npm run test:falhasdb
import assert from "node:assert/strict";
import { chamadas, responderCom } from "./fake_supabase.mjs";

const { contarItensPorCaixa, atualizarCaixa, registrarChegada, concluirConferencia } = await import("../src/lib/caixas.js");
const { alocarCaixaNaSala } = await import("../src/lib/salas.js");
const { enviarFoto, apagarFoto, marcarFotoFeita, copiarFotos } = await import("../src/lib/fotos.js");
const { atribuirLote } = await import("../src/lib/conferencia.js");
const { listarItensCatalogo } = await import("../src/lib/catalogo.js");
const { carregarVendasPorCanal, carregarResultadoLotes } = await import("../src/lib/vendas.js");
const { listarCalcados } = await import("../src/lib/portfolio.js");
const { cancelarSacola, tirarDaSacola, renovarSacola } = await import("../src/lib/sacolas.js");

let passou = 0;
const ok = (msg) => { passou++; console.log(`  ok  ${msg}`); };
const falhou = { data: null, error: new Error("falhou") };

console.log("leituras paginadas");
const pagina = Array.from({ length: 1000 }, () => ({ caixa_id: "CX-001" }));
let n = 0;
responderCom(() => (n++ === 0 ? { data: pagina, error: null } : falhou));
await assert.rejects(contarItensPorCaixa(), /falhou/); ok("falha na 2ª página não vira contagem parcial");

const cheia = Array.from({ length: 1000 }, (_, i) => ({ sku: `NOG-001-${i}` }));
for (const [nome, ler] of [
  ["catálogo", () => listarItensCatalogo()],
  ["vendas por método", () => carregarVendasPorCanal()],
  ["resultado por lote", () => carregarResultadoLotes()],
  ["calçados", () => listarCalcados()],
]) {
  let p = 0;
  responderCom(() => (p++ === 0 ? { data: cheia, error: null } : falhou));
  await assert.rejects(ler(), /falhou/); ok(`${nome}: falha na 2ª página é propagada`);
}
let lote = 0;
responderCom(() => (lote++ === 0 ? { data: [], error: null } : falhou));
await assert.rejects(listarItensCatalogo({ skus: cheia.slice(0, 200).map((i) => i.sku) }), /falhou/);
ok("catálogo: falha no 2º bloco de SKUs é propagada");

const user = { email: "teste@exemplo.test" };
const feliz = { data: [{ sku: "NOG-001-001" }], error: null };
const quebrarEm = (tabela, op) => responderCom((c) => (c.tabela === tabela && c.op === op ? falhou : feliz));
const fez = (tabela, op) => chamadas.some((c) => c.tabela === tabela && c.op === op);

console.log("escritas em caixas e salas");
quebrarEm("itens", "update");
await assert.rejects(atualizarCaixa("CX-001", { destino: "X" }, user), /itens dela/); ok("atualizar caixa acusa itens não propagados");
await assert.rejects(registrarChegada("CX-001", { chegou_em: "2026-12-05" }, user), /itens dela/); ok("chegada acusa itens não atualizados");
await assert.rejects(alocarCaixaNaSala("CX-001", "SALA-001", user), /itens dela/); ok("alocar em sala acusa itens não movidos");
quebrarEm("caixas", "update");
await assert.rejects(concluirConferencia({ id: 1, numero: 1, caixa_id: "CX-001" }, [], {}, user), /não foi marcada/); ok("concluir rodada acusa caixa não carimbada");

console.log("fotos");
quebrarEm("fotos", "insert");
await assert.rejects(enviarFoto("NOG-001-001", { name: "a.jpg" }), /falhou/);
assert.ok(fez("storage", "remove")); ok("falha na linha da foto lança e remove o arquivo");
quebrarEm("fotos", "delete");
await assert.rejects(apagarFoto({ id: 1, storage_path: "a/b.jpg" }), /falhou/);
assert.ok(!fez("storage", "remove")); ok("linha não apagada preserva o arquivo");
quebrarEm("itens", "update");
await assert.rejects(marcarFotoFeita("NOG-001-001"), /falhou/); ok("falha ao marcar item fotografado é propagada");
responderCom((c) => {
  if (c.tabela === "itens") return falhou;
  return { data: c.tabela === "fotos" && c.op === "select" ? [{ storage_path: "a/b.jpg", ordem: 0 }] : null, error: null };
});
const erroOriginal = console.error;
console.error = () => {};
assert.equal(await copiarFotos("NOG-001-001", "NOG-001-002"), 1);
console.error = erroOriginal;
assert.ok(fez("itens", "update")); ok("cópia mantém a contagem se a marcação falha");

console.log("atribuir lote");
quebrarEm("eventos", "update");
await assert.rejects(atribuirLote("NOG-SL-001", 1, user), /histórico ficou/); ok("histórico não movido é acusado");
responderCom(() => ({ data: [], error: null }));
await assert.rejects(atribuirLote("NOG-SL-001", 1, user), /não encontrado/);
assert.ok(!fez("eventos", "update")); ok("SKU inexistente não mexe no histórico");

console.log("sacola: cancelar, tirar item e reabrir só por RPC (a regra mora no banco)");
const sacolaVencida = { id: "s1", codigo: "ORC-0038", status: "EXPIRADO", itens: [{ sku: "A", preco: 10 }, { sku: "B", preco: 20 }] };
responderCom(() => ({ data: { codigo: "ORC-0038" }, error: null }));
await cancelarSacola(sacolaVencida);
assert.deepEqual(chamadas, [{ rpc: "sacola_cancelar", args: { p_id: "s1" } }]); ok("cancelar sacola vencida chama sacola_cancelar, sem update direto");
await tirarDaSacola(sacolaVencida, "B");
assert.deepEqual(chamadas.at(-1), { rpc: "sacola_tirar_item", args: { p_id: "s1", p_sku: "B" } }); ok("tirar item chama sacola_tirar_item");
responderCom(() => ({ data: null, error: new Error("Sacola ORC-0038: não dá para reabrir — B (está na sacola ORC-0032).") }));
await assert.rejects(renovarSacola(sacolaVencida, 3, user), /ORC-0032/); ok("recusa do reabrir chega com o motivo");
await assert.rejects(cancelarSacola(sacolaVencida), /ORC-0032/); ok("erro do cancelar é propagado");

console.log(`\n${passou} asserções OK`);
