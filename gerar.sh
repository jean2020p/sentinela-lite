#!/usr/bin/env bash
# Gera as configurações do nginx (Linux e Windows) a partir de variáveis de
# ambiente ou do arquivo .env.        Uso:  ./gerar.sh [caminho/.env]
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="${1:-$DIR/.env}"
T="$DIR/templates"
SAIDA="$DIR/saida"
# versão do Sentinela Lite (o instalador grava, e reconhece atualização e downgrade)
SENTINELA_VERSAO="$(head -1 "$DIR/VERSION" 2>/dev/null | tr -d '\r ' || true)"

# ---- leitura: variável de ambiente > painel.env > .env > padrão ----------
# painel.env: a configuração feita pelo painel administrativo (ao lado do .env; no Linux
# instalado, /etc/sentinela-lite/painel.env). Vale por cima do .env e continua valendo
# com o painel desligado (PAINEL=0).
PAINEL_ENV="${AR_PAINEL_ENV:-}"
if [ -z "$PAINEL_ENV" ]; then
  if [ -f "$(dirname "$ENV_FILE")/painel.env" ]; then PAINEL_ENV="$(dirname "$ENV_FILE")/painel.env"
  elif [ -f /etc/sentinela-lite/painel.env ]; then PAINEL_ENV=/etc/sentinela-lite/painel.env; fi
fi
declare -A _ARQ=()   # num arquivo, se a variável se repete, vale a última linha
ler_env() {
  [ -f "$1" ] || return 0
  local linha
  while IFS= read -r linha || [ -n "$linha" ]; do
    linha="${linha%$'\r'}"
    if [[ "$linha" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      _ARQ["${BASH_REMATCH[1]}"]="$(printf '%s' "${BASH_REMATCH[2]}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^"*//; s/"*$//')"
    fi
  done < "$1"
}
ler_env "$ENV_FILE"
[ -z "$PAINEL_ENV" ] || ler_env "$PAINEL_ENV"
for k in "${!_ARQ[@]}"; do [ -n "${!k:-}" ] || export "$k=${_ARQ[$k]}"; done
[ -z "$PAINEL_ENV" ] || [ ! -f "$PAINEL_ENV" ] || echo "Configuração do painel: $PAINEL_ENV (vale por cima do .env)"
val() { local n="$1" p="${2:-}"; local v="${!n:-}"; printf '%s' "${v:-$p}"; }

falha() { echo "ERRO: $*" >&2; exit 1; }
exige() { [ -n "$2" ] || falha "Defina $1 (variável de ambiente ou .env)."; [[ "$2" =~ $3 ]] || falha "Valor inválido em $1: '$2'"; }
html()  { local t="$1"; t="${t//"&"/"&amp;"}"; t="${t//"<"/"&lt;"}"; t="${t//">"/"&gt;"}"; t="${t//'"'/"&quot;"}"; printf '%s' "$t"; }
troca() { local c="$1"; printf '%s' "${c//"{{$2}}"/"$3"}"; }
grava() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; }
lista() { local IFS=',; '; read -r -a _L <<< "$1"; for x in "${_L[@]}"; do [ -n "$x" ] && printf '%s\n' "$x"; done; return 0; }

RX_DOM='^[A-Za-z0-9.-]+$'
RX_UPS='^https?://[]A-Za-z0-9.:[-]+/?$'
RX_IP='^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$'
RX_ROTA='^/[A-Za-z0-9/_.-]+$'
RX_EMAIL='^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'
RX_CAMINHO='^/[A-Za-z0-9/_.-]+$'
RX_ARQ='^(/|[A-Za-z]:/)[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*$'   # certificado próprio: caminho absoluto (/... ou C:/...), sem .., engine:, // nem ; $ aspas

INSPECAO_PORTA="$(val INSPECAO_PORTA 18089)"; exige INSPECAO_PORTA "$INSPECAO_PORTA" '^[0-9]{2,5}$'
TLS_PROTOCOLOS="$(val TLS_PROTOCOLOS "TLSv1.2 TLSv1.3")"; exige TLS_PROTOCOLOS "$TLS_PROTOCOLOS" '^TLSv1.[23]( TLSv1.3)?$'
LE_EMAIL="$(val LETSENCRYPT_EMAIL)"
# tudo que vai para arquivos lidos como root (letsencrypt.conf, instalar.env) ou para o
# nginx é validado aqui: nada de $( ), aspas, ; ou quebra de linha
[ -z "$LE_EMAIL" ] || exige LETSENCRYPT_EMAIL "$LE_EMAIL" "$RX_EMAIL"
for k in CONF_DIR WWW_DIR LOG_DIR; do [ -z "$(val "$k")" ] || exige "$k" "$(val "$k")" "$RX_CAMINHO"; done
sem_quebra() { case "$2" in *$'\n'*|*$'\r'*) falha "Valor inválido em $1: não pode ter quebra de linha";; esac; }
sem_quebra ORG_NOME "$(val ORG_NOME)"

# ---- endurecimento: tudo desativável, padrão = mais seguro -----------------
liga() { exige "$1" "$(val "$1" "$2")" '^[01]$'; [ "$(val "$1" "$2")" = 1 ] && printf on || printf off; }
HTTP2="$(liga HTTP2 0)"; TLS_SESSION_TICKETS="$(liga TLS_SESSION_TICKETS 0)"; TLS_EARLY_DATA="$(liga TLS_EARLY_DATA 0)"
for k in LIMITE_REQ_POR_SEGUNDO:50 LIMITE_REQ_RAJADA:500 LIMITE_CONEXOES_POR_IP:300 TEMPO_LIMITE_CLIENTE:15; do
  exige "${k%%:*}" "$(val "${k%%:*}" "${k#*:}")" '^[0-9]{1,5}$'; printf -v "${k%%:*}" '%s' "$(val "${k%%:*}" "${k#*:}")"
done
for k in ATUALIZACAO_AUTOMATICA CONFINAR_NGINX BLOQUEAR_ACESSO_DIRETO OCULTAR_ERROS_DO_SISTEMA APENAS_DOMINIO; do exige "$k" "$(val "$k" 1)" '^[01]$'; done
exige ESUS_PREPARAR "$(val ESUS_PREPARAR auto)" '^(auto|0|1)$'; exige ESUS_ESCUTAR_LOCAL "$(val ESUS_ESCUTAR_LOCAL 0)" '^[01]$'

# ---- ouvinte dos agentes das UBS e firewall restrito ---------------------------
OUVINTE="$(val OUVINTE 0)"; exige OUVINTE "$OUVINTE" '^[01]$'
OUVINTE_PORTA="$(val OUVINTE_PORTA 18090)"; exige OUVINTE_PORTA "$OUVINTE_PORTA" '^[0-9]{2,5}$'
exige AGENTE_EXPIRA "$(val AGENTE_EXPIRA 1800)" '^[0-9]{2,6}$'
exige AUTOBLOQUEIO "$(val AUTOBLOQUEIO 1)" '^[01]$'
exige AUTOBLOQUEIO_LIMITE "$(val AUTOBLOQUEIO_LIMITE 20)" '^([5-9]|[1-9][0-9]{1,2}|1000)$'
exige AUTOBLOQUEIO_HORAS "$(val AUTOBLOQUEIO_HORAS 24)" '^([0-9]{1,3}|[1-7][0-9]{3}|8[0-6][0-9]{2}|87[0-5][0-9]|8760)$'
exige FIREWALL_RESTRITO "$(val FIREWALL_RESTRITO 0)" '^[01]$'
exige PORTAS_PUBLICAS "$(val PORTAS_PUBLICAS 80,443)" '^[0-9]{1,5}(,[0-9]{1,5})*$'
while read -r ip; do exige IPS_GESTAO "$ip" "$RX_IP"; done < <(lista "$(val IPS_GESTAO)")
# FIREWALL_PROXY_RESTRITA=1: a proxy (80/443) também fecha no firewall; só redes confiáveis e
# unidades com agente ativo chegam. O sinal dos agentes passa a ir pela PORTA_AGENTES.
PROXY_RESTRITA="$(val FIREWALL_PROXY_RESTRITA 0)"; exige FIREWALL_PROXY_RESTRITA "$PROXY_RESTRITA" '^[01]$'
PORTA_AGENTES="$(val PORTA_AGENTES 8443)"; exige PORTA_AGENTES "$PORTA_AGENTES" '^[1-9][0-9]{1,4}$'
[ "$PORTA_AGENTES" -le 65535 ] || falha "PORTA_AGENTES inválida: $PORTA_AGENTES (a maior porta é 65535)."
if [ "$PROXY_RESTRITA" = 1 ]; then
  [ "$(val FIREWALL_RESTRITO 0)" = 1 ] || falha "FIREWALL_PROXY_RESTRITA=1 exige FIREWALL_RESTRITO=1 (e IPS_GESTAO)."
  # pela Cloudflare as conexões chegam dos IPs dela, não das unidades: o firewall barraria todos
  [ "$(val USAR_CLOUDFLARE 0)" != 1 ] || falha "FIREWALL_PROXY_RESTRITA=1 não funciona com USAR_CLOUDFLARE=1 (o firewall veria só os IPs da Cloudflare)."
  case "$PORTA_AGENTES" in 80|443|"$OUVINTE_PORTA"|"$INSPECAO_PORTA") falha "PORTA_AGENTES não pode ser $PORTA_AGENTES (use outra, ex.: 8443).";; esac
fi
# ---- painel administrativo (PAINEL=1): serviço em 127.0.0.1 e, com PAINEL_DOMINIO, pelo nginx
RX_DOM_ESTRITO='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'
PAINEL="$(val PAINEL 0)"; exige PAINEL "$PAINEL" '^[01]$'
PAINEL_PORTA="$(val PAINEL_PORTA 18091)"; exige PAINEL_PORTA "$PAINEL_PORTA" '^[1-9][0-9]{3,4}$'
[ "$PAINEL_PORTA" -le 65535 ] || falha "PAINEL_PORTA inválida: $PAINEL_PORTA (a maior porta é 65535)."
[ "$PAINEL" = 0 ] || case "$PAINEL_PORTA" in "$OUVINTE_PORTA"|"$INSPECAO_PORTA") falha "PAINEL_PORTA não pode ser $PAINEL_PORTA (já é a porta do ouvinte ou da inspeção).";; esac
PAINEL_PORTA_REDE="$(val PAINEL_PORTA_REDE 8090)"; exige PAINEL_PORTA_REDE "$PAINEL_PORTA_REDE" '^[1-9][0-9]{3,4}$'
[ "$PAINEL_PORTA_REDE" -le 65535 ] || falha "PAINEL_PORTA_REDE inválida: $PAINEL_PORTA_REDE (a maior porta é 65535)."
[ "$PAINEL" = 0 ] || case "$PAINEL_PORTA_REDE" in "$PAINEL_PORTA"|"$OUVINTE_PORTA"|"$INSPECAO_PORTA"|"$PORTA_AGENTES") falha "PAINEL_PORTA_REDE não pode ser $PAINEL_PORTA_REDE (já é usada pela proxy).";; esac
PAINEL_DOMINIO="$(val PAINEL_DOMINIO | tr 'A-Z' 'a-z')"; [ -z "$PAINEL_DOMINIO" ] || exige PAINEL_DOMINIO "$PAINEL_DOMINIO" "$RX_DOM_ESTRITO"
PAINEL_EXTERNO="$(val PAINEL_EXTERNO 0)"; exige PAINEL_EXTERNO "$PAINEL_EXTERNO" '^[01]$'
PAINEL_SSL="$(val PAINEL_SSL letsencrypt)"; exige PAINEL_SSL "$PAINEL_SSL" '^(letsencrypt|arquivo)$'
exige PAINEL_2FA "$(val PAINEL_2FA 0)" '^[01]$'
exige PAINEL_SESSAO_MIN "$(val PAINEL_SESSAO_MIN 15)" '^[0-9]{1,3}$'
[ -z "$(val PAINEL_IPINFO_TOKEN)" ] || exige PAINEL_IPINFO_TOKEN "$(val PAINEL_IPINFO_TOKEN)" '^[A-Za-z0-9]{6,64}$'
ouv_zona="# ouvinte dos agentes das UBS desativado (OUVINTE=0)"; ouv_loc=""; ouv_exc=""
if [ "$OUVINTE" = 1 ]; then
  ouv_zona="# --- Ouvinte dos agentes das UBS (OUVINTE=1) ---------------------"$'\n'"limit_req_zone \$binary_remote_addr zone=ar_sinal:1m rate=30r/m;"
  ouv_loc="$(troca "$(<"$T/ouvinte.loc.template")" OUVINTE_PORTA "$OUVINTE_PORTA")"$'\n'
  # só com o ouvinte ligado: sem ele, a exceção deixaria /__ar/* chegar ao sistema
  ouv_exc="$(<"$T/ouvinte-excecao.template")"$'\n'
fi
ag_srv=""; ag_padrao=""   # servidor da porta dos agentes (proxy fechada no firewall + ouvinte)
if [ "$PROXY_RESTRITA" = 1 ] && [ "$OUVINTE" = 1 ]; then
  ag_srv="$(troca "$(troca "$(<"$T/porta-agentes.conf.template")" OUVINTE_LOC "$ouv_loc")" PORTA_AGENTES "$PORTA_AGENTES")"
  ag_padrao="$(troca "$(<"$T/porta-agentes-padrao.conf.template")" PORTA_AGENTES "$PORTA_AGENTES")"
fi
zonas="# --- Limites por IP (a rede interna nunca e limitada) ----------------"; limites=""
z() { zonas+=$'\n'"$1"; }; l() { limites+=$'\n'"    $1"; }
if [ "$LIMITE_REQ_POR_SEGUNDO" != 0 ] || [ "$LIMITE_CONEXOES_POR_IP" != 0 ]; then
  z 'map $ar_interna $ar_limite_chave {'; z '    default $binary_remote_addr;'; z '    1       "";'; z '}'
  z 'limit_req_status  429;'; z 'limit_conn_status 429;'
fi
if [ "$LIMITE_REQ_POR_SEGUNDO" != 0 ]; then
  z "limit_req_zone  \$ar_limite_chave zone=ar_req:10m rate=${LIMITE_REQ_POR_SEGUNDO}r/s;"
  l "limit_req  zone=ar_req burst=$LIMITE_REQ_RAJADA nodelay;   # LIMITE_REQ_POR_SEGUNDO / LIMITE_REQ_RAJADA"
else z "# limite de requisicoes desativado (LIMITE_REQ_POR_SEGUNDO=0)"; fi
if [ "$LIMITE_CONEXOES_POR_IP" != 0 ]; then
  z "limit_conn_zone \$ar_limite_chave zone=ar_conn:10m;"
  l "limit_conn ar_conn $LIMITE_CONEXOES_POR_IP;   # LIMITE_CONEXOES_POR_IP"
else z "# limite de conexoes desativado (LIMITE_CONEXOES_POR_IP=0)"; fi
if [ "$TEMPO_LIMITE_CLIENTE" != 0 ]; then
  l "client_header_timeout ${TEMPO_LIMITE_CLIENTE}s;   # TEMPO_LIMITE_CLIENTE: corta conexoes lentas"
  l "client_body_timeout   ${TEMPO_LIMITE_CLIENTE}s;"
fi

# ---- IPs liberados e Cloudflare ------------------------------------------
geo="127.0.0.1 1;"$'\n'"::1 1;"   # o próprio servidor (localhost em IPv6 também)
while read -r ip; do
  exige IPS_LIBERADOS "$ip" "$RX_IP"
  [ "$ip" = "127.0.0.1" ] || [ "$ip" = "::1" ] || geo+=$'\n'"$ip 1;"
done < <(lista "$(val IPS_LIBERADOS)")
[ "$geo" != "127.0.0.1 1;"$'\n'"::1 1;" ] || [ "$PAINEL" = 1 ] || falha "Defina IPS_LIBERADOS (IP público da rede interna)."

# ---- clientes: vários municípios/empresas isolados no mesmo servidor -------------
# Cada cliente tem rede interna própria (<C>_IPS_LIBERADOS, somada à IPS_LIBERADOS geral)
# e lista de bloqueio própria (listas/bloqueados-<C>.conf, somada à geral). As zonas do
# cliente se chamam <C>__<ZONA>; TODAS num sistema do cliente = só as zonas dele.
CLIENTES_L="$(val CLIENTES | tr 'a-z' 'A-Z')"
declare -A CLI_OK=()
while read -r C; do
  exige CLIENTES "$C" '^[A-Z][A-Z0-9]{1,11}$'
  [ -z "${CLI_OK[$C]:-}" ] || falha "CLIENTES repete $C."
  CLI_OK[$C]=1
  sem_quebra "${C}_NOME" "$(val "${C}_NOME")"
  while read -r ip; do exige "${C}_IPS_LIBERADOS" "$ip" "$RX_IP"; done < <(lista "$(val "${C}_IPS_LIBERADOS")")
done < <(lista "$CLIENTES_L")

# ---- bloqueio por país (GEOBLOQUEIO=1): só os países de GEO_PAISES chegam aos sistemas --
GEOBLOQUEIO="$(val GEOBLOQUEIO 0)"; exige GEOBLOQUEIO "$GEOBLOQUEIO" '^[01]$'
GEO_PAISES="$(val GEO_PAISES BR | tr 'a-z' 'A-Z' | tr -d ' ')"; exige GEO_PAISES "$GEO_PAISES" '^[A-Z]{2}(,[A-Z]{2})*$'

real_ip="# Cloudflare desativada (USAR_CLOUDFLARE=0)"
if [ "$(val USAR_CLOUDFLARE 0)" = "1" ]; then
  real_ip="real_ip_header CF-Connecting-IP;"
  # API oficial da Cloudflare para programas (a página www.cloudflare.com/ips-* às vezes
  # recusa programas com 403); até 3 tentativas. Ordem: IPv4 e depois IPv6.
  faixas_cf=""
  for t in 1 2 3; do
    faixas_cf="$(curl -fsS -m 30 https://api.cloudflare.com/client/v4/ips 2>/dev/null | grep -oE '"[0-9a-fA-F:.]+/[0-9]+"' | tr -d '"')" && [ -n "$faixas_cf" ] && break
    sleep 3
  done
  [ -n "$faixas_cf" ] || falha "Não consegui obter as faixas de IP da Cloudflare (api.cloudflare.com/client/v4/ips). Confira a internet e tente de novo."
  for f in $faixas_cf; do
    real_ip+=$'\n'"set_real_ip_from $f;"
  done
fi

# ---- página de bloqueio ---------------------------------------------------
rodape=""
[ -n "$(val ORG_NOME)" ]    && rodape+=$'\n'"  <div class=\"a\">$(html "$(val ORG_NOME)")</div>"
[ -n "$(val ORG_SETOR)" ]   && rodape+=$'\n'"  <div class=\"b\">$(html "$(val ORG_SETOR)")</div>"
[ -n "$(val RESPONSAVEL)" ] && rodape+=$'\n'"  <div>Desenvolvimento e responsabilidade t&eacute;cnica:<br>$(html "$(val RESPONSAVEL)")</div>"
[ -n "$rodape" ] && rodape="<footer>$rodape"$'\n'"</footer>"
pagina="$(<"$T/404.html.template")"
pagina="$(troca "$pagina" TITULO    "$(html "$(val TITULO 'Acesso restrito')")")"
pagina="$(troca "$pagina" SUBTITULO "$(html "$(val SUBTITULO 'Acesso restrito aos sistemas internos da instituição')")")"
pagina="$(troca "$pagina" RODAPE    "$rodape")"
# Sem SSI: a página inteira vai num "return" e o código/ID entram como variáveis.
# Dentro das aspas do nginx, \ ' e $ têm significado: viram entidades HTML.
bs='\'; sq="'"; dl='$'
pagina="${pagina//"$bs"/"&#92;"}"; pagina="${pagina//"$sq"/"&#39;"}"; pagina="${pagina//"$dl"/"&#36;"}"
pagina="$(troca "$pagina" AR_ID '$ar_id')"; pagina="$(troca "$pagina" STATUS '$status')"
tam="$(printf '%s' "$pagina" | wc -c | tr -d ' ')"   # o nginx limita cada parâmetro a 4096 bytes
[ "$tam" -le 3800 ] || falha "Página de bloqueio grande demais ($tam bytes; máx. 3800, limite do nginx). Encurte TITULO/SUBTITULO/ORG_*/RESPONSAVEL."
erro_paginas="$(troca "$(<"$T/erro-paginas.conf.template")" PAGINA "$pagina")"
erros_sistema=""
if [ "$(val OCULTAR_ERROS_DO_SISTEMA 1)" = 1 ]; then erros_sistema=$'\n'"$(<"$T/erros-sistema.conf.template")"; fi

# ---- certificado PROVISÓRIO (só para o nginx subir até o Let's Encrypt emitir) --
OPENSSL="$(command -v openssl || true)"
autoassinado() { # dominio destino_cert destino_key
  [ -s "$2" ] && [ -s "$3" ] && return 0
  [ -n "$OPENSSL" ] || { echo "AVISO: openssl não encontrado; crie $2 e $3 manualmente." >&2; return 0; }
  mkdir -p "$(dirname "$2")" "$(dirname "$3")"
  local subj="/CN=$1"
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) subj="//CN=$1";; esac   # Git Bash no Windows
  local erro
  erro="$("$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 825 -subj "$subj" \
    -addext "subjectAltName=DNS:$1" -keyout "$3" -out "$2" 2>&1)" || falha "openssl: $erro"
  chmod 600 "$3" 2>/dev/null || true
}

# ---- geração por plataforma -----------------------------------------------
gera_alvo() { # linux | windows
  local alvo="$1" base conf_dir acme_root log_dir ssl_ref ssl_out
  if [ "$alvo" = linux ]; then
    base="$SAIDA/linux"; conf_dir="$(val CONF_DIR /etc/nginx/acesso-restrito)"
    local www; www="$(val WWW_DIR /var/www/acesso-restrito)"
    acme_root="$www/acme"; log_dir="$(val LOG_DIR /var/log/nginx)"
    ssl_ref="$conf_dir/ssl"; ssl_out="$base/acesso-restrito/ssl"; local cfg_out="$base/acesso-restrito"
    grava "$base/www/acme/.well-known/acme-challenge/.mantido" ""
    grava "$base/conf.d/acesso-restrito.conf" "# GERADO - inclui a proxy de acesso restrito no contexto http
include $conf_dir/comum.conf;
include $conf_dir/apenas-dominio.conf;
include $conf_dir/sistemas/*.conf;
include $conf_dir/painel/*.conf;"
  else
    base="$SAIDA/windows"; conf_dir="acesso-restrito"; acme_root="html/acme"; log_dir="logs"
    ssl_ref="../ssl"; ssl_out="$base/ssl"; local cfg_out="$base/conf/acesso-restrito"
    grava "$base/html/acme/.well-known/acme-challenge/.mantido" ""
    grava "$base/conf/nginx.conf" "$(<"$T/nginx-windows.conf.template")"
    cp "$DIR/scripts/recarregar-nginx.bat" "$DIR/scripts/acesso-restrito.bat" "$base/"
  fi
  rm -rf "$cfg_out/sistemas"

  # clientes: rede interna e lista de bloqueio de cada um
  rm -rf "$cfg_out/clientes"
  local cli_bloco="" C cm ips
  while read -r C; do
    cm="$(printf '%s' "$C" | tr 'A-Z' 'a-z')"
    ips="# rede interna do cliente $C (${C}_IPS_LIBERADOS) - GERADO, ajuste o .env"
    while read -r ip; do ips+=$'\n'"$ip 1;"; done < <(lista "$(val "${C}_IPS_LIBERADOS")")
    grava "$cfg_out/clientes/$cm-ips.conf" "$ips"
    grava "$cfg_out/listas/bloqueados-$C.conf" "$(<"$T/bloqueados.conf.template")"
    local cb; cb="$(<"$T/cliente.conf.template")"
    cb="$(troca "$cb" CLIENTE "$C")"; cb="$(troca "$cb" C "$cm")"; cb="$(troca "$cb" NOME "$(val "${C}_NOME" "$C")")"
    cb="$(troca "$cb" CONF_DIR "$conf_dir")"
    cli_bloco+="${cli_bloco:+$'\n\n'}$cb"
  done < <(lista "$CLIENTES_L")
  [ -n "$cli_bloco" ] || cli_bloco="# sem clientes (CLIENTES vazio): a rede interna e os bloqueios valem para todos os sistemas"

  local c
  c="$(<"$T/comum.conf.template")"
  for k in CONF_DIR:$conf_dir INSPECAO_PORTA:$INSPECAO_PORTA; do
    c="$(troca "$c" "${k%%:*}" "${k#*:}")"
  done
  c="$(troca "$c" CLIENTES "$cli_bloco")"
  if [ "$GEOBLOQUEIO" = 1 ]; then
    c="$(troca "$c" GEO "# --- Bloqueio por país (GEOBLOQUEIO=1): permitidos $GEO_PAISES; o resto não chega aos sistemas
geo \$ar_pais_ok {
    default 0;
    include $conf_dir/listas/paises-permitidos.conf;   # atualizada todo dia (geo-paises)
}")"
  else
    c="$(troca "$c" GEO "# bloqueio por país desligado (GEOBLOQUEIO=0)
geo \$ar_pais_ok { default 1; }")"
  fi
  c="$(troca "$c" LIMITES_ZONAS "$zonas")"; c="$(troca "$c" OUVINTE_ZONA "$ouv_zona")"
  grava "$cfg_out/comum.conf" "$c"
  grava "$cfg_out/erro-paginas.conf" "$erro_paginas"
  # listas iniciais (vazias): o instalador só copia se ainda não existirem
  grava "$cfg_out/listas/zonas.conf" "$(<"$T/zonas.conf.template")"
  grava "$cfg_out/listas/bloqueados.conf" "$(<"$T/bloqueados.conf.template")"
  grava "$cfg_out/listas/zonas-dinamicas.conf" "$(<"$T/zonas-dinamicas.conf.template")"
  grava "$cfg_out/listas/agentes.conf" "$(<"$T/agentes.conf.template")"
  grava "$cfg_out/listas/paises-permitidos.conf" "$(<"$T/paises-permitidos.conf.template")"
  grava "$cfg_out/proxy-comum.conf" "$(<"$T/proxy-comum.conf.template")"
  grava "$cfg_out/ips-liberados.conf" "$geo"
  grava "$cfg_out/real-ip.conf" "$real_ip"

  local le_lista="" guardas=0 ativos=0 portas="" portas_sis="" doms_sis=""
  mkdir -p "$cfg_out/sistemas"   # existe mesmo sem nenhum sistema (instalação nova): a instalação copia a pasta
  while read -r P; do
    exige SISTEMAS "$P" '^[A-Z][A-Z0-9_]*$'
    [ "$(val "${P}_ATIVO" 0)" = "1" ] || { [ "$alvo" = linux ] && echo "  - $P: inativo"; continue; }
    ativos=$((ativos+1))
    local nome dom ups modo cert key
    nome="$(val "${P}_NOME" "$P")"; dom="$(val "${P}_DOMINIO")"; ups="$(val "${P}_UPSTREAM")"
    modo="$(val "${P}_SSL" letsencrypt)"; sem_quebra "${P}_NOME" "$nome"
    exige "${P}_DOMINIO" "$dom" "$RX_DOM"; exige "${P}_UPSTREAM" "$ups" "$RX_UPS"; ups="${ups%/}"; doms_sis+=" $dom"
    # porta interna local (ex.: e-SUS :8080) -> bloqueada para acesso direto de fora
    local hp="${ups#*://}" h pt; h="${hp%:*}"; pt="${hp##*:}"
    if [ "$h" = "$hp" ]; then h="$hp"; case "$ups" in https:*) pt=443;; *) pt=80;; esac; fi
    case "$h" in 127.0.0.1|localhost|"[::1]")
      # nunca publicar as portas internas da própria proxy (o painel confiaria nos cabeçalhos do cliente)
      case "$pt" in "$(val PAINEL_PORTA 18091)"|"$OUVINTE_PORTA"|"$INSPECAO_PORTA")
        falha "${P}_UPSTREAM aponta para a porta $pt, interna da proxy (painel, ouvinte ou inspecao): nao permitido.";; esac
      portas+=" $pt";; esac
    case "$modo" in
      autoassinado) # não é mais aceito: o navegador avisaria "não seguro" a todos
                    falha "${P}_SSL=autoassinado não é mais aceito (o navegador mostra 'não seguro'). Use ${P}_SSL=letsencrypt (padrão) ou ${P}_SSL=arquivo (certificado válido próprio)." ;;
      letsencrypt)  [ -n "$LE_EMAIL" ] || falha "Defina LETSENCRYPT_EMAIL (${P}_SSL=letsencrypt)."
                    le_lista+="$dom"$'\n'
                    if [ "$alvo" = windows ]; then  # nomes gerados pelo win-acme (pemfiles)
                      cert="$ssl_ref/$dom/$dom-chain.pem"; key="$ssl_ref/$dom/$dom-key.pem"
                      autoassinado "$dom" "$ssl_out/$dom/$dom-chain.pem" "$ssl_out/$dom/$dom-key.pem"
                    else
                      cert="$ssl_ref/$dom/fullchain.pem"; key="$ssl_ref/$dom/privkey.pem"
                      autoassinado "$dom" "$ssl_out/$dom/fullchain.pem" "$ssl_out/$dom/privkey.pem"
                    fi ;;
      arquivo)      cert="$(val "${P}_SSL_CERT")"; key="$(val "${P}_SSL_KEY")"
                    [ -n "$cert" ] && [ -n "$key" ] || falha "Defina ${P}_SSL_CERT e ${P}_SSL_KEY (modo arquivo)."
                    exige "${P}_SSL_CERT" "$cert" "$RX_ARQ"; exige "${P}_SSL_KEY" "$key" "$RX_ARQ" ;;
      *) falha "${P}_SSL deve ser letsencrypt (padrão) ou arquivo." ;;
    esac

    # cliente (isolamento) e porta externa
    local cli cm bloq interna porta porta_url
    cli="$(val "${P}_CLIENTE" | tr 'a-z' 'A-Z')"
    if [ -n "$cli" ]; then
      [ -n "${CLI_OK[$cli]:-}" ] || falha "${P}_CLIENTE=$cli não está em CLIENTES."
      cm="$(printf '%s' "$cli" | tr 'A-Z' 'a-z')"; bloq="\$ar_bloq_$cm"; interna="\$rede_interna_$cm"
    else bloq='$ar_bloqueado'; interna='$rede_interna'; fi
    porta="$(val "${P}_PORTA" 443)"; exige "${P}_PORTA" "$porta" '^[1-9][0-9]{1,4}$'
    porta_url=""
    if [ "$porta" != 443 ]; then
      [ "$porta" -ge 1024 ] && [ "$porta" -le 65535 ] || falha "${P}_PORTA=$porta: use 443 ou uma porta de 1024 a 65535."
      case "$porta" in "$OUVINTE_PORTA"|"$INSPECAO_PORTA") falha "${P}_PORTA não pode ser $porta (porta interna da proxy).";; esac
      [ -z "$ag_padrao" ] || [ "$porta" != "$PORTA_AGENTES" ] || falha "${P}_PORTA não pode ser $porta (é a PORTA_AGENTES)."
      porta_url=":$porta"
    fi
    portas_sis+=" $porta"

    # tamanho máximo de um envio (upload): padrão 50m. O e-SUS PEC recusa anexo de 5 MB ou mais
    # e cada ficha do Território tem poucos KB; 50m sobra para importações (zip de fichas, CNES).
    local envio; envio="$(val "${P}_LIMITE_ENVIO" 50m | tr 'MG' 'mg')"
    exige "${P}_LIMITE_ENVIO" "$envio" '^[1-9][0-9]{0,4}[mg]$'
    if [ "$alvo" = linux ] && [ "${envio%m}" != "$envio" ] && [ "${envio%m}" -lt 6 ]; then
      echo "AVISO: ${P}_LIMITE_ENVIO=$envio: o e-SUS PEC aceita anexo de exame de até 5 MB; abaixo de 6m esse envio pode falhar." >&2
    fi

    local rotas="" r rx bloco
    while read -r r; do
      exige "${P}_ROTAS_RESTRITAS" "$r" "$RX_ROTA"; r="${r%/}"; rx="${r//./\\.}"
      bloco="$(<"$T/rota-restrita.conf.template")"
      bloco="$(troca "$bloco" ROTA_REGEX "$rx")"; rotas+="$bloco"$'\n\n'
    done < <(lista "$(val "${P}_ROTAS_RESTRITAS")")

    local guarda="" inspecao=""
    if [ "$(val "${P}_PROTEGER_GRAPHQL_RESET" 0)" = "1" ]; then
      guardas=$((guardas+1)); [ "$guardas" -le 1 ] || falha "Só um sistema pode usar *_PROTEGER_GRAPHQL_RESET=1."
      guarda="$(<"$T/graphql-guarda.conf.template")"$'\n'
      inspecao="$(<"$T/servidor-inspecao.conf.template")"
    fi

    # Zonas de segurança: <P>_ZONAS vazio = livre; TODAS = qualquer zona; ou lista.
    # Bloqueado sempre vence (mesmo na rede interna ou numa zona).
    local zonas zm rx z zonas_lista
    zonas="$(val "${P}_ZONAS" | tr 'a-z' 'A-Z' | tr -d ' ')"
    if [ -z "$zonas" ]; then
      zm="$(troca "$(<"$T/zonas-livre.map.template")" P "$P")"
    else
      if [ "$zonas" = TODAS ]; then
        if [ -n "$cli" ]; then rx="${cli}__[A-Z0-9_]+"           # só as zonas do cliente
        elif [ -n "$CLIENTES_L" ]; then rx='(?![A-Z0-9_]*__)[A-Z0-9_]+'   # zonas sem cliente
        else rx='[A-Z0-9_]+'; fi
      else
        zonas_lista=""
        while read -r z; do
          if [ -n "$cli" ]; then
            case "$z" in *__*) [ "${z%%__*}" = "$cli" ] || falha "${P}_ZONAS: a zona $z é de outro cliente (o sistema $P é do cliente $cli).";;
                         *) z="${cli}__$z";; esac
          else
            case "$z" in *__*) falha "${P}_ZONAS: a zona $z é de um cliente, e o sistema $P não tem ${P}_CLIENTE.";; esac
          fi
          exige "${P}_ZONAS" "$z" '^[A-Z][A-Z0-9_]{1,30}$'
          zonas_lista+="${zonas_lista:+,}$z"
        done < <(lista "$zonas")
        [ -n "$zonas_lista" ] || falha "${P}_ZONAS inválido: '$zonas' não contém nenhuma zona."
        zonas="$zonas_lista"; rx="(?:${zonas_lista//,/|})"
      fi
      zm="$(<"$T/zonas-restrito.map.template")"
      zm="$(troca "$zm" P "$P")"; zm="$(troca "$zm" ZONAS_TEXTO "${zonas//,/, }")"
      zm="$(troca "$zm" ZONAS "$zonas")"; zm="$(troca "$zm" RX "$rx")"
    fi

    c="$(<"$T/sistema.conf.template")"
    c="$(troca "$c" ZONAS_MAP "$zm")"; c="$(troca "$c" OUVINTE_LOC "$ouv_loc")"; c="$(troca "$c" OUVINTE_EXCECAO "$ouv_exc")"
    c="$(troca "$c" ROTAS_RESTRITAS "$rotas")"; c="$(troca "$c" GRAPHQL_GUARDA "$guarda")"
    c="$(troca "$c" SERVIDOR_INSPECAO "$inspecao")"; c="$(troca "$c" LIMITES "$limites")"; c="$(troca "$c" ERROS_SISTEMA "$erros_sistema")"
    c="$(troca "$c" SERVIDOR_AGENTES "$ag_srv")"
    local n; n="$(printf '%s' "$P" | tr 'A-Z' 'a-z')"
    for k in ACME_ROOT NOME DOMINIO UPSTREAM SSL_CERT SSL_KEY CONF_DIR LOG_DIR INSPECAO_PORTA TLS_PROTOCOLOS HTTP2 TLS_SESSION_TICKETS TLS_EARLY_DATA SISTEMA BLOQ INTERNA PORTA_URL PORTA CLIENTE LIMITE_ENVIO; do
      case $k in ACME_ROOT) v="$acme_root";; NOME) v="$nome";; DOMINIO) v="$dom";; UPSTREAM) v="$ups";; SSL_CERT) v="$cert";; SSL_KEY) v="$key";;
                 CONF_DIR) v="$conf_dir";; LOG_DIR) v="$log_dir";; INSPECAO_PORTA) v="$INSPECAO_PORTA";; TLS_PROTOCOLOS) v="$TLS_PROTOCOLOS";;
                 HTTP2) v="$HTTP2";; TLS_SESSION_TICKETS) v="$TLS_SESSION_TICKETS";; TLS_EARLY_DATA) v="$TLS_EARLY_DATA";; SISTEMA) v="$n";;
                 BLOQ) v="$bloq";; INTERNA) v="$interna";; PORTA_URL) v="$porta_url";; PORTA) v="$porta";; CLIENTE) v="${cli:--}";; LIMITE_ENVIO) v="$envio";; esac
      c="$(troca "$c" "$k" "$v")"
    done
    grava "$cfg_out/sistemas/$n.conf" "$c"
    [ "$alvo" = linux ] && echo "  + $P: $nome  https://$dom$porta_url -> $ups  (ssl=$modo, rotas restritas: $(val "${P}_ROTAS_RESTRITAS" nenhuma), graphql-reset=$(val "${P}_PROTEGER_GRAPHQL_RESET" 0)${cli:+, cliente: $cli})"
  done < <(lista "$(val SISTEMAS ESUS,SAIS)")
  # sem sistema ativo só com o painel ligado: instalação nova, os sistemas entram pelo assistente do painel
  [ "$ativos" -gt 0 ] || [ "$PAINEL" = 1 ] || falha "Nenhum sistema ativo (defina <SISTEMA>_ATIVO=1 ou ligue o painel, PAINEL=1)."
  # painel administrativo pelo domínio próprio (PAINEL=1 + PAINEL_DOMINIO)
  rm -rf "$cfg_out/painel"
  grava "$cfg_out/painel-proxy.conf" "$(troca "$(<"$T/painel-proxy.conf.template")" CONF_DIR "$conf_dir")"
  grava "$cfg_out/painel-proxy-rede.conf" "$(troca "$(<"$T/painel-proxy-rede.conf.template")" CONF_DIR "$conf_dir")"
  grava "$cfg_out/portas-painel.conf" "$([ "$PAINEL" = 1 ] && echo "$PAINEL_PORTA_REDE")"
  if [ "$PAINEL" = 1 ]; then   # painel pela rede interna: HTTP no IP do servidor, só IPS_LIBERADOS
    printf '%s\n' $portas_sis $portas | grep -qx "$PAINEL_PORTA_REDE" && falha "PAINEL_PORTA_REDE=$PAINEL_PORTA_REDE já é a porta de um sistema; use outra."
    local pr; pr="$(<"$T/painel-rede.conf.template")"
    for k in PORTA_REDE PAINEL_PORTA LOG_DIR CONF_DIR; do
      case $k in PORTA_REDE) v="$PAINEL_PORTA_REDE";; PAINEL_PORTA) v="$PAINEL_PORTA";; LOG_DIR) v="$log_dir";; CONF_DIR) v="$conf_dir";; esac
      pr="$(troca "$pr" "$k" "$v")"
    done
    grava "$cfg_out/painel/painel-rede.conf" "$pr"
    [ "$alvo" = linux ] && echo "  + PAINEL (rede interna): http://<IP deste servidor>:$PAINEL_PORTA_REDE"
  fi
  if [ "$PAINEL" = 1 ] && [ -n "$PAINEL_DOMINIO" ]; then
    local pcert pkey prest pc
    case " $doms_sis " in *" $PAINEL_DOMINIO "*) falha "PAINEL_DOMINIO=$PAINEL_DOMINIO já é o domínio de um sistema; use um domínio só para o painel.";; esac
    if [ "$PAINEL_SSL" = letsencrypt ]; then
      [ -n "$LE_EMAIL" ] || falha "Defina LETSENCRYPT_EMAIL (PAINEL_SSL=letsencrypt)."
      le_lista+="$PAINEL_DOMINIO"$'\n'
      if [ "$alvo" = windows ]; then
        pcert="$ssl_ref/$PAINEL_DOMINIO/$PAINEL_DOMINIO-chain.pem"; pkey="$ssl_ref/$PAINEL_DOMINIO/$PAINEL_DOMINIO-key.pem"
        autoassinado "$PAINEL_DOMINIO" "$ssl_out/$PAINEL_DOMINIO/$PAINEL_DOMINIO-chain.pem" "$ssl_out/$PAINEL_DOMINIO/$PAINEL_DOMINIO-key.pem"
      else
        pcert="$ssl_ref/$PAINEL_DOMINIO/fullchain.pem"; pkey="$ssl_ref/$PAINEL_DOMINIO/privkey.pem"
        autoassinado "$PAINEL_DOMINIO" "$ssl_out/$PAINEL_DOMINIO/fullchain.pem" "$ssl_out/$PAINEL_DOMINIO/privkey.pem"
      fi
    else
      pcert="$(val PAINEL_SSL_CERT)"; pkey="$(val PAINEL_SSL_KEY)"
      [ -n "$pcert" ] && [ -n "$pkey" ] || falha "Defina PAINEL_SSL_CERT e PAINEL_SSL_KEY (PAINEL_SSL=arquivo)."
      exige PAINEL_SSL_CERT "$pcert" "$RX_ARQ"; exige PAINEL_SSL_KEY "$pkey" "$RX_ARQ"
    fi
    if [ "$PAINEL_EXTERNO" = 0 ]; then
      prest="    # PAINEL_EXTERNO=0: só a rede interna (IPS_LIBERADOS) abre o painel"$'\n'"    if (\$rede_interna = 0) { set \$ar_negar_painel 1; }"
    elif [ "$GEOBLOQUEIO" = 1 ]; then
      prest="    # PAINEL_EXTERNO=1 com bloqueio por país: de fora, só dos países permitidos (e com 2FA)"$'\n'"    set \$ar_painel_ok \"\$rede_interna\$ar_pais_ok\";"$'\n'"    if (\$ar_painel_ok = \"00\") { set \$ar_negar_painel 1; }"
    else
      prest="    # PAINEL_EXTERNO=1: abre de fora também (o painel exige a verificação em duas etapas)"
    fi
    pc="$(<"$T/painel.conf.template")"; pc="$(troca "$pc" RESTRICAO "$prest")"
    for k in DOMINIO PAINEL_PORTA ACESSO SSL_CERT SSL_KEY TLS_PROTOCOLOS TLS_SESSION_TICKETS HTTP2 LOG_DIR CONF_DIR ACME_ROOT; do
      case $k in DOMINIO) v="$PAINEL_DOMINIO";; PAINEL_PORTA) v="$PAINEL_PORTA";; ACESSO) v="$([ "$PAINEL_EXTERNO" = 1 ] && echo externo || echo interno)";;
                 SSL_CERT) v="$pcert";; SSL_KEY) v="$pkey";; TLS_PROTOCOLOS) v="$TLS_PROTOCOLOS";; TLS_SESSION_TICKETS) v="$TLS_SESSION_TICKETS";;
                 HTTP2) v="$HTTP2";; LOG_DIR) v="$log_dir";; CONF_DIR) v="$conf_dir";; ACME_ROOT) v="$acme_root";; esac
      pc="$(troca "$pc" "$k" "$v")"
    done
    grava "$cfg_out/painel/painel.conf" "$pc"
    portas_sis+=" 443"
    [ "$alvo" = linux ] && echo "  + PAINEL: https://$PAINEL_DOMINIO -> 127.0.0.1:$PAINEL_PORTA (acesso: $([ "$PAINEL_EXTERNO" = 1 ] && echo 'rede interna e de fora, com 2FA' || echo 'só rede interna'))"
  elif [ "$PAINEL" = 1 ] && [ "$alvo" = linux ]; then
    echo "  + PAINEL (de fora): sem PAINEL_DOMINIO, só pela rede interna"
  fi
  # portas externas dos sistemas (443 e as altas): firewall e servidor padrão de cada uma
  portas_sis="$(printf '%s\n' $portas_sis | sort -un)"
  local pi; for pi in $portas_sis; do
    ! printf '%s\n' $portas | grep -qx "$pi" || falha "A porta externa $pi também é a porta interna de um sistema (<SISTEMA>_UPSTREAM em 127.0.0.1). Use outra."
  done
  grava "$cfg_out/portas-sistemas.conf" "$portas_sis"
  if [ -z "$portas_sis" ]; then   # nenhum sistema publicado ainda: o nginx não ocupa a 80 nem a 443
    grava "$cfg_out/apenas-dominio.conf" "# nenhum sistema publicado ainda: as portas 80 e 443 ficam livres (o e-SUS segue como está)."
  elif [ "$(val APENAS_DOMINIO 1)" = 1 ]; then
    local ad; ad="$(troca "$(<"$T/apenas-dominio.conf.template")" LOG_DIR "$log_dir")"
    for pi in $portas_sis; do
      [ "$pi" = 443 ] || ad+=$'\n\n'"$(troca "$(troca "$(<"$T/porta-sistema-padrao.conf.template")" PORTA "$pi")" LOG_DIR "$log_dir")"
    done
    grava "$cfg_out/apenas-dominio.conf" "$ad"
  else
    grava "$cfg_out/apenas-dominio.conf" "# APENAS_DOMINIO=0: acesso pelo IP ou por domínio desconhecido segue o padrão do nginx."
  fi
  [ -z "$ag_padrao" ] || grava "$cfg_out/sistemas/00-porta-agentes.conf" "$(troca "$ag_padrao" LOG_DIR "$log_dir")"

  grava "$cfg_out/letsencrypt.conf" "EMAIL=$LE_EMAIL
ACME_ROOT=$acme_root
SSL_DIR=$ssl_ref
DOMINIOS=$(printf '%s' "$le_lista" | paste -sd, -)"
  if [ "$alvo" = linux ]; then
    grava "$base/instalar.env" "CONF_DIR=$conf_dir
WWW_DIR=$(val WWW_DIR /var/www/acesso-restrito)
SENTINELA_VERSAO=$SENTINELA_VERSAO
# variavel de ambiente na hora de instalar tem prioridade sobre estes valores
BLOQUEAR_ACESSO_DIRETO=\"\${BLOQUEAR_ACESSO_DIRETO:-$(val BLOQUEAR_ACESSO_DIRETO 1)}\"
ATUALIZACAO_AUTOMATICA=\"\${ATUALIZACAO_AUTOMATICA:-$(val ATUALIZACAO_AUTOMATICA 1)}\"
CONFINAR_NGINX=\"\${CONFINAR_NGINX:-$(val CONFINAR_NGINX 1)}\"
ESUS_PREPARAR=\"\${ESUS_PREPARAR:-$(val ESUS_PREPARAR auto)}\"
ESUS_ESCUTAR_LOCAL=\"\${ESUS_ESCUTAR_LOCAL:-$(val ESUS_ESCUTAR_LOCAL 0)}\"
OUVINTE=\"\${OUVINTE:-$OUVINTE}\"
OUVINTE_PORTA=\"\${OUVINTE_PORTA:-$OUVINTE_PORTA}\"
AGENTE_EXPIRA=\"\${AGENTE_EXPIRA:-$(val AGENTE_EXPIRA 1800)}\"
AUTOBLOQUEIO=\"\${AUTOBLOQUEIO:-$(val AUTOBLOQUEIO 1)}\"
AUTOBLOQUEIO_LIMITE=\"\${AUTOBLOQUEIO_LIMITE:-$(val AUTOBLOQUEIO_LIMITE 20)}\"
AUTOBLOQUEIO_HORAS=\"\${AUTOBLOQUEIO_HORAS:-$(val AUTOBLOQUEIO_HORAS 24)}\"
FIREWALL_RESTRITO=\"\${FIREWALL_RESTRITO:-$(val FIREWALL_RESTRITO 0)}\"
IPS_GESTAO=\"\${IPS_GESTAO:-$(val IPS_GESTAO)}\"
PORTAS_PUBLICAS=\"\${PORTAS_PUBLICAS:-$(val PORTAS_PUBLICAS "80,$(printf '%s' "$portas_sis" | paste -sd, -)")}\"
PORTAS_SISTEMAS=$(printf '%s' "$portas_sis" | paste -sd, -)
GEOBLOQUEIO=$GEOBLOQUEIO
GEO_PAISES=$GEO_PAISES
LOG_DIR=$log_dir
PAINEL=$PAINEL
PAINEL_PORTA=$PAINEL_PORTA
PAINEL_PORTA_REDE=$PAINEL_PORTA_REDE
PAINEL_DOMINIO=$PAINEL_DOMINIO
PAINEL_EXTERNO=$PAINEL_EXTERNO
PAINEL_2FA=$(val PAINEL_2FA 0)
PAINEL_SESSAO_MIN=$(val PAINEL_SESSAO_MIN 15)
PAINEL_IPINFO_TOKEN=$(val PAINEL_IPINFO_TOKEN)
FIREWALL_PROXY_RESTRITA=\"\${FIREWALL_PROXY_RESTRITA:-$PROXY_RESTRITA}\"
PORTA_AGENTES=\"\${PORTA_AGENTES:-$PORTA_AGENTES}\"
INSPECAO_PORTA=$INSPECAO_PORTA"
    install -m 755 "$DIR/scripts/esus-preparar.sh" "$base/esus-preparar.sh"
    install -m 755 "$DIR/scripts/sais-preparar.sh" "$base/sais-preparar.sh"
    install -m 755 "$DIR/scripts/sentinela-backup.py" "$base/sentinela-backup.py"
    install -m 755 "$DIR/scripts/ouvinte.py" "$DIR/scripts/redes-confiaveis.sh" "$DIR/scripts/geo-paises.py" "$cfg_out/"
    install -m 755 "$DIR/scripts/pos-atualizacao.sh" "$cfg_out/pos-atualizacao.sh"
    cp "$DIR/scripts/nginx-confinamento.conf" "$cfg_out/nginx-confinamento.conf"
    install -m 755 "$DIR/scripts/instalar.sh" "$base/instalar.sh"
    install -m 755 "$DIR/scripts/verificar-requisitos.sh" "$base/verificar-requisitos.sh"
    install -m 755 "$DIR/scripts/letsencrypt.sh" "$cfg_out/letsencrypt.sh"
    install -m 755 "$DIR/scripts/verificar-nginx.sh" "$cfg_out/verificar-nginx.sh"
    install -m 755 "$DIR/scripts/instalar-nginx-oficial.sh" "$base/instalar-nginx-oficial.sh"
    install -m 755 "$DIR/scripts/reverter.sh" "$base/reverter.sh"
    install -m 755 "$DIR/scripts/desinstalar.sh" "$base/desinstalar.sh"
    install -m 755 "$DIR/scripts/restaurar.sh" "$base/restaurar.sh"
    install -m 755 "$DIR/scripts/acesso-restrito-backup.sh" "$base/acesso-restrito-backup.sh"
    install -m 755 "$DIR/scripts/acesso-restrito-ferramenta.sh" "$base/acesso-restrito-ferramenta.sh"
  else
    cp "$DIR/scripts/letsencrypt.ps1" "$base/letsencrypt.ps1"
    cp "$DIR/scripts/verificar-nginx.ps1" "$base/verificar-nginx.ps1"
    cp "$DIR/scripts/atualizar-nginx.ps1" "$base/atualizar-nginx.ps1"
    cp "$DIR/scripts/assinatura-pgp.ps1" "$base/assinatura-pgp.ps1"
  fi
  cp "$DIR/versoes-seguras.conf" "$cfg_out/versoes-seguras.conf"
  portas="$(printf '%s
' $portas | sort -un)"
  grava "$cfg_out/portas-internas.conf" "$portas"
  if [ "$alvo" = linux ]; then
    rm -f "$cfg_out/firewall.nft"
    if [ -n "$portas" ]; then
      c="$(<"$T/firewall.nft.template")"
      grava "$cfg_out/firewall.nft" "$(troca "$c" PORTAS "$(printf '%s' "$portas" | paste -sd, - | sed 's/,/, /g')")"
    fi
    cp "$DIR/scripts/acesso-restrito-firewall.service" "$cfg_out/acesso-restrito-firewall.service"
  else
    cp "$DIR/scripts/proteger-portas.ps1" "$base/proteger-portas.ps1"
    for f in instalar.ps1 reverter.ps1 acesso-restrito-backup.ps1 acesso-restrito.ps1 ouvinte.ps1 redes-confiaveis.ps1 configurador.ps1 geo-paises.ps1; do cp "$DIR/scripts/$f" "$base/$f"; done
  fi
}

echo "Sistemas:"
gera_alvo linux
gera_alvo windows
echo "Gerado em $SAIDA"
echo "IPs da rede interna:"; echo "$geo" | sed 's/^/  /'
