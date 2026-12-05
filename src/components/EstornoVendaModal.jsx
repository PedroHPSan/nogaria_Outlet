// Estorno de venda (devolução): motivo obrigatório, confirmação de que a peça voltou (se já entregue) e o resumo do que
// vai acontecer. Só a Bárbara vê o botão que abre este modal; a trava de verdade é no banco (venda_devolver_*).
import React, { useState } from "react";
import { Loader2, AlertTriangle } from "lucide-react";

// props: titulo, descricao (texto do que será devolvido), entregue (exige "a peça voltou"), pagoAtivo (R$ ainda não
// estornado: bloqueia), onConfirmar(motivo, recebido) → Promise (lança em caso de erro), onFechar()
export default function EstornoVendaModal({ titulo, descricao, entregue = false, pagoAtivo = 0, onConfirmar, onFechar }) {
  const [motivo, setMotivo] = useState("");
  const [recebido, setRecebido] = useState(false);
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState(null);
  const bloqueado = pagoAtivo > 0.004;
  const pronto = motivo.trim().length >= 3 && (!entregue || recebido) && !bloqueado;

  const confirmar = async () => {
    setOcupado(true); setErro(null);
    try { await onConfirmar(motivo.trim(), recebido); }
    catch (e) { setErro(e.message || String(e)); setOcupado(false); }
  };

  return (
    <div className="fixed inset-0 z-50 bg-black/40 flex items-end sm:items-center justify-center p-3" role="dialog" aria-label="Estornar venda">
      <div className="bg-white rounded-2xl w-full max-w-md p-4 space-y-3">
        <p className="font-bold text-gray-900">{titulo}</p>
        <p className="text-xs text-gray-600">{descricao}</p>
        <ul className="text-xs text-gray-600 list-disc pl-4 space-y-0.5">
          <li>O item volta para <b>PRONTO</b> e fica disponível para vender de novo.</li>
          <li>Catálogo do WhatsApp: a peça volta sozinha. Amazon e Instagram não são republicados: faça à mão.</li>
          <li>Os dados da venda ficam guardados no histórico de devoluções.</li>
        </ul>
        {bloqueado && (
          <p className="text-xs text-red-600 flex items-start gap-1.5">
            <AlertTriangle className="w-4 h-4 mt-0.5 shrink-0" />
            Ainda há {pagoAtivo.toLocaleString("pt-BR", { style: "currency", currency: "BRL" })} em pagamentos ativos. Estorne os pagamentos primeiro.
          </p>
        )}
        <input value={motivo} onChange={(e) => setMotivo(e.target.value)} placeholder="Motivo da devolução (obrigatório)"
          className="w-full rounded-lg border border-gray-300 px-2 py-2 text-sm" autoFocus />
        {entregue && (
          <label className="flex items-start gap-2 text-xs text-gray-700">
            <input type="checkbox" checked={recebido} onChange={(e) => setRecebido(e.target.checked)} className="mt-0.5" />
            Já foi entregue ao cliente: confirmo que a peça voltou fisicamente para o estoque.
          </label>
        )}
        {erro && <p className="text-xs text-red-600 flex items-start gap-1.5"><AlertTriangle className="w-4 h-4 mt-0.5 shrink-0" /> {erro}</p>}
        <div className="flex gap-2 justify-end items-center">
          {ocupado && <Loader2 className="w-4 h-4 animate-spin text-orange-500" />}
          <button onClick={onFechar} disabled={ocupado} className="px-3 py-1.5 text-xs text-gray-500">Voltar</button>
          <button onClick={confirmar} disabled={!pronto || ocupado} className="px-3 py-1.5 rounded-lg bg-red-600 text-white text-xs font-bold disabled:opacity-50">
            Estornar venda
          </button>
        </div>
      </div>
    </div>
  );
}
