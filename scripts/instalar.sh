#!/usr/bin/env bash
# Instala a configuração gerada (saida/linux) no nginx do Linux.
# Uso:  sudo ./instalar.sh
#   Antes de mudar qualquer coisa, faz backup completo; se algo falhar, volta
#   sozinho. Para reverter depois: sudo /var/backups/acesso-restrito/reverter.sh
#   CONFD=/etc/nginx/conf.d (padrão) e CONF_NOME=acesso-restrito.conf (padrão).
#   O primeiro "server" carregado vira o padrão da porta 443. Se o servidor já
#   tem outro site que deve continuar padrão, instale depois dele, ex.:
#   sudo CONFD=/etc/nginx/sites-enabled CONF_NOME=zz-acesso-restrito.conf ./instalar.sh
set -Eeuo pipefail
cd "$(dirname "$0")"
. ./instalar.env
# Onde o nginx inclui a proxy: o informado; senão, o da instalação anterior (estado.env); senão, o
# padrão. Reinstalar sem repetir CONFD/CONF_NOME (pelo painel, ao aplicar ou restaurar, ou numa
# atualização) não pode criar uma segunda cópia em outro lugar (o nginx recusaria tudo duplicado).
_est="${AR_BACKUPS:-/var/backups/acesso-restrito}/estado.env"
if [ -z "${CONFD:-}" ] && [ -f "$_est" ]; then
  CONFD="$(sed -n 's/^CONFD=//p' "$_est" | head -1)"
  [ -n "${CONF_NOME:-}" ] || CONF_NOME="$(sed -n 's/^CONF_NOME=//p' "$_est" | head -1)"
fi
CONFD="${CONFD:-/etc/nginx/conf.d}"
CONF_NOME="${CONF_NOME:-acesso-restrito.conf}"

[ "$(id -u)" = 0 ] || { echo "Execute como root (sudo ./instalar.sh)."; exit 1; }

# ---- 1º: verificação prévia (nada é instalado nem alterado antes dela) --------------------
# O instalar-linux.sh já verifica (REQUISITOS_OK=1); pelo caminho manual, verifica aqui.
if [ "${REQUISITOS_OK:-0}" != 1 ]; then
  [ -x ./verificar-requisitos.sh ] || { echo "ERRO: verificar-requisitos.sh não encontrado (gere de novo com ./gerar.sh)."; exit 1; }
  OUVINTE="${OUVINTE:-0}" OUVINTE_PORTA="${OUVINTE_PORTA:-18090}" INSPECAO_PORTA="${INSPECAO_PORTA:-18089}" \
  FIREWALL_PROXY_RESTRITA="${FIREWALL_PROXY_RESTRITA:-0}" PORTA_AGENTES="${PORTA_AGENTES:-8443}" \
  PAINEL="${PAINEL:-0}" PAINEL_PORTA="${PAINEL_PORTA:-18091}" PAINEL_PORTA_REDE="${PAINEL_PORTA_REDE:-8090}" ./verificar-requisitos.sh || exit 1
fi

# ---- Versão: instalação nova, atualização ou reinstalação ----------------------
# A versão instalada fica em $CONF_DIR/versao.env; cada instalação vira uma linha em
# $AR_BACKUPS/versao-historico.log. Voltar para uma versão MAIS ANTIGA só de propósito
# (PERMITIR_DOWNGRADE=1): para desfazer uma atualização, o caminho é o reverter.sh.
VERSAO_NOVA="${SENTINELA_VERSAO:-}"
[[ "$VERSAO_NOVA" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "ERRO: versão do pacote não identificada (SENTINELA_VERSAO='$VERSAO_NOVA'). Gere de novo com ./gerar.sh."; exit 1; }
VERSAO_ARQ="$CONF_DIR/versao.env"
VERSAO_ANT="$(sed -n 's/^VERSAO=//p' "$VERSAO_ARQ" 2>/dev/null | head -1 || true)"
# a 1.0.0 não gravava a versão: instalação existente sem versao.env é a 1.0.0
if [ -z "$VERSAO_ANT" ] && [ -f "$CONF_DIR/instalacao.env" ]; then VERSAO_ANT=1.0.0; fi
if [ -z "$VERSAO_ANT" ]; then
  TIPO_INSTALACAO=nova; echo "== Sentinela Lite $VERSAO_NOVA: instalação nova"
elif [ "$VERSAO_ANT" = "$VERSAO_NOVA" ]; then
  TIPO_INSTALACAO=reinstalacao; echo "== Sentinela Lite $VERSAO_NOVA: reinstalação (mesma versão)"
elif [ "$(printf '%s\n%s\n' "$VERSAO_ANT" "$VERSAO_NOVA" | sort -V | head -1)" = "$VERSAO_ANT" ]; then
  TIPO_INSTALACAO=atualizacao; echo "== Sentinela Lite: atualização da versão $VERSAO_ANT para a $VERSAO_NOVA"
else
  TIPO_INSTALACAO=downgrade
  if [ "${PERMITIR_DOWNGRADE:-0}" != 1 ]; then
    echo "Instalação interrompida: está instalada a versão $VERSAO_ANT, MAIS NOVA que esta ($VERSAO_NOVA)."
    echo "  Use o pacote da versão mais nova, ou desfaça a atualização: sudo /var/backups/acesso-restrito/reverter.sh"
    echo "  Para voltar de versão mesmo assim (problema crítico na mais nova), na pasta deste pacote:"
    echo "      sudo PERMITIR_DOWNGRADE=1 ./instalar-linux.sh"
    exit 1
  fi
  echo "AVISO: voltando da versão $VERSAO_ANT para a $VERSAO_NOVA (PERMITIR_DOWNGRADE=1)."
fi

# ---- Dependências: instala sozinho o que faltar (nada para fazer à mão) -----------
instala_pacotes() { # pacote... (apt ou dnf)
  if command -v apt-get >/dev/null; then
    [ -n "${APT_ATUALIZADO:-}" ] || { apt-get update -q >/dev/null 2>&1 || true; APT_ATUALIZADO=1; }
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$@" >/dev/null 2>&1
  elif command -v dnf >/dev/null; then
    dnf install -y -q "$@" >/dev/null 2>&1
  else return 1; fi
}
faltam=()
for c in python3 curl openssl nft; do command -v "$c" >/dev/null || faltam+=("$c"); done
if [ ${#faltam[@]} -gt 0 ]; then
  pacotes=(); for c in "${faltam[@]}"; do [ "$c" = nft ] && pacotes+=(nftables) || pacotes+=("$c"); done
  echo "Instalando o que falta: ${pacotes[*]}..."
  instala_pacotes "${pacotes[@]}" || echo "AVISO: não consegui instalar ${pacotes[*]} (instale pelo gerenciador de pacotes)."
fi
if grep -q "^DOMINIOS=." acesso-restrito/letsencrypt.conf 2>/dev/null && ! command -v certbot >/dev/null; then
  echo "Instalando o certbot (certificado Let's Encrypt)..."
  if command -v dnf >/dev/null; then instala_pacotes epel-release || true; fi
  instala_pacotes certbot || echo "AVISO: não consegui instalar o certbot; o certificado fica provisório até instalar."
fi

# ---- nginx: sem nginx, ou com o da distribuição vulnerável, instala o OFICIAL ----
#      (nginx.org, com backup de /etc/nginx). Para não trocar: NGINX_OFICIAL=0
# nginx antigo demais para a configuração (ssl_reject_handshake: 1.19.4+), mesmo que a
# distribuição diga que não tem CVE aberta (ex.: Ubuntu 22.04 traz o 1.18)
nginx_antigo() {
  local v; v="$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
  [ -n "$v" ] && [ "$(printf '%s\n1.19.4\n' "$v" | sort -V | head -1)" != 1.19.4 ]
}
# A consulta às listas de vulnerabilidades (nginx.org, distribuição) roda UMA vez e a decisão usa esse
# resultado: duas consultas seguidas podiam discordar (fonte externa) e a instalação parava à toa.
nginx_ok=0
command -v nginx >/dev/null && ! nginx_antigo && ./acesso-restrito/verificar-nginx.sh >/dev/null 2>&1 && nginx_ok=1
if [ "$nginx_ok" = 0 ] && [ "${NGINX_OFICIAL:-1}" = 1 ]; then
  echo "Instalando o nginx oficial (nginx.org), com backup da configuração atual..."
  ./instalar-nginx-oficial.sh || { echo "ERRO: não foi possível instalar o nginx oficial (veja as mensagens acima)."; exit 1; }
fi
command -v nginx >/dev/null || { echo "nginx não instalado. Use: sudo ./instalar-nginx-oficial.sh"; exit 1; }
# Só instala sobre um nginx sem vulnerabilidades conhecidas
if [ "$nginx_ok" = 0 ] && ! ./acesso-restrito/verificar-nginx.sh; then
  if [ "${ACEITAR_NGINX_VULNERAVEL:-0}" != 1 ]; then
    echo
    echo "Instalação interrompida: o nginx deste servidor tem vulnerabilidades conhecidas."
    echo "  Corrija:  sudo ./instalar-nginx-oficial.sh   (repositório oficial nginx.org)"
    echo "  Ou, ciente do risco:  sudo ACEITAR_NGINX_VULNERAVEL=1 ./instalar.sh"
    exit 1
  fi
  echo "AVISO: prosseguindo com nginx vulnerável (ACEITAR_NGINX_VULNERAVEL=1)."
fi

# ---- Backup de TUDO que a proxy altera + reversão automática -----------------
# Qualquer falha daqui em diante devolve o servidor ao estado do backup.
# Reverter depois, a qualquer momento:  sudo /var/backups/acesso-restrito/reverter.sh
. ./acesso-restrito-backup.sh
ar_caminhos_validos || exit 1
ar_estado_original   # 1ª vez: fotografia do servidor antes da proxy (nunca apagada)
BK="$(ar_backup antes-da-instalacao)"
install -m 755 acesso-restrito-backup.sh reverter.sh desinstalar.sh restaurar.sh esus-preparar.sh sais-preparar.sh sentinela-backup.py "$AR_BACKUPS/"
ESUS_MEXIDO=""   # backup do e-SUS feito NESTA instalação (para reverter se algo falhar)
echo "Backup em $BK"
falhou() {
  trap - ERR
  echo "Falha na instalação (linha $1): revertendo para o backup..." >&2
  if ar_restaurar "$BK"; then echo "Servidor devolvido ao estado anterior." >&2
  else echo "ATENÇÃO: a reversão não validou no nginx. Veja: sudo $AR_BACKUPS/reverter.sh" >&2; fi
  if [ -n "$ESUS_MEXIDO" ]; then
    echo "Revertendo também o e-SUS..." >&2
    ./esus-preparar.sh reverter "$(basename "$ESUS_MEXIDO")" >&2 || true
  fi
  # rollback automático: a versão volta junto com a pasta restaurada
  ar_historico rollback-automatico "$VERSAO_NOVA" "$(ar_versao_instalada)" "instalação da $VERSAO_NOVA falhou na linha $1; voltou ao estado anterior"
  ar_espelhar >&2
  exit 1
}
trap 'falhou $LINENO' ERR
ar_grava_estado   # caminhos desta instalação (a reversão sabe o que remover)
# a página de exemplo do pacote do nginx.org ("Welcome to nginx") ocuparia a porta 80, que é da proxy
# (sem sistema cadastrado ainda, nada da proxy está na 80 para ficar na frente dela)
if [ -f /etc/nginx/conf.d/default.conf ] && grep -q '/usr/share/nginx/html' /etc/nginx/conf.d/default.conf \
   && grep -qE 'server_name[[:space:]]+localhost;' /etc/nginx/conf.d/default.conf; then
  mv /etc/nginx/conf.d/default.conf /etc/nginx/conf.d/default.conf.desativado
  echo "conf.d/default.conf (página de exemplo do nginx.org) desativado: a porta 80 é da proxy."
fi


mkdir -p "$CONF_DIR/ssl" "$WWW_DIR"
# Instalação depois de "reverter.sh --remover" começa do zero, como a primeira. Voltar à configuração
# de antes é com "acesso-restrito restaurar". RESTAURAR_DADOS=1 traz só as rotas extras e as listas
# de zonas/bloqueios guardadas pelo --remover (o caminho antigo, mantido para quem já usa).
if [ -d "$AR_BACKUPS/dados-anteriores" ] && [ ! -e "$CONF_DIR/listas/zonas.conf" ] && [ "${RESTAURAR_DADOS:-0}" = 1 ]; then
  cp -a "$AR_BACKUPS/dados-anteriores/." "$CONF_DIR/"
  echo "Rotas extras e listas de zonas/bloqueios da instalação anterior restauradas."
fi
rm -rf "$CONF_DIR/sistemas"
cp -r acesso-restrito/sistemas "$CONF_DIR/"
# clientes (CLIENTES no .env): rede interna de cada um; recriada a cada instalação
rm -rf "$CONF_DIR/clientes"; [ -d acesso-restrito/clientes ] && cp -r acesso-restrito/clientes "$CONF_DIR/"
cp acesso-restrito/*.conf "$CONF_DIR/"
# painel administrativo: o bloco do nginx (PAINEL=1 + PAINEL_DOMINIO) e o segredo que o nginx
# manda ao painel (X-AR-Proxy: prova que o pedido passou por aqui). O segredo não muda entre
# reinstalações; o painel o recebe pelo arquivo de ambiente do serviço.
rm -rf "$CONF_DIR/painel"; mkdir -p "$CONF_DIR/painel"
if [ -d acesso-restrito/painel ]; then cp acesso-restrito/painel/*.conf "$CONF_DIR/painel/"; fi
mkdir -p /etc/sentinela-lite; chmod 750 /etc/sentinela-lite
PSEG=/etc/sentinela-lite/painel-segredo
if ! grep -qxE '[0-9a-f]{64}' "$PSEG" 2>/dev/null; then
  ( umask 077; od -An -N32 -tx1 /dev/urandom | tr -d ' \n' > "$PSEG" )
fi
( umask 077; printf '# GERADO pelo instalador: prova ao painel que o pedido veio deste nginx (não copie)\nproxy_set_header   X-AR-Proxy         "%s";\n' "$(cat "$PSEG")" > "$CONF_DIR/painel-segredo.conf" )
# zonas e bloqueios: as listas são do administrador; só cria se não existirem
mkdir -p "$CONF_DIR/listas"; cp -n acesso-restrito/listas/*.conf "$CONF_DIR/listas/"
chmod 600 "$CONF_DIR/listas/agentes.conf"   # tokens dos agentes das UBS (segredo)
install -m 755 acesso-restrito/ouvinte.py acesso-restrito/redes-confiaveis.sh acesso-restrito/geo-paises.py "$CONF_DIR/"
# opções ligadas nesta instalação (o diagnóstico confere se cada uma está funcionando)
{ for k in BLOQUEAR_ACESSO_DIRETO CONFINAR_NGINX ATUALIZACAO_AUTOMATICA OUVINTE OUVINTE_PORTA AGENTE_EXPIRA AUTOBLOQUEIO AUTOBLOQUEIO_LIMITE AUTOBLOQUEIO_HORAS FIREWALL_RESTRITO FIREWALL_PROXY_RESTRITA PORTA_AGENTES IPS_GESTAO INSPECAO_PORTA GEOBLOQUEIO GEO_PAISES PAINEL PAINEL_PORTA PAINEL_PORTA_REDE PAINEL_DOMINIO; do
    printf '%s=%q
' "$k" "${!k:-}"; done; } > "$CONF_DIR/instalacao.env"
printf 'FIREWALL_RESTRITO=%q\nPORTAS_PUBLICAS=%q\nIPS_GESTAO=%q\nFIREWALL_PROXY_RESTRITA=%q\nPORTA_AGENTES=%q\nOUVINTE=%q\n' \
  "${FIREWALL_RESTRITO:-0}" "${PORTAS_PUBLICAS:-80,443}" "${IPS_GESTAO:-}" "${FIREWALL_PROXY_RESTRITA:-0}" "${PORTA_AGENTES:-8443}" "${OUVINTE:-0}" > "$CONF_DIR/redes-confiaveis.env"
install -m 755 acesso-restrito-ferramenta.sh /usr/local/sbin/acesso-restrito
install -m 755 acesso-restrito/letsencrypt.sh "$CONF_DIR/letsencrypt.sh"
install -m 755 acesso-restrito/verificar-nginx.sh "$CONF_DIR/verificar-nginx.sh"
# certificados: não sobrescreve os existentes (ex.: Let's Encrypt já emitido)
cp -rn acesso-restrito/ssl/. "$CONF_DIR/ssl/" 2>/dev/null || true
chmod 700 "$CONF_DIR/ssl"; find "$CONF_DIR/ssl" -name '*key*.pem' -exec chmod 600 {} +
cp -r www/. "$WWW_DIR/"
cp conf.d/acesso-restrito.conf "$CONFD/$CONF_NOME"

# APENAS_DOMINIO: o servidor "pega-tudo" (default_server) só entra se nenhum
# outro site do servidor já for o padrão das portas 80/443.
outro_padrao="$( { nginx -T 2>/dev/null || true; } | awk -v ar="$CONF_DIR/" '
  /^# configuration file / { f = $4; sub(/:$/, "", f); next }
  /^[[:space:]]*listen[^;#]*default_server/ && index(f, ar) != 1 { print f }' | sort -u | paste -sd' ' -)"
if [ -n "$outro_padrao" ] && grep -q default_server "$CONF_DIR/apenas-dominio.conf"; then
  printf '# APENAS_DOMINIO desativado na instalação: o padrão das portas já é de outro site\n# (%s).\n' "$outro_padrao" > "$CONF_DIR/apenas-dominio.conf"
  echo "AVISO: outro site já é o padrão das portas 80/443 ($outro_padrao)."
  echo "       Acesso por IP/domínio desconhecido segue a regra dele, não a da proxy."
fi

nginx -t

# ---- e-SUS deste servidor (ESUS_PREPARAR=auto|1|0) --------------------------
# Antes de a proxy assumir as portas: desliga o SSL próprio do e-SUS e o tira da
# 80/443, COM BACKUP (o primeiro é o "original"). auto = só se o e-SUS estiver aqui.
# Reverter só o e-SUS: sudo $AR_BACKUPS/esus-preparar.sh reverter
# Sem sistema publicado (instalação nova: os sistemas entram pelo assistente do painel), o nginx não usa
# a 80/443 e o e-SUS fica como está; a preparação acontece quando o primeiro sistema for aplicado.
if [ "${ESUS_PREPARAR:-auto}" != 0 ] && [ -n "${PORTAS_SISTEMAS:-}" ]; then
  esus_antes="$(cat "$AR_BACKUPS/esus/estado.env" 2>/dev/null || true)"
  rc=0; ./esus-preparar.sh aplicar || rc=$?
  case "$rc" in
    0) esus_depois="$(cat "$AR_BACKUPS/esus/estado.env" 2>/dev/null || true)"
       [ "$esus_depois" != "$esus_antes" ] && ESUS_MEXIDO="$(sed -n 's/^ULTIMO_BACKUP=//p' "$AR_BACKUPS/esus/estado.env")" ;;
    3) if [ "${ESUS_PREPARAR:-auto}" = 1 ]; then echo "ERRO: ESUS_PREPARAR=1, mas o e-SUS não foi encontrado (ESUS_DIR)." >&2; falhou $LINENO; fi
       echo "e-SUS não está neste servidor: nada a preparar." ;;
    *) echo "ERRO: a preparação do e-SUS falhou (o e-SUS foi devolvido ao estado anterior)." >&2; falhou $LINENO ;;
  esac
fi

# O reload "dá certo" mesmo quando o processo principal do nginx recusa a configuração nova
# (ex.: porta já ocupada, certificado num caminho que o nginx confinado não enxerga): ele
# segue com a antiga e só registra no error.log. Confere se subiram processos novos.
nginx_filhos() {
  local m; m="$(systemctl show -p MainPID --value nginx 2>/dev/null || true)"
  { [ -n "$m" ] && [ "$m" != 0 ]; } || m="$(pgrep -o -x nginx 2>/dev/null || true)"
  [ -n "$m" ] || return 0
  { pgrep -P "$m" 2>/dev/null || true; } | sort | paste -sd' ' -
}
recarregar_nginx() {
  local antes i; antes="$(nginx_filhos)"
  systemctl reload nginx 2>/dev/null || nginx -s reload
  [ -n "$antes" ] || return 0   # o nginx não estava no ar: nada a comparar
  for i in $(seq 30); do sleep 0.5; [ "$(nginx_filhos)" != "$antes" ] && return 0; done
  echo "ERRO: o nginx não aplicou a configuração nova. Últimas linhas do error.log:" >&2
  tail -n 3 /var/log/nginx/error.log >&2 2>/dev/null || true
  return 1
}
recarregar_nginx || falhou $LINENO
echo "OK: proxy instalada e nginx recarregado."

# Bloqueia o acesso DIRETO às portas internas (ex.: e-SUS :8080). Sem isso,
# quem acessa IP:8080 contorna a proxy. Desative com BLOQUEAR_ACESSO_DIRETO=0.
if [ -f acesso-restrito/firewall.nft ] && [ "${BLOQUEAR_ACESSO_DIRETO:-1}" = 1 ]; then
  command -v nft >/dev/null || { apt-get install -y -q nftables 2>/dev/null || dnf install -y nftables; }
  cp acesso-restrito/firewall.nft "$CONF_DIR/firewall.nft"
  install -m 644 acesso-restrito/acesso-restrito-firewall.service /etc/systemd/system/acesso-restrito-firewall.service
  systemctl daemon-reload
  systemctl enable acesso-restrito-firewall.service >/dev/null 2>&1
  systemctl restart acesso-restrito-firewall.service
  echo "Acesso direto de fora bloqueado nas portas internas: $(tr '\n' ' ' < acesso-restrito/portas-internas.conf)"
elif [ -f acesso-restrito/firewall.nft ]; then
  echo "AVISO: BLOQUEAR_ACESSO_DIRETO=0 — garanta por outro firewall que as portas internas"
  echo "       ($(tr '\n' ' ' < acesso-restrito/portas-internas.conf)) não são acessíveis de fora, senão a proxy é contornada."
fi

# ---- Confinamento do processo (systemd) -------------------------------------
# Limita o estrago se uma falha do nginx for explorada. Desative: CONFINAR_NGINX=0.
DROPIN=/etc/systemd/system/nginx.service.d/acesso-restrito-confinamento.conf
if command -v systemctl >/dev/null && systemctl cat nginx >/dev/null 2>&1; then
  if [ "${CONFINAR_NGINX:-1}" = 1 ]; then
    if ! cmp -s acesso-restrito/nginx-confinamento.conf "$DROPIN"; then
      mkdir -p "$(dirname "$DROPIN")"
      install -m 644 acesso-restrito/nginx-confinamento.conf "$DROPIN"
      systemctl daemon-reload
      if systemctl restart nginx && sleep 2 && systemctl is-active --quiet nginx; then
        echo "Confinamento do nginx (systemd) ativo."
      else
        echo "AVISO: o nginx não subiu confinado; confinamento desfeito." >&2
        rm -f "$DROPIN"; systemctl daemon-reload; systemctl restart nginx
      fi
    else echo "Confinamento do nginx (systemd) já ativo."; fi
  elif [ -f "$DROPIN" ]; then
    rm -f "$DROPIN"; systemctl daemon-reload; systemctl restart nginx
    echo "Confinamento do nginx removido (CONFINAR_NGINX=0)."
  fi
fi

# ---- Atualização automática do nginx --------------------------------------
# Debian/Ubuntu: unattended-upgrades passa a instalar sozinho as versões novas
# do repositório oficial nginx.org; depois da troca, pos-atualizacao.sh valida
# a configuração e reinicia. Um timer diário confere as CVEs no nginx.org.
APTCONF=/etc/apt/apt.conf.d/52acesso-restrito-nginx
install -m 755 acesso-restrito/pos-atualizacao.sh "$CONF_DIR/pos-atualizacao.sh"
if [ "${ATUALIZACAO_AUTOMATICA:-1}" = 1 ]; then
  if command -v apt-get >/dev/null; then
    dpkg -s unattended-upgrades >/dev/null 2>&1 || apt-get install -y -q unattended-upgrades >/dev/null       || echo "AVISO: não foi possível instalar o unattended-upgrades (sem internet?)." >&2
    cat > "$APTCONF" <<EOF
// GERADO por nginx-acesso-restrito-ip (ATUALIZACAO_AUTOMATICA=1)
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Origins-Pattern { "origin=nginx,codename=\${distro_codename},label=nginx"; };
DPkg::Post-Invoke { "if [ -x $CONF_DIR/pos-atualizacao.sh ]; then $CONF_DIR/pos-atualizacao.sh || true; fi"; };
EOF
    politica="$(apt-cache policy nginx 2>/dev/null || true)"   # sem pipe: grep -q + pipefail = SIGPIPE
    [[ "$politica" == *nginx.org/packages* ]] \
      && echo "Atualização automática do nginx (nginx.org) ativa." \
      || echo "AVISO: o nginx não vem do nginx.org; a atualização automática segue a da distribuição (use instalar-nginx-oficial.sh)."
  elif command -v dnf >/dev/null; then
    dnf install -y -q dnf-automatic >/dev/null && systemctl enable --now dnf-automatic-install.timer >/dev/null 2>&1 \
      && echo "Atualização automática via dnf-automatic ativa (todos os pacotes)." \
      || echo "AVISO: não foi possível ativar o dnf-automatic." >&2
  fi
  cat > /etc/systemd/system/acesso-restrito-verificar.service <<EOF
[Unit]
Description=Confere o nginx contra os avisos de segurança do nginx.org
After=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/sh -c '$CONF_DIR/verificar-nginx.sh || logger -p user.warning -t nginx-acesso-restrito "nginx com vulnerabilidade conhecida: rode $CONF_DIR/verificar-nginx.sh"'
ExecStart=-/usr/local/sbin/acesso-restrito diagnostico --registrar
EOF
  cat > /etc/systemd/system/acesso-restrito-verificar.timer <<EOF
[Unit]
Description=Verificação diária do nginx (nginx-acesso-restrito-ip)
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload; systemctl enable --now acesso-restrito-verificar.timer >/dev/null 2>&1
else
  rm -f "$APTCONF"
  systemctl disable --now acesso-restrito-verificar.timer >/dev/null 2>&1 || true
  echo "Atualização automática desativada (ATUALIZACAO_AUTOMATICA=0): atualize o nginx manualmente."
fi

# ---- Faixas de IP por país (bloqueio por país e origem dos acessos no painel) -----------
# Listas oficiais dos registros regionais, atualizadas todo dia (geo-paises.py). A primeira
# carga roda em segundo plano (não atrasa a instalação); até lá ninguém é bloqueado por país.
cat > /etc/systemd/system/acesso-restrito-geo.service <<EOF
[Unit]
Description=Faixas de IP por país (nginx-acesso-restrito-ip)
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 $CONF_DIR/geo-paises.py --listas $CONF_DIR/listas --paises ${GEO_PAISES:-BR}${GEO_FONTE:+ --fonte $GEO_FONTE}
EOF
cat > /etc/systemd/system/acesso-restrito-geo.timer <<EOF
[Unit]
Description=Atualização diária das faixas de IP por país (nginx-acesso-restrito-ip)
[Timer]
OnCalendar=daily
RandomizedDelaySec=2h
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload; systemctl enable --now acesso-restrito-geo.timer >/dev/null 2>&1 || true
geo_atual="$(sed -n 's/^# Países permitidos: \([A-Z, ]*\) (.*/\1/p' "$CONF_DIR/listas/paises-permitidos.conf" 2>/dev/null | tr -d ' ')"
if [ ! -s "$CONF_DIR/listas/paises.db" ] || [ "$geo_atual" != "${GEO_PAISES:-BR}" ]; then
  systemctl start --no-block acesso-restrito-geo.service >/dev/null 2>&1 || true
fi
[ "${GEOBLOQUEIO:-0}" = 1 ] && echo "Bloqueio por país LIGADO: só ${GEO_PAISES:-BR} chega aos sistemas (rede interna, zonas e agentes sempre passam)."

# ---- Ouvinte dos agentes das UBS (OUVINTE=1) --------------------------------
OUV=/etc/systemd/system/acesso-restrito-ouvinte.service
if [ "${OUVINTE:-0}" = 1 ]; then
  command -v python3 >/dev/null || { apt-get install -y -q python3 >/dev/null 2>&1 || dnf install -y -q python3 >/dev/null 2>&1; }
  cat > "$OUV" <<EOF
[Unit]
Description=Ouvinte dos agentes das UBS (nginx-acesso-restrito-ip)
After=network.target nginx.service
[Service]
Environment=CONF_DIR=$CONF_DIR OUVINTE_PORTA=${OUVINTE_PORTA:-18090} AGENTE_EXPIRA=${AGENTE_EXPIRA:-1800}
Environment=AUTOBLOQUEIO=${AUTOBLOQUEIO:-1} AUTOBLOQUEIO_LIMITE=${AUTOBLOQUEIO_LIMITE:-20} AUTOBLOQUEIO_HORAS=${AUTOBLOQUEIO_HORAS:-24}
ExecStart=/usr/bin/python3 $CONF_DIR/ouvinte.py
Restart=always
RestartSec=5
NoNewPrivileges=yes
# sem PrivateTmp e com a pasta pessoal só para leitura: o "nginx -t" que o ouvinte roda
# precisa enxergar os certificados onde o .env aponta (podem estar em /tmp ou /home)
ProtectHome=read-only
ProtectSystem=full
ReadWritePaths=$CONF_DIR/listas /var/log/nginx /var/cache/nginx /run
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload; systemctl enable acesso-restrito-ouvinte.service >/dev/null 2>&1; systemctl restart acesso-restrito-ouvinte.service
  echo "Ouvinte dos agentes das UBS ativo (127.0.0.1:${OUVINTE_PORTA:-18090}; expira em ${AGENTE_EXPIRA:-1800}s). Cadastre: sudo acesso-restrito agente novo <UNIDADE>"
  if [ "${AUTOBLOQUEIO:-1}" = 1 ]; then
    echo "Bloqueio automático de robôs ligado: ${AUTOBLOQUEIO_LIMITE:-20} tentativas em 10 min na rota dos agentes = bloqueio por ${AUTOBLOQUEIO_HORAS:-24} h. Ver e reverter: sudo acesso-restrito bloqueios"
  else echo "Bloqueio automático de robôs desligado (AUTOBLOQUEIO=0)."; fi
elif [ -f "$OUV" ]; then
  systemctl disable --now acesso-restrito-ouvinte.service >/dev/null 2>&1; rm -f "$OUV"; systemctl daemon-reload
fi

# ---- Firewall restrito às redes confiáveis (FIREWALL_RESTRITO=1) ---------------
REM=/etc/systemd/system/acesso-restrito-redes.service
if [ "${FIREWALL_RESTRITO:-0}" = 1 ]; then
  if "$CONF_DIR/redes-confiaveis.sh" aplicar; then    # com salvaguardas (recusa trancar você fora)
    printf '[Unit]
Description=Firewall restrito as redes confiaveis (nginx-acesso-restrito-ip)
After=network.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=%s/redes-confiaveis.sh aplicar --automatico
[Install]
WantedBy=multi-user.target
' "$CONF_DIR" > "$REM"
    systemctl daemon-reload; systemctl enable acesso-restrito-redes.service >/dev/null 2>&1
  else
    echo "AVISO: o firewall NÃO foi restringido (veja a mensagem acima). O resto da instalação segue normal."
  fi
elif [ -f "$REM" ] || nft list table inet ar_redes >/dev/null 2>&1; then
  systemctl disable acesso-restrito-redes.service >/dev/null 2>&1; rm -f "$REM"; systemctl daemon-reload
  nft delete table inet ar_redes 2>/dev/null || true; echo "Firewall restrito desligado (FIREWALL_RESTRITO=0)."
fi

sis_pub="$(cat "$CONF_DIR"/sistemas/*.conf 2>/dev/null | grep -h "server_name" | sort -u | sed 's/^ */  /' || true)"
echo "${sis_pub:-  (nenhum sistema publicado ainda: só o painel administrativo)}"

ar_espelhar   # segunda cópia dos backups, fora de /var/backups
trap - ERR    # instalação concluída: daqui em diante nada é revertido

# versão instalada (só agora, com tudo aplicado; a reversão traz de volta a versao.env anterior)
agora="$(date '+%Y-%m-%d %H:%M:%S')"
printf '# Sentinela Lite: versão instalada (gravado pelo instalador; não edite)\nCOMPONENTE=proxy\nVERSAO=%s\nVERSAO_ANTERIOR=%s\nINSTALACAO=%s\nINSTALADO_EM=%s\n' \
  "$VERSAO_NOVA" "$VERSAO_ANT" "$TIPO_INSTALACAO" "$agora" > "$VERSAO_ARQ"
ar_historico "$TIPO_INSTALACAO" "$VERSAO_ANT" "$VERSAO_NOVA"

# ---- Configuração pelo painel: guarda o gerador e o .env neste servidor ---------------
# O painel administrativo reaplica a configuração (painel.env) sem precisar da pasta do
# pacote: gerador em /usr/local/lib/sentinela-lite/pacote, .env em /etc/sentinela-lite.
SL=/etc/sentinela-lite; PAC=/usr/local/lib/sentinela-lite/pacote
RAIZ_PACOTE="$(cd ../.. 2>/dev/null && pwd || true)"
if [ -f "$RAIZ_PACOTE/gerar.sh" ] && [ -d "$RAIZ_PACOTE/templates" ]; then
  { mkdir -p "$SL" && chmod 750 "$SL"
    if [ "$RAIZ_PACOTE" != "$PAC" ]; then
      rm -rf "$PAC.novo" && mkdir -p "$PAC.novo" &&
      cp -r "$RAIZ_PACOTE/gerar.sh" "$RAIZ_PACOTE/templates" "$RAIZ_PACOTE/scripts" "$RAIZ_PACOTE/VERSION" "$RAIZ_PACOTE/versoes-seguras.conf" "$PAC.novo/" &&
      rm -rf "$PAC" && mv "$PAC.novo" "$PAC"
    fi
    eo="${ENV_ORIGEM:-$RAIZ_PACOTE/.env}"
    if [ -f "$eo" ] && [ "$(readlink -f "$eo")" != "$SL/sentinela.env" ]; then install -m 600 "$eo" "$SL/sentinela.env"; fi
    # a pasta do pacote de onde veio o .env: o desinstalador o tira do caminho (a próxima instalação
    # dali começa do zero, como no Windows; a configuração fica no backup da desinstalação)
    if [ -z "${ENV_ORIGEM:-}" ] && [ "$RAIZ_PACOTE" != "$PAC" ] && [ -f "$RAIZ_PACOTE/.env" ]; then printf '%s\n' "$RAIZ_PACOTE" > "$SL/pacote-origem"; fi
  } || echo "AVISO: não consegui guardar o gerador em $PAC (a configuração pelo painel não vai funcionar)."
fi

# ---- Painel administrativo (PAINEL=1) ------------------------------------------------
# Conta própria sem privilégio (sentinela-painel), serviço só em 127.0.0.1 e, para as ações,
# sudo restrito à lista fechada da ferramenta. PAINEL=0 desliga: a configuração feita pelo
# painel (painel.env) continua valendo; os dados dele (administrador, auditoria) ficam guardados.
PNL=/usr/local/lib/sentinela-lite/painel; PSVC=/etc/systemd/system/sentinela-painel.service
PSUDO=/etc/sudoers.d/sentinela-painel; PENVS="$SL/painel-servico.env"; PDADOS=/var/lib/sentinela-painel
if [ "${PAINEL:-0}" = 1 ]; then
  command -v python3 >/dev/null || instala_pacotes python3 || true
  command -v sudo >/dev/null || instala_pacotes sudo || true
  if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then
    echo "AVISO: o painel precisa do Python 3.8 ou mais novo (aqui: $(python3 -V 2>&1 || echo ausente)). Painel NÃO instalado; o resto segue normal."
  elif ! command -v sudo >/dev/null || ! command -v visudo >/dev/null; then
    echo "AVISO: o painel precisa do sudo (não consegui instalar). Painel NÃO instalado; o resto segue normal."
  else
    painel_mudou=0
    # código: vem do pacote (no "aplicar" pelo painel o pacote é o guardado, sem o painel: fica o atual)
    if [ -f "$RAIZ_PACOTE/painel/sentinela-painel.py" ] && [ "$RAIZ_PACOTE" != "$PAC" ]; then
      rm -rf "$PNL.novo" && mkdir -p "$PNL.novo" &&
      cp -r "$RAIZ_PACOTE/painel/sentinela" "$RAIZ_PACOTE/painel/sentinela-painel.py" "$PNL.novo/" &&
      find "$PNL.novo" -name __pycache__ -prune -exec rm -rf {} + &&
      chown -R root:root "$PNL.novo" && chmod -R u=rwX,go=rX "$PNL.novo"
      if ! diff -rq "$PNL.novo" "$PNL" >/dev/null 2>&1; then rm -rf "$PNL" && mv "$PNL.novo" "$PNL"; painel_mudou=1; else rm -rf "$PNL.novo"; fi
    fi
    if [ ! -f "$PNL/sentinela-painel.py" ]; then
      echo "AVISO: o código do painel não está no pacote ($RAIZ_PACOTE/painel). Painel NÃO instalado."
    else
      getent group sentinela-painel >/dev/null || groupadd --system sentinela-painel
      id sentinela-painel >/dev/null 2>&1 || useradd --system --gid sentinela-painel --home-dir "$PDADOS" --no-create-home \
        --shell /usr/sbin/nologin --comment "Sentinela Lite - painel administrativo" sentinela-painel
      install -d -o sentinela-painel -g sentinela-painel -m 700 "$PDADOS"
      # o painel lê (sem poder mudar) o estado dos agentes; os tokens (agentes.conf) nunca
      for f in agentes-estado.json agentes-maquinas.json agentes-eventos.jsonl zonas-dinamicas.conf alteracoes.log; do
        if [ -f "$CONF_DIR/listas/$f" ]; then chgrp sentinela-painel "$CONF_DIR/listas/$f"; chmod 640 "$CONF_DIR/listas/$f"; fi
      done
      sed -E 's/^([[:space:]]*[A-Z][A-Z0-9_]{1,30})[[:space:]]+[0-9a-f]{64}/\1 -/' "$CONF_DIR/listas/agentes.conf" > "$CONF_DIR/listas/agentes-unidades.conf" 2>/dev/null || true
      if [ -f "$CONF_DIR/listas/agentes-unidades.conf" ]; then chgrp sentinela-painel "$CONF_DIR/listas/agentes-unidades.conf"; chmod 640 "$CONF_DIR/listas/agentes-unidades.conf"; fi
      # ambiente do serviço (o segredo do nginx vai aqui: só root e a conta do painel leem)
      penv_novo="$(printf '%s\n' "# GERADO pelo instalador (PAINEL_* do .env); não edite: reinstale" \
        "PAINEL_PORTA=${PAINEL_PORTA:-18091}" "PAINEL_DADOS=$PDADOS" "PAINEL_CONF_DIR=$CONF_DIR" \
        "PAINEL_DOMINIO=${PAINEL_DOMINIO:-}" "PAINEL_LOG_ACESSO=${LOG_DIR:-/var/log/nginx}/acesso-restrito-access.log" \
        "PAINEL_SEGREDO_PROXY=$(cat "$PSEG")" "PAINEL_2FA=${PAINEL_2FA:-0}" "PAINEL_SESSAO_MIN=${PAINEL_SESSAO_MIN:-15}" \
        "PAINEL_IPINFO_TOKEN=${PAINEL_IPINFO_TOKEN:-}")"   # só PAINEL_* (o painel não muda): mudar aqui reinicia o serviço
      # o domínio do painel muda pelo próprio painel ("Aplicar"): ele relê o domínio do nginx sozinho, sem
      # reiniciar (reiniciar no meio derrubaria a aplicação que ele mesmo pediu)
      [ "$(grep -v '^PAINEL_DOMINIO=' "$PENVS" 2>/dev/null || true)" = "$(printf '%s\n' "$penv_novo" | grep -v '^PAINEL_DOMINIO=')" ] || painel_mudou=1
      [ "$(cat "$PENVS" 2>/dev/null || true)" = "$penv_novo" ] || printf '%s\n' "$penv_novo" > "$PENVS"
      chown root:sentinela-painel "$PENVS"; chmod 640 "$PENVS"
      # sudo: só as ações do painel (lista fechada), sem senha; AR_QUEM/AR_IP_ADMIN passam
      # (quem fez, e a proteção contra bloquear o próprio IP). Nada mais passa do ambiente.
      F=/usr/local/sbin/acesso-restrito
      sudo_tmp="$(mktemp)"
      cat > "$sudo_tmp" <<EOF
# GERADO pelo instalador do Sentinela Lite: o painel administrativo (conta sentinela-painel)
# roda como root SÓ estas ações da ferramenta. Não edite: reinstale.
Defaults!$F env_keep += "AR_QUEM AR_IP_ADMIN"
sentinela-painel ALL=(root) NOPASSWD: $F liberar *, $F bloquear *, $F remover *, $F desbloquear *, \\
    $F falso-positivo remover *, $F agente novo *, $F agente revogar *, $F agente desvincular *, \\
    $F diagnostico, $F saude, $F config mostrar, $F config situacao, $F config aplicar *, \\
    $F config confirmar *, $F config reverter *, $F sistemas detectar, \\
    $F sistemas ajustar esus, $F sistemas ajustar sais, $F sistemas reverter esus, $F sistemas reverter sais, \\
    $F backups listar, $F backups guardar esus, $F backups guardar sais, $F backups guardar sentinela, \\
    $F backups restaurar *, $F backups exportar *, $F backups importar *
EOF
      if visudo -cf "$sudo_tmp" >/dev/null; then install -m 440 -o root -g root "$sudo_tmp" "$PSUDO"
      else echo "AVISO: a regra do sudo do painel foi recusada pelo visudo; as ações pelo painel não vão funcionar."; fi
      rm -f "$sudo_tmp"
      grupos="$(getent group adm >/dev/null && echo adm)"   # o log de acesso do nginx (origem dos acessos)
      unit_novo="[Unit]
Description=Sentinela Lite - painel administrativo (127.0.0.1:${PAINEL_PORTA:-18091})
After=network.target nginx.service
[Service]
User=sentinela-painel
Group=sentinela-painel
${grupos:+SupplementaryGroups=$grupos}
EnvironmentFile=$PENVS
ExecStart=/usr/bin/env python3 $PNL/sentinela-painel.py servir
WorkingDirectory=$PDADOS
UMask=0077
Restart=always
RestartSec=5
# o sudo das ações roda neste mesmo ambiente: nada de NoNewPrivileges nem sistema só leitura
# (as ações gravam em /etc). Nada de PrivateDevices/SystemCallFilter: no systemd do Ubuntu 22.04
# eles implicam NoNewPrivileges e o sudo deixa de funcionar. Isolamento que não atrapalha:
PrivateTmp=yes
ProtectHome=read-only
[Install]
WantedBy=multi-user.target"
      [ "$(cat "$PSVC" 2>/dev/null || true)" = "$unit_novo" ] || { printf '%s\n' "$unit_novo" > "$PSVC"; painel_mudou=1; }
      # SELinux (AlmaLinux/RHEL): o nginx precisa conectar no painel em 127.0.0.1
      if command -v getenforce >/dev/null && [ "$(getenforce 2>/dev/null)" = Enforcing ]; then setsebool -P httpd_can_network_connect 1 2>/dev/null || true; fi
      systemctl daemon-reload; systemctl enable sentinela-painel.service >/dev/null 2>&1
      # só reinicia se algo do painel mudou: o "aplicar" feito PELO painel roda este instalador
      # dentro do próprio serviço (reiniciar ali interromperia a aplicação no meio)
      if [ "$painel_mudou" = 1 ] || ! systemctl is-active --quiet sentinela-painel; then systemctl restart sentinela-painel.service; fi
      echo "Painel administrativo ativo: na rede interna http://$(hostname -I 2>/dev/null | awk '{print $1}'):${PAINEL_PORTA_REDE:-8090}$([ -n "${PAINEL_DOMINIO:-}" ] && echo "; de fora: https://$PAINEL_DOMINIO/")."
      if ! runuser -u sentinela-painel -- env PAINEL_DADOS="$PDADOS" python3 "$PNL/sentinela-painel.py" mostrar >/dev/null 2>&1; then
        echo "  Crie o administrador do painel (num terminal): sudo acesso-restrito painel criar-admin --gerar"
      fi
    fi
  fi
elif [ -f "$PSVC" ] || [ -f "$PSUDO" ]; then
  systemctl disable --now sentinela-painel.service >/dev/null 2>&1 || true
  rm -f "$PSVC" "$PSUDO"; systemctl daemon-reload
  echo "Painel administrativo desligado (PAINEL=0): a configuração feita por ele continua valendo."
fi

# ---- Certificado Let's Encrypt: emite sozinho enquanto o atual for o PROVISÓRIO ----
. acesso-restrito/letsencrypt.conf 2>/dev/null || true
provisorio=0
IFS=, read -r -a doms_le <<< "${DOMINIOS:-}"
for d in "${doms_le[@]}"; do
  c="${SSL_DIR:-$CONF_DIR/ssl}/$d/fullchain.pem"; [ -f "$c" ] || continue
  e="$(openssl x509 -noout -issuer -nameopt RFC2253 -in "$c" 2>/dev/null | cut -d= -f2-)"
  s="$(openssl x509 -noout -subject -nameopt RFC2253 -in "$c" 2>/dev/null | cut -d= -f2-)"
  [ -n "$e" ] && [ "$e" = "$s" ] && provisorio=1
done
if [ "$provisorio" = 1 ]; then
  echo; echo "Emitindo o certificado HTTPS (Let's Encrypt)..."
  if "$CONF_DIR/letsencrypt.sh"; then echo "OK: certificado emitido; a renovação é automática."
  else
    echo "ATENÇÃO: o certificado HTTPS ainda não foi emitido. A proteção segue no ar com um certificado provisório"
    echo "  (o navegador mostra 'não seguro'). Confira: 1) o domínio aponta para o IP público deste servidor;"
    echo "  2) a porta 80 está aberta para a internet. Depois rode: sudo $CONF_DIR/letsencrypt.sh"
  fi
fi

# ---- Autodiagnóstico: tudo o que foi instalado consegue rodar? -----------------
echo; /usr/local/sbin/acesso-restrito diagnostico --registrar ||   echo "ATENÇÃO: o diagnóstico encontrou problema(s) acima. Corrija e rode: sudo acesso-restrito diagnostico"
