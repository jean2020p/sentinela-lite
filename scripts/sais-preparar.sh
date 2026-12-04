#!/usr/bin/env bash
# sais-preparar - deixa o SAIS pronto para ficar atrás da proxy, COM BACKUP e REVERSÃO.
# Só roda quando alguém pede (painel: "Ajustar para mim"); o instalador da proxy só
# DETECTA e guarda o backup, nunca muda o SAIS.
#
# O que pode mudar no SAIS (só o que for preciso), no .env dele:
#   - desliga o HTTPS próprio (SSL_DESATIVADO=true, HTTPS_ENABLED=false): a proxy passa a
#     cuidar do HTTPS e do certificado;
#   - se ele estiver nas portas 80/443 (que passam a ser da proxy), APP_PORT=3000.
# Antes de mudar, guarda o .env e a pasta ssl/. O backup da PRIMEIRA vez é o "original".
#
# Uso (root):
#   sais-preparar.sh detectar [--backup]      só lê (CHAVE=valor, para o painel)
#   sais-preparar.sh aplicar                  backup, ajusta, reinicia e espera responder
#                                             (se não responder, volta sozinho)
#   sais-preparar.sh reverter [original|<backup>]
#   sais-preparar.sh listar
# Variáveis: SAIS_DIR (/opt/sais), SAIS_SERVICO (sais), ESPERA_SAIS (180),
#   AR_BACKUPS (/var/backups/acesso-restrito)
# Saída: 0 = ok; 1 = falhou (e foi revertido); 3 = SAIS não encontrado neste servidor.
set -uo pipefail
AR_BACKUPS="${AR_BACKUPS:-/var/backups/acesso-restrito}"
B="$AR_BACKUPS/sais"
W="${SAIS_DIR:-/opt/sais}"
SVC="${SAIS_SERVICO:-sais}"
ENVF="$W/.env"; SSLD="$W/ssl"
ESPERA="${ESPERA_SAIS:-180}"

[ "$(id -u)" = 0 ] || { echo "Execute como root."; exit 1; }
envval() { [ -f "$ENVF" ] && sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$ENVF" | tail -1 | tr -d "\"'\r"; return 0; }
setenv() { # chave valor
  if grep -qE "^[[:space:]]*$1[[:space:]]*=" "$ENVF"; then sed -i -E "s|^[[:space:]]*$1[[:space:]]*=.*|$1=$2|" "$ENVF"
  else printf '%s=%s\n' "$1" "$2" >> "$ENVF"; fi
}
info() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; }
escuta() { # portas em que o processo do serviço do SAIS escuta de verdade
  local pid; pid="$(systemctl show -p MainPID --value "$SVC" 2>/dev/null)"
  { [ -n "$pid" ] && [ "$pid" != 0 ]; } || return 0
  ss -ltnpH 2>/dev/null | grep -E "pid=${pid}[,)]" | awk '{print $4}' | sed -E 's/.*:([0-9]+)$/\1/' | sort -un | paste -sd, -
}
estado() { # define SSL (sim|nao), PORTA, DOM, ESCUTA, OCUPA
  PORTA="$(envval APP_PORT)"; PORTA="${PORTA:-3000}"
  ESCUTA="$(escuta)"; OCUPA=nao
  case ",$ESCUTA," in *,80,*|*,443,*) OCUPA=sim;; esac
  SSL=nao
  if [ "$(envval SSL_DESATIVADO)" != true ]; then
    [ "$(envval HTTPS_ENABLED)" = true ] && SSL=sim
    [ -f "$SSLD/certificate.pem" ] && [ "$OCUPA" = sim ] && SSL=sim
  fi
  DOM="$(envval SSL_DOMAIN)"
  if [ -z "$DOM" ] && [ -f "$SSLD/certificate.pem" ]; then
    DOM="$(openssl x509 -noout -subject -in "$SSLD/certificate.pem" 2>/dev/null | sed -nE 's/.*CN ?= ?([^,/]+).*/\1/p')"
  fi
}
nova_porta() { case "$PORTA" in 80|443) echo 3000;; *) echo "$PORTA";; esac; }
espera() { # porta
  local t=0 c
  echo "Aguardando o SAIS responder em http://127.0.0.1:$1 (até ${ESPERA}s)..."
  while [ "$t" -lt "$ESPERA" ]; do
    c="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1/" 2>/dev/null)"
    [ -n "$c" ] && [ "$c" != 000 ] && { echo "SAIS respondendo (HTTP $c) após ${t}s."; return 0; }
    sleep 5; t=$((t+5))
  done
  echo "ERRO: o SAIS não respondeu em ${ESPERA}s." >&2; return 1
}
backup() { # motivo -> imprime a pasta (o .env do SAIS tem a senha do banco: só root)
  local d; d="$B/$(date +%Y%m%d-%H%M%S)-$1"; mkdir -p "$d"; chmod 700 "$B"
  [ -f "$ENVF" ] && cp -a "$ENVF" "$d/sais.env"
  [ -d "$SSLD" ] && cp -a "$SSLD" "$d/ssl"
  estado
  printf 'data=%s\nmotivo=%s\nssl=%s\nporta=%s\nsais_dir=%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$1" "$SSL" "$PORTA" "$W" > "$d/info.txt"
  [ -d "$B/original" ] || cp -a "$d" "$B/original"
  echo "$d"
}
restaurar() { # pasta
  [ -f "$1/sais.env" ] && cp -a "$1/sais.env" "$ENVF"
  systemctl restart "$SVC"
  espera "$(info "$1/info.txt" porta)"
}

cmd_detectar() { # [--backup]
  if [ ! -f "$ENVF" ]; then echo "SAIS_ENCONTRADO=0"; exit 0; fi
  estado
  local nova ult pronto=0 ativo=0 ajustado=0
  nova="$(nova_porta)"
  [ "${1:-}" = --backup ] && backup deteccao >/dev/null
  ult="$(ls -1d "$B"/2*/ 2>/dev/null | sort | tail -1)"; ult="${ult%/}"
  [ -z "$ult" ] && [ -d "$B/original" ] && ult="$B/original"
  [ "$SSL" = nao ] && [ "$OCUPA" = nao ] && [ "$PORTA" != 80 ] && [ "$PORTA" != 443 ] && pronto=1
  systemctl is-active --quiet "$SVC" 2>/dev/null && ativo=1
  [ -f "$B/estado.env" ] && ajustado=1
  printf '%s\n' "SAIS_ENCONTRADO=1" "SAIS_PASTA=$W" "SAIS_SERVICO=$SVC" "SAIS_EXECUTANDO=$ativo" \
    "SAIS_SSL=$([ "$SSL" = sim ] && echo 1 || echo 0)" "SAIS_DOMINIO=$DOM" "SAIS_PORTA=$PORTA" "SAIS_ESCUTA=$ESCUTA" \
    "SAIS_PORTA_PROXY=$nova" "SAIS_PRONTO=$pronto" "SAIS_AJUSTADO=$ajustado" "SAIS_BACKUP=$ult"
}
cmd_aplicar() {
  [ -f "$ENVF" ] || { echo "SAIS não encontrado em $W: nada a preparar."; exit 3; }
  estado
  local nova d; nova="$(nova_porta)"
  if [ "$SSL" = nao ] && [ "$PORTA" = "$nova" ] && [ "$OCUPA" = nao ]; then echo "SAIS já está pronto (HTTP na porta $PORTA): nada alterado."; exit 0; fi
  d="$(backup antes-de-preparar)"; echo "Backup do SAIS em $d"
  setenv SSL_DESATIVADO true; setenv HTTPS_ENABLED false; echo "HTTPS próprio do SAIS desligado (a proxy cuida do HTTPS)."
  [ "$PORTA" != "$nova" ] && { setenv APP_PORT "$nova"; echo "Porta do SAIS: $nova."; }
  printf 'SAIS_PREPARADO=sim\nULTIMO_BACKUP=%s\n' "$d" > "$B/estado.env"
  systemctl restart "$SVC"
  if espera "$nova"; then echo "OK: SAIS pronto para a proxy (endereço interno http://127.0.0.1:$nova). Para voltar: sais-preparar.sh reverter"; exit 0; fi
  echo "O SAIS não respondeu com a mudança: voltando ao estado anterior..." >&2
  restaurar "$d"; rm -f "$B/estado.env"; exit 1
}
cmd_reverter() {
  local alvo="${1:-original}" d seg
  d="$B/${alvo%/}"; [ -f "$d/info.txt" ] || { echo "Backup do SAIS não encontrado: $alvo"; exit 1; }
  seg="$(backup antes-de-reverter)"; echo "Estado atual do SAIS guardado em $seg"
  if restaurar "$d"; then
    [ "$alvo" = original ] && rm -f "$B/estado.env"
    echo "OK: SAIS revertido. Para desfazer: sais-preparar.sh reverter $(basename "$seg")"; exit 0
  fi
  echo "ATENÇÃO: o .env foi restaurado, mas o SAIS não respondeu no tempo. Verifique: systemctl status $SVC" >&2; exit 1
}
cmd_listar() {
  echo "Backups do SAIS em $B:"
  local d; for d in "$B"/original "$B"/2*/; do d="${d%/}"; [ -f "$d/info.txt" ] || continue
    printf '  %-34s %s  HTTPS %-3s porta %s\n' "$(basename "$d")" "$(info "$d/info.txt" data)" "$(info "$d/info.txt" ssl)" "$(info "$d/info.txt" porta)"; done
}

case "${1:-detectar}" in
  detectar) cmd_detectar "${2:-}" ;;
  guardar)  # backup da configuração atual, a pedido (tela Backups do painel); não muda o SAIS
            [ -f "$ENVF" ] || { echo "SAIS não encontrado em $W."; exit 3; }
            d="$(backup "$([ "${2:-}" = migracao ] && echo migracao || echo manual)")"; echo "OK: configuração do SAIS guardada em $d" ;;
  aplicar)  cmd_aplicar ;;
  reverter) cmd_reverter "${2:-original}" ;;
  listar)   cmd_listar ;;
  *) echo "Uso: sais-preparar.sh detectar [--backup] | aplicar | reverter [original|<backup>] | listar | guardar [migracao]"; exit 1 ;;
esac
