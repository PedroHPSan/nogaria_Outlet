// Anúncio/orçamento de UM item → HTML A4 autônomo (layout "Conversão/Marketplace").
// PURO (sem rede): recebe as fotos já como dataURI e o QR já como dataURL — testável
// em Node. Reaproveita helpers de escape/preço/formatos e os selos de condição.
import { escapeHtml } from "./html.js";
import { tamanhoExibicao } from "./tamanhos.js";
import { precoVenda } from "./export.js";
import { fmtBRL, fmtKg, embalagemLabel } from "./model.js";
import { CATALOGO_ESTADO_BADGE } from "./catalogoCore.js";
import { LOGO_HORIZONTAL } from "./catalogoLogos.js";
import { EMPRESA } from "./empresa.js";
import { eurTexto, textoCotacao } from "./precoEuro.js";

export const PAGAMENTO_PADRAO = "À vista no PIX ou combine o parcelamento no WhatsApp";
export const ENTREGA_PADRAO = "Retirada em Belém ou envio combinado (frete por conta do comprador)";

export const nomeAnuncio = (it) => (it?.titulo_anuncio || it?.produto || it?.sku || "").trim();

// "MARCA · MODELO · COR" em caps, omitindo partes vazias.
function modeloLinha(it) {
  let s = [it.marca, it.modelo].filter(Boolean).join(" · ");
  if (it.cor) s = s ? `${s} · ${it.cor}` : it.cor;
  return s.toUpperCase();
}

// Linhas da ficha técnica (rótulo→valor), já sem os campos vazios.
function specRows(it) {
  const peso = it.peso_real_kg ?? it.peso_kg;
  const temDims = [it.comprimento_cm, it.largura_cm, it.altura_cm].every((v) => v != null && v !== "");
  const dims = temDims ? `${it.comprimento_cm}×${it.largura_cm}×${it.altura_cm} cm` : null;
  const rows = [
    ["Marca", it.marca],
    ["Modelo", it.modelo],
    ["Cor", it.cor],
    ["Tamanho", tamanhoExibicao(it) || null],
    ["Voltagem", it.voltagem && it.voltagem !== "N/A" ? it.voltagem : null],
    ["Peso", peso != null && peso !== "" ? fmtKg(peso) : null],
    ["Dimensões", dims],
    ["Cód. de barras", it.gtin],
    ["SKU", it.sku],
  ];
  return rows.filter(([, v]) => v != null && String(v).trim() !== "");
}

const badgeEstado = (estado) => CATALOGO_ESTADO_BADGE[(estado || "").trim()] || null;

// Valor de um preço no texto do orçamento. Com cotação o € vem PRIMEIRO e em negrito do
// WhatsApp ("*72,25 €* · R$ 289"): a cliente vende na Europa e o € é o valor que o comprador lê.
// Mesma regra do modo euro do catálogo (precoMisto). Sem cotação → só "R$ 289".
const valorTexto = (brl, cotacao) => {
  const eur = cotacao?.taxa > 0 ? eurTexto(brl, cotacao.taxa, { negrito: true }) : "";
  return eur ? `${eur} · ${fmtBRL(brl)}` : fmtBRL(brl);
};

// Linha de orçamento de um item, como aparece no texto enviado ao cliente:
// "Furadeira de Impacto 750W — R$ 289" (com cotação: "— *72,25 €* · R$ 289"). Sem preço ideal → "sob consulta".
export function linhaOrcamento(it, cotacao = null) {
  const preco = precoVenda(it);
  return `${nomeAnuncio(it)} — ${preco != null ? valorTexto(preco, cotacao) : "sob consulta"}`;
}

// Soma do orçamento + quem está incompleto. Itens sem preço ficam FORA do total.
export function totaisOrcamento(itens = []) {
  const lista = itens || [];
  return {
    total: lista.reduce((s, it) => s + (precoVenda(it) || 0), 0),
    semPreco: lista.filter((it) => precoVenda(it) == null).map((it) => it.sku),
    semFoto: lista.filter((it) => !it.foto_feita).map((it) => it.sku),
  };
}

// Texto compartilhado com o cliente: SÓ as linhas do orçamento. Com 2+ itens
// entra o total (somando apenas quem tem preço); com 1 item, nenhum total.
// cotacao { taxa, em } (opcional): cada valor sai também em € e a cotação usada vai no fim.
export function mensagemOrcamento(itens = [], { cotacao = null } = {}) {
  const lista = itens || [];
  const linhas = lista.map((it) => linhaOrcamento(it, cotacao));
  const { total, semPreco } = totaisOrcamento(lista);
  const comEur = cotacao?.taxa > 0 && total > 0;
  const rodapeEur = comEur ? ["", textoCotacao(cotacao)] : [];
  if (lista.length < 2 || total <= 0) return [...linhas, ...rodapeEur].join("\n");

  const sufixo = semPreco.length ? " (+ itens sob consulta)" : "";
  return [...linhas, "", `Total: ${valorTexto(total, cotacao)}${sufixo}`, ...rodapeEur].join("\n");
}

// Mensagem que o CLIENTE dispara ao escanear o QR da página do produto
// (diferente de linhaOrcamento, que é o texto que o OPERADOR compartilha).
export function mensagemContato(it) {
  const preco = precoVenda(it);
  const cod = it?.sku ? ` — Cód: ${it.sku}` : "";
  return `${nomeAnuncio(it)}${cod} — ${preco != null ? fmtBRL(preco) : "sob consulta"}`;
}

const CSS = `
@page { size:A4; margin:0; }
* { box-sizing:border-box; -webkit-print-color-adjust:exact; print-color-adjust:exact; }
html,body { margin:0; padding:0; font-family:Arial,"Helvetica Neue",Helvetica,sans-serif; color:#22303c; }
:root{ --navy:#004078; --cyan:#2BB5E8; --green:#5CB85C; --ink:#22303c; --line:#e6ebf0; }
/* Altura FIXA (não min-height): o conteúdo que sobrar é cortado em vez de
   vazar para uma 2ª página — 1 produto = 1 folha A4, sempre. */
.sheet{ width:210mm; height:297mm; overflow:hidden; padding:14mm 15mm 0; position:relative; display:flex; flex-direction:column; }
/* Quebra ANTES de cada folha seguinte (não depois de cada uma): nenhuma página extra no fim. */
.sheet + .sheet{ break-before:page; page-break-before:always; }
/* Na impressão a folha acompanha a área útil da página. Com margem de impressora, papel Carta ou
   o iPhone (que ignora a margem 0), a área fica menor que 297mm: a folha de 297mm transbordava e
   cada produto ganhava uma página quase em branco com a sobra do rodapé. 100vh = altura da página;
   max = A4; min = piso para navegador que não mede vh pela página (o conteúdo ainda cabe em 240mm). */
@media print {
  .sheet{ height:100vh; max-height:297mm; min-height:240mm; }
  .photo{ min-height:30mm; }
}
/* Só na prévia em tela: separa visualmente uma folha da outra. */
@media screen { .sheet + .sheet{ border-top:1px dashed #cbd5e1; } }
.head{ display:flex; align-items:center; justify-content:space-between; border-bottom:2px solid var(--line); padding-bottom:9px; }
.head img{ height:11mm; }
.badge{ font-size:8pt; font-weight:800; letter-spacing:.6px; text-transform:uppercase; padding:5px 12px; border-radius:20px; }
.badge.novo{ background:#e7f6ec; color:#2f8b46; } .badge.semi{ background:#eaf4fb; color:#1f6fa8; }
.badge.aberta{ background:#fdf3e6; color:#bd7a1e; } .badge.asis{ background:#f1f3f5; color:#5f6b76; }
/* A foto é a folga do layout: encolhe (até 45mm) quando o resto do conteúdo
   é grande, e cresce até 92mm quando sobra espaço. */
.photo{ margin-top:9mm; flex:1 1 92mm; max-height:92mm; min-height:45mm; background:#f6f9fb; border:1px solid var(--line); border-radius:12px; display:flex; align-items:center; justify-content:center; overflow:hidden; }
.photo img{ max-width:100%; max-height:100%; object-fit:contain; }
.photo .noimg{ color:#9db3c4; font-size:11pt; letter-spacing:1px; }
.thumbs{ display:flex; gap:6px; margin-top:6px; flex:0 0 auto; }
.thumbs .t{ width:28mm; height:22mm; background:#f6f9fb; border:1px solid var(--line); border-radius:7px; overflow:hidden; }
.thumbs img{ width:100%; height:100%; object-fit:cover; }
/* Nome e descrição são texto livre: sem teto de linhas, um título/descrição
   longos empurrariam o CTA para fora da folha. */
.clamp{ display:-webkit-box; -webkit-box-orient:vertical; overflow:hidden; }
.pname{ font-size:19pt; font-weight:800; color:var(--ink); line-height:1.15; margin-top:7mm; -webkit-line-clamp:2; }
.pmodel{ font-size:9pt; color:#8693a0; letter-spacing:.6px; text-transform:uppercase; margin-top:3px; -webkit-line-clamp:1; }
.pdesc{ font-size:9.5pt; color:#5f6e7a; line-height:1.45; margin-top:6px; -webkit-line-clamp:3; }
.priceband{ margin-top:6mm; border-radius:12px; background:linear-gradient(90deg,var(--cyan),var(--green)); color:#fff; padding:12px 18px; display:flex; align-items:center; justify-content:space-between; }
.priceband .lbl{ font-size:9pt; font-weight:700; letter-spacing:1px; opacity:.95; }
.priceband .val{ font-size:27pt; font-weight:800; line-height:1; }
.paycond{ font-size:8.5pt; color:#5f6e7a; margin-top:5px; }
/* Com cotação: faixa dupla, € em destaque (maior) e R$ ao lado; a cotação vem em letra pequena. */
.priceband.duo{ align-items:flex-end; }
.priceband .col{ display:flex; flex-direction:column; gap:4px; } .priceband .col.r{ text-align:right; align-items:flex-end; }
.priceband .val.sec{ font-size:19pt; opacity:.95; }
.cotacao{ font-size:8pt; color:#8a98a5; margin-top:5px; }
.specs{ margin-top:6mm; display:grid; grid-template-columns:1fr 1fr; gap:0 22px; }
.specs .row{ display:flex; justify-content:space-between; border-bottom:1px dotted var(--line); padding:5px 0; font-size:9.5pt; }
.specs .k{ color:#8a98a5; } .specs .v{ color:var(--ink); font-weight:700; text-align:right; }
.estado{ margin-top:5mm; font-size:9pt; color:#5f6e7a; line-height:1.5; }
.estado b{ color:var(--navy); }
.foot{ margin-top:auto; }
.cta{ background:#0a2540; border-radius:14px; padding:6mm 7mm; display:flex; align-items:center; gap:7mm; color:#fff; }
.cta .wbtn{ flex:1; }
.cta .wbtn .b{ background:#25D366; color:#fff; font-size:13pt; font-weight:800; padding:11px 16px; border-radius:9px; display:inline-block; }
.cta .wbtn .n{ font-size:10pt; margin-top:7px; color:#cfe0ee; }
.cta .qr{ background:#fff; padding:6px; border-radius:9px; } .cta .qr img{ width:26mm; height:26mm; display:block; }
.bar{ height:7px; background:linear-gradient(90deg,var(--cyan),var(--green)); margin-top:6mm; }
`;

// Uma folha A4 (o produto em si). Sem o envelope HTML — assim várias folhas
// podem ser empilhadas num só documento (orçamento com N produtos).
// opts: { fotos:{principal,galeria[]}, qrDataUrl, empresa, pagamento, entrega, cotacao }.
// Sem preço → "Sob consulta"; sem foto → placeholder. Com cotacao { taxa, em }, o valor
// sai também em € com a cotação usada (a do momento em que o orçamento foi gerado).
export function sheetAnuncio(it, opts = {}) {
  const {
    fotos = {}, qrDataUrl = null, empresa = EMPRESA,
    pagamento = PAGAMENTO_PADRAO, entrega = ENTREGA_PADRAO, cotacao = null,
  } = opts;

  const preco = precoVenda(it);
  const badge = badgeEstado(it.estado);
  const nome = nomeAnuncio(it);
  const modelo = modeloLinha(it);
  const rows = specRows(it);
  const principal = fotos.principal;
  const galeria = (fotos.galeria || []).slice(0, 4);

  const specsHtml = rows
    .map(([k, v]) => `<div class="row"><span class="k">${escapeHtml(k)}</span><span class="v">${escapeHtml(String(v))}</span></div>`)
    .join("");

  const thumbsHtml = galeria.length
    ? `<div class="thumbs">${galeria.map((u) => `<div class="t"><img src="${escapeHtml(u)}" alt=""></div>`).join("")}</div>`
    : "";

  const eur = preco != null && cotacao?.taxa > 0 ? eurTexto(preco, cotacao.taxa) : "";
  const paycond = `<div class="paycond">${escapeHtml(pagamento)}</div>`;
  let priceHtml;
  if (preco == null) {
    priceHtml = `<div class="priceband"><span class="lbl">VALOR</span><span class="val">Sob consulta</span></div>${paycond}`;
  } else if (eur) {
    // € é o valor principal da folha; R$ fica ao lado, menor, e a cotação logo abaixo.
    priceHtml =
      `<div class="priceband duo">` +
        `<div class="col"><span class="lbl">PREÇO EM EURO</span><span class="val">${escapeHtml(eur)}</span></div>` +
        `<div class="col r"><span class="lbl">À VISTA EM REAIS</span><span class="val sec">${escapeHtml(fmtBRL(preco))}</span></div>` +
      `</div><div class="cotacao">${escapeHtml(textoCotacao(cotacao))}</div>${paycond}`;
  } else {
    priceHtml = `<div class="priceband"><span class="lbl">PREÇO À VISTA</span><span class="val">${escapeHtml(fmtBRL(preco))}</span></div>${paycond}`;
  }

  const estadoPartes = [
    badge ? `<b>Condição:</b> ${escapeHtml(badge.txt)}` : null,
    it.cond_embalagem ? `<b>Embalagem:</b> ${escapeHtml(embalagemLabel(it.cond_embalagem))}` : null,
  ].filter(Boolean).join(" · ");
  const estadoHtml = `<div class="estado">${estadoPartes ? estadoPartes + "<br>" : ""}<b>Entrega:</b> ${escapeHtml(entrega)}</div>`;

  const qrHtml = qrDataUrl ? `<div class="qr"><img src="${escapeHtml(qrDataUrl)}" alt="QR WhatsApp"></div>` : "";

  return (
    `<div class="sheet">` +
      `<div class="head"><img src="${LOGO_HORIZONTAL}" alt="${escapeHtml(empresa.nome)}">` +
        (badge ? `<span class="badge ${badge.cls}">${escapeHtml(badge.txt)}</span>` : "") +
      `</div>` +
      `<div class="photo">${principal ? `<img src="${escapeHtml(principal)}" alt="">` : `<span class="noimg">SEM FOTO</span>`}</div>` +
      thumbsHtml +
      `<div class="pname clamp">${escapeHtml(nome)}</div>` +
      (modelo ? `<div class="pmodel clamp">${escapeHtml(modelo)}</div>` : "") +
      (it.descricao_anuncio ? `<div class="pdesc clamp">${escapeHtml(it.descricao_anuncio)}</div>` : "") +
      priceHtml +
      (specsHtml ? `<div class="specs">${specsHtml}</div>` : "") +
      estadoHtml +
      `<div class="foot"><div class="cta">` +
        `<div class="wbtn"><span class="b">📱 Comprar no WhatsApp</span><div class="n">${escapeHtml(empresa.whatsappLabel)} · ${escapeHtml(empresa.nome)}</div></div>` +
        qrHtml +
      `</div><div class="bar"></div></div>` +
    `</div>`
  );
}

// Envelope HTML A4 com o CSS compartilhado por todas as folhas.
export function documentoAnuncio(sheets, titulo) {
  return (
    `<!DOCTYPE html><html lang="pt-BR"><head><meta charset="utf-8">` +
    `<title>${escapeHtml(titulo)}</title><style>${CSS}</style></head><body>` +
    sheets.join("") +
    `</body></html>`
  );
}

// Anúncio/orçamento de UM item (API antiga, preservada).
export function gerarAnuncioHTML(it, opts = {}) {
  const empresa = opts.empresa || EMPRESA;
  return documentoAnuncio([sheetAnuncio(it, opts)], `${nomeAnuncio(it)} — ${empresa.nome}`);
}

// Orçamento com N produtos: uma folha A4 por item, num só documento.
// opts: { porSku:{ [sku]:{fotos,qrDataUrl} }, empresa, pagamento, entrega, cotacao }.
export function gerarOrcamentoHTML(itens = [], opts = {}) {
  const { porSku = {}, empresa = EMPRESA, pagamento, entrega, cotacao = null } = opts;
  const lista = itens || [];
  const sheets = lista.map((it) =>
    sheetAnuncio(it, { ...(porSku[it.sku] || {}), empresa, pagamento, entrega, cotacao })
  );
  // Com 1 item só, o título é o do produto (senão vira "Orçamento (1 itens)").
  const titulo = lista.length === 1
    ? `${nomeAnuncio(lista[0])} — ${empresa.nome}`
    : `Orçamento (${lista.length} itens) — ${empresa.nome}`;
  return documentoAnuncio(sheets, titulo);
}
