// Orquestra a geração do orçamento (1..10 itens): busca TODAS as fotos de cada
// SKU, gera o QR do WhatsApp de cada produto e monta o HTML A4 — uma página por
// item. A impressão reusa o iframe isolado do portfólio (imprimirPortfolio → diálogo "Salvar como PDF").
import { supabase } from "./supabase.js";
import { fotosComoDataURI, imprimirPortfolio } from "./portfolio.js";
import { ehIOS } from "./compartilhar.js";
import { genQrDataUrl } from "./labels.js";
import { EMPRESA, waLink, waLinkSemDestino } from "./empresa.js";
import {
  gerarOrcamentoHTML, mensagemOrcamento, mensagemContato, totaisOrcamento,
} from "./anuncioTemplate.js";

const BUCKET = "fotos-produtos";

// Todas as fotos do SKU (ordenadas por `ordem`) já como dataURI. A 1ª é a principal.
// Retorna { principal, galeria: [] } — best-effort (foto que falhar é omitida).
export async function fotosDoItem(sku) {
  if (!sku) return { principal: null, galeria: [] };
  const { data, error } = await supabase
    .from("fotos").select("storage_path, ordem").eq("sku", sku).order("ordem");
  if (error || !data?.length) return { principal: null, galeria: [] };

  // O template só renderiza a principal + 4 da galeria: limitar aqui evita
  // baixar/converter fotos que nunca aparecem no PDF.
  const paths = data.map((f) => f.storage_path).slice(0, 5);
  const { data: signed } = await supabase.storage.from(BUCKET).createSignedUrls(paths, 3600);
  // Chaves sintéticas f0..fN preservam a ORDEM ao converter para dataURI.
  const urls = {};
  (signed || []).forEach((s, i) => { if (s?.signedUrl) urls[`f${i}`] = s.signedUrl; });
  const dataUris = await fotosComoDataURI(urls);
  const ordenadas = paths.map((_, i) => dataUris[`f${i}`]).filter(Boolean);
  return { principal: ordenadas[0] || null, galeria: ordenadas.slice(1) };
}

// Teto de produtos por orçamento: acima disso a geração fica lenta (uma foto
// em dataURI por item) e o PDF pesa demais no celular.
export const LIMITE_ORCAMENTO = 10;

// Monta o orçamento de 1..LIMITE_ORCAMENTO itens (NÃO imprime). Cada página
// leva o QR do seu próprio produto; o `link` devolvido é o do orçamento todo.
// onProgress(feitas, total) roda a cada item concluído. cotacao { taxa, em, fonte }:
// a do momento da geração; o PDF e a mensagem saem também em € com ela (null → só R$).
export async function montarOrcamento(itens, { empresa = EMPRESA, onProgress, cotacao = null } = {}) {
  const lista = itens || [];
  if (!lista.length) throw new Error("Selecione ao menos um produto.");
  if (lista.length > LIMITE_ORCAMENTO) {
    throw new Error(`Máximo de ${LIMITE_ORCAMENTO} produtos por orçamento.`);
  }

  let feitas = 0;
  const partes = await Promise.all(
    lista.map(async (it) => {
      const [fotos, qrDataUrl] = await Promise.all([
        fotosDoItem(it.sku),
        genQrDataUrl(waLink(mensagemContato(it))),
      ]);
      feitas += 1;
      onProgress?.(feitas, lista.length);
      return [it.sku, { fotos, qrDataUrl }];
    })
  );

  const porSku = Object.fromEntries(partes);
  const mensagem = mensagemOrcamento(lista, { cotacao });
  const { total, semPreco, semFoto } = totaisOrcamento(lista);
  return {
    html: gerarOrcamentoHTML(lista, { porSku, empresa, cotacao }),
    mensagem,
    cotacao,
    link: waLinkSemDestino(mensagem),
    total,
    semPreco,
    semFoto,
  };
}

// Impressão → diálogo do navegador com "Salvar como PDF". Devolve "impresso" | "timeout" | "erro" |
// "nova-aba" | "bloqueado".
// No iPhone/iPad o print() de um iframe oculto não abre nada (nem erro): o orçamento abre numa aba
// nova, de onde o próprio navegador imprime ou compartilha. window.open precisa rodar AINDA dentro
// do toque no botão, senão o iOS bloqueia a aba; por isso nada assíncrono antes dele.
export function imprimirAnuncio(html, { win: janela = typeof window !== "undefined" ? window : null } = {}) {
  if (!ehIOS()) return imprimirPortfolio(html);
  const aba = janela?.open("", "_blank");
  if (!aba) return Promise.resolve("bloqueado");
  aba.document.open();
  aba.document.write(html);
  aba.document.close();
  const disparar = () => { try { aba.focus(); aba.print(); } catch { /* sem print: a aba fica aberta para Compartilhar */ } };
  // As fotos já são dataURI; a folga deixa o WebKit terminar o layout antes do print.
  if (aba.document.readyState === "complete") setTimeout(disparar, 400);
  else aba.addEventListener("load", () => setTimeout(disparar, 400), { once: true });
  return Promise.resolve("nova-aba");
}
