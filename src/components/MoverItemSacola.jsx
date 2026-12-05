// Mover item entre sacolas a pagar (só gestor): arrastar (mouse ou toque) ou botão "Mover". As duas entradas caem no
// mesmo modal de confirmação; a regra está em sacolasCore (prévia) e na RPC sacola_mover_item (trava).
import React, { useState } from "react";
import { createPortal } from "react-dom";
import { DndContext, DragOverlay, PointerSensor, useDraggable, useDroppable, useSensor, useSensors, pointerWithin } from "@dnd-kit/core";
import { GripVertical, Loader2 } from "lucide-react";
import { previaMover, destinosPara } from "../lib/sacolasCore";
import { fmtBRL } from "../lib/model";

const NOVA = "nova";
const nomeDa = (s) => s.cliente_nome || s.cliente_whatsapp || "Sem cliente";

// Envolve a lista de sacolas. `onSoltar(origem, sku, destino | null)` — destino nulo = sacola nova.
export function ArrastarItens({ ativo, onSoltar, children }) {
  const [arrastando, setArrastando] = useState(null); // { sacola, item }
  const sensores = useSensors(useSensor(PointerSensor, { activationConstraint: { distance: 6 } }));
  if (!ativo) return children;
  return (
    <DndContext sensors={sensores} collisionDetection={pointerWithin}
      onDragStart={({ active }) => setArrastando(active.data.current)}
      onDragCancel={() => setArrastando(null)}
      onDragEnd={({ active, over }) => {
        setArrastando(null);
        if (!over) return;
        const { sacola, item } = active.data.current;
        onSoltar(sacola, item.sku, over.id === NOVA ? null : over.data.current.sacola);
      }}>
      {children}
      {arrastando && <ZonaNovaSacola />}
      {createPortal(
        <DragOverlay zIndex={60} dropAnimation={null}>
          {arrastando && <div className="w-max max-w-[70vw] rounded-lg bg-gray-900 text-white text-xs font-semibold px-3 py-2 shadow-lg truncate">{arrastando.item.produto} ({arrastando.item.sku})</div>}
        </DragOverlay>, document.body)}
    </DndContext>
  );
}

// No topo, fora da lista: sobre um alvo fixo o dnd-kit não rola, e embaixo ele cobria a faixa de rolagem.
function ZonaNovaSacola() {
  const { setNodeRef, isOver } = useDroppable({ id: NOVA });
  return (
    <div ref={setNodeRef} className={`fixed top-3 inset-x-3 z-50 rounded-xl border-2 border-dashed p-5 text-center text-sm font-bold ${isOver ? "bg-orange-500 border-orange-600 text-white" : "bg-white border-orange-400 text-orange-700"}`}>
      Soltar aqui para separar em uma sacola nova
    </div>
  );
}

// Cartão de sacola que aceita item arrastado de outra.
export function SacolaSoltavel({ sacola, aceita, className, children }) {
  const { setNodeRef, isOver, active } = useDroppable({ id: sacola.id, data: { sacola }, disabled: !aceita });
  const destaque = aceita && isOver && active?.data.current.sacola.id !== sacola.id;
  return <div ref={setNodeRef} className={`${className} ${destaque ? "ring-2 ring-orange-500 bg-orange-50" : ""}`}>{children}</div>;
}

// Alça de arraste. touch-none só nela: no resto do cartão o dedo continua rolando a lista.
export function AlcaItem({ sacola, item }) {
  const { setNodeRef, listeners, attributes } = useDraggable({ id: `${sacola.id}:${item.sku}`, data: { sacola, item } });
  return (
    <button ref={setNodeRef} {...listeners} {...attributes} type="button" aria-label={`Arrastar ${item.sku}`} title="Arraste para outra sacola"
      className="touch-none cursor-grab shrink-0 -ml-2 -my-1.5 p-2.5 text-gray-400">
      <GripVertical className="w-3.5 h-3.5" />
    </button>
  );
}

// Confirmação. `pedido` = { origem, sku, destino } — destino undefined: ainda escolher; null: sacola nova.
export function MoverItemModal({ pedido, sacolas, ocupado, erro, onFechar, onConfirmar }) {
  const [escolha, setEscolha] = useState(pedido.destino === undefined ? undefined : pedido.destino?.id ?? NOVA);
  const [todasAbertas, setTodasAbertas] = useState(false);
  const { origem, sku } = pedido;
  const item = origem.itens.find((i) => i.sku === sku);
  const { doCliente, outras } = destinosPara(sacolas, origem);
  const escolhida = [...doCliente, ...outras].find((s) => s.id === escolha) || null;
  const mostrarOutras = todasAbertas || (!!escolhida && outras.includes(escolhida));
  const previa = escolha === undefined || (escolha !== NOVA && !escolhida) ? null : previaMover(origem, sku, escolhida);

  const opcao = (valor, titulo, detalhe) => (
    <label key={valor} className={`flex items-start gap-2 rounded-lg border p-2 text-xs cursor-pointer ${escolha === valor ? "border-orange-500 bg-orange-50" : "border-gray-200"}`}>
      <input type="radio" name="destino" checked={escolha === valor} onChange={() => setEscolha(valor)} className="mt-0.5" />
      <span className="min-w-0"><span className="block font-bold text-gray-900 truncate">{titulo}</span><span className="block text-gray-500">{detalhe}</span></span>
    </label>
  );
  const opcaoSacola = (s) => opcao(s.id, `${nomeDa(s)} · ${s.codigo}`, `${s.itens.length} item(ns) · ${s.itens.map((i) => i.produto).join(", ").slice(0, 70)}`);

  return (
    <div className="fixed inset-0 z-50 bg-black/40 flex items-end sm:items-center justify-center p-3" role="dialog" aria-label="Mover item">
      <div className="bg-white rounded-2xl w-full max-w-md p-4 space-y-3 max-h-[90vh] overflow-y-auto">
        <p className="font-bold text-gray-900">Mover {item?.produto} ({sku})</p>
        <p className="text-xs text-gray-600">Sai da sacola {origem.codigo} de {nomeDa(origem)}. O preço do item vai junto; vale o desconto e o prazo da sacola de destino.</p>
        <div className="space-y-1.5">
          {doCliente.map(opcaoSacola)}
          {opcao(NOVA, "Sacola nova", `Separa para ${nomeDa(origem)} uma negociação à parte`)}
          {mostrarOutras && outras.map(opcaoSacola)}
          {!mostrarOutras && outras.length > 0 && <button type="button" onClick={() => setTodasAbertas(true)} className="text-xs text-orange-700 font-semibold underline">Mostrar todas as sacolas abertas ({outras.length})</button>}
        </div>
        {escolhida && outras.includes(escolhida) && <p className="text-xs text-amber-800 bg-amber-100 rounded-lg p-2 font-semibold">Atenção: essa sacola está em outro nome/WhatsApp ({nomeDa(escolhida)}).</p>}
        {previa?.ok && (
          <p className="text-xs text-gray-700">
            {origem.codigo}: <b>{fmtBRL(previa.totalOrigem)}</b>{previa.cancelaOrigem ? " (fica sem itens e é cancelada)" : ""} · {escolhida?.codigo || "sacola nova"}: <b>{fmtBRL(previa.totalDestino)}</b>
            {(origem.parcelas || []).length > 0 || (escolhida?.parcelas || []).length > 0 ? " · refaça o plano de parcelas depois." : ""}
          </p>
        )}
        {previa && !previa.ok && <p className="text-xs text-red-600 font-semibold">{previa.motivo}</p>}
        {erro && <p className="text-xs text-red-600 font-semibold">{erro}</p>}
        <div className="flex gap-2 justify-end items-center">
          {ocupado && <Loader2 className="w-4 h-4 animate-spin text-orange-500" />}
          <button onClick={onFechar} disabled={ocupado} className="px-3 py-1.5 text-xs text-gray-500">Cancelar</button>
          <button disabled={ocupado || !previa?.ok} onClick={() => onConfirmar(escolhida?.id ?? null)} className="px-3 py-1.5 rounded-lg bg-orange-600 text-white text-xs font-bold disabled:opacity-50">Mover item</button>
        </div>
      </div>
    </div>
  );
}
