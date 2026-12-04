#!/usr/bin/env bash
# esus-preparar - deixa o e-SUS PEC pronto para ficar atrás da proxy, COM BACKUP
# e REVERSÃO ("como se nada tivesse acontecido").
#
# O que pode mudar no e-SUS (só o que for preciso):
#   - desliga o SSL próprio (certmgr): apaga ssl.properties e container.p12, como o
#     "certmgr.jar --disable" oficial; a proxy passa a cuidar do HTTPS;
#   - se o e-SUS estiver nas portas 80/443 (que passam a ser da proxy), muda para 8080;
#   - opcional (ESUS_ESCUTAR_LOCAL=1): e-SUS escuta só em 127.0.0.1.
# Antes de mudar, guarda application.properties e a pasta certmgr/config inteira
# (certificado e chaves). O backup da PRIMEIRA vez é o "original" e nunca é apagado.
#
# Uso (root):
#   esus-preparar.sh verificar            mostra o estado e o que mudaria (não muda nada)
#   esus-preparar.sh aplicar              faz backup, ajusta, reinicia e espera o PEC subir;
#                                         se o PEC não subir, volta sozinho
#   esus-preparar.sh reverter [original|<backup>]
#                                         devolve os arquivos e reinicia (padrão: original,
#                                         o estado de antes da primeira preparação)
#   esus-preparar.sh listar               lista os backups do e-SUS
#   esus-preparar.sh detectar [--backup]  só lê (CHAVE=valor, para o painel); com --backup guarda
#                                         a configuração. NUNCA muda o e-SUS
# Variáveis: ESUS_DIR (/opt/e-SUS/webserver), ESUS_SERVICO (e-SUS-PEC),
#   ESUS_ESCUTAR_LOCAL (0), ESPERA_ESUS (600 segundos), AR_BACKUPS (/var/backups/acesso-restrito)
# Saída: 0 = ok; 1 = falhou (e foi revertido); 3 = e-SUS não encontrado neste servidor.
set -uo pipefail
AR_BACKUPS="${AR_BACKUPS:-/var/backups/acesso-restrito}"
B="$AR_BACKUPS/esus"
W="${ESUS_DIR:-/opt/e-SUS/webserver}"
SVC="${ESUS_SERVICO:-e-SUS-PEC}"
AP="$W/config/application.properties"; CM="$W/certmgr/config"; SSLP="$CM/ssl.properties"
ESPERA="${ESPERA_ESUS:-600}"

[ "$(id -u)" = 0 ] || { echo "Execute como root."; exit 1; }
prop() { [ -f "$1" ] && sed -nE "s/^[[:space:]]*$2[[:space:]]*[=:][[:space:]]*([^[:space:]#]+).*/\1/p" "$1" | tail -1; return 0; }
setprop() { # arquivo chave valor
  if grep -qE "^[[:space:]]*$2[[:space:]]*[=:]" "$1"; then sed -i -E "s|^[[:space:]]*$2[[:space:]]*[=:].*|$2=$3|" "$1"
  else printf '\n%s=%s\n' "$2" "$3" >> "$1"; fi
}
info() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; }

estado() { # define SSL, PORTA, END, PORTA_APP
  SSL=nao; [ -f "$SSLP" ] && SSL=sim
  PORTA_APP="$(prop "$AP" 'server\.port')"
  if [ "$SSL" = sim ]; then PORTA="$(prop "$SSLP" 'server\.port')"; PORTA="${PORTA:-${PORTA_APP:-8080}}"
  else PORTA="${PORTA_APP:-8080}"; fi
  END="$(prop "$AP" 'server\.address')"; END="${END:-0.0.0.0}"
}
espera() { # ssl porta: espera o PEC responder
  local proto=http t=0 c; [ "$1" = sim ] && proto=https
  echo "Aguardando o e-SUS responder em $proto://127.0.0.1:$2 (até ${ESPERA}s; o PEC demora a subir)..."
  while [ "$t" -lt "$ESPERA" ]; do
    c="$(curl -sk -m 5 -o /dev/null -w '%{http_code}' "$proto://127.0.0.1:$2/" 2>/dev/null)"
    [ -n "$c" ] && [ "$c" != 000 ] && { echo "e-SUS respondendo (HTTP $c) após ${t}s."; return 0; }
    sleep 5; t=$((t+5))
  done
  echo "ERRO: o e-SUS não respondeu em ${ESPERA}s." >&2; return 1
}
backup() { # motivo -> imprime a pasta
  local d; d="$B/$(date +%Y%m%d-%H%M%S)-$1"; mkdir -p "$d"; chmod 700 "$B"
  [ -f "$AP" ] && cp -a "$AP" "$d/application.properties"
  [ -d "$CM" ] && cp -a "$CM" "$d/certmgr-config"
  estado
  printf 'data=%s\nmotivo=%s\nssl=%s\nporta=%s\nendereco=%s\ncertmgr_config=%s\n' \
    "$(date '+%d/%m/%Y %H:%M:%S')" "$1" "$SSL" "$PORTA" "$END" "$([ -d "$CM" ] && echo sim || echo nao)" > "$d/info.txt"
  # o primeiro backup de todos é o estado ORIGINAL (nunca apagado)
  [ -d "$B/original" ] || cp -a "$d" "$B/original"
  echo "$d"
}
restaurar() { # pasta
  local d="$1"
  [ -f "$d/application.properties" ] && cp -a "$d/application.properties" "$AP"
  rm -rf "$CM"; [ -d "$d/certmgr-config" ] && cp -a "$d/certmgr-config" "$CM"
  systemctl restart "$SVC"
  espera "$(info "$d/info.txt" ssl)" "$(info "$d/info.txt" porta)"
}

cmd_verificar() {
  [ -d "$W" ] || { echo "e-SUS não encontrado em $W (ajuste ESUS_DIR)."; exit 3; }
  estado
  echo "e-SUS em $W (serviço $SVC: $(systemctl is-active "$SVC" 2>/dev/null))"
  echo "  SSL próprio (certmgr): $SSL$([ "$SSL" = sim ] && echo "  (domínio $(prop "$SSLP" 'certmgr\.domain'))")"
  echo "  porta: $PORTA   endereço: $END"
  local nova="${PORTA_APP:-8080}"; case "$nova" in 80|443) nova=8080;; esac
  echo "O que \"aplicar\" faria:"
  [ "$SSL" = sim ] && echo "  - desligar o SSL próprio (a proxy cuida do HTTPS); o certificado fica no backup"
  [ "$PORTA" != "$nova" ] && echo "  - porta $PORTA -> $nova"
  [ "${ESUS_ESCUTAR_LOCAL:-0}" = 1 ] && [ "$END" != 127.0.0.1 ] && echo "  - escutar só em 127.0.0.1"
  if [ "$SSL" = nao ] && [ "$PORTA" = "$nova" ] && { [ "${ESUS_ESCUTAR_LOCAL:-0}" != 1 ] || [ "$END" = 127.0.0.1 ]; }; then
    echo "  - nada: o e-SUS já está pronto"; fi
  echo "Use na proxy: ESUS_UPSTREAM=http://127.0.0.1:$nova"
}
cmd_aplicar() {
  [ -d "$W" ] || { echo "e-SUS não encontrado em $W: nada a preparar."; exit 3; }
  estado
  local nova="${PORTA_APP:-8080}" muda=0; case "$nova" in 80|443) nova=8080;; esac
  [ "$SSL" = sim ] && muda=1; [ "$PORTA" != "$nova" ] && muda=1
  [ "${ESUS_ESCUTAR_LOCAL:-0}" = 1 ] && [ "$END" != 127.0.0.1 ] && muda=1
  if [ "$muda" = 0 ]; then echo "e-SUS já está pronto (HTTP na porta $PORTA): nada alterado."; exit 0; fi
  local d; d="$(backup antes-de-preparar)"
  echo "Backup do e-SUS em $d"
  if [ "$SSL" = sim ]; then rm -f "$SSLP" "$CM/container.p12"; echo "SSL próprio desligado (certmgr)."; fi
  if [ "${PORTA_APP:-8080}" != "$nova" ]; then setprop "$AP" 'server.port' "$nova"; echo "Porta do e-SUS: $nova."; fi
  if [ "${ESUS_ESCUTAR_LOCAL:-0}" = 1 ] && [ "$END" != 127.0.0.1 ]; then setprop "$AP" 'server.address' 127.0.0.1; echo "e-SUS escutando só em 127.0.0.1."; fi
  printf 'ESUS_PREPARADO=sim\nULTIMO_BACKUP=%s\n' "$d" > "$B/estado.env"
  systemctl restart "$SVC"
  if espera nao "$nova"; then
    echo "OK: e-SUS pronto para a proxy (ESUS_UPSTREAM=http://127.0.0.1:$nova). Para voltar: esus-preparar.sh reverter"
    exit 0
  fi
  echo "O e-SUS não subiu com a mudança: voltando ao estado anterior..." >&2
  restaurar "$d"; rm -f "$B/estado.env"; exit 1
}
cmd_reverter() {
  local alvo="${1:-original}" d
  d="$B/${alvo%/}"; [ -f "$d/info.txt" ] || { echo "Backup do e-SUS não encontrado: $alvo"; cmd_listar; exit 1; }
  local seg; seg="$(backup antes-de-reverter)"
  echo "Estado atual do e-SUS guardado em $seg"
  echo "Voltando o e-SUS para: $alvo ($(info "$d/info.txt" data); SSL $(info "$d/info.txt" ssl), porta $(info "$d/info.txt" porta))"
  if restaurar "$d"; then
    [ "$alvo" = original ] && rm -f "$B/estado.env"
    echo "OK: e-SUS revertido. Para desfazer: esus-preparar.sh reverter $(basename "$seg")"; exit 0
  fi
  echo "ATENÇÃO: os arquivos foram restaurados, mas o e-SUS não respondeu no tempo. Verifique: systemctl status $SVC" >&2
  echo "(se ele usa a porta 80/443 de novo, a proxy precisa ter sido removida antes: reverter.sh --remover)" >&2
  exit 1
}
cmd_detectar() { # [--backup]: o que o painel mostra (onde está, como roda, o que falta), sem mudar nada
  if [ ! -f "$W/standalone.sh" ] && [ ! -f "$AP" ]; then echo "ESUS_ENCONTRADO=0"; exit 0; fi
  estado
  local nova="${PORTA_APP:-8080}" ult pronto=0; case "$nova" in 80|443) nova=8080;; esac
  [ "${1:-}" = --backup ] && backup deteccao >/dev/null
  ult="$(ls -1d "$B"/2*/ 2>/dev/null | sort | tail -1)"; ult="${ult%/}"
  [ -z "$ult" ] && [ -d "$B/original" ] && ult="$B/original"
  [ "$SSL" = nao ] && [ "$PORTA" != 80 ] && [ "$PORTA" != 443 ] && pronto=1
  local ativo=0 ajustado=0 ssl1=0 dom=""
  systemctl is-active --quiet "$SVC" 2>/dev/null && ativo=1
  [ -f "$B/estado.env" ] && ajustado=1
  [ "$SSL" = sim ] && { ssl1=1; dom="$(prop "$SSLP" 'certmgr\.domain')"; }
  printf '%s\n' "ESUS_ENCONTRADO=1" "ESUS_PASTA=$W" "ESUS_SERVICO=$SVC" "ESUS_EXECUTANDO=$ativo" \
    "ESUS_SSL=$ssl1" "ESUS_DOMINIO=$dom" "ESUS_PORTA=$PORTA" "ESUS_ENDERECO=$END" \
    "ESUS_PORTA_PROXY=$nova" "ESUS_PRONTO=$pronto" "ESUS_AJUSTADO=$ajustado" "ESUS_BACKUP=$ult"
}
cmd_listar() {
  echo "Backups do e-SUS em $B:"
  local d; for d in "$B"/original "$B"/2*/; do d="${d%/}"; [ -f "$d/info.txt" ] || continue
    printf '  %-34s %s  SSL %-3s porta %s\n' "$(basename "$d")" "$(info "$d/info.txt" data)" "$(info "$d/info.txt" ssl)" "$(info "$d/info.txt" porta)"; done
}

case "${1:-verificar}" in
  verificar) cmd_verificar ;;
  aplicar)   cmd_aplicar ;;
  reverter)  cmd_reverter "${2:-original}" ;;
  listar)    cmd_listar ;;
  detectar)  cmd_detectar "${2:-}" ;;
  guardar)   # backup da configuração atual, a pedido (tela Backups do painel); não muda o e-SUS
             [ -f "$AP" ] || { echo "e-SUS não encontrado neste servidor."; exit 3; }
             d="$(backup "$([ "${2:-}" = migracao ] && echo migracao || echo manual)")"; echo "OK: configuração do e-SUS guardada em $d" ;;
  *) echo "Uso: esus-preparar.sh verificar | aplicar | reverter [original|<backup>] | listar | detectar [--backup] | guardar [migracao]"; exit 1 ;;
esac
