#!/usr/bin/env bash
# Agente da UBS (Linux) - informa o IP PÚBLICO da unidade à máquina principal (proxy).
# Roda a cada minuto (systemd timer):
#   1) pergunta à proxy qual é o IP público desta rede (/__ar/ip; sem sites de terceiros);
#   2) se o IP MUDOU, envia o sinal NA HORA; se não mudou, só a cada INTERVALO (5 min)
#      para manter a unidade ativa (sem sinal por 30 min, o servidor tira o IP da lista).
# O sinal é assinado (HMAC-SHA256) com o token da unidade. Requer: bash, curl, openssl.
# Configuração: /etc/nginx-acesso-restrito-agente/agente.conf (SERVIDOR, UNIDADE, TOKEN).
set -uo pipefail
# --agora: verificação de EMERGÊNCIA (depois de queda de energia/reinício): confere a
# comunicação, vê se o IP mudou e envia na hora, mostrando o resultado.
AGORA=0; [ "${1:-}" = --agora ] && AGORA=1
CONF="${AGENTE_CONF:-/etc/nginx-acesso-restrito-agente/agente.conf}"
DADOS="${AGENTE_DADOS:-/var/lib/nginx-acesso-restrito-agente}"; LOG="${AGENTE_LOG:-/var/log/nginx-acesso-restrito-agente.log}"
[ -r "$CONF" ] || { echo "Configuração não encontrada: $CONF"; exit 1; }
SERVIDOR=""; UNIDADE=""; TOKEN=""; INTERVALO=300; INSEGURO=0; INTERFACE=""
. "$CONF"
mkdir -p "$DADOS"; ULTIMO_IP=""; ULTIMO_ENVIO=0
[ -f "$DADOS/estado" ] && . "$DADOS/estado"
log() { printf '%s  %s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$*" >> "$LOG"; [ -t 1 ] && echo "$*"; return 0; }
[[ "$SERVIDOR" =~ ^https://[A-Za-z0-9.:-]+$ ]] || { log "SERVIDOR precisa ser https://dominio (está: $SERVIDOR)"; exit 1; }
[[ "$TOKEN" =~ ^[0-9a-f]{64}$ ]] || { log "TOKEN inválido em $CONF"; exit 1; }
# -q: ignora o .curlrc de quem roda o agente (pelo sudo, o HOME pode ser o do usuário,
# e um .curlrc dele poderia desviar ou registrar o envio). Opções só pelo agente.conf.
k=(-q); [ "$INSEGURO" = 1 ] && k+=(-k)   # "${k[@]}" SEMPRE primeiro: o curl só respeita -q como 1º argumento
[ -n "$INTERFACE" ] && k+=(--interface "$INTERFACE")   # só para testes (simula outra rede)

ip="$(curl "${k[@]}" -fsS -m 15 "$SERVIDOR/__ar/ip" 2>/dev/null | tr -d '\r\n ')"
if ! [[ "$ip" =~ ^[0-9a-fA-F:.]{3,45}$ ]]; then log "sem resposta do servidor ($SERVIDOR); tento de novo no próximo minuto"; [ "$AGORA" = 1 ] && echo "FALHA: sem comunicação com $SERVIDOR (internet, DNS ou firewall)"; exit "$AGORA"; fi
if [ "$AGORA" = 1 ]; then
  echo "Comunicação com o servidor: OK"
  if [ "$ip" != "$ULTIMO_IP" ]; then echo "IP público ${ULTIMO_IP:+MUDOU: $ULTIMO_IP -> }$ip. Enviando agora..."; else echo "IP público sem mudança: $ip. Confirmando com o servidor..."; fi
fi
agora="$(date +%s)"
if [ "$ip" = "$ULTIMO_IP" ] && [ $((agora - ULTIMO_ENVIO)) -lt "$INTERVALO" ] && [ "$AGORA" = 0 ]; then exit 0; fi   # nada a fazer

# Identidade da máquina (mesmo critério do relatorios-node): hash(serial da placa-mãe,
# quando confiável + machine-id), calculada UMA vez e guardada; a cada execução o
# machine-id é conferido (pasta copiada para outro computador não envia). Sem MAC.
mid="$(cat /etc/machine-id 2>/dev/null)"; [ -n "$mid" ] || mid="$(cat "$DADOS/sem-machine-id" 2>/dev/null)"
[ -n "$mid" ] || { mid="$(openssl rand -hex 16)"; printf '%s' "$mid" > "$DADOS/sem-machine-id"; }
hmid="$(printf 'guid:%s' "$mid" | openssl dgst -sha256 -r | cut -c1-64)"
if [ -s "$DADOS/maquina" ]; then
  . "$DADOS/maquina"
  if [ "$MAQ_GUID" != "$hmid" ]; then log "IDENTIDADE NÃO CONFERE: agente copiado de outro computador (machine-id diferente); reinstale nesta máquina"; exit 1; fi
else
  serial="$(cat /sys/class/dmi/id/board_serial 2>/dev/null | tr -d '\n')"
  if [ "${#serial}" -ge 4 ] && ! printf '%s' "$serial" | grep -qiE '^(none|default string|n/a|na|to be filled( by o\.?e\.?m\.?)?|not specified|not applicable|unknown|invalid|x+|(system|base ?board|board)( serial( number)?)?|serial ?number|0123456789|123456789|1234567890|12345678|oem|default|not available|empty|null|[0 .-]+)$'; then
    base="placa:$serial|guid:$mid"; MAQ_PLACA="***${serial: -3}"
  else base="guid:$mid"; MAQ_PLACA="sem serial confiavel"; fi
  MAQ_ID="$(printf 'nginx-acesso-restrito:%s' "$base" | openssl dgst -sha256 -r | cut -c1-32)"; MAQ_GUID="$hmid"
  printf 'MAQ_ID=%q\nMAQ_GUID=%q\nMAQ_PLACA=%q\n' "$MAQ_ID" "$MAQ_GUID" "$MAQ_PLACA" > "$DADOS/maquina"; chmod 600 "$DADOS/maquina"
fi
nome="$(hostname | tr -cd 'A-Za-z0-9_.-' | cut -c1-40)"; placa="$(printf '%s' "$MAQ_PLACA" | tr -cd 'A-Za-z0-9 *')"
nonce="$(openssl rand -hex 16)"
corpo="$(printf '{"unidade":"%s","ip":"%s","nonce":"%s","maquina":"%s","nome":"%s","placa":"%s"}' "$UNIDADE" "$ip" "$nonce" "$MAQ_ID" "$nome" "$placa")"
hash="$(printf '%s' "$corpo" | openssl dgst -sha256 -r | cut -d' ' -f1)"
# HMAC-SHA256 montado aqui (RFC 2104): o token NUNCA vai para a linha de comando de
# um programa (seria visível em "ps" para qualquer usuário). printf é interno do bash.
pad() { local i b s=""; for ((i = 0; i < 64; i++)); do b=0; [ $i -lt 32 ] && b=$((16#${TOKEN:i*2:2})); s+="$(printf '\\x%02x' $((b ^ $1)))"; done; printf '%s' "$s"; }
msg="$(printf 'POST\n/__ar/sinal\n%s\n%s\n%s' "$hash" "$agora" "$UNIDADE")"
ipad="$(pad 0x36)"; opad="$(pad 0x5c)"
# shellcheck disable=SC2059   # os formatos são só \xHH gerados acima
sig="$({ printf "$opad"; { printf "$ipad"; printf '%s' "$msg"; } | openssl dgst -sha256 -binary; } | openssl dgst -sha256 -r | cut -d' ' -f1)"
unset ipad opad
# cabeçalhos e corpo vão pela entrada padrão (-K -), fora da linha de comando
resp="$(printf 'header = "Content-Type: application/json"\nheader = "X-AR-Unidade: %s"\nheader = "X-AR-Ts: %s"\nheader = "X-AR-Assinatura: %s"\ndata-binary = "%s"\n' \
  "$UNIDADE" "$agora" "$sig" "${corpo//\"/\\\"}" | curl "${k[@]}" -fsS -m 15 -K - -X POST "$SERVIDOR/__ar/sinal" 2>/dev/null)"
if ! [[ "$resp" =~ \"ok\":[[:space:]]*true ]]; then log "sinal NÃO aceito pelo servidor (token revogado/errado, outra máquina vinculada ou relógio fora de hora?)"; [ "$AGORA" = 1 ] && echo "FALHA: o servidor recusou o sinal (token, máquina vinculada ou relógio)"; exit 1; fi
[ "$AGORA" = 1 ] && echo "Servidor ATUALIZADO e confirmou: esta unidade está liberada."
[ "$ip" != "$ULTIMO_IP" ] && log "IP público ${ULTIMO_IP:+mudou de $ULTIMO_IP para }$ip: servidor atualizado"
printf 'ULTIMO_IP=%q\nULTIMO_ENVIO=%q\n' "$ip" "$agora" > "$DADOS/estado"
exit 0
