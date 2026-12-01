## O que muda

<!-- Descreva a melhoria, correção ou nova feature. Se resolve uma issue, cite: "Resolve #123". -->

## Por quê

<!-- Qual problema resolve? Em que cenário (versão do e-SUS, distribuição, Windows/Linux)? -->

## Como testei

<!-- Ex.: Ubuntu 22.04 + nginx 1.30.8 + e-SUS 5.6.5 (treinamento) -->
- [ ] `gerar.sh` e `gerar.ps1` geram saídas idênticas (`diff -r -x ssl`)
- [ ] `nginx -t` passa com a configuração gerada
- [ ] `testes/testar.sh <dominio> externo` e `interno` sem falhas
- [ ] Arquivos `.ps1` continuam só em ASCII

## Checklist

- [ ] Sem dados reais (domínios, IPs, nomes de pessoas ou municípios)
- [ ] Novas proteções vêm **ligadas por padrão** e são **desativáveis** pelo `.env`
- [ ] README atualizado (variáveis, comportamento)
- [ ] Não é uma falha de segurança: essas vão pelo relato privado (veja `SECURITY.md`)
