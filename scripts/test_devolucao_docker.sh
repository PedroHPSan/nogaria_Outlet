#!/usr/bin/env bash
# Teste em Docker da migration de estorno de venda (Postgres descartável). NÃO toca banco real. Porta 55698.
# Uso: bash scripts/test_devolucao_docker.sh
# Sem Docker, use um Postgres local: DEV_PSQL="psql -h ... -d ..." bash scripts/test_devolucao_docker.sh (pula o container).
set -uo pipefail
cd "$(dirname "$0")/.."
NAME=nogaria_outlet_devolucao_pg; PORT=55698; IMG=public.ecr.aws/supabase/postgres:17.6.1.104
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
for M in 20261102120000_omnichannel_base 20261102130000_omnichannel_rpcs 20261102200000_guarda_status \
         20261116100000_gestores_venda 20261116110000_gestores_venda_reforco 20261116120000_gestores_venda_reforco2 \
         20261116130000_gestores_venda_null_safe 20261124120000_pagamentos_sacola 20261124130000_pagamentos_endurecimento; do
  $PSQL < supabase/migrations/$M.sql || { echo "FALHA: pré-requisito $M"; exit 1; }
done
$PSQL < scripts/sql/devolucao_stubs.sql || { echo "FALHA: stubs"; exit 1; }
MIG=supabase/migrations/20261205100000_devolucao_venda.sql
$PSQL < $MIG || { echo "FALHA ao aplicar a migration"; exit 1; }
$PSQL < $MIG || { echo "FALHA: migration não é idempotente (2ª aplicação)"; exit 1; }
OUT=$($PSQL -A -t -F' | ' < scripts/sql/test_devolucao_venda.sql 2>&1)
echo "$OUT"
echo "$OUT" | grep -qE "^FAIL|ERROR" && { echo "HÁ FALHAS"; exit 1; }
echo "$OUT" | grep -q "^PASS" || { echo "nenhum PASS (teste não executou)"; exit 1; }
MIG2=supabase/migrations/20261205120000_devolucao_item_sacola.sql
$PSQL < $MIG2 || { echo "FALHA ao aplicar $MIG2"; exit 1; }
$PSQL < $MIG2 || { echo "FALHA: $MIG2 não é idempotente (2ª aplicação)"; exit 1; }
OUT2=$($PSQL -A -t -F' | ' < scripts/sql/test_devolucao_item_sacola.sql 2>&1)
echo "$OUT2"
echo "$OUT2" | grep -qE "^FAIL|ERROR" && { echo "HÁ FALHAS (devolução parcial)"; exit 1; }
echo "$OUT2" | grep -q "^PASS" || { echo "nenhum PASS na devolução parcial (teste não executou)"; exit 1; }
echo "OK: migrations de devolução de venda (completa e parcial) validadas"
