#!/usr/bin/env bash
# Gera os pacotes do Linux em releases/ (os mesmos publicados na página Releases):
#   sentinela-lite_v<versão>_Linux.tar.gz          proteção, no servidor do e-SUS
#   sentinela-lite-agente_v<versão>_Linux.tar.gz   agente das UBS
# e um .sha256 para cada um. O conteúdo vem do commit atual (git archive): fins de linha
# LF e permissão de execução saem do repositório, não da cópia local (no Windows o
# core.autocrlf poderia trocar os .sh para CRLF, e o bash não roda script com CRLF).
#   instalador-linux/empacotar.sh [pasta-de-saída]
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
SAIDA="${1:-$RAIZ/releases}"; mkdir -p "$SAIDA"; SAIDA="$(cd "$SAIDA" && pwd)"   # antes do cd: caminho relativo vale de onde foi chamado
cd "$RAIZ"
V="$(head -1 VERSION | tr -d '\r ')"
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION inválida: '$V'"; exit 1; }
git_() { git -c safe.directory="$RAIZ" -c core.autocrlf=false "$@"; }   # safe.directory: rodando com sudo
git_ diff --quiet HEAD -- 2>/dev/null || echo "AVISO: há alterações não commitadas; o pacote usa o commit $(git_ rev-parse --short HEAD)."
srv="sentinela-lite_v${V}_Linux.tar.gz"; ag="sentinela-lite-agente_v${V}_Linux.tar.gz"
git_ archive --format=tar.gz --prefix="sentinela-lite-$V/" -o "$SAIDA/$srv" HEAD
# o agente leva o VERSION (o instalar-agente.sh grava a versão e reconhece atualização);
# --add-virtual-file precisa do git 2.38 ou mais novo
git_ archive --format=tar.gz --prefix="sentinela-lite-agente-$V/" --add-virtual-file="sentinela-lite-agente-$V/VERSION:$V" \
  -o "$SAIDA/$ag" HEAD:agente-ubs agente-ubs.sh instalar-agente.sh
cd "$SAIDA"
for f in "$srv" "$ag"; do sha256sum "$f" > "$f.sha256"; cat "$f.sha256"; done
