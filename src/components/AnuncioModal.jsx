// Modal de prévia do orçamento (1..10 itens): renderiza o HTML A4 num iframe
// (srcDoc, sem o CSS do app) e oferece Copiar mensagem / WhatsApp / Salvar PDF.
import React, { useEffect, useRef, useState } from "react";
import { X, Loader2, Printer, Copy, MessageCircle, Check, Save } from "lucide-react";
import { montarOrcamento, imprimirAnuncio } from "../lib/anuncio";
import { criarOrcamento, linkOrcamento } from "../lib/orcamentos";
import { mensagemCliente, snapshotItens, abaixoDoPiso } from "../lib/orcamentosCore";
import { analisarItens } from "../lib/motorPrecoDb";
import { cotacaoEuro } from "../lib/cotacao";
import { textoCotacao, ACRESCIMO_EURO } from "../lib/precoEuro";
import { fmtBRL } from "../lib/model";

// A folha do PDF tem largura fixa de 210mm (≈794px a 96dpi); em tela estreita
// não dá para "esticar" o iframe — o conteúdo cortaria. A prévia então mantém
// o A4 no tamanho real e aplica um transform:scale para caber na largura.
const A4_W = 794;   // 210mm em px @96dpi
const A4_H = 1123;  // 297mm em px @96dpi

export default function AnuncioModal({ itens = [], user, params, onClose }) {
  const [loading, setLoading] = useState(true);
  const [dados, setDados] = useState(null);   // { html, mensagem, link, total, semPreco, semFoto }
  const [erro, setErro] = useState(null);
  const [progresso, setProgresso] = useState({ feitas: 0, total: itens.length });
  const [copiado, setCopiado] = useState(false);
  const [avisoPdf, setAvisoPdf] = useState(null);     // retorno do "Salvar PDF" (iPhone abre aba nova)
  const [salvando, setSalvando] = useState(false);   // formulário "Salvar orçamento" aberto
  const [form, setForm] = useState({ cliente: "", whats: "", desconto: "" });
  const [salvo, setSalvo] = useState(null);          // orçamento persistido
  const [erroSalvar, setErroSalvar] = useState(null);
  const [pisos, setPisos] = useState({});            // sku → piso do motor novo (trava de prejuízo)
  const [autorizaPiso, setAutorizaPiso] = useState(false);
  const areaRef = useRef(null);
  const [larguraArea, setLarguraArea] = useState(0);

  // Largura útil da área de prévia (já sem o padding) → fator de escala do A4.
  useEffect(() => {
    const el = areaRef.current;
    if (!el) return;
    setLarguraArea(el.clientWidth);
    if (typeof ResizeObserver === "undefined") return;
    const ro = new ResizeObserver(([e]) => setLarguraArea(e.contentRect.width));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);
  const escala = larguraArea ? Math.min(1, larguraArea / A4_W) : 1;

  useEffect(() => {
    let cancel = false;
    (async () => {
      setLoading(true);
      setErro(null);
      setDados(null);
      setProgresso({ feitas: 0, total: itens.length });
      try {
        // Cotação do euro do MOMENTO da geração (sem o cache da sessão). Se nenhuma fonte responder,
        // o orçamento sai só em reais e o modal avisa.
        const cotacao = await cotacaoEuro({ forcar: true }).catch(() => null);
        const d = await montarOrcamento(itens, {
          cotacao,
          onProgress: (feitas, total) => { if (!cancel) setProgresso({ feitas, total }); },
        });
        if (!cancel) setDados(d);
      } catch (e) {
        if (!cancel) setErro(e.message || "Falha ao gerar o orçamento.");
      } finally {
        if (!cancel) setLoading(false);
      }
    })();
    return () => { cancel = true; };
  }, [itens]);

  const titulo = itens.length === 1 ? `Orçamento — ${itens[0].sku}` : `Orçamento — ${itens.length} itens`;

  // Piso por item (custo real do lote + taxas) para avisar quando o desconto leva abaixo do custo.
  useEffect(() => {
    let cancel = false;
    if (!params || !itens.length) return undefined;
    analisarItens(itens, params).then((m) => {
      if (cancel) return;
      const o = {}; m.forEach((r, sku) => { o[sku] = r.piso; }); setPisos(o);
    }).catch(() => {}); // sem piso: não trava, só não avisa
    return () => { cancel = true; };
  }, [itens, params]);
  const violacoes = abaixoDoPiso(snapshotItens(itens), Number(form.desconto) || 0, pisos);

  const copiar = async () => {
    if (!dados) return;
    try {
      await navigator.clipboard.writeText(dados.mensagem);
      setCopiado(true);
      setTimeout(() => setCopiado(false), 1800);
    } catch { /* clipboard indisponível */ }
  };
  const salvar = async () => {
    setErroSalvar(null);
    if (violacoes.length && !autorizaPiso) { setErroSalvar("Há itens abaixo do piso: marque a autorização para continuar."); return; }
    try {
      const orc = await criarOrcamento(itens, { clienteNome: form.cliente, clienteWhatsapp: form.whats, descontoPct: Number(form.desconto) || 0, cotacao: dados?.cotacao }, user);
      setSalvo(orc);
      await navigator.clipboard?.writeText(mensagemCliente(orc, linkOrcamento(orc.slug)));
    } catch (e) { setErroSalvar(e.message || "Falha ao salvar (a migration de orçamentos já foi aplicada?)."); }
  };
  // Sem await antes de imprimirAnuncio: no iPhone a aba nova só abre dentro do toque.
  const salvarPdf = () => {
    if (!dados) return;
    setAvisoPdf(null);
    imprimirAnuncio(dados.html).then((r) => {
      if (r === "nova-aba") setAvisoPdf("Abri o orçamento numa aba nova. Se a tela de impressão não aparecer, toque em Compartilhar → Imprimir e, na prévia, em Compartilhar → Salvar em Arquivos.");
      else if (r === "bloqueado") setAvisoPdf("O navegador bloqueou a aba nova do PDF. Libere pop-ups para este site e toque em Salvar PDF de novo.");
      else if (r === "erro") setAvisoPdf("Não consegui abrir a impressão neste navegador. Use Copiar msg ou WhatsApp.");
    });
  };
  const abrirWhats = () => { if (!dados) return; try { window.open(dados.link, "_blank"); } catch { /* noop */ } };

  return (
    <div className="fixed inset-0 z-[75] bg-gray-100 flex flex-col">
      <div className="bg-gray-900 text-white px-4 py-3 flex items-center justify-between shadow-md">
        <span className="font-bold">{titulo}</span>
        <button onClick={onClose} className="p-1.5 rounded-lg bg-gray-800" aria-label="Fechar">
          <X className="w-5 h-5" />
        </button>
      </div>

      {dados && (
        <div className={`px-4 py-1.5 text-xs border-b ${dados.cotacao ? "bg-sky-50 text-sky-800 border-sky-200" : "bg-amber-50 text-amber-800 border-amber-200"}`}>
          {dados.cotacao
            ? `${textoCotacao(dados.cotacao, "pt", { tz: "America/Sao_Paulo" })} · € com o acréscimo de ${Math.round(ACRESCIMO_EURO * 100)}% do preço Europa · vale para o PDF, a mensagem e o orçamento salvo.`
            : "⚠ Cotação do euro indisponível agora: o orçamento sai só em reais. Feche e gere de novo para tentar."}
        </div>
      )}

      {dados && (dados.semPreco.length > 0 || dados.semFoto.length > 0) && (
        <div className="px-4 py-2 text-xs bg-amber-50 text-amber-800 border-b border-amber-200 space-y-0.5">
          {dados.semPreco.length > 0 && (
            <div>⚠ {dados.semPreco.length} sem preço ideal — sai como "Sob consulta": {dados.semPreco.join(", ")}</div>
          )}
          {dados.semFoto.length > 0 && (
            <div>⚠ {dados.semFoto.length} sem foto — sai com placeholder: {dados.semFoto.join(", ")}</div>
          )}
        </div>
      )}

      <div className="flex-1 overflow-auto p-3">
        <div ref={areaRef} className="w-full">
          {loading && (
            <div className="mt-10 flex flex-col items-center gap-2 text-sm text-gray-500">
              <Loader2 className="w-8 h-8 animate-spin text-orange-500" />
              {progresso.total > 1 && <span>{progresso.feitas}/{progresso.total} produtos</span>}
            </div>
          )}
          {!loading && erro && <p className="mt-10 text-sm text-red-600 text-center">{erro}</p>}
          {!loading && dados && (
            // O wrapper reserva o tamanho JÁ escalado (transform não afeta layout).
            <div className="mx-auto bg-white shadow-lg"
              style={{ width: A4_W * escala, height: A4_H * itens.length * escala }}>
              <iframe title="Prévia do orçamento" srcDoc={dados.html} scrolling="no"
                style={{
                  width: A4_W, height: A4_H * itens.length, border: 0,
                  transform: `scale(${escala})`, transformOrigin: "0 0",
                }} />
            </div>
          )}
        </div>
      </div>

      {salvando && !loading && dados && (
        <div className="p-3 border-t border-gray-200 bg-white space-y-2 max-w-lg mx-auto w-full">
          {salvo ? (
            <p className="text-sm text-emerald-700"><b>{salvo.codigo}</b> salvo · mensagem com o link copiada. Gerencie em Vendas → Orçamentos.</p>
          ) : (
            <>
              <div className="grid grid-cols-2 gap-2">
                <input value={form.cliente} onChange={(e) => setForm({ ...form, cliente: e.target.value })} placeholder="Cliente" className="rounded-lg border border-gray-300 px-3 py-2 text-sm" />
                <input value={form.whats} onChange={(e) => setForm({ ...form, whats: e.target.value })} placeholder="WhatsApp (opcional)" inputMode="tel" className="rounded-lg border border-gray-300 px-3 py-2 text-sm" />
                <input value={form.desconto} onChange={(e) => setForm({ ...form, desconto: e.target.value })} placeholder="Desconto % (opcional)" inputMode="decimal" className="rounded-lg border border-gray-300 px-3 py-2 text-sm" />
                <button onClick={salvar} className="rounded-lg bg-orange-500 text-white text-sm font-bold">Salvar orçamento</button>
              </div>
              {violacoes.length > 0 && (
                <div className="text-xs text-red-700 bg-red-50 border border-red-200 rounded-lg p-2 space-y-1">
                  <p><b>{violacoes.length} item(ns) abaixo do piso</b> (não cobre custo e taxas): {violacoes.slice(0, 3).map((v) => `${v.sku} ${fmtBRL(v.valor)} < ${fmtBRL(v.piso)}`).join(" · ")}{violacoes.length > 3 ? "…" : ""}</p>
                  <label className="flex items-center gap-2"><input type="checkbox" checked={autorizaPiso} onChange={(e) => setAutorizaPiso(e.target.checked)} className="accent-red-600" /> Autorizo vender abaixo do piso</label>
                </div>
              )}
              {erroSalvar && <p className="text-xs text-red-600">{erroSalvar}</p>}
            </>
          )}
        </div>
      )}

      {avisoPdf && (
        <div className="px-4 py-2 text-xs bg-sky-50 text-sky-800 border-t border-sky-200 max-w-lg mx-auto w-full">{avisoPdf}</div>
      )}

      {!loading && dados && (
        <div className="p-3 border-t border-gray-200 bg-white flex gap-2 max-w-lg mx-auto w-full">
          <button onClick={() => setSalvando((v) => !v)}
            className="flex items-center justify-center gap-1.5 rounded-xl px-3 py-3 text-sm font-semibold border border-orange-200 text-orange-700 bg-orange-50" aria-label="Salvar orçamento">
            <Save className="w-4 h-4" />
          </button>
          <button onClick={copiar}
            className="flex-1 flex items-center justify-center gap-1.5 rounded-xl py-3 text-sm font-semibold border border-gray-300 text-gray-700 bg-white">
            {copiado ? <Check className="w-4 h-4 text-emerald-600" /> : <Copy className="w-4 h-4" />} {copiado ? "Copiado" : "Copiar msg"}
          </button>
          <button onClick={abrirWhats}
            className="flex-1 flex items-center justify-center gap-1.5 rounded-xl py-3 text-sm font-semibold border border-emerald-200 text-emerald-700 bg-emerald-50">
            <MessageCircle className="w-4 h-4" /> WhatsApp
          </button>
          <button onClick={salvarPdf}
            className="flex-[1.4] flex items-center justify-center gap-1.5 rounded-xl py-3 text-sm font-bold bg-gray-900 text-white">
            <Printer className="w-4 h-4" /> Salvar PDF
          </button>
        </div>
      )}
    </div>
  );
}
