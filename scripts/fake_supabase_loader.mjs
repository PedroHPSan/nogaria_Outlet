// Hook de resolução usado por fake_supabase.mjs (roda na thread de loaders do Node).
export async function resolve(spec, ctx, next) {
  if (spec === "./supabase" || spec === "./supabase.js") return { url: "data:text/javascript,export const supabase = globalThis.__supabaseFalso;", shortCircuit: true };
  // o Vite aceita import relativo sem extensão; o Node não
  if (spec.startsWith("./") && !/\.m?js$/.test(spec) && ctx.parentURL?.includes("/src/lib/")) return next(`${spec}.js`, ctx);
  return next(spec, ctx);
}
