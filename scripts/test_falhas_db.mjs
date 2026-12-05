// Erro devolvido pelo banco não pode virar sucesso nem total parcial. Rode: npm run test:falhasdb
import assert from "node:assert/strict";
import { chamadas, responderCom } from "./fake_supabase.mjs";

const { contarItensPorCaixa, atualizarCaixa, registrarChegada, concluirConferencia } = await import("../src/lib/caixas.js");
const { alocarCaixaNaSala } = await import("../src/lib/salas.js");
const { enviarFoto, apagarFoto } = await import("../src/lib/fotos.js");
const { atribuirLote } = await import("../src/lib/conferencia.js");

let passou = 0;
const ok = (msg) => { passou++; console.log(`  ok  ${msg}`); };
const falhou = { data: null, error: new Error("falhou") };

console.log("leituras paginadas");
const pagina = Array.from({ length: 1000 }, () => ({ caixa_id: "CX-001" }));
let n = 0;
responderCom(() => (n++ === 0 ? { data: pagina, error: null } : falhou));
await assert.rejects(contarItensPorCaixa(), /falhou/); ok("falha na 2ª página não vira contagem parcial");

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

console.log("atribuir lote");
quebrarEm("eventos", "update");
await assert.rejects(atribuirLote("NOG-SL-001", 1, user), /histórico ficou/); ok("histórico não movido é acusado");
responderCom(() => ({ data: [], error: null }));
await assert.rejects(atribuirLote("NOG-SL-001", 1, user), /não encontrado/);
assert.ok(!fez("eventos", "update")); ok("SKU inexistente não mexe no histórico");

console.log(`\n${passou} asserções OK`);
