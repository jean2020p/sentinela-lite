#!/usr/bin/env bash
# Sentinela Lite - verificação prévia (Linux). Confere TUDO o que a proxy precisa ANTES de
# mudar qualquer coisa; não altera nada (só lê). O instalador roda esta verificação antes
# de qualquer passo e, se houver impedimento, para sem ter mexido no servidor.
# À parte, para conferir um servidor antes de instalar:
#   sudo ./scripts/verificar-requisitos.sh [--env .env]   (na pasta do pacote)
# Com --env, confere também o que depende da configuração (portas internas, e-SUS, domínio).
# Saída: 0 = pode instalar (pode haver avisos); 1 = há impedimento.
#   [FALTA] impedimento   [AVISO] segue, mas confira   [INSTALA] falta, e o instalador
#   instala sozinho (gerenciador de pacotes)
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
ENVF=""; [ "${1:-}" = --env ] && ENVF="${2:-}"
falta=0; aviso=0
ok()      { echo "[OK]      $*"; }
avisa()   { echo "[AVISO]   $*"; aviso=$((aviso+1)); }
faltou()  { echo "[FALTA]   $*"; falta=$((falta+1)); }
instala() { echo "[INSTALA] $*"; }
cfg() { # chave padrão -> valor do .env (sem executar o arquivo) ou, sem --env, da variável de ambiente
  local v=""
  if [ -n "$ENVF" ] && [ -f "$ENVF" ]; then v="$(sed -n "s/^$1=//p" "$ENVF" | tail -1 | tr -d '"'"'"'\r')"; else v="${!1:-}"; fi
  printf '%s' "${v:-$2}"
}
dono_porta() { # porta [ip] -> processos escutando nela (vazio = livre)
  ss -Htlnp "( sport = :$1 )" 2>/dev/null | { if [ -n "${2:-}" ]; then grep -F "$2:$1"; else cat; fi; } |
    grep -oE 'users:\(\("[^"]+"' | sed 's/^users:(("//; s/"$//' | sort -u | paste -sd, -
}
echo "== Sentinela Lite: verificação prévia ($(date '+%d/%m/%Y %H:%M:%S'))${ENVF:+, configuração $ENVF}"

# ---- quem executa e sistema --------------------------------------------------------
if [ "$(id -u)" = 0 ]; then ok "executando como root"
else   # sem root não dá para conferir portas, nginx e gravação: para aqui
  faltou "execute como root: sudo $0"; echo "== Verificação prévia: 1 impedimento(s). NADA foi alterado neste servidor."; exit 1
fi
so="$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-desconhecido}")"
gp=""; command -v apt-get >/dev/null && gp=apt-get; command -v dnf >/dev/null && gp="${gp:-dnf}"
if [ -n "$gp" ]; then ok "sistema: $so (pacotes: $gp)"
else avisa "sistema: $so, sem apt-get nem dnf: o que faltar precisa ser instalado à mão (suportados: Ubuntu, Debian, AlmaLinux/RHEL)"; fi
if [ "$(uname -m)" = x86_64 ] || [ "$(uname -m)" = aarch64 ]; then ok "arquitetura $(uname -m)"; else avisa "arquitetura $(uname -m) não testada (testado: x86_64)"; fi
if [ -d /run/systemd/system ]; then ok "systemd (serviços, timers e confinamento do nginx)"
else faltou "o systemd não está em uso: a proteção usa serviços e timers do systemd (use Ubuntu, Debian ou AlmaLinux com systemd)"; fi
if [ "${BASH_VERSINFO[0]:-0}" -ge 4 ]; then ok "bash ${BASH_VERSION%%(*}"; else faltou "bash 4 ou mais novo (este: ${BASH_VERSION:-?})"; fi

# ---- comandos ------------------------------------------------------------------------
# sudo e visudo: o painel (a tela de configuração) age pela ferramenta com sudo restrito
for par in python3:python3 curl:curl openssl:openssl nft:nftables tar:tar sha256sum:coreutils sort:coreutils ip:iproute2 ss:iproute2 sed:sed awk:gawk sudo:sudo visudo:sudo; do
  c="${par%%:*}"; p="${par#*:}"
  command -v "$c" >/dev/null && continue
  if [ -n "$gp" ]; then instala "comando $c (pacote $p)"; else faltou "comando $c (instale o pacote $p)"; fi
done
if command -v python3 >/dev/null; then
  # 3.8: o painel administrativo (toda a configuração é feita por ele)
  if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)'; then ok "python3 $(python3 -c 'import platform; print(platform.python_version())')"
  else faltou "python3 3.8 ou mais novo, para o painel administrativo (este: $(python3 -V 2>&1)). Ubuntu 20.04+, Debian 11+ e AlmaLinux 8+ já têm"; fi
  if python3 -c 'import sqlite3, ssl, hashlib, http.server, email.parser' 2>/dev/null; then ok "python3 com os módulos do painel (sqlite3, ssl)"
  else faltou "o python3 deste servidor está sem módulos que o painel usa (sqlite3/ssl): instale o pacote completo (ex.: sudo apt-get install python3)"; fi
fi
if printf '1.10\n1.9\n' | sort -V >/dev/null 2>&1; then :; else faltou "o comando sort não aceita -V (coreutils antigo)"; fi
if command -v nginx >/dev/null; then
  ok "nginx $(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9.]+' | head -1) instalado (se tiver falha conhecida, o instalador troca pelo oficial, com backup)"
  # a configuração ATUAL do nginx precisa estar válida: com ela quebrada, nada novo seria aceito
  if nginx -t >/dev/null 2>&1; then ok "configuração atual do nginx válida"
  else faltou "a configuração ATUAL do nginx já está com erro (corrija antes; veja: sudo nginx -t): $(nginx -t 2>&1 | grep -m1 -E 'emerg|error' | cut -c1-140)"; fi
else instala "nginx oficial (nginx.org)"; fi

# ---- portas -----------------------------------------------------------------------------
# 80/443: livres, do próprio nginx (reinstalação), do e-SUS ou do SAIS (a instalação não mexe neles;
# o painel oferece ajustar depois, com backup). Outro programa nelas (Apache, Caddy, Docker...) impede:
# o primeiro sistema configurado no painel precisaria delas e não subiria.
if command -v ss >/dev/null; then
  for porta in 80 443; do
    donos="$(dono_porta "$porta")"
    if [ -z "$donos" ]; then ok "porta $porta livre"
    elif [ "$donos" = nginx ]; then ok "porta $porta com o nginx (será reconfigurado)"
    elif [[ ",$donos," == *,java,* ]] && { [ -d /opt/e-SUS ] || systemctl cat e-SUS-PEC >/dev/null 2>&1; }; then
      ok "porta $porta com o e-SUS ($donos): nada muda agora; o painel oferece ajustá-lo depois, com backup"
    elif [[ ",$donos," == *,node,* ]] && { [ -f "${SAIS_DIR:-/opt/sais}/.env" ] || systemctl cat sais >/dev/null 2>&1; }; then
      ok "porta $porta com o SAIS ($donos): nada muda agora; o painel oferece ajustá-lo depois, com backup"
    else faltou "porta $porta ocupada por: $donos. Desative ou mude a porta desse programa (ex.: sudo systemctl disable --now apache2) e rode de novo"; fi
  done
  # portas internas da proxy (só em 127.0.0.1): livres ou já da própria proxy
  # porta:dono_esperado:descrição (o dono esperado é quem a própria proxy põe nela)
  internas=("$(cfg INSPECAO_PORTA 18089):nginx:inspeção do GraphQL")
  [ "$(cfg OUVINTE 0)" = 1 ] && internas+=("$(cfg OUVINTE_PORTA 18090):python3:ouvinte dos agentes")
  if [ "$(cfg PAINEL 1)" = 1 ]; then   # o painel é a tela de configuração: sem essas portas, não abre
    internas+=("$(cfg PAINEL_PORTA 18091):python3:painel administrativo")
    internas+=("$(cfg PAINEL_PORTA_REDE 8090):nginx:painel pela rede interna")
  fi
  [ "$(cfg FIREWALL_PROXY_RESTRITA 0)" = 1 ] && internas+=("$(cfg PORTA_AGENTES 8443):nginx:porta dos agentes")
  for item in "${internas[@]}"; do
    porta="${item%%:*}"; resto="${item#*:}"; esperado="${resto%%:*}"; nome="${resto#*:}"; donos="$(dono_porta "$porta")"
    if [ -z "$donos" ]; then ok "porta $porta livre ($nome)"
    elif [ "$donos" = "$esperado" ] && { [ "$nome" != "painel administrativo" ] || ss -Htlnp "( sport = :$porta )" 2>/dev/null |
           grep -oE 'pid=[0-9]+' | cut -d= -f2 | while read -r pid; do tr '\0' ' ' < "/proc/$pid/cmdline"; done | grep -q sentinela-painel; }; then
      ok "porta $porta já é da própria proxy ($nome)"
    else faltou "porta $porta ($nome) ocupada por: $donos. Libere-a ou escolha outra no .env"; fi
  done
else avisa "não deu para conferir as portas (falta o comando ss, do pacote iproute2)"; fi

# ---- SELinux (AlmaLinux/RHEL): o nginx precisa poder abrir conexão com o sistema interno ----
if command -v getenforce >/dev/null && [ "$(getenforce 2>/dev/null)" = Enforcing ]; then
  if getsebool httpd_can_network_connect 2>/dev/null | grep -q 'on$'; then ok "SELinux ativo, com o nginx autorizado a falar com o sistema interno"
  else faltou "SELinux ativo e o nginx NÃO pode falar com o e-SUS (daria erro 502). Libere com: sudo setsebool -P httpd_can_network_connect 1"; fi
fi

# ---- disco ------------------------------------------------------------------------------
for d in /etc /var /tmp; do
  livre="$(df -Pm "$d" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [ -z "$livre" ]; then avisa "não deu para conferir o espaço em $d"
  elif [ "$livre" -lt 200 ]; then faltou "pouco espaço em $d: ${livre} MB (mínimo 200 MB)"
  elif [ "$livre" -lt 1024 ]; then avisa "pouco espaço em $d: ${livre} MB (recomendado 1 GB)"
  else ok "espaço em $d: ${livre} MB"; fi
  # sistema de arquivos aceitando gravação (sem criar nada fora do lugar: arquivo temporário apagado na hora)
  t="$(mktemp -p "$d" .sentinela-teste.XXXXXX 2>/dev/null)" && rm -f "$t" || faltou "não dá para gravar em $d (disco cheio ou somente leitura)"
done

# ---- relógio e internet -------------------------------------------------------------------
if command -v curl >/dev/null; then
  # relógio conferido contra a hora oficial na internet; o Sentinela usa a hora oficial de qualquer forma
  sit="$(hora_situacao "$(hora_oficial 4)")"
  if [ "${sit%% *}" = OK ]; then ok "${sit#* }"; else avisa "${sit#* }"; fi
  if curl -s -m 8 -o /dev/null https://nginx.org/; then ok "acesso à internet (nginx.org)"
  else avisa "sem acesso a https://nginx.org: a instalação do nginx oficial, a atualização automática e o Let's Encrypt precisam da internet"; fi
fi

# ---- o que depende da configuração (.env) ----------------------------------------------------
# (só com o e-SUS já cadastrado; numa instalação nova ele entra depois, pelo assistente do painel)
if [ -n "$ENVF" ] && [ -f "$ENVF" ] && [ "$(cfg ESUS_ATIVO 0)" = 1 ]; then
  up="$(cfg ESUS_UPSTREAM http://127.0.0.1:8080)"; dom="$(cfg ESUS_DOMINIO "")"
  if command -v curl >/dev/null; then
    c="$(curl -sk -m 10 -o /dev/null -w '%{http_code}' "$up/" 2>/dev/null || true)"
    if [ -n "$c" ] && [ "$c" != 000 ]; then ok "e-SUS responde em $up (HTTP $c)"
    else avisa "o e-SUS não respondeu em $up: a proteção instala, mas os usuários veriam a página de 'fora do ar' até ele subir"; fi
  fi
  if [ -n "$dom" ] && [ "$dom" != esus.seumunicipio.uf.gov.br ]; then
    if getent hosts "$dom" >/dev/null 2>&1; then ok "domínio $dom resolve ($(getent hosts "$dom" | awk '{print $1}' | head -1))"
    else avisa "o domínio $dom não resolve neste servidor: o certificado Let's Encrypt só sai com o domínio apontando para cá"; fi
  fi
fi

echo "== Verificação prévia: $falta impedimento(s), $aviso aviso(s)."
if [ "$falta" -gt 0 ]; then echo "Corrija os itens [FALTA] e rode de novo. NADA foi alterado neste servidor."; exit 1; fi
exit 0
