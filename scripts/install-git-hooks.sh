#!/usr/bin/env bash
# Instala os hooks versionados em scripts/git-hooks/ no .git/hooks deste clone.
# Copia arquivo a arquivo em vez de trocar core.hooksPath: os hooks locais do
# graphify (post-commit, post-checkout) moram em .git/hooks e continuam valendo.
#
# Roda no `npm install` (script `prepare`). Fora de um repositório git (tarball,
# build da Vercel) não faz nada.
set -euo pipefail

cd "$(dirname "$0")/.."

hooks_dir=$(git rev-parse --git-path hooks 2>/dev/null) || exit 0
mkdir -p "$hooks_dir"

for src in scripts/git-hooks/*; do
  dest="$hooks_dir/$(basename "$src")"
  if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
    continue
  fi
  cp "$src" "$dest"
  chmod +x "$dest"
  echo "hook instalado: $(basename "$src")"
done
