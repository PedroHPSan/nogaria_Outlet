import assert from "node:assert/strict";
import { campoVendaTravado, euroTravado } from "../src/lib/vendaTrava.js";

const vendido = { status: "VENDIDO", valor_vendido: 100, taxa_venda: 0, frete_pago: null, valor_vendido_eur: null };
assert.equal(campoVendaTravado(vendido, "valor_vendido", false), true, "operador não muda valor gravado");
assert.equal(campoVendaTravado(vendido, "valor_vendido", true), false, "gestor muda");
assert.equal(campoVendaTravado(vendido, "taxa_venda", false), false, "zero conta como vazio");
assert.equal(campoVendaTravado(vendido, "frete_pago", false), false, "primeira gravação é livre");
assert.equal(campoVendaTravado({ ...vendido, status: "ENTREGUE" }, "valor_vendido", false), true);
assert.equal(campoVendaTravado({ ...vendido, status: "PRONTO" }, "valor_vendido", false), false, "antes da venda é livre");
assert.equal(euroTravado(vendido, false), true, "euro recalcularia o valor gravado");
assert.equal(euroTravado({ status: "VENDIDO" }, false), false);
console.log("OK: trava do valor de venda");
