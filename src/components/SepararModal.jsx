// "Separar para…": 1 item na sacola de um cliente (cria a sacola ou soma na aberta) e reserva.
// Cliente com mais de uma sacola aberta: o vendedor escolhe em qual (ou "nova") antes de separar (#217).
import React, { useCallback, useEffect, useState } from "react";
import { X, Loader2, AlertTriangle, ShoppingBag } from "lucide-react";
import { separar, listarSacolas, promoParaSacola } from "../lib/sacolas";
import { statusEfetivo } from "../lib/orcamentosCore";
import { sacolasAbertasDe, SACOLA_NOVA } from "../lib/sacolasCore";
import { fmtBRL } from "../lib/model";

export default function SepararModal({ item, user, onClose, onFeito }) {
  const [nome, setNome] = useState("");
  const [whatsapp, setWhatsapp] = useState("");
  const [abertas, setAbertas] = useState([]);
  const [sacolaId, setSacolaId] = useState(null); // sacola escolhida (id ou SACOLA_NOVA)
  const [salvando, setSalvando] = useState(false);
  const [erro, setErro] = useState(null);
  const [feito, setFeito] = useState(null);
  const [promo, setPromo] = useState(null); // campanha vigente (preço vem do servidor)

  const carregarAbertas = useCallback(() => listarSacolas({ status: "ABERTA" })
    .then((l) => setAbertas(l.filter((s) => statusEfetivo(s) === "ABERTA")))
    .catch(() => {}), []);
  useEffect(() => { carregarAbertas(); }, [carregarAbertas]);

  useEffect(() => { promoParaSacola(item).then(setPromo).catch(() => {}); }, [item]);

  const escolher = (s) => { setNome(s.cliente_nome || ""); setWhatsapp(s.cliente_whatsapp || ""); setSacolaId(s.id); };

  // Sacolas abertas do cliente digitado; a escolha só vale se ainda for uma delas. Digitar outro cliente limpa a escolha;
  // "Sacola nova" escolhida vale mesmo que, depois de recarregar, sobre só uma sacola aberta.
  const doCliente = (nome.trim() || whatsapp.trim()) ? sacolasAbertasDe(abertas, { nome, whatsapp }) : [];
  const precisaEscolher = doCliente.length > 1;
  const destino = sacolaId === SACOLA_NOVA ? SACOLA_NOVA
    : doCliente.some((s) => s.id === sacolaId) ? sacolaId : null;

  const confirmar = async () => {
    if (!nome.trim() && !whatsapp.trim()) { setErro("Informe o nome ou o WhatsApp do cliente."); return; }
    if (precisaEscolher && !destino) { setErro("Este cliente tem mais de uma sacola aberta: escolha em qual separar."); return; }
    setSalvando(true); setErro(null);
    try {
      const s = await separar(item, { nome, whatsapp }, user, { sacolaId: destino });
      setFeito(s); onFeito?.(s);
    } catch (e) {
      setErro(e.message || String(e));
      carregarAbertas(); // outra sacola pode ter aberto depois que o modal carregou: atualiza a escolha
    }
    finally { setSalvando(false); }
  };

  return (
    <div className="fixed inset-0 z-50 bg-black/50 flex items-end sm:items-center justify-center" onClick={onClose}>
      <div className="bg-white w-full sm:max-w-md rounded-t-2xl sm:rounded-2xl p-4 space-y-3" onClick={(e) => e.stopPropagation()}>
        <div className="flex items-center justify-between">
          <h3 className="font-bold text-gray-900 flex items-center gap-2"><ShoppingBag className="w-4 h-4 text-orange-500" /> Separar para o cliente</h3>
          <button onClick={onClose} aria-label="Fechar"><X className="w-5 h-5 text-gray-500" /></button>
        </div>
        <p className="text-sm text-gray-600"><span className="font-mono font-bold">{item.sku}</span> · {item.produto} · {promo ? <><span className="line-through text-gray-400">{fmtBRL(promo.preco_cheio)}</span> <b className="text-red-600">{fmtBRL(promo.preco)}</b></> : fmtBRL(item.preco_ideal || 0)}</p>
        {promo && <p className="text-xs rounded-lg bg-red-50 text-red-700 p-2">Campanha <b>{promo.campanha_nome}</b> até {new Date(promo.campanha_fim).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" })}. O item entra na sacola com o preço promocional; se o pagamento sair depois do fim, a equipe decide manter ou cobrar o preço cheio.</p>}

        {feito ? (
          <div className="space-y-3">
            <p className="text-sm text-emerald-700 font-semibold">
              Separado na sacola {feito.codigo} de {feito.cliente_nome || feito.cliente_whatsapp} ({feito.itens.length} item(ns)).
            </p>
            <button onClick={onClose} className="w-full rounded-xl py-2.5 font-bold bg-gray-900 text-white">Fechar</button>
          </div>
        ) : (
          <>
            {abertas.length > 0 && (
              <div className="flex gap-1.5 overflow-x-auto pb-1">
                {abertas.map((s) => (
                  <button key={s.id} onClick={() => escolher(s)}
                    className="px-3 py-1 rounded-full text-xs font-semibold whitespace-nowrap bg-orange-50 text-orange-700 border border-orange-200">
                    {s.cliente_nome || s.cliente_whatsapp} · {s.codigo} · {s.itens.length}
                  </button>
                ))}
              </div>
            )}
            <input value={nome} onChange={(e) => { setNome(e.target.value); setSacolaId(null); }} placeholder="Nome do cliente" autoFocus
              className="w-full rounded-lg border border-gray-300 px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
            <input value={whatsapp} onChange={(e) => { setWhatsapp(e.target.value); setSacolaId(null); }} placeholder="WhatsApp (com DDD) — opcional" inputMode="tel"
              className="w-full rounded-lg border border-gray-300 px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
            {precisaEscolher && (
              <div className="space-y-1.5">
                <p className="text-xs font-semibold text-gray-700">Este cliente tem {doCliente.length} sacolas abertas. Separar em:</p>
                <div className="flex flex-wrap gap-1.5">
                  {[...doCliente.map((s) => ({ id: s.id, rotulo: `${s.codigo} · ${s.itens.length} item(ns)` })), { id: SACOLA_NOVA, rotulo: "Sacola nova" }].map((o) => (
                    <button key={o.id} type="button" onClick={() => setSacolaId(o.id)} aria-pressed={destino === o.id}
                      className={`px-3 py-1 rounded-full text-xs font-semibold border ${destino === o.id ? "bg-orange-500 text-white border-orange-500" : "bg-white text-gray-700 border-gray-300"}`}>
                      {o.rotulo}
                    </button>
                  ))}
                </div>
              </div>
            )}
            {erro && <p className="text-sm text-red-600 flex items-start gap-1.5"><AlertTriangle className="w-4 h-4 mt-0.5 shrink-0" /> {erro}</p>}
            <button onClick={confirmar} disabled={salvando}
              className="w-full rounded-xl py-3 font-bold bg-orange-500 text-white flex items-center justify-center gap-2 disabled:opacity-60">
              {salvando && <Loader2 className="w-4 h-4 animate-spin" />} Separar e reservar
            </button>
          </>
        )}
      </div>
    </div>
  );
}
