#!/usr/bin/env bash
# Testes de ponta a ponta do Sentinela Lite no Linux (GitHub Actions: ubuntu-22.04/24.04).
# Roda num servidor DESCARTÁVEL: instala, reconfigura, quebra de propósito e remove.
# NÃO rode num servidor de verdade.
#   sudo testes/ci/cenarios-linux.sh
# "Fora da rede" é simulado saindo do endereço 127.0.0.2 (a proxy só confia em
# 127.0.0.1 e IPS_LIBERADOS); "dentro" sai de 127.0.0.1.
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "Execute como root (servidor descartável)."; exit 1; }
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
DOM=esus.teste.local
FORA=127.0.0.2
TRAB=/tmp/sentinela-ci; rm -rf "$TRAB"; mkdir -p "$TRAB"
ok=0; falhou=0; FALHAS=()

secao() { echo; echo "=================== $* ==================="; }
confere() { # descricao esperado obtido
  if [ "$2" = "$3" ]; then ok=$((ok+1)); printf '  [OK    ] %-62s %s\n' "$1" "$3"
  else falhou=$((falhou+1)); FALHAS+=("$1 (esperado $2, obtido $3)"); printf '  [FALHOU] %-62s esperado %s, obtido %s\n' "$1" "$2" "$3"
    anota error "$1" "esperado $2, obtido $3"; fi
}
# anotação no GitHub Actions (aparece no resumo e no PR; várias linhas viram %0A)
anota() {
  [ -n "${GITHUB_ACTIONS:-}" ] || return 0
  local m="${3//%/%25}"; m="${m//$'\n'/%0A}"
  echo "::$1 title=Linux $(. /etc/os-release; echo "$VERSION_ID") - $2::$m"
}
cod() { # origem caminho [extra curl...] -> código HTTP (corpo em $TRAB/corpo)
  local o="$1" p="$2"; shift 2
  curl -sk -m 15 -o "$TRAB/corpo" -w '%{http_code}' --interface "$o" --resolve "$DOM:443:127.0.0.1" "$@" "https://$DOM$p" 2>/dev/null || true
}
generica() { grep -q 'Solicitação não concluída' "$TRAB/corpo" && ! grep -qi nginx "$TRAB/corpo" && echo sim || echo nao; }
hash_nginx() { find /etc/nginx -type f ! -name 'paises*' -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -c1-16; }   # as faixas por país se atualizam sozinhas (em segundo plano)
env_set() { # chave valor  (no .env de teste)
  python3 - "$TRAB/.env" "$1" "$2" <<'PY'
import sys
arq, k, v = sys.argv[1:]
l = open(arq, encoding='utf-8').read().split('\n')
for i, x in enumerate(l):
    if x.startswith(k + '=') or x.startswith('#' + k + '='):
        l[i] = f'{k}={v}'; break
else:
    l.append(f'{k}={v}')
open(arq, 'w', encoding='utf-8').write('\n'.join(l))
PY
}
instala() { # gera e instala com o .env de teste; devolve o código do instalar.sh
  (cd "$TRAB/repo" && ./gerar.sh "$TRAB/.env" >"$TRAB/gerar.log" 2>&1) || { tail -5 "$TRAB/gerar.log"; return 99; }
  (cd "$TRAB/repo/saida/linux" && ENV_ORIGEM="$TRAB/.env" ./instalar.sh >"$TRAB/instalar.log" 2>&1); local r=$?
  sleep 2; return $r
}
simulador() { # liga|desliga
  pkill -f esus_simulado.py 2>/dev/null; sleep 1
  if [ "$1" = liga ]; then
    nohup python3 "$RAIZ/testes/ci/esus_simulado.py" 8080 127.0.0.1 >/dev/null 2>&1 &
    # espera responder (até 30 s): a máquina do GitHub às vezes demora para subir o python
    for _ in $(seq 30); do [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ 2>/dev/null)" = 200 ] && break; sleep 1; done
  fi
  return 0
}

secao "Preparação"
grep -q " $DOM" /etc/hosts || echo "127.0.0.1 $DOM" >> /etc/hosts
# instala a partir do PACOTE da página Releases (o mesmo .tar.gz que o técnico baixa)
bash "$RAIZ/instalador-linux/empacotar.sh" "$TRAB/pacotes" >"$TRAB/empacotar.log" 2>&1 || { cat "$TRAB/empacotar.log"; anota error "empacotar.sh" "$(cat "$TRAB/empacotar.log")"; exit 1; }
tar -xzf "$TRAB"/pacotes/sentinela-lite_v*_Linux.tar.gz -C "$TRAB" && mv "$TRAB"/sentinela-lite-[0-9]*/ "$TRAB/repo"
mkdir -p "$TRAB/agente-pacote" && tar -xzf "$TRAB"/pacotes/sentinela-lite-agente_v*_Linux.tar.gz -C "$TRAB/agente-pacote" --strip-components=1
simulador liga
# certificado de teste assinado por uma AC de teste (modo "arquivo"), fora do /tmp:
# o nginx confinado (PrivateTmp) não enxerga o /tmp de quem instala
CERTS=/etc/sentinela-ci; rm -rf "$CERTS"; mkdir -p "$CERTS"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=AC de teste do Sentinela" -keyout "$CERTS/ac.key" -out "$CERTS/ac.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$DOM" -keyout "$CERTS/srv.key" -out "$CERTS/srv.csr" 2>/dev/null
printf 'subjectAltName=DNS:%s\n' "$DOM" > "$TRAB/san.ext"
openssl x509 -req -in "$CERTS/srv.csr" -CA "$CERTS/ac.pem" -CAkey "$CERTS/ac.key" -CAcreateserial -days 365 -extfile "$TRAB/san.ext" -out "$CERTS/srv.pem" 2>/dev/null
cat "$CERTS/srv.pem" "$CERTS/ac.pem" > "$CERTS/fullchain.pem"
cp "$RAIZ/.env.example" "$TRAB/.env"
env_set IPS_LIBERADOS 203.0.113.10
env_set ESUS_DOMINIO "$DOM"; env_set ESUS_UPSTREAM http://127.0.0.1:8080
env_set ESUS_SSL arquivo; env_set ESUS_SSL_CERT "$CERTS/fullchain.pem"; env_set ESUS_SSL_KEY "$CERTS/srv.key"
env_set ESUS_PREPARAR 0; env_set SAIS_ATIVO 0; env_set LETSENCRYPT_EMAIL ci@exemplo.org
rm -f /etc/nginx/sites-enabled/default   # site padrão da distribuição (se houver)

secao "1. Instalação guiada pelo pacote (como na documentação; nginx oficial instalado sozinho)"
confere "pacote: instalar-linux.sh executável" sim "$([ -x "$TRAB/repo/instalar-linux.sh" ] && [ -x "$TRAB/repo/gerar.sh" ] && echo sim || echo nao)"
confere "pacote do agente: os dois scripts executáveis" sim "$([ -x "$TRAB/agente-pacote/agente-ubs.sh" ] && [ -x "$TRAB/agente-pacote/instalar-agente.sh" ] && echo sim || echo nao)"
confere "pacotes: nenhum .sh com CRLF" 0 "$(grep -rlI $'\r' --include='*.sh' "$TRAB/repo" "$TRAB/agente-pacote" | wc -l)"
# verificação prévia: roda ANTES de qualquer mudança; com impedimento, nada é instalado
(cd "$TRAB/repo" && ./scripts/verificar-requisitos.sh >"$TRAB/req.log" 2>&1); r=$?
confere "verificação prévia: servidor limpo passa" 0 "$r"
[ "$r" = 0 ] || anota error "verificar-requisitos.sh" "$(grep -E 'FALTA|AVISO' "$TRAB/req.log")"
confere "verificação prévia: sem root é recusada" 1 "$(cd "$TRAB/repo" && setpriv --reuid=nobody --regid=nogroup --clear-groups ./scripts/verificar-requisitos.sh >/dev/null 2>&1; echo $?)"
nginx_antes="$(command -v nginx || echo nenhum)"; pac_antes="$(dpkg -l 2>/dev/null | wc -l)"
python3 -c 'import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", 80)); s.listen(1); time.sleep(300)' & pid_80=$!
sleep 1
(cd "$TRAB/repo" && ./instalar-linux.sh </dev/null >"$TRAB/req-guiado.log" 2>&1); r=$?
kill "$pid_80" 2>/dev/null; wait "$pid_80" 2>/dev/null
confere "porta 80 de outro programa: instalação aborta na verificação" sim "$([ "$r" != 0 ] && grep -q 'porta 80 ocupada por: python3' "$TRAB/req-guiado.log" && echo sim || echo nao)"
confere "abortou sem mexer em nada (nginx, pacotes, configuração)" "$nginx_antes $pac_antes nao nao" \
  "$(command -v nginx || echo nenhum) $(dpkg -l 2>/dev/null | wc -l) $([ -e /etc/nginx/acesso-restrito ] && echo sim || echo nao) $([ -e "$TRAB/repo/.env" ] && echo sim || echo nao)"
# um SAIS neste servidor (só o .env, com HTTPS próprio na 443): o instalador detecta, guarda o backup e NÃO mexe
mkdir -p /opt/sais && printf 'APP_PORT=443\nHTTPS_ENABLED=true\nSSL_DOMAIN=sais.teste.local\nDB_PASS=segredo-de-teste\n' > /opt/sais/.env
sais_antes="$(sha256sum /opt/sais/.env | cut -c1-16)"
# instalação nova: o instalador só instala (nenhuma pergunta). Sobe só o painel; nenhum sistema ainda
(cd "$TRAB/repo" && ./instalar-linux.sh </dev/null >"$TRAB/guiado.log" 2>&1); r=$?
confere "instalação nova (instalar-linux.sh, sem perguntas) sem erro" 0 "$r"
[ "$r" = 0 ] || { tail -30 "$TRAB/guiado.log"; anota error "instalar-linux.sh (nova)" "$(tail -25 "$TRAB/guiado.log")"; }
confere "nova: .env só para o root (600)" 600 "$(stat -c %a "$TRAB/repo/.env" 2>/dev/null)"
confere "nova: painel ligado e nenhum sistema" sim "$(grep -qx 'PAINEL=1' "$TRAB/repo/.env" && grep -qx 'ESUS_ATIVO=0' "$TRAB/repo/.env" && grep -qx 'SISTEMAS=ESUS' "$TRAB/repo/.env" && echo sim || echo nao)"
n80="$(ss -ltnpH 2>/dev/null | grep nginx | grep -cE ':(80|443) ')"
confere "nova: o nginx não ocupa a 80 nem a 443" 0 "$n80"
[ "$n80" = 0 ] || anota error "nova: quem escuta na 80/443" "$(ss -ltnpH 2>/dev/null | grep -E ':(80|443) '; nginx -T 2>/dev/null | grep -nE '^# configuration file|^[[:space:]]*listen' | grep -B1 -E 'listen[^;]*(80|443)')"
confere "nova: painel na porta da rede interna (8090)" 1 "$(ss -ltnpH 2>/dev/null | grep nginx | grep -cE '0\.0\.0\.0:8090 ')"
confere "nova: o e-SUS segue como estava (8080 direto)" 200 "$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ 2>/dev/null)"
confere "nova: o instalador explica o próximo passo (painel)" sim "$(grep -q 'ainda não protege nenhum sistema' "$TRAB/guiado.log" && echo sim || echo nao)"
confere "nova: SAIS encontrado e informado (nada alterado)" sim "$(grep -q 'SAIS encontrado em /opt/sais' "$TRAB/guiado.log" && grep -q 'Nada foi alterado' "$TRAB/guiado.log" && echo sim || echo nao)"
confere "nova: .env do SAIS intocado" "$sais_antes" "$(sha256sum /opt/sais/.env | cut -c1-16)"
confere "nova: backup da configuração do SAIS (original)" sim "$([ -f /var/backups/acesso-restrito/sais/original/sais.env ] && echo sim || echo nao)"
d="$(sudo -u sentinela-painel sudo -n /usr/local/sbin/acesso-restrito sistemas detectar 2>&1)"
confere "sistemas detectar pela conta do painel (sudo restrito)" "1 0 0" \
  "$(sed -n 's/^SAIS_ENCONTRADO=//p' <<<"$d") $(sed -n 's/^SAIS_PRONTO=//p' <<<"$d") $(sed -n 's/^ESUS_ENCONTRADO=//p' <<<"$d")"
confere "painel não consegue outra ação de sistemas (sudo)" 1 "$(sudo -u sentinela-painel sudo -n /usr/local/sbin/acesso-restrito sistemas ajustar outro >/dev/null 2>&1; echo $?)"
rm -rf /opt/sais /var/backups/acesso-restrito/sais
acesso-restrito diagnostico > "$TRAB/diag-nova.txt" 2>&1; r=$?
confere "nova: diagnóstico sem erros (sem sistema)" 0 "$r"; [ "$r" = 0 ] || anota error "diagnóstico (nova)" "$(grep ERRO "$TRAB/diag-nova.txt")"
s="$(acesso-restrito painel setup 2>&1)"; chave_n="$(sed -n 's/^CHAVE DE INSTALAÇÃO: //p' <<<"$s")"
c="$(curl -s -m 15 --interface 127.0.0.1 -o /dev/null -w '%{http_code} %{redirect_url}' http://127.0.0.1:8090/login 2>/dev/null)"
confere "nova: o painel leva à configuração inicial" "303 http://127.0.0.1:8090/setup" "$c"
# o primeiro sistema, pelo mesmo caminho do assistente do painel (config aplicar): o e-SUS passa a valer
cat > "$TRAB/primeiro.env" <<EOF
IPS_LIBERADOS=203.0.113.10
LETSENCRYPT_EMAIL=ci@exemplo.org
SISTEMAS=ESUS
ESUS_ATIVO=1
ESUS_NOME=e-SUS PEC
ESUS_DOMINIO=$DOM
ESUS_UPSTREAM=http://127.0.0.1:8080
ESUS_SSL=arquivo
ESUS_SSL_CERT=$CERTS/fullchain.pem
ESUS_SSL_KEY=$CERTS/srv.key
ESUS_ROTAS_RESTRITAS=/reset
ESUS_PROTEGER_GRAPHQL_RESET=1
EOF
AR_QUEM=painel/ci acesso-restrito config aplicar "$TRAB/primeiro.env" >"$TRAB/primeiro.log" 2>&1; r=$?
confere "primeiro sistema aplicado (config aplicar, como o painel)" 0 "$r"
[ "$r" = 0 ] || anota error "config aplicar (primeiro sistema)" "$(tail -20 "$TRAB/primeiro.log"; tail -20 /etc/sentinela-lite/ultima-instalacao.log 2>/dev/null)"
c="$(cod $FORA /reset)"; confere "primeiro sistema: /reset bloqueado de fora" "404 sim" "$c $(generica)"
c="$(cod $FORA /)"; confere "primeiro sistema: e-SUS abre de fora pela proxy" 200 "$c"
# volta ao ponto de partida dos outros cenários: sem painel.env (o .env de teste é que vale) e sem chave de setup
rm -f /etc/sentinela-lite/painel.env /var/lib/sentinela-painel/setup-chave.json
# mudar a configuração depois (documentação): .env na pasta do pacote e o mesmo comando
cp "$TRAB/.env" "$TRAB/repo/.env"
(cd "$TRAB/repo" && ./instalar-linux.sh </dev/null >"$TRAB/instalar.log" 2>&1); r=$?
confere "mudar a configuração (o .env da pasta vale)" 0 "$r"
[ "$r" = 0 ] || { tail -30 "$TRAB/instalar.log"; anota error "log do instalar.sh" "$(tail -25 "$TRAB/instalar.log")"; }
confere "nginx sem vulnerabilidades conhecidas" 0 "$(/etc/nginx/acesso-restrito/verificar-nginx.sh >/dev/null 2>&1; echo $?)"
confere "segunda cópia dos backups em /etc/sentinela-lite-backup (só do root)" "700 root" "$(stat -c '%a %U' /etc/sentinela-lite-backup 2>/dev/null)"
acesso-restrito diagnostico > "$TRAB/diag.txt" 2>&1; r=$?
confere "diagnóstico sem erros" 0 "$r"; [ "$r" = 0 ] || { grep ERRO "$TRAB/diag.txt"; anota error "diagnóstico" "$(grep ERRO "$TRAB/diag.txt")"; }
VS=/etc/nginx/acesso-restrito/versao.env; HV=/var/backups/acesso-restrito/versao-historico.log; TAB=$'\t'
V="$(head -1 "$TRAB/repo/VERSION" | tr -d '\r ')"
vcampo() { sed -n "s/^$1=//p" "$VS" 2>/dev/null; }
confere "versão gravada (guiado = nova; mudar configuração = reinstalação)" "$V reinstalacao $V" "$(vcampo VERSAO) $(vcampo INSTALACAO) $(vcampo VERSAO_ANTERIOR)"
confere "histórico de versões tem a instalação nova" sim "$(grep -qF "nova${TAB}- -> $V" "$HV" && echo sim || echo nao)"
confere "diagnóstico mostra a versão" sim "$(grep -qF "[OK] Sentinela Lite $V" "$TRAB/diag.txt" && echo sim || echo nao)"
# saúde (faixa "operando normalmente" do painel): rápida, sem internet, sempre sai com 0
acesso-restrito saude > "$TRAB/saude.txt" 2>&1; r=$?
confere "saúde: responde (código 0)" 0 "$r"
confere "saúde: nginx válido e em execução" sim "$(grep -q '^\[OK\] configuração do nginx válida' "$TRAB/saude.txt" && grep -q '^\[OK\] nginx em execução' "$TRAB/saude.txt" && echo sim || echo nao)"
confere "saúde: usa o diagnóstico diário (sem internet)" sim "$(grep -q 'diagnóstico diário' "$TRAB/saude.txt" && echo sim || echo nao)"

secao "1b. Versões: atualização, rollback (a versão volta junto) e downgrade (só de propósito)"
sed -i 's/^VERSAO=.*/VERSAO=1.0.0/' "$VS"    # como se estivesse instalada a 1.0.0
instala; r=$?
confere "atualização 1.0.0 -> $V" "0 atualizacao 1.0.0 $V" "$r $(vcampo INSTALACAO) $(vcampo VERSAO_ANTERIOR) $(vcampo VERSAO)"
confere "atualização avisada na instalação" sim "$(grep -qF "atualização da versão 1.0.0 para a $V" "$TRAB/instalar.log" && echo sim || echo nao)"
/var/backups/acesso-restrito/reverter.sh --ultimo >"$TRAB/reverter.log" 2>&1; r=$?
confere "rollback (reverter --ultimo): a versão volta junto" "0 1.0.0" "$r $(vcampo VERSAO)"
confere "rollback registrado no histórico" sim "$(grep -qF "rollback${TAB}$V -> 1.0.0" "$HV" && echo sim || echo nao)"
c="$(cod $FORA /reset)"; confere "depois do rollback: proteção no ar" 404 "$c"
instala; r=$?
confere "depois do rollback, reinstalar a $V não é bloqueado" "0 atualizacao $V" "$r $(vcampo INSTALACAO) $(vcampo VERSAO)"
sed -i 's/^VERSAO=.*/VERSAO=99.0.0/' "$VS"   # como se estivesse instalada uma versão mais nova
antes="$(hash_nginx)"; instala; r=$?
confere "downgrade sem permissão: recusado" sim "$([ "$r" != 0 ] && grep -q 'MAIS NOVA' "$TRAB/instalar.log" && echo sim || echo nao)"
confere "downgrade recusado: nada mudou" "$antes" "$(hash_nginx)"
export PERMITIR_DOWNGRADE=1; instala; r=$?; unset PERMITIR_DOWNGRADE
confere "downgrade de propósito (PERMITIR_DOWNGRADE=1) instala e registra" "0 downgrade 99.0.0 $V" "$r $(vcampo INSTALACAO) $(vcampo VERSAO_ANTERIOR) $(vcampo VERSAO)"
confere "downgrade no histórico" sim "$(grep -qF "downgrade${TAB}99.0.0 -> $V" "$HV" && echo sim || echo nao)"
c="$(cod $FORA /reset)"; confere "depois do downgrade: proteção no ar" 404 "$c"

secao "2. Proteção do /reset (testar.sh) - de FORA"
# PORTAS_INTERNAS="" no testar.sh porque ele conecta em 127.0.0.1:8080 (loopback, liberado de
# propósito para a proxy alcançar o e-SUS). Aqui conferimos a regra nft fora de "lo" e o serviço.
TESTAR_ORIGEM=$FORA PORTAS_INTERNAS="" TESTAR_LIMITE=1 bash "$TRAB/repo/testes/testar.sh" "$DOM" externo 127.0.0.1; confere "testar.sh externo: todos os casos" 0 $?
fw_nft="$(nft list table inet acesso_restrito 2>/dev/null || true)"
confere "firewall: tabela inet acesso_restrito ativa" sim "$([ -n "$fw_nft" ] && echo sim || echo nao)"
confere "firewall: serviço acesso-restrito-firewall habilitado" enabled "$(systemctl is-enabled acesso-restrito-firewall.service 2>/dev/null || true)"
confere "firewall: aceita loopback antes de bloquear 8080 fora de lo" sim "$(awk '
  /iif "lo" accept/ { lo = NR }
  /tcp dport (\{ )?8080( \})? .*drop/ { dr = NR }
  END { print (lo && dr && lo < dr) ? "sim" : "nao" }
' <<<"$fw_nft")"
limpa_netns_fw() {
  [ -n "${pid_fw_sim:-}" ] && kill "$pid_fw_sim" 2>/dev/null && wait "$pid_fw_sim" 2>/dev/null || true
  pid_fw_sim=""
  ip netns del ar-ci-ns 2>/dev/null || true
  ip link del veth-ar-h 2>/dev/null || true
}
pid_fw_sim=""
limpa_netns_fw
trap limpa_netns_fw EXIT INT TERM
if command -v ip >/dev/null && ip netns add ar-ci-ns 2>/dev/null; then
  if ip link add veth-ar-h type veth peer name veth-ar-n 2>/dev/null &&
     ip link set veth-ar-n netns ar-ci-ns 2>/dev/null &&
     ip addr add 192.0.2.1/30 dev veth-ar-h 2>/dev/null &&
     ip link set veth-ar-h up 2>/dev/null &&
     ip netns exec ar-ci-ns ip link set lo up 2>/dev/null &&
     ip netns exec ar-ci-ns ip addr add 192.0.2.2/30 dev veth-ar-n 2>/dev/null &&
     ip netns exec ar-ci-ns ip link set veth-ar-n up 2>/dev/null; then
    nohup python3 "$RAIZ/testes/ci/esus_simulado.py" 8080 192.0.2.1 >/dev/null 2>&1 &
    pid_fw_sim=$!
    c_host_veth=""
    for _ in $(seq 20); do
      c_host_veth="$(curl -s --noproxy '*' -m 1 -o /dev/null -w '%{http_code}' http://192.0.2.1:8080/ 2>/dev/null || true)"
      [ "$c_host_veth" = 200 ] && break
      sleep 0.25
    done
    confere "firewall: ouvinte temporário ativo na veth (host)" 200 "$c_host_veth"
    if command -v ping >/dev/null; then
      for _ in $(seq 10); do
        ip netns exec ar-ci-ns ping -c 1 -W 1 192.0.2.1 >/dev/null 2>&1 && break
        sleep 0.2
      done
    fi
    c_fora_veth="$(ip netns exec ar-ci-ns curl -s --noproxy '*' -m 3 -o /dev/null -w '%{http_code}' http://192.0.2.1:8080/ 2>/dev/null || true)"
    [ -n "$c_fora_veth" ] || c_fora_veth=000
    c_lo="$(curl -s --noproxy '*' -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ 2>/dev/null || true)"
    confere "firewall: porta 8080 bloqueada fora de lo (netns/veth)" 000 "$c_fora_veth"
    confere "firewall: 127.0.0.1:8080 segue respondendo (lo)" 200 "$c_lo"
  else
    echo "  [AVISO ] veth indisponível neste ambiente; teste real por netns pulado"
  fi
  limpa_netns_fw
else
  echo "  [AVISO ] ip netns indisponível neste ambiente (sem CAP_NET_ADMIN); validado via nft/systemd"
fi
trap - EXIT INT TERM

secao "3. Rede interna - de DENTRO"
PORTAS_INTERNAS="" bash "$TRAB/repo/testes/testar.sh" "$DOM" interno 127.0.0.1; confere "testar.sh interno: todos os casos" 0 $?
c="$(cod 127.0.0.1 /reset)"; confere "de dentro, /reset chega ao e-SUS" "200 sim" "$c $(grep -q 'TELA DE RESET' "$TRAB/corpo" && echo sim || echo nao)"

secao "4. Respostas genéricas (nada revela o sistema nem o nginx)"
c="$(cod $FORA /erro500)"; confere "erro 500 do sistema vira página genérica" "500 sim" "$c $(generica)"
confere "stack trace do sistema não vaza" nao "$(grep -q 'stack trace' "$TRAB/corpo" && echo sim || echo nao)"
# redirecionamento do próprio sistema: código e destino intactos (o login do e-SUS depende disso)
c="$(cod $FORA /redireciona -D "$TRAB/cab")"; confere "redirecionamento do sistema preservado" "302 sim" "$c $(grep -qi '^location:' "$TRAB/cab" && echo sim || echo nao)"
head -c 11000000 /dev/zero | tr '\0' a > "$TRAB/grande.json"   # acima do limite de 10 MB do GraphQL
c="$(cod $FORA /api/graphql -X POST -H 'Content-Type: application/json' --data-binary @"$TRAB/grande.json")"
confere "corpo grande demais (413) = página genérica" "413 sim" "$c $(generica)"
# upload legítimo: anexo de exame do PEC (até 5 MB) passa (vai a arquivo temporário do nginx); acima de ESUS_LIMITE_ENVIO (50m) não
head -c 4900000 /dev/urandom > "$TRAB/exame.pdf"
c="$(cod $FORA /api/atendimento/anexarArquivo -F "file=@$TRAB/exame.pdf;type=application/pdf")"
confere "anexo de exame de 4,9 MB, de fora, chega ao sistema" "200 sim" "$c $(grep -q 'POST recebido' "$TRAB/corpo" && echo sim || echo nao)"
head -c 60000000 /dev/zero > "$TRAB/importacao.zip"
c="$(cod $FORA /api/transmissao/importarFichas -F "file=@$TRAB/importacao.zip")"; confere "envio acima de ESUS_LIMITE_ENVIO (50m) = 413" 413 "$c"
rm -f "$TRAB/exame.pdf" "$TRAB/importacao.zip"
simulador desliga; c="$(cod $FORA /)"; confere "sistema fora do ar (502) = página genérica" "502 sim" "$c $(generica)"; simulador liga

secao "5. Só pelo domínio (acesso pelo IP não chega ao sistema)"
c="$(curl -sk -m 8 -o /dev/null -w '%{http_code}' --interface $FORA https://127.0.0.1/ 2>/dev/null || true)"; confere "HTTPS pelo IP: TLS recusado" 000 "$c"
c="$(curl -s -m 8 -o /dev/null -w '%{http_code}' --interface $FORA http://127.0.0.1/ 2>/dev/null || true)"; confere "HTTP pelo IP: conexão fechada sem resposta" 000 "$c"

secao "6. Bloqueio de IP (sem zonas)"
acesso-restrito bloquear $FORA "teste automatico" >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "IP bloqueado não acessa nem a página inicial" "404 sim" "$c $(generica)"
c="$(curl -s -m 8 -o /dev/null -w '%{http_code}' --interface $FORA --resolve "$DOM:80:127.0.0.1" "http://$DOM/" 2>/dev/null || true)"; confere "IP bloqueado na porta 80: sem resposta" 000 "$c"
acesso-restrito remover $FORA >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "desbloqueado volta a acessar" 200 "$c"

secao "7. Zonas de segurança"
env_set ESUS_ZONAS TODAS; instala; confere "reinstalar com zonas" 0 $?
c="$(cod $FORA /)"; confere "fora de zona: e-SUS inteiro bloqueado" "404 sim" "$c $(generica)"
c="$(cod 127.0.0.1 /)"; confere "rede interna continua acessando" 200 "$c"
acesso-restrito liberar $FORA UBS_CI "zona de teste" >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "na zona: acessa o e-SUS" 200 "$c"
c="$(cod $FORA /reset)"; confere "na zona: /reset continua bloqueado (só rede interna)" 404 "$c"
# proteção contra autobloqueio: IP de zona pede confirmação; sem ela, nada muda
s="$(acesso-restrito bloquear $FORA "sem confirmar" </dev/null 2>&1)"; r=$?
confere "bloquear IP de zona sem --confirmar: recusado e explica" "1 sim" "$r $(grep -q 'a zona UBS_CI' <<<"$s" && echo sim || echo nao)"
c="$(cod $FORA /)"; confere "bloqueio não confirmado: a zona segue acessando" 200 "$c"
s="$(acesso-restrito bloquear 127.0.0.0/30 "faixa" </dev/null 2>&1)"; r=$?
confere "faixa que inclui o próprio servidor (127.0.0.1): recusada" 1 "$r"
srv="$(ip -o -4 addr show scope global 2>/dev/null | awk '{print $4}' | head -1)"; srv="${srv%/*}"
if [ -n "$srv" ]; then
  s="$(acesso-restrito bloquear "$srv" "teste" --confirmar </dev/null 2>&1)"; r=$?
  confere "IP do próprio servidor: recusado mesmo com --confirmar" "1 sim" "$r $(grep -q 'próprio servidor' <<<"$s" && echo sim || echo nao)"
  s="$(acesso-restrito bloquear "${srv%.*}.0/24" "teste" --confirmar </dev/null 2>&1)"; r=$?
  confere "faixa que contém o servidor: recusada" 1 "$r"
fi
acesso-restrito bloquear $FORA "bloqueio vence a zona" --confirmar >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "bloqueado vence a zona (com --confirmar)" 404 "$c"
confere "motivo registra que foi confirmado apesar da zona" sim "$(grep -q 'confirmado apesar de: .*zona UBS_CI' /etc/nginx/acesso-restrito/listas/bloqueados.conf && echo sim || echo nao)"
acesso-restrito remover $FORA >/dev/null 2>&1; sleep 2

secao "8. Agentes das UBS (ouvinte)"
# limite baixo de propósito: o limite de taxa do nginx (30/min) deixa passar poucos pedidos do robô
env_set OUVINTE 1; env_set AUTOBLOQUEIO_LIMITE 8; instala; confere "reinstalar com o ouvinte" 0 $?
# $FORA manda sinais errados DE PROPÓSITO (e fica sem zona quando a unidade é revogada):
# na lista de falsos positivos, o bloqueio automático não o pega
printf '%s   # CI: origem dos testes de sinal errado\n' "$FORA" >> /etc/nginx/acesso-restrito/listas/autobloqueio-ignorar.conf
confere "serviço do ouvinte ativo" active "$(systemctl is-active acesso-restrito-ouvinte 2>/dev/null)"
tok="$(acesso-restrito agente novo UBS_CI 2>&1 | grep -oE '\b[0-9a-f]{64}\b' | head -1)"
confere "token criado (64 hex)" 64 "${#tok}"
c="$(cod $FORA /)"; confere "antes do sinal: unidade bloqueada" 404 "$c"
for caso in assinatura-errada corpo-adulterado horario-velho token-errado ip-diferente; do
  confere "sinal com $caso é recusado" 404 "$(python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM" UBS_CI "$tok" "$caso" $FORA)"
done
r="$(python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM" UBS_CI "$tok" valido $FORA)"; confere "sinal válido é aceito" 200 "$r"; sleep 3
[ "$r" = 200 ] || anota error "ouvinte: logs" "$(tail -5 /etc/nginx/acesso-restrito/listas/agentes.log 2>&1)
$(journalctl -u acesso-restrito-ouvinte -n 15 --no-pager 2>&1)
$(tail -5 /var/log/nginx/acesso-restrito-error.log 2>&1)
$(grep -n '__ar' /etc/nginx/acesso-restrito/sistemas/esus.conf 2>&1 | head -5)"
c="$(cod $FORA /)"; confere "depois do sinal: unidade acessa o e-SUS" 200 "$c"
confere "replay do mesmo sinal é recusado" 404 "$(python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM" UBS_CI "$tok" replay $FORA)"
sleep 1; confere "horário repetido (nonce novo) é recusado" 404 "$(python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM" UBS_CI "$tok" horario-repetido $FORA)"
L=/etc/nginx/acesso-restrito/listas
confere "log registra a unidade nova" sim "$(grep -q 'NOVO.*UBS_CI' $L/agentes.log && echo sim || echo nao)"
sinal() { python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM" "$1" "$2" "$3" $FORA; }   # unidade token caso
# Botão "Testar" do agente (/__ar/teste): confere o token SEM alterar nada no servidor
confere "/__ar/ip anuncia o recurso de teste (sem número de versão)" sim "$(curl -sk -m 10 -D - -o /dev/null --interface $FORA --resolve "$DOM:443:127.0.0.1" "https://$DOM/__ar/ip" | grep -qi '^x-ar-recursos: *teste' && echo sim || echo nao)"
estado_listas() { cat $L/agentes-estado.json $L/agentes-maquinas.json $L/zonas-dinamicas.conf 2>/dev/null | sha256sum; }
# o teste sai de outro IP (127.0.0.4): o limite de taxa do nginx (30/min por IP) não pode
# atrapalhar os sinais da unidade, que saem de $FORA
sinal_t() { python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM" "$1" "$2" "$3" 127.0.0.4; }
antes="$(estado_listas)"; pid_ng="$(cat /run/nginx.pid 2>/dev/null)"; filhos_ng="$(pgrep -P "$pid_ng" 2>/dev/null | sort | paste -sd,)"
sleep 1; confere "teste com token certo: aceito, máquina já vinculada" "200 este" "$(sinal_t UBS_CI "$tok" teste)"
sleep 1; confere "teste de outra máquina: aceito e avisa o vínculo" "200 outro" "$(sinal_t UBS_CI "$tok" teste-outra-maquina)"
for caso in teste-token-errado teste-com-sinal; do
  sleep 1; confere "teste com $caso é recusado" "404 -" "$(sinal_t UBS_CI "$tok" "$caso")"
done
confere "teste com unidade inexistente é recusado" "404 -" "$(sinal_t UBS_NAO_EXISTE "$tok" teste)"
confere "teste não alterou estado, vínculo nem lista dinâmica" "$antes" "$(estado_listas)"
confere "teste não recarregou o nginx" "$filhos_ng" "$(pgrep -P "$pid_ng" 2>/dev/null | sort | paste -sd,)"
confere "teste não gerou alerta de outra máquina" nao "$(grep -q 'ALERTA.*UBS_CI' $L/agentes.log && echo sim || echo nao)"
sleep 5; confere "sinal com a versão do agente é aceito" 200 "$(sinal UBS_CI "$tok" valido-versao)"
confere "estado guarda a versão do agente" 1.2.0 "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["UBS_CI"].get("versao",""))' $L/agentes-estado.json 2>/dev/null)"
confere "agentes: UBS_CI conectado, com a versão do agente" sim "$(acesso-restrito agentes 2>&1 | grep -qE '^ +UBS_CI +Conectado .* 1\.2\.0 ' && echo sim || echo nao)"
# eventos da rota dos agentes (agentes-eventos.jsonl)
E=$L/agentes-eventos.jsonl
for cat in AUTENTICADO TESTE FALHA DESCONHECIDO REPETIDO FORA_DA_JANELA IP_DIVERGENTE; do
  confere "evento $cat registrado" sim "$(grep -q "\"cat\":\"$cat\"" $E 2>/dev/null && echo sim || echo nao)"
done
confere "eventos: todas as linhas são JSON válido" sim "$(python3 -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1])]' $E 2>/dev/null && echo sim || echo nao)"
confere "eventos sem leitura para outros usuários" 0 "$(stat -c %a $E | cut -c3)"
# robô: 200 pedidos iguais viram poucas linhas (contador), o arquivo não cresce por pedido
n0="$(wc -l < $E)"
for _ in $(seq 200); do curl -sk -m 5 -o /dev/null --interface 127.0.0.5 --resolve "$DOM:443:127.0.0.1" -X POST -H 'X-AR-Unidade: ROBO_X' -H 'X-AR-Ts: 1' -H "X-AR-Assinatura: $(printf '0%.0s' $(seq 64))" -d '{}' "https://$DOM/__ar/sinal"; done
confere "robô (200 pedidos): no máximo 2 linhas de DESCONHECIDO" sim "$([ "$(tail -n +$((n0 + 1)) $E | grep -c '"cat":"DESCONHECIDO".*ROBO_X')" -le 2 ] && echo sim || echo nao)"
# bloqueio automático: o robô passou do limite e foi bloqueado com validade
BL=$L/bloqueados.conf
for _ in $(seq 20); do grep -q '^127\.0\.0\.5 .*automático' $BL 2>/dev/null && break; sleep 1; done
confere "robô bloqueado automaticamente" sim "$(grep -q '^127\.0\.0\.5 .*automático: robô na rota dos agentes.*exp=' $BL && echo sim || echo nao)"
for _ in $(seq 20); do grep -q '"cat":"BLOQUEADO_AUTO","ip":"127.0.0.5"' $E 2>/dev/null && break; sleep 1; done   # o ouvinte registra depois da ferramenta
confere "evento BLOQUEADO_AUTO registrado" sim "$(grep -q '"cat":"BLOQUEADO_AUTO","ip":"127.0.0.5"' $E && echo sim || echo nao)"
sleep 2; c="$(curl -sk -m 5 -o /dev/null -w '%{http_code}' --interface 127.0.0.5 --resolve "$DOM:443:127.0.0.1" "https://$DOM/__ar/ip")"
confere "robô bloqueado não chega mais à rota dos agentes" 404 "$c"
s="$(acesso-restrito bloqueios 2>&1)"
confere "bloqueios: lista o automático com validade e como reverter" sim "$(grep -qE '^ +127\.0\.0\.5 .* automático +até ' <<<"$s" && grep -q 'falso-positivo' <<<"$s" && echo sim || echo nao)"
s="$(acesso-restrito listar 2>&1)"   # numa variável: com pipefail, o grep -q fecharia a saída cedo
confere "listar também mostra o bloqueio automático" sim "$(grep -qE '^ +127\.0\.0\.5 .* automático' <<<"$s" && echo sim || echo nao)"
# o automático NUNCA confirma: IP de zona/agente fica de fora, mesmo com --confirmar
acesso-restrito liberar 127.0.0.7 UBS_AUTO "zona de teste" >/dev/null 2>&1
s="$(acesso-restrito bloquear 127.0.0.7 "robô?" --automatico --confirmar </dev/null 2>&1)"; r=$?
confere "automático não bloqueia IP de zona (nem com --confirmar)" "2 sim nao" "$r $(grep -q 'zona UBS_AUTO' <<<"$s" && echo sim || echo nao) $(grep -q '^127\.0\.0\.7 ' $BL && echo sim || echo nao)"
acesso-restrito remover 127.0.0.7 >/dev/null 2>&1
# falso positivo: desbloqueia e o automático não pega mais esse IP
acesso-restrito desbloquear 127.0.0.5 --falso-positivo >/dev/null 2>&1; r=$?; sleep 2
confere "desbloquear --falso-positivo" "0 nao" "$r $(grep -q '^127\.0\.0\.5 ' $BL && echo sim || echo nao)"
c="$(curl -sk -m 5 -o /dev/null -w '%{http_code}' --interface 127.0.0.5 --resolve "$DOM:443:127.0.0.1" "https://$DOM/__ar/ip")"
confere "desbloqueado volta a chegar à rota dos agentes" 200 "$c"
s="$(acesso-restrito bloquear 127.0.0.5 "robô" --automatico </dev/null 2>&1)"; r=$?
confere "falso positivo: o automático não bloqueia de novo" "2 sim" "$r $(grep -q 'falsos positivos' <<<"$s" && echo sim || echo nao)"
confere "falso positivo: o manual ainda pode bloquear" 0 "$(acesso-restrito bloquear 127.0.0.5 "manual" </dev/null >/dev/null 2>&1; echo $?)"
acesso-restrito remover 127.0.0.5 >/dev/null 2>&1
acesso-restrito falso-positivo remover 127.0.0.5 >/dev/null 2>&1
confere "falso-positivo remover: o automático volta a valer" 0 "$(acesso-restrito bloquear 127.0.0.5 "robô" --automatico --expira 1s </dev/null >/dev/null 2>&1; echo $?)"
# validade: vencido sai com "expirar" (o ouvinte chama a cada minuto)
sleep 2; acesso-restrito expirar >/dev/null 2>&1
confere "bloqueio com validade vencida sai sozinho" nao "$(grep -q '^127\.0\.0\.5 ' $BL && echo sim || echo nao)"
confere "expiração registrada em alteracoes.log" sim "$(grep -qP '\tautomático\texpirou\t' $L/alteracoes.log && echo sim || echo nao)"
confere "duração inválida em --expira é recusada" 1 "$(acesso-restrito bloquear 127.0.0.9 x --expira 3semanas </dev/null >/dev/null 2>&1; echo $?)"
# texto malicioso na unidade não quebra o JSON
curl -sk -m 5 -o /dev/null --interface 127.0.0.6 --resolve "$DOM:443:127.0.0.1" -X POST -H 'X-AR-Unidade: A"}{"x ' -d '{}' "https://$DOM/__ar/sinal"
confere "eventos continuam JSON válido depois de texto malicioso" sim "$(python3 -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1])]' $E 2>/dev/null && echo sim || echo nao)"
sleep 1; confere "token copiado para outra máquina é recusado" 404 "$(sinal UBS_CI "$tok" outra-maquina)"
confere "token copiado: alerta no log" sim "$(grep -q 'ALERTA.*UBS_CI' $L/agentes.log && echo sim || echo nao)"
confere "agentes: token copiado aparece como Problema" sim "$(acesso-restrito agentes 2>&1 | grep -qE '^ +UBS_CI +Problema ' && echo sim || echo nao)"
acesso-restrito agente desvincular UBS_CI >/dev/null 2>&1
sleep 1; confere "depois de desvincular: máquina nova aceita" 200 "$(sinal UBS_CI "$tok" outra-maquina)"
confere "tokens dos agentes só para o root (600)" 600 "$(stat -c %a $L/agentes.conf)"
confere "estado dos agentes sem leitura para outros usuários" 0 "$(stat -c %a $L/agentes-estado.json | cut -c3)"
acesso-restrito agente revogar UBS_CI >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "revogado: o IP sai na hora" 404 "$c"
sleep 1; confere "token revogado: sinal novo é recusado" 404 "$(sinal UBS_CI "$tok" valido)"
c="$(cod $FORA /)"; confere "token revogado: o IP não volta" 404 "$c"
confere "tokens continuam 600 depois de revogar" 600 "$(stat -c %a $L/agentes.conf)"
# corrida: revogar ENQUANTO a unidade manda sinais; o IP não pode voltar e os arquivos ficam íntegros
tok3="$(acesso-restrito agente novo UBS_CORRIDA 2>&1 | grep -oE '\b[0-9a-f]{64}\b' | head -1)"
( for _ in $(seq 10); do sinal UBS_CORRIDA "$tok3" valido >/dev/null 2>&1; sleep 1.1; done ) & pid_corrida=$!
sleep 4; acesso-restrito agente revogar UBS_CORRIDA >/dev/null 2>&1; wait "$pid_corrida"; sleep 2
c="$(cod $FORA /)"; confere "corrida: revogado durante os sinais, o IP não volta" 404 "$c"
confere "corrida: unidade fora da lista dinâmica" nao "$(grep -q UBS_CORRIDA $L/zonas-dinamicas.conf && echo sim || echo nao)"
confere "corrida: token fora da lista de agentes" nao "$(grep -qE '^\s*UBS_CORRIDA\s' $L/agentes.conf && echo sim || echo nao)"
for j in agentes-estado.json agentes-maquinas.json; do
  confere "corrida: $j íntegro" sim "$( [ ! -e $L/$j ] || python3 -c 'import json,sys; json.load(open(sys.argv[1]))' $L/$j 2>/dev/null && echo sim || echo nao)"
done
# agente REAL (agente-ubs.sh), saindo de 127.0.0.2 (INTERFACE no agente.conf)
tok="$(acesso-restrito agente novo UBS_REAL 2>&1 | grep -oE '\b[0-9a-f]{64}\b' | head -1)"
mkdir -p "$TRAB/agente/curl" "$TRAB/agente/dados"
# um .curlrc "malicioso" no HOME: o agente tem que ignorá-lo (curl -q)
printf 'url = "http://127.0.0.1:9/"\nproxy = "http://127.0.0.1:9"\n' > "$TRAB/agente/curl/.curlrc"
printf 'SERVIDOR=https://%s\nUNIDADE=UBS_REAL\nTOKEN=%s\nINTERVALO=300\nINSEGURO=1\nINTERFACE=%s\n' "$DOM" "$tok" "$FORA" > "$TRAB/agente/agente.conf"
CURL_HOME="$TRAB/agente/curl" AGENTE_CONF="$TRAB/agente/agente.conf" AGENTE_DADOS="$TRAB/agente/dados" AGENTE_LOG="$TRAB/agente/agente.log" \
  bash "$TRAB/agente-pacote/agente-ubs.sh" --agora >"$TRAB/agente.out" 2>&1; r=$?; confere "agente real (agente-ubs.sh --agora)" 0 $r; sleep 3
[ "$r" = 0 ] || anota error "agente real: saída" "$(cat "$TRAB/agente.out" "$TRAB/agente/agente.log" 2>&1 | tail -15)"
c="$(cod $FORA /)"; confere "agente real liberou a unidade" 200 "$c"
testa_agente() { CURL_HOME="$TRAB/agente/curl" AGENTE_CONF="$1" AGENTE_DADOS="$TRAB/agente/dados" AGENTE_LOG="$TRAB/agente/agente.log" bash "$TRAB/agente-pacote/agente-ubs.sh" --testar 2>&1; }
est_ag="$(sha256sum < "$TRAB/agente/dados/estado" 2>/dev/null)"
s="$(testa_agente "$TRAB/agente/agente.conf")"; r=$?
confere "agente --testar: conectado com sucesso" "0 sim" "$r $(grep -q 'CONECTADO COM SUCESSO' <<<"$s" && echo sim || echo nao)"
[ "$r" = 0 ] || anota error "agente --testar" "$s"
confere "agente --testar: reconhece a máquina vinculada" sim "$(grep -q 'esta máquina é a vinculada' <<<"$s" && echo sim || echo nao)"
sed "s/^TOKEN=.*/TOKEN=$(printf 'e%.0s' $(seq 64))/" "$TRAB/agente/agente.conf" > "$TRAB/agente/errado.conf"
s="$(testa_agente "$TRAB/agente/errado.conf")"; r=$?
confere "agente --testar com token errado: falha e diz o motivo" "1 sim" "$r $(grep -q 'recusou o token' <<<"$s" && echo sim || echo nao)"
sed "s#^SERVIDOR=.*#SERVIDOR=https://nao-existe.invalid#" "$TRAB/agente/agente.conf" > "$TRAB/agente/dns.conf"
s="$(testa_agente "$TRAB/agente/dns.conf")"; r=$?
confere "agente --testar com endereço inexistente: falha no DNS" "1 sim" "$r $(grep -q 'endereço não encontrado' <<<"$s" && echo sim || echo nao)"
sed "s#^SERVIDOR=.*#SERVIDOR=https://$DOM:9#" "$TRAB/agente/agente.conf" > "$TRAB/agente/porta.conf"
s="$(testa_agente "$TRAB/agente/porta.conf")"; r=$?
confere "agente --testar com porta fechada: diz que a porta não está aberta" "1 sim" "$r $(grep -q 'porta de .* não está aberta' <<<"$s" && echo sim || echo nao)"
confere "agente --testar não enviou sinal (estado do agente intocado)" "$est_ag" "$(sha256sum < "$TRAB/agente/dados/estado" 2>/dev/null)"
confere "identidade da máquina gravada" sim "$([ -s "$TRAB/agente/dados/maquina" ] && echo sim || echo nao)"
acesso-restrito agente revogar UBS_REAL >/dev/null 2>&1
# instalação do agente pelo pacote da página Releases (como na documentação) e remoção
tok5="$(acesso-restrito agente novo UBS_INST 2>&1 | grep -oE '\b[0-9a-f]{64}\b' | head -1)"
(cd "$TRAB/agente-pacote" && ./instalar-agente.sh "https://$DOM" UBS_INST "$tok5" --inseguro >"$TRAB/inst-agente.log" 2>&1); r=$?
confere "pacote do agente: instalar-agente.sh sem erro" 0 "$r"
[ "$r" = 0 ] || anota error "instalar-agente.sh" "$(tail -15 "$TRAB/inst-agente.log")"
confere "agente instalado: timer ativo" active "$(systemctl is-active nginx-acesso-restrito-agente.timer 2>/dev/null)"
confere "agente instalado: token só para o root (600)" 600 "$(stat -c %a /etc/nginx-acesso-restrito-agente/agente.conf 2>/dev/null)"
confere "agente instalado: atalho de emergência no sudoers válido" sim "$(visudo -cf /etc/sudoers.d/nginx-acesso-restrito-agente >/dev/null 2>&1 && echo sim || echo nao)"
AV=/etc/nginx-acesso-restrito-agente/versao.env
confere "agente: versão gravada (nova)" "$V nova" "$(sed -n 's/^VERSAO=//p' "$AV") $(sed -n 's/^INSTALACAO=//p' "$AV")"
(cd "$TRAB/agente-pacote" && ./instalar-agente.sh "https://$DOM" UBS_INST "$tok5" --inseguro >>"$TRAB/inst-agente.log" 2>&1); r=$?
confere "agente reinstalado: reinstalação" "0 reinstalacao" "$r $(sed -n 's/^INSTALACAO=//p' "$AV")"
sed -i 's/^VERSAO=.*/VERSAO=99.0.0/' "$AV"
(cd "$TRAB/agente-pacote" && ./instalar-agente.sh "https://$DOM" UBS_INST "$tok5" --inseguro >>"$TRAB/inst-agente.log" 2>&1); r=$?
confere "agente: downgrade sem permissão recusado" sim "$([ "$r" != 0 ] && echo sim || echo nao)"
(cd "$TRAB/agente-pacote" && PERMITIR_DOWNGRADE=1 ./instalar-agente.sh "https://$DOM" UBS_INST "$tok5" --inseguro >>"$TRAB/inst-agente.log" 2>&1); r=$?
confere "agente: downgrade de propósito instala e registra" "0 downgrade 99.0.0" "$r $(sed -n 's/^INSTALACAO=//p' "$AV") $(sed -n 's/^VERSAO_ANTERIOR=//p' "$AV")"
(cd "$TRAB/agente-pacote" && ./instalar-agente.sh --remover >/dev/null 2>&1); r=$?
confere "agente removido (--remover)" "0 nao nao" "$r $(systemctl cat nginx-acesso-restrito-agente.timer >/dev/null 2>&1 && echo sim || echo nao) $([ -e /etc/nginx-acesso-restrito-agente ] && echo sim || echo nao)"
acesso-restrito agente revogar UBS_INST >/dev/null 2>&1

secao "9. Firewall restrito (máquina inteira)"
env_set FIREWALL_RESTRITO 1; env_set IPS_GESTAO 10.10.10.10; instala; confere "reinstalar com firewall restrito" 0 $?
R=/etc/nginx/acesso-restrito/redes-confiaveis.sh
confere "tabela nft ar_redes criada" sim "$(nft list table inet ar_redes >/dev/null 2>&1 && echo sim || echo nao)"
confere "IP de gestão é confiável" sim "$($R testar 10.10.10.10 | grep -q 'CONFIÁVEL' && echo sim || echo nao)"
confere "IP qualquer não é confiável" sim "$($R testar 8.8.8.8 | grep -q 'NÃO é confiável' && echo sim || echo nao)"
# (saída lida antes do grep: a recusa sai com código 1 e o pipefail derrubaria o "| grep")
# trava anti-bloqueio: aplicar à mão com uma sessão SSH aberta de um IP fora das redes confiáveis
# é recusado, inclusive pelo sudo (que apaga o SSH_CLIENT): a sessão é achada pelo "ss"
RE=/etc/nginx/acesso-restrito/redes-confiaveis.env; cp "$RE" "$TRAB/rc.env"; sed -i 's/^IPS_GESTAO=.*/IPS_GESTAO=/' "$RE"
confere "aplicar sem IPS_GESTAO é recusado" sim "$(grep -q 'defina IPS_GESTAO' <<<"$($R aplicar 2>&1)" && echo sim || echo nao)"
cp "$TRAB/rc.env" "$RE"
confere "sessão SSH (SSH_CLIENT) de fora: aplicar recusado" sim "$(grep -q '203.0.113.77' <<<"$(SSH_CLIENT='203.0.113.77 50000 22' $R aplicar 2>&1)" && echo sim || echo nao)"
ip addr add 198.51.100.77/32 dev lo 2>/dev/null; ip addr add 198.51.100.78/32 dev lo 2>/dev/null
python3 - <<'PY' &
import socket, time
s = None
try:   # sshd de verdade na 22? usa ele; senão, um ouvinte simples faz o papel
    t = socket.create_connection(('198.51.100.77', 22), timeout=2, source_address=('198.51.100.78', 0)); t.close()
except OSError:
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('198.51.100.77', 22)); s.listen(1)
c = socket.create_connection(('198.51.100.77', 22), timeout=5, source_address=('198.51.100.78', 0))
time.sleep(25)
PY
pid_ssh=$!
sleep 2
confere "sessão SSH achada pelo ss (sem SSH_CLIENT): aplicar recusado" sim "$(grep -q '198.51.100.78' <<<"$(env -u SSH_CLIENT $R aplicar 2>&1)" && echo sim || echo nao)"
kill "$pid_ssh" 2>/dev/null; wait "$pid_ssh" 2>/dev/null
ip addr del 198.51.100.77/32 dev lo 2>/dev/null; ip addr del 198.51.100.78/32 dev lo 2>/dev/null

secao "9b. Proxy fechada no firewall (FIREWALL_PROXY_RESTRITA=1)"
env_set OUVINTE 1; env_set ESUS_ZONAS TODAS; env_set FIREWALL_PROXY_RESTRITA 1; env_set PORTA_AGENTES 8443
instala; r=$?; confere "reinstalar com a proxy fechada no firewall" 0 $r
[ "$r" = 0 ] || anota error "proxy fechada: instalar.sh" "$(tail -25 "$TRAB/instalar.log")"
regra="$(nft list table inet ar_redes 2>&1)"
confere "80/443 só para confiáveis e unidades com agente" sim "$(grep -qE 'ip saddr @unidades4 tcp dport \{ 80, 443 \} accept' <<<"$regra" && echo sim || echo nao)"
confere "443 não fica aberta a qualquer rede" nao "$(grep -E '^\s*tcp dport' <<<"$regra" | grep -qE '\b443\b' && echo sim || echo nao)"
confere "porta dos agentes aberta a qualquer rede" sim "$(grep -qE '^\s*tcp dport (\{ )?8443' <<<"$regra" && echo sim || echo nao)"
[ "$(grep -c '' <<<"$regra")" -gt 3 ] || anota error "proxy fechada: regra nft" "$regra"
a8443() { curl -sk -m 10 -o "$TRAB/corpo" -w '%{http_code}' --interface "$FORA" --resolve "$DOM:8443:127.0.0.1" "$@" 2>/dev/null || true; }
confere "porta dos agentes: e-SUS NÃO é servido (conexão fechada)" 000 "$(a8443 "https://$DOM:8443/")"
confere "porta dos agentes: pelo IP o TLS é recusado" 000 "$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/ 2>/dev/null || true)"
confere "porta dos agentes: /__ar/ip responde o IP de origem" "200 $FORA" "$(a8443 "https://$DOM:8443/__ar/ip") $(tr -d '\r\n' < "$TRAB/corpo")"
saida="$(acesso-restrito agente novo UBS_FW 2>&1)"; tok2="$(grep -oE '\b[0-9a-f]{64}\b' <<<"$saida" | head -1)"
confere "agente novo já mostra o endereço com a porta" sim "$(grep -qF "https://$DOM:8443" <<<"$saida" && echo sim || echo nao)"
confere "sinal válido pela porta dos agentes" 200 "$(python3 "$RAIZ/testes/ci/sinal_agente.py" "https://$DOM:8443" UBS_FW "$tok2" valido $FORA)"; sleep 3
confere "depois do sinal: unidade acessa o e-SUS (443)" 200 "$(cod $FORA /)"
# o IP de teste é de loopback (fica fora do firewall de propósito): simula a lista que o ouvinte grava
D=/etc/nginx/acesso-restrito/listas/zonas-dinamicas.conf; cp "$D" "$TRAB/din.bak"
printf '198.51.100.9                             UBS_FW;   # agente: teste\n' >> "$D"; $R aplicar --automatico
confere "IP da unidade entra no firewall (só proxy)" sim "$(nft list set inet ar_redes unidades4 2>/dev/null | grep -q '198.51.100.9' && echo sim || echo nao)"
confere "testar: unidade com agente chega só à proxy" sim "$($R testar 198.51.100.9 | grep -q 'UNIDADE COM AGENTE' && echo sim || echo nao)"
confere "testar: IP qualquer não chega à proxy" sim "$($R testar 8.8.8.8 | grep -q 'não chega à proxy' && echo sim || echo nao)"
cp "$TRAB/din.bak" "$D"; $R aplicar --automatico
confere "unidade sai do firewall quando sai da lista" nao "$(nft list set inet ar_redes unidades4 2>/dev/null | grep -q '198.51.100.9' && echo sim || echo nao)"
acesso-restrito agente revogar UBS_FW >/dev/null 2>&1
# porta nova JÁ OCUPADA: o nginx -t passa, mas o nginx no ar não consegue abrir a porta e
# seguiria com a configuração antiga; a instalação tem que perceber, recusar e desfazer
python3 -c 'import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", 9443)); s.listen(1); time.sleep(120)' & pid_porta=$!
sleep 1; antes="$(hash_nginx)"
env_set PORTA_AGENTES 9443; instala; r=$?
confere "porta dos agentes já ocupada: a verificação prévia recusa" sim "$([ "$r" != 0 ] && grep -q 'porta 9443 (porta dos agentes) ocupada por: python3' "$TRAB/instalar.log" && echo sim || echo nao)"
confere "verificação prévia recusou: nada mudou" "$antes" "$(hash_nginx)"
# 2ª linha de defesa (se a porta for ocupada entre a verificação e a instalação):
# a instalação confere se o nginx aplicou a configuração e desfaz tudo
export REQUISITOS_OK=1; instala; r=$?; unset REQUISITOS_OK
confere "sem a verificação prévia, a conferência do reload recusa" sim "$([ "$r" != 0 ] && grep -q 'não aplicou a configuração nova' "$TRAB/instalar.log" && echo sim || echo nao)"
confere "porta ocupada: /etc/nginx volta ao que era" "$antes" "$(hash_nginx)"
confere "porta ocupada: a porta antiga (8443) segue no ar" 200 "$(a8443 "https://$DOM:8443/__ar/ip")"
kill "$pid_porta" 2>/dev/null; wait "$pid_porta" 2>/dev/null
# trocar a porta dos agentes (ex.: 8443 ocupada): nginx, firewall e "agente novo" acompanham
env_set PORTA_AGENTES 9443; instala; confere "porta dos agentes trocada para 9443: reinstalar" 0 $?
regra="$(nft list table inet ar_redes 2>&1)"
confere "firewall abre a 9443 e não mais a 8443" "sim nao" "$(grep -qE '^\s*tcp dport (\{ )?9443' <<<"$regra" && echo sim || echo nao) $(grep -qE '^\s*tcp dport (\{ )?8443' <<<"$regra" && echo sim || echo nao)"
confere "porta nova: /__ar/ip responde" 200 "$(curl -sk -m 10 -o /dev/null -w '%{http_code}' --interface $FORA --resolve "$DOM:9443:127.0.0.1" "https://$DOM:9443/__ar/ip" 2>/dev/null || true)"
confere "porta antiga (8443) não responde mais" 000 "$(a8443 "https://$DOM:8443/__ar/ip")"
saida="$(acesso-restrito agente novo UBS_FW2 2>&1)"
confere "agente novo mostra o endereço com a porta nova" sim "$(grep -qF "https://$DOM:9443" <<<"$saida" && echo sim || echo nao)"
acesso-restrito agente revogar UBS_FW2 >/dev/null 2>&1
env_set PORTA_AGENTES 8443
env_set FIREWALL_PROXY_RESTRITA 0

$R abrir >/dev/null 2>&1; confere "emergência (abrir) remove a restrição" nao "$(nft list table inet ar_redes >/dev/null 2>&1 && echo sim || echo nao)"
env_set FIREWALL_RESTRITO 0; env_set OUVINTE 0; env_set ESUS_ZONAS ""; instala; confere "volta à configuração padrão" 0 $?

secao "9c. Clientes isolados (vários municípios) e porta externa por sistema"
LC=/etc/nginx/acesso-restrito/listas
recarrega() { systemctl reload nginx 2>/dev/null || nginx -s reload; sleep 2; }
env_set CLIENTES MUNA; env_set MUNA_NOME "Município A"; env_set MUNA_IPS_LIBERADOS 127.0.0.9
env_set ESUS_CLIENTE MUNA; env_set ESUS_ZONAS TODAS; instala; confere "reinstalar com um cliente" 0 $?
confere "nginx -t com cliente" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
c="$(cod 127.0.0.9 /reset)"; confere "rede interna do cliente: /reset liberado" 200 "$c"
c="$(cod 127.0.0.1 /reset)"; confere "rede interna geral continua valendo no cliente" 200 "$c"
c="$(cod 127.0.0.10 /)"; confere "fora do cliente: sistema bloqueado" 404 "$c"
printf '127.0.0.10             UBS_SEMCLI;   # CI\n' >> "$LC/zonas.conf"; recarrega
c="$(cod 127.0.0.10 /)"; confere "zona SEM cliente não entra no sistema do cliente" 404 "$c"
sed -i '/^127\.0\.0\.10 /d' "$LC/zonas.conf"; printf '127.0.0.10             MUNA__UBS_A;   # CI\n' >> "$LC/zonas.conf"; recarrega
c="$(cod 127.0.0.10 /)"; confere "zona do cliente (MUNA__UBS_A) entra" 200 "$c"
c="$(cod 127.0.0.10 /reset)"; confere "zona do cliente: /reset continua só da rede interna" 404 "$c"
s="$(acesso-restrito bloquear 127.0.0.9 "teste" </dev/null 2>&1)"; r=$?
confere "bloquear a rede interna de um cliente pede confirmação" "1 sim nao" "$r $(grep -q 'rede interna do cliente MUNA' <<<"$s" && echo sim || echo nao) $(grep -q '^127\.0\.0\.9 ' "$LC/bloqueados.conf" && echo sim || echo nao)"
confere "lista de bloqueio do cliente criada pelo instalador" sim "$([ -f "$LC/bloqueados-MUNA.conf" ] && echo sim || echo nao)"
printf '127.0.0.10             1;   # CI\n' >> "$LC/bloqueados-MUNA.conf"; recarrega
c="$(cod 127.0.0.10 /)"; confere "lista de bloqueio do cliente vale" 404 "$c"
sed -i '/^127\.0\.0\.10 /d' "$LC/bloqueados-MUNA.conf"; printf '127.0.0.10             1;   # CI\n' >> "$LC/bloqueados.conf"; recarrega
c="$(cod 127.0.0.10 /)"; confere "lista GERAL vale também no cliente" 404 "$c"
sed -i '/^127\.0\.0\.10 /d' "$LC/bloqueados.conf" "$LC/zonas.conf"; recarrega
# a ferramenta com --cliente
acesso-restrito liberar 127.0.0.11 UBS_B "zona do cliente" --cliente MUNA >/dev/null 2>&1; confere "liberar --cliente" 0 $?
confere "zona gravada como MUNA__UBS_B" sim "$(grep -qE '^127\.0\.0\.11 +MUNA__UBS_B;' "$LC/zonas.conf" && echo sim || echo nao)"
c="$(cod 127.0.0.11 /)"; confere "unidade liberada pela ferramenta entra" 200 "$c"
s="$(acesso-restrito bloquear 127.0.0.11 "robô" --cliente MUNA </dev/null 2>&1)"; r=$?
confere "bloquear --cliente IP de zona pede confirmação" "1 sim" "$r $(grep -q 'MUNA__UBS_B' <<<"$s" && echo sim || echo nao)"
acesso-restrito bloquear 127.0.0.11 "robô" --cliente MUNA --confirmar >/dev/null 2>&1; confere "bloquear --cliente --confirmar" 0 $?
confere "foi para a lista do cliente (e não para a geral)" "sim nao" "$(grep -q '^127\.0\.0\.11 ' "$LC/bloqueados-MUNA.conf" && echo sim || echo nao) $(grep -q '^127\.0\.0\.11 ' "$LC/bloqueados.conf" && echo sim || echo nao)"
c="$(cod 127.0.0.11 /)"; confere "bloqueado no cliente" 404 "$c"
s="$(acesso-restrito bloqueios 2>&1)"; confere "bloqueios mostra a lista do cliente" sim "$(grep -q 'SÓ NO CLIENTE MUNA' <<<"$s" && grep -q '127.0.0.11' <<<"$s" && echo sim || echo nao)"
s="$(acesso-restrito consultar 127.0.0.11 2>&1)"; confere "consultar mostra o bloqueio do cliente" sim "$(grep -q 'SIM no cliente MUNA' <<<"$s" && grep -q 'bloqueado no cliente MUNA' <<<"$s" && echo sim || echo nao)"
acesso-restrito desbloquear 127.0.0.11 --cliente MUNA >/dev/null 2>&1; confere "desbloquear --cliente" 0 $?
c="$(cod 127.0.0.11 /)"; confere "desbloqueado no cliente: entra de novo" 200 "$c"
acesso-restrito bloquear 127.0.0.12 "teste" --cliente MUNA --expira 1s >/dev/null 2>&1; sleep 2; acesso-restrito expirar >/dev/null 2>&1
confere "validade vence também na lista do cliente" nao "$(grep -q '^127\.0\.0\.12 ' "$LC/bloqueados-MUNA.conf" && echo sim || echo nao)"
s="$(acesso-restrito liberar 127.0.0.13 X --cliente NADA 2>&1)"; r=$?; confere "cliente inexistente recusado" "1 sim" "$r $(grep -q 'não existe' <<<"$s" && echo sim || echo nao)"
s="$(acesso-restrito liberar 127.0.0.13 NADA__X 2>&1)"; r=$?; confere "zona de cliente inexistente recusada" "1 sim" "$r $(grep -q 'não existe' <<<"$s" && echo sim || echo nao)"
s="$(acesso-restrito agente novo UBS_C --cliente MUNA 2>&1)"; confere "agente novo --cliente: unidade MUNA__UBS_C" sim "$(grep -q 'UNIDADE=MUNA__UBS_C' <<<"$s" && echo sim || echo nao)"
acesso-restrito agente revogar UBS_C --cliente MUNA >/dev/null 2>&1; confere "agente revogar --cliente" 0 $?
acesso-restrito remover 127.0.0.11 >/dev/null 2>&1
# porta alta: o sistema sai da 443 e vai para a 9443
env_set ESUS_PORTA 9443; instala; confere "reinstalar com ESUS_PORTA=9443" 0 $?
c="$(curl -sk -m 15 -o /dev/null -w '%{http_code}' --resolve "$DOM:9443:127.0.0.1" "https://$DOM:9443/" 2>/dev/null || true)"
confere "sistema responde na 9443" 200 "$c"
c="$(cod 127.0.0.1 /)"; confere "443 não serve mais o sistema (TLS recusado)" 000 "$c"
c="$(curl -s -m 15 -o /dev/null -w '%{redirect_url}' --resolve "$DOM:80:127.0.0.1" "http://$DOM/x?y=1" 2>/dev/null || true)"
confere "porta 80 redireciona para a 9443" "https://$DOM:9443/x?y=1" "$c"
c="$(curl -sk -m 15 -o /dev/null -w '%{http_code}' --resolve "outro.teste.local:9443:127.0.0.1" "https://outro.teste.local:9443/" 2>/dev/null || true)"
confere "9443 por domínio desconhecido: TLS recusado" 000 "$c"
confere "porta registrada para o firewall (só a do sistema ativo)" "9443" "$(paste -sd' ' /etc/nginx/acesso-restrito/portas-sistemas.conf 2>/dev/null || echo 443)"
env_set ESUS_PORTA 443; env_set ESUS_CLIENTE ""; env_set CLIENTES ""; env_set ESUS_ZONAS ""
instala; confere "volta sem cliente e na 443" 0 $?
confere "pasta de clientes removida" nao "$([ -d /etc/nginx/acesso-restrito/clientes ] && echo sim || echo nao)"
c="$(cod 127.0.0.1 /)"; confere "sistema de volta na 443" 200 "$c"

secao "9d. Configuração pelo painel (painel.env por cima do .env)"
SLD=/etc/sentinela-lite
porta9443() { curl -sk -m 15 -o /dev/null -w '%{http_code}' --resolve "$DOM:9443:127.0.0.1" "https://$DOM:9443/" 2>/dev/null || true; }
proposta() { # chave=valor... -> proposta = configuração atual com essas chaves trocadas
  acesso-restrito config mostrar > "$TRAB/cfg-atual.env"
  python3 - "$TRAB/cfg-atual.env" "$@" > "$TRAB/proposta.env" <<'PY'
import sys
v = dict(l.rstrip("\n").split("=", 1) for l in open(sys.argv[1]) if "=" in l)
for kv in sys.argv[2:]:
    k, x = kv.split("=", 1); v[k] = x
print("\n".join(f"{k}={x}" for k, x in v.items()))
PY
}
confere "instalação guardou o gerador e o .env" sim "$([ -x /usr/local/lib/sentinela-lite/pacote/gerar.sh ] && [ -f $SLD/sentinela.env ] && echo sim || echo nao)"
acesso-restrito config mostrar > "$TRAB/cfg.env"
confere "config mostrar traz a configuração atual" sim "$(grep -qx "ESUS_DOMINIO=$DOM" "$TRAB/cfg.env" && ! grep -q '^INSPECAO_PORTA=' "$TRAB/cfg.env" && echo sim || echo nao)"
proposta ESUS_PORTA=9443; acesso-restrito config aplicar "$TRAB/proposta.env" >"$TRAB/cfg.log" 2>&1; r=$?
confere "aplicar pelo painel: ESUS_PORTA=9443" 0 "$r"; [ "$r" = 0 ] || anota error "config aplicar" "$(tail -5 "$TRAB/cfg.log"; tail -5 $SLD/ultima-instalacao.log 2>/dev/null)"
confere "sistema na 9443 (configurado pelo painel)" 200 "$(porta9443)"
confere "painel.env gravado" sim "$(grep -qx 'ESUS_PORTA=9443' $SLD/painel.env 2>/dev/null && echo sim || echo nao)"
proposta ESUS_PORTA=80; s="$(acesso-restrito config aplicar "$TRAB/proposta.env" 2>&1)"; r=$?
confere "configuração inválida recusada, nada muda" "1 sim 200" "$r $(grep -q 'não passou na validação' <<<"$s" && echo sim || echo nao) $(porta9443)"
printf 'INSPECAO_PORTA=1\n' > "$TRAB/proibida.env"; s="$(acesso-restrito config aplicar "$TRAB/proibida.env" 2>&1)"; r=$?
confere "chave que fica só no .env é recusada" "1 sim" "$r $(grep -q 'fica no .env' <<<"$s" && echo sim || echo nao)"
# reinstalar pelo pacote (o .env do pacote diz 443) mantém o que o painel configurou
instala; confere "reinstalar pelo pacote" 0 $?
confere "reinstalar mantém a configuração do painel" 200 "$(porta9443)"
# mudança arriscada sem confirmação: volta sozinha
proposta ESUS_PORTA=443; s="$(acesso-restrito config aplicar "$TRAB/proposta.env" --confirmar-em 5 2>&1)"; r=$?
id="$(sed -n 's/^PENDENTE \([0-9]\{14\}\) .*/\1/p' <<<"$s")"
confere "aplicar com confirmação fica pendente" "0 sim" "$r $([ -n "$id" ] && [ -f $SLD/pendente ] && echo sim || echo nao)"
c="$(cod 127.0.0.1 /)"; confere "pendente: a mudança já vale (443)" 200 "$c"
for _ in $(seq 120); do [ -f $SLD/pendente ] || break; sleep 1; done
confere "sem confirmar: voltou sozinho para a 9443" "nao 200" "$([ -f $SLD/pendente ] && echo sim || echo nao) $(porta9443)"
[ "$(porta9443)" = 200 ] || anota error "reversão automática" "$(journalctl -u "sentinela-config-$id" --no-pager 2>&1 | tail -8)"
proposta ESUS_PORTA=443; s="$(acesso-restrito config aplicar "$TRAB/proposta.env" --confirmar-em 300 2>&1)"
id="$(sed -n 's/^PENDENTE \([0-9]\{14\}\) .*/\1/p' <<<"$s")"
acesso-restrito config confirmar "$id" >/dev/null 2>&1; confere "confirmar mantém a mudança" "0 nao" "$? $([ -f $SLD/pendente ] && echo sim || echo nao)"
c="$(cod 127.0.0.1 /)"; confere "confirmado: sistema na 443" 200 "$c"
confere "histórico registrado" sim "$(grep -q 'config-confirmada' /etc/nginx/acesso-restrito/listas/alteracoes.log && echo sim || echo nao)"
rm -f $SLD/painel.env; instala; confere "sem o painel.env: volta só ao .env" 0 $?

secao "9e. Bloqueio por país (GEOBLOQUEIO)"
# lista de teste no formato dos registros regionais: 127.0.0.20-23 = Brasil, 127.0.0.24-31 = Argentina
GEOD="$TRAB/geo-fonte"; mkdir -p "$GEOD"
printf 'lacnic|BR|ipv4|127.0.0.20|4|20200101|allocated|1\nlacnic|AR|ipv4|127.0.0.24|8|20200101|allocated|1\n' > "$GEOD/lacnic"
export GEO_FONTE="$GEOD"
# as seções anteriores já baixaram a lista real (mesmo país): apaga para a 1ª carga vir da lista de teste
rm -f "$LC/paises.db" "$LC/paises-permitidos.conf"
env_set GEOBLOQUEIO 1; env_set GEO_PAISES BR; instala; confere "reinstalar com bloqueio por país" 0 $?
for _ in $(seq 90); do grep -q '^127\.0\.0\.20/30 1;' "$LC/paises-permitidos.conf" 2>/dev/null && break; sleep 1; done
confere "lista dos países permitidos gerada (1ª carga)" sim "$(grep -q '^127\.0\.0\.20/30 1;' "$LC/paises-permitidos.conf" && echo sim || echo nao)"
[ -f "$LC/paises.db" ] || anota error "geo-paises" "$(journalctl -u acesso-restrito-geo --no-pager 2>&1 | tail -8)"
confere "tabela de países para o painel" sim "$(grep -q ' AR$' "$LC/paises.db" 2>/dev/null && echo sim || echo nao)"
confere "atualização diária agendada" sim "$(systemctl is-enabled acesso-restrito-geo.timer 2>/dev/null | grep -q enabled && echo sim || echo nao)"
c="$(cod 127.0.0.21 /)"; confere "país permitido (BR) acessa" 200 "$c"
c="$(cod 127.0.0.25 /)"; confere "outro país: bloqueado, página genérica" "404 sim" "$c $(generica)"
c="$(cod 127.0.0.1 /)"; confere "rede interna passa" 200 "$c"
acesso-restrito liberar 127.0.0.25 PARCEIRO "exceção de fora do país" >/dev/null 2>&1; sleep 2
c="$(cod 127.0.0.25 /)"; confere "exceção (zona) passa mesmo de outro país" 200 "$c"
acesso-restrito remover 127.0.0.25 >/dev/null 2>&1
c="$(curl -s -m 10 -o /dev/null -w '%{http_code}' --interface 127.0.0.25 --resolve "$DOM:80:127.0.0.1" "http://$DOM/.well-known/acme-challenge/teste" 2>/dev/null || true)"
confere "porta 80 (Let's Encrypt) não é bloqueada por país" 404 "$c"
confere "registro de acesso marca o país (pais=0)" sim "$(grep -q '^127\.0\.0\.25 .*pais=0 ' /var/log/nginx/acesso-restrito-access.log && echo sim || echo nao)"
env_set GEOBLOQUEIO 0; instala; confere "desligar o bloqueio por país" 0 $?
c="$(cod 127.0.0.25 /)"; confere "desligado: outro país acessa" 200 "$c"
unset GEO_FONTE

secao "9f. Painel administrativo (PAINEL=1): conta própria, sudo restrito e nginx na frente"
PD=painel.teste.local; J="$TRAB/painel.cookies"; rm -f "$J"
pcod() { curl -sk -m 15 -o "$TRAB/corpo" -w '%{http_code}' --interface "$1" --resolve "$PD:443:127.0.0.1" "https://$PD$2" 2>/dev/null || true; }
pc() { curl -sk -m 30 -c "$J" -b "$J" --resolve "$PD:443:127.0.0.1" "$@" 2>/dev/null || true; }
env_set PAINEL 1; env_set PAINEL_DOMINIO "$PD"; env_set PAINEL_EXTERNO 0; instala; r=$?
confere "instalar com o painel" 0 "$r"; [ "$r" = 0 ] || anota error "painel: instalar.log" "$(tail -25 "$TRAB/instalar.log")"
for _ in $(seq 30); do curl -s -o /dev/null "http://127.0.0.1:18091/login" && break; sleep 1; done
pid="$(systemctl show -p MainPID --value sentinela-painel 2>/dev/null)"
confere "serviço do painel no ar, na conta própria" "active sentinela-painel" "$(systemctl is-active sentinela-painel 2>/dev/null) $(stat -c %U "/proc/${pid:-0}" 2>/dev/null)"
[ "$(systemctl is-active sentinela-painel 2>/dev/null)" = active ] || anota error "painel: journal" "$(journalctl -u sentinela-painel --no-pager 2>&1 | tail -15)"
confere "painel escuta só em 127.0.0.1" sim "$(ss -ltn | grep -q '127.0.0.1:18091 ' && ! ss -ltn | grep -qE '(0\.0\.0\.0|\*|\[::\]):18091 ' && echo sim || echo nao)"
# configuração inicial pelo navegador: chave de instalação de uso único, tela /setup pela rede interna (:8090)
s="$(acesso-restrito painel setup 2>&1)"; chave="$(sed -n 's/^CHAVE DE INSTALAÇÃO: //p' <<<"$s")"
confere "chave de instalação gerada (painel setup)" sim "$(grep -qE '^([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$' <<<"$chave" && echo sim || echo nao)"
[ -n "$chave" ] || anota error "painel: setup" "$s"
J2="$TRAB/setup.cookies"; rm -f "$J2"
sc() { curl -s -m 30 -c "$J2" -b "$J2" --interface 127.0.0.1 "$@" 2>/dev/null || true; }
c="$(sc -o /dev/null -w '%{http_code} %{redirect_url}' http://127.0.0.1:8090/login)"
confere "painel sem administrador: o login leva ao setup" "303 http://127.0.0.1:8090/setup" "$c"
c="$(pcod "$FORA" /setup)"; confere "setup de fora: página genérica" "404 sim" "$c $(generica)"
pre="$(sc http://127.0.0.1:8090/setup | grep -oE 'name="pre" value="[0-9a-f]+"' | sed 's/.*value="//; s/"$//')"
c="$(sc -o /dev/null -w '%{http_code}' -H 'Origin: http://127.0.0.1:8090' --data-urlencode "pre=$pre" \
     --data-urlencode chave=AAAAA-BBBBB-CCCCC-DDDDD-EEEEE --data-urlencode login=admin \
     --data-urlencode senha=cavalo-bateria-grampo-9 --data-urlencode senha2=cavalo-bateria-grampo-9 http://127.0.0.1:8090/setup)"
confere "setup com a chave errada: recusado" 403 "$c"
# a tela devolvida já traz um token "pre" novo (como o navegador faria, usa o formulário novo)
pre="$(sc http://127.0.0.1:8090/setup | grep -oE 'name="pre" value="[0-9a-f]+"' | sed 's/.*value="//; s/"$//')"
c="$(sc -o /dev/null -w '%{http_code} %{redirect_url}' -H 'Origin: http://127.0.0.1:8090' --data-urlencode "pre=$pre" \
     --data-urlencode "chave=$chave" --data-urlencode login=admin \
     --data-urlencode senha=cavalo-bateria-grampo-9 --data-urlencode senha2=cavalo-bateria-grampo-9 http://127.0.0.1:8090/setup)"
confere "criar o administrador pela tela de setup (e já entrar)" "303 http://127.0.0.1:8090/" "$c"
c="$(sc -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/)"; confere "entrou no painel depois do setup" 200 "$c"
c="$(sc -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/setup)"; confere "depois de usada, a tela de setup não existe" 404 "$c"
confere "a chave não aparece em nenhum log" nao "$(grep -rqF "$chave" /var/log/nginx/ /var/log/syslog /var/log/auth.log 2>/dev/null && echo sim || echo nao)"
printf '%s\n' 'outra-senha-qualquer-9' | acesso-restrito painel criar-admin --login outro --senha-stdin >/dev/null 2>&1
confere "segundo administrador recusado (criar-admin)" 1 $?
confere "setup recusado com administrador já criado" 1 "$(acesso-restrito painel setup >/dev/null 2>&1; echo $?)"
confere "banco do painel é da conta do painel" sentinela-painel "$(stat -c %U /var/lib/sentinela-painel/painel.db 2>/dev/null)"
c="$(pcod 127.0.0.1 /login)"; confere "painel pelo domínio, da rede interna" 200 "$c"
c="$(pcod "$FORA" /login)"; confere "de fora com PAINEL_EXTERNO=0: página genérica" "404 sim" "$c $(generica)"
c="$(curl -s -m 5 -o /dev/null -w '%{http_code}' -H 'X-Real-IP: 8.8.8.8' -H 'X-AR-Interna: 1' http://127.0.0.1:18091/login 2>/dev/null || true)"
confere "cabeçalho de proxy forjado direto no painel: recusado" 403 "$c"
pre="$(pc "https://$PD/login" | grep -oE 'name="pre" value="[0-9a-f]+"' | sed 's/.*value="//; s/"$//')"
c="$(pc -o /dev/null -w '%{http_code} %{redirect_url}' -H "Origin: https://$PD" --data-urlencode "pre=$pre" \
     --data-urlencode login=admin --data-urlencode senha=cavalo-bateria-grampo-9 "https://$PD/login")"
confere "entrar pelo nginx (segredo, Host e Origin conferidos)" "303 https://$PD/" "$c"
# domínio do painel pelo próprio painel (o que a tela Rede e acesso grava): aplica sem reiniciar o
# serviço do painel (que é quem pede a aplicação) e o domínio novo já abre, relido do nginx
pid1="$(systemctl show -p MainPID --value sentinela-painel 2>/dev/null)"
printf 'PAINEL_DOMINIO=painel2.teste.local\nPAINEL_EXTERNO=0\n' > "$TRAB/painel-dominio.env"
s="$(acesso-restrito config aplicar "$TRAB/painel-dominio.env" 2>&1)"; idp="$(sed -n 's/^OK: configuração aplicada (\([0-9]*\)).*/\1/p' <<<"$s")"
confere "domínio do painel pelo painel (config aplicar)" sim "$([ -n "$idp" ] && echo sim || echo nao)"
[ -n "$idp" ] || anota error "painel: domínio" "$s"
confere "trocar o domínio não reinicia o painel" "$pid1" "$(systemctl show -p MainPID --value sentinela-painel 2>/dev/null)"
sleep 6   # o painel relê o domínio do nginx a cada 5 s
c="$(curl -sk -m 15 -o /dev/null -w '%{http_code}' --interface 127.0.0.1 --resolve painel2.teste.local:443:127.0.0.1 https://painel2.teste.local/login 2>/dev/null || true)"
confere "o painel abre pelo domínio novo, sem reiniciar" 200 "$c"
c="$(pcod 127.0.0.1 /login)"; confere "o domínio antigo deixa de abrir o painel" nao "$([ "$c" = 200 ] && echo sim || echo nao)"
[ -n "$idp" ] && acesso-restrito config reverter "$idp" >/dev/null 2>&1
confere "domínio do painel de volta (config reverter)" 200 "$(sleep 6; pcod 127.0.0.1 /login)"
cs="$(pc "https://$PD/excecoes" | grep -oE 'name="csrf" value="[0-9a-f]+"' | head -1 | sed 's/.*value="//; s/"$//')"
pc -o /dev/null -H "Origin: https://$PD" --data-urlencode "csrf=$cs" --data-urlencode ip=127.0.0.30 \
   --data-urlencode zona=UBS_PAINEL --data-urlencode comentario=teste "https://$PD/excecoes/liberar" >/dev/null
confere "ação pelo painel chega à ferramenta (sudo restrito)" sim "$(grep -qE '^127\.0\.0\.30 +UBS_PAINEL;' "$LC/zonas.conf" && echo sim || echo nao)"
grep -qE '^127\.0\.0\.30 +UBS_PAINEL;' "$LC/zonas.conf" || anota error "painel: ação" "$(systemctl show -p NoNewPrivileges sentinela-painel); $(journalctl -u sentinela-painel --no-pager 2>&1 | tail -8); $(grep -h sudo /var/log/auth.log 2>/dev/null | tail -4)"
confere "registro diz quem foi (painel/admin)" sim "$(grep 'UBS_PAINEL' "$LC/alteracoes.log" | grep -q 'painel/admin' && echo sim || echo nao)"
acesso-restrito remover 127.0.0.30 >/dev/null 2>&1
s="$(pc "https://$PD/saude")"; confere "tela de saúde pelo painel" sim "$(grep -q 'Saúde do sistema' <<<"$s" && echo sim || echo nao)"
confere "conta do painel: só as ações da lista (saude sim, listar não)" "0 1" \
  "$(sudo -u sentinela-painel sudo -n /usr/local/sbin/acesso-restrito saude >/dev/null 2>&1; echo $?) $(sudo -u sentinela-painel sudo -n /usr/local/sbin/acesso-restrito listar >/dev/null 2>&1; echo $?)"
confere "conta do painel não lê os tokens dos agentes" 1 "$(sudo -u sentinela-painel cat "$LC/agentes.conf" >/dev/null 2>&1; echo $?)"
confere "saúde confere o painel" sim "$(acesso-restrito saude | grep -q '^\[OK\] painel administrativo em execução' && echo sim || echo nao)"
# rede interna por HTTP (sem certificado): abre da rede interna, fecha a conexão para quem está de fora
c="$(curl -s -m 10 -o /dev/null -w '%{http_code}' --interface 127.0.0.1 http://127.0.0.1:8090/login 2>/dev/null || true)"; confere "painel pela rede interna (HTTP :8090)" 200 "$c"
c="$(curl -s -m 10 -o /dev/null -w '%{http_code}' --interface "$FORA" http://127.0.0.1:8090/login 2>/dev/null || true)"; confere "porta 8090 de fora: conexão fechada" 000 "$c"
confere "saúde confere a porta da rede interna" sim "$(acesso-restrito saude | grep -q '^\[OK\] painel abre pela rede interna' && echo sim || echo nao)"
s="$(acesso-restrito painel redefinir-senha --gerar 2>&1)"
confere "senha provisória gerada e mostrada (redefinir-senha --gerar)" sim "$(grep -qE '^SENHA PROVISÓRIA: [A-Za-z0-9-]{20,}$' <<<"$s" && echo sim || echo nao)"
env_set PAINEL 0; instala; confere "desligar o painel (PAINEL=0)" 0 $?
confere "serviço e sudo do painel removidos" "inactive nao" "$(systemctl is-active sentinela-painel 2>/dev/null) $([ -f /etc/sudoers.d/sentinela-painel ] && echo sim || echo nao)"
confere "domínio do painel sai do nginx" nao "$([ -f /etc/nginx/acesso-restrito/painel/painel.conf ] && echo sim || echo nao)"
confere "dados do painel guardados para religar" sim "$([ -f /var/lib/sentinela-painel/painel.db ] && echo sim || echo nao)"
env_set PAINEL_DOMINIO ""

secao "9g. Backups: sistemas (original e guardados), o Sentinela e o pacote de migração"
BKR=/var/backups/acesso-restrito
confere "listar backups" 0 "$(acesso-restrito backups listar >"$TRAB/bk.txt" 2>&1; echo $?)"
s="$(acesso-restrito backups guardar sentinela 2>&1)"
confere "guardar o backup do Sentinela" sim "$(grep -q '^OK: configuração do Sentinela guardada' <<<"$s" && echo sim || echo nao)"
confere "backup do Sentinela listado (com o .env)" sim "$(acesso-restrito backups listar | grep -q '"tipo": "sentinela".*"motivo": "manual"' && ls "$BKR"/sentinela/*-manual/sentinela.env >/dev/null 2>&1 && echo sim || echo nao)"
confere "tokens dos agentes no backup (se houver), estado do momento não" "$([ -f /etc/nginx/acesso-restrito/listas/agentes.conf ] && echo sim || echo nao) nao" \
  "$(ls "$BKR"/sentinela/*-manual/listas/agentes.conf >/dev/null 2>&1 && echo sim || echo nao) $(ls "$BKR"/sentinela/*-manual/listas/agentes-estado.json >/dev/null 2>&1 && echo sim || echo nao)"
confere "pasta dos backups só do root" 700 "$(stat -c %a "$BKR/sentinela")"
printf 'senha-do-pacote-ci' > "$TRAB/senha"; printf 'senha-errada-do-ci' > "$TRAB/senha-errada"
env_antes="$(sha256sum < /etc/sentinela-lite/sentinela.env)"
s="$(acesso-restrito backups exportar "$TRAB/senha" "$TRAB/migracao.slmig" 2>&1)"
confere "exportar o pacote de migração" sim "$(grep -q '^OK: pacote de migração criado' <<<"$s" && [ "$(head -c 18 "$TRAB/migracao.slmig")" = SENTINELA-MIGRACAO ] && echo sim || echo nao)"
confere "pacote cifrado (o .env não aparece em texto)" nao "$(grep -qa 'IPS_LIBERADOS' "$TRAB/migracao.slmig" && echo sim || echo nao)"
s="$(acesso-restrito backups importar "$TRAB/senha-errada" "$TRAB/migracao.slmig" 2>&1)"; r=$?
confere "importar com a senha errada é recusado" "1 sim" "$r $(grep -q 'senha errada' <<<"$s" && echo sim || echo nao)"
echo "IPS_LIBERADOS=203.0.113.99" >> /etc/sentinela-lite/sentinela.env   # muda algo: a importação tem de desfazer
s="$(acesso-restrito backups importar "$TRAB/senha" "$TRAB/migracao.slmig" 2>&1)"
confere "importar o pacote: restauração iniciada" sim "$(grep -q 'restauração do Sentinela iniciada' <<<"$s" && echo sim || echo nao)"
for _ in $(seq 1 90); do grep -q '^estado=andamento' "$BKR/sentinela/restauracao.txt" 2>/dev/null || break; sleep 4; done
confere "restauração do Sentinela concluída" ok "$(sed -n 's/^estado=//p' "$BKR/sentinela/restauracao.txt")"
[ "$(sed -n 's/^estado=//p' "$BKR/sentinela/restauracao.txt")" = ok ] || anota error "restauração" "$(cat "$BKR/sentinela/restauracao.txt")"
confere "o .env voltou ao do pacote" "$env_antes" "$(sha256sum < /etc/sentinela-lite/sentinela.env)"
confere "backup importado listado (veio do servidor ...)" sim "$(acesso-restrito backups listar | grep -q '"motivo": "importado do servidor' && echo sim || echo nao)"
confere "estado de antes da restauração guardado" sim "$(ls -d "$BKR"/sentinela/*-antes-de-restaurar >/dev/null 2>&1 && echo sim || echo nao)"
confere "nginx -t depois de restaurar" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
c="$(cod 127.0.0.1 /)"; confere "sistema no ar depois de restaurar" 200 "$c"
confere "restaurar backup com nome inválido é recusado" 1 "$(acesso-restrito backups restaurar sentinela ../../etc >/dev/null 2>&1; echo $?)"

secao "10. Reversão (backup e rollback)"
antes="$(hash_nginx)"
(cd "$TRAB/repo" && ./gerar.sh "$TRAB/.env" >/dev/null 2>&1)
echo "diretiva_que_nao_existe on;" >> "$TRAB/repo/saida/linux/acesso-restrito/sistemas/esus.conf"
(cd "$TRAB/repo/saida/linux" && ./instalar.sh >"$TRAB/quebrado.log" 2>&1); r=$?
confere "instalação quebrada é recusada" sim "$([ "$r" != 0 ] && echo sim || echo nao)"
confere "/etc/nginx idêntico ao de antes (reversão automática)" "$antes" "$(hash_nginx)"
confere "rollback automático: a versão instalada continua a mesma" "$V" "$(vcampo VERSAO)"
confere "rollback automático registrado no histórico" sim "$(grep -qF "rollback-automatico${TAB}$V -> $V" "$HV" && echo sim || echo nao)"
c="$(cod 127.0.0.1 /)"; confere "sistema seguiu no ar" 200 "$c"
/var/backups/acesso-restrito/reverter.sh --ultimo >/dev/null 2>&1; confere "reverter --ultimo" 0 $?
confere "nginx -t depois de reverter" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
/var/backups/acesso-restrito/reverter.sh --remover >/dev/null 2>&1; confere "reverter --remover" 0 $?
confere "proteção removida (pasta de configuração)" nao "$([ -d /etc/nginx/acesso-restrito/sistemas ] && echo sim || echo nao)"
confere "nginx segue válido sem a proteção" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"

secao "11. Desinstalar: a reinstalação começa do zero; o restaurador traz a configuração de volta"
# o --remover acima deixa o que a 1.2.0 deixava: .env em uso, configuração e contas do painel
BKR=/var/backups/acesso-restrito
env_ref="$(sha256sum < /etc/sentinela-lite/sentinela.env)"
ndes() { ls -1d "$BKR"/sentinela/2*-desinstalacao* 2>/dev/null | wc -l; }
n0="$(ndes)"
# pacote baixado de novo, em outra pasta (sem .env)
rm -rf "$TRAB/repo-novo"; mkdir -p "$TRAB/repo-novo"
(cd "$TRAB/repo" && tar --exclude=./.env --exclude=./saida -cf - .) | (cd "$TRAB/repo-novo" && tar -xf -)
(cd "$TRAB/repo-novo" && ./instalar-linux.sh </dev/null >"$TRAB/reinst.log" 2>&1); r=$?
confere "instalar depois de remover (restos da 1.2.0): sem erro" 0 "$r"
[ "$r" = 0 ] || anota error "instalar-linux.sh (depois de remover)" "$(tail -25 "$TRAB/reinst.log")"
confere "restos da instalação anterior guardados num backup (não apagados)" sim "$([ "$(ndes)" -gt "$n0" ] && echo sim || echo nao)"
confere "reinstalação começa do zero (nenhum sistema, painel ligado)" sim \
  "$(grep -qx 'ESUS_ATIVO=0' "$TRAB/repo-novo/.env" && grep -qx 'PAINEL=1' "$TRAB/repo-novo/.env" && echo sim || echo nao)"
confere "configuração do painel de antes fora do lugar" nao "$([ -f /etc/sentinela-lite/painel.env ] && echo sim || echo nao)"
s="$(acesso-restrito painel setup 2>&1)"
confere "reinstalação: configuração inicial com chave de instalação nova" sim "$(grep -q '^CHAVE DE INSTALAÇÃO: ' <<<"$s" && echo sim || echo nao)"
confere "fim da instalação lembra do restaurador" sim "$(grep -q 'sudo acesso-restrito restaurar' "$TRAB/reinst.log" && echo sim || echo nao)"
confere "restaurar: backup inexistente é recusado" 1 "$(acesso-restrito restaurar 20000101-000000-nada </dev/null >/dev/null 2>&1; echo $?)"
s="$(acesso-restrito restaurar --ultimo </dev/null 2>&1)"; r=$?
confere "restaurar --ultimo (o restaurador)" 0 "$r"
[ "$r" = 0 ] || anota error "restaurar --ultimo" "$s"
confere "configuração de antes de volta (o .env em uso)" "$env_ref" "$(sha256sum < /etc/sentinela-lite/sentinela.env)"
confere "estado de antes da restauração guardado (dá para desfazer)" sim "$(ls -d "$BKR"/sentinela/*-antes-de-restaurar* >/dev/null 2>&1 && echo sim || echo nao)"
confere "contas do painel do backup no lugar (as anteriores guardadas)" "nao sim" \
  "$([ -e /var/lib/sentinela-painel/restaurar ] && echo sim || echo nao) $(ls -d /var/lib/sentinela-painel/antes-de-restaurar-* >/dev/null 2>&1 && echo sim || echo nao)"
confere "nginx -t depois de restaurar" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
c="$(cod 127.0.0.1 /)"; confere "sistema no ar depois de restaurar" 200 "$c"
n1="$(ndes)"
s="$(acesso-restrito desinstalar </dev/null 2>&1)"; r=$?
confere "desinstalar sem confirmação é recusado (nada muda)" "1 sim" "$r $([ -x /usr/local/sbin/acesso-restrito ] && echo sim || echo nao)"
s="$(acesso-restrito desinstalar --sim </dev/null 2>&1)"; r=$?
confere "desinstalar --sim (o desinstalador)" 0 "$r"
[ "$r" = 0 ] || anota error "desinstalar" "$(tail -25 <<<"$s")"
confere "desinstalado: ferramenta, .env em uso, contas e conta do painel" "nao nao nao nao" \
  "$([ -e /usr/local/sbin/acesso-restrito ] && echo sim || echo nao) $([ -e /etc/sentinela-lite/sentinela.env ] && echo sim || echo nao) $([ -e /var/lib/sentinela-painel/painel.db ] && echo sim || echo nao) $(id sentinela-painel >/dev/null 2>&1 && echo sim || echo nao)"
confere "desinstalado: firewall de portas internas removido" "nao nao" \
  "$(nft list table inet acesso_restrito >/dev/null 2>&1 && echo sim || echo nao) $(systemctl is-enabled acesso-restrito-firewall.service >/dev/null 2>&1 && echo sim || echo nao)"
ult="$(ls -1d "$BKR"/sentinela/2*-desinstalacao* 2>/dev/null | sort | tail -1)"
confere "backup da desinstalação (com .env e contas do painel)" "sim sim sim" \
  "$([ "$(ndes)" -gt "$n1" ] && echo sim || echo nao) $([ -f "$ult/sentinela.env" ] && echo sim || echo nao) $([ -f "$ult/painel/painel.db" ] && echo sim || echo nao)"
confere ".env da pasta do pacote renomeado (instalar dali começa do zero)" "nao sim" \
  "$([ -f "$TRAB/repo-novo/.env" ] && echo sim || echo nao) $(ls "$TRAB"/repo-novo/.env.desinstalado-* >/dev/null 2>&1 && echo sim || echo nao)"
confere "nginx segue válido depois de desinstalar" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
confere "segunda cópia tem a desinstalação e o restaurador" "sim sim"   "$(ls -d /etc/sentinela-lite-backup/sentinela/2*-desinstalacao* >/dev/null 2>&1 && echo sim || echo nao) $([ -x /etc/sentinela-lite-backup/restaurar.sh ] && echo sim || echo nao)"
s="$("$BKR/restaurar.sh" --ultimo </dev/null 2>&1)"; r=$?
confere "restaurar backup do Sentinela sem a proxy: avisa para instalar antes" "1 sim" "$r $(grep -q 'não está instalado' <<<"$s" && echo sim || echo nao)"
(cd "$TRAB/repo-novo" && ./instalar-linux.sh </dev/null >"$TRAB/reinst2.log" 2>&1); r=$?
confere "instalar de novo na mesma pasta: sem erro" 0 "$r"
[ "$r" = 0 ] || anota error "instalar-linux.sh (depois de desinstalar)" "$(tail -25 "$TRAB/reinst2.log")"
s="$(acesso-restrito painel setup 2>&1)"
confere "de novo do zero: chave de instalação nova" sim "$(grep -q '^CHAVE DE INSTALAÇÃO: ' <<<"$s" && echo sim || echo nao)"
s="$(acesso-restrito restaurar --original </dev/null 2>&1)"; r=$?
confere "estado original sem confirmação é recusado (nada muda)" "1 sim" "$r $([ -x /usr/local/sbin/acesso-restrito ] && echo sim || echo nao)"
s="$(acesso-restrito restaurar --original --sim </dev/null 2>&1)"; r=$?
confere "restaurador, linha 1: voltar ao estado original" 0 "$r"
[ "$r" = 0 ] || anota error "restaurar --original" "$(tail -25 <<<"$s")"
confere "estado original: proxy, painel e configuração fora" "nao nao nao"   "$([ -e /usr/local/sbin/acesso-restrito ] && echo sim || echo nao) $([ -d /etc/nginx/acesso-restrito ] && echo sim || echo nao) $([ -e /etc/sentinela-lite/sentinela.env ] && echo sim || echo nao)"
confere "estado original: nginx válido" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
s="$("$BKR/restaurar.sh" --original --sim </dev/null 2>&1)"; r=$?
confere "estado original sem a proxy instalada (de novo): funciona" 0 "$r"

simulador desliga
echo; echo "=================== RESULTADO: $ok OK, $falhou falha(s) ==================="
anota notice "resultado" "$ok OK, $falhou falha(s)"
for f in "${FALHAS[@]}"; do echo "  - $f"; done
[ "$falhou" = 0 ]
