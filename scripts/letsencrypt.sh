#!/usr/bin/env bash
# Emite (e deixa agendada a renovação) dos certificados Let's Encrypt para os
# sistemas com <SISTEMA>_SSL=letsencrypt. Requer: certbot, porta 80 aberta e
# o DNS do domínio apontando para este servidor.
# Uso:  sudo /etc/nginx/acesso-restrito/letsencrypt.sh
set -euo pipefail
cd "$(dirname "$0")"
. ./letsencrypt.conf

[ -n "${DOMINIOS:-}" ] || { echo "Nenhum sistema com SSL=letsencrypt."; exit 0; }
if ! command -v certbot >/dev/null; then   # instala sozinho
  echo "Instalando o certbot..."
  if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get install -y -q certbot >/dev/null 2>&1
  elif command -v dnf >/dev/null; then dnf install -y -q epel-release >/dev/null 2>&1; dnf install -y -q certbot >/dev/null 2>&1; fi
  command -v certbot >/dev/null || { echo "ERRO: não consegui instalar o certbot (apt install certbot | dnf install certbot)."; exit 1; }
fi
mkdir -p "$ACME_ROOT/.well-known/acme-challenge"

IFS=, read -r -a LISTA <<< "$DOMINIOS"
for d in "${LISTA[@]}"; do
  [ -n "$d" ] || continue
  # Copia o certificado para onde o nginx lê e recarrega. Fica gravado no
  # certbot e roda de novo a cada renovação automática (certbot.timer).
  hook="install -D -m 644 \"\$RENEWED_LINEAGE/fullchain.pem\" \"$SSL_DIR/$d/fullchain.pem\" && install -D -m 600 \"\$RENEWED_LINEAGE/privkey.pem\" \"$SSL_DIR/$d/privkey.pem\" && (systemctl reload nginx || nginx -s reload)"
  echo "== $d"
  certbot certonly --webroot -w "$ACME_ROOT" -d "$d" --cert-name "$d" \
    -m "$EMAIL" --agree-tos -n --keep-until-expiring --deploy-hook "$hook"
  # se o certificado já existia e não venceu, a hook não roda: aplica agora
  [ -d "/etc/letsencrypt/live/$d" ] && RENEWED_LINEAGE="/etc/letsencrypt/live/$d" bash -c "$hook"
done
echo "Renovação automática: systemctl list-timers | grep certbot"
