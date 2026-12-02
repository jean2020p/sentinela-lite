#!/usr/bin/env bash
# Instala o agente da UBS (Linux): roda a cada minuto e no boot (systemd timer).
# Uso (root):
#   sudo ./instalar-agente.sh                       pergunta servidor, unidade e token (na
#                                                   atualização, oferece os que já estão instalados)
#   sudo ./instalar-agente.sh <SERVIDOR> <UNIDADE> <TOKEN> [--inseguro]
#     ex.: sudo ./instalar-agente.sh https://esus.seumunicipio.uf.gov.br UBS_CENTRO 3f9a...
#     (o token é gerado na máquina principal: sudo acesso-restrito agente novo UBS_CENTRO)
#     --inseguro: aceita certificado autoassinado (SÓ para teste)
#   sudo ./instalar-agente.sh --remover
# Antes de instalar, TESTA a conexão com o servidor (endereço, porta, certificado, relógio e
# token; o teste não altera nada no servidor). Se falhar: no terminal, pergunta se instala
# mesmo assim; sem terminal, instala e avisa, ou aborta sem alterar nada com EXIGIR_CONEXAO=1.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "Execute como root (sudo)."; exit 1; }
DIRC=/etc/nginx-acesso-restrito-agente; BIN=/usr/local/sbin/nginx-acesso-restrito-agente
U=/etc/systemd/system/nginx-acesso-restrito-agente

if [ "${1:-}" = --remover ]; then
  systemctl disable --now nginx-acesso-restrito-agente.timer >/dev/null 2>&1 || true
  rm -f "$U.service" "$U.timer" "$BIN" /etc/sudoers.d/nginx-acesso-restrito-agente /usr/local/bin/verificar-conexao-esus /usr/share/applications/verificar-conexao-esus.desktop
  rm -rf "$DIRC" /var/lib/nginx-acesso-restrito-agente; systemctl daemon-reload
  echo "Agente removido (o log /var/log/nginx-acesso-restrito-agente.log foi mantido)."; exit 0
fi
# Dados da conexão: argumentos; sem eles, pergunta (oferecendo os já instalados)
INSEG=0; [ "${4:-}" = --inseguro ] && INSEG=1
if [ $# -ge 3 ]; then SERVIDOR="$1"; UNIDADE="$2"; TOKEN="$3"
else
  SERVIDOR=""; UNIDADE=""; TOKEN=""; INSEGURO=0
  # shellcheck disable=SC1090,SC1091
  [ -r "$DIRC/agente.conf" ] && . "$DIRC/agente.conf" && INSEG="${INSEGURO:-0}"
  [ -t 0 ] || { echo "Uso: sudo $0 <SERVIDOR> <UNIDADE> <TOKEN> [--inseguro]   (sem terminal, informe os três)"; exit 1; }
  echo "== Conexão com o servidor (máquina principal)"
  read -r -p "Endereço do servidor [${SERVIDOR:-https://esus.seumunicipio.uf.gov.br}]: " x; SERVIDOR="${x:-$SERVIDOR}"
  read -r -p "Unidade${UNIDADE:+ [$UNIDADE]}: " x; UNIDADE="${x:-$UNIDADE}"
  read -r -s -p "Token${TOKEN:+ [manter o atual: ****${TOKEN: -4}]}: " x; echo; TOKEN="${x:-$TOKEN}"
fi
SERVIDOR="${SERVIDOR%/}"; UNIDADE="$(printf '%s' "$UNIDADE" | tr 'a-z' 'A-Z')"
[[ "$SERVIDOR" =~ ^https://[A-Za-z0-9.:-]+$ ]] || { echo "Servidor inválido: $SERVIDOR (use https://dominio; o sinal não pode ir sem criptografia)"; exit 1; }
[[ "$UNIDADE" =~ ^[A-Z][A-Z0-9_]{1,30}$ ]] || { echo "Unidade inválida: $UNIDADE"; exit 1; }
[[ "$TOKEN" =~ ^[0-9a-f]{64}$ ]] || { echo "Token inválido (64 caracteres hexadecimais)."; exit 1; }
# ---- verificação prévia: nada é instalado nem alterado antes dela ----------------------------
req=0
echo "== Verificação prévia do agente"
if [ -d /run/systemd/system ]; then echo "[OK]      systemd (o agente roda por timer)"; else echo "[FALTA]   o systemd não está em uso: o agente roda por timer do systemd"; req=1; fi
gp=""; command -v apt-get >/dev/null && gp=apt-get; command -v dnf >/dev/null && gp="${gp:-dnf}"
for c in curl openssl; do
  if command -v "$c" >/dev/null; then echo "[OK]      $c"
  elif [ -n "$gp" ]; then echo "[INSTALA] $c ($gp)"
  else echo "[FALTA]   comando $c (instale pelo gerenciador de pacotes)"; req=1; fi
done
command -v visudo >/dev/null && echo "[OK]      sudo/visudo (atalho de emergência)" || echo "[AVISO]   sem visudo: o atalho de emergência para usuários comuns não será criado"
for d in /etc /var /usr/local; do
  livre="$(df -Pm "$d" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [ -n "$livre" ] && [ "$livre" -lt 50 ]; then echo "[FALTA]   pouco espaço em $d: ${livre} MB"; req=1; fi
done
if command -v curl >/dev/null; then
  c="$(curl -sk -m 10 -o /dev/null -w '%{http_code}' "$SERVIDOR/__ar/ip" 2>/dev/null || true)"
  if [ -n "$c" ] && [ "$c" != 000 ]; then echo "[OK]      servidor responde ($SERVIDOR)"
  else echo "[AVISO]   o servidor $SERVIDOR não respondeu agora (internet, DNS, firewall?): o agente instala e tenta a cada minuto"; fi
fi
[ "$req" = 0 ] || { echo "Corrija os itens [FALTA] e rode de novo. NADA foi alterado nesta máquina."; exit 1; }

for c in curl openssl; do command -v $c >/dev/null || { apt-get install -y -q $c >/dev/null 2>&1 || dnf install -y -q $c >/dev/null 2>&1; }; done

# ---- teste da conexão (o mesmo do botão "Testar"; não altera nada no servidor) ---------------
tconf="$(mktemp -d)"; trap 'rm -rf "$tconf"' EXIT
printf 'SERVIDOR=%q\nUNIDADE=%q\nTOKEN=%q\nINSEGURO=%s\n' "$SERVIDOR" "$UNIDADE" "$TOKEN" "$INSEG" > "$tconf/agente.conf"; chmod 600 "$tconf/agente.conf"
[ -n "${AGENTE_INTERFACE:-}" ] && printf 'INTERFACE=%q\n' "$AGENTE_INTERFACE" >> "$tconf/agente.conf"   # só para os testes automatizados
echo
if AGENTE_CONF="$tconf/agente.conf" bash ./agente-ubs.sh --testar; then echo
else
  echo
  if [ "${EXIGIR_CONEXAO:-0}" = 1 ]; then echo "Instalação interrompida (EXIGIR_CONEXAO=1): o teste falhou. NADA do agente foi instalado."; exit 1; fi
  if [ -t 0 ]; then
    read -r -p "O teste falhou. Instalar mesmo assim (ex.: máquina preparada antes de ir para a UBS)? [s/N] " x
    [[ "$x" =~ ^[sS] ]] || { echo "Nada do agente foi instalado. Corrija e rode de novo."; exit 1; }
  else echo "AVISO: o teste falhou; instalando mesmo assim (o agente tenta a cada minuto). Para abortar nesse caso: EXIGIR_CONEXAO=1"; fi
fi

# Versão: instalação nova, atualização ou reinstalação (versao.env na pasta do agente;
# histórico em versao-historico.log). Downgrade só de propósito: PERMITIR_DOWNGRADE=1.
VNOVA="$(head -1 VERSION 2>/dev/null | tr -d '\r ' || true)"; [[ "$VNOVA" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || VNOVA=0.0.0
VANT="$(sed -n 's/^VERSAO=//p' "$DIRC/versao.env" 2>/dev/null | head -1 || true)"
[ -z "$VANT" ] && [ -f "$DIRC/agente.conf" ] && VANT=1.0.0   # a 1.0.0 não gravava a versão
if [ -z "$VANT" ]; then TIPO=nova; echo "Agente da UBS $VNOVA: instalação nova"
elif [ "$VANT" = "$VNOVA" ]; then TIPO=reinstalacao; echo "Agente da UBS $VNOVA: reinstalação"
elif [ "$(printf '%s\n%s\n' "$VANT" "$VNOVA" | sort -V | head -1)" = "$VANT" ]; then TIPO=atualizacao; echo "Agente da UBS: atualização da versão $VANT para a $VNOVA"
else
  TIPO=downgrade
  if [ "${PERMITIR_DOWNGRADE:-0}" != 1 ]; then
    echo "Instalação interrompida: o agente instalado é da versão $VANT, MAIS NOVA que esta ($VNOVA)."
    echo "  Use o pacote mais novo, ou, para voltar mesmo assim: sudo PERMITIR_DOWNGRADE=1 $0 ..."; exit 1
  fi
  echo "AVISO: voltando o agente da versão $VANT para a $VNOVA (PERMITIR_DOWNGRADE=1)."
fi

mkdir -p "$DIRC"; chmod 700 "$DIRC"
printf 'SERVIDOR=%q\nUNIDADE=%q\nTOKEN=%q\nINTERVALO=300\nINSEGURO=%s\n' "$SERVIDOR" "$UNIDADE" "$TOKEN" "$INSEG" > "$DIRC/agente.conf"
chmod 600 "$DIRC/agente.conf"
agora="$(date '+%Y-%m-%d %H:%M:%S')"
printf '# Sentinela Lite: versão instalada (gravado pelo instalador; não edite)\nCOMPONENTE=agente\nVERSAO=%s\nVERSAO_ANTERIOR=%s\nINSTALACAO=%s\nINSTALADO_EM=%s\n' \
  "$VNOVA" "$VANT" "$TIPO" "$agora" > "$DIRC/versao.env"
printf '%s\t%s\t%s -> %s\n' "$agora" "$TIPO" "${VANT:--}" "$VNOVA" >> "$DIRC/versao-historico.log"
install -m 755 agente-ubs.sh "$BIN"
printf '[Unit]\nDescription=Agente da UBS: informa o IP publico a proxy (nginx-acesso-restrito-ip)\nWants=network-online.target\nAfter=network-online.target\n[Service]\nType=oneshot\nExecStart=%s\n' "$BIN" > "$U.service"
printf '[Unit]\nDescription=Agente da UBS a cada minuto\n[Timer]\nOnBootSec=30s\nOnUnitActiveSec=60s\nAccuracySec=5s\n[Install]\nWantedBy=timers.target\n' > "$U.timer"
systemctl daemon-reload; systemctl enable --now nginx-acesso-restrito-agente.timer >/dev/null 2>&1

# Verificação de EMERGÊNCIA para qualquer usuário (depois de queda de energia/reinício):
# só ESTE comando pode ser rodado como root sem senha; o token continua inacessível.
# env_reset + always_set_home: pelo sudo, nada do ambiente do usuário chega ao agente
printf 'Defaults!%s env_reset,always_set_home\nALL ALL=(root) NOPASSWD: %s --agora\n' "$BIN" "$BIN" > /etc/sudoers.d/nginx-acesso-restrito-agente
chmod 440 /etc/sudoers.d/nginx-acesso-restrito-agente
visudo -cf /etc/sudoers.d/nginx-acesso-restrito-agente >/dev/null || rm -f /etc/sudoers.d/nginx-acesso-restrito-agente
printf '#!/bin/sh\n# Verificar conexão com o e-SUS (agente da UBS): confere e avisa a troca de IP na hora\nexec sudo -n %s --agora\n' "$BIN" > /usr/local/bin/verificar-conexao-esus
chmod 755 /usr/local/bin/verificar-conexao-esus
printf '[Desktop Entry]\nType=Application\nName=Verificar conexão com o e-SUS\nComment=Depois de queda de energia ou reinício: confere a conexão e avisa a troca de IP na hora\nExec=sh -c "verificar-conexao-esus; echo; read -p \\"Enter para fechar\\" x"\nTerminal=true\nIcon=network-transmit-receive\nCategories=Network;\n' > /usr/share/applications/verificar-conexao-esus.desktop
rm -f /var/lib/nginx-acesso-restrito-agente/estado
if "$BIN"; then echo "OK: agente da unidade $UNIDADE instalado e o primeiro sinal foi aceito."; else
  echo "ATENÇÃO: agente instalado, mas o primeiro sinal falhou. Veja /var/log/nginx-acesso-restrito-agente.log"; fi
echo "Testar a conexão (sem enviar sinal): sudo $BIN --testar"
echo "Emergência (qualquer usuário): verificar-conexao-esus   (ou no menu: Verificar conexão com o e-SUS)"
echo "Log: /var/log/nginx-acesso-restrito-agente.log   Remover: sudo $0 --remover"
