// Estorno de venda: parte pura (resumo pt-BR, status DEVOLVIDO). A regra de verdade (só a Bárbara) é testada no banco:
// scripts/test_devolucao_docker.sh. Rode: npm run test:devolucao
import assert from "node:assert/strict";
import { resumoDevolucao } from "../src/lib/devolucaoCore.js";
import { podeTransitar, terminal, STATUS_ORC } from "../src/lib/orcamentosCore.js";
import { financeiroDaSacola } from "../src/lib/sacolasCore.js";

let n = 0;
const eq = (a, b, m) => { assert.deepEqual(a, b, m); n++; console.log(`  ok  ${m}`); };

eq(resumoDevolucao({ sku: "A1", canais: [] }), "1 item voltou para PRONTO e está disponível para venda.", "item avulso sem canais");
eq(resumoDevolucao({ orcamento: "S1", itens: [{ sku: "A", canais: [] }, { sku: "B", canais: [] }] }),
  "2 itens voltaram para PRONTO e estão disponíveis para venda.", "sacola com 2 itens");
const r = resumoDevolucao({ itens: [{ sku: "A", catalogo_whatsapp_reposto: true, canais: [{ canal: "whatsapp" }, { canal: "instagram" }, { canal: "amazon" }] },
  { sku: "B", canais: [{ canal: "whatsapp" }, { canal: "amazon" }] }] });
eq(r.includes("repõe a peça sozinho") && r.includes("instagram, amazon") && r.includes("novo post") && !r.includes("whatsapp,"), true, "WhatsApp automático; Instagram/Amazon à mão sem repetir");
eq(resumoDevolucao({ sku: "A", canais: [{ canal: "whatsapp" }], catalogo_whatsapp_reposto: false }).includes("Republique"), false, "só WhatsApp: nada a republicar à mão");

eq(STATUS_ORC.includes("DEVOLVIDO"), true, "DEVOLVIDO é status de orçamento/sacola");
eq(terminal("DEVOLVIDO"), true, "DEVOLVIDO é terminal");
eq(["VENDIDO", "ENTREGUE", "ABERTA"].some((s) => podeTransitar(s, "DEVOLVIDO")), false, "app não transita para DEVOLVIDO (só a RPC)");

const sac = { status: "DEVOLVIDO", itens: [{ sku: "A", preco: 100 }], desconto_pct: 0, liberada_com_saldo_em: "2026-12-01T00:00:00Z", pagamentos: [] };
eq(financeiroDaSacola(sac).devendo, false, "sacola devolvida (mesmo que tenha sido fiado) não é dívida");
eq(financeiroDaSacola({ ...sac, status: "VENDIDO" }).devendo, true, "fiado vendido segue devendo");

console.log(`${n} asserções OK`);
