# Documentação do Sentinela Lite

A documentação está dividida em três partes. Comece pela que serve ao que você precisa fazer.

## Como fazer

Para quem vai instalar e usar. Tudo com cliques no Windows ou com um comando no Linux.

| Página | Conteúdo |
|---|---|
| **[Conhecendo o painel](PAINEL.md)** | Cada tela do painel administrativo, com imagens: configuração inicial, implantar um sistema, liberar e bloquear, agentes, saúde, backups |
| **[Guia passo a passo](GUIA.md)** | Preparar, instalar (Windows e Linux), conferir, mudar a configuração, bloquear IPs, liberar unidades, agentes das UBS (e as portas que eles usam), firewall restrito, proxy fechada no firewall, certificado, backups, atualizar, desinstalar e problemas comuns |

## Documentação técnica

Para a equipe de TI e para quem quer entender por dentro. Cada página trata de um assunto.

| # | Página | Conteúdo |
|---|---|---|
| 1 | **[Como funciona](tecnico/01-como-funciona.md)** | Por que bloquear só a URL não basta, a inspeção das operações GraphQL, as respostas genéricas, as rotas próprias e a porta interna do sistema |
| 2 | **[Configuração (`.env`)](tecnico/02-configuracao.md)** | Todas as variáveis, os recursos de segurança que podem ser desligados e o certificado HTTPS |
| 3 | **[Instalação no Linux](tecnico/03-instalacao-linux.md)** | O instalador (sem perguntas), o passo a passo manual e o que fica rodando no servidor |
| 4 | **[Instalação no Windows](tecnico/04-instalacao-windows.md)** | O instalador gráfico, a instalação manual, a compilação do instalador e as limitações do nginx para Windows |
| 5 | **[e-SUS de produção](tecnico/05-esus-producao.md)** | Como a instalação prepara o e-SUS com backup e como devolvê-lo ao estado original |
| 6 | **[Recursos adicionais](tecnico/06-recursos-adicionais.md)** | Zonas de segurança, agentes das UBS e suas portas, firewall restrito, proxy fechada no firewall (e como trocar a porta dos agentes) e autodiagnóstico |
| 7 | **[Backup e reversão](tecnico/07-backup-e-reversao.md)** | O que entra no backup, as duas cópias e como voltar a qualquer estado |
| 8 | **[Segurança e limites](tecnico/08-seguranca.md)** | O que a proteção garante e não garante, atualização do nginx e vulnerabilidades (CVEs) |
| 9 | **[Testes](tecnico/09-testes.md)** | Como testar uma instalação e o que os testes automáticos conferem |
| 10 | **[Painel administrativo](tecnico/10-painel.md)** | Ligar o painel, domínio próprio, administrador, como fica instalado (conta, sudo restrito, nginx na frente), backups e a faixa "operando normalmente" |
| 11 | **[Referência de comandos](tecnico/11-comandos.md)** | Todos os comandos da ferramenta (Linux e Windows): consultar, liberar, bloquear, agentes, diagnóstico, sistemas, backups, painel |

A referência completa das variáveis, comentada, está no [`.env.example`](../.env.example).

## Sobre o projeto

| Página | Conteúdo |
|---|---|
| **[Sobre o projeto](sobre.md)** | Perguntas frequentes, créditos, licença e componentes de terceiros |
| **[Como contribuir](../CONTRIBUTING.md)** | Como rodar, testar e enviar melhorias |
| **[Segurança](../SECURITY.md)** | Como comunicar uma falha de segurança |
| **[Licença](../LICENSE)** | Texto oficial da EUPL v. 1.2 em português |
