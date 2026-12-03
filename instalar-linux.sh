#!/usr/bin/env bash
# Sentinela Lite - instalação guiada no Linux (Ubuntu, Debian, AlmaLinux).
# Um comando só, na pasta do projeto:
#   sudo ./instalar-linux.sh
# Faz as perguntas (IP da Secretaria, domínio, e-mail...), cria o .env, gera a
# configuração e instala com backup de tudo. Instala sozinho o que faltar (nginx
# oficial, certbot, python3...) e emite o certificado HTTPS. Se algo falhar, o
# servidor volta ao estado anterior.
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

pergunta() { # texto padrão -> resposta
  local r; read -r -p "$1${2:+ [$2]}: " r; printf '%s' "${r:-$2}"
}
sim() { # texto padrão(S|N)
  local r; read -r -p "$1 [$( [ "$2" = S ] && echo 'S/n' || echo 's/N' )]: " r; r="${r:-$2}"
  [[ "$r" =~ ^[sSyY] ]]
}
limpa_dominio() { # "https://Esus.X.gov.br:443/pagina" -> "esus.x.gov.br"
  local d; d="$(printf '%s' "$1" | tr 'A-Z' 'a-z' | sed -E 's#^[a-z]+://##; s#[/?#].*$##; s#^.*@##; s#:.*$##; s#\.+$##')"; printf '%s' "$d"
}
dominio_valido() {
  python3 - "$1" <<'PY'
import re, sys
d = sys.argv[1]
ok = 4 <= len(d) <= 253 and '.' in d and '..' not in d and re.fullmatch(r'[a-z0-9.-]+', d) \
     and all(1 <= len(r) <= 63 and not r.startswith('-') and not r.endswith('-') for r in d.split('.')) \
     and re.fullmatch(r'[a-z]{2,}', d.split('.')[-1])
sys.exit(0 if ok else 1)
PY
}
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

usar_existente=0
if [ -f .env ] && sim "Já existe uma configuração (.env). Usar a configuração existente?" S; then usar_existente=1; fi

if [ "$usar_existente" = 0 ]; then
  echo
  echo "1) Quem pode abrir o /reset do e-SUS"
  echo "   Informe o IP público da Secretaria de Saúde (para descobrir, abra https://ifconfig.me"
  echo "   num computador da Secretaria). Pode informar mais de um, separados por vírgula."
  ips=""
  while :; do
    ips="$(pergunta '   IP público da Secretaria' '')"
    [ -z "$ips" ] || [[ "$ips" =~ ^[0-9a-fA-F:./,\ ]+$ ]] && break
    echo "   Use só IPs e faixas, separados por vírgula (ex.: 203.0.113.10)."
  done
  locais="$(redes_locais)"
  if [ -n "$locais" ]; then
    echo "   Rede local deste servidor: $locais"
    if sim "   Liberar também a rede local? (recomendado se o servidor fica dentro da Secretaria)" S; then
      ips="${ips:+$ips,}$locais"
    fi
  fi
  [ -n "$ips" ] || { echo "ERRO: informe pelo menos um IP ou libere a rede local."; exit 1; }

  echo
  echo "2) Endereço do e-SUS"
  while :; do
    dom="$(limpa_dominio "$(pergunta '   Domínio que os profissionais digitam (ex.: esus.seumunicipio.uf.gov.br)' '')")"
    dominio_valido "$dom" && break
    echo "   Domínio inválido. Informe só o nome (sem https://, sem caminho, sem porta). Endereço IP não serve."
  done
  ups="$(pergunta '   Endereço interno do e-SUS neste servidor' 'http://127.0.0.1:8080')"
  [[ "$ups" =~ ^https?:// ]] || ups="http://$ups"; ups="${ups%/}"
  rx_ups='^https?://[][A-Za-z0-9.:-]+$'   # "]" primeiro na lista; com \[\] o bash recusava até o padrão
  [[ "$ups" =~ $rx_ups ]] || { echo "ERRO: endereço interno inválido (use http://endereço:porta)."; exit 1; }

  echo
  echo "3) Certificado HTTPS (Let's Encrypt, gratuito e renovado sozinho)"
  echo "   Requisitos: o domínio aponta para este servidor e a porta 80 está aberta para a internet."
  while :; do
    email="$(pergunta '   E-mail para os avisos do certificado' '')"
    [[ "$email" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] && break
    echo "   Informe um e-mail válido."
  done

  echo
  echo "4) Página de bloqueio (aparece para quem for bloqueado)"
  municipio="$(pergunta '   Município' 'Seu Município')"
  setor="$(pergunta '   Setor' 'Secretaria Municipal de Saúde')"

  echo
  echo "5) Painel administrativo (recomendado)"
  echo "   Pelo navegador: liberar e bloquear IPs, agentes, hosts e ver se está tudo funcionando."
  echo "   Na rede interna ele abre em http://<IP deste servidor>:8090 (só a rede interna; sem certificado)."
  echo "   Sem o painel, tudo continua pelo .env e pelo comando acesso-restrito."
  painel=0; sim "   Instalar o painel administrativo?" S && painel=1

  cp .env.example .env
  grava_env IPS_LIBERADOS "$ips"
  grava_env ESUS_DOMINIO "$dom"
  grava_env ESUS_UPSTREAM "$ups"
  grava_env ESUS_SSL letsencrypt
  grava_env LETSENCRYPT_EMAIL "$email"
  grava_env ORG_NOME "Sistema fornecido pela Prefeitura Municipal de $municipio"
  grava_env ORG_SETOR "$setor"
  grava_env SAIS_ATIVO 0
  grava_env PAINEL "$painel"
  chmod 600 .env
  echo; echo "Configuração salva em .env (para mudar depois: edite o .env e rode este comando de novo)."
fi

if [ "$usar_existente" = 0 ]; then   # configuração nova: confere o que depende dela (portas, e-SUS, domínio)
  echo; ./scripts/verificar-requisitos.sh --env .env || { echo "A configuração foi salva em .env; corrija o que faltou e rode de novo."; exit 1; }
fi
export REQUISITOS_OK=1   # o instalar.sh não repete a verificação

echo; echo "== Gerando a configuração..."
./gerar.sh .env
echo; echo "== Instalando (com backup de tudo; se algo falhar, volta ao estado anterior)..."
./saida/linux/instalar.sh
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
      echo " Num computador da rede interna, abra no navegador:"
      echo "   http://${ip_rede:-<IP deste servidor>}:${porta_rede}/setup#chave=$chave"
      echo
      echo " Defina o login e a senha; em seguida você já entra no painel"
      echo " e configura o resto por lá."
      echo
      echo " Chave de instalação: $chave"
      echo " Vale por 24 horas e uma única vez. Perdeu? sudo acesso-restrito painel setup"
      echo
      echo " Sem acesso pela rede interna? Por um túnel SSH:"
      echo "   ssh -L ${porta_pnl}:127.0.0.1:${porta_pnl} ${SUDO_USER:-usuario}@${ip_rede:-servidor}"
      echo "   e abra http://localhost:${porta_pnl}/setup#chave=$chave"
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
echo " Pronto. Teste: no celular, sem Wi-Fi, abra https://<seu domínio>/reset"
echo " Deve aparecer a página de bloqueio. O e-SUS normal continua abrindo."
echo " Verificar se está tudo certo:  sudo acesso-restrito diagnostico"
echo "=============================================================="
