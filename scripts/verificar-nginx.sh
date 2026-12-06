#!/usr/bin/env bash
# Verifica se o nginx instalado tem vulnerabilidades conhecidas.
# 1) Consulta os avisos oficiais em https://nginx.org/en/security_advisories.html
#    (sempre atualizados); 2) sem internet, usa versoes-seguras.conf (local).
# Saída: 0 = ok, 1 = vulnerável, 2 = build da distribuição (versão não indica
# as correções aplicadas).      Uso: ./verificar-nginx.sh [caminho/do/nginx]
#   VERIFICAR_OFFLINE=1  -> não consulta o nginx.org
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
URL_AVISOS="https://nginx.org/en/security_advisories.html"
NGINX="${1:-nginx}"

texto="$("$NGINX" -v 2>&1)" || { echo "nginx não encontrado ($NGINX)."; exit 1; }
v="$(printf '%s' "$texto" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
num() { local IFS=.; set -- $1; printf '%d%04d%04d' "$1" "$2" "${3:-0}"; }
mm() { printf '%s' "${1%.*}"; }

distro() {
  printf '%s' "$texto" | grep -qiE '\((ubuntu|debian|red hat|centos|almalinux|rocky)\)' || \
  { command -v dpkg >/dev/null && dpkg -S "$(command -v "$NGINX")" 2>/dev/null | grep -q nginx-core; }
}

# ---- 1) avisos oficiais (online) --------------------------------------------
# Cada aviso: "Not vulnerable: 1.31.10+, 1.30.8+" e "Vulnerable: 1.21.4-1.31.9".
# A versão é afetada se cai numa faixa vulnerável e não está coberta por um
# "X+" do mesmo ramo (ou >= ao maior X+). "Vulnerable: all" sem correção é
# ignorado (CVE-2009-4487: não há versão corrigida). "nginx/Windows" só vale no Windows.
afetam=""; fonte=""
if [ "${VERIFICAR_OFFLINE:-0}" != 1 ] && command -v curl >/dev/null; then
  if html="$(curl -fsS -m 20 "$URL_AVISOS" 2>/dev/null)"; then
    if afetam="$(printf '%s\n' "$html" | grep -E '^<li><p>.*Vulnerable:' | sed -E 's/\r$//; s/<br>/|/g; s/<[^>]+>//g' | \
      awk -F'|' -v V="$v" '
        function n(x,  a) { split(x, a, "."); return a[1]*100000000 + a[2]*10000 + a[3] }
        function ramo(x,  a) { split(x, a, "."); return a[1] "." a[2] }
        BEGIN { cves = 0 }
        {
          cve = ""; nv = ""; vu = ""
          for (i = 1; i <= NF; i++) {
            if ($i ~ /^CVE-/) cve = $i
            else if ($i ~ /^Not vulnerable:/) { nv = $i; sub(/^Not vulnerable: */, "", nv) }
            else if ($i ~ /^Vulnerable:/)     { vu = $i; sub(/^Vulnerable: */, "", vu) }
          }
          if (cve == "" || vu == "") next
          cves++
          if (vu == "all") next
          afetado = 0; k = split(vu, fx, /, */)
          for (j = 1; j <= k; j++) {
            f = fx[j]; if (f ~ /^nginx\/Windows/) continue
            if (split(f, ab, "-") == 1) ab[2] = ab[1]
            if (n(V) >= n(ab[1]) && n(V) <= n(ab[2])) afetado = 1
          }
          if (!afetado) next
          maior = 0; k = split(nv, ok, /, */)
          for (j = 1; j <= k; j++) { x = ok[j]; sub(/\+$/, "", x); if (x ~ /^[0-9.]+$/ && n(x) > maior) maior = n(x) }
          for (j = 1; j <= k; j++) {
            x = ok[j]; if (x !~ /\+$/) continue; sub(/\+$/, "", x)
            if ((ramo(x) == ramo(V) && n(V) >= n(x)) || (n(x) == maior && n(V) >= n(x))) afetado = 0
          }
          if (afetado) print cve
        }
        END { if (cves == 0) exit 2 }')"; then
      fonte="nginx.org (online)"
    else
      afetam=""
      echo "AVISO: resposta de nginx.org sem avisos CVE reconhecíveis (formato alterado ou portal cativo); usando lista local."
    fi
  fi
fi
if [ -n "$fonte" ]; then
  echo "nginx instalado: $v   (avisos: $fonte)"
else
  # ---- 2) lista local (sem internet) ----------------------------------------
  for f in "$DIR/versoes-seguras.conf" "$DIR/../versoes-seguras.conf"; do [ -f "$f" ] && { . "$f"; break; }; done
  : "${NGINX_MINIMO_STABLE:?versoes-seguras.conf não encontrado}"
  echo "nginx instalado: $v   (SEM acesso ao nginx.org: usando lista local - mínimo stable $NGINX_MINIMO_STABLE / mainline $NGINX_MINIMO_MAINLINE)"
  if ! { [ "$(num "$v")" -ge "$(num "$NGINX_MINIMO_MAINLINE")" ] || \
         { [ "$(mm "$v")" = "$(mm "$NGINX_MINIMO_STABLE")" ] && [ "$(num "$v")" -ge "$(num "$NGINX_MINIMO_STABLE")" ]; }; }; then
    afetam="(lista local: abaixo do mínimo seguro)"
  fi
fi

if [ -z "$afetam" ]; then
  echo "OK: versão sem vulnerabilidades conhecidas."
  exit 0
fi

if distro; then
  echo "ATENÇÃO: build da distribuição. A distribuição aplica correções na versão antiga,"
  echo "mas costuma demorar dias ou semanas em relação ao nginx.org. Para garantir todas as"
  echo "correções, use o repositório oficial: sudo ./instalar-nginx-oficial.sh"
  if command -v pro >/dev/null 2>&1 && [ -n "$fonte" ]; then
    echo "Consultando a Canonical (pro fix --dry-run) para as CVEs que afetam a versão base..."
    pend=0
    for c in $(printf '%s\n' "$afetam" | head -12); do
      r="$(timeout 90 pro fix "$c" --dry-run 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -oE 'is resolved|is not resolved|does not affect' | head -1)"
      printf '  %-18s %s\n' "$c" "${r:-sem informação}"
      [ "$r" = "is not resolved" ] && pend=$((pend+1))
    done
    [ $pend -eq 0 ] && { echo "OK: a distribuição já corrigiu as CVEs consultadas."; exit 0; }
    echo "$pend CVE(s) ainda sem correção na distribuição."
  fi
  exit 2
fi

echo "VULNERÁVEL: afetado por: $(printf '%s' "$afetam" | paste -sd' ' -)"
echo "Atualize o nginx (repositório oficial nginx.org): sudo apt update && sudo apt install nginx"
exit 1
