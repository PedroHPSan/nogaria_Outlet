// Testes das funções PURAS do anúncio (anuncioTemplate.js). Rode: npm run test:anuncio
import assert from "node:assert/strict";
import {
  gerarAnuncioHTML, mensagemContato, nomeAnuncio,
  linhaOrcamento, mensagemOrcamento, totaisOrcamento,
  gerarOrcamentoHTML, sheetAnuncio, documentoAnuncio,
} from "../src/lib/anuncioTemplate.js";
import { fmtBRL } from "../src/lib/model.js";
import { ehIOS, imprimirEmAbaNova } from "../src/lib/compartilhar.js";

let passou = 0;
const ok = (c, msg) => { assert.ok(c, msg); passou++; console.log(`  ok  ${msg}`); };
const eq = (a, b, msg) => { assert.equal(a, b, msg); passou++; console.log(`  ok  ${msg}`); };

const base = {
  sku: "NOG-001-002", produto: "Furadeira", marca: "Bosch", modelo: "GSB 13 RE",
  cor: "Azul", estado: "Novo", preco_ideal: 289, voltagem: "220V",
};

console.log("nomeAnuncio prefere titulo_anuncio");
eq(nomeAnuncio({ produto: "Furadeira", titulo_anuncio: "Furadeira de Impacto 750W" }), "Furadeira de Impacto 750W", "usa titulo_anuncio");
eq(nomeAnuncio({ produto: "Furadeira" }), "Furadeira", "cai no produto");

console.log("gerarAnuncioHTML com preço");
const html = gerarAnuncioHTML(base, {});
ok(html.includes("Furadeira"), "inclui o nome");
ok(html.includes("R$"), "inclui preço formatado");
ok(html.includes("NOG-001-002"), "inclui SKU");
ok(html.includes("PREÇO À VISTA"), "mostra a faixa de preço à vista");

console.log("sem preço → sob consulta");
const semPreco = gerarAnuncioHTML({ ...base, preco_ideal: null }, {});
ok(!semPreco.includes("PREÇO À VISTA"), "esconde faixa de preço à vista");
ok(semPreco.includes("Sob consulta"), "mostra 'Sob consulta'");

console.log("escapa HTML de texto do usuário");
const xss = gerarAnuncioHTML({ ...base, produto: "<script>x</script>", titulo_anuncio: null }, {});
ok(!xss.includes("<script>x"), "escapa < do produto");

console.log("linhaOrcamento");
eq(linhaOrcamento(base), `Furadeira — ${fmtBRL(289)}`, "linha = nome + valor");
eq(
  linhaOrcamento({ ...base, preco_ideal: null }),
  "Furadeira — sob consulta",
  "sem preço vira 'sob consulta'"
);
eq(
  linhaOrcamento({ ...base, titulo_anuncio: "Furadeira de Impacto 750W" }),
  `Furadeira de Impacto 750W — ${fmtBRL(289)}`,
  "usa titulo_anuncio quando existe"
);

console.log("mensagemContato (QR da página do produto)");
eq(
  mensagemContato(base),
  `Furadeira — Cód: ${base.sku} — ${fmtBRL(289)}`,
  "com preço: nome + código + valor"
);
eq(
  mensagemContato({ ...base, preco_ideal: null }),
  `Furadeira — Cód: ${base.sku} — sob consulta`,
  "sem preço vira 'sob consulta'"
);
eq(
  mensagemContato({ ...base, sku: null }),
  `Furadeira — ${fmtBRL(289)}`,
  "sem SKU omite o trecho 'Cód: ...'"
);

console.log("mensagemOrcamento");
const tres = [
  { ...base, sku: "A", produto: "Furadeira", preco_ideal: 289 },
  { ...base, sku: "B", produto: "Parafusadeira", preco_ideal: 150 },
  { ...base, sku: "C", produto: "Serra", preco_ideal: 61 },
];
const msgTres = mensagemOrcamento(tres);
const linhasTres = msgTres.split("\n").filter((l) => l.trim() !== "");
eq(linhasTres.length, 4, "3 linhas de produto + 1 de total");
ok(linhasTres[0].startsWith("Furadeira — "), "1ª linha é o 1º produto");
eq(linhasTres[3], `Total: ${fmtBRL(500)}`, "total soma os três");

eq(mensagemOrcamento([base]), linhaOrcamento(base), "um item só: sem linha de total");

const comSemPreco = mensagemOrcamento([tres[0], { ...tres[1], preco_ideal: null }]);
ok(comSemPreco.includes("Parafusadeira — sob consulta"), "linha sob consulta");
ok(
  comSemPreco.includes(`Total: ${fmtBRL(289)} (+ itens sob consulta)`),
  "total ignora sem preço e sinaliza"
);

eq(
  mensagemOrcamento([{ ...tres[0], preco_ideal: null }, { ...tres[1], preco_ideal: null }]),
  "Furadeira — sob consulta\nParafusadeira — sob consulta",
  "nenhum item com preço: sem linha de total"
);

console.log("totaisOrcamento");
const tot = totaisOrcamento([
  { sku: "A", preco_ideal: 100, foto_feita: true },
  { sku: "B", preco_ideal: null, foto_feita: true },
  { sku: "C", preco_ideal: 50, foto_feita: false },
]);
eq(tot.total, 150, "soma só quem tem preço");
eq(tot.semPreco.join(","), "B", "lista SKUs sem preço");
eq(tot.semFoto.join(","), "C", "lista SKUs sem foto");

console.log("sheetAnuncio / documentoAnuncio");
const folha = sheetAnuncio(base, {});
ok(folha.startsWith('<div class="sheet">'), "folha é só a div");
ok(!folha.includes("<!DOCTYPE"), "folha não traz o envelope");
ok(documentoAnuncio([folha], "T").includes("<!DOCTYPE html>"), "documento tem o envelope");
ok(documentoAnuncio([folha], "T").includes("<title>T</title>"), "documento usa o título");

console.log("gerarOrcamentoHTML");
const itensOrc = [
  { ...base, sku: "NOG-A", produto: "Furadeira" },
  { ...base, sku: "NOG-B", produto: "Parafusadeira" },
  { ...base, sku: "NOG-C", produto: "Serra" },
];
const orc = gerarOrcamentoHTML(itensOrc);
eq((orc.match(/<div class="sheet">/g) || []).length, 3, "uma folha por produto");
eq((orc.match(/<!DOCTYPE html>/g) || []).length, 1, "um único documento");
ok(/\.sheet \+ \.sheet\{[^}]*break-before:page/.test(orc), "CSS quebra página só entre folhas (antes da seguinte)");
ok(!orc.includes("page-break-after:always"), "nenhuma folha força quebra depois de si (sem página extra)");
ok(/@media print \{\s*\.sheet\{[^}]*height:100vh[^}]*max-height:297mm[^}]*min-height:240mm/.test(orc), "na impressão a folha cabe na área útil da página");
ok(/\.sheet\{[^}]*height:297mm/.test(orc), "folha tem altura A4 fixa (não min-height)");
ok(/\.sheet\{[^}]*overflow:hidden/.test(orc), "folha corta o excedente (1 produto = 1 página)");

console.log("textos longos não empurram o conteúdo para fora da folha");
const longo = gerarAnuncioHTML({
  ...base,
  titulo_anuncio: "Furadeira de Impacto Profissional ".repeat(6),
  descricao_anuncio: "Descrição bem longa. ".repeat(60),
}, {});
ok(longo.includes('class="pname clamp"'), "nome usa clamp de linhas");
ok(longo.includes('class="pdesc clamp"'), "descrição usa clamp de linhas");
ok(/\.pdesc\{[^}]*-webkit-line-clamp/.test(longo), "CSS limita as linhas da descrição");
["NOG-A", "NOG-B", "NOG-C"].forEach((s) => ok(orc.includes(s), `inclui ${s}`));
ok(orc.includes("<title>Orçamento (3 itens)"), "título com a contagem (N itens)");

console.log("gerarOrcamentoHTML com 1 item: título é o do produto (sem 'Orçamento (1 itens)')");
const orcUm = gerarOrcamentoHTML([itensOrc[0]]);
ok(orcUm.includes(`<title>${nomeAnuncio(itensOrc[0])} — `), "título usa o nome do produto");
ok(!orcUm.includes("(1 itens)"), "não usa a contagem no singular");

console.log("gerarOrcamentoHTML usa as fotos/QR por SKU");
const orcFotos = gerarOrcamentoHTML(itensOrc.slice(0, 2), {
  porSku: {
    "NOG-A": { fotos: { principal: "data:image/png;base64,AAA", galeria: [] }, qrDataUrl: "data:image/png;base64,QQQ" },
  },
});
ok(orcFotos.includes("data:image/png;base64,AAA"), "foto do 1º item entra");
ok(orcFotos.includes("data:image/png;base64,QQQ"), "QR do 1º item entra");
ok(orcFotos.includes("SEM FOTO"), "2º item sem foto cai no placeholder");

console.log("orçamento em euro (cotação da geração)");
const cot = { taxa: 6.25, em: Date.UTC(2026, 11, 13, 15, 0), fonte: "AwesomeAPI" };
eq(linhaOrcamento(base, cot), `Furadeira — *57,80 €* · ${fmtBRL(289)}`, "linha traz o € primeiro e em negrito (R$ +25% ÷ cotação)");
eq(linhaOrcamento(base), `Furadeira — ${fmtBRL(289)}`, "sem cotação a linha fica só em reais");
eq(linhaOrcamento({ ...base, preco_ideal: null }, cot).includes("€"), false, "sem preço não inventa €");
const msgEur = mensagemOrcamento([base, { ...base, sku: "NOG-B", produto: "Serra", preco_ideal: 100 }], { cotacao: cot });
ok(msgEur.includes(`Total: *77,80 €* · ${fmtBRL(389)}`), "total com o € primeiro e em negrito, R$ ao lado");
ok(msgEur.endsWith("Cotação: 1 € = R$ 6,25 (13/12/2026 15:00 UTC)"), "mensagem fecha com a cotação usada");
ok(mensagemOrcamento([base], { cotacao: cot }).includes("Cotação: 1 € = R$ 6,25"), "1 item também leva a cotação");
ok(!mensagemOrcamento([base]).includes("€"), "sem cotação a mensagem não fala de euro");
ok(!mensagemOrcamento([{ ...base, preco_ideal: null }], { cotacao: cot }).includes("Cotação"), "só sob consulta: sem linha de cotação");
const sheetEur = sheetAnuncio(base, { cotacao: cot });
ok(sheetEur.includes("PREÇO EM EURO") && sheetEur.includes("1 € = R$ 6,25"), "folha do PDF mostra a faixa em euro e a cotação");
ok(sheetEur.indexOf("57,80 €") < sheetEur.indexOf(fmtBRL(289)), "na faixa de preço o € vem antes do R$");
ok(/<span class="val">57,80 €<\/span>/.test(sheetEur) && sheetEur.includes(`<span class="val sec">${fmtBRL(289)}</span>`), "€ no tamanho principal, R$ menor ao lado");
ok(!sheetAnuncio(base, {}).includes("EURO") && sheetAnuncio(base, {}).includes("PREÇO À VISTA"), "folha sem cotação fica como antes");
ok(!sheetAnuncio({ ...base, preco_ideal: null }, { cotacao: cot }).includes("EURO"), "sem preço: sob consulta, sem faixa em euro");
ok(gerarOrcamentoHTML([base], { cotacao: cot }).includes("57,80 €"), "PDF do orçamento leva o €");

console.log("ehIOS: no iPhone/iPad o PDF do orçamento abre em aba nova (print de iframe oculto não abre nada)");
const UA_CHROME_IPHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 27_2_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/158.0.8127.35 Mobile/15E148 Safari/604.1";
eq(ehIOS({ userAgent: UA_CHROME_IPHONE, maxTouchPoints: 5 }), true, "Chrome no iPhone conta como iOS");
eq(ehIOS({ userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1" }), true, "Safari no iPhone conta como iOS");
eq(ehIOS({ userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15", maxTouchPoints: 5 }), true, "iPad (se diz Macintosh, mas tem toque) conta como iOS");
eq(ehIOS({ userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0 Safari/537.36", maxTouchPoints: 0 }), false, "Mac de mesa segue com o iframe");
eq(ehIOS({ userAgent: "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 Chrome/131.0 Mobile Safari/537.36", maxTouchPoints: 5 }), false, "Android segue com o iframe");
eq(ehIOS(null), false, "sem navigator (node) não é iOS");

console.log("imprimirEmAbaNova: escreve o HTML numa aba nova e chama o print dela");
const registro = [];
const abaFake = {
  document: { readyState: "complete", open: () => registro.push("open"), write: (h) => registro.push(`write:${h}`), close: () => registro.push("close") },
  focus: () => registro.push("focus"), print: () => registro.push("print"), addEventListener: () => {},
};
eq(imprimirEmAbaNova("<p>orc</p>", { open: () => abaFake }, { atraso: 0 }), "nova-aba", "abre a aba nova");
ok(registro.includes("write:<p>orc</p>") && registro.indexOf("close") > registro.indexOf("write:<p>orc</p>"), "escreve o HTML e fecha o documento");
await new Promise((r) => setTimeout(r, 10));
ok(registro.includes("print"), "chama o print na aba nova");
eq(imprimirEmAbaNova("<p>x</p>", { open: () => null }), "bloqueado", "pop-up bloqueado vira aviso, não silêncio");
eq(imprimirEmAbaNova("<p>x</p>", null), "bloqueado", "sem window não quebra");
const abaSemPrint = { ...abaFake, print: () => { throw new Error("sem print"); } };
eq(imprimirEmAbaNova("<p>x</p>", { open: () => abaSemPrint }, { atraso: 0 }), "nova-aba", "print que falha não derruba (aba fica para Compartilhar)");
await new Promise((r) => setTimeout(r, 10));

console.log(`\n${passou} asserções OK`);
