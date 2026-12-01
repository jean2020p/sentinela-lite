# Sobre o projeto

Perguntas frequentes, créditos, licença e como contribuir.

## Perguntas frequentes

**Quem desenvolve o projeto?**
A [Jean Informática](https://jeaninformatica.com.br/), que é a mantenedora. A empresa desenvolve soluções de tecnologia para os setores público e privado, com destaque para os sistemas do SUS.

**De onde veio este projeto?**
Ele é a versão simplificada de uma ferramenta de segurança mais completa da Jean Informática. Separamos a parte essencial e a publicamos como software livre, para ajudar a comunidade do e-SUS a manter o seu e-SUS mais seguro.

**É gratuito mesmo?**
Sim, 100% gratuito, sem limite de tempo nem de municípios. A licença (EUPL) garante que continue livre: quem melhorar e distribuir deve manter o código aberto. Veja [Licença](#licença).

**O que é o SAIS, que aparece como segundo sistema no exemplo?**
O [SAIS Relatórios](https://sais.jeaninformatica.com.br/) (Sistema de Análise e Indicadores em Saúde) é outro produto da Jean Informática. Ele transforma os dados do e-SUS PEC em relatórios, painéis e alertas: indicadores do financiamento da APS, vacinação, gestantes, visitas dos ACS e outros. No `.env.example`, ele mostra como proteger dois sistemas na mesma proxy, cada um com o seu domínio. O SAIS é um produto pago e não é necessário para usar a proxy: deixe `SAIS_ATIVO=0` ou troque pelo seu próprio sistema.

**Preciso contratar algo para usar a proxy?**
Não. A proxy funciona sozinha e todo o código está aqui. A [documentação](README.md) traz tudo o que é preciso para instalar, configurar e resolver os problemas comuns.

**Tem suporte?**
A versão gratuita **não inclui suporte de instalação nem de configuração**: ela é entregue com a documentação completa, para a equipe de TI de cada município implantar por conta própria. Melhorias e correções podem ser propostas por *issue* ou *pull request* (veja [Como contribuir](#como-contribuir)).
Quem preferir que a instalação e a configuração sejam feitas por especialistas, ou quiser a **versão completa**, pode contratar esses serviços da [Jean Informática](https://jeaninformatica.com.br/).

## Créditos e apoio

O Sentinela Lite é desenvolvido e mantido pela [Jean Informática](https://jeaninformatica.com.br/) e oferecido gratuitamente à comunidade do e-SUS. Se ele foi útil para você, conheça também as outras soluções da empresa, que ajudam a manter este projeto:

- **[SAIS Relatórios](https://sais.jeaninformatica.com.br/)**: relatórios, indicadores e alertas a partir dos dados do e-SUS PEC.
- **[Jean Informática](https://jeaninformatica.com.br/)**: hospedagem e desenvolvimento de sistemas, suporte e consultoria em TI para os setores público e privado.

## Licença

O Sentinela Lite é desenvolvido pela **[Jean Informática](https://jeaninformatica.com.br/)** e distribuído como **software livre e gratuito** pela **Licença Pública da União Europeia (EUPL) v. 1.2**. O [LICENSE](../LICENSE) traz o texto oficial em português. Isso garante a qualquer pessoa ou instituição:

| Liberdade | O que significa na prática |
|---|---|
| **Usar** | instalar e usar para qualquer finalidade, sem pagar licença |
| **Estudar** | ter acesso ao código-fonte e entender como funciona |
| **Modificar** | adaptar às suas necessidades e melhorar |
| **Redistribuir** | compartilhar cópias, originais ou modificadas, mantendo a mesma licença e o código-fonte aberto |

Quem redistribui uma versão modificada, ou a oferece como serviço pela rede, deve publicar o código-fonte das mudanças e manter a mesma licença. Assim, toda melhoria continua livre para todos.

- **Sentinela Lite:** © 2026 Jean Informática. Licenciada nos termos da EUPL. Código-fonte: <https://github.com/jean2020p/sentinela-lite>.
- **nginx:** licença BSD de 2 cláusulas (vai em `docs\LICENSE` na instalação do Windows, com as do OpenSSL, PCRE e zlib).
- **NSSM:** domínio público.
- **win-acme:** licença Apache 2.0 (<https://github.com/win-acme/win-acme>), em `win-acme\` na pasta de instalação.

Os scripts e instaladores deste projeto são distribuídos sem garantia, nos termos da EUPL v. 1.2.

## Como contribuir

Este projeto é **gratuito e aberto**: feito para que qualquer município possa usar e melhorar. **Pull requests são bem-vindos**: correções, novas proteções, suporte a outros sistemas além do e-SUS, novas versões do PEC, documentação, traduções.

- Leia o [CONTRIBUTING.md](../CONTRIBUTING.md) (como rodar, testar e o que conferir antes do PR).
- **Encontrou uma falha de segurança?** Não abra issue pública. Siga o [SECURITY.md](../SECURITY.md).
- Nova versão do e-SUS? Rode `testes/operacoes-reset-esus.py` no instalador e mande um PR com as operações novas.
