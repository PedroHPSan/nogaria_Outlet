#!/usr/bin/env bash
# Teste em Docker da migration de gestão de sacola pelo gestor (Postgres descartável). NÃO toca banco real. Porta 55698.
# Uso: bash scripts/test_sacola_gestao_docker.sh
# Sem Docker, use um Postgres local: DEV_PSQL="psql -h ... -d ..." bash scripts/test_sacola_gestao_docker.sh (pula o container).
set -uo pipefail
cd "$(dirname "$0")/.."
NAME=nogaria_outlet_gestao_pg; PORT=55698; IMG=public.ecr.aws/supabase/postgres:17.6.1.104
if [ -n "${DEV_PSQL:-}" ]; then
  PSQL="$DEV_PSQL -v ON_ERROR_STOP=1 -q"
else
  PSQL="docker exec -i -e PGPASSWORD=postgres $NAME psql -h localhost -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q"
  cleanup() { docker rm -f $NAME >/dev/null 2>&1; }
  trap cleanup EXIT; cleanup
  docker run -d --name $NAME -e POSTGRES_PASSWORD=postgres -p $PORT:5432 $IMG >/dev/null || exit 1
  for i in $(seq 1 60); do docker exec -e PGPASSWORD=postgres $NAME pg_isready -h localhost -U supabase_admin >/dev/null 2>&1 && break; sleep 2; done
  sleep 3
fi
# privilégios padrão do Supabase: toda função nova nasce executável por anon/authenticated/service_role (as migrations revogam o que não vale)
$PSQL -c "alter default privileges for role supabase_admin in schema public grant execute on functions to anon, authenticated, service_role;" || exit 1
$PSQL < scripts/sql/base_minima.sql || exit 1
for M in 20260801130000_orcamentos 20261028120000_sacolas_whatsapp 20260625143345_publicar_amazon; do
  $PSQL < supabase/migrations/$M.sql || { echo "FALHA: pré-requisito $M"; exit 1; }
done
$PSQL -c "create table if not exists public.interesses (id uuid primary key default gen_random_uuid(), codigo text not null unique, status text not null default 'ABERTO', sku text, valido_ate timestamptz not null default now() + interval '1 day', eur numeric(12,2) not null default 0, criado_em timestamptz not null default now());" || exit 1
$PSQL -c "alter table itens add column if not exists taxa_venda numeric, add column if not exists frete_pago numeric;" || exit 1
for M in 20261102120000_omnichannel_base 20261102130000_omnichannel_rpcs STUB 20261102200000_guarda_status \
         20261116100000_gestores_venda 20261116110000_gestores_venda_reforco 20261116120000_gestores_venda_reforco2 \
         20261116130000_gestores_venda_null_safe 20261124120000_pagamentos_sacola 20261124130000_pagamentos_endurecimento; do
  # STUB: reservar_item de produção (n8: assume a separação do bot); canal_ativo sempre ligado
  [ "$M" = STUB ] && { $PSQL -c "create or replace function public.canal_ativo(c text) returns boolean language sql as 'select true'" || exit 1; sed -n 16,51p supabase/migrations/20261102320000_n8_referral_hold_bot.sql | $PSQL || exit 1; continue; }
  $PSQL < supabase/migrations/$M.sql || { echo "FALHA: pré-requisito $M"; exit 1; }
done
$PSQL < scripts/sql/devolucao_stubs.sql || { echo "FALHA: stubs"; exit 1; }
# decisão de campanha no pagamento (20261107180000) antes da devolução, que redefine o registro em campanha_vendas
$PSQL < supabase/migrations/20261107180000_campanha_sacola.sql || { echo "FALHA: pré-requisito campanha_sacola"; exit 1; }
for M in 20261205100000_devolucao_venda 20261205120000_devolucao_item_sacola; do
  $PSQL < supabase/migrations/$M.sql || { echo "FALHA: pré-requisito $M"; exit 1; }
done
MIG=supabase/migrations/20261205140000_sacola_mover_item.sql
$PSQL < $MIG || { echo "FALHA ao aplicar a migration"; exit 1; }
$PSQL < $MIG || { echo "FALHA: migration não é idempotente (2ª aplicação)"; exit 1; }
# o que produção tem por cima: travas de operador/gestor nas tabelas (as RPCs rodam sob elas)
$PSQL -c "create table if not exists public.campanhas (id uuid primary key default gen_random_uuid(), status text, inicio_em timestamptz, fim_em timestamptz); create table if not exists public.campanha_itens (campanha_id uuid, sku text, canal text, preco_cheio numeric, desconto_pct numeric, regra_tipo text); create table if not exists public.campanha_regras (id uuid primary key default gen_random_uuid(), campanha_id uuid, desconto_pct numeric);" || exit 1
$PSQL < supabase/migrations/20261124150000_acesso_operador.sql || { echo "FALHA: pré-requisito acesso_operador"; exit 1; }
$PSQL < scripts/sql/acesso_tabelas_stubs.sql || { echo "FALHA: stubs de acesso"; exit 1; }
$PSQL < supabase/migrations/20261205180000_acesso_tabelas_gestor.sql || { echo "FALHA: pré-requisito acesso_tabelas_gestor"; exit 1; }
MIG2=supabase/migrations/20261206100000_sacola_gestao_itens.sql
$PSQL < $MIG2 || { echo "FALHA ao aplicar a migration de gestão"; exit 1; }
$PSQL < $MIG2 || { echo "FALHA: migration de gestão não é idempotente (2ª aplicação)"; exit 1; }
# regressão: o teste do mover (20261205140000) continua valendo com a nova versão da RPC
OUT=$($PSQL -A -t -F' | ' < scripts/sql/test_sacola_mover_item.sql 2>&1)
$PSQL -c "truncate orcamento_pagamentos, reservas, eventos, orcamentos, itens cascade;" || exit 1
OUT="$OUT
$($PSQL -A -t -F' | ' < scripts/sql/test_sacola_gestao_itens.sql 2>&1)"
# pagamento atômico (#161) sobre a cadeia completa de migrations
MIG3=supabase/migrations/20261206120000_sacola_pagar.sql
$PSQL < $MIG3 || { echo "FALHA ao aplicar o pagamento atômico"; exit 1; }
$PSQL < $MIG3 || { echo "FALHA: pagamento atômico não é idempotente (2ª aplicação)"; exit 1; }
$PSQL -c "truncate orcamento_pagamentos, reservas, eventos, orcamentos, itens cascade;" || exit 1
OUT="$OUT
$($PSQL -A -t -F' | ' < scripts/sql/test_sacola_pagar.sql 2>&1)"
# orçamentos e sacolas só por RPC (#196) sobre a cadeia completa
MIG4=supabase/migrations/20261207100000_orcamentos_rpcs.sql
$PSQL < $MIG4 || { echo "FALHA ao aplicar as RPCs de orçamento"; exit 1; }
$PSQL < $MIG4 || { echo "FALHA: RPCs de orçamento não são idempotentes (2ª aplicação)"; exit 1; }
# cotação do euro no orçamento (20261213100000): só redefine orcamento_criar/orcamento_publico e soma colunas em
# orcamentos; entra logo depois das RPCs de orçamento porque o teste abaixo já cobre a cotação
MIG8=supabase/migrations/20261213100000_orcamentos_cotacao_euro.sql
$PSQL < $MIG8 || { echo "FALHA ao aplicar a cotação do euro"; exit 1; }
$PSQL < $MIG8 || { echo "FALHA: cotação do euro não é idempotente (2ª aplicação)"; exit 1; }
$PSQL -c "truncate orcamento_pagamentos, reservas, eventos, orcamentos, itens cascade;" || exit 1
OUT="$OUT
$($PSQL -A -t -F' | ' < scripts/sql/test_orcamentos_rpcs.sql 2>&1)"
MIG5=supabase/migrations/20261207110000_itens_venda_rpcs.sql
$PSQL < $MIG5 || { echo "FALHA ao aplicar as RPCs de item"; exit 1; }
$PSQL < $MIG5 || { echo "FALHA: RPCs de item não são idempotentes (2ª aplicação)"; exit 1; }
$PSQL -c "truncate orcamento_pagamentos, reservas, eventos, orcamentos, itens cascade;" || exit 1
OUT="$OUT
$($PSQL -A -t -F' | ' < scripts/sql/test_itens_venda_rpcs.sql 2>&1)"
# trilha de eventos (#196)
MIG7=supabase/migrations/20261207130000_trilha_eventos_autoria.sql
$PSQL < $MIG7 || { echo "FALHA ao aplicar a trilha"; exit 1; }
$PSQL < $MIG7 || { echo "FALHA: trilha não é idempotente (2ª aplicação)"; exit 1; }
for T in test_trilha_eventos test_orcamentos_rpcs test_itens_venda_rpcs test_sacola_gestao_itens test_sacola_pagar; do
  $PSQL -c "truncate orcamento_pagamentos, reservas, eventos, orcamentos, itens, lotes, campanhas, campanha_itens cascade;" || exit 1
  OUT="$OUT
$($PSQL -A -t -F' | ' < scripts/sql/$T.sql 2>&1 | sed "s/^PASS | /PASS | [após trilha] /; s/^FAIL | /FAIL | [após trilha] /")"
done
# contrair (#196/#232): revoga a escrita direta; os fluxos por RPC precisam seguir verdes depois dela
MIG8=supabase/migrations/20261207140000_revoga_escrita_direta_vendas.sql
# stub: custo_na_venda vem de 20261108100000_custos_lote_v2 (fora desta cadeia); a revogação precisa da coluna existir
$PSQL -c "alter table public.itens add column if not exists custo_na_venda numeric;" || exit 1
$PSQL < $MIG8 || { echo "FALHA ao aplicar a revogação"; exit 1; }
$PSQL < $MIG8 || { echo "FALHA: revogação não é idempotente (2ª aplicação)"; exit 1; }
for T in test_revoga_escrita_vendas test_trilha_eventos test_orcamentos_rpcs test_itens_venda_rpcs test_sacola_gestao_itens test_sacola_pagar; do
  $PSQL -c "truncate orcamento_pagamentos, reservas, eventos, orcamentos, itens, lotes, campanhas, campanha_itens cascade;" || exit 1
  OUT="$OUT
$($PSQL -A -t -F' | ' < scripts/sql/$T.sql 2>&1 | sed "s/^PASS | /PASS | [após revogar] /; s/^FAIL | /FAIL | [após revogar] /")"
done
echo "$OUT"
echo "$OUT" | grep -qE "^FAIL|ERROR" && { echo "HÁ FALHAS"; exit 1; }
echo "$OUT" | grep -q "^PASS" || { echo "nenhum PASS (teste não executou)"; exit 1; }
echo "OK: gestão de sacola pelo gestor validada"
