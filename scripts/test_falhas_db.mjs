// Erro devolvido pelo banco não pode virar sucesso nem total parcial. Rode: npm run test:falhasdb
import assert from "node:assert/strict";
import { responderCom } from "./fake_supabase.mjs";

const { contarItensPorCaixa } = await import("../src/lib/caixas.js");

let passou = 0;
const ok = (msg) => { passou++; console.log(`  ok  ${msg}`); };
const falhou = { data: null, error: new Error("falhou") };

console.log("leituras paginadas");
const pagina = Array.from({ length: 1000 }, () => ({ caixa_id: "CX-001" }));
let n = 0;
responderCom(() => (n++ === 0 ? { data: pagina, error: null } : falhou));
await assert.rejects(contarItensPorCaixa(), /falhou/); ok("falha na 2ª página não vira contagem parcial");

console.log(`\n${passou} asserções OK`);
