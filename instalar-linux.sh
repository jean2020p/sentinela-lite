#!/usr/bin/env bash
# Sentinela Lite - instalação guiada no Linux (Ubuntu, Debian, AlmaLinux).
# Um comando só, na pasta do projeto:
#   sudo ./instalar-linux.sh
# Só instala: nenhuma pergunta. Instala o que faltar (nginx oficial, certbot,
# python3...), sobe a proxy com o painel administrativo e mostra o endereço da
# configuração inicial. O administrador, o e-SUS e os outros sistemas são
# cadastrados depois, pelo navegador. Com backup de tudo; se algo falhar, o
# servidor volta ao estado anterior. Com um .env já existente, usa ele.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
[ "$(id -u)" = 0 ] || { echo "Execute como root:  sudo ./instalar-linux.sh"; exit 1; }

echo "=============================================================="
echo " Sentinela Lite: proteção gratuita para o e-SUS PEC"
echo "=============================================================="

# ---- 1º: verificação prévia. Nada é instalado nem alterado antes dela ------------------
# (se faltar algo que impeça a proteção de funcionar, para aqui, sem ter mexido no servidor)
if [ -f .env ]; then ./scripts/verificar-requisitos.sh --env .env || exit 1; else ./scripts/verificar-requisitos.sh || exit 1; fi
echo

# ---- o mínimo para gerar a configuração --------------------------------------------
faltam=(); for c in python3 openssl curl; do command -v "$c" >/dev/null || faltam+=("$c"); done
if [ ${#faltam[@]} -gt 0 ]; then
  echo "Instalando: ${faltam[*]}..."
  if command -v apt-get >/dev/null; then apt-get update -q >/dev/null 2>&1 || true; DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${faltam[@]}" >/dev/null
  elif command -v dnf >/dev/null; then dnf install -y -q "${faltam[@]}" >/dev/null
  else echo "Instale ${faltam[*]} pelo gerenciador de pacotes e rode de novo."; exit 1; fi
fi

redes_locais() { # faixas privadas das placas de rede (ex.: 192.168.0.0/24)
  ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | python3 -c '
import ipaddress, sys
v = set()
for l in sys.stdin:
    n = ipaddress.ip_interface(l.strip()).network
    if n.is_private and 8 <= n.prefixlen <= 30: v.add(str(n))
print(",".join(sorted(v)))'
}
grava_env() { # chave valor  (troca a 1a linha "CHAVE=" ou "#CHAVE=" do .env)
  python3 - "$1" "$2" <<'PY'
import sys
k, v = sys.argv[1], sys.argv[2]
linhas = open('.env', encoding='utf-8').read().split('\n')
for i, l in enumerate(linhas):
    if l.startswith(k + '=') or l.startswith('#' + k + '='):
        linhas[i] = f'{k}={v}'; break
else:
    linhas.append(f'{k}={v}')
open('.env', 'w', encoding='utf-8').write('\n'.join(linhas))
PY
}

# ---- o instalador só instala: o resto se configura pelo painel, no navegador -------------
# Instalação nova: o .env mínimo (a rede local abre o painel; nenhum sistema ainda). O nginx sobe só
# com o painel, sem ocupar a 80/443, e o e-SUS segue como está até o primeiro sistema ser aplicado.
#
# Já instalado, com o pacote em outra pasta (versão nova baixada em outro lugar): a configuração em
# uso vem para cá, como no Windows. Atualizar ou reparar (reinstalar por cima) mantém tudo.
if [ ! -f .env ] && [ -x /usr/local/sbin/acesso-restrito ] && [ -f /etc/sentinela-lite/sentinela.env ]; then
  install -m 600 /etc/sentinela-lite/sentinela.env .env
  echo "Instalação existente encontrada: a configuração em uso (/etc/sentinela-lite/sentinela.env) foi trazida para esta pasta."
fi
# Instalação nova com restos de uma desinstalação antiga (até a 1.2.0, o reverter.sh --remover deixava a
# configuração e as contas do painel): viram um backup do Sentinela "desinstalacao" e saem do lugar. A
# instalação começa do zero, como a primeira; para voltar a ela: sudo acesso-restrito restaurar
anterior=""
if [ ! -f .env ] && [ ! -x /usr/local/sbin/acesso-restrito ]; then
  . scripts/acesso-restrito-backup.sh
  if anterior="$(ar_arquivar_sentinela scripts/sentinela-backup.py "$AR_BACKUPS/dados-anteriores/listas" "$AR_BACKUPS/dados-anteriores/extras")"; then
    [ -n "$anterior" ] && echo "Configuração de uma instalação anterior guardada no backup $(basename "$anterior"). Esta instalação começa do zero."
  else
    echo "AVISO: não consegui guardar a configuração da instalação anterior; ela fica onde está."; anterior=""
  fi
  # desinstalação feita pelo desinstalar.sh: o backup já existe; só lembrar no fim
  [ -n "$anterior" ] || anterior="$(ls -1d /var/backups/acesso-restrito/sentinela/2*-desinstalacao* 2>/dev/null | sort | tail -1 || true)"
fi
novo=0
if [ -f .env ]; then
  echo "Configuração existente (.env) mantida. Para mudar: pelo painel administrativo, ou edite o .env e rode de novo."
  # Dois caminhos, o mesmo resultado: o painel grava em /etc/sentinela-lite/painel.env (vale por cima
  # do .env) e este .env é o outro caminho. Vale a ÚLTIMA alteração: o que mudou neste .env desde a
  # instalação anterior deixa de ser sobreposto pelo painel (o painel.env anterior fica no histórico).
  if [ -f /etc/sentinela-lite/painel.env ] && [ -f /etc/sentinela-lite/sentinela.env ]; then
    mudou="$(python3 - .env /etc/sentinela-lite/sentinela.env /etc/sentinela-lite/painel.env <<'PY'
import re, sys
def ler(a):
    v = {}
    for l in open(a, encoding="utf-8", errors="replace"):
        m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$", l.rstrip("\r\n"))
        if m:
            v[m.group(1)] = m.group(2).strip().strip('"')
    return v
novo, antes, painel = ler(sys.argv[1]), ler(sys.argv[2]), ler(sys.argv[3])
mudou = sorted(k for k in painel if novo.get(k) != antes.get(k))
if mudou:
    linhas = [l for l in open(sys.argv[3], encoding="utf-8") if not any(re.match(rf"^\s*{k}\s*=", l) for k in mudou)]
    open(sys.argv[3] + ".novo", "w", encoding="utf-8").writelines(linhas)
print(" ".join(mudou))
PY
)"
    if [ -n "$mudou" ]; then
      mkdir -p /etc/sentinela-lite/historico
      cp -a /etc/sentinela-lite/painel.env "/etc/sentinela-lite/historico/painel-$(date +%Y%m%d%H%M%S).env"
      mv /etc/sentinela-lite/painel.env.novo /etc/sentinela-lite/painel.env
      echo "Mudou no .env e passa a valer por ele (antes vinha do painel): $mudou"
    fi
  fi
  # atualização de uma versão anterior à 1.2.0 (sem PAINEL no .env): liga o painel, a novidade da 1.2.0.
  # Quem pôs PAINEL=0 de propósito continua sem ele.
  if ! grep -qE '^[[:space:]]*PAINEL[[:space:]]*=' .env; then
    grava_env PAINEL 1
    echo "Painel administrativo ligado (novo na 1.2.0; abre só pela rede interna). Para desligar: PAINEL=0 no .env."
  fi
else
  novo=1
  locais="$(redes_locais)"
  cp .env.example .env
  grava_env IPS_LIBERADOS "$locais"
  grava_env SISTEMAS ESUS
  grava_env ESUS_ATIVO 0
  grava_env ESUS_DOMINIO ""
  grava_env SAIS_ATIVO 0
  grava_env PAINEL 1
  grava_env ESUS_PREPARAR 0   # o e-SUS só é ajustado a pedido, pelo painel ("Ajustar para mim")
  chmod 600 .env
  echo "Instalação nova: os sistemas (e-SUS e outros) são cadastrados depois, pelo painel administrativo."
  if [ -n "$locais" ]; then echo "Rede local deste servidor (abre o painel): $locais"
  else echo "Nenhuma rede local encontrada: o painel abre por um túnel SSH (instruções no fim)."; fi
  echo; ./scripts/verificar-requisitos.sh --env .env || { echo "Corrija o que faltou e rode de novo."; exit 1; }
fi
export REQUISITOS_OK=1   # o instalar.sh não repete a verificação

echo; echo "== Gerando a configuração..."
./gerar.sh .env
echo; echo "== Instalando (com backup de tudo; se algo falhar, volta ao estado anterior)..."
./saida/linux/instalar.sh
# ---- e-SUS e SAIS deste servidor: só detecta e guarda o backup da configuração (NADA é alterado) ----
# O ajuste (sair da 80/443, desligar o HTTPS próprio) é decisão de quem configura, pelo painel.
det="$(/usr/local/sbin/acesso-restrito sistemas detectar --backup 2>/dev/null)" || true
dv() { sed -n "s/^$1=//p" <<<"$det" | head -1; }
for s in ESUS SAIS; do
  [ "$(dv "${s}_ENCONTRADO")" = 1 ] || continue
  nome="e-SUS PEC"; [ "$s" = SAIS ] && nome="SAIS"
  echo
  echo "$nome encontrado em $(dv "${s}_PASTA") (porta $(dv "${s}_PORTA")$([ "$(dv "${s}_SSL")" = 1 ] && echo ', com HTTPS próprio'))."
  echo "  Nada foi alterado. Backup da configuração: $(dv "${s}_BACKUP")"
  if [ "$(dv "${s}_PRONTO")" = 1 ]; then
    echo "  Já pode ficar atrás da proxy: endereço interno http://127.0.0.1:$(dv "${s}_PORTA_PROXY")."
  else
    echo "  Para ficar atrás da proxy, ele precisa sair das portas 80/443 e desligar o HTTPS próprio."
    echo "  O painel mostra o passo a passo, ou faz o ajuste por você (com backup e volta automática)."
  fi
done

# ---- Painel: o administrador é criado pelo navegador, na tela de setup, com uma chave de uso único ----
# A chave aparece só no terminal (nunca num arquivo de log) e vale 24 h. No endereço, ela vem depois do
# "#": o navegador não manda essa parte ao servidor, então ela também não fica no log do nginx.
env_val() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" .env | tail -1 | tr -d '"\r'; }
if [ "$(env_val PAINEL)" = 1 ] && systemctl is-active --quiet sentinela-painel 2>/dev/null \
   && ! /usr/local/sbin/acesso-restrito painel mostrar >/dev/null 2>&1; then
  ip_rede="$(hostname -I 2>/dev/null | awk '{print $1}')"; porta_rede="$(env_val PAINEL_PORTA_REDE)"
  porta_rede="${porta_rede:-8090}"; porta_pnl="$(env_val PAINEL_PORTA)"; porta_pnl="${porta_pnl:-18091}"
  if [ -t 1 ]; then
    saida="$(/usr/local/sbin/acesso-restrito painel setup 2>&1)" || true
    chave="$(sed -n 's/^CHAVE DE INSTALAÇÃO: //p' <<<"$saida")"
    if [ -n "$chave" ]; then
      echo
      echo "=============================================================="
      echo " PAINEL ADMINISTRATIVO: falta criar o administrador"
      echo
      echo " Servidor na rede da Secretaria: num computador dessa rede, abra no navegador"
      echo "   http://${ip_rede:-<IP deste servidor>}:${porta_rede}/setup#chave=$chave"
      echo
      echo " Servidor na nuvem (VPS), ou sem acesso pela rede: abra um túnel SSH a partir"
      echo " do seu computador (o painel segue fechado para a internet):"
      echo "   ssh -L ${porta_pnl}:127.0.0.1:${porta_pnl} ${SUDO_USER:-usuario}@<IP público ou domínio do servidor>"
      echo "   e abra http://localhost:${porta_pnl}/setup#chave=$chave"
      echo
      echo " Defina o login e a senha; em seguida você já entra no painel"
      echo " e configura o resto por lá."
      echo
      echo " Chave de instalação: $chave"
      echo " Vale por 24 horas e uma única vez. Venceu ou perdeu? Gere outra: sudo acesso-restrito painel setup"
      echo "=============================================================="
    else
      echo "AVISO: não consegui gerar a chave de instalação do painel: $saida"
      echo "       Gere com: sudo acesso-restrito painel setup"
    fi
  else
    echo "Painel: para criar o administrador, rode num terminal: sudo acesso-restrito painel setup"
    echo "       (a chave de instalação aparece só na tela, nunca em arquivo de log)"
  fi
fi

echo
echo "=============================================================="
if grep -qs '[0-9]' saida/linux/acesso-restrito/portas-sistemas.conf; then   # há sistema publicado
  echo " Pronto. Teste: no celular, sem Wi-Fi, abra https://<seu domínio>/reset"
  echo " Deve aparecer a página de bloqueio. O e-SUS normal continua abrindo."
else
  echo " Pronto: a proxy está instalada, mas ainda não protege nenhum sistema"
  echo " (o e-SUS segue como estava). Abra o painel no endereço acima para"
  echo " criar o administrador e cadastrar o e-SUS."
fi
if [ -n "$anterior" ]; then
  echo " Há o backup de uma instalação anterior ($(basename "$anterior")). Esta instalação"
  echo " começou do zero. Para voltar à configuração de antes: sudo acesso-restrito restaurar"
fi
echo " Verificar se está tudo certo:  sudo acesso-restrito diagnostico"
echo "=============================================================="
