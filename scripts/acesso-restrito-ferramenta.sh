#!/usr/bin/env bash
# acesso-restrito - zonas de segurança e bloqueio de IPs da proxy (Linux).
# Instalado como /usr/local/sbin/acesso-restrito.
#
# Uso (como root):
#   acesso-restrito                                  menu interativo
#   acesso-restrito consultar <IP>                   bloqueado? zona? acessa quais sistemas?
#   acesso-restrito liberar  <IP|faixa> <ZONA> [comentário]   exceção: coloca o IP numa zona
#   acesso-restrito bloquear <IP|faixa> [motivo]     bloqueia (vence zona e rede interna)
#   acesso-restrito bloquear <IP|faixa> [motivo] --expira 24h   bloqueio com validade (30m, 24h, 7d)
#   acesso-restrito remover  <IP|faixa>              tira o IP das zonas e dos bloqueios
#   acesso-restrito remover  <IP|faixa> --so-zona    tira só da zona (um bloqueio do mesmo IP continua)
#   acesso-restrito bloqueios                        bloqueios: quem, quando, validade (manuais e automáticos)
#   acesso-restrito desbloquear <IP|faixa> [--falso-positivo]   tira do bloqueio; com --falso-positivo
#                                                    o bloqueio automático não pega mais esse IP
#   acesso-restrito falso-positivo listar|remover <IP>   lista de IPs que o automático ignora
#   acesso-restrito listar                           mostra zonas, bloqueios e sistemas
#   acesso-restrito diagnostico                      confere se tudo consegue rodar (tambem diario)
#   acesso-restrito agente novo <UNIDADE>            token para o agente de uma UBS (OUVINTE=1)
#   acesso-restrito agente listar                    situação de cada agente (conectado, atrasado, sem sinal...),
#   acesso-restrito agentes                          último sinal, IP, versão do agente e máquina
#   acesso-restrito agente revogar <UNIDADE>         corta o acesso da unidade na hora
#   acesso-restrito agente desvincular <UNIDADE>     a UBS trocou de computador (vincula o próximo)
#   acesso-restrito config mostrar|situacao|aplicar <arq>|confirmar <id>|reverter <id>   (usado pelo painel)
#   acesso-restrito saude                            verificação rápida (painel: "operando normalmente?")
#   acesso-restrito sistemas detectar [--backup]     e-SUS e SAIS deste servidor: onde estão, como rodam e o
#                                                    que falta para ficar atrás da proxy (só lê; --backup guarda)
#   acesso-restrito sistemas ajustar|reverter esus|sais   a pedido (painel): ajusta com backup / volta ao original
#   acesso-restrito backups listar | guardar esus|sais|sentinela | restaurar esus|sais|sentinela <nome>
#                                                    backups dos sistemas (o "original" = antes do Sentinela) e do Sentinela
#   acesso-restrito backups exportar <arq-senha> <saida> | importar <arq-senha> <pacote>
#                                                    pacote de migração (cifrado com senha) para outro servidor
#   acesso-restrito restaurar [--ultimo|<nome>]      restaurador: volta a configuração do Sentinela a um backup
#                                                    (o de uma desinstalação ou outro); guarda o estado atual antes
#   acesso-restrito desinstalar [--sim] [--manter-esus]   desinstalador: guarda a configuração num backup e
#                                                    remove tudo; a próxima instalação começa do zero
#   acesso-restrito painel setup                    chave de instalação: cria o administrador pelo navegador (/setup)
#   acesso-restrito painel criar-admin|redefinir-senha|redefinir-2fa|desbloquear|mostrar|conferir-auditoria
#                                                    administrador do painel (PAINEL=1), na conta do painel
#   --cliente <C>  (com CLIENTES no .env): liberar, bloquear, desbloquear, remover e agente
#                  agem no cliente C: zona C__<ZONA>, lista de bloqueio do cliente, unidade C__<UNIDADE>
#
# Bloqueio automático (AUTOBLOQUEIO=1, padrão com OUVINTE=1): o ouvinte bloqueia por
# AUTOBLOQUEIO_HORAS o IP que erra a rota dos agentes AUTOBLOQUEIO_LIMITE vezes em 10 min
# (robô varrendo). Passa pela mesma proteção contra autobloqueio e NUNCA pega agente,
# zona, rede interna, o servidor nem um falso positivo já revertido.
#
# Cada alteração: guarda as listas anteriores em listas/historico/, roda
# "nginx -t" e recarrega; se falhar, volta as listas. Tudo fica registrado em
# listas/alteracoes.log (data, usuário, ação, IP, motivo).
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
AR_BACKUPS="${AR_BACKUPS:-/var/backups/acesso-restrito}"
CONF_DIR=/etc/nginx/acesso-restrito
if [ -f "$AR_BACKUPS/estado.env" ]; then
  c="$(sed -n 's/^CONF_DIR=//p' "$AR_BACKUPS/estado.env" | head -1)"; [ -n "$c" ] && CONF_DIR="$c"
fi
L="$CONF_DIR/listas"; ZON="$L/zonas.conf"; BLQ="$L/bloqueados.conf"; LOG="$L/alteracoes.log"
DIN="$L/zonas-dinamicas.conf"; AGT="$L/agentes.conf"; EST="$L/agentes-estado.json"
QUEM="${SUDO_USER:-$(id -un)}"
# pelo painel administrativo: quem entrou no painel (o sudoers repassa só AR_QUEM e AR_IP_ADMIN)
[[ "${AR_QUEM:-}" =~ ^painel/[A-Za-z0-9_.@-]{1,30}$ ]] && QUEM="$AR_QUEM"

erro() { echo "ERRO: $*" >&2; return 1; }
[ "$(id -u)" = 0 ] || { echo "Execute como root: sudo acesso-restrito"; exit 1; }
[ -f "$ZON" ] && [ -f "$BLQ" ] || { echo "Listas não encontradas em $L. A proxy está instalada?"; exit 1; }

# ---- IPs --------------------------------------------------------------------------
eh_v4() { [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(/([0-9]{1,2}))?$ ]] || return 1
  local i; for i in 1 2 3 4; do [ "${BASH_REMATCH[$i]}" -le 255 ] || return 1; done
  [ -z "${BASH_REMATCH[6]}" ] || [ "${BASH_REMATCH[6]}" -le 32 ]; }
eh_v6() { [[ "$1" =~ ^[0-9a-fA-F:]*:[0-9a-fA-F:]*(/([0-9]{1,3}))?$ ]] || return 1; [ -z "${BASH_REMATCH[2]}" ] || [ "${BASH_REMATCH[2]}" -le 128 ]; }
valida_ip() { # IP ou faixa válida, sem /0
  local ip="$1"
  eh_v4 "$ip" || eh_v6 "$ip" || { erro "IP ou faixa inválida: '$ip' (ex.: 200.10.20.30 ou 200.10.20.0/24)"; return 1; }
  case "$ip" in */0) erro "faixa /0 (a internet inteira) não é permitida"; return 1;; esac
  # zero à esquerda (010.0.0.1): a conta da proteção leria em octal, o nginx em decimal
  if eh_v4 "$ip" && [[ "${ip%/*}" =~ (^|\.)0[0-9] ]]; then erro "IP com zero à esquerda: '$ip' (escreva sem os zeros, ex.: 10.0.0.1)"; return 1; fi
  # a proxy usa 127.0.0.1 (e ::1) por dentro: entrada que os inclua quebraria a proxy.
  # Outros 127.x (ex.: 127.0.0.2) não são usados e podem ser cadastrados (os testes usam).
  if contem "$ip" 127.0.0.1 || [[ "$ip" =~ ^::1(/128)?$ ]] || [ "$ip" = ::/0 ]; then
    erro "$ip inclui o próprio servidor (a proxy usa 127.0.0.1 internamente)"; return 1
  fi
}
num4() { local IFS=.; set -- $1; echo $(( ($1<<24) + ($2<<16) + ($3<<8) + $4 )); }
# contem <rede[/n]> <ip> : 0 se o IP está na rede (IPv4 por máscara; IPv6 pela faixa, com python3)
contem() {
  local rede="${1%/*}" n=32 ip="$2"
  if eh_v4 "$ip" && eh_v4 "$rede"; then
    [ "$1" != "$rede" ] && n="${1#*/}"
    local m=$(( n == 0 ? 0 : (0xFFFFFFFF << (32 - n)) & 0xFFFFFFFF ))
    [ $(( $(num4 "$rede") & m )) -eq $(( $(num4 "$ip") & m )) ]
  elif eh_v4 "$ip" || eh_v4 "$rede"; then
    return 1   # IPv4 e IPv6 nunca se contêm
  else
    if command -v python3 >/dev/null 2>&1; then
      python3 -c 'import ipaddress, sys
try:
    print(1 if ipaddress.ip_address(sys.argv[2].split("/")[0]) in ipaddress.ip_network(sys.argv[1], strict=False) else 0)
except ValueError:
    print(0)' "$1" "$ip" 2>/dev/null | grep -qx 1 && return 0
    fi
    [ "${1,,}" = "${ip,,}" ] || [ "${rede,,}" = "${ip,,}" ]
  fi
}
# entradas <arquivo> -> "rede valor" (ignora comentários)
entradas() { sed -n 's/^[[:space:]]*\([0-9A-Fa-f:.\/]\{2,\}\)[[:space:]]\{1,\}\([A-Za-z0-9_]\{1,\}\)[[:space:]]*;.*$/\1 \2/p' "$1"; }
comentario() { grep -E "^[[:space:]]*${1//./\\.}[[:space:]]" "$2" | head -1 | sed -n 's/^[^#]*#[[:space:]]*//p'; }

# ---- aplicar com segurança ------------------------------------------------------------
aplicar() { # <acao> <ip> <arquivo-zonas-novo> <arquivo-bloqueados-novo> [motivo]
  local acao="$1" ip="$2" nz="$3" nb="$4" motivo="${5:-}" h
  [ -z "${CLIENTE:-}" ] || motivo="cliente $CLIENTE: $motivo"
  h="$L/historico/$(date +%Y%m%d-%H%M%S)-$acao"; mkdir -p "$h"; cp -a "$ZON" "$BLQ" "$h/"
  cp "$nz" "$ZON"; cp "$nb" "$BLQ"; rm -f "$nz" "$nb"
  if ! nginx -t >/dev/null 2>&1; then
    cp -a "$h/zonas.conf" "$ZON"; cp -a "$h/$(basename "$BLQ")" "$BLQ"
    erro "o nginx recusou a alteração; listas restauradas. Detalhe: $(nginx -t 2>&1 | tail -2 | head -1)"; return 1
  fi
  systemctl reload nginx 2>/dev/null || nginx -s reload
  sleep 1   # o reload é assíncrono: espera os processos novos assumirem
  [ -x "$CONF_DIR/redes-confiaveis.sh" ] && "$CONF_DIR/redes-confiaveis.sh" aplicar --automatico >/dev/null 2>&1
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "$acao" "$ip" "$motivo" >> "$LOG"
  ls -1d "$L"/historico/*/ 2>/dev/null | sort | head -n -50 | xargs -r rm -rf   # guarda as 50 últimas
  echo "OK: $acao $ip aplicado e nginx recarregado. (anterior em $h)"
}
sem_ip() { # <arquivo> <ip> -> cópia sem as linhas desse IP/faixa
  local t; t="$(mktemp)"; awk -v ip="$2" '{ s=$0; sub(/^[ \t]+/, "", s); split(s, a, /[ \t]+/); if (tolower(a[1]) != tolower(ip)) print }' "$1" > "$t"; echo "$t"
}
limpa() { printf '%s' "$1" | tr -d '\000-\037;{}' | cut -c1-120; }
# zona_do_cliente <ZONA> -> com --cliente C: C__ZONA; zona C__X só se o cliente C existe
zona_do_cliente() {
  local z="$1"
  if [ -n "${CLIENTE:-}" ]; then
    case "$z" in *__*) [ "${z%%__*}" = "$CLIENTE" ] || { erro "a zona $z é de outro cliente (use --cliente ${z%%__*})"; return 1; };;
                 *) z="${CLIENTE}__$z";; esac
  else
    case "$z" in *__*) [ -f "$L/bloqueados-${z%%__*}.conf" ] || { erro "a zona $z é do cliente ${z%%__*}, que não existe (CLIENTES no .env)"; return 1; };; esac
  fi
  printf '%s' "$z"
}

cmd_liberar() {
  local ip="${1:-}" zona="${2:-}" com; com="$(limpa "${3:-}")"
  valida_ip "$ip" || return 1
  zona="$(printf '%s' "$zona" | tr 'a-z' 'A-Z')"
  zona="$(zona_do_cliente "$zona")" || return 1
  [[ "$zona" =~ ^[A-Z][A-Z0-9_]{1,30}$ ]] || { erro "nome de zona inválido: '$zona' (letras, números e _; ex.: UBS_CENTRO; até 31 com o cliente)"; return 1; }
  local nz nb; nz="$(sem_ip "$ZON" "$ip")"; nb="$(mktemp)"; cp "$BLQ" "$nb"
  printf '%-22s %s;   # %s %s: %s\n' "$ip" "$zona" "$(date +%d/%m/%Y)" "$QUEM" "${com:-sem comentário}" >> "$nz"
  entradas "$BLQ" | while read -r r _; do contem "$r" "${ip%/*}" && echo "AVISO: $ip também está BLOQUEADO ($r); o bloqueio vence a zona."; done
  aplicar liberar "$ip" "$nz" "$nb" "$zona ${com}"
}
# sobrepoe <a> <b>: 0 se as duas redes/IPs se cruzam (um contém o outro)
sobrepoe() { contem "$1" "${2%/*}" || contem "$2" "${1%/*}"; }
# Proteção contra autobloqueio: o que NÃO pode ser bloqueado (R = recusado) e o que só
# com confirmação (C). Saída: "R|rede|descrição" ou "C|rede|descrição", uma por linha.
protegidos() {
  local r v x s="${SSH_CLIENT:-}"   # set -u: sem sessão SSH a variável nem existe
  # quem está administrando agora: a sessão SSH (who -m) e, pelo painel, AR_IP_ADMIN
  x="$(who -m --ips 2>/dev/null | awk '{print $NF}' | tr -d '()')"
  for r in $x ${s%% *} ${AR_IP_ADMIN:-}; do if eh_v4 "$r" || eh_v6 "$r"; then echo "R|$r|o IP de onde você está administrando agora (perderia o acesso)"; fi; done
  # o próprio servidor e os sistemas protegidos (upstream)
  while read -r r; do r="${r%/*}"; [ -n "$r" ] && echo "R|$r|um endereço do próprio servidor"; done < <(ip -o addr show 2>/dev/null | awk '{print $4}' | grep -vE '^(127\.|::1|fe80:)')
  while read -r r; do echo "R|$r|o endereço de um sistema protegido (upstream)"; done < <(grep -hoE 'proxy_pass https?://[0-9.]+' "$CONF_DIR"/sistemas/*.conf 2>/dev/null | sed 's#.*://##' | grep -v '^127\.' | sort -u)
  # Cloudflare (USAR_CLOUDFLARE=1): os visitantes chegam por essas faixas
  while read -r r; do echo "R|$r|uma faixa da Cloudflare (bloquear não tem efeito; bloqueie o IP real do visitante)"; done < <(sed -n 's/^[[:space:]]*set_real_ip_from[[:space:]]\{1,\}\([0-9A-Fa-f:.\/]\{1,\}\);.*/\1/p' "$CONF_DIR"/comum.conf 2>/dev/null)
  # pedem confirmação: agentes ativos, zonas e rede interna/gestão
  [ -f "$DIN" ] && while read -r r v; do echo "C|$r|o IP atual do agente $v (bloquear corta o acesso de toda a unidade)"; done < <(entradas "$DIN")
  while read -r r v; do echo "C|$r|a zona $v (liberada para os sistemas dela)"; done < <(entradas "$ZON")
  while read -r r _; do echo "C|$r|a rede interna/gestão (IPS_LIBERADOS ou IPS_GESTAO)"; done < <(entradas "$CONF_DIR/ips-liberados.conf" 2>/dev/null)
  local fc cc
  for fc in "$CONF_DIR"/clientes/*-ips.conf; do   # rede interna de cada cliente (município)
    [ -f "$fc" ] || continue; cc="$(basename "$fc" -ips.conf | tr 'a-z' 'A-Z')"
    while read -r r _; do echo "C|$r|a rede interna do cliente $cc"; done < <(entradas "$fc")
  done
  echo "FIM||"   # marca de que a conferência rodou até o fim
}
# conflitos <ip/faixa> -> as linhas de protegidos() que se cruzam com o bloqueio.
# Falha (código 1) se a conferência não rodou inteira: aí o bloqueio é recusado.
conflitos() {
  local t r d p
  p="$(protegidos)"; [[ "$p" == *"FIM||"* ]] || return 1
  while IFS='|' read -r t r d; do [ "$t" = FIM ] && continue; if sobrepoe "$1" "$r"; then echo "$t|$r|$d"; fi; done <<<"$p"
  return 0
}

# duracao <30m|24h|7d|segundos> -> segundos (vazio/0 = permanente)
duracao() {
  [[ "${1:-}" =~ ^([0-9]{1,6})([smhd]?)$ ]] || return 1
  local n="${BASH_REMATCH[1]}"
  case "${BASH_REMATCH[2]}" in m) n=$((n*60)) ;; h) n=$((n*3600)) ;; d) n=$((n*86400)) ;; esac
  echo "$n"
}
# IPs que o bloqueio AUTOMÁTICO nunca pega (falsos positivos já revertidos)
IGN="$L/autobloqueio-ignorar.conf"
ignorado() { [ -f "$IGN" ] || return 1; local r; while read -r r; do sobrepoe "$1" "$r" && { echo "$r"; return 0; }; done < <(sed -n 's/^[[:space:]]*\([0-9A-Fa-f:.\/]\{2,\}\).*/\1/p' "$IGN"); return 1; }

cmd_bloquear() {
  local ip="${1:-}" com; com="$(limpa "${2:-}")"
  valida_ip "$ip" || return 1
  local c recusa="" confirma="" seg="" r
  if [ -n "${EXPIRA:-}" ]; then
    seg="$(duracao "$EXPIRA")" || { erro "duração inválida em --expira: '$EXPIRA' (ex.: 30m, 24h, 7d)"; return 1; }
    [ "$seg" -gt 0 ] || seg=""
  fi
  if [ "${AUTOMATICO:-0}" = 1 ]; then
    QUEM="automático"
    # falso positivo já revertido: nunca mais bloqueia sozinho
    r="$(ignorado "$ip")" && { erro "$ip está na lista de falsos positivos ($r): o bloqueio automático não o pega"; return 2; }
    # já está dentro de um bloqueio: nada a fazer
    while read -r r _; do contem "$r" "${ip%/*}" && { erro "$ip já está bloqueado ($r)"; return 3; }; done < <(entradas "$BLQ")
  fi
  c="$(conflitos "$ip")" || { erro "não foi possível conferir se $ip atinge agentes, zonas ou o próprio servidor; nada foi alterado"; return 1; }
  recusa="$(grep '^R|' <<<"$c" | cut -d'|' -f2- | sed 's/|/: /' | sort -u)"
  confirma="$(grep '^C|' <<<"$c" | cut -d'|' -f2- | sed 's/|/: /' | sort -u)"
  if [ -n "$recusa" ]; then
    erro "$ip NÃO pode ser bloqueado, porque inclui:"$'\n'"$(sed 's/^/  - /' <<<"$recusa")"; return 1
  fi
  # o automático NUNCA confirma por conta própria: agente, zona ou rede interna ficam de fora
  if [ -n "$confirma" ] && [ "${AUTOMATICO:-0}" = 1 ]; then
    erro "$ip não foi bloqueado automaticamente, porque inclui:"$'\n'"$(sed 's/^/  - /' <<<"$confirma")"; return 2
  fi
  if [ -n "$confirma" ] && [ "${CONFIRMAR:-0}" != 1 ]; then
    echo "ATENÇÃO: $ip inclui:"; sed 's/^/  - /' <<<"$confirma"
    if [ -t 0 ]; then
      local x; read -r -p "Bloquear mesmo assim? Digite SIM para confirmar: " x
      [ "$x" = SIM ] || { echo "Nada foi alterado."; return 1; }
    else
      erro "bloqueio não confirmado (nada foi alterado). Para bloquear mesmo assim: acesso-restrito bloquear $ip \"motivo\" --confirmar"; return 1
    fi
  fi
  [ -n "$confirma" ] && com="${com:-sem motivo} (confirmado apesar de: $(head -1 <<<"$confirma" | cut -c1-60))"
  com="$(limpa "$com")"
  local fim=""   # validade: "[expira 03/12/2026 14:05 exp=<unix>]" no fim do comentário
  [ -n "$seg" ] && fim=" [expira $(date -d "@$(( $(date +%s) + seg ))" '+%d/%m/%Y %H:%M') exp=$(( $(date +%s) + seg ))]"
  local nz nb; nz="$(mktemp)"; cp "$ZON" "$nz"; nb="$(sem_ip "$BLQ" "$ip")"
  printf '%-22s 1;   # %s %s: %s%s\n' "$ip" "$(date '+%d/%m/%Y %H:%M')" "$QUEM" "${com:-sem motivo}" "$fim" >> "$nb"
  aplicar bloquear "$ip" "$nz" "$nb" "$com${fim}"
}
cmd_remover() {
  local ip="${1:-}" b; valida_ip "$ip" || return 1
  if [ "$SO_ZONA" = 1 ]; then   # exceção removida pelo painel: o bloqueio (se houver) fica
    entradas "$ZON" | awk '{print tolower($1)}' | grep -qx "${ip,,}" || { erro "$ip não está em nenhuma zona. Veja: acesso-restrito listar"; return 1; }
    b="$(mktemp)"; cat "$BLQ" > "$b"
    aplicar remover "$ip" "$(sem_ip "$ZON" "$ip")" "$b"; return
  fi
  if ! entradas "$ZON" | awk '{print tolower($1)}' | grep -qx "${ip,,}" && ! entradas "$BLQ" | awk '{print tolower($1)}' | grep -qx "${ip,,}"; then
    erro "$ip não está cadastrado (nem em zona, nem bloqueado). Veja: acesso-restrito listar"; return 1
  fi
  aplicar remover "$ip" "$(sem_ip "$ZON" "$ip")" "$(sem_ip "$BLQ" "$ip")"
}
# desbloquear <IP|faixa> [--falso-positivo]: tira só dos bloqueios (as zonas ficam).
# --falso-positivo: além de desbloquear, o bloqueio automático nunca mais pega esse IP.
cmd_desbloquear() {
  local ip="${1:-}" nz motivo; valida_ip "$ip" || return 1
  if ! entradas "$BLQ" | awk '{print tolower($1)}' | grep -qx "${ip,,}"; then
    erro "$ip não está na lista de bloqueados. Veja: acesso-restrito bloqueios"; return 1
  fi
  motivo="$(comentario "$ip" "$BLQ" | cut -c1-80)"
  nz="$(mktemp)"; cp "$ZON" "$nz"
  aplicar desbloquear "$ip" "$nz" "$(sem_ip "$BLQ" "$ip")" "$([ "${FALSO_POSITIVO:-0}" = 1 ] && echo "falso positivo; ")era: $motivo" || return 1
  if [ "${FALSO_POSITIVO:-0}" = 1 ]; then
    [ -f "$IGN" ] || printf '# IPs que o bloqueio automático NUNCA pega (falsos positivos revertidos).\n# Tirar daqui: acesso-restrito falso-positivo remover <IP>\n' > "$IGN"
    ignorado "$ip" >/dev/null || printf '%-22s # %s %s: %s\n' "$ip" "$(date '+%d/%m/%Y %H:%M')" "$QUEM" "$(limpa "era: $motivo")" >> "$IGN"
    echo "OK: $ip marcado como falso positivo; o bloqueio automático não vai bloqueá-lo de novo."
  fi
}
cmd_falso_positivo() {
  local sub="${1:-listar}" ip="${2:-}" t
  case "$sub" in
    listar)
      echo "FALSOS POSITIVOS (o bloqueio automático não pega; $IGN):"
      if [ -f "$IGN" ] && grep -qvE '^[[:space:]]*(#|$)' "$IGN"; then grep -vE '^[[:space:]]*(#|$)' "$IGN" | sed 's/^/  /'; else echo "  (nenhum)"; fi ;;
    remover)
      valida_ip "$ip" || return 1
      [ -f "$IGN" ] && awk -v ip="$ip" '{ s=$0; sub(/^[ \t]+/, "", s); split(s, a, /[ \t]+/); if (tolower(a[1]) == tolower(ip)) f=1 } END { exit !f }' "$IGN" \
        || { erro "$ip não está na lista de falsos positivos"; return 1; }
      t="$(sem_ip "$IGN" "$ip")"; cat "$t" > "$IGN"; rm -f "$t"
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "falso-positivo-removido" "$ip" "" >> "$LOG"
      echo "OK: $ip saiu da lista de falsos positivos (o bloqueio automático volta a valer para ele)." ;;
    *) erro "use: falso-positivo listar | falso-positivo remover <IP>" ;;
  esac
}
# expirar: tira os bloqueios com validade vencida (o ouvinte chama a cada minuto), na
# lista geral e na de cada cliente
cmd_expirar() {
  local f cl
  for f in "$L/bloqueados.conf" "$L"/bloqueados-*.conf; do
    [ -f "$f" ] || continue
    cl=""; case "$f" in */bloqueados-*.conf) cl="${f##*/bloqueados-}"; cl="${cl%.conf}";; esac
    CLIENTE="$cl" BLQ="$f" _expirar_lista || return 1
  done
}
_expirar_lista() {
  local agora r n=0 nz nb; agora="$(date +%s)"
  nb="$(mktemp)"; cp "$BLQ" "$nb"
  while read -r r; do
    local t; t="$(sem_ip "$nb" "$r")"; mv "$t" "$nb"; n=$((n+1))
  done < <(sed -n 's/^[[:space:]]*\([0-9A-Fa-f:.\/]\{2,\}\)[[:space:]].*exp=\([0-9]\{1,12\}\)\].*/\1 \2/p' "$BLQ" | awk -v a="$agora" '$2 <= a {print $1}')
  if [ "$n" = 0 ]; then rm -f "$nb"; return 0; fi
  nz="$(mktemp)"; cp "$ZON" "$nz"
  QUEM="automático" aplicar expirou "$n bloqueio(s)" "$nz" "$nb" "validade vencida"
}
# bloqueios: lista com quem bloqueou, quando, validade e como reverter (geral e por cliente)
cmd_bloqueios() {
  local f cl
  for f in "$L/bloqueados.conf" "$L"/bloqueados-*.conf; do
    [ -f "$f" ] || continue
    cl=""; case "$f" in */bloqueados-*.conf) cl="${f##*/bloqueados-}"; cl="${cl%.conf}";; esac
    [ -z "${CLIENTE:-}" ] || [ "$cl" = "$CLIENTE" ] || continue
    BLQ="$f" _bloqueios_lista "$cl"; echo
  done
  [ -f "$IGN" ] && grep -qvE '^[[:space:]]*(#|$)' "$IGN" && cmd_falso_positivo listar
  return 0
}
_bloqueios_lista() {
  local r v c quando por motivo exp agora n=0 auto=0 cl="${1:-}"; agora="$(date +%s)"
  if [ -n "$cl" ]; then echo "BLOQUEADOS SÓ NO CLIENTE $cl ($BLQ):"; else echo "BLOQUEADOS EM TODOS OS SISTEMAS ($BLQ):"; fi
  if [ -z "$(entradas "$BLQ")" ]; then echo "  (nenhum)"; else
    printf '  %-22s %-17s %-12s %-22s %s\n' "IP/FAIXA" "DESDE" "POR" "VALIDADE" "MOTIVO"
    while read -r r v; do
      c="$(comentario "$r" "$BLQ")"; n=$((n+1))
      # "dd/mm/aaaa [hh:mm] quem: motivo [expira ... exp=N]"
      quando="$(sed -n 's/^\([0-9/]\{10\}\( [0-9:]\{5\}\)\{0,1\}\) .*/\1/p' <<<"$c")"
      por="$(sed -n 's/^[0-9/]\{10\}\( [0-9:]\{5\}\)\{0,1\} \([^:]*\):.*/\2/p' <<<"$c")"
      motivo="$(sed -e 's/^[0-9/]\{10\}\( [0-9:]\{5\}\)\{0,1\} [^:]*: //' -e 's/ *\[expira [^]]*\]$//' <<<"$c")"
      exp="$(sed -n 's/.*exp=\([0-9]\{1,12\}\)\].*/\1/p' <<<"$c")"
      if [ -n "$exp" ]; then
        if [ "$exp" -le "$agora" ]; then exp="vencido (sai em 1 min)"; else exp="até $(date -d "@$exp" '+%d/%m %H:%M')"; fi
      else exp="permanente"; fi
      [ "$por" = "automático" ] && auto=$((auto+1))
      printf '  %-22s %-17s %-12s %-22s %s\n' "$r" "${quando:--}" "${por:--}" "$exp" "${motivo:--}"
    done < <(entradas "$BLQ")
    echo
    echo "  $n bloqueio(s), $auto automático(s)."
    echo "  Desbloquear:                     acesso-restrito desbloquear <IP>${cl:+ --cliente $cl}"
    [ -n "$cl" ] || echo "  Foi engano (falso positivo)?     acesso-restrito desbloquear <IP> --falso-positivo"
    [ -n "$cl" ] || echo "                                   (desbloqueia e o bloqueio automático não pega mais esse IP)"
  fi
  return 0
}
cmd_consultar() {
  local ip="${1:-}" r v bloq="" zona="" melhor=-1 interna="" n
  [[ "$ip" == */* ]] && { erro "consulte um IP (sem /faixa)"; return 1; }
  eh_v4 "$ip" || eh_v6 "$ip" || { erro "IP inválido: '$ip'"; return 1; }
  while read -r r v; do contem "$r" "$ip" && bloq="$r"; done < <(entradas "$BLQ")
  while read -r r v; do
    if contem "$r" "$ip"; then n=32; [[ "$r" == */* ]] && n="${r#*/}"; [ "$n" -gt "$melhor" ] && { melhor="$n"; zona="$v"; }; fi
  done < <(entradas "$ZON"; [ -f "$DIN" ] && entradas "$DIN")
  while read -r r v; do contem "$r" "$ip" && interna="$r"; done < <(entradas "$CONF_DIR/ips-liberados.conf")
  echo "IP $ip"
  if [ -n "$bloq" ]; then echo "  bloqueado:     SIM, em todos os sistemas ($bloq: $(comentario "$bloq" "$BLQ"))"; else echo "  bloqueado:     não (lista geral)"; fi
  local f cl bcl=""   # listas de bloqueio dos clientes
  for f in "$L"/bloqueados-*.conf; do
    [ -f "$f" ] || continue; cl="${f##*/bloqueados-}"; cl="${cl%.conf}"
    while read -r r v; do contem "$r" "$ip" && { bcl+=" $cl "; echo "  bloqueado:     SIM no cliente $cl ($r: $(comentario "$r" "$f"))"; }; done < <(entradas "$f")
  done
  echo "  zona:          ${zona:-nenhuma}"
  if [ -n "$interna" ]; then echo "  rede interna:  sim ($interna)"; else echo "  rede interna:  não"; fi
  echo "  acesso aos sistemas:"
  local dom z ok sc int2
  for f in "$CONF_DIR"/sistemas/*.conf; do
    [ -f "$f" ] || continue   # nenhum sistema ainda (instalação nova)
    dom="$(grep -m1 -oE 'server_name [^_][^;]*' "$f" | awk '{print $2}')"
    z="$(sed -n 's/^# ar-zonas: //p' "$f" | head -1)"
    sc="$(sed -n 's/^# ar-cliente: //p' "$f" | head -1)"; [ "$sc" = - ] && sc=""
    int2="$interna"   # rede interna do cliente do sistema (somada à geral)
    if [ -n "$sc" ] && [ -z "$int2" ]; then
      while read -r r v; do contem "$r" "$ip" && int2="$r"; done < <(entradas "$CONF_DIR/clientes/${sc,,}-ips.conf" 2>/dev/null)
    fi
    if [ -n "$bloq" ]; then ok="NEGADO (bloqueado)"
    elif [ -n "$sc" ] && [[ "$bcl" == *" $sc "* ]]; then ok="NEGADO (bloqueado no cliente $sc)"
    elif [ -z "$z" ] || [ "$z" = livre ]; then ok="PERMITIDO (acesso livre)"
    elif [ -n "$int2" ]; then ok="PERMITIDO (rede interna${sc:+ do cliente $sc})"
    elif [ -n "$zona" ] && [ -n "$sc" ] && [ "$z" = TODAS ] && [[ "$zona" == "${sc}__"* ]]; then ok="PERMITIDO (zona $zona)"
    elif [ -n "$zona" ] && [ -z "$sc" ] && [ "$z" = TODAS ] && [[ "$zona" != *__* ]]; then ok="PERMITIDO (zona $zona)"
    elif [ -n "$zona" ] && [ "$z" != TODAS ] && [[ ",$z," == *",$zona,"* ]]; then ok="PERMITIDO (zona $zona)"
    else ok="NEGADO (fora das zonas $z${sc:+ do cliente $sc})"; fi
    printf '    %-40s %s\n' "$dom" "$ok"
  done
}
cmd_listar() {
  echo "ZONAS ($ZON):"
  if [ -z "$(entradas "$ZON")" ]; then echo "  (nenhuma)"; else
    entradas "$ZON" | sort -k2,2 -k1,1 | while read -r r v; do printf '  %-14s %-22s %s\n' "$v" "$r" "$(comentario "$r" "$ZON")"; done; fi
  if [ -f "$DIN" ] && [ -n "$(entradas "$DIN")" ]; then
    echo "ZONAS DINÂMICAS (agentes das UBS):"
    entradas "$DIN" | while read -r r v; do printf '  %-14s %-22s %s
' "$v" "$r" "$(comentario "$r" "$DIN")"; done
  fi
  cmd_bloqueios
  echo "SISTEMAS:"
  local f; for f in "$CONF_DIR"/sistemas/*.conf; do
    [ -f "$f" ] || continue
    printf '  %-40s zonas: %s\n' "$(grep -m1 -oE 'server_name [^_][^;]*' "$f" | awk '{print $2}')" "$(sed -n 's/^# ar-zonas: //p' "$f" | head -1)"
  done
  echo "  (zonas exigidas por sistema: <SISTEMA>_ZONAS no .env; vazio = livre)"
}

# ---- agentes das UBS (OUVINTE=1) ---------------------------------------------------
dominio() { grep -h -m1 -oE 'server_name [^_][^;]*' "$CONF_DIR"/sistemas/*.conf 2>/dev/null | head -1 | awk '{print $2}'; }
cmd_agente() {
  local sub="${1:-listar}" un="${2:-}"
  un="$(printf '%s' "$un" | tr 'a-z' 'A-Z')"
  case "$sub" in novo|revogar|desvincular) [ -z "$un" ] || un="$(zona_do_cliente "$un")" || return 1 ;; esac
  # nome entra em regex do grep/sed: só o formato de unidade (".*" apagaria todas)
  case "$sub" in novo|revogar|desvincular)
    [[ "$un" =~ ^[A-Z][A-Z0-9_]{1,30}$ ]] || { erro "nome de unidade inválido: '$un' (ex.: UBS_CENTRO)"; return 1; } ;;
  esac
  command -v python3 >/dev/null || { erro "python3 é necessário para os agentes"; return 1; }
  [ -f "$AGT" ] || { erro "lista de agentes não encontrada ($AGT). OUVINTE=1 está ativo?"; return 1; }
  case "$sub" in
    novo)
      un="$(printf '%s' "$un" | tr 'a-z' 'A-Z')"
      [[ "$un" =~ ^[A-Z][A-Z0-9_]{1,30}$ ]] || { erro "nome de unidade inválido: '$un' (ex.: UBS_CENTRO)"; return 1; }
      grep -qE "^[[:space:]]*${un}[[:space:]]" "$AGT" && { erro "a unidade $un já tem token (revogue antes para gerar outro)"; return 1; }
      local tok; tok="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
      printf '%-14s %s   # criado em %s por %s
' "$un" "$tok" "$(date '+%d/%m/%Y %H:%M')" "$QUEM" >> "$AGT"; chmod 600 "$AGT"
      printf '%s	%s	agente-novo	%s	
' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "$un" >> "$LOG"
      local d; d="$(dominio)"
      # proxy fechada no firewall: o sinal vai pela porta dos agentes (a 443 está fechada para a UBS até o 1º sinal)
      d+="$(. "$CONF_DIR/redes-confiaveis.env" 2>/dev/null; [ "${FIREWALL_PROXY_RESTRITA:-0}" = 1 ] && printf ':%s' "${PORTA_AGENTES:-8443}")"
      echo "Agente criado para a unidade $un. Guarde o token (só aparece agora):"
      echo; echo "  $tok"; echo
      echo "Instalar na máquina da UBS:"
      echo "  Windows:  sentinela-lite-agente_setup_v<versão>_Windows.exe /VERYSILENT /SERVIDOR=https://$d /UNIDADE=$un /TOKEN=$tok"
      echo "  Linux:    sudo ./instalar-agente.sh https://$d $un $tok"
      echo "  (instaladores do agente na página Releases: https://github.com/jean2020p/sentinela-lite/releases)"
      echo "Para o sistema aceitar a unidade: <SISTEMA>_ZONAS=TODAS (ou incluir $un) no .env."
      ;;
    listar)
      python3 - "$AGT" "$EST" "${AGENTE_EXPIRA:-1800}" "$L/agentes-maquinas.json" "$L/agentes-eventos.jsonl" <<'PY'
import json, re, sys, time
from collections import deque
agt, est, exp, vin, evt = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
INTERVALO = 300   # o agente confirma a cada 5 min (mesmo sem mudar o IP)
def ler(a):
    try: return json.load(open(a))
    except Exception: return {}
e, v = ler(est), ler(vin)
uns = [m.group(1) for m in (re.match(r"^\s*([A-Z][A-Z0-9_]{1,30})\s+[0-9a-f]{64}", l) for l in open(agt)) if m]
# últimos eventos por unidade (só o final do arquivo: o suficiente para "agora")
ult_ok, ult_prob = {}, {}
try:
    for l in deque(open(evt, encoding="ascii", errors="replace"), 20000):
        try: x = json.loads(l)
        except ValueError: continue
        u, q, c = x.get("unidade", ""), int(x.get("quando", 0)), x.get("cat", "")
        if c == "AUTENTICADO": ult_ok[u] = max(ult_ok.get(u, 0), q)
        elif c in ("ALERTA", "FALHA", "IP_DIVERGENTE", "FORA_DA_JANELA"): ult_prob[u] = (q, c, x.get("det", ""))
except FileNotFoundError:
    pass
def ha(s):
    s = int(s)
    if s < 60: return f"há {s} s"
    if s < 3600: return f"há {s // 60} min"
    if s < 172800: return f"há {s // 3600} h {s % 3600 // 60:02d} min"
    return f"há {s // 86400} dias"
agora = time.time()
if not uns: print("  (nenhum agente cadastrado)")
else: print(f"  {'UNIDADE':<16} {'SITUAÇÃO':<15} {'ÚLTIMO SINAL':<22} {'IP':<22} {'AGENTE':<12} MÁQUINA")
cont = {}
for u in uns:
    x = v.get(u); x = x if isinstance(x, dict) else ({"maquina": x} if x else None)
    maq = (f"{x.get('nome', '?')} ({x['maquina'][:12]})") if x else "-"
    d = e.get(u)
    ultimo = d["ultimo"] if d else ult_ok.get(u)
    if d:
        idade = agora - d["ultimo"]
        sit = "Conectado" if idade < 2 * INTERVALO else "Atrasado"
    elif x: sit = "Sem sinal"
    else: sit = "Nunca conectou"
    p = ult_prob.get(u)
    if p and p[0] > (ultimo or 0) and agora - p[0] < 3600:
        sit = "Problema"
    cont[sit] = cont.get(sit, 0) + 1
    ver = (d or {}).get("versao") or ("1.1.0 ou ant." if d else "-")
    sinal = (time.strftime("%d/%m %H:%M", time.localtime(ultimo)) + " " + ha(agora - ultimo)) if ultimo else "nunca"
    print(f"  {u:<16} {sit:<15} {sinal:<22} {(d or {}).get('ip', '-'):<22} {ver:<12} {maq}")
    if sit == "Problema":
        print(f"  {'':<16} -> {p[1]} {ha(agora - p[0])}: {p[2]}")
if uns:
    print()
    print("  " + ", ".join(f"{n} {s.lower()}" for s, n in sorted(cont.items())))
    print(f"  Conectado: sinal nos últimos {2 * INTERVALO // 60} min. Atrasado: o IP continua liberado até {exp // 60} min sem sinal.")
    print("  Sem sinal: o IP já saiu da zona. Problema: recusa recente (token errado, outra máquina, relógio). Detalhes: agentes-eventos.jsonl")
PY
      ;;
    desvincular)   # a UBS trocou de computador: o próximo sinal vincula a máquina nova
      un="$(printf '%s' "$un" | tr 'a-z' 'A-Z')"
      ( flock 9
        python3 - "$L/agentes-maquinas.json" "$un" <<'PY'
import json, sys
try: v = json.load(open(sys.argv[1]))
except Exception: v = {}
v.pop(sys.argv[2], None); json.dump(v, open(sys.argv[1], "w"))
PY
      ) 9>"$L/.trava"
      printf '%s\tDESVINCULADO\t%s\tpor %s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$un" "$QUEM" >> "$L/agentes.log"
      echo "OK: $un desvinculada; o próximo sinal válido vincula a máquina nova." ;;
    revogar)
      un="$(printf '%s' "$un" | tr 'a-z' 'A-Z')"
      grep -qE "^[[:space:]]*${un}[[:space:]]" "$AGT" || { erro "unidade $un não cadastrada"; return 1; }
      (
        flock 9
        sed -i -E "/^[[:space:]]*${un}[[:space:]]/d" "$AGT"
        python3 - "$EST" "$un" <<'PY'
import json, sys
try: e = json.load(open(sys.argv[1]))
except Exception: e = {}
e.pop(sys.argv[2], None); json.dump(e, open(sys.argv[1], "w"))
PY
        python3 - "$L/agentes-maquinas.json" "$un" <<'PY'
import json, sys
try: v = json.load(open(sys.argv[1]))
except Exception: v = {}
v.pop(sys.argv[2], None); json.dump(v, open(sys.argv[1], "w"))
PY
        sed -i -E "/^[^#].*[[:space:]]$un;/d" "$DIN"
        nginx -t >/dev/null 2>&1 && { systemctl reload nginx 2>/dev/null || nginx -s reload; }
        [ -x "$CONF_DIR/redes-confiaveis.sh" ] && "$CONF_DIR/redes-confiaveis.sh" aplicar --automatico >/dev/null 2>&1
      ) 9>"$L/.trava"
      printf '%s	%s	agente-revogado	%s	
' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "$un" >> "$LOG"
      printf '%s	REVOGADO	%s	por %s
' "$(date '+%d/%m/%Y %H:%M:%S')" "$un" "$QUEM" >> "$L/agentes.log"
      echo "OK: agente $un revogado; o IP dele saiu da lista e o nginx foi recarregado."
      ;;
    *) erro "use: agente novo <UNIDADE> | agente listar | agente revogar <UNIDADE> | agente desvincular <UNIDADE>" ;;
  esac
}

# ---- configuração pelo painel administrativo (painel.env) ---------------------------
# O painel grava hosts, clientes, rede interna e os recursos de ligar/desligar no
# painel.env, que vale por cima do .env. Aplicar = validar numa cópia, guardar a anterior
# e reinstalar pelo caminho de sempre (backup e reversão automática). Mudança que pode
# cortar o acesso do administrador volta sozinha se não for confirmada a tempo.
SL=/etc/sentinela-lite; PAC=/usr/local/lib/sentinela-lite/pacote; PENV="$SL/painel.env"
# chaves que o painel pode configurar (o resto, como pastas e portas internas, fica no .env)
RX_CHAVE='^(SISTEMAS|CLIENTES|IPS_LIBERADOS|USAR_CLOUDFLARE|LETSENCRYPT_EMAIL|TITULO|SUBTITULO|ORG_NOME|ORG_SETOR|RESPONSAVEL|APENAS_DOMINIO|HTTP2|TLS_SESSION_TICKETS|TLS_EARLY_DATA|LIMITE_REQ_POR_SEGUNDO|LIMITE_REQ_RAJADA|LIMITE_CONEXOES_POR_IP|TEMPO_LIMITE_CLIENTE|OCULTAR_ERROS_DO_SISTEMA|OUVINTE|AGENTE_EXPIRA|AUTOBLOQUEIO|AUTOBLOQUEIO_LIMITE|AUTOBLOQUEIO_HORAS|FIREWALL_RESTRITO|IPS_GESTAO|PORTAS_PUBLICAS|FIREWALL_PROXY_RESTRITA|PORTA_AGENTES|GEOBLOQUEIO|GEO_PAISES|PAINEL_EXTERNO|[A-Z][A-Z0-9_]{0,30}_(ATIVO|NOME|DOMINIO|UPSTREAM|SSL|SSL_CERT|SSL_KEY|ROTAS_RESTRITAS|PROTEGER_GRAPHQL_RESET|ZONAS|PORTA|CLIENTE|IPS_LIBERADOS))$'
FORA_DO_PAINEL='^(OUVINTE_PORTA|INSPECAO_PORTA|PAINEL|PAINEL_(?!DOMINIO$|EXTERNO$|SSL$|SSL_CERT$|SSL_KEY$)[A-Z0-9_]*)$'   # do painel, só o acesso de fora (domínio e certificado)
com_trava_config() { ( flock -w 5 7 || { echo "ERRO: outra aplicação de configuração está em andamento; aguarde." >&2; exit 1; }; "$@" ) 7>"$SL/.trava-config"; }
_config_instalar() { # gera e instala com o .env + painel.env atuais (a instalação tem backup e reversão própria)
  (cd "$PAC" && ./gerar.sh "$SL/sentinela.env" >"$SL/ultima-geracao.log" 2>&1) || return 1
  (cd "$PAC/saida/linux" && ENV_ORIGEM="$SL/sentinela.env" ./instalar.sh >"$SL/ultima-instalacao.log" 2>&1)
}
cmd_config() {
  local sub="${1:-situacao}" arg="${2:-}"
  case "$sub" in
    mostrar)   # valores efetivos (.env + painel.env) das chaves que o painel configura
      python3 - "$SL/sentinela.env" "$PENV" "$RX_CHAVE" "$FORA_DO_PAINEL" <<'PY'
import re, sys
v, origem = {}, {}
for arq, de in ((sys.argv[1], "env"), (sys.argv[2], "painel")):
    try:
        for l in open(arq, encoding="utf-8"):
            m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$", l.rstrip("\r\n"))
            if m:
                v[m.group(1)] = m.group(2).strip().strip('"'); origem[m.group(1)] = de
    except OSError:
        pass
rx, fora = re.compile(sys.argv[3]), re.compile(sys.argv[4])
for k in sorted(v):
    if rx.match(k) and not fora.match(k):
        print(f"{k}={v[k]}")
# o .env sozinho (sem o painel.env): o painel grava no painel.env só o que difere dele
base = {}
try:
    for l in open(sys.argv[1], encoding="utf-8"):
        m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$", l.rstrip("\r\n"))
        if m:
            base[m.group(1)] = m.group(2).strip().strip('"')
except OSError:
    pass
for k in sorted(base):
    if rx.match(k) and not fora.match(k):
        print(f"#ENV {k}={base[k]}")
PY
      ;;
    situacao)
      if [ -f "$SL/pendente" ]; then sed -n 's/^ID=/PENDENTE /p; s/^ATE=/ATE /p' "$SL/pendente"
      else echo "NADA PENDENTE"; fi
      [ -x "$PAC/gerar.sh" ] && echo "GERADOR $PAC" || echo "GERADOR AUSENTE"
      ;;
    aplicar)
      [ -f "$SL/sentinela.env" ] && [ -x "$PAC/gerar.sh" ] || { erro "o gerador não está guardado neste servidor ($PAC); reinstale a versão 1.2.0 ou mais nova"; return 1; }
      [ -f "$arg" ] || { erro "arquivo da configuração não encontrado: $arg"; return 1; }
      [ ! -f "$SL/pendente" ] || { erro "há uma configuração esperando confirmação; confirme ou reverta antes"; return 1; }
      local t tst id seg="${CONFIRMAR_EM:-0}"
      t="$(mktemp)"
      printf '# Configuração feita pelo painel administrativo (vale por cima do .env). Gerado: não edite à mão.\n# %s por %s\n' \
        "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" > "$t"
      if ! python3 - "$arg" "$RX_CHAVE" "$FORA_DO_PAINEL" >> "$t" <<'PY'
import re, sys
rx, fora = re.compile(sys.argv[2]), re.compile(sys.argv[3])
ok, vistos = True, set()
for n, l in enumerate(open(sys.argv[1], encoding="utf-8"), 1):
    l = l.rstrip("\r\n")
    if not l.strip() or l.lstrip().startswith("#"):
        continue
    m = re.match(r"^([A-Z_][A-Z0-9_]*)=(.*)$", l)
    if not m:
        print(f"ERRO: linha {n} inválida", file=sys.stderr); ok = False; continue
    k, v = m.groups()
    if not rx.match(k) or fora.match(k):
        print(f"ERRO: {k} não pode ser configurada pelo painel (fica no .env)", file=sys.stderr); ok = False; continue
    if re.search(r'[\x00-\x1f\x7f"`$\\]', v) or len(v) > 2000:
        print(f"ERRO: valor inválido em {k}", file=sys.stderr); ok = False; continue
    if k in vistos:
        print(f"ERRO: {k} repetida", file=sys.stderr); ok = False; continue
    vistos.add(k); print(f"{k}={v}")
sys.exit(0 if ok else 1)
PY
      then rm -f "$t"; erro "configuração recusada (veja acima); nada foi alterado"; return 1; fi
      # 1) valida numa cópia do gerador: se não passar, nada muda
      tst="$(mktemp -d)"; cp -r "$PAC"/. "$tst/"; rm -rf "$tst/saida"
      if ! (cd "$tst" && AR_PAINEL_ENV="$t" ./gerar.sh "$SL/sentinela.env" >"$tst/gerar.log" 2>&1); then
        erro "a configuração não passou na validação: $(grep -m1 '^ERRO' "$tst/gerar.log" | sed 's/^ERRO: //')"
        rm -rf "$tst" "$t"; return 1
      fi
      rm -rf "$tst"
      # 2) guarda a anterior e aplica pelo caminho da instalação
      id="$(date +%Y%m%d%H%M%S)"; mkdir -p "$SL/historico"
      if [ -f "$PENV" ]; then cp -a "$PENV" "$SL/historico/painel-$id.env"; else : > "$SL/historico/painel-$id.env"; fi
      install -m 640 "$t" "$PENV"; rm -f "$t"
      if ! _config_instalar; then
        if [ -s "$SL/historico/painel-$id.env" ]; then cp -a "$SL/historico/painel-$id.env" "$PENV"; else rm -f "$PENV"; fi
        erro "a instalação recusou a configuração nova (nginx); a anterior continua valendo. Detalhe: $(grep -m1 -E 'ERRO|recus' "$SL/ultima-instalacao.log" 2>/dev/null)"
        return 1
      fi
      ls -1 "$SL"/historico/painel-*.env 2>/dev/null | sort | head -n -30 | xargs -r rm -f   # guarda as 30 últimas
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "config-aplicada" "$id" "" >> "$LOG"
      if [[ "$seg" =~ ^[0-9]+$ ]] && [ "$seg" -gt 0 ]; then
        # mudança que pode cortar o acesso: volta sozinha se não for confirmada a tempo
        printf 'ID=%s\nATE=%s\n' "$id" "$(( $(date +%s) + seg ))" > "$SL/pendente"
        systemd-run --unit="sentinela-config-$id" --on-active="${seg}s" /usr/local/sbin/acesso-restrito config reverter "$id" >/dev/null 2>&1 \
          || echo "AVISO: não consegui agendar a reversão automática (systemd-run)."
        echo "PENDENTE $id $(( $(date +%s) + seg ))"
      fi
      echo "OK: configuração aplicada ($id)."
      ;;
    confirmar)
      [ -f "$SL/pendente" ] || { erro "nenhuma configuração esperando confirmação"; return 1; }
      local pid; pid="$(sed -n 's/^ID=//p' "$SL/pendente")"
      [ "$arg" = "$pid" ] || { erro "a configuração esperando confirmação é a $pid"; return 1; }
      systemctl stop "sentinela-config-$pid.timer" "sentinela-config-$pid.service" >/dev/null 2>&1
      rm -f "$SL/pendente"
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "config-confirmada" "$pid" "" >> "$LOG"
      echo "OK: configuração $pid mantida." ;;
    reverter)
      [[ "$arg" =~ ^[0-9]{14}$ ]] && [ -f "$SL/historico/painel-$arg.env" ] || { erro "versão $arg não encontrada no histórico"; return 1; }
      if [ -s "$SL/historico/painel-$arg.env" ]; then install -m 640 "$SL/historico/painel-$arg.env" "$PENV"; else rm -f "$PENV"; fi
      _config_instalar || { erro "não consegui reinstalar a configuração anterior; veja $SL/ultima-instalacao.log"; return 1; }
      if [ -f "$SL/pendente" ] && grep -qx "ID=$arg" "$SL/pendente"; then rm -f "$SL/pendente"; fi
      systemctl stop "sentinela-config-$arg.timer" >/dev/null 2>&1
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "config-revertida" "$arg" "" >> "$LOG"
      echo "OK: configuração anterior à $arg restaurada." ;;
    *) erro "use: config mostrar | config situacao | config aplicar <arquivo> [--confirmar-em <segundos>] | config confirmar <id> | config reverter <id>" ;;
  esac
}

# ---- backups (tela Backups do painel) ------------------------------------------------
# Sistemas (e-SUS, SAIS): o "original" é como estavam antes do Sentinela; os outros, guardados
# depois (instalação, a pedido, antes de cada ajuste). Restaurar um deles: o script do sistema
# guarda o estado atual antes e espera o sistema voltar a responder.
# Sentinela: .env, configuração do painel, listas, páginas próprias e contas do painel. O pacote
# de migração (exportar/importar) leva tudo isso, cifrado com senha, para outro servidor.
# Restaurar o Sentinela roda em segundo plano (systemd-run): a instalação pode reiniciar o painel,
# que é quem pediu. A situação fica em $AR_BACKUPS/sentinela/restauracao.txt (listar mostra).
SBK="$AR_BACKUPS/sentinela-backup.py"; PDADOS_BK=/var/lib/sentinela-painel
# hora oficial (última medição do diagnóstico): datas dos backups certas mesmo com o relógio errado
SENTINELA_DESVIO="$(awk 'NR==1 && $1 ~ /^-?[0-9]+$/ {print $1}' "$CONF_DIR/listas/.hora-oficial" 2>/dev/null)"
export SENTINELA_DESVIO="${SENTINELA_DESVIO:-0}"
_bk_versao() { sed -n 's/^VERSAO=//p' "$CONF_DIR/versao.env" 2>/dev/null | head -1; }
_bk_guardar_sentinela() { # motivo -> imprime a pasta
  python3 "$SBK" guardar-sentinela "$AR_BACKUPS" "$1" "$SL/sentinela.env" "$PENV" "$CONF_DIR/listas" "$CONF_DIR/extras" \
    "$PDADOS_BK" "$(_bk_versao)" | tail -1
}
_bk_situacao() { # estado nome mensagem
  mkdir -p "$AR_BACKUPS/sentinela"
  printf 'estado=%s\nquando=%s\nnome=%s\nmensagem=%s\n' "$1" "$(date '+%d/%m/%Y %H:%M:%S')" "$2" "$3" > "$AR_BACKUPS/sentinela/restauracao.txt"
}
_bk_restaurar_agora() { # nome (roda destacado do painel)
  local n="$1" antes out det
  antes="$(_bk_guardar_sentinela antes-de-restaurar)" || { _bk_situacao erro "$n" "não consegui guardar o estado atual; nada foi alterado"; return 1; }
  if ! out="$(python3 "$SBK" restaurar-sentinela "$AR_BACKUPS" "$n" "$SL/sentinela.env" "$PENV" "$CONF_DIR/listas" "$CONF_DIR/extras" "$PDADOS_BK")"; then
    _bk_situacao erro "$n" "$(printf '%s' "$out" | sed -n 's/^ERRO: //p' | head -1)"; return 1
  fi
  [ -d "$PDADOS_BK/restaurar" ] && chown -R sentinela-painel:sentinela-painel "$PDADOS_BK/restaurar" 2>/dev/null
  if ! _config_instalar; then
    det="$(grep -m1 -E 'ERRO|recus' "$SL/ultima-instalacao.log" "$SL/ultima-geracao.log" 2>/dev/null | sed 's/^[^:]*://')"
    python3 "$SBK" restaurar-sentinela "$AR_BACKUPS" "$(basename "$antes")" "$SL/sentinela.env" "$PENV" "$CONF_DIR/listas" \
      "$CONF_DIR/extras" "$PDADOS_BK" >/dev/null 2>&1
    rm -rf "$PDADOS_BK/restaurar"; _config_instalar >/dev/null 2>&1
    _bk_situacao erro "$n" "a configuração do backup não pôde ser aplicada; o Sentinela continua como estava. ${det}"
    return 1
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%d/%m/%Y %H:%M:%S')" "$QUEM" "backup-restaurado" "$n" "" >> "$LOG"
  _bk_situacao ok "$n" "Sentinela restaurado. Para desfazer, restaure o backup $(basename "$antes")."
  if printf '%s' "$out" | grep -q '^PAINEL=1'; then systemctl restart sentinela-painel >/dev/null 2>&1 || true; fi
  return 0
}
_bk_restaurar_sentinela() { # nome -> agenda em segundo plano
  local n="$1"
  [ -f "$AR_BACKUPS/sentinela/$n/sentinela.env" ] || { erro "backup do Sentinela não encontrado: $n"; return 1; }
  [ -f "$SL/sentinela.env" ] && [ -x "$PAC/gerar.sh" ] || { erro "o gerador não está guardado neste servidor ($PAC); reinstale a versão 1.2.0 ou mais nova"; return 1; }
  _bk_situacao andamento "$n" "restaurando (leva alguns minutos; o painel pode reiniciar)"
  if systemd-run --unit="sentinela-restaurar-$(date +%s)" --collect --setenv=AR_QUEM="$QUEM" \
       /usr/local/sbin/acesso-restrito backups _restaurar sentinela "$n" >/dev/null 2>&1; then
    echo "OK: restauração do Sentinela iniciada ($n). Acompanhe em Backups (leva alguns minutos)."
  else
    _bk_restaurar_agora "$n" && echo "OK: Sentinela restaurado ($n)." || { erro "$(sed -n 's/^mensagem=//p' "$AR_BACKUPS/sentinela/restauracao.txt")"; return 1; }
  fi
}
cmd_backups() {
  local sub="${1:-listar}" s="${2:-}" n="${3:-}" d out x
  [ -f "$SBK" ] || { erro "$SBK não encontrado (reinstale a versão 1.2.0 ou mais nova)"; return 1; }
  case "$sub" in
    listar) python3 "$SBK" listar "$AR_BACKUPS" ;;
    guardar)
      case "$s" in
        esus|sais) [ -x "$AR_BACKUPS/$s-preparar.sh" ] || { erro "$AR_BACKUPS/$s-preparar.sh não encontrado (reinstale)"; return 1; }
                   "$AR_BACKUPS/$s-preparar.sh" guardar ;;
        sentinela) d="$(_bk_guardar_sentinela manual)" && [ -d "$d" ] || { erro "não consegui guardar o backup do Sentinela"; return 1; }
                   echo "OK: configuração do Sentinela guardada em $d" ;;
        *) erro "use: backups guardar esus|sais|sentinela"; return 1 ;;
      esac ;;
    restaurar|_restaurar)
      [[ "$n" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] || { erro "nome de backup inválido"; return 1; }
      case "$s" in
        esus|sais) [ -f "$AR_BACKUPS/$s/$n/info.txt" ] || { erro "backup não encontrado: $s $n"; return 1; }
                   "$AR_BACKUPS/$s-preparar.sh" reverter "$n" ;;
        sentinela) if [ "$sub" = _restaurar ]; then _bk_restaurar_agora "$n"; else _bk_restaurar_sentinela "$n"; fi ;;
        *) erro "use: backups restaurar esus|sais|sentinela <nome>"; return 1 ;;
      esac ;;
    exportar)   # <arquivo-com-a-senha> <arquivo-de-saida>
      [ -f "$s" ] && [ -n "$n" ] || { erro "use: backups exportar <arquivo-com-a-senha> <arquivo-de-saida>"; return 1; }
      for x in esus sais; do [ -x "$AR_BACKUPS/$x-preparar.sh" ] && "$AR_BACKUPS/$x-preparar.sh" guardar migracao >/dev/null 2>&1; done
      d="$(_bk_guardar_sentinela migracao)" && [ -d "$d" ] || { erro "não consegui guardar o backup do Sentinela"; return 1; }
      python3 "$SBK" exportar "$AR_BACKUPS" "$s" "$n" "$d" ;;
    importar)   # <arquivo-com-a-senha> <pacote>
      [ -f "$s" ] && [ -f "$n" ] || { erro "use: backups importar <arquivo-com-a-senha> <pacote.slmig>"; return 1; }
      out="$(python3 "$SBK" importar "$AR_BACKUPS" "$s" "$n")" || { echo "$out"; return 1; }
      echo "$out"
      _bk_restaurar_sentinela "$(printf '%s' "$out" | sed -n 's/^NOME=//p' | head -1)" ;;
    *) erro "use: backups listar | guardar esus|sais|sentinela | restaurar esus|sais|sentinela <nome> | exportar <senha> <saida> | importar <senha> <pacote>"; return 1 ;;
  esac
}

# ---- restaurar (o mesmo que o restaurador do Windows) -------------------------------
# sudo acesso-restrito restaurar             lista os backups do Sentinela e pergunta qual
# sudo acesso-restrito restaurar --ultimo    a desinstalação mais recente
# sudo acesso-restrito restaurar <nome>      um backup da lista
# Guarda o estado atual antes ("antes-de-restaurar"), restaura, reaplica e, se a configuração não
# subir, volta sozinho ao que estava. Na hora (não em segundo plano): quem pede é o administrador.
_bk_rotulo() { # nome -> "DD/MM/AAAA HH:MM  motivo"
  local n="$1" m
  m="${n:16}"
  case "$m" in
    manual*) m="guardado a pedido" ;;
    antes-de-restaurar*) m="estado de antes de uma restauração" ;;
    desinstalacao*) m="desinstalação" ;;
    migracao*) m="feito para o pacote de migração" ;;
    importado*) m="importado de outro servidor" ;;
    "") m="sem motivo" ;;
    *) m="${m//-/ }" ;;
  esac
  printf '%s/%s/%s %s:%s  %s' "${n:6:2}" "${n:4:2}" "${n:0:4}" "${n:9:2}" "${n:11:2}" "$m"
}
cmd_restaurar() {
  local b="$AR_BACKUPS/sentinela" n esc i r nomes=()
  [ "$(id -u)" = 0 ] || { erro "execute como root: sudo acesso-restrito restaurar"; return 1; }
  [ -f "$SBK" ] || { erro "$SBK não encontrado (reinstale)"; return 1; }
  [ -f "$SL/sentinela.env" ] && [ -x "$PAC/gerar.sh" ] || { erro "o Sentinela Lite não está instalado por completo; instale e rode de novo"; return 1; }
  while IFS= read -r n; do [ -f "$b/$n/sentinela.env" ] && [ -f "$b/$n/info.txt" ] && nomes+=("$n"); done \
    < <(ls -1 "$b" 2>/dev/null | grep -E '^[0-9]{8}-[0-9]{6}' | sort -r)
  [ ${#nomes[@]} -gt 0 ] || { erro "nenhum backup do Sentinela em $b"; return 1; }
  case "${1:-}" in
    --ultimo) n="$(printf '%s\n' "${nomes[@]}" | grep -m1 -- '-desinstalacao' || true)"
              [ -n "$n" ] || { erro "nenhum backup de desinstalação em $b"; return 1; } ;;
    "") [ -t 0 ] || { erro "use: acesso-restrito restaurar <nome> | --ultimo"; return 1; }
        echo "Backups do Sentinela (mais recente primeiro):"
        for i in "${!nomes[@]}"; do printf '  %2d) %s   (%s)\n' $((i + 1)) "$(_bk_rotulo "${nomes[$i]}")" "${nomes[$i]}"; done
        read -r -p "Número do backup a restaurar (Enter cancela): " esc
        [[ "$esc" =~ ^[0-9]+$ ]] && [ "$esc" -ge 1 ] && [ "$esc" -le ${#nomes[@]} ] || { echo "Cancelado. Nada foi alterado."; return 1; }
        n="${nomes[$((esc - 1))]}"
        echo
        echo "Restaurar: $(_bk_rotulo "$n")"
        echo "O estado atual é guardado antes (dá para voltar a ele por aqui ou pela tela Backups do painel)."
        echo "O e-SUS e o SAIS não são alterados por aqui."
        read -r -p "Confirma? [s/N] " r
        [[ "$r" =~ ^[sS] ]] || { echo "Cancelado. Nada foi alterado."; return 1; } ;;
    *) n="$1"; printf '%s\n' "${nomes[@]}" | grep -qxF -- "$n" || { erro "backup não encontrado: $n"; return 1; } ;;
  esac
  echo "Restaurando $n (leva alguns minutos: a configuração é reaplicada)..."
  if _bk_restaurar_agora "$n"; then
    echo "OK: $(sed -n 's/^mensagem=//p' "$b/restauracao.txt")"
  else
    erro "restauração não concluída: $(sed -n 's/^mensagem=//p' "$b/restauracao.txt")"; return 1
  fi
}

# ---- autodiagnóstico da máquina principal ------------------------------------------
# Confere se tudo o que foi instalado consegue rodar. --registrar: grava em
# /var/log/nginx-acesso-restrito-diagnostico.log e avisa no journal (logger) se houver problema.
cmd_diagnostico() {
  local reg=0 rapido=0 erros=0 avisos=0 saida="" k v f d c dias up tmo=10
  [ "${1:-}" = --registrar ] && reg=1
  [ "${1:-}" = --rapido ] && { rapido=1; tmo=3; }   # saúde para o painel: sem internet, respostas curtas
  [ -f "$CONF_DIR/instalacao.env" ] && . "$CONF_DIR/instalacao.env"
  r() { saida+="[$1] $2"$'\n'; echo "[$1] $2"; [ "$1" = ERRO ] && erros=$((erros+1)); [ "$1" = AVISO ] && avisos=$((avisos+1)); return 0; }
  echo "== Diagnóstico da máquina principal ($(date '+%d/%m/%Y %H:%M:%S')) =="
  if [ -f "$CONF_DIR/versao.env" ]; then
    v="$(sed -n 's/^VERSAO=//p' "$CONF_DIR/versao.env")"; k="$(sed -n 's/^VERSAO_ANTERIOR=//p' "$CONF_DIR/versao.env")"
    c="$(sed -n 's/^INSTALACAO=//p' "$CONF_DIR/versao.env")"; d="$(sed -n 's/^INSTALADO_EM=//p' "$CONF_DIR/versao.env")"
    case "$c" in nova) c="instalação nova" ;; reinstalacao) c="reinstalação" ;; atualizacao) c="atualização da $k" ;; downgrade) c="voltou da $k" ;; esac
    r OK "Sentinela Lite $v ($c em $d)"
  else r AVISO "versão instalada desconhecida (instalada pela 1.0.0; reinstale para registrar)"; fi
  if nginx -t >/dev/null 2>&1; then r OK "configuração do nginx válida"; else r ERRO "nginx -t FALHOU: $(nginx -t 2>&1 | grep -m1 emerg)"; fi
  if systemctl is-active --quiet nginx; then r OK "nginx em execução"; else r ERRO "nginx PARADO (systemctl status nginx)"; fi
  local DL=/var/log/nginx-acesso-restrito-diagnostico.log
  if [ "$rapido" = 0 ]; then
    if "$CONF_DIR/verificar-nginx.sh" >/dev/null 2>&1; then r OK "nginx sem vulnerabilidades conhecidas"; else r ERRO "nginx com vulnerabilidade conhecida: $CONF_DIR/verificar-nginx.sh"; fi
  elif [ -f "$DL" ]; then
    # o que precisa de internet (avisos do nginx.org) vem do diagnóstico diário
    local ultimo idade; ultimo="$(awk '/^== [0-9]/{b=""} {b=b $0 "\n"} END{printf "%s", b}' "$DL")"
    idade=$(( ( $(date +%s) - $(stat -c %Y "$DL") ) / 3600 ))
    if [ "$idade" -gt 26 ]; then r AVISO "o diagnóstico diário não roda há $idade h: systemctl status acesso-restrito-verificar.timer"
    else r OK "diagnóstico diário em dia ($(printf '%s' "$ultimo" | sed -n '1s/^== //p'))"; fi
    if printf '%s' "$ultimo" | grep -q 'nginx com vulnerabilidade'; then r ERRO "nginx com vulnerabilidade conhecida (diagnóstico diário): atualize o nginx"
    else r OK "nginx sem vulnerabilidades conhecidas (diagnóstico diário)"; fi
  else r AVISO "o diagnóstico diário ainda não rodou (roda sozinho todo dia)"; fi
  for f in "$CONF_DIR"/sistemas/*.conf "$CONF_DIR"/painel/*.conf; do
    [ -f "$f" ] || continue
    grep -q 'ssl_certificate' "$f" || continue   # o painel pela rede interna é HTTP (conferido abaixo)
    d="$(grep -m1 -oE 'server_name [^_][^;]*' "$f" | awk '{print $2}')"
    c="$(sed -n 's/^[[:space:]]*ssl_certificate[[:space:]]\{1,\}\([^;]*\);.*/\1/p' "$f" | head -1)"
    if [ -n "$c" ] && [ -r "$c" ]; then
      dias=$(( ( $(date -d "$(openssl x509 -enddate -noout -in "$c" | cut -d= -f2)" +%s) - $(date +%s) ) / 86400 ))
      emissor="$(openssl x509 -noout -issuer -nameopt RFC2253 -in "$c" 2>/dev/null | cut -d= -f2-)"
      titular="$(openssl x509 -noout -subject -nameopt RFC2253 -in "$c" 2>/dev/null | cut -d= -f2-)"
      if [ -n "$emissor" ] && [ "$emissor" = "$titular" ]; then   # emitido por ele mesmo = provisório
        r ERRO "certificado de $d é PROVISÓRIO (o navegador mostra 'não seguro'): emita o Let's Encrypt com sudo $CONF_DIR/letsencrypt.sh (domínio apontando para este servidor e porta 80 aberta)"
      elif [ "$dias" -lt 15 ]; then r ERRO "certificado de $d vence em $dias dia(s)"; elif [ "$dias" -lt 30 ]; then r AVISO "certificado de $d vence em $dias dias"; else r OK "certificado de $d válido por $dias dias"; fi
    else r ERRO "certificado de $d não encontrado ($c)"; fi
    up="$(grep -m1 -oE 'proxy_pass https?://[^;]+' "$f" | grep -v "127.0.0.1:${INSPECAO_PORTA:-18089}" | awk '{print $2}')"
    [ -z "$up" ] && up="$(grep -oE 'proxy_pass https?://[^;]+' "$f" | grep -v "127.0.0.1:${INSPECAO_PORTA:-18089}" | head -1 | awk '{print $2}')"
    c="$(curl -sk -m "$tmo" -o /dev/null -w '%{http_code}' "$up/" 2>/dev/null)"
    if [ -n "$c" ] && [ "$c" != 000 ]; then r OK "sistema de $d responde ($up, HTTP $c)"; else r ERRO "sistema de $d NÃO responde em $up (serviço parado?)"; fi
  done
  if [ "${BLOQUEAR_ACESSO_DIRETO:-1}" = 1 ] && grep -qs '[0-9]' "$CONF_DIR/portas-internas.conf"; then   # sem sistema: nada a fechar
    nft list table inet acesso_restrito >/dev/null 2>&1 && r OK "portas internas fechadas para fora ($(paste -sd' ' "$CONF_DIR/portas-internas.conf"))" || r ERRO "regra que fecha as portas internas NÃO está ativa (a proxy pode ser contornada)"
  fi
  if [ "${CONFINAR_NGINX:-1}" = 1 ]; then
    [ "$(systemctl show nginx -p NoNewPrivileges --value 2>/dev/null)" = yes ] && r OK "nginx confinado (systemd)" || r AVISO "confinamento do nginx inativo"
  fi
  if [ "${ATUALIZACAO_AUTOMATICA:-1}" = 1 ] && command -v apt-get >/dev/null; then
    [ -f /etc/apt/apt.conf.d/52acesso-restrito-nginx ] && systemctl is-enabled --quiet apt-daily-upgrade.timer 2>/dev/null && r OK "atualização automática do nginx ativa" || r AVISO "atualização automática do nginx inativa"
  fi
  if [ "${OUVINTE:-0}" = 1 ]; then
    command -v python3 >/dev/null || r ERRO "python3 ausente (o ouvinte precisa dele)"
    c="$(curl -s -m "$tmo" -o /dev/null -w '%{http_code}' "http://127.0.0.1:${OUVINTE_PORTA:-18090}/__ar/sinal" 2>/dev/null)"
    systemctl is-active --quiet acesso-restrito-ouvinte && [ "$c" = 404 ] && r OK "ouvinte dos agentes em execução (127.0.0.1:${OUVINTE_PORTA:-18090})" || r ERRO "ouvinte dos agentes PARADO ou sem resposta (systemctl status acesso-restrito-ouvinte)"
    [ "$(stat -c %a "$AGT" 2>/dev/null)" = 600 ] && r OK "tokens dos agentes protegidos (600)" || r AVISO "permissão do arquivo de tokens não é 600: chmod 600 $AGT"
  fi
  if [ "${PAINEL:-0}" = 1 ]; then
    c="$(curl -s -m "$tmo" -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PAINEL_PORTA:-18091}/estatico/painel.css" 2>/dev/null)"
    if systemctl is-active --quiet sentinela-painel && [ "$c" = 200 ]; then r OK "painel administrativo em execução (127.0.0.1:${PAINEL_PORTA:-18091})"
    else r ERRO "painel administrativo PARADO ou sem resposta (systemctl status sentinela-painel)"; fi
    c="$(curl -s -m "$tmo" -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PAINEL_PORTA_REDE:-8090}/estatico/painel.css" 2>/dev/null)"
    if [ "$c" = 200 ]; then r OK "painel abre pela rede interna (http://<IP deste servidor>:${PAINEL_PORTA_REDE:-8090})"
    else r ERRO "painel NÃO abre pela rede interna na porta ${PAINEL_PORTA_REDE:-8090} (HTTP $c)"; fi
  fi
  if [ "${FIREWALL_RESTRITO:-0}" = 1 ]; then
    nft list table inet ar_redes >/dev/null 2>&1 && r OK "firewall restrito às redes confiáveis ativo" || r ERRO "firewall restrito NÃO está ativo (FIREWALL_RESTRITO=1): $CONF_DIR/redes-confiaveis.sh aplicar"
    [ -n "${IPS_GESTAO:-}" ] || r AVISO "IPS_GESTAO vazio: defina o IP fixo da equipe de TI"
  fi
  # relógio x hora oficial (internet). Na saúde do painel (a cada minuto) vale a última medição por 6 h.
  local hc="$CONF_DIR/listas/.hora-oficial" hof="" sit
  if [ "$rapido" = 1 ] && [ -s "$hc" ] && [ $(( $(date +%s) - $(stat -c %Y "$hc" 2>/dev/null || echo 0) )) -lt 21600 ]; then hof="$(head -1 "$hc")"; fi
  if [ -z "$hof" ]; then hof="$(hora_oficial "$([ "$rapido" = 1 ] && echo 3 || echo 4)")"; printf '%s\n' "$hof" > "$hc" 2>/dev/null || true; fi
  sit="$(hora_situacao "$hof")"; r "${sit%% *}" "${sit#* }"
  if [ "${GEOBLOQUEIO:-0}" = 1 ]; then
    local db="$CONF_DIR/listas/paises.db" ida
    if [ ! -s "$db" ]; then r ERRO "bloqueio por país ligado, mas a lista de países ainda não foi baixada: ninguém está sendo bloqueado por país (systemctl status acesso-restrito-geo)"
    else
      ida=$(( ( $(date +%s) - $(stat -c %Y "$db") ) / 86400 ))
      if [ "$ida" -gt 7 ]; then r ERRO "lista de países desatualizada há $ida dias (systemctl status acesso-restrito-geo)"
      elif [ "$ida" -gt 3 ]; then r AVISO "lista de países sem atualizar há $ida dias (systemctl status acesso-restrito-geo)"
      else r OK "bloqueio por país ativo: só ${GEO_PAISES:-BR} chega aos sistemas"; fi
    fi
  fi
  if [ -f "$SL/pendente" ]; then
    local ate; ate="$(sed -n 's/^ATE=//p' "$SL/pendente")"
    r AVISO "alteração da configuração esperando confirmação até $(date -d "@${ate:-0}" '+%H:%M' 2>/dev/null): sem confirmar, volta sozinha"
  fi
  local livre; livre=$(df -Pm /var | awk 'NR==2{print $4}')
  [ "${livre:-0}" -ge 500 ] && r OK "espaço livre em /var: ${livre} MB" || r AVISO "pouco espaço livre em /var: ${livre} MB"
  local resumo="Diagnóstico: $erros erro(s), $avisos aviso(s)."; echo "== $resumo"
  if [ "$reg" = 1 ]; then
    { echo "== $(date '+%d/%m/%Y %H:%M:%S')"; printf '%s' "$saida"; echo "== $resumo"; } >> /var/log/nginx-acesso-restrito-diagnostico.log
    [ "$erros" -gt 0 ] && logger -p user.err -t nginx-acesso-restrito "$resumo Veja: sudo acesso-restrito diagnostico"
  fi
  [ "$erros" = 0 ]
}

# lista das unidades SEM os tokens: o painel lê esta (agentes.conf é só do root)
publicar_unidades() {
  [ -f "$AGT" ] || return 0
  sed -E 's/[0-9a-f]{64}/-/g' "$AGT" > "$L/agentes-unidades.conf.tmp" && mv -f "$L/agentes-unidades.conf.tmp" "$L/agentes-unidades.conf"
  if getent group sentinela-painel >/dev/null 2>&1; then chgrp sentinela-painel "$L/agentes-unidades.conf"; chmod 640 "$L/agentes-unidades.conf"; fi
  return 0
}

menu() {
  local op ip z c
  while true; do
    echo; echo "== Sentinela Lite: zonas de segurança, bloqueios e agentes =="
    echo " 1) Consultar um IP               2) Liberar IP de uma unidade (zona)"
    echo " 3) Bloquear IP                   4) Remover (desbloquear/desliberar) IP"
    echo " 5) Listar tudo                   6) Criar agente para uma UBS (token)"
    echo " 7) Ver agentes das UBS           8) Verificar se está tudo certo"
    echo " 9) Ver bloqueios (e reverter falso positivo)"
    echo " 0) Sair"
    read -r -p "Digite o número da opção e Enter: " op || return 0
    case "$op" in
      6) read -r -p "Nome da unidade (ex.: UBS_CENTRO): " z; cmd_agente novo "$z" || true ;;
      7) cmd_agente listar "" || true ;;
      8) cmd_diagnostico || true ;;
      1) read -r -p "IP: " ip; cmd_consultar "$ip" ;;
      2) read -r -p "IP ou faixa (ex.: 200.10.20.30 ou 200.10.20.0/24): " ip
         read -r -p "Zona (ex.: UBS_CENTRO): " z; read -r -p "Comentário (opcional): " c; com_trava cmd_liberar "$ip" "$z" "$c" ;;
      3) read -r -p "IP ou faixa: " ip; read -r -p "Motivo: " c; com_trava cmd_bloquear "$ip" "$c" ;;
      4) read -r -p "IP ou faixa: " ip; com_trava cmd_remover "$ip" ;;
      5) cmd_listar ;;
      9) cmd_bloqueios
         read -r -p "Desbloquear algum? IP (Enter = não): " ip
         if [ -n "$ip" ]; then
           read -r -p "Foi engano (falso positivo: o automático não bloqueia mais)? [s/N] " c
           case "$c" in s|S|sim|SIM) FALSO_POSITIVO=1 com_trava cmd_desbloquear "$ip" ;; *) com_trava cmd_desbloquear "$ip" ;; esac
         fi ;;
      0|q|sair) return 0 ;;
      *) echo "Opção inválida." ;;
    esac
  done
}

# Opções (em qualquer posição): --confirmar (bloqueio de IP de agente/zona/rede interna
# sem perguntar), --expira <30m|24h|7d>, --falso-positivo, --automatico (uso do ouvinte)
CONFIRMAR=0; FALSO_POSITIVO=0; AUTOMATICO=0; EXPIRA=""; CLIENTE=""; CONFIRMAR_EM=0; SO_ZONA=0; args=(); prox=""
for a in "$@"; do
  if [ "$prox" = expira ]; then EXPIRA="$a"; prox=""; continue; fi
  if [ "$prox" = cliente ]; then CLIENTE="$a"; prox=""; continue; fi
  if [ "$prox" = confirmar_em ]; then CONFIRMAR_EM="$a"; prox=""; continue; fi
  case "$a" in
    --confirmar) CONFIRMAR=1 ;;
    --falso-positivo) FALSO_POSITIVO=1 ;;
    --automatico) AUTOMATICO=1 ;;
    --so-zona) SO_ZONA=1 ;;
    --expira) prox=expira ;;
    --expira=*) EXPIRA="${a#--expira=}" ;;
    --cliente) prox=cliente ;;
    --confirmar-em) prox=confirmar_em ;;
    --cliente=*) CLIENTE="${a#--cliente=}" ;;
    *) args+=("$a") ;;
  esac
done
set -- ${args[@]+"${args[@]}"}
# --cliente C: zonas C__<ZONA>, lista de bloqueio do cliente, unidades C__<UNIDADE>
CLIENTE="$(printf '%s' "$CLIENTE" | tr 'a-z' 'A-Z')"
if [ -n "$CLIENTE" ]; then
  [[ "$CLIENTE" =~ ^[A-Z][A-Z0-9]{1,11}$ ]] || { echo "ERRO: cliente inválido: '$CLIENTE' (ex.: ITABUNA)" >&2; exit 1; }
  [ -f "$L/bloqueados-$CLIENTE.conf" ] || { echo "ERRO: o cliente $CLIENTE não existe (inclua em CLIENTES no .env, gere e instale)." >&2; exit 1; }
  [ "$AUTOMATICO" = 0 ] || { echo "ERRO: o bloqueio automático usa só a lista geral (sem --cliente)." >&2; exit 2; }
  BLQ="$L/bloqueados-$CLIENTE.conf"
fi
# alterações nas listas: uma de cada vez (administrador, painel e bloqueio automático)
com_trava() { ( flock -w 60 8 || { echo "ERRO: outra alteração das listas está em andamento; tente de novo." >&2; exit 1; }; "$@" ) 8>"$L/.trava-listas"; }
case "${1:-}" in
  "") menu ;;
  consultar) cmd_consultar "${2:-}" ;;
  liberar)   com_trava cmd_liberar "${2:-}" "${3:-}" "${*:4}" ;;
  bloquear)  com_trava cmd_bloquear "${2:-}" "${*:3}" ;;
  remover)   com_trava cmd_remover "${2:-}" ;;
  desbloquear) com_trava cmd_desbloquear "${2:-}" ;;
  expirar)   com_trava cmd_expirar ;;
  bloqueios) cmd_bloqueios ;;
  falso-positivo) com_trava cmd_falso_positivo "${2:-listar}" "${3:-}" ;;
  listar)    cmd_listar ;;
  diagnostico) com_trava cmd_expirar >/dev/null 2>&1; cmd_diagnostico "${2:-}" ;;
  saude)     cmd_diagnostico --rapido || true ;;
  agente)    r=0; cmd_agente "${2:-listar}" "${3:-}" || r=$?; publicar_unidades; exit "$r" ;;
  painel)    # administrador do painel: roda na conta do painel (o banco é dela), nunca como root
    PNL=/usr/local/lib/sentinela-lite/painel
    case "${2:-}" in setup|criar-admin|redefinir-senha|redefinir-2fa|desbloquear|mostrar|conferir-auditoria) ;;
      *) echo "Uso: acesso-restrito painel setup|criar-admin|redefinir-senha|redefinir-2fa|desbloquear|mostrar|conferir-auditoria"; exit 1 ;; esac
    { [ -f "$PNL/sentinela-painel.py" ] && id sentinela-painel >/dev/null 2>&1; } || { echo "ERRO: o painel não está instalado (PAINEL=1 no .env e reinstale)." >&2; exit 1; }
    shift; cd /
    exec runuser -u sentinela-painel -- env PAINEL_DADOS=/var/lib/sentinela-painel SUDO_USER="${SUDO_USER:-root}" python3 "$PNL/sentinela-painel.py" "$@" ;;
  agentes)   cmd_agente listar "" ;;
  sistemas)  # e-SUS e SAIS deste servidor: detectar só lê; ajustar e reverter só a pedido (com backup)
    case "${2:-detectar}" in
      detectar) case "${3:-}" in ""|--backup) ;; *) echo "Uso: acesso-restrito sistemas detectar [--backup]"; exit 1 ;; esac
                for s in esus sais; do
                  if [ -x "$AR_BACKUPS/$s-preparar.sh" ]; then "$AR_BACKUPS/$s-preparar.sh" detectar ${3:+"$3"} 2>/dev/null || true
                  else echo "$(echo "$s" | tr a-z A-Z)_ENCONTRADO=0"; fi
                done ;;
      ajustar|reverter)
                case "${3:-}" in esus|sais) ;; *) echo "Uso: acesso-restrito sistemas ajustar|reverter esus|sais"; exit 1 ;; esac
                [ -x "$AR_BACKUPS/$3-preparar.sh" ] || { echo "ERRO: $AR_BACKUPS/$3-preparar.sh não encontrado (reinstale)." >&2; exit 1; }
                mkdir -p "$SL" 2>/dev/null
                a=aplicar; [ "$2" = reverter ] && a="reverter original"
                # shellcheck disable=SC2086
                com_trava_config "$AR_BACKUPS/$3-preparar.sh" $a ;;
      *) echo "Uso: acesso-restrito sistemas detectar [--backup] | ajustar esus|sais | reverter esus|sais"; exit 1 ;;
    esac ;;
  backups)   mkdir -p "$SL" 2>/dev/null   # tela Backups do painel (sistemas e o próprio Sentinela)
             case "${2:-listar}" in listar|exportar|importar) cmd_backups "${@:2}" ;; *) com_trava_config cmd_backups "${@:2}" ;; esac ;;
  restaurar) com_trava_config cmd_restaurar "${2:-}" ;;   # o restaurador (como no Windows)
  desinstalar)   # o desinstalador (como no Windows): roda a cópia guardada com os backups
             [ -x "$AR_BACKUPS/desinstalar.sh" ] || { echo "ERRO: $AR_BACKUPS/desinstalar.sh não encontrado (reinstale a versão nova)." >&2; exit 1; }
             exec "$AR_BACKUPS/desinstalar.sh" "${@:2}" ;;
  config)    mkdir -p "$SL" 2>/dev/null
             # só leitura não espera a trava: durante uma aplicação (minutos) o painel continua lendo
             case "${2:-situacao}" in mostrar|situacao) cmd_config "${2:-situacao}" "" ;; *) com_trava_config cmd_config "${2:-situacao}" "${3:-}" ;; esac ;;
  -h|--help|ajuda) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "Ação desconhecida: $1 (use: consultar | liberar | bloquear | desbloquear | bloqueios | remover | listar)"; exit 1 ;;
esac
