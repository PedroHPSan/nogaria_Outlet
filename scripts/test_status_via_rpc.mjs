// N2 (#85): o app só muda status de item por RPC (mover_etapa / baixar_venda / marcar_entregue / venda_devolver_*).
// Teste estático: falha se algum arquivo de src/ grava `status` direto em `itens`. Rode: npm run test:statusrpc
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

const arquivos = (dir) => readdirSync(dir).flatMap((n) => {
  const p = join(dir, n);
  return statSync(p).isDirectory() ? arquivos(p) : /\.(js|jsx)$/.test(n) ? [p] : [];
});
const src = arquivos("src").map((p) => [p, readFileSync(p, "utf8")]);
let n = 0;
const ok = (c, m) => { assert.ok(c, m); n++; console.log(`  ok  ${m}`); };

console.log("nenhum update de itens grava status");
const PADROES = [
  [/status:\s*(novoStatus|"(VENDIDO|ENTREGUE|DESCARTE)")/, "status: novoStatus / literal final em objeto"],
  [/\b(patch|corpo|prop|patchItens)\.status\s*=/, "atribuição patch.status ="],
  [/\.\.\.\(novoStatus \? \{ status/, "spread condicional de status"],
  [/from\("itens"\)\s*\.update\(\{[^}]*\bstatus\b/s, "update inline com status"],
];
const PERMITIDO = [/atualizado = fresco \|\| \{ \.\.\.data, status: novoStatus \}/]; // fallback de estado local (não grava no banco)
for (const [rotulo, re] of PADROES.map(([r, t]) => [t, r])) {
  const achados = [];
  for (const [p, txt] of src) {
    for (const linha of txt.split("\n")) {
      if (re.test(linha) && !PERMITIDO.some((x) => x.test(linha))) achados.push(`${p}: ${linha.trim().slice(0, 100)}`);
    }
    if (re.flags.includes("s") && re.test(txt)) achados.push(`${p}: (multilinha)`);
  }
  ok(achados.length === 0, `sem "${rotulo}"${achados.length ? " — " + achados.join(" | ") : ""}`);
}

console.log("os pontos de transição usam as RPCs");
const lib = Object.fromEntries(src);
ok(/rpc\("mover_etapa"/.test(lib["src/lib/conferencia.js"]), "moverEtapa → RPC mover_etapa");
ok(/rpc\("venda_devolver_item"/.test(lib["src/lib/devolucao.js"]) && /rpc\("venda_devolver_sacola"/.test(lib["src/lib/devolucao.js"]), "devolverItem/devolverSacola → RPCs venda_devolver_*");
ok(!/reabrir_estoque|reabrirEstoque/.test(Object.values(lib).join("\n").replace(/\/\/.*$/gm, "")), "o app não chama mais reabrir_estoque (porta fechada)");
ok(/rpc\("marcar_entregue"/.test(lib["src/lib/vendas.js"]), "marcarEntregue → RPC marcar_entregue");
ok(/rpc\("baixar_venda"/.test(lib["src/lib/vendas.js"]), "registrarVenda → RPC baixar_venda");
ok(/registrarVenda\(it\.sku/.test(lib["src/screens/ItemDetail.jsx"]), "ficha vende por registrarVenda");
ok(/moverEtapa\(it\.sku, destino/.test(lib["src/screens/ConferenciaScreen.jsx"]) || /moverEtapa\(/.test(lib["src/screens/ConferenciaScreen.jsx"]), "mover em massa usa moverEtapa");
ok(/moverEtapa\(it\.sku, patch\.status/.test(lib["src/screens/PlanilhaScreen.jsx"]), "planilha muda status por moverEtapa");
ok(/foraDoEstoque\(item\.status\)/.test(lib["src/lib/conferencia.js"]), "desmembrar não copia status final");

// #196: orcamentos só por RPC (a revogação da escrita direta no banco vem em PR separado, depois do front novo no ar)
console.log("orçamentos e sacolas só por RPC");
const escritaOrc = src.flatMap(([p, txt]) =>
  /from\("orcamentos"\)(\s|\n)*\.(insert|update|delete|upsert)\(/.test(txt) ? [p] : []);
ok(escritaOrc.length === 0, `nenhuma escrita direta em orcamentos${escritaOrc.length ? " — " + escritaOrc.join(", ") : ""}`);
ok(/rpc\("sacola_separar"/.test(lib["src/lib/sacolas.js"]), "separar → RPC sacola_separar");
ok(/rpc\("orcamento_criar"/.test(lib["src/lib/orcamentos.js"]) && /rpc\("orcamento_transicao"/.test(lib["src/lib/orcamentos.js"]), "criar/mudar etapa → RPCs orcamento_criar / orcamento_transicao");

// #196: colunas de venda e custo de itens só por RPC (item_venda_detalhes / item_custo_definir)
console.log("colunas de venda e custo de itens só por RPC");
const PROTEGIDAS = /\b(valor_vendido|taxa_venda|frete_pago|pedido_ref|valor_vendido_eur|cotacao_eur_brl|cotacao_eur_em|custo_direto)\s*:/;
const patchFicha = lib["src/screens/ItemDetail.jsx"].match(/const patch = \{([\s\S]*?)\n {4}\};/);
ok(patchFicha && !PROTEGIDAS.test(patchFicha[1]), "ficha: o patch direto de itens não leva colunas de venda nem custo");
ok(/salvarDetalhesVenda\(it\.sku, venda\)/.test(lib["src/screens/ItemDetail.jsx"]), "ficha grava a venda por salvarDetalhesVenda");
ok(/CAMPOS_VENDA\.includes\(campo\)/.test(lib["src/screens/PlanilhaScreen.jsx"]), "planilha desvia colunas de venda para a RPC");
const inlineItens = src.flatMap(([p, txt]) => [...txt.matchAll(/from\("itens"\)\s*\.(update|insert)\(\{([^}]*)\}/g)]
  .filter((m) => PROTEGIDAS.test(m[2])).map(() => p));
ok(inlineItens.length === 0, `nenhum update/insert inline de itens com coluna protegida${inlineItens.length ? " — " + inlineItens.join(", ") : ""}`);
ok(/rpc\("item_venda_detalhes"/.test(lib["src/lib/vendas.js"]) && /rpc\("item_custo_definir"/.test(lib["src/lib/custeio.js"]), "RPCs item_venda_detalhes / item_custo_definir em uso");
console.log(`\n${n} asserções OK`);
