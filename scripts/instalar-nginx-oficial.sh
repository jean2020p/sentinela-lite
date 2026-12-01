#!/usr/bin/env bash
# Instala/atualiza o nginx pelo repositório OFICIAL do nginx.org (stable), que
# recebe as correções de segurança no mesmo dia do aviso. Segue
# https://nginx.org/en/linux_packages.html e confere o fingerprint da chave.
# Suporta: Ubuntu, Debian, RHEL/AlmaLinux/Rocky.   Uso: sudo ./instalar-nginx-oficial.sh
#
# Migração a partir do nginx da distribuição (Ubuntu/Debian):
#  - faz backup de /etc/nginx em /var/backups;
#  - remove os módulos dinâmicos da distribuição (libnginx-mod-*), que não
#    funcionam com outra versão do nginx;
#  - o nginx.conf do nginx.org só inclui conf.d/: se existir sites-enabled/,
#    o include é adicionado de volta para os sites atuais continuarem no ar.
set -euo pipefail
FINGERPRINT="573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62"
# chaves que assinam os pacotes (nginx.org/en/linux_packages.html): SÓ estas vão para o
# chaveiro do apt/rpm, mesmo que o arquivo baixado traga outras
FINGERPRINTS="573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62 8540A6F18833A80E9C1653A42FD21310B49F6B46 9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3"
CHAVE_URL="https://nginx.org/keys/nginx_signing.key"
TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT   # nada de nomes fixos em /tmp (script de root)

[ "$(id -u)" = 0 ] || { echo "Execute como root (sudo)."; exit 1; }
. /etc/os-release
# Estado ORIGINAL do servidor (uma única vez, nunca apagado): antes de trocar o nginx
if [ -f "$(dirname "$0")/acesso-restrito-backup.sh" ]; then
  . "$(dirname "$0")/acesso-restrito-backup.sh"; ar_estado_original
fi
BK="/var/backups/nginx-antes-oficial-$(date +%Y%m%d-%H%M%S)"
[ -d /etc/nginx ] && { mkdir -p "$BK"; cp -a /etc/nginx "$BK/"; echo "Backup de /etc/nginx em $BK"; }

confere_chave() { # arquivo
  local fp; fp="$(gpg --dry-run --quiet --no-keyring --import --import-options import-show "$1" 2>/dev/null | tr -d ' ' | grep -oE '[0-9A-F]{40}' | head -5)"
  grep -q "$FINGERPRINT" <<< "$fp" || { echo "ERRO: fingerprint da chave do nginx não confere!"; echo "$fp"; exit 1; }
  echo "Chave do nginx.org conferida ($FINGERPRINT)."
}
so_fixadas() { # arquivo-baixado saida [--armor]: exporta só as chaves fixadas
  local g="$TMPD/gnupg"; mkdir -p -m 700 "$g"
  gpg --homedir "$g" --quiet --batch --import "$1" 2>/dev/null
  # shellcheck disable=SC2086   # lista de impressões digitais
  gpg --homedir "$g" --quiet --batch ${3:-} --export $FINGERPRINTS > "$2"
  [ -s "$2" ] || { echo "ERRO: nenhuma chave fixada no arquivo baixado"; exit 1; }
}

case "$ID" in
  ubuntu|debian)
    apt-get update -q
    apt-get install -y -q curl gnupg2 ca-certificates lsb-release
    [ "$ID" = ubuntu ] && apt-get install -y -q ubuntu-keyring || apt-get install -y -q debian-archive-keyring
    curl -fsSL "$CHAVE_URL" -o "$TMPD/nginx_signing.key"
    confere_chave "$TMPD/nginx_signing.key"
    so_fixadas "$TMPD/nginx_signing.key" "$TMPD/nginx-archive-keyring.gpg"
    install -m 644 "$TMPD/nginx-archive-keyring.gpg" /usr/share/keyrings/nginx-archive-keyring.gpg
    echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] https://nginx.org/packages/$ID $(lsb_release -cs) nginx" \
      > /etc/apt/sources.list.d/nginx.list
    printf 'Package: *\nPin: origin nginx.org\nPin: release o=nginx\nPin-Priority: 900\n' > /etc/apt/preferences.d/99nginx
    apt-get update -q
    # módulos dinâmicos da distribuição não são compatíveis com o nginx oficial
    mods="$(dpkg-query -W -f='${Package} ${Status}\n' 'libnginx-mod-*' 2>/dev/null | awk '/ installed/{print $1}' || true)"
    # pacotes que dependem do nginx da distro e cairiam junto (ex.: plugin nginx do certbot)
    reinstalar="$(dpkg-query -W -f='${Package} ${Status}\n' python3-certbot-nginx 2>/dev/null | awk '/ installed/{print $1}' || true)"
    [ -n "$mods" ] && { echo "Removendo módulos da distribuição: $mods"; apt-get remove -y -q $mods; }
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o Dpkg::Options::=--force-confnew nginx
    [ -n "$reinstalar" ] && { echo "Reinstalando: $reinstalar (renovação de certificados)"; apt-get install -y -q $reinstalar; }
    ;;
  rhel|almalinux|rocky|centos|ol)
    cat > /etc/yum.repos.d/nginx.repo <<'EOF'
[nginx-stable]
name=nginx stable repo
baseurl=https://nginx.org/packages/centos/$releasever/$basearch/
gpgcheck=1
enabled=1
gpgkey=https://nginx.org/keys/nginx_signing.key
module_hotfixes=true
EOF
    curl -fsSL "$CHAVE_URL" -o "$TMPD/nginx_signing.key"; confere_chave "$TMPD/nginx_signing.key"
    so_fixadas "$TMPD/nginx_signing.key" "$TMPD/nginx_fixadas.asc" --armor
    rpm --import "$TMPD/nginx_fixadas.asc"
    dnf install -y nginx
    ;;
  *) echo "Distribuição não suportada por este script: $ID. Veja https://nginx.org/en/linux_packages.html"; exit 1 ;;
esac

# Ubuntu/Debian: mantém os sites existentes em sites-enabled/, com o MESMO
# include do nginx.conf antigo (ex.: "sites-enabled/*.conf" não carrega backups
# como *.disabled; trocar por "sites-enabled/*" quebraria o nginx).
if [ -d /etc/nginx/sites-enabled ] && ls /etc/nginx/sites-enabled/* >/dev/null 2>&1 && \
   ! grep -q 'sites-enabled' /etc/nginx/nginx.conf; then
  inc=""
  [ -f "$BK/nginx/nginx.conf" ] && inc="$(grep -oE 'include[[:space:]]+/etc/nginx/sites-enabled/[^;]*;' "$BK/nginx/nginx.conf" | head -1)"
  inc="${inc:-include /etc/nginx/sites-enabled/*;}"
  sed -i "s|^\(\s*\)include /etc/nginx/conf.d/\*.conf;|&\n\1$inc|" /etc/nginx/nginx.conf
  echo "Mantido '$inc' no nginx.conf."
  # o default.conf do pacote oficial ("Welcome to nginx") viraria o padrão da porta 80
  [ -f /etc/nginx/conf.d/default.conf ] && mv /etc/nginx/conf.d/default.conf /etc/nginx/conf.d/default.conf.desativado \
    && echo "conf.d/default.conf do pacote oficial desativado (sites existentes continuam como padrão)."
fi
# arquivos que o nginx.conf antigo incluía e o novo não (ex.: snippets do certbot ficam nos sites)
if ! nginx -t 2>"$TMPD/nginx-t.log"; then
  cat "$TMPD/nginx-t.log"
  echo "ERRO: nginx -t falhou após a troca. Configuração anterior em $BK/nginx (restaure com: cp -a $BK/nginx/. /etc/nginx/)."
  exit 1
fi
# www-data (Debian/Ubuntu) x nginx (pacote oficial): arquivos de log/cache
[ -d /var/log/nginx ] && chown -R nginx:adm /var/log/nginx 2>/dev/null || true

nginx -t
systemctl enable nginx >/dev/null 2>&1 || true
systemctl restart nginx
nginx -v
