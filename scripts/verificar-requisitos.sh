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
for par in python3:python3 curl:curl openssl:openssl nft:nftables tar:tar sha256sum:coreutils sort:coreutils ip:iproute2 ss:iproute2 sed:sed awk:gawk; do
  c="${par%%:*}"; p="${par#*:}"
  command -v "$c" >/dev/null && continue
  if [ -n "$gp" ]; then instala "comando $c (pacote $p)"; else faltou "comando $c (instale o pacote $p)"; fi
done
if command -v python3 >/dev/null; then
  if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 6) else 1)'; then ok "python3 $(python3 -c 'import platform; print(platform.python_version())')"
  else faltou "python3 3.6 ou mais novo (este: $(python3 -V 2>&1))"; fi
fi
if printf '1.10\n1.9\n' | sort -V >/dev/null 2>&1; then :; else faltou "o comando sort não aceita -V (coreutils antigo)"; fi
if command -v nginx >/dev/null; then
  ok "nginx $(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9.]+' | head -1) instalado (se tiver falha conhecida, o instalador troca pelo oficial, com backup)"
  # a configuração ATUAL do nginx precisa estar válida: com ela quebrada, nada novo seria aceito
  if nginx -t >/dev/null 2>&1; then ok "configuração atual do nginx válida"
  else faltou "a configuração ATUAL do nginx já está com erro (corrija antes; veja: sudo nginx -t): $(nginx -t 2>&1 | grep -m1 -E 'emerg|error' | cut -c1-140)"; fi
else instala "nginx oficial (nginx.org)"; fi

# ---- portas -----------------------------------------------------------------------------
# 80/443: livres, do próprio nginx (reinstalação) ou do e-SUS (o instalador o tira de lá,
# com backup). Outro programa nelas (Apache, Caddy, Docker...) impede.
if command -v ss >/dev/null; then
  for porta in 80 443; do
    donos="$(dono_porta "$porta")"
    if [ -z "$donos" ]; then ok "porta $porta livre"
    elif [ "$donos" = nginx ]; then ok "porta $porta com o nginx (será reconfigurado)"
    elif [[ ",$donos," == *,java,* ]] && { [ -d /opt/e-SUS ] || systemctl cat e-SUS-PEC >/dev/null 2>&1; }; then
      ok "porta $porta com o e-SUS ($donos): o instalador o tira de lá, com backup (ESUS_PREPARAR)"
    else faltou "porta $porta ocupada por: $donos. Desative ou mude a porta desse programa (ex.: sudo systemctl disable --now apache2) e rode de novo"; fi
  done
  # portas internas da proxy (só em 127.0.0.1): livres ou já da própria proxy
  # porta:dono_esperado:descrição (o dono esperado é quem a própria proxy põe nela)
  internas=("$(cfg INSPECAO_PORTA 18089):nginx:inspeção do GraphQL")
  [ "$(cfg OUVINTE 0)" = 1 ] && internas+=("$(cfg OUVINTE_PORTA 18090):python3:ouvinte dos agentes")
  [ "$(cfg FIREWALL_PROXY_RESTRITA 0)" = 1 ] && internas+=("$(cfg PORTA_AGENTES 8443):nginx:porta dos agentes")
  for item in "${internas[@]}"; do
    porta="${item%%:*}"; resto="${item#*:}"; esperado="${resto%%:*}"; nome="${resto#*:}"; donos="$(dono_porta "$porta")"
    if [ -z "$donos" ]; then ok "porta $porta livre ($nome)"
    elif [ "$donos" = "$esperado" ]; then ok "porta $porta já é da própria proxy ($nome)"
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
if command -v timedatectl >/dev/null && [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; then ok "relógio sincronizado (NTP)"
else avisa "relógio sem sincronização confirmada (NTP): os sinais dos agentes e os certificados dependem da hora certa"; fi
if command -v curl >/dev/null; then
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
