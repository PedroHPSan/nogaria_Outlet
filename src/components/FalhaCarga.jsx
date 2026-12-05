import React from "react";
import { AlertTriangle } from "lucide-react";

// Falha ao ler uma lista do banco. Nunca mostrar um resultado parcial como se fosse o total.
// `dadosAntigos`: a tela mantém a última leitura completa (falha numa recarga).
export default function FalhaCarga({ dadosAntigos = false, onTentar }) {
  return (
    <div role="alert" className="rounded-xl border border-red-200 bg-red-50 px-3 py-2.5 text-sm text-red-700 flex items-center gap-2">
      <AlertTriangle className="w-4 h-4 shrink-0" />
      <span className="flex-1">
        {dadosAntigos ? "Falha ao atualizar: os dados na tela podem estar desatualizados." : "Falha ao carregar os dados."}
      </span>
      <button type="button" onClick={onTentar} className="font-bold underline">Tentar de novo</button>
    </div>
  );
}
