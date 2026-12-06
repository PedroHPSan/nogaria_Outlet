// Cliente Supabase falso para testar, no Node, como as libs de src/lib tratam `{ error }`.
// Importe este módulo ANTES de importar (dinamicamente) a lib testada.
import { register } from "node:module";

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
  rpc: (nome, args) => executar({ rpc: nome, args }),
  storage: { from: () => ({ upload: arquivo("upload"), remove: arquivo("remove"), copy: arquivo("copy"), createSignedUrl: arquivo("assinar") }) },
};

// register (e não registerHooks) porque o CI roda Node 20.
register("./fake_supabase_loader.mjs", import.meta.url);
