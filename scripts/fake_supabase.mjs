// Cliente Supabase falso para testar, no Node, como as libs de src/lib tratam `{ error }`.
// Importe este módulo ANTES de importar (dinamicamente) a lib testada.
import { registerHooks } from "node:module";

export const chamadas = [];
let responder = () => ({ data: null, error: null });
export const responderCom = (fn) => { chamadas.length = 0; responder = fn; };
const executar = (c) => { chamadas.push(c); return Promise.resolve(responder(c)); };

const consulta = (tabela) => {
  const c = { tabela, op: "select" };
  const q = new Proxy({}, {
    get(_, nome) {
      if (nome === "then") return (ok, falha) => executar(c).then(ok, falha);
      if (["insert", "update", "delete", "upsert"].includes(nome)) return () => { c.op = nome; return q; };
      return () => q; // filtros, ordenação, range, single…
    },
  });
  return q;
};
const arquivo = (op) => () => executar({ tabela: "storage", op });

globalThis.__supabaseFalso = {
  from: consulta,
  storage: { from: () => ({ upload: arquivo("upload"), remove: arquivo("remove"), createSignedUrl: arquivo("assinar") }) },
};

registerHooks({
  resolve(spec, ctx, next) {
    if (spec === "./supabase") return { url: "data:text/javascript,export const supabase = globalThis.__supabaseFalso;", shortCircuit: true };
    // o Vite aceita import relativo sem extensão; o Node não
    if (spec.startsWith("./") && !/\.m?js$/.test(spec) && ctx.parentURL?.includes("/src/lib/")) return next(`${spec}.js`, ctx);
    return next(spec, ctx);
  },
});
