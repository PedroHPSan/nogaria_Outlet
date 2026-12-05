// Gestores de venda (tabela gestores_venda, hoje Bárbara e Valentina): só eles trocam o preço de venda depois do
// cadastro inicial e cancelam separação. A trava de verdade é no banco (triggers da migration 20261116100000);
// aqui é só para esconder/travar os controles na tela.
import { useEffect, useState } from "react";
import { supabase } from "./supabase";

let cache = null; // Promise<boolean> por sessão de página

export function podeGerirVenda() {
  if (!cache) {
    cache = supabase.rpc("pode_gerir_venda").then(({ data, error }) => (error ? false : data === true));
  }
  return cache;
}

export const limparPermissoes = () => { cache = null; cacheEstorno = null; };

export function usePodeGerirVenda() {
  const [pode, setPode] = useState(false);
  useEffect(() => {
    let vivo = true;
    podeGerirVenda().then((v) => { if (vivo) setPode(v); });
    return () => { vivo = false; };
  }, []);
  return pode;
}

export const MSG_SO_GESTOR_PRECO = "Só Bárbara e Valentina podem alterar o preço de venda depois do cadastro.";
export const MSG_SO_GESTOR_CADASTRO = "Só Bárbara, Valentina e Pedro podem alterar este cadastro.";
export const MSG_SO_GESTOR_VENDA = "Só Bárbara, Valentina e Pedro alteram o valor de uma venda já registrada.";
export const MSG_SO_GESTOR_SEPARACAO = "Só Bárbara e Valentina podem cancelar a separação do item.";

// Estorno de venda (devolução): só quem tem gestores_venda.pode_estornar (hoje só a Bárbara; a Valentina NÃO).
// A trava de verdade é no banco (RPCs venda_devolver_*, migration 20261205100000); aqui só esconde o botão.
let cacheEstorno = null;
export function podeEstornarVenda() {
  if (!cacheEstorno) {
    cacheEstorno = supabase.rpc("pode_estornar_venda").then(({ data, error }) => (error ? false : data === true));
  }
  return cacheEstorno;
}
export function usePodeEstornarVenda() {
  const [pode, setPode] = useState(false);
  useEffect(() => {
    let vivo = true;
    podeEstornarVenda().then((v) => { if (vivo) setPode(v); });
    return () => { vivo = false; };
  }, []);
  return pode;
}
export const MSG_SO_BARBARA_ESTORNO = "Só a Bárbara pode estornar uma venda.";
