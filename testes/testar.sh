#!/usr/bin/env bash
# Verifica a proxy instalada a partir de uma máquina EXTERNA (deve bloquear o
# fluxo /reset) ou INTERNA (deve liberar).
#
# Uso:  ./testes/testar.sh <dominio> externo|interno [ip-da-proxy] [porta-https]
#   ex: ./testes/testar.sh esus.seumunicipio.uf.gov.br externo
#       ./testes/testar.sh esus.seumunicipio.uf.gov.br interno 192.168.0.10
#   TESTAR_LIMITE=1  -> inclui a rajada que confere o limite por IP (429)
#   PORTAS_INTERNAS="8080 3000" -> portas que não podem responder de fora ("" = não confere)
#   TESTAR_ORIGEM=127.0.0.2 -> endereço de saída das conexões (simula quem está FORA
#                              rodando na própria máquina; usado nos testes automáticos)
# Requer: bash, curl.  Não altera nada no servidor.
set -uo pipefail
DOM="${1:?informe o domínio}"; MODO="${2:?informe externo ou interno}"; IP="${3:-}"; PORTA="${4:-443}"
[ "$MODO" = externo ] || [ "$MODO" = interno ] || { echo "modo: externo|interno"; exit 2; }
BASE="https://$DOM:$PORTA"
RES=(); [ -n "$IP" ] && RES=(--resolve "$DOM:$PORTA:$IP")
ORIG=(); [ -n "${TESTAR_ORIGEM:-}" ] && ORIG=(--interface "$TESTAR_ORIGEM") && RES+=("${ORIG[@]}")
MARCA="Solicitação não concluída"   # texto da página de bloqueio
ok=0; falhou=0

req() { # metodo caminho [dados] [content-type] [extra-curl...]
  local m="$1" p="$2" d="${3:-}" ct="${4:-application/json}"; shift 4 2>/dev/null || shift $#
  local args=(-sk -o /tmp/ar_corpo.$$ -w '%{http_code}' -X "$m" "${RES[@]}" "$@")
  [ -n "$d" ] && args+=(-H "Content-Type: $ct" --data-binary "$d")
  curl "${args[@]}" "$BASE$p" 2>/dev/null
}
confere() { # descricao esperado(bloqueia|libera|codigo) metodo caminho [dados] [ct] [extra...]
  local desc="$1" esp="$2"; shift 2
  local cod; cod="$(req "$@")"
  local bloq=0; grep -q "$MARCA" /tmp/ar_corpo.$$ 2>/dev/null && bloq=1
  local res
  case "$esp" in
    bloqueia) [ "$cod" = 404 ] && [ $bloq = 1 ] && grep -Eq 'ID: <code>[0-9a-f]{32}<' /tmp/ar_corpo.$$ && ! grep -qi nginx /tmp/ar_corpo.$$ && res=OK || res=FALHOU ;;
    generica) [ $bloq = 1 ] && grep -q "Código: <code>$cod<" /tmp/ar_corpo.$$ && ! grep -qi nginx /tmp/ar_corpo.$$ && res=OK || res=FALHOU ;;
    libera)   [ $bloq = 0 ] && [ "$cod" != 000 ] && [ "$cod" -lt 500 ] && res=OK || res=FALHOU ;;   # 5xx = sistema não carregou
    *)        [ "$cod" = "$esp" ] && res=OK || res=FALHOU ;;
  esac
  [ $res = OK ] && ok=$((ok+1)) || falhou=$((falhou+1))
  printf '  [%-6s] %-58s HTTP %s\n' "$res" "$desc" "$cod"
}

SENS='{"operationName":"X","variables":{"input":{}},"query":"query X($input: CpfContraChaveInput!) { validateResetAdmin(input: $input) }"}'
NORMAL='{"operationName":"Teste","variables":{},"query":"query Teste { __typename }"}'

echo "== $BASE  (modo $MODO${IP:+, ip $IP})"
confere "página inicial"                                  libera   GET  /
cod80="$(curl -s -o /tmp/ar_corpo.$$ -w '%{http_code}' "${ORIG[@]}" ${IP:+--resolve "$DOM:80:$IP"} "http://$DOM/" 2>/dev/null)"
if [ "$cod80" = 301 ] && [ ! -s /tmp/ar_corpo.$$ ]; then ok=$((ok+1)); r=OK; else falhou=$((falhou+1)); r=FALHOU; fi
printf '  [%-6s] %-58s HTTP %s\n' "$r" "HTTP -> HTTPS (porta 80, sem corpo padrão)" "$cod80"
# Erros do próprio nginx também saem com a página genérica, sem citar o nginx
confere "erro 400 (cabeçalho gigante) = página genérica" generica GET / "" "" -H "X-Teste: $(head -c 12000 /dev/zero | tr '\0' a)"
confere "GraphQL comum (outras rotas seguem livres)"      libera   POST /api/graphql "$NORMAL"
if [ "$MODO" = externo ]; then
  confere "/reset"                                        bloqueia GET  /reset
  confere "/RESET (caixa alta)"                           bloqueia GET  /RESET
  confere "/reset/qualquer"                               bloqueia GET  /reset/x
  confere "/;x/reset (parâmetro de matriz)"               bloqueia GET  "/;x/reset" "" "" --path-as-is
  confere "/x/..;/reset (travessia com ;)"                bloqueia GET  "/x/..;/reset" "" "" --path-as-is
  confere "/.;/reset (ponto com parâmetro)"               bloqueia GET  "/.;/reset" "" "" --path-as-is
  confere "/;x/RESET (matriz + caixa)"                    bloqueia GET  "/;x/RESET" "" "" --path-as-is
  confere "/reset;jsessionid=1"                           bloqueia GET  "/reset;jsessionid=1"
  confere "/reset.json"                                   bloqueia GET  /reset.json
  confere "/reset%3Bx (; codificado)"                     bloqueia GET  "/reset%3Bx"
  confere "/%72eset (letra codificada)"                   bloqueia GET  "/%72eset"
  confere "//reset (barra dupla)"                         bloqueia GET  "//reset" "" "" --path-as-is
  confere "/x/../reset (travessia)"                       bloqueia GET  "/x/../reset" "" "" --path-as-is
  confere "/./reset"                                      bloqueia GET  "/./reset" "" "" --path-as-is
  confere "POST /reset"                                   bloqueia POST /reset '{}'
  # rotas comuns com parâmetro de matriz continuam livres (a regra não pode bloquear demais)
  confere "rota comum com ;jsessionid (livre)"            libera   GET  "/inicio;jsessionid=abc"
  confere "rota comum com /;x/ no meio (livre)"           libera   GET  "/;x/inicio" "" "" --path-as-is
  confere "rota parecida: /resetar-filtro (livre)"        libera   GET  /resetar-filtro
  confere "GraphQL validateResetAdmin"                    bloqueia POST /api/graphql "$SENS"
  confere "GraphQL denifinirNovoAdministrador (lote)"     bloqueia POST /api/graphql '[{"query":"mutation A($input: ValidateNovoAdminInput!) { denifinirNovoAdministrador(input: $input) }"}]'
  confere "GraphQL redefinirSenhaAdminInstalacao (alias)" bloqueia POST /api/graphql '{"query":"mutation { x: redefinirSenhaAdminInstalacao(input: {}) }"}'
  confere "GraphQL autorizarContraChave (PEC 5.6.5)"      bloqueia POST /api/graphql '{"query":"mutation A($input: AutorizarContraChaveInput!) { autorizarContraChave(input: $input) }"}'
  confere "GraphQL redefinirSenhaAdministrador (5.6.5)"   bloqueia POST /api/graphql '{"query":"mutation R($input: RedefinirSenhaAdministradorInput!) { redefinirSenhaAdministrador(input: $input) }"}'
  confere "GraphQL contraChaveAtivacaoMunicipio"          bloqueia POST /api/graphql '{"query":"query C { contraChaveAtivacaoMunicipio }"}'
  confere "GraphQL nome escondido com \\u escape"         bloqueia POST /api/graphql '{"query":"query { \u0076alidateResetAdmin(input: {}) }"}'
  confere "GraphQL via GET"                               bloqueia GET  "/api/graphql?query=%7B__typename%7D"
  confere "GraphQL com Content-Type não JSON"             bloqueia POST /api/graphql "$NORMAL" "text/plain"
  confere "GraphQL com Content-Encoding"                  bloqueia POST /api/graphql "$NORMAL" "application/json" -H "Content-Encoding: gzip"
  confere "GraphQL com corpo vazio"                       bloqueia POST /api/graphql "" "" -H "Content-Type: application/json" -H "Content-Length: 0"
  # variações de caminho que o backend Java trata como /api/graphql
  confere "GraphQL em /api/graphql;x"                     bloqueia POST "/api/graphql;x=1" "$SENS"
  confere "GraphQL em /api/graphql/ (barra final)"        bloqueia POST /api/graphql/ "$SENS"
  confere "GraphQL em /API/GraphQL (caixa)"               bloqueia POST /API/GraphQL "$SENS"
  confere "GraphQL em /x/..;/api/graphql"                 bloqueia POST "/x/..;/api/graphql" "$SENS" application/json --path-as-is
  confere "GraphQL em /api/%67raphql (codificado)"        bloqueia POST "/api/%67raphql" "$SENS"
  # outra codificação do corpo: os nomes não aparecem em ASCII
  confere "GraphQL com charset=IBM037 (EBCDIC)"           bloqueia POST /api/graphql "$NORMAL" "application/json; charset=IBM037"
  confere "GraphQL com UTF-8 overlong"                    bloqueia POST /api/graphql "$(printf '{"query":"query { \xc1\xb6alidateResetAdmin }"}')"
  confere "GraphQL com charset=utf-8 (permitido)"         libera   POST /api/graphql "$NORMAL" "application/json; charset=utf-8"
  # A porta interna do sistema (padrão e-SUS: 8080) não pode responder de fora,
  # senão a proxy é contornada. Ajuste com PORTAS_INTERNAS="8080 3000".
  for pi in ${PORTAS_INTERNAS-8080}; do
    alvo="${IP:-$DOM}"
    cod="$(curl -s -m 6 -o /dev/null -w '%{http_code}' "http://$alvo:$pi/" 2>/dev/null)"
    if [ "$cod" = 000 ]; then ok=$((ok+1)); r=OK; else falhou=$((falhou+1)); r=FALHOU; fi
    printf '  [%-6s] %-58s %s\n' "$r" "porta interna $pi inacessível de fora" "$([ "$cod" = 000 ] && echo 'sem resposta' || echo "HTTP $cod — PROXY CONTORNÁVEL")"
  done
  if [ "${TESTAR_LIMITE:-0}" = 1 ]; then   # rajada de 1500 requisições (curl >= 7.66): só em homologação
    n429="$(curl -sk -Z --parallel-max 50 -o /dev/null -w '%{http_code}\n' "${RES[@]}" "$BASE/?limite=[1-1500]" 2>/dev/null | grep -c '^429$')"
    if [ "$n429" -gt 0 ]; then ok=$((ok+1)); r=OK; else falhou=$((falhou+1)); r=FALHOU; fi
    printf '  [%-6s] %-58s %s\n' "$r" "limite por IP (rajada de 1500)" "$n429 respostas 429"
  fi
else
  confere "/reset (rede interna)"                         libera   GET  /reset
  confere "GraphQL validateResetAdmin (rede interna)"     libera   POST /api/graphql "$SENS"
fi
rm -f /tmp/ar_corpo.$$
echo "== resultado: $ok ok, $falhou falha(s)"
[ $falhou = 0 ]
