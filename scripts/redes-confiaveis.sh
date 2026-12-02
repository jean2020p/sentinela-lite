#!/usr/bin/env bash
# Firewall restrito às REDES CONFIÁVEIS (FIREWALL_RESTRITO=1) - Linux.
# Quem não está numa rede confiável não chega a NADA nesta máquina (SSH, banco,
# compartilhamentos, qualquer porta), exceto às portas públicas da proxy
# (PORTAS_PUBLICAS, padrão 80,443): é por elas que os agentes das UBS avisam a troca
# de IP e o Let's Encrypt renova o certificado; o nginx as protege (zonas, bloqueios).
# Redes confiáveis = rede interna (IPS_LIBERADOS) + zonas manuais + IPS_GESTAO (sempre).
# FIREWALL_PROXY_RESTRITA=1: a proxy (80/443) TAMBÉM fecha. Chegam a ela só as redes
# confiáveis e o IP atual de cada unidade com agente ativo (e só a ela, nunca ao resto
# da máquina). Abertas a qualquer rede ficam só a PORTA_AGENTES (o sinal dos agentes,
# nada do sistema) e a 80 se algum domínio usa Let's Encrypt.
# As zonas DINÂMICAS dos agentes ficam de fora de propósito: valem só no nginx
# (80/443). Um token vazado ou o IP de uma UBS atrás de CGNAT (compartilhado com
# outros clientes do provedor) não pode abrir SSH e banco. A SAÍDA não muda (o servidor
# continua falando com os centralizadores) e conexões já abertas NUNCA caem.
#
# Uso (root):
#   redes-confiaveis.sh aplicar   monta a regra (recusa se o SEU IP atual de SSH ficaria
#                                 de fora; --forcar ignora). O ouvinte e a ferramenta
#                                 chamam com --automatico a cada mudança de lista.
#   redes-confiaveis.sh abrir     EMERGÊNCIA: remove a restrição
#   redes-confiaveis.sh status    mostra a regra e as redes confiáveis
#   redes-confiaveis.sh testar <IP>   diz se esse IP é confiável
set -uo pipefail
CONF_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
[ -f "$CONF_DIR/redes-confiaveis.env" ] && . "$CONF_DIR/redes-confiaveis.env"
[ "$(id -u)" = 0 ] || { echo "Execute como root."; exit 1; }
TABELA=ar_redes
# portas da proxy: 80 + as portas externas dos sistemas (443 e as de <SISTEMA>_PORTA)
_ps="$(grep -E '^[0-9]+$' "$CONF_DIR/portas-sistemas.conf" 2>/dev/null | paste -sd, -)"
PORTAS_PROXY="80,${_ps:-443}"

redes() { # imprime "4 <rede>" / "6 <rede>" de todas as redes confiáveis
  python3 - "$CONF_DIR" "${IPS_GESTAO:-}" <<'PY'
import ipaddress, re, sys
d, gestao = sys.argv[1], sys.argv[2]
vistos = []
def add(t):
    try:
        n = ipaddress.ip_network(t.strip(), strict=False)
    except ValueError:
        return
    if n.is_loopback or n.prefixlen == 0 or n in vistos: return
    vistos.append(n)
for arq in ("ips-liberados.conf", "listas/zonas.conf"):
    try:
        for l in open(f"{d}/{arq}", encoding="utf-8"):
            m = re.match(r"^\s*([0-9A-Fa-f:./]{2,})\s+\S+\s*;", l)
            if m: add(m.group(1))
    except FileNotFoundError:
        pass
for g in re.split(r"[,;\s]+", gestao):
    if g: add(g)
for v in (4, 6):   # agrupa faixas sobrepostas (o nftables recusa intervalos repetidos)
    for n in ipaddress.collapse_addresses(x for x in vistos if x.version == v): print(v, n)
PY
}
unidades() { # "4 <ip>" / "6 <ip>" das unidades com agente ativo (zonas dinâmicas)
  python3 - "$CONF_DIR/listas/zonas-dinamicas.conf" <<'PY'
import ipaddress, re, sys
vistos = set()
try:
    for l in open(sys.argv[1], encoding="utf-8"):
        m = re.match(r"^\s*([0-9A-Fa-f:.]{2,45})\s+\S+\s*;", l)
        if not m: continue
        try: ip = ipaddress.ip_address(m.group(1))
        except ValueError: continue
        if ip.is_loopback or ip.is_unspecified or ip in vistos: continue
        vistos.add(ip); print(ip.version, ip)
except FileNotFoundError:
    pass
PY
}
# FIREWALL_PROXY_RESTRITA=1: portas que seguem abertas a qualquer rede = só a dos agentes
# (com o ouvinte) e a 80 se algum domínio usa Let's Encrypt (validação HTTP-01)
publicas_proxy_restrita() {
  local p=""
  [ "${OUVINTE:-0}" = 1 ] && p="${PORTA_AGENTES:-8443}"
  if grep -qE '^DOMINIOS=.+' "$CONF_DIR/letsencrypt.conf" 2>/dev/null; then p="${p:+$p,}80"; fi
  printf '%s' "$p"
}
contem() { # ip -> 0 se está em alguma rede confiável
  python3 - "$1" 3< <(redes) <<'PY'
import ipaddress, os, sys
ip = ipaddress.ip_address(sys.argv[1])
for l in os.fdopen(3):
    v, n = l.split()
    if ip in ipaddress.ip_network(n): sys.exit(0)
sys.exit(1)
PY
}
sessoes_ssh() { # imprime IPs remotos de sessões SSH ativas (funciona mesmo via sudo)
  python3 - "${SSH_CLIENT:-}" <<'PY'
import ipaddress, shutil, subprocess, sys
ips = set()
def add(addr):
    host = addr.strip().strip("[]").split("%", 1)[0]
    if not host: return
    try: ip = ipaddress.ip_address(host)
    except ValueError: return
    mapped = getattr(ip, "ipv4_mapped", None)
    if mapped: ip = mapped
    if not (ip.is_loopback or ip.is_unspecified): ips.add(str(ip))

ssh_cli = sys.argv[1].split()
if ssh_cli: add(ssh_cli[0])
if shutil.which("ss"):
    r = subprocess.run(["ss", "-Htnp"], capture_output=True, text=True)
    for l in r.stdout.splitlines():
        parts = l.split()
        if len(parts) < 5 or parts[0] != "ESTAB": continue
        _, _, lport = parts[3].rpartition(":")
        proc = " ".join(parts[5:])
        if lport == "22" or "sshd" in proc:
            host, _, _ = parts[4].rpartition(":")
            add(host)
for ip in sorted(ips):
    print(ip)
PY
}

case "${1:-status}" in
  aplicar)
    if [ "${FIREWALL_RESTRITO:-0}" != 1 ]; then nft delete table inet $TABELA 2>/dev/null; exit 0; fi
    automatico=0; forcar=0; for a in "$@"; do [ "$a" = --automatico ] && automatico=1; [ "$a" = --forcar ] && forcar=1; done
    if [ "$automatico" = 0 ] && [ "$forcar" = 0 ]; then
      [ -n "${IPS_GESTAO:-}" ] || { echo "Recusado: defina IPS_GESTAO (IP fixo da equipe de TI) antes de restringir o firewall. (--forcar ignora)"; exit 1; }
      fora=()
      while IFS= read -r ip; do
        [ -n "$ip" ] && ! contem "$ip" && fora+=("$ip")
      done < <(sessoes_ssh)
      if [ "${#fora[@]}" -gt 0 ]; then
        echo "Recusado: a(s) sessão(ões) SSH aberta(s) de ${fora[*]} perderia(m) o acesso a esta máquina. Inclua em IPS_GESTAO ou numa zona. (--forcar ignora)"; exit 1
      fi
    fi
    v4="$(redes | awk '$1==4{print $2}' | paste -sd, - | sed 's/,/, /g')"
    v6="$(redes | awk '$1==6{print $2}' | paste -sd, - | sed 's/,/, /g')"
    restrita=0; [ "${FIREWALL_PROXY_RESTRITA:-0}" = 1 ] && restrita=1
    if [ "$restrita" = 1 ]; then pub="$(publicas_proxy_restrita | sed 's/,/, /g')"
    else pub="$(printf '%s,%s' "${PORTAS_PUBLICAS:-80,443}" "$PORTAS_PROXY" | tr ',' '\n' | grep -E '^[0-9]+$' | sort -un | paste -sd, - | sed 's/,/, /g')"; fi
    pp="$(printf '%s' "$PORTAS_PROXY" | sed 's/,/, /g')"
    u4="$(unidades | awk '$1==4{print $2}' | paste -sd, - | sed 's/,/, /g')"
    u6="$(unidades | awk '$1==6{print $2}' | paste -sd, - | sed 's/,/, /g')"
    e4=""; [ -n "$v4" ] && e4="elements = { $v4 };"   # montado antes: "}" dentro de ${...} quebraria
    e6=""; [ -n "$v6" ] && e6="elements = { $v6 };"
    f4=""; [ -n "$u4" ] && f4="elements = { $u4 };"
    f6=""; [ -n "$u6" ] && f6="elements = { $u6 };"
    {
      echo "table inet $TABELA"; echo "delete table inet $TABELA"
      echo "table inet $TABELA {"
      echo "  set confiaveis4 { type ipv4_addr; flags interval; $e4 }"
      echo "  set confiaveis6 { type ipv6_addr; flags interval; $e6 }"
      if [ "$restrita" = 1 ]; then
        echo "  set unidades4 { type ipv4_addr; $f4 }   # unidades com agente ativo (só a proxy)"
        echo "  set unidades6 { type ipv6_addr; $f6 }"
      fi
      echo "  chain input {"
      echo "    type filter hook input priority filter - 4; policy accept;"
      echo "    iif \"lo\" accept"
      echo "    ct state established,related accept      # respostas ao que o servidor abriu (centralizadores etc.)"
      echo "    ip saddr @confiaveis4 accept"
      echo "    ip6 saddr @confiaveis6 accept"
      if [ "$restrita" = 1 ]; then
        echo "    ip saddr @unidades4 tcp dport { $pp } accept    # unidades com agente: só a proxy"
        echo "    ip6 saddr @unidades6 tcp dport { $pp } accept"
        [ -n "$pub" ] && echo "    tcp dport { $pub } accept                # sinal dos agentes e Let's Encrypt"
      else
        echo "    tcp dport { $pub } accept                # proxy: agentes das UBS e Let's Encrypt (o nginx protege)"
      fi
      echo "    meta l4proto { icmp, ipv6-icmp } accept  # ping e descoberta de vizinhos do IPv6"
      echo "    udp sport 67 udp dport 68 accept         # DHCP"
      echo "    drop"
      echo "  }"
      echo "}"
    } | nft -f - || { echo "ERRO: o nftables recusou a regra; nada mudou."; exit 1; }
    if [ "$automatico" = 0 ]; then
      if [ "$restrita" = 1 ]; then echo "OK: só redes confiáveis ($(redes | wc -l)) e unidades com agente ativo ($(unidades | wc -l)) chegam à proxy; abertas a qualquer rede: ${pub:-nenhuma}. Emergência: $0 abrir"
      else echo "OK: só redes confiáveis chegam a esta máquina ($(redes | wc -l) rede(s)); públicas só as portas $pub da proxy. Emergência: $0 abrir"; fi
    fi
    ;;
  abrir)
    nft delete table inet $TABELA 2>/dev/null
    echo "Firewall restrito REMOVIDO: qualquer rede volta a chegar à máquina (emergência). Para restringir de novo: $0 aplicar"
    echo "Para manter assim mesmo após reiniciar: FIREWALL_RESTRITO=0 no .env e reinstale."
    ;;
  status)
    if [ "${FIREWALL_PROXY_RESTRITA:-0}" = 1 ]; then
      echo "FIREWALL_RESTRITO=${FIREWALL_RESTRITO:-0}  FIREWALL_PROXY_RESTRITA=1 (proxy só para redes confiáveis e unidades com agente)  abertas a todos: $(publicas_proxy_restrita)  gestão: ${IPS_GESTAO:-(nenhum)}"
    else
      echo "FIREWALL_RESTRITO=${FIREWALL_RESTRITO:-0}  portas públicas: ${PORTAS_PUBLICAS:-80,443}  gestão: ${IPS_GESTAO:-(nenhum)}"
    fi
    if nft list table inet $TABELA >/dev/null 2>&1; then echo "Restrição ATIVA. Redes confiáveis:"; redes | awk '{print "  " $2}'
      [ "${FIREWALL_PROXY_RESTRITA:-0}" = 1 ] && { echo "Unidades com agente ativo (só a proxy):"; unidades | awk '{print "  " $2}'; }
    else echo "Restrição inativa: a máquina aceita conexões de qualquer rede."; fi
    ;;
  testar)
    ip="${2:?informe um IP}"
    if contem "$ip"; then echo "$ip é CONFIÁVEL: chega a esta máquina."
    elif [ "${FIREWALL_PROXY_RESTRITA:-0}" = 1 ] && unidades | awk '{print $2}' | grep -qxF "$ip"; then echo "$ip é de uma UNIDADE COM AGENTE: chega só à proxy (80/443)."
    elif [ "${FIREWALL_PROXY_RESTRITA:-0}" = 1 ]; then echo "$ip NÃO é confiável: não chega à proxy; só à porta dos agentes/validação ($(publicas_proxy_restrita))."
    else echo "$ip NÃO é confiável: só chega às portas públicas da proxy (${PORTAS_PUBLICAS:-80,443})."; fi
    ;;
  *) echo "Uso: $0 aplicar [--forcar] | abrir | status | testar <IP>"; exit 1 ;;
esac
