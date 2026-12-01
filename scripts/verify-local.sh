#!/usr/bin/env bash
# Gate local — a mesma bateria que o CI rodaria, contra containers locais.
# Nenhum passo fala com Supabase/Vercel remoto.
#
#   npm run verify:local        # níveis 1-3 (estático, unit, build, migrations do zero)
#   npm run verify:local:fast   # níveis 1-2 + build, sem Docker (é o que o pre-push roda)
#   npm run verify:local:down   # derruba a stack local (preserva o volume)
#
# Um passo que quebra NÃO impede os seguintes: o valor está em saber quais
# dimensões quebraram. Sai != 0 se qualquer passo falhou.

set -uo pipefail
cd "$(dirname "$0")/.."

PROJECT=nogaria-outlet
FAST=false
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=true ;;
  esac
done

FAILED=()
SKIPPED=()

# A stack Supabase local é uma por projeto: duas rodadas simultâneas fazem o
# `db reset` de uma apagar o banco da outra. `mkdir` é atômico.
LOCK_DIR="${TMPDIR:-/tmp}/${PROJECT}-gate.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  OWNER=$(cat "$LOCK_DIR/pid" 2>/dev/null || echo '?')
  if [[ "$OWNER" != '?' ]] && kill -0 "$OWNER" 2>/dev/null; then
    printf '\033[31m✗ outro gate já está rodando (pid %s)\033[0m\n' "$OWNER"
    exit 1
  fi
  rm -rf "$LOCK_DIR" && mkdir "$LOCK_DIR"
fi
echo $$ > "$LOCK_DIR/pid"

# Um trap só: um segundo `trap … EXIT` substituiria este e o lock ficaria órfão.
# Quem sobe, derruba: a stack que ESTE run subiu é parada no fim (`supabase stop`
# preserva o volume de dados). A que já estava de pé — outra sessão, dev em
# andamento — não é tocada. GATE_KEEP_STACK=1 mantém de pé entre rodadas seguidas.
STACK_STARTED_BY_GATE=false
cleanup() {
  if $STACK_STARTED_BY_GATE && [[ "${GATE_KEEP_STACK:-0}" != 1 ]]; then
    printf '\n\033[1m▸ Supabase local (stop — subida por este gate)\033[0m\n'
    supabase stop >/dev/null 2>&1 || true
  fi
  rm -rf "$LOCK_DIR"
}
trap cleanup EXIT

run() {
  local name="$1"; shift
  printf '\n\033[1m▸ %s\033[0m\n' "$name"
  if "$@"; then
    printf '\033[32m✓ %s\033[0m\n' "$name"
  else
    printf '\033[31m✗ %s\033[0m\n' "$name"
    FAILED+=("$name")
  fi
}

skip() {
  printf '\n\033[33m⊘ %s (pulado: %s)\033[0m\n' "$1" "$2"
  SKIPPED+=("$1")
}

# ── Nível 1-2: estático e unitário (sem Docker) ──────────────────────────────
run 'Lint' npm run lint
run 'Unit' npm test

# ── Build: o que a Vercel faria, de graça, aqui ──────────────────────────────
run 'Build' npm run build

# ── Nível 3: migrations do zero no Supabase local ────────────────────────────
if $FAST; then
  skip 'Migrations do zero' '--fast'
elif ! docker info >/dev/null 2>&1; then
  skip 'Migrations do zero' 'Docker indisponível — suba o Docker Desktop'
else
  if ! supabase status >/dev/null 2>&1; then
    STACK_STARTED_BY_GATE=true
    run 'Supabase local (start)' supabase start
  fi
  if supabase status >/dev/null 2>&1; then
    # drop + replay das migrations em banco vazio: o único teste de que elas
    # são ordenáveis e aplicam do zero. Apaga o dado local — é o propósito.
    run 'Migrations do zero (db reset)' supabase db reset
  else
    printf '\033[31m✗ Supabase local não subiu\033[0m\n'
    FAILED+=('Supabase local')
  fi
fi


# ── Resumo ───────────────────────────────────────────────────────────────────
printf '\n\033[1m── %s ──\033[0m\n' "$PROJECT"
((${#SKIPPED[@]})) && printf '\033[33mpulados: %s\033[0m\n' "${SKIPPED[*]}"
if ((${#FAILED[@]})); then
  printf '\033[31m✗ falhou: %s\033[0m\n' "${FAILED[*]}"
  printf 'Não suba. Corrija e rode de novo.\n'
  exit 1
fi
printf '\033[32m✓ gate verde — pode subir\033[0m\n'
