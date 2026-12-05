import React, { useState, useEffect } from "react";
import { ehInternacional } from "../lib/destinos";
import { supabase } from "../lib/supabase";
import { ALL_STATUS, CLASSE_STYLE, fmtBRL, statusIdx, LOTE_SEM, foraDoEstoque } from "../lib/model";
import { pendenteMedida } from "../lib/medidas";
import { carregarResultadoLotes } from "../lib/vendas";
import FalhaCarga from "../components/FalhaCarga";
import { lerTodas } from "../lib/paginar";
import CustoLoteModal from "../components/CustoLoteModal";
import CustosGlobaisModal from "../components/CustosGlobaisModal";
import {
  Loader2, Ruler, ChevronRight, Package, TrendingUp, Gauge, ListChecks,
  Users, MapPin, Boxes, Coins, Tag, Camera, Sparkles, DoorOpen, Wallet, ShoppingBag, Layers, Store,
} from "lucide-react";

const DEST_ORDER = ["Belém", "SP storage", "Venda local SP", "A definir"];
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const fmtDia = (d) => d.toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" });
const nomeUsuario = (email) => (email || "—").split("@")[0];

// Linha de "fila de trabalho": some quando não há nada pendente.
function QueueRow({ icon: Icon, color, label, hint, n, onClick }) {
  if (!n) return null;
  return (
    <button onClick={onClick} className="w-full flex items-center gap-3 py-2 text-left active:opacity-70">
      <span className={`w-9 h-9 rounded-lg flex items-center justify-center flex-shrink-0 ${color}`}><Icon className="w-4.5 h-4.5" /></span>
      <div className="flex-1 min-w-0">
        <p className="text-sm font-semibold text-gray-800">{n.toLocaleString("pt-BR")} {label}</p>
        {hint && <p className="text-xs text-gray-400">{hint}</p>}
      </div>
      <ChevronRight className="w-4 h-4 text-gray-300 flex-shrink-0" />
    </button>
  );
}

// Rajadas de alterações (importação, cadastro em massa) disparam muitos refreshKey seguidos:
// o painel espera a poeira baixar antes de reagregar tudo.
function useDebounced(valor, ms) {
  const [v, setV] = useState(valor);
  useEffect(() => { const t = setTimeout(() => setV(valor), ms); return () => clearTimeout(t); }, [valor, ms]);
  return v;
}
const pctDe = (a, b) => (b ? Math.round((a / b) * 100) : 0);
// Lote com custeio cadastrado: custo_total (já com adicionais). Legado: custo composto do motor ou custo_total.
const custoDoLote = (l) => Number(l.custo_origem === "composto" ? l.custo_total : (l.custo_composto ?? l.custo_total)) || 0;

export default function Dashboard({ lotes, onGoFiltered, refreshKey: refreshBruto, onOpenSalas, onOpenDestinos, onLotesChanged }) {
  const refreshKey = useDebounced(refreshBruto, 700);
  const [verTodosLotes, setVerTodosLotes] = useState(false);
  const [globaisAberto, setGlobaisAberto] = useState(false); // custos globais (valem para todos os lotes ou um subconjunto)
  const [editandoCusto, setEditandoCusto] = useState(null); // lote (linha de `lotes`) em edição
  const [abaCusto, setAbaCusto] = useState("lote");
  const [stats, setStats] = useState(null);
  const [falha, setFalha] = useState(false);
  const [tentativa, setTentativa] = useState(0);
  const [resultado, setResultado] = useState(null); // vw_lote_resultado (lucro realizado por lote)
  const [falhaResultado, setFalhaResultado] = useState(false);
  const [throughput, setThroughput] = useState(null); // vw_throughput_dia (ritmo)
  const [prod, setProd] = useState(null);             // vw_produtividade_dia (equipe)
  const [fin, setFin] = useState(null);               // vw_precificacao_resumo (financeiro)
  const [caixas, setCaixas] = useState(null);         // vw_caixas_abertas
  const [semSala, setSemSala] = useState(0);

  useEffect(() => {
    let cancel = false;
    (async () => {
      // Busca todos os itens (colunas leves) para agregar no cliente, paginando;
      // falha em qualquer página mantém o painel anterior em vez de somar um total parcial.
      let data;
      try {
        data = await lerTodas((de, ate) => supabase
          .from("itens").select("lote,grupo,classe,status,destino,preco_sugerido,valor_vendido,vendido_em,canal_venda,custo_direto,medidas_fonte,caixa_id,etiqueta_impressa,foto_feita")
          .order("sku").range(de, ate));
      } catch (e) {
        console.error("painel: leitura de itens", e);
        if (!cancel) setFalha(true);
        return;
      }
      if (cancel) return;
      setFalha(false);
      if (!data.length) return;
      const byStatus = {}, byClasse = {}, byLote = {}, byDestino = {}, byGrupo = {}, byCanal = {};
      let valSug = 0, valVendido = 0, pendMedida = 0, semCaixa = 0;
      let nEstoque = 0, valEstoque = 0, nVendidos = 0, semPreco = 0;
      const venda7 = { n: 0, val: 0 }, venda30 = { n: 0, val: 0 };
      const t7 = Date.now() - 7 * 86400000, t30 = Date.now() - 30 * 86400000;
      let semClasse = 0, destinoADefinir = 0, triSemEtiq = 0, triSemFoto = 0, triSemCaixa = 0;
      for (const it of data) {
        byStatus[it.status] = (byStatus[it.status] || 0) + 1;
        if (pendenteMedida(it)) pendMedida++;
        if (!it.caixa_id) semCaixa++;
        if (it.classe == null) semClasse++;
        const c = (byClasse[it.classe] = byClasse[it.classe] || { n: 0, val: 0, done: 0 });
        c.n++; c.val += Number(it.preco_sugerido) || 0;
        const done = statusIdx(it.status) >= 1 || it.status === "DESCARTE";
        if (done) c.done++;
        const l = (byLote[it.lote] = byLote[it.lote] || { n: 0, done: 0, val: 0, vendidos: 0, valEstoque: 0, receita: 0, semDireto: 0 });
        l.n++;
        if (it.custo_direto == null) l.semDireto++; l.val += Number(it.preco_sugerido) || 0; if (done) l.done++;
        const vendido = it.status === "VENDIDO" || it.status === "ENTREGUE";
        const sug = Number(it.preco_sugerido) || 0;
        if (vendido) { l.vendidos++; l.receita += Number(it.valor_vendido) || 0; }
        else if (!foraDoEstoque(it.status)) {
          l.valEstoque += sug; nEstoque++; valEstoque += sug;
          if (it.status !== "A_CATALOGAR" && !sug) semPreco++;
          const g = it.grupo || "Sem categoria";
          const gg = (byGrupo[g] = byGrupo[g] || { n: 0, val: 0 });
          gg.n++; gg.val += sug;
        }
        if (vendido) {
          nVendidos++;
          const rec = Number(it.valor_vendido) || 0;
          const tv = it.vendido_em ? new Date(it.vendido_em).getTime() : 0;
          if (tv >= t7) { venda7.n++; venda7.val += rec; }
          if (tv >= t30) { venda30.n++; venda30.val += rec; }
          const ch = it.canal_venda || "Não informado";
          const cc = (byCanal[ch] = byCanal[ch] || { n: 0, val: 0 });
          cc.n++; cc.val += rec;
        }
        // Destino logístico (null/legado vira "A definir").
        const dest = it.destino || "A definir";
        const dd = (byDestino[dest] = byDestino[dest] || { n: 0, val: 0 });
        dd.n++; dd.val += Number(it.preco_sugerido) || 0;
        if (dest === "A definir") destinoADefinir++;
        // Pendências acionáveis dos itens já catalogados (triados+).
        const triado = it.status !== "A_CATALOGAR";
        if (triado && !it.etiqueta_impressa) triSemEtiq++;
        if (triado && !it.foto_feita) triSemFoto++;
        if (triado && !it.caixa_id) triSemCaixa++;
        valSug += Number(it.preco_sugerido) || 0;
        if (it.status === "VENDIDO" || it.status === "ENTREGUE") valVendido += Number(it.valor_vendido) || 0;
      }
      setStats({
        byStatus, byClasse, byLote, byDestino, valSug, valVendido, pendMedida, semCaixa,
        semClasse, destinoADefinir, triSemEtiq, triSemFoto, triSemCaixa, total: data.length,
        byGrupo, byCanal, nEstoque, valEstoque, nVendidos, semPreco, venda7, venda30,
      });
    })();
    return () => { cancel = true; };
  }, [refreshKey, tentativa]);

  // Resultado realizado por lote (view vw_lote_resultado). Falha mantém a leitura anterior e avisa.
  useEffect(() => {
    let cancel = false;
    carregarResultadoLotes()
      .then((rows) => { if (!cancel) { setResultado(rows.filter((r) => Number(r.n_vendidos) > 0)); setFalhaResultado(false); } })
      .catch((e) => { console.error("painel: resultado por lote", e); if (!cancel) setFalhaResultado(true); });
    return () => { cancel = true; };
  }, [refreshKey, tentativa]);

  // Views de apoio do painel (ritmo, equipe, financeiro, caixas). Best-effort.
  useEffect(() => {
    let cancel = false;
    (async () => {
      const [t, p, f, c, ss] = await Promise.all([
        supabase.from("vw_throughput_dia").select("*").order("dia"),
        supabase.from("vw_produtividade_dia").select("*"),
        supabase.from("vw_precificacao_resumo").select("*").maybeSingle(),
        supabase.from("vw_caixas_abertas").select("*").order("criado_em"),
        supabase.from("caixas").select("codigo", { count: "exact", head: true }).is("sala_id", null),
      ]);
      if (cancel) return;
      setThroughput(t.data || []);
      setProd(p.data || []);
      setFin(f.data || null);
      setCaixas(c.data || []);
      setSemSala(ss.count || 0);
    })().catch(() => { if (!cancel) { setThroughput([]); setProd([]); setFin(null); setCaixas([]); setSemSala(0); } });
    return () => { cancel = true; };
  }, [refreshKey]);

  const tentarDeNovo = () => { setFalha(false); setTentativa((t) => t + 1); };
  if (!stats && falha) return <div className="px-4 pt-4"><FalhaCarga onTentar={tentarDeNovo} /></div>;
  if (!stats) return <div className="py-20 text-center"><Loader2 className="w-7 h-7 animate-spin text-orange-500 mx-auto" /></div>;

  const catalogados = stats.total - (stats.byStatus["A_CATALOGAR"] || 0);
  const aCatalogar = stats.byStatus["A_CATALOGAR"] || 0;
  const pct = stats.total ? Math.round((catalogados / stats.total) * 100) : 0;
  // União: lotes cadastrados + qualquer lote que apareça nos itens (mesmo sem linha em `lotes`).
  const vazio = { n: 0, done: 0, val: 0, vendidos: 0, valEstoque: 0, receita: 0, semDireto: 0 };
  const cadastrados = new Set(lotes.map((l) => String(l.lote)));
  const loteList = [
    ...lotes,
    ...Object.keys(stats.byLote).filter((k) => k !== "null" && !cadastrados.has(k)).map((k) => ({ lote: Number(k), referencia: null })),
  ]
    .map((l) => ({ ...l, ...vazio, ...(stats.byLote[l.lote] || {}), custo: custoDoLote(l) }))
    // lotes com peças e SEM custo vêm primeiro (é o que precisa de ação), depois por valor
    .sort((a, b) => (Number(b.n > 0 && !(b.custo > 0)) - Number(a.n > 0 && !(a.custo > 0))) || b.val - a.val);
  const investido = loteList.reduce((s, l) => s + l.custo, 0);
  const receitaLotesComCusto = loteList.filter((l) => l.custo > 0).reduce((s, l) => s + l.receita, 0);
  const sellThrough = pctDe(stats.nVendidos, stats.nVendidos + stats.nEstoque);
  const canaisList = Object.entries(stats.byCanal).sort((a, b) => b[1].val - a[1].val);
  const gruposList = Object.entries(stats.byGrupo).sort((a, b) => b[1].val - a[1].val);
  const maxGrupo = Math.max(1, ...gruposList.map(([, g]) => g.val));
  // Itens sem lote (lote=null): vira a chave "null" no agregador.
  const semLote = stats.byLote["null"];
  if (semLote) loteList.unshift({ lote: LOTE_SEM, referencia: "Sem lote", custo: 0, ...vazio, ...semLote });
  const semCusto = loteList.filter((l) => l.lote !== LOTE_SEM && l.n > 0 && !(l.custo > 0));
  // Lotes no modo "soma dos itens": cada produto precisa de custo direto, senão entra com custo zero.
  const semCustoItem = loteList.filter((l) => l.lote !== LOTE_SEM && l.custo_origem === "composto" && l.modo_custeio === "soma" && l.semDireto > 0);
  const lotesVisiveis = verTodosLotes ? loteList : loteList.slice(0, 8);

  // ---- Ritmo de catalogação (últimos 7 dias) + previsão de término ----
  const thr = throughput || [];
  const cutoff = new Date(); cutoff.setDate(cutoff.getDate() - 6);
  const cutoffStr = ymd(cutoff);
  const last7 = thr.filter((r) => r.dia >= cutoffStr);
  const triados7 = last7.reduce((s, r) => s + Number(r.triados || 0), 0);
  const diasAtivos = last7.filter((r) => Number(r.triados) > 0).length;
  const mediaDia = diasAtivos ? Math.round(triados7 / diasAtivos) : 0;
  const etaDias = mediaDia > 0 ? Math.ceil(aCatalogar / mediaDia) : null;
  const etaData = etaDias != null ? new Date(Date.now() + etaDias * 86400000) : null;
  const chartDias = thr.slice(-14);
  const maxTri = Math.max(1, ...chartDias.map((r) => Number(r.triados || 0)));

  // ---- Produtividade da equipe (últimos 7 dias) ----
  const prod7 = (prod || []).filter((r) => r.dia >= cutoffStr);
  const byUser = {};
  for (const r of prod7) {
    const u = (byUser[r.usuario] = byUser[r.usuario] || { triados: 0, etiquetas: 0, medidas: 0, caixas: 0, total: 0 });
    u.triados += Number(r.triados || 0); u.etiquetas += Number(r.etiquetas || 0);
    u.medidas += Number(r.medidas || 0); u.caixas += Number(r.caixas || 0); u.total += Number(r.total_acoes || 0);
  }
  const usersList = Object.entries(byUser).sort((a, b) => b[1].total - a[1].total);

  // ---- Destino logístico (ordem fixa + extras) ----
  const destKeys = [...DEST_ORDER.filter((d) => stats.byDestino[d]), ...Object.keys(stats.byDestino).filter((d) => !DEST_ORDER.includes(d))];

  const idade = (iso) => {
    const dias = Math.floor((Date.now() - new Date(iso).getTime()) / 86400000);
    return dias <= 0 ? "hoje" : dias === 1 ? "ontem" : `há ${dias} dias`;
  };

  return (
    <div className="px-4 pt-4 pb-24 space-y-4 desk:px-0 desk:pb-8 desk:space-y-0 desk:columns-2 desk-xl:columns-3 desk:gap-4 desk:[&>*]:break-inside-avoid desk:[&>*]:mb-4">
      {falha && <div className="desk:[column-span:all]"><FalhaCarga dadosAntigos onTentar={tentarDeNovo} /></div>}
      {/* Progresso geral da catalogação */}
      <div className="relative overflow-hidden bg-gradient-to-br from-brand to-brand-deep rounded-2xl p-5 text-white shadow-lg desk:[column-span:all]">
        <div className="pointer-events-none absolute -right-16 -top-20 w-52 h-52 rounded-full bg-[radial-gradient(circle,rgba(249,115,22,.4),rgba(249,115,22,0)_70%)]" />
        <p className="text-xs uppercase tracking-widest text-gray-400 font-semibold">Progresso da catalogação</p>
        <div className="flex items-end gap-3 mt-1">
          <span className="text-4xl font-bold">{pct}%</span>
          <span className="text-sm text-gray-300 pb-1">{catalogados.toLocaleString("pt-BR")} de {stats.total.toLocaleString("pt-BR")} itens</span>
        </div>
        <div className="h-2.5 bg-gray-700 rounded-full mt-3 overflow-hidden">
          <div className="h-full bg-orange-500 rounded-full transition-all" style={{ width: `${pct}%` }} />
        </div>
        <div className="grid grid-cols-2 gap-3 mt-4 text-sm">
          <div className="bg-white/10 ring-1 ring-white/10 rounded-xl p-3"><p className="text-blue-100/70 text-xs">Venda sugerida (catálogo)</p><p className="font-bold text-orange-400">{fmtBRL(stats.valSug)}</p></div>
          <div className="bg-white/10 ring-1 ring-white/10 rounded-xl p-3"><p className="text-blue-100/70 text-xs">Já vendido</p><p className="font-bold text-emerald-400">{fmtBRL(stats.valVendido)}</p></div>
        </div>
      </div>

      {/* Visão do outlet: estoque, vendas e retorno do investimento */}
      <div className="grid grid-cols-2 gap-3 desk:grid-cols-4 desk:[column-span:all]">
        <button onClick={() => onGoFiltered({})} className="bg-white rounded-2xl border border-gray-200 p-3.5 text-left active:bg-gray-50">
          <p className="text-[11px] uppercase tracking-wide text-gray-400 font-semibold flex items-center gap-1"><Layers className="w-3 h-3" /> Em estoque</p>
          <p className="text-2xl font-bold text-gray-900 mt-0.5">{stats.nEstoque.toLocaleString("pt-BR")}</p>
          <p className="text-xs text-gray-500">{fmtBRL(stats.valEstoque)} sugerido</p>
        </button>
        <div className="bg-white rounded-2xl border border-gray-200 p-3.5">
          <p className="text-[11px] uppercase tracking-wide text-gray-400 font-semibold flex items-center gap-1"><ShoppingBag className="w-3 h-3" /> Vendidos</p>
          <p className="text-2xl font-bold text-emerald-600 mt-0.5">{stats.nVendidos.toLocaleString("pt-BR")}</p>
          <p className="text-xs text-gray-500">{sellThrough}% do estoque total já saiu</p>
        </div>
        <div className="bg-white rounded-2xl border border-gray-200 p-3.5">
          <p className="text-[11px] uppercase tracking-wide text-gray-400 font-semibold">Vendas · 7 dias</p>
          <p className="text-xl font-bold text-gray-900 mt-0.5">{fmtBRL(stats.venda7.val)}</p>
          <p className="text-xs text-gray-500">{stats.venda7.n} peça(s)</p>
        </div>
        <div className="bg-white rounded-2xl border border-gray-200 p-3.5">
          <p className="text-[11px] uppercase tracking-wide text-gray-400 font-semibold">Vendas · 30 dias</p>
          <p className="text-xl font-bold text-gray-900 mt-0.5">{fmtBRL(stats.venda30.val)}</p>
          <p className="text-xs text-gray-500">{stats.venda30.n} peça(s){stats.venda30.n ? ` · ticket ${fmtBRL(stats.venda30.val / stats.venda30.n)}` : ""}</p>
        </div>
        {semCusto.length > 0 && (
          <div className="col-span-2 desk:col-span-4 bg-amber-50 border border-amber-200 rounded-2xl p-3.5">
            <p className="text-sm font-bold text-amber-800">{semCusto.length} lote(s) sem custo cadastrado</p>
            <p className="text-xs text-amber-700 mt-0.5">Sem o custo não há como medir a lucratividade. Cadastre o valor pago em cada lote:</p>
            <div className="flex flex-wrap gap-1.5 mt-2">
              {semCusto.map((l) => (
                <button key={l.lote} onClick={() => setEditandoCusto(l)}
                  className="px-2.5 py-1 rounded-full bg-white border border-amber-300 text-xs font-bold text-amber-800 active:bg-amber-100">
                  Lote {l.lote}{l.referencia ? ` · ${String(l.referencia).slice(0, 18)}` : ""}
                </button>
              ))}
            </div>
          </div>
        )}
        {semCustoItem.length > 0 && (
          <div className="col-span-2 desk:col-span-4 bg-amber-50 border border-amber-200 rounded-2xl p-3.5">
            <p className="text-sm font-bold text-amber-800">{semCustoItem.reduce((s, l) => s + l.semDireto, 0).toLocaleString("pt-BR")} item(ns) sem custo em lotes por soma</p>
            <p className="text-xs text-amber-700 mt-0.5">Nesses lotes o custo vem de cada produto; sem custo informado o item entra com valor zero:</p>
            <div className="flex flex-wrap gap-1.5 mt-2">
              {semCustoItem.map((l) => (
                <button key={l.lote} onClick={() => { setAbaCusto("produtos"); setEditandoCusto(l); }}
                  className="px-2.5 py-1 rounded-full bg-white border border-amber-300 text-xs font-bold text-amber-800 active:bg-amber-100">
                  Lote {l.lote} · {l.semDireto} sem custo
                </button>
              ))}
            </div>
          </div>
        )}
        {investido > 0 && (
          <div className="col-span-2 desk:col-span-4 bg-white rounded-2xl border border-gray-200 p-3.5">
            <p className="text-[11px] uppercase tracking-wide text-gray-400 font-semibold flex items-center gap-1"><Wallet className="w-3 h-3" /> Retorno do investimento (lotes com custo)</p>
            <div className="flex items-baseline justify-between mt-0.5">
              <span className="text-sm text-gray-600">Investido <b className="text-gray-900">{fmtBRL(investido)}</b></span>
              <span className="text-sm text-gray-600">Recuperado <b className={receitaLotesComCusto >= investido ? "text-emerald-600" : "text-orange-500"}>{fmtBRL(receitaLotesComCusto)}</b></span>
            </div>
            <div className="h-2 bg-gray-100 rounded-full mt-2 overflow-hidden">
              <div className={`h-full rounded-full ${receitaLotesComCusto >= investido ? "bg-emerald-500" : "bg-orange-400"}`} style={{ width: `${Math.min(100, pctDe(receitaLotesComCusto, investido))}%` }} />
            </div>
            <p className="text-[11px] text-gray-400 mt-1">{pctDe(receitaLotesComCusto, investido)}% recuperado · estoque restante sugerido em {fmtBRL(loteList.filter((l) => l.custo > 0).reduce((s, l) => s + l.valEstoque, 0))}</p>
          </div>
        )}
      </div>

      {/* Ritmo de catalogação + previsão de término */}
      {thr.length > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
            <Gauge className="w-3.5 h-3.5" /> Ritmo de catalogação
          </h3>
          <div className="grid grid-cols-3 gap-2 text-center">
            <div className="bg-gray-50 rounded-xl p-2.5">
              <p className="text-xl font-bold text-gray-800">{triados7}</p>
              <p className="text-[11px] text-gray-400 leading-tight">triados<br />em 7 dias</p>
            </div>
            <div className="bg-gray-50 rounded-xl p-2.5">
              <p className="text-xl font-bold text-orange-500">{mediaDia}</p>
              <p className="text-[11px] text-gray-400 leading-tight">por dia<br />trabalhado</p>
            </div>
            <div className="bg-gray-50 rounded-xl p-2.5">
              <p className="text-xl font-bold text-gray-800">{etaDias != null ? `${etaDias}d` : "—"}</p>
              <p className="text-[11px] text-gray-400 leading-tight">p/ zerar<br />a fila</p>
            </div>
          </div>
          <p className="text-xs text-gray-500 mt-2.5">
            {etaData
              ? <>Faltam <b>{aCatalogar.toLocaleString("pt-BR")}</b> a catalogar — no ritmo atual, conclui por volta de <b>{fmtDia(etaData)}</b>.</>
              : <>Faltam <b>{aCatalogar.toLocaleString("pt-BR")}</b> a catalogar. Sem ritmo recente para estimar a conclusão.</>}
          </p>
          {chartDias.length > 1 && (
            <div className="flex items-end gap-1 h-14 mt-3">
              {chartDias.map((r) => (
                <div key={r.dia} className="flex-1 flex flex-col items-center justify-end gap-1" title={`${r.dia}: ${r.triados} triados`}>
                  <div className="w-full bg-orange-400 rounded-sm" style={{ height: `${Math.max(4, (Number(r.triados) / maxTri) * 100)}%`, opacity: Number(r.triados) ? 1 : 0.25 }} />
                </div>
              ))}
            </div>
          )}
        </div>
      )}

      {/* Filas de trabalho — pendências acionáveis */}
      {(stats.pendMedida + stats.semClasse + stats.destinoADefinir + stats.triSemEtiq + stats.triSemFoto + stats.semPreco) > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-1 flex items-center gap-1.5">
            <ListChecks className="w-3.5 h-3.5" /> Filas de trabalho
          </h3>
          <div className="divide-y divide-gray-100">
            <QueueRow icon={Ruler} color="bg-amber-100 text-amber-700" n={stats.pendMedida}
              label="p/ medir" hint="Estimados ou não medidos (afeta o frete)" onClick={() => onGoFiltered({ pendMedida: true })} />
            <QueueRow icon={Sparkles} color="bg-purple-100 text-purple-700" n={stats.semClasse}
              label="sem classe" hint="Classificar (A+ … E)" onClick={() => onGoFiltered({ semClasse: true })} />
            <QueueRow icon={MapPin} color="bg-rose-100 text-rose-700" n={stats.destinoADefinir}
              label="com destino a definir" hint="Decidir Belém / storage / venda local" onClick={() => onGoFiltered({ destino: "A definir" })} />
            <QueueRow icon={Coins} color="bg-emerald-100 text-emerald-700" n={stats.semPreco}
              label="catalogados sem preço" hint="Definir preço antes de publicar" onClick={() => onGoFiltered({})} />
            <QueueRow icon={Tag} color="bg-sky-100 text-sky-700" n={stats.triSemEtiq}
              label="triados sem etiqueta" hint="Imprimir etiqueta" onClick={() => onGoFiltered({ semEtiqueta: true })} />
            <QueueRow icon={Camera} color="bg-indigo-100 text-indigo-700" n={stats.triSemFoto}
              label="triados sem foto" hint="Fotografar" onClick={() => onGoFiltered({ semFoto: true })} />
          </div>
        </div>
      )}
      {semSala > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <div className="divide-y divide-gray-100">
            <QueueRow icon={DoorOpen} color="bg-indigo-100 text-indigo-700" n={semSala}
              label="caixas sem sala" hint="Alocar as caixas numa sala" onClick={() => onOpenSalas?.()} />
          </div>
        </div>
      )}

      <button onClick={() => onOpenDestinos?.()}
        className="w-full rounded-xl py-2.5 text-sm font-bold bg-white border border-gray-200 text-gray-700 shadow-sm">
        Destinos e locais de storage
      </button>

      {falhaResultado && <div className="desk:[column-span:all]"><FalhaCarga dadosAntigos={!!resultado} onTentar={tentarDeNovo} /></div>}

      {resultado && resultado.length > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
            <TrendingUp className="w-3.5 h-3.5" /> Resultado por lote
          </h3>
          <div className="space-y-2.5">
            {resultado.map((r) => {
              const pctB = Math.round(Number(r.pct_breakeven || 0) * 100);
              const cobriu = pctB >= 100;
              return (
                <button key={String(r.lote)} onClick={() => onGoFiltered({ lote: r.lote == null ? LOTE_SEM : String(r.lote) })}
                  className="w-full text-left active:opacity-70">
                  <div className="flex justify-between items-baseline text-sm">
                    <span className="font-semibold text-gray-800">{r.lote == null ? "Sem lote" : `Lote ${r.lote}`}</span>
                    <span className={`font-bold ${Number(r.lucro_realizado) < 0 ? "text-red-600" : "text-emerald-600"}`}>{fmtBRL(r.lucro_realizado)}</span>
                  </div>
                  <div className="flex items-center gap-2 mt-1">
                    <div className="flex-1 h-2 bg-gray-100 rounded-full overflow-hidden">
                      <div className={`h-full rounded-full ${cobriu ? "bg-emerald-500" : "bg-orange-400"}`} style={{ width: `${Math.min(100, pctB)}%` }} />
                    </div>
                    <span className={`text-xs font-bold w-10 text-right ${cobriu ? "text-emerald-600" : "text-gray-500"}`}>{pctB}%</span>
                  </div>
                  <p className="text-[11px] text-gray-400 mt-0.5">{fmtBRL(r.receita_bruta)} de {fmtBRL(r.custo_total)} pago · {r.n_vendidos} vendido(s)</p>
                </button>
              );
            })}
          </div>
        </div>
      )}

      {stats.semCaixa > 0 && (
        <button onClick={() => onGoFiltered({ semCaixa: true })}
          className="w-full bg-white rounded-2xl border border-gray-200 p-4 flex items-center gap-3 text-left active:bg-gray-50">
          <span className="w-9 h-9 rounded-lg bg-indigo-100 text-indigo-700 flex items-center justify-center flex-shrink-0"><Package className="w-4.5 h-4.5" /></span>
          <div className="flex-1 min-w-0">
            <p className="text-sm font-semibold text-gray-800">{stats.semCaixa.toLocaleString("pt-BR")} itens a encaixotar</p>
            <p className="text-xs text-gray-400">Ainda sem caixa — encaixote em Conferir → Encaixotar</p>
          </div>
          <ChevronRight className="w-4 h-4 text-gray-300 flex-shrink-0" />
        </button>
      )}

      {/* Destino logístico (Belém × storage × ...) */}
      <div className="bg-white rounded-2xl border border-gray-200 p-4">
        <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
          <MapPin className="w-3.5 h-3.5" /> Destino logístico
        </h3>
        <div className="space-y-2">
          {destKeys.map((d) => {
            const v = stats.byDestino[d];
            const aDefinir = d === "A definir";
            return (
              <button key={d} onClick={() => onGoFiltered({ destino: d })} className="w-full flex items-center gap-3 active:opacity-70">
                <span className={`w-2.5 h-2.5 rounded-full flex-shrink-0 ${aDefinir ? "bg-rose-400" : "bg-orange-400"}`} />
                <div className="flex-1 text-left min-w-0">
                  <p className={`text-sm font-semibold ${aDefinir ? "text-rose-700" : "text-gray-800"}`}>{ehInternacional(d) ? "🌍 " : ""}{d}</p>
                  <p className="text-xs text-gray-400">{fmtBRL(v.val)} em catálogo</p>
                </div>
                <span className="text-sm font-bold text-gray-700">{v.n.toLocaleString("pt-BR")}</span>
                <ChevronRight className="w-4 h-4 text-gray-300 flex-shrink-0" />
              </button>
            );
          })}
        </div>
      </div>

      {/* Caixas em aberto */}
      {caixas && caixas.length > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
            <Boxes className="w-3.5 h-3.5" /> Caixas em aberto ({caixas.length})
          </h3>
          <div className="space-y-2.5">
            {caixas.map((c) => (
              <div key={c.codigo} className="flex items-center gap-3">
                <span className="w-9 h-9 rounded-lg bg-amber-100 text-amber-700 flex items-center justify-center flex-shrink-0 text-[11px] font-bold">{c.n_itens}</span>
                <div className="flex-1 min-w-0">
                  <p className="text-sm font-semibold text-gray-800 truncate">{c.codigo} · {c.destino || "—"}</p>
                  <p className="text-xs text-gray-400 truncate">{c.local_fisico || "sem local"} · aberta {idade(c.criado_em)}</p>
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* Produtividade da equipe (7 dias) */}
      {usersList.length > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-1 flex items-center gap-1.5">
            <Users className="w-3.5 h-3.5" /> Produtividade da equipe <span className="text-gray-300 normal-case font-medium">· 7 dias</span>
          </h3>
          <div className="grid grid-cols-[1fr_auto] gap-x-3 text-[11px] text-gray-400 uppercase tracking-wide font-semibold pb-1 border-b border-gray-100">
            <span>Pessoa</span>
            <span className="tabular-nums">Triag · Etiq · Med · Cx</span>
          </div>
          <div className="divide-y divide-gray-100">
            {usersList.map(([email, u]) => (
              <div key={email} className="grid grid-cols-[1fr_auto] gap-x-3 items-center py-2">
                <span className="text-sm font-semibold text-gray-800 truncate">{nomeUsuario(email)}</span>
                <span className="text-sm text-gray-600 tabular-nums font-medium">
                  <b className="text-gray-900">{u.triados}</b> · {u.etiquetas} · {u.medidas} · {u.caixas}
                </span>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* Saúde financeira do estoque catalogado */}
      {fin && (Number(fin.n_viavel) + Number(fin.n_inviavel)) > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
            <Coins className="w-3.5 h-3.5" /> Potencial financeiro (catalogado)
          </h3>
          <div className="grid grid-cols-2 gap-3">
            <div className="bg-gray-50 rounded-xl p-3">
              <p className="text-xs text-gray-400">Lucro líquido projetado</p>
              <p className="font-bold text-emerald-600">{fmtBRL(fin.lucro_liquido_potencial)}</p>
            </div>
            <div className="bg-gray-50 rounded-xl p-3">
              <p className="text-xs text-gray-400">Receita potencial (anúncio)</p>
              <p className="font-bold text-gray-800">{fmtBRL(fin.anuncio_potencial)}</p>
            </div>
          </div>
          <div className="flex items-center justify-between mt-3 text-sm">
            <span className="text-emerald-600 font-semibold">{Number(fin.n_viavel).toLocaleString("pt-BR")} viáveis p/ anúncio</span>
            <span className="text-gray-400">·</span>
            <span className="text-red-600 font-semibold">{Number(fin.n_inviavel).toLocaleString("pt-BR")} inviáveis (revisar)</span>
          </div>
        </div>
      )}

      <div className="bg-white rounded-2xl border border-gray-200 p-4">
        <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3">Funil de status</h3>
        <div className="space-y-1.5">
          {ALL_STATUS.map((s) => {
            const n = stats.byStatus[s.id] || 0;
            const w = stats.total ? Math.max(2, (n / stats.total) * 100) : 0;
            return (
              <button key={s.id} onClick={() => onGoFiltered({ status: s.id })} className="w-full flex items-center gap-2">
                <span className="text-xs text-gray-600 w-28 text-left truncate">{s.label}</span>
                <div className="flex-1 h-5 bg-gray-100 rounded overflow-hidden">
                  <div className={`h-full rounded ${s.id === "DESCARTE" ? "bg-red-300" : s.id === "VENDIDO" ? "bg-emerald-500" : "bg-orange-400"}`} style={{ width: `${w}%`, opacity: n ? 1 : 0.2 }} />
                </div>
                <span className="text-xs font-bold text-gray-700 w-12 text-right">{n.toLocaleString("pt-BR")}</span>
              </button>
            );
          })}
        </div>
      </div>

      <div className="bg-white rounded-2xl border border-gray-200 p-4">
        <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3">Onde está o dinheiro (por classe)</h3>
        <div className="space-y-2">
          {["A+", "A", "B", "C", "D", "E"].map((c) => {
            const d = stats.byClasse[c]; if (!d) return null;
            return (
              <button key={c} onClick={() => onGoFiltered({ classe: c })} className="w-full flex items-center gap-3">
                <span className={`w-8 h-8 rounded-lg flex items-center justify-center text-xs font-bold ${CLASSE_STYLE[c]}`}>{c}</span>
                <div className="flex-1 text-left">
                  <p className="text-sm font-semibold text-gray-800">{fmtBRL(d.val)}</p>
                  <p className="text-xs text-gray-400">{d.n} itens · {d.done} processados</p>
                </div>
                <span className="text-xs font-bold text-gray-500">{d.n ? Math.round((d.done / d.n) * 100) : 0}%</span>
              </button>
            );
          })}
        </div>
      </div>

      {/* Categorias em estoque */}
      {gruposList.length > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
            <Store className="w-3.5 h-3.5" /> Estoque por categoria
          </h3>
          <div className="space-y-2">
            {gruposList.slice(0, 8).map(([g, v]) => (
              <button key={g} onClick={() => onGoFiltered({ grupo: g })} className="w-full text-left active:opacity-70">
                <div className="flex justify-between text-sm">
                  <span className="font-semibold text-gray-800 truncate">{g}</span>
                  <span className="text-gray-500 flex-shrink-0 ml-2">{v.n.toLocaleString("pt-BR")} · {fmtBRL(v.val)}</span>
                </div>
                <div className="h-1.5 bg-gray-100 rounded-full mt-1 overflow-hidden"><div className="h-full bg-orange-400 rounded-full" style={{ width: `${(v.val / maxGrupo) * 100}%` }} /></div>
              </button>
            ))}
          </div>
        </div>
      )}

      {/* Canais de venda */}
      {canaisList.length > 0 && (
        <div className="bg-white rounded-2xl border border-gray-200 p-4">
          <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3 flex items-center gap-1.5">
            <ShoppingBag className="w-3.5 h-3.5" /> Vendas por canal
          </h3>
          <div className="divide-y divide-gray-100">
            {canaisList.map(([c, v]) => (
              <div key={c} className="flex items-center justify-between py-1.5 text-sm">
                <span className="font-semibold text-gray-800">{c}</span>
                <span className="text-gray-500">{v.n} · <b className="text-gray-900">{fmtBRL(v.val)}</b></span>
              </div>
            ))}
          </div>
        </div>
      )}

      <div className="bg-white rounded-2xl border border-gray-200 p-4">
        <h3 className="text-xs font-bold uppercase tracking-wide text-gray-500 mb-3">Lotes ({loteList.length})</h3>
        <div className="space-y-3">
          {lotesVisiveis.map((l) => {
            const p = pctDe(l.done, l.n);
            const semItens = l.n === 0;
            return (
              <div key={l.lote}>
              <button onClick={() => onGoFiltered({ lote: String(l.lote) })} className="w-full text-left active:opacity-70">
                <div className="flex justify-between text-sm gap-2">
                  <span className="font-semibold text-gray-800 truncate">
                    {l.lote === LOTE_SEM ? "Sem lote" : `Lote ${l.lote}`}
                    {l.referencia && l.lote !== LOTE_SEM && <span className="text-gray-400 font-normal"> · {l.referencia}</span>}
                  </span>
                  <span className="text-gray-500 flex-shrink-0">{fmtBRL(l.val)} · {l.done}/{l.n}</span>
                </div>
                <div className="h-1.5 bg-gray-100 rounded-full mt-1 overflow-hidden"><div className="h-full bg-gray-800 rounded-full" style={{ width: `${p}%` }} /></div>
                <p className="text-[11px] text-gray-400 mt-0.5">
                  {semItens ? "Sem itens cadastrados ainda"
                    : <>{l.vendidos} vendido(s) · {fmtBRL(l.valEstoque)} em estoque{l.custo > 0 ? ` · custo ${fmtBRL(l.custo)} (${(l.val / l.custo).toFixed(1).replace(".", ",")}× sugerido)` : " · custo não informado"}</>}
                </p>
              </button>
              {l.lote !== LOTE_SEM && (
                <button onClick={() => setEditandoCusto(l)} className="text-[11px] font-bold text-orange-600 mt-0.5">
                  {l.custo > 0 ? "Editar custo" : "Cadastrar custo"}
                </button>
              )}
              </div>
            );
          })}
        </div>
        <button onClick={() => setGlobaisAberto(true)} className="w-full mt-3 rounded-xl border border-emerald-300 bg-emerald-50 text-emerald-800 text-sm font-bold py-2">
          Custos globais (valem para vários lotes)
        </button>
        {loteList.length > 8 && (
          <button onClick={() => setVerTodosLotes((v) => !v)} className="w-full mt-3 text-xs font-bold text-orange-600 py-1.5">
            {verTodosLotes ? "Mostrar menos" : `Ver todos os ${loteList.length} lotes`}
          </button>
        )}
      </div>
      {globaisAberto && <CustosGlobaisModal lotes={lotes} onClose={() => setGlobaisAberto(false)} onSaved={() => onLotesChanged?.()} />}
      {editandoCusto && (
        <CustoLoteModal lote={editandoCusto} abaInicial={abaCusto} onClose={() => { setEditandoCusto(null); setAbaCusto("lote"); }}
          onSaved={() => { onLotesChanged?.(); }} />
      )}
    </div>
  );
}
