#!/usr/bin/env bash
# Agente da UBS (Linux) - informa o IP PÚBLICO da unidade à máquina principal (proxy).
# Roda a cada minuto (systemd timer):
#   1) pergunta à proxy qual é o IP público desta rede (/__ar/ip; sem sites de terceiros);
#   2) se o IP MUDOU, envia o sinal NA HORA; se não mudou, só a cada INTERVALO (5 min)
#      para manter a unidade ativa (sem sinal por 30 min, o servidor tira o IP da lista).
# O sinal é assinado (HMAC-SHA256) com o token da unidade. Requer: bash, curl, openssl.
# Configuração: /etc/nginx-acesso-restrito-agente/agente.conf (SERVIDOR, UNIDADE, TOKEN).
set -uo pipefail
# --- hora oficial (igual em verificar-requisitos.sh, acesso-restrito-ferramenta.sh e agente-ubs.sh) ---
# O relógio da máquina pode estar errado; o Sentinela usa a hora oficial da internet (Google,
# Microsoft, Cloudflare e NTP.br, a hora legal do Brasil): mediana das fontes que concordam
# (até 10 s entre si; precisa de 2). Não altera o relógio do sistema. Exibição: Brasília (UTC-3).
hora_oficial() { # [limite] -> "DESVIO FONTES TOTAL" (DESVIO = oficial - este relógio, em s; "-" sem consenso)
  local lim="${1:-4}" u t0 t1 d e v="" med bons=0 soma=0 x n=0
  for u in https://www.google.com https://www.microsoft.com https://www.cloudflare.com https://ntp.br; do
    n=$((n + 1)); t0=$(date +%s)
    d="$(curl -sI -m "$lim" -A Sentinela-Lite "$u" 2>/dev/null | sed -n 's/^[Dd][Aa][Tt][Ee]: *//p' | tr -d '\r' | head -1)"
    t1=$(date +%s)
    [ -n "$d" ] && e=$(date -d "$d" +%s 2>/dev/null) && v="$v $(( e - (t0 + t1) / 2 ))"
  done
  [ -n "$v" ] || { echo "- 0 $n"; return 0; }
  # shellcheck disable=SC2086  # $v: números separados por espaço (um por linha a seguir)
  v="$(printf '%s\n' $v | sort -n)"
  med="$(printf '%s\n' "$v" | sed -n "$(( ( $(printf '%s\n' "$v" | wc -l) + 1 ) / 2 ))p")"
  for x in $v; do
    if [ $(( x - med )) -le 10 ] && [ $(( med - x )) -le 10 ]; then bons=$((bons + 1)); soma=$((soma + x)); fi
  done
  [ "$bons" -ge 2 ] || { echo "- $bons $n"; return 0; }
  echo "$(( soma / bons )) $bons $n"
}
hora_situacao() { # "DESVIO FONTES TOTAL" -> "NIVEL texto" (OK | AVISO)
  local d f t a lado qto; read -r d f t <<<"$1"
  if [ "$d" = - ]; then echo "AVISO não foi possível confirmar a hora oficial pela internet (Google, Microsoft, Cloudflare, NTP.br): sem internet? Enquanto isso vale o relógio desta máquina"; return 0; fi
  a=${d#-}; lado=$([ "$d" -gt 0 ] && echo atrasado || echo adiantado)
  if [ "$a" -ge 3600 ]; then qto="$((a / 3600)) h $(((a % 3600) / 60)) min"; elif [ "$a" -ge 120 ]; then qto="$((a / 60)) min"; else qto="$a s"; fi
  if [ "$a" -le 120 ]; then echo "OK relógio certo: hora oficial de Brasília confirmada por $f de $t fontes (diferença de $qto)"
  else echo "AVISO relógio desta máquina $qto $lado em relação à hora oficial de Brasília ($f de $t fontes): o Sentinela compensa sozinho, mas acerte a hora do sistema (sudo timedatectl set-ntp true)"; fi
}
export TZ='<-03>3'   # datas exibidas no horário de Brasília, qualquer que seja o fuso da máquina
# --- fim da hora oficial ---
# --agora: verificação de EMERGÊNCIA (depois de queda de energia/reinício): confere a
# comunicação, vê se o IP mudou e envia na hora, mostrando o resultado.
AGORA=0; [ "${1:-}" = --agora ] && AGORA=1
# --testar: botão "Testar" (instalador e atalho): confere endereço, porta, certificado,
# relógio e o token (rota /__ar/teste, que NÃO altera nada no servidor). Não envia sinal.
TESTAR=0; [ "${1:-}" = --testar ] && TESTAR=1
CONF="${AGENTE_CONF:-/etc/nginx-acesso-restrito-agente/agente.conf}"
DADOS="${AGENTE_DADOS:-/var/lib/nginx-acesso-restrito-agente}"; LOG="${AGENTE_LOG:-/var/log/nginx-acesso-restrito-agente.log}"
[ -r "$CONF" ] || { echo "Configuração não encontrada: $CONF"; exit 1; }
SERVIDOR=""; UNIDADE=""; TOKEN=""; INTERVALO=300; INSEGURO=0; INTERFACE=""
. "$CONF"
mkdir -p "$DADOS"; ULTIMO_IP=""; ULTIMO_ENVIO=0
[ -f "$DADOS/estado" ] && . "$DADOS/estado"
log() { [ "$TESTAR" = 1 ] && { echo "$*"; return 0; }; printf '%s  %s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$*" >> "$LOG"; [ -t 1 ] && echo "$*"; return 0; }
VERSAO_AG="$(sed -n 's/^VERSAO=//p' "$(dirname "$CONF")/versao.env" 2>/dev/null | head -1)"
[[ "$VERSAO_AG" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || VERSAO_AG=""
[[ "$SERVIDOR" =~ ^https://[A-Za-z0-9.:-]+$ ]] || { log "SERVIDOR precisa ser https://dominio (está: $SERVIDOR)"; exit 1; }
[[ "$TOKEN" =~ ^[0-9a-f]{64}$ ]] || { log "TOKEN inválido em $CONF"; exit 1; }
# -q: ignora o .curlrc de quem roda o agente (pelo sudo, o HOME pode ser o do usuário,
# e um .curlrc dele poderia desviar ou registrar o envio). Opções só pelo agente.conf.
k=(-q); [ "$INSEGURO" = 1 ] && k+=(-k)   # "${k[@]}" SEMPRE primeiro: o curl só respeita -q como 1º argumento
[ -n "$INTERFACE" ] && k+=(--interface "$INTERFACE")   # só para testes (simula outra rede)

# Identidade da máquina (mesmo critério do relatorios-node): hash(serial da placa-mãe,
# quando confiável + machine-id), calculada UMA vez e guardada; a cada execução o
# machine-id é conferido (pasta copiada para outro computador não envia). Sem MAC.
identidade() {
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
}
# Hora do agente: a oficial (internet), guardada por 6 h em $DADOS/hora; se as fontes estiverem
# bloqueadas na rede da UBS, a do servidor Sentinela (cabeçalho Date). O relógio do sistema não muda.
HORA_DESVIO=0; HORA_ORIGEM=relogio
hora_agente() { # [1 = renovar: guardada vale só 10 min]
  local lim=21600 g="" d=0 f t m agora h ds e
  agora=$(date +%s); [ "${1:-0}" = 1 ] && lim=600
  [ -s "$DADOS/hora" ] && g="$(cat "$DADOS/hora")"
  if [ -n "$g" ]; then
    read -r d f t m <<<"$g"
    if [[ "$d$m" =~ ^-?[0-9]+[0-9]+$ ]] && [ $(( agora - m )) -lt "$lim" ] && [ $(( m - agora )) -lt "$lim" ]; then HORA_DESVIO=$d; HORA_ORIGEM=oficial; return 0; fi
  fi
  h="$(hora_oficial 4)"
  if [ "${h%% *}" != - ]; then HORA_DESVIO="${h%% *}"; HORA_ORIGEM=oficial; printf '%s %s\n' "$h" "$agora" > "$DADOS/hora"; return 0; fi
  ds="$(curl "${k[@]}" -sI -m 10 "$SERVIDOR/__ar/ip" 2>/dev/null | sed -n 's/^[Dd][Aa][Tt][Ee]: *//p' | tr -d '\r' | head -1)"
  if [ -n "$ds" ] && e=$(date -d "$ds" +%s 2>/dev/null); then HORA_DESVIO=$(( e - $(date +%s) )); HORA_ORIGEM=servidor; return 0; fi
  if [ -n "$g" ] && [[ "$d" =~ ^-?[0-9]+$ ]]; then HORA_DESVIO=$d; HORA_ORIGEM=oficial; return 0; fi
  HORA_DESVIO=0; HORA_ORIGEM=relogio
}
# Monta o corpo assinado e envia para a rota ($1: /__ar/sinal ou /__ar/teste). Saída: a resposta.
assinado() {
  local rota="$1" nome placa nonce corpo hash msg ipad opad sig agora
  agora="$(( $(date +%s) + HORA_DESVIO ))"   # hora oficial
  nome="$(hostname | tr -cd 'A-Za-z0-9_.-' | cut -c1-40)"; placa="$(printf '%s' "$MAQ_PLACA" | tr -cd 'A-Za-z0-9 *')"
  nonce="$(openssl rand -hex 16)"
  corpo="$(printf '{"unidade":"%s","ip":"%s","nonce":"%s","maquina":"%s","nome":"%s","placa":"%s"%s}' "$UNIDADE" "$ip" "$nonce" "$MAQ_ID" "$nome" "$placa" "${VERSAO_AG:+,\"versao\":\"$VERSAO_AG\"}")"
  hash="$(printf '%s' "$corpo" | openssl dgst -sha256 -r | cut -d' ' -f1)"
  # HMAC-SHA256 montado aqui (RFC 2104): o token NUNCA vai para a linha de comando de
  # um programa (seria visível em "ps" para qualquer usuário). printf é interno do bash.
  msg="$(printf 'POST\n%s\n%s\n%s\n%s' "$rota" "$hash" "$agora" "$UNIDADE")"
  ipad="$(pad 0x36)"; opad="$(pad 0x5c)"
  # shellcheck disable=SC2059   # os formatos são só \xHH gerados acima
  sig="$({ printf "$opad"; { printf "$ipad"; printf '%s' "$msg"; } | openssl dgst -sha256 -binary; } | openssl dgst -sha256 -r | cut -d' ' -f1)"
  unset ipad opad
  # cabeçalhos e corpo vão pela entrada padrão (-K -), fora da linha de comando
  printf 'header = "Content-Type: application/json"\nheader = "X-AR-Unidade: %s"\nheader = "X-AR-Ts: %s"\nheader = "X-AR-Assinatura: %s"\ndata-binary = "%s"\n' \
    "$UNIDADE" "$agora" "$sig" "${corpo//\"/\\\"}" | curl "${k[@]}" -fsS -m 15 -K - -X POST "$SERVIDOR$rota" 2>/dev/null
}
pad() { local i b s=""; for ((i = 0; i < 64; i++)); do b=0; [ $i -lt 32 ] && b=$((16#${TOKEN:i*2:2})); s+="$(printf '\\x%02x' $((b ^ $1)))"; done; printf '%s' "$s"; }

testar() {
  local h hp d ips cod rc hdr corpo dsrv hof sit falhou=0 resp vinc
  hp="${SERVIDOR#https://}"; h="${hp%%:*}"; [[ "$h" == \[* ]] && h="${hp%%]*}" && h="${h#[}"
  echo "Testando a conexão com $SERVIDOR (unidade $UNIDADE)"
  ips="$(getent ahosts "$h" 2>/dev/null | awk '{print $1}' | sort -u | head -3 | paste -sd, -)"
  if [ -z "$ips" ]; then echo "[FALHA]  endereço não encontrado (DNS): confira o que foi digitado em SERVIDOR ($h)"; echo "Resultado: FALHOU"; return 1; fi
  echo "[OK]     endereço encontrado (DNS: $ips)"
  hdr="$(mktemp)"; corpo="$(mktemp)"
  cod="$(curl "${k[@]}" -sS -m 10 -D "$hdr" -o "$corpo" -w '%{http_code}' "$SERVIDOR/__ar/ip" 2>/dev/null)"; rc=$?
  case "$rc" in
    0) ;;
    6) echo "[FALHA]  não foi possível resolver o endereço ($h)";;
    7) echo "[FALHA]  conexão recusada: a porta de $hp não está aberta (firewall da UBS ou do servidor)";;
    28) echo "[FALHA]  sem resposta em 10 s: algum firewall está bloqueando o caminho até $hp";;
    35) echo "[FALHA]  falha ao estabelecer a conexão segura (TLS) com $hp";;
    51|60) echo "[FALHA]  certificado inválido ou de outro site: confira o endereço (o servidor precisa de certificado válido para $h)";;
    *) echo "[FALHA]  erro de comunicação com $hp (código $rc do curl)";;
  esac
  if [ "$rc" != 0 ]; then rm -f "$hdr" "$corpo"; echo "Resultado: FALHOU"; return 1; fi
  if [ "$INSEGURO" = 1 ]; then echo "[AVISO]  certificado NÃO conferido (INSEGURO=1, só para teste)"; else echo "[OK]     conexão segura (certificado válido para $h)"; fi
  ip="$(tr -d '\r\n ' < "$corpo")"
  if [ "$cod" != 200 ] || ! [[ "$ip" =~ ^[0-9a-fA-F:.]{3,45}$ ]]; then
    echo "[FALHA]  o endereço respondeu (HTTP $cod), mas não como o servidor dos agentes: confira o endereço e a porta, e se o ouvinte está ligado no servidor (OUVINTE=1)"
    rm -f "$hdr" "$corpo"; echo "Resultado: FALHOU"; return 1
  fi
  echo "[OK]     servidor Sentinela respondeu; IP desta rede visto pelo servidor: $ip"
  hof="$(hora_oficial 4)"
  if [ "${hof%% *}" != - ]; then
    HORA_DESVIO="${hof%% *}"; sit="$(hora_situacao "$hof")"; printf '%-9s%s\n' "[${sit%% *}]" "${sit#* }"
  else
    d="$(sed -n 's/^[Dd]ate: *//p' "$hdr" | tr -d '\r' | head -1)"; dsrv="$(date -d "$d" +%s 2>/dev/null)"
    if [ -n "$dsrv" ]; then
      HORA_DESVIO=$(( dsrv - $(date +%s) ))
      echo "[AVISO]  hora oficial indisponível nesta rede (Google, Microsoft, Cloudflare e NTP.br bloqueados?): o agente usa a hora do servidor Sentinela (diferença de ${HORA_DESVIO#-} s)"
    else echo "[AVISO]  não foi possível confirmar a hora (nem oficial, nem do servidor): vale o relógio deste computador"; fi
  fi
  if [ "$falhou" = 0 ]; then
    if grep -qi '^x-ar-recursos:.*teste' "$hdr"; then
      identidade || { rm -f "$hdr" "$corpo"; echo "Resultado: FALHOU"; return 1; }
      resp="$(assinado /__ar/teste)"
      if [[ "$resp" =~ \"ok\":[[:space:]]*true ]]; then
        vinc="$(printf '%s' "$resp" | sed -n 's/.*"vinculo": *"\([a-z]*\)".*/\1/p')"
        case "$vinc" in
          livre) echo "[OK]     token aceito para $UNIDADE; máquina: livre (será vinculada a este computador no primeiro sinal)";;
          este) echo "[OK]     token aceito para $UNIDADE; esta máquina é a vinculada à unidade";;
          outro) echo "[FALHA]  token certo, mas a unidade $UNIDADE está vinculada a OUTRO computador: peça ao administrador para desvincular (acesso-restrito agente desvincular $UNIDADE)"; falhou=1;;
          *) echo "[OK]     token aceito para $UNIDADE";;
        esac
      else
        echo "[FALHA]  o servidor recusou o token: confira a unidade e o token (ou o token foi revogado)"; falhou=1
      fi
    else
      echo "[AVISO]  conexão OK, mas o servidor é de uma versão anterior e não permite testar o token (atualize o servidor para o teste completo)"
    fi
  fi
  rm -f "$hdr" "$corpo"
  if [ "$falhou" = 0 ]; then echo "Resultado: CONECTADO COM SUCESSO"; return 0; fi
  echo "Resultado: FALHOU"; return 1
}
if [ "$TESTAR" = 1 ]; then testar; exit $?; fi

ip="$(curl "${k[@]}" -fsS -m 15 "$SERVIDOR/__ar/ip" 2>/dev/null | tr -d '\r\n ')"
if ! [[ "$ip" =~ ^[0-9a-fA-F:.]{3,45}$ ]]; then log "sem resposta do servidor ($SERVIDOR); tento de novo no próximo minuto"; [ "$AGORA" = 1 ] && echo "FALHA: sem comunicação com $SERVIDOR (internet, DNS ou firewall)"; exit "$AGORA"; fi
if [ "$AGORA" = 1 ]; then
  echo "Comunicação com o servidor: OK"
  if [ "$ip" != "$ULTIMO_IP" ]; then echo "IP público ${ULTIMO_IP:+MUDOU: $ULTIMO_IP -> }$ip. Enviando agora..."; else echo "IP público sem mudança: $ip. Confirmando com o servidor..."; fi
fi
agora="$(date +%s)"
if [ "$ip" = "$ULTIMO_IP" ] && [ $((agora - ULTIMO_ENVIO)) -lt "$INTERVALO" ] && [ "$AGORA" = 0 ]; then exit 0; fi   # nada a fazer

identidade || exit 1
hora_agente "$AGORA"
if [ "$AGORA" = 1 ]; then case "$HORA_ORIGEM" in
  oficial) echo "Hora: oficial de Brasília (internet)";; servidor) echo "Hora: a do servidor Sentinela (hora oficial bloqueada nesta rede)";;
  *) echo "Hora: a deste computador (hora oficial indisponível)";; esac; fi
resp="$(assinado /__ar/sinal)"
if ! [[ "$resp" =~ \"ok\":[[:space:]]*true ]]; then rm -f "$DADOS/hora"; log "sinal NÃO aceito pelo servidor (token revogado/errado, outra máquina vinculada ou relógio fora de hora?)"; [ "$AGORA" = 1 ] && echo "FALHA: o servidor recusou o sinal (token, máquina vinculada ou relógio)"; exit 1; fi
[ "$AGORA" = 1 ] && echo "Servidor ATUALIZADO e confirmou: esta unidade está liberada."
[ "$ip" != "$ULTIMO_IP" ] && log "IP público ${ULTIMO_IP:+mudou de $ULTIMO_IP para }$ip: servidor atualizado"
printf 'ULTIMO_IP=%q\nULTIMO_ENVIO=%q\n' "$ip" "$agora" > "$DADOS/estado"
exit 0
