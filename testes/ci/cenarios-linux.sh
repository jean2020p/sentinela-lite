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
hash_nginx() { find /etc/nginx -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -c1-16; }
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
  (cd "$TRAB/repo/saida/linux" && ./instalar.sh >"$TRAB/instalar.log" 2>&1); local r=$?
  sleep 2; return $r
}
simulador() { # liga|desliga
  pkill -f esus_simulado.py 2>/dev/null; sleep 1
  [ "$1" = liga ] && { nohup python3 "$RAIZ/testes/ci/esus_simulado.py" 8080 127.0.0.1 >/dev/null 2>&1 & sleep 1; }
  return 0
}

secao "Preparação"
grep -q " $DOM" /etc/hosts || echo "127.0.0.1 $DOM" >> /etc/hosts
cp -r "$RAIZ" "$TRAB/repo"; rm -rf "$TRAB/repo/saida"
simulador liga
# certificado de teste assinado por uma AC de teste (modo "arquivo")
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=AC de teste do Sentinela" -keyout "$TRAB/ac.key" -out "$TRAB/ac.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$DOM" -keyout "$TRAB/srv.key" -out "$TRAB/srv.csr" 2>/dev/null
printf 'subjectAltName=DNS:%s\n' "$DOM" > "$TRAB/san.ext"
openssl x509 -req -in "$TRAB/srv.csr" -CA "$TRAB/ac.pem" -CAkey "$TRAB/ac.key" -CAcreateserial -days 365 -extfile "$TRAB/san.ext" -out "$TRAB/srv.pem" 2>/dev/null
cat "$TRAB/srv.pem" "$TRAB/ac.pem" > "$TRAB/fullchain.pem"
cp "$RAIZ/.env.example" "$TRAB/.env"
env_set IPS_LIBERADOS 203.0.113.10
env_set ESUS_DOMINIO "$DOM"; env_set ESUS_UPSTREAM http://127.0.0.1:8080
env_set ESUS_SSL arquivo; env_set ESUS_SSL_CERT "$TRAB/fullchain.pem"; env_set ESUS_SSL_KEY "$TRAB/srv.key"
env_set ESUS_PREPARAR 0; env_set SAIS_ATIVO 0; env_set LETSENCRYPT_EMAIL ci@exemplo.org
rm -f /etc/nginx/sites-enabled/default   # site padrão da distribuição (se houver)

secao "1. Instalação do zero (nginx oficial instalado sozinho, se preciso)"
instala; r=$?
confere "instalar.sh termina sem erro" 0 "$r"
[ "$r" = 0 ] || { tail -30 "$TRAB/instalar.log"; anota error "log do instalar.sh" "$(tail -25 "$TRAB/instalar.log")"; }
confere "nginx sem vulnerabilidades conhecidas" 0 "$(/etc/nginx/acesso-restrito/verificar-nginx.sh >/dev/null 2>&1; echo $?)"
casa="$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)"
confere "cópia redundante dos backups (pasta pessoal)" sim "$([ -d "${casa:-/root}/backup-nginx-acesso-restrito" ] && echo sim || echo nao)"
acesso-restrito diagnostico > "$TRAB/diag.txt" 2>&1; r=$?
confere "diagnóstico sem erros" 0 "$r"; [ "$r" = 0 ] || { grep ERRO "$TRAB/diag.txt"; anota error "diagnóstico" "$(grep ERRO "$TRAB/diag.txt")"; }

secao "2. Proteção do /reset (testar.sh) - de FORA"
TESTAR_ORIGEM=$FORA PORTAS_INTERNAS="" TESTAR_LIMITE=1 bash "$RAIZ/testes/testar.sh" "$DOM" externo 127.0.0.1; confere "testar.sh externo: todos os casos" 0 $?

secao "3. Rede interna - de DENTRO"
PORTAS_INTERNAS="" bash "$RAIZ/testes/testar.sh" "$DOM" interno 127.0.0.1; confere "testar.sh interno: todos os casos" 0 $?
c="$(cod 127.0.0.1 /reset)"; confere "de dentro, /reset chega ao e-SUS" "200 sim" "$c $(grep -q 'TELA DE RESET' "$TRAB/corpo" && echo sim || echo nao)"

secao "4. Respostas genéricas (nada revela o sistema nem o nginx)"
c="$(cod $FORA /erro500)"; confere "erro 500 do sistema vira página genérica" "500 sim" "$c $(generica)"
confere "stack trace do sistema não vaza" nao "$(grep -q 'stack trace' "$TRAB/corpo" && echo sim || echo nao)"
# redirecionamento do próprio sistema: código e destino intactos (o login do e-SUS depende disso)
c="$(cod $FORA /redireciona -D "$TRAB/cab")"; confere "redirecionamento do sistema preservado" "302 sim" "$c $(grep -qi '^location:' "$TRAB/cab" && echo sim || echo nao)"
head -c 11000000 /dev/zero | tr '\0' a > "$TRAB/grande.json"   # acima do limite de 10 MB do GraphQL
c="$(cod $FORA /api/graphql -X POST -H 'Content-Type: application/json' --data-binary @"$TRAB/grande.json")"
confere "corpo grande demais (413) = página genérica" "413 sim" "$c $(generica)"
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
acesso-restrito bloquear $FORA "bloqueio vence a zona" >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "bloqueado vence a zona" 404 "$c"
acesso-restrito remover $FORA >/dev/null 2>&1; sleep 2

secao "8. Agentes das UBS (ouvinte)"
env_set OUVINTE 1; instala; confere "reinstalar com o ouvinte" 0 $?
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
confere "log registra a unidade nova" sim "$(grep -q 'NOVO.*UBS_CI' /etc/nginx/acesso-restrito/listas/agentes.log && echo sim || echo nao)"
acesso-restrito agente revogar UBS_CI >/dev/null 2>&1; sleep 2
c="$(cod $FORA /)"; confere "revogado: o IP sai na hora" 404 "$c"
# agente REAL (agente-ubs.sh), saindo de 127.0.0.2 (INTERFACE no agente.conf)
tok="$(acesso-restrito agente novo UBS_REAL 2>&1 | grep -oE '\b[0-9a-f]{64}\b' | head -1)"
mkdir -p "$TRAB/agente/curl" "$TRAB/agente/dados"
# um .curlrc "malicioso" no HOME: o agente tem que ignorá-lo (curl -q)
printf 'url = "http://127.0.0.1:9/"\nproxy = "http://127.0.0.1:9"\n' > "$TRAB/agente/curl/.curlrc"
printf 'SERVIDOR=https://%s\nUNIDADE=UBS_REAL\nTOKEN=%s\nINTERVALO=300\nINSEGURO=1\nINTERFACE=%s\n' "$DOM" "$tok" "$FORA" > "$TRAB/agente/agente.conf"
CURL_HOME="$TRAB/agente/curl" AGENTE_CONF="$TRAB/agente/agente.conf" AGENTE_DADOS="$TRAB/agente/dados" AGENTE_LOG="$TRAB/agente/agente.log" \
  bash "$RAIZ/agente-ubs/agente-ubs.sh" --agora >"$TRAB/agente.out" 2>&1; r=$?; confere "agente real (agente-ubs.sh --agora)" 0 $r; sleep 3
[ "$r" = 0 ] || anota error "agente real: saída" "$(cat "$TRAB/agente.out" "$TRAB/agente/agente.log" 2>&1 | tail -15)"
c="$(cod $FORA /)"; confere "agente real liberou a unidade" 200 "$c"
confere "identidade da máquina gravada" sim "$([ -s "$TRAB/agente/dados/maquina" ] && echo sim || echo nao)"
acesso-restrito agente revogar UBS_REAL >/dev/null 2>&1

secao "9. Firewall restrito (máquina inteira)"
env_set FIREWALL_RESTRITO 1; env_set IPS_GESTAO 10.10.10.10; instala; confere "reinstalar com firewall restrito" 0 $?
R=/etc/nginx/acesso-restrito/redes-confiaveis.sh
confere "tabela nft ar_redes criada" sim "$(nft list table inet ar_redes >/dev/null 2>&1 && echo sim || echo nao)"
confere "IP de gestão é confiável" sim "$($R testar 10.10.10.10 | grep -q 'CONFIÁVEL' && echo sim || echo nao)"
confere "IP qualquer não é confiável" sim "$($R testar 8.8.8.8 | grep -q 'NÃO é confiável' && echo sim || echo nao)"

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
env_set FIREWALL_PROXY_RESTRITA 0

$R abrir >/dev/null 2>&1; confere "emergência (abrir) remove a restrição" nao "$(nft list table inet ar_redes >/dev/null 2>&1 && echo sim || echo nao)"
env_set FIREWALL_RESTRITO 0; env_set OUVINTE 0; env_set ESUS_ZONAS ""; instala; confere "volta à configuração padrão" 0 $?

secao "10. Reversão (backup e rollback)"
antes="$(hash_nginx)"
(cd "$TRAB/repo" && ./gerar.sh "$TRAB/.env" >/dev/null 2>&1)
echo "diretiva_que_nao_existe on;" >> "$TRAB/repo/saida/linux/acesso-restrito/sistemas/esus.conf"
(cd "$TRAB/repo/saida/linux" && ./instalar.sh >"$TRAB/quebrado.log" 2>&1); r=$?
confere "instalação quebrada é recusada" sim "$([ "$r" != 0 ] && echo sim || echo nao)"
confere "/etc/nginx idêntico ao de antes (reversão automática)" "$antes" "$(hash_nginx)"
c="$(cod 127.0.0.1 /)"; confere "sistema seguiu no ar" 200 "$c"
/var/backups/acesso-restrito/reverter.sh --ultimo >/dev/null 2>&1; confere "reverter --ultimo" 0 $?
confere "nginx -t depois de reverter" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"
/var/backups/acesso-restrito/reverter.sh --remover >/dev/null 2>&1; confere "reverter --remover" 0 $?
confere "proteção removida (pasta de configuração)" nao "$([ -d /etc/nginx/acesso-restrito/sistemas ] && echo sim || echo nao)"
confere "nginx segue válido sem a proteção" 0 "$(nginx -t >/dev/null 2>&1; echo $?)"

simulador desliga
echo; echo "=================== RESULTADO: $ok OK, $falhou falha(s) ==================="
anota notice "resultado" "$ok OK, $falhou falha(s)"
for f in "${FALHAS[@]}"; do echo "  - $f"; done
[ "$falhou" = 0 ]
