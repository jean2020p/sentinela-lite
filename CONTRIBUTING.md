# Como contribuir

Obrigado por querer melhorar o **Sentinela Lite** (`nginx-acesso-restrito-ip`)! O projeto é gratuito e livre (licença EUPL 1.2), feito para que qualquer município proteja o e-SUS PEC e outros sistemas sem custo. Toda ajuda conta: código, testes em ambientes diferentes, documentação, relatos de uso.

## O que é bem-vindo

- **Novas versões do e-SUS PEC**: rode `python3 testes/operacoes-reset-esus.py <instalador.jar>` e envie as operações GraphQL novas para o `map` de `templates/comum.conf.template`.
- **Novas proteções** e melhorias de endurecimento, de preferência **desativáveis** por variável no `.env` e **ligadas por padrão** quando forem seguras.
- **Outros sistemas** atrás da proxy (exemplos de configuração, rotas que devem ser restritas).
- **Correções**, testes em outras distribuições (Debian, AlmaLinux, Rocky) e no Windows Server.
- **Documentação**: explicações mais claras, passo a passo para equipes de TI municipais.

## Antes de abrir o PR

1. **Paridade Linux/Windows.** Tudo que o `gerar.sh` gera, o `gerar.ps1` também tem que gerar, **byte a byte**. Rode os dois com o mesmo `.env` e compare (os certificados provisórios são aleatórios e ficam fora da comparação):
   ```bash
   ./gerar.sh .env.example && cp -r saida /tmp/saida-sh
   powershell -ExecutionPolicy Bypass -File .\gerar.ps1 .env.example
   diff -r -x ssl /tmp/saida-sh saida
   ```
2. **`gerar.ps1` e os `.ps1` só em ASCII** (o PowerShell 5.1 lê arquivo sem BOM como ANSI). Textos com acento que vão para a configuração ficam nos `templates/`.
3. **`nginx -t`** com a configuração gerada, de preferência numa versão do nginx **sem CVEs conhecidas** (`scripts/verificar-nginx.sh`).
4. **Testes automáticos:** o GitHub Actions roda a suíte inteira no seu PR (estático, paridade, Linux e Windows de ponta a ponta). O PR só é aceito com tudo verde. Mudou um comportamento? Acrescente o cenário em `testes/ci/` (veja [Testes](docs/tecnico/09-testes.md#testes-automáticos-github-actions)). Uma configuração que deve ser recusada vira uma fixture em `testes/ci/fixtures/invalidos/`, com a linha `# espera: <trecho da mensagem de erro>`: a paridade confere que os dois geradores recusam **por esse motivo**.
5. **Testes** numa homologação: `testes/testar.sh <dominio> externo` (de fora) e `interno` (de dentro). Se mexer em limites, use também `TESTAR_LIMITE=1`.
6. **Nada de dados reais** no repositório: domínios, IPs, nomes de pessoas e de municípios ficam no `.env` (que não vai para o Git). Use os exemplos genéricos (`seumunicipio.uf.gov.br`, `203.0.113.10`).
7. **README atualizado** quando mudar comportamento ou variável.

## Estilo

- Textos e comentários em **português**.
- Configuração gerada sempre começa com `GERADO` e diz de qual variável vem cada valor.
- O padrão é sempre o **mais seguro**; quem precisar relaxa pelo `.env`.
- Mudanças pequenas e focadas são revisadas mais rápido do que PRs grandes.

## Segurança

Encontrou uma forma de contornar a proteção ou uma falha? **Não abra issue pública**: veja o [SECURITY.md](SECURITY.md).

## Licença das contribuições

Ao enviar um pull request, você concorda que a sua contribuição será distribuída nos termos da [EUPL v. 1.2](LICENSE), a mesma licença do projeto. Assim, toda melhoria continua livre e gratuita para todos os municípios. Só envie código que você escreveu, ou que tenha licença compatível com a EUPL, e informe a origem de trechos de terceiros.
