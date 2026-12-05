// Estorno de venda: parte pura (resumo pt-BR, status DEVOLVIDO). A regra de verdade (só a Bárbara) é testada no banco:
// scripts/test_devolucao_docker.sh. Rode: npm run test:devolucao
import assert from "node:assert/strict";
import { resumoDevolucao, previaDevolucaoItem, descricaoDevolucaoItem } from "../src/lib/devolucaoCore.js";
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

// devolução parcial (um item da sacola): mesma conta da RPC venda_devolver_item_da_sacola
const sp = { itens: [{ sku: "A", preco: 100 }, { sku: "B", preco: 50 }, { sku: "C", preco: 30 }], desconto_pct: 0 };
eq(previaDevolucaoItem(sp, "B", 180), { novoTotal: 130, reembolso: 50, ultimo: false }, "prévia: tira B (50) de 180 pagos → reembolso 50");
eq(previaDevolucaoItem(sp, "B", 100), { novoTotal: 130, reembolso: 0, ultimo: false }, "prévia: recebido abaixo do novo total → sem reembolso");
eq(previaDevolucaoItem({ itens: [{ sku: "Q1", preco: 100 }, { sku: "Q2", preco: 100 }], desconto_pct: 10 }, "Q1", 180),
  { novoTotal: 90, reembolso: 90, ultimo: false }, "prévia com desconto de 10%");
eq(previaDevolucaoItem({ itens: [{ sku: "A", preco: 100 }] }, "A", 100), { novoTotal: 0, reembolso: 100, ultimo: true }, "prévia: último item");
const rp = resumoDevolucao({ orcamento: "S1", itens: [{ sku: "B", canais: [] }], reembolso: 50, parcelas_apagadas: true });
eq(rp.includes("R$\u00a050,00") && rp.includes("devolva esse valor ao cliente") && rp.includes("combine as parcelas de novo"), true, "resumo avisa reembolso e parcelas apagadas");
eq(resumoDevolucao({ itens: [{ sku: "B", canais: [] }], reembolso: 0 }).includes("estornados"), false, "sem reembolso, sem aviso de estorno");

const ent = { status: "ENTREGUE", itens: [{ sku: "A", preco: 100 }], desconto_pct: 0, pagamentos: [{ valor: 100, estornado_em: "2026-12-05T14:43:00Z" }] };
eq(financeiroDaSacola(ent).relancar, true, "entregue com pagamento estornado e saldo: pode relançar o recebimento");
eq(financeiroDaSacola({ ...ent, pagamentos: [] }).relancar, false, "entregue sem estorno (pago por fora): não vira cobrança");
eq(financeiroDaSacola({ ...ent, pagamentos: [...ent.pagamentos, { valor: 100 }] }).relancar, false, "quitada de novo: nada a relançar");
eq(financeiroDaSacola({ ...ent, status: "DEVOLVIDO" }).relancar, false, "devolvida: nada a relançar");

// descrição do modal: usada na tela de Sacolas e na tela do item
const sd = { ...sp, codigo: "S9", cliente_nome: "Ana", pagamentos: [{ valor: 180 }, { valor: 40, estornado_em: "2026-12-01T00:00:00Z" }] };
const d = descricaoDevolucaoItem(sd, "B").replace(/\s/g, " ");
eq(d.includes("sacola S9 de Ana") && d.includes("Novo total: R$ 130,00") && d.includes("Recebido R$ 180,00: R$ 50,00 serão estornados"), true, "descrição: novo total e estorno, ignorando pagamento já estornado");
eq(descricaoDevolucaoItem({ ...sd, pagamentos: [] }, "B").includes("estornados"), false, "descrição: sem recebimento não fala em estorno");

console.log(`${n} asserções OK`);
