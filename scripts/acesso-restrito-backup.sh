#!/usr/bin/env bash
# Biblioteca de backup e reversão (usada por instalar.sh e reverter.sh).
# Conhece TODOS os caminhos que a proxy altera no servidor. Cada backup guarda
# esses caminhos como estavam, e a reversão devolve exatamente aquele estado:
# o que não existia é removido, o que existia volta. Os certificados atuais
# são mantidos (não "voltam no tempo"), exceto em --remover.

AR_BACKUPS="${AR_BACKUPS:-/var/backups/acesso-restrito}"   # onde ficam os backups
AR_MANTER="${AR_MANTER:-15}"                                # quantos backups manter
AR_UNIDADES="acesso-restrito-firewall.service acesso-restrito-verificar.timer acesso-restrito-geo.timer acesso-restrito-geo.service acesso-restrito-ouvinte.service acesso-restrito-redes.service"
AR_DROPIN=/etc/systemd/system/nginx.service.d/acesso-restrito-confinamento.conf

# Caminhos gerenciados para um estado (CONF_DIR, WWW_DIR, CONFD, CONF_NOME)
ar_caminhos() {
  printf '%s\n' "${CONF_DIR:-/etc/nginx/acesso-restrito}" "${WWW_DIR:-/var/www/acesso-restrito}" \
    "${CONFD:-/etc/nginx/conf.d}/${CONF_NOME:-acesso-restrito.conf}" \
    /etc/systemd/system/acesso-restrito-firewall.service \
    /etc/systemd/system/acesso-restrito-verificar.service \
    /etc/systemd/system/acesso-restrito-verificar.timer \
    /etc/systemd/system/acesso-restrito-geo.service \
    /etc/systemd/system/acesso-restrito-geo.timer \
    /etc/systemd/system/acesso-restrito-ouvinte.service \
    /etc/systemd/system/acesso-restrito-redes.service \
    "$AR_DROPIN" \
    /etc/systemd/system/sentinela-painel.service /etc/sudoers.d/sentinela-painel \
    /etc/apt/apt.conf.d/52acesso-restrito-nginx \
    /usr/local/sbin/acesso-restrito
}
# Caminhos do estado INSTALADO agora (registrado em estado.env pela instalação)
ar_caminhos_atuais() {
  if [ -f "$AR_BACKUPS/estado.env" ]; then ( . "$AR_BACKUPS/estado.env"; ar_caminhos ); else ar_caminhos; fi
}
ar_grava_estado() { # registra os caminhos da instalação atual
  mkdir -p "$AR_BACKUPS"
  printf 'CONF_DIR=%q\nWWW_DIR=%q\nCONFD=%q\nCONF_NOME=%q\n' "$CONF_DIR" "$WWW_DIR" "$CONFD" "$CONF_NOME" > "$AR_BACKUPS/estado.env"
}
# Trava: nunca apagar pastas do sistema (ex.: CONF_DIR=/etc/nginx por engano)
ar_pode_apagar() {
  local p="${1%/}"
  [ "$p" = /usr/local/sbin/acesso-restrito ] && return 0   # a ferramenta da proxy
  case "$p" in ""|/|/etc|/etc/nginx|/etc/systemd|/etc/systemd/system|/var|/var/www|/var/backups|/usr|/usr/*|/home|/root|/opt|/srv|/bin|/sbin|/lib*|/boot|/proc|/sys|/dev|/run|/tmp) return 1 ;; esac
  [ "$(printf '%s' "$p" | tr -cd '/' | wc -c)" -ge 3 ]   # pelo menos /a/b/c
}
ar_caminhos_validos() {
  local p
  for p in "${CONF_DIR:-}" "${WWW_DIR:-}" "${CONFD:-}/${CONF_NOME:-}"; do
    ar_pode_apagar "$p" || { echo "ERRO: caminho perigoso ou inválido para a proxy: '$p' (CONF_DIR, WWW_DIR, CONFD/CONF_NOME)." >&2; return 1; }
  done
}
ar_soma() { [ -f "$1" ] && sha256sum "$1" | cut -d' ' -f1; return 0; }

# Versão instalada AGORA (versao.env na pasta da proxy; a 1.0.0 não gravava: instalação
# existente sem versao.env = 1.0.0; nada instalado = "-"). Rollback (reverter.sh ou falha
# na instalação) devolve a pasta inteira do backup, então a versão acompanha o rollback.
ar_versao_instalada() {
  local c v; c="$(ar_caminhos_atuais | head -1)"
  v="$(sed -n 's/^VERSAO=//p' "$c/versao.env" 2>/dev/null | head -1 || true)"
  if [ -z "$v" ] && [ -f "$c/instalacao.env" ]; then v=1.0.0; fi
  printf '%s' "${v:--}"
}
# ar_historico <tipo> <de> <para> [nota]  -> uma linha em versao-historico.log
#   tipos: nova, atualizacao, reinstalacao, downgrade (de propósito), rollback-automatico
#   (instalação falhou e voltou sozinha), rollback (reverter.sh), remocao
ar_historico() {
  mkdir -p "$AR_BACKUPS"
  printf '%s\t%s\t%s -> %s%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "${2:--}" "${3:--}" "${4:+	$4}" >> "$AR_BACKUPS/versao-historico.log"
}

# Guarda em <pasta> os caminhos da proxy como estão agora (o que não existe
# fica registrado como ausente e é removido na reversão)
ar_capturar() {
  local d="$1" p
  ar_caminhos_atuais > "$d/caminhos.txt"
  while read -r p; do [ -e "$p" ] && printf '%s\n' "$p"; done < "$d/caminhos.txt" > "$d/existiam.txt"
  if [ -s "$d/existiam.txt" ]; then tar -czPf "$d/arquivos.tgz" -T "$d/existiam.txt"; fi
  if [ -f "$AR_BACKUPS/estado.env" ]; then cp "$AR_BACKUPS/estado.env" "$d/estado.env"; fi
  return 0
}

# ar_backup <motivo>  -> imprime a pasta do backup criado
ar_backup() {
  local base d n=0
  mkdir -p "$AR_BACKUPS"; chmod 700 "$AR_BACKUPS"
  base="$AR_BACKUPS/$(date +%Y%m%d-%H%M%S)-$1"; d="$base"
  while [ -e "$d" ]; do n=$((n+1)); d="$base-$n"; done
  mkdir -p "$d"
  ar_capturar "$d"
  {
    echo "data=$(date '+%d/%m/%Y %H:%M:%S')"
    echo "motivo=$1"
    echo "nginx=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || echo '?')"
    local cd; cd="$(head -1 "$d/caminhos.txt")"
    echo "dominios=$(cat "$cd"/sistemas/*.conf 2>/dev/null | grep -oE 'server_name [^_][^;]*' | awk '{print $2}' | sort -u | paste -sd' ' -)"
  } > "$d/info.txt"
  # mantém só os AR_MANTER mais recentes, pela data do arquivo (o nome pode vir em fusos diferentes: a
  # ferramenta usa a hora de Brasília, os scripts chamados direto, a do servidor); nunca o que acabou de ser feito
  ls -1dt "$AR_BACKUPS"/2*/ 2>/dev/null | grep -vxF "$d/" | tail -n "+$AR_MANTER" | xargs -r rm -rf
  printf '%s\n' "$d"
}

# ar_restaurar <pasta-do-backup | "">   ("" = remover a proxy por completo)
# Devolve 0 se o nginx ficou válido e recarregado; 1 se "nginx -t" falhou.
ar_restaurar() {
  local d="$1" remover=0 tmp p
  [ -n "$d" ] || remover=1
  tmp="$(mktemp -d)"
  local dropin_antes; dropin_antes="$(ar_soma "$AR_DROPIN")"
  # certificados atuais (mantidos na reversão)
  local conf_atual; conf_atual="$(ar_caminhos_atuais | head -1)"
  [ "$remover" = 0 ] && [ -d "$conf_atual/ssl" ] && cp -a "$conf_atual/ssl" "$tmp/ssl"
  # para as unidades antes de apagar os arquivos delas
  for u in $AR_UNIDADES; do systemctl disable --now "$u" >/dev/null 2>&1 || true; done
  # apaga o estado atual e o do backup (união) e devolve o do backup
  { ar_caminhos_atuais; [ "$remover" = 0 ] && cat "$d/caminhos.txt" 2>/dev/null; } | sort -u | while read -r p; do
    if ar_pode_apagar "$p"; then rm -rf -- "$p"; else echo "AVISO: caminho protegido, não removido: $p" >&2; fi
  done
  # backup com cópia COMPLETA do /etc/nginx (estado original, ou feito antes de
  # --original): devolve a pasta inteira, guardando a atual até o fim
  if [ "$remover" = 0 ] && [ -f "$d/etc-nginx.tgz" ]; then
    [ -d /etc/nginx ] && mv /etc/nginx "$tmp/etc-nginx-anterior"
    if ! tar -xzPf "$d/etc-nginx.tgz"; then
      rm -rf /etc/nginx; [ -d "$tmp/etc-nginx-anterior" ] && mv "$tmp/etc-nginx-anterior" /etc/nginx
      echo "ERRO: não consegui extrair $d/etc-nginx.tgz; /etc/nginx mantido." >&2
    fi
  fi
  if [ "$remover" = 0 ] && [ -f "$d/arquivos.tgz" ]; then tar -xzPf "$d/arquivos.tgz"; fi
  if [ "$remover" = 0 ] && [ -f "$d/estado.env" ]; then cp "$d/estado.env" "$AR_BACKUPS/estado.env"; else rm -f "$AR_BACKUPS/estado.env"; fi
  # certificados atuais de volta
  local conf_novo; conf_novo="$(ar_caminhos_atuais | head -1)"
  if [ -d "$tmp/ssl" ] && [ -d "$conf_novo" ]; then mkdir -p "$conf_novo/ssl"; cp -a "$tmp/ssl/." "$conf_novo/ssl/"; fi
  rm -rf "$tmp"
  # serviços conforme o estado restaurado
  systemctl daemon-reload 2>/dev/null || true
  if [ -f /etc/systemd/system/acesso-restrito-firewall.service ]; then
    systemctl enable acesso-restrito-firewall.service >/dev/null 2>&1; systemctl restart acesso-restrito-firewall.service
  else
    nft delete table inet acesso_restrito 2>/dev/null || true
  fi
  [ -f /etc/systemd/system/acesso-restrito-verificar.timer ] && systemctl enable --now acesso-restrito-verificar.timer >/dev/null 2>&1
  [ -f /etc/systemd/system/acesso-restrito-geo.timer ] && systemctl enable --now acesso-restrito-geo.timer >/dev/null 2>&1
  if [ -f /etc/systemd/system/acesso-restrito-ouvinte.service ]; then systemctl enable acesso-restrito-ouvinte.service >/dev/null 2>&1; systemctl restart acesso-restrito-ouvinte.service; fi
  # painel: só liga se estiver parado (a reversão pode estar rodando DENTRO dele: reiniciar a interromperia)
  if [ -f /etc/systemd/system/sentinela-painel.service ]; then
    systemctl enable sentinela-painel.service >/dev/null 2>&1; systemctl is-active --quiet sentinela-painel || systemctl start sentinela-painel.service 2>/dev/null || true
  else systemctl disable --now sentinela-painel.service >/dev/null 2>&1 || true; fi
  if [ -f /etc/systemd/system/acesso-restrito-redes.service ]; then systemctl enable acesso-restrito-redes.service >/dev/null 2>&1; systemctl restart acesso-restrito-redes.service
  else nft delete table inet ar_redes 2>/dev/null || true; fi
  # nginx: valida e aplica (reinicia se o confinamento mudou)
  nginx -t || return 1
  if [ "$(ar_soma "$AR_DROPIN")" != "$dropin_antes" ]; then systemctl restart nginx; else systemctl reload nginx 2>/dev/null || nginx -s reload; fi
  return 0
}

# ---- Estado ORIGINAL do servidor (antes da primeira instalação) -----------------
# Tirado uma única vez e NUNCA apagado: /etc/nginx inteiro, regras de firewall,
# serviços, portas em uso, repositórios e pacotes. "reverter.sh --original" volta
# o /etc/nginx a este estado e remove tudo da proxy.
ar_estado_original() {
  local d="$AR_BACKUPS/estado-original"
  [ -f "$d/info.txt" ] && return 0
  mkdir -p "$d"; chmod 700 "$AR_BACKUPS"
  local ja=nao; { [ -f "$AR_BACKUPS/estado.env" ] || [ -d "${CONF_DIR:-/etc/nginx/acesso-restrito}" ]; } && ja=sim
  [ -d /etc/nginx ] && tar -czPf "$d/etc-nginx.tgz" /etc/nginx
  ar_capturar "$d"   # se a proxy já existia, seus serviços/firewall/apt voltam junto
  nft list ruleset > "$d/nftables.txt" 2>/dev/null || true
  iptables-save > "$d/iptables.txt" 2>/dev/null || true
  systemctl list-unit-files --no-pager > "$d/unidades.txt" 2>/dev/null || true
  systemctl cat nginx > "$d/nginx.service.txt" 2>/dev/null || true
  ss -ltnp > "$d/portas.txt" 2>/dev/null || true
  { dpkg -l 'nginx*' 2>/dev/null || rpm -qa 'nginx*' 2>/dev/null; } > "$d/pacotes.txt" || true
  tar -czPf "$d/apt.tgz" /etc/apt/sources.list.d /etc/apt/preferences.d /etc/apt/apt.conf.d 2>/dev/null || true
  {
    echo "data=$(date '+%d/%m/%Y %H:%M:%S')"
    echo "motivo=estado-original"
    echo "nginx=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || echo 'nenhum')"
    echo "proxy_ja_instalada=$ja"
    echo "dominios=(estado do servidor antes da primeira instalação)"
  } > "$d/info.txt"
  echo "Estado original do servidor guardado em $d (nunca é apagado)."
}

# Segunda cópia dos backups num lugar fixo, só do root (700): /etc/sentinela-lite-backup (no Windows,
# C:\sentinela-lite-backup). Se alguém apagar /var/backups/acesso-restrito, sobra esta. Leva também
# os scripts (reverter.sh, desinstalar.sh, restaurar.sh): o restaurador funciona a partir dela.
AR_ESPELHO="${AR_ESPELHO:-/etc/sentinela-lite-backup}"
ar_espelhar() {
  local destino="$AR_ESPELHO"
  [ -d "$AR_BACKUPS" ] || return 0
  if [ -L "$destino" ] || { [ -e "$destino" ] && [ "$(stat -c %u "$destino")" != 0 ]; }; then
    mv -T "$destino" "$destino.suspeito-$(date +%Y%m%d%H%M%S)" 2>/dev/null || { echo "AVISO: $destino não é do root; segunda cópia não feita" >&2; return 0; }
    echo "AVISO: $destino não era do root (ou era um link); posto de lado e recriado." >&2
  fi
  install -d -m 700 -o root -g root "$destino" || return 0
  cp -a "$AR_BACKUPS/." "$destino/" 2>/dev/null || { echo "AVISO: não consegui copiar os backups para $destino" >&2; return 0; }
  {
    echo "Segunda cópia dos backups do Sentinela Lite (a primeira fica em $AR_BACKUPS)."
    echo "Atualizada a cada instalação, reversão e desinstalação. Última: $(date '+%d/%m/%Y %H:%M:%S')"
    echo
    echo "ATENÇÃO: contém as chaves dos certificados e as contas do painel. Só o root lê. Não compartilhe."
    echo
    echo "Restaurador (duas linhas):  sudo $destino/restaurar.sh"
    echo "  1) estado original: tudo como antes do Sentinela (com ou sem a proxy instalada)"
    echo "  2) backup do Sentinela: a configuração da proxy (só com a proxy instalada)"
    echo "Se $AR_BACKUPS foi apagada:  sudo cp -a $destino/. $AR_BACKUPS/"
    echo "No Windows, a cópia equivalente fica em C:\sentinela-lite-backup."
  } > "$destino/LEIA-ME.txt"
  echo "Segunda cópia dos backups em $destino"
  return 0
}

# Desinstalação (e restos de uma desinstalação antiga achados por uma instalação nova): a
# configuração do Sentinela (.env, painel.env, zonas, bloqueios, páginas próprias, contas do painel)
# vira um backup do Sentinela "desinstalacao" e SAI do lugar em uso. Assim a próxima instalação
# começa do zero (configuração inicial, chave de instalação nova), e "acesso-restrito restaurar"
# traz tudo de volta. Nada é apagado antes de o backup estar gravado.
# ar_guardar_desinstalacao <sentinela-backup.py> <listas> <extras> [versao]  -> imprime a pasta
# ar_limpar_sentinela: tira do lugar o que foi guardado (só depois de o backup estar gravado)
# ar_arquivar_sentinela: os dois juntos
ar_guardar_desinstalacao() {
  local sbk="$1" listas="$2" extras="$3" v="${4:-}" sl=/etc/sentinela-lite pd=/var/lib/sentinela-painel d
  [ -f "$sl/sentinela.env" ] || [ -f "$pd/painel.db" ] || [ -f "$sl/painel.env" ] || return 0   # nada a guardar
  d="$(python3 -I "$sbk" guardar-sentinela "$AR_BACKUPS" desinstalacao "$sl/sentinela.env" "$sl/painel.env" \
        "$listas" "$extras" "$pd" "$v" | tail -1)" && [ -d "$d" ] || { echo "ERRO: não consegui guardar a configuração do Sentinela" >&2; return 1; }
  printf '%s\n' "$d"
}
ar_limpar_sentinela() {
  rm -f /etc/sentinela-lite/sentinela.env /etc/sentinela-lite/painel.env
  [ -d /var/lib/sentinela-painel ] && find /var/lib/sentinela-painel -mindepth 1 -delete
  rm -rf "$AR_BACKUPS/dados-anteriores"
  return 0
}
ar_arquivar_sentinela() {
  local d; d="$(ar_guardar_desinstalacao "$@")" || return 1
  ar_limpar_sentinela; printf '%s\n' "$d"
}

# Lê uma chave de info.txt SEM executar o arquivo (valores podem ter espaços)
ar_info() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; }

ar_listar() {
  local o="$AR_BACKUPS/estado-original/info.txt" d dom
  if [ -f "$o" ]; then
    printf '  %-36s %s  nginx %-7s %s\n' "estado-original" "$(ar_info "$o" data)" "$(ar_info "$o" nginx)" \
      "ANTES da primeira instalação$([ "$(ar_info "$o" proxy_ja_instalada)" = sim ] && echo ' (a proxy já existia)')"
  fi
  [ -d "$AR_BACKUPS" ] && ls -1d "$AR_BACKUPS"/2*/ 2>/dev/null | sort -r | while read -r d; do
    d="${d%/}"; dom="$(ar_info "$d/info.txt" dominios)"
    printf '  %-36s %s  nginx %-7s %s\n' "$(basename "$d")" "$(ar_info "$d/info.txt" data)" "$(ar_info "$d/info.txt" nginx)" "${dom:-(sem proxy instalada)}"
  done
}
