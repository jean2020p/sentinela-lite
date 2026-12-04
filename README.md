# Sentinela Lite

[![Testes](https://github.com/jean2020p/sentinela-lite/actions/workflows/testes.yml/badge.svg)](https://github.com/jean2020p/sentinela-lite/actions/workflows/testes.yml)

**Proteção gratuita para o e-SUS PEC.** Software livre da [Jean Informática](https://jeaninformatica.com.br/).

O e-SUS PEC tem uma tela, **`/reset`**, que permite trocar o administrador da instalação. Se ela fica aberta para a internet, qualquer pessoa pode tentar assumir o sistema. O Sentinela Lite fica na frente do e-SUS e deixa essa tela acessível **só de dentro da Secretaria de Saúde**. O resto do e-SUS continua funcionando normalmente para os profissionais, de qualquer lugar.

> **🛡️ E vai além do `/reset`: o e-SUS só para as redes da Secretaria.**
> Quando o e-SUS é hospedado online, ele fica acessível de qualquer lugar do mundo, e qualquer falha do sistema, conhecida ou ainda desconhecida, fica ao alcance de qualquer atacante. Mas o e-SUS não precisa estar aberto para toda a internet: ele só precisa estar disponível para as redes que o município controla, como a Secretaria de Saúde e as unidades de saúde.
> Com os [recursos adicionais](docs/tecnico/06-recursos-adicionais.md), o Sentinela Lite limita o acesso ao e-SUS, ou ao servidor inteiro, **só a essas redes confiáveis**. Para o resto da internet, o sistema simplesmente não aparece. Inclusive unidades cujo IP muda sozinho continuam liberadas, com o agente das UBS.

## Documentação

| | Para quem | O que tem |
|---|---|---|
| 📘 **[Guia passo a passo](docs/GUIA.md)** | Quem vai instalar e usar | Instalar, conferir, mudar a configuração, bloquear IPs, liberar unidades, backups, migrar de servidor, desinstalar e resolver problemas |
| 🖥️ **[Conhecendo o painel](docs/PAINEL.md)** | Quem vai configurar e acompanhar | Cada tela do painel administrativo, com imagens |
| 🔧 **[Documentação técnica](docs/README.md#documentação-técnica)** | Equipe de TI e quem quer entender por dentro | Como funciona, variáveis, instalação detalhada, e-SUS de produção, recursos adicionais, backup, segurança e testes |
| 📄 **[Sobre o projeto](docs/sobre.md)** | Todos | Perguntas frequentes, créditos, licença e como contribuir |

## O que ele faz

- **Painel administrativo pelo navegador:** instale e configure tudo com cliques. Sistemas protegidos, liberação e bloqueio de IPs, agentes das UBS, saúde do sistema, backups e migração de servidor.
- **Fecha a tela `/reset`** e as operações internas que fazem a mesma coisa por baixo (GraphQL) para quem está fora da rede da Secretaria.
- **HTTPS com certificado válido do Let's Encrypt**, emitido e renovado sozinho.
- **Não revela nada:** quem é bloqueado vê uma página genérica com um ID de rastreio, sem pista do sistema de proteção.
- **Se cuida sozinho:** atualização automática, conferência diária e backup de tudo antes de qualquer mudança.
- **Menos exposição, mais proteção (opcional):** com os recursos adicionais, o e-SUS, ou o servidor inteiro, só responde às redes da instituição. Isso reduz o risco de ataques contra falhas conhecidas e ainda desconhecidas.
- **Reversível:** a desinstalação devolve o e-SUS exatamente como era.

![Painel administrativo: visão geral](docs/imagens/painel/03-visao-geral.png)

## Instalação rápida

**Windows:** baixe o `sentinela-lite_setup_v<versão>_Windows.exe` em [Releases](https://github.com/jean2020p/sentinela-lite/releases) e execute como administrador. O instalador traz tudo de que precisa.

**Linux** (Ubuntu, Debian, AlmaLinux): baixe o `sentinela-lite_v<versão>_Linux.tar.gz` em [Releases](https://github.com/jean2020p/sentinela-lite/releases) e, no servidor:

```bash
tar -xzf sentinela-lite_v<versão>_Linux.tar.gz
cd sentinela-lite-<versão>
sudo ./instalar-linux.sh
```

O instalador **só instala**, sem perguntas e sem mexer no e-SUS. No fim, ele abre (Windows) ou mostra (Linux) o endereço do **painel administrativo**. Lá você cria o administrador e cadastra o e-SUS (domínio, IP da Secretaria e e-mail do certificado), e é ao aplicar esse cadastro que a proteção passa a valer.

O agente das UBS (opcional) também está em Releases, para Windows e Linux.

**Dois caminhos de configuração, com o mesmo resultado:** pelo painel, com cliques, ou pelo arquivo `.env`, para quem automatiza ou administra pelo terminal. Vale a última alteração, feita por qualquer um dos dois ([detalhes](docs/tecnico/02-configuracao.md#dois-caminhos-o-mesmo-resultado-painel-ou-env)).

O passo a passo, tela por tela, está no **[Guia](docs/GUIA.md)**.

O que mudou em cada versão: [CHANGELOG.md](CHANGELOG.md).

## Limites

Nenhuma proteção é total. O Sentinela Lite reduz riscos, mas **não garante a mitigação de todas as vulnerabilidades** e **não protege contra ataques vindos de dentro das redes liberadas**. Mantenha o e-SUS e o sistema operacional atualizados, o antivírus ligado e os backups em dia. Veja os [limites da proteção](docs/tecnico/08-seguranca.md#limites-da-proteção-leia).

## Conheça também

> **[SAIS Relatórios](https://sais.jeaninformatica.com.br/)**, da Jean Informática: transforma os dados do e-SUS PEC em relatórios, painéis e alertas, com indicadores do financiamento da APS, vacinação, gestantes, visitas dos ACS e mais. O Sentinela Lite já vem preparado para proteger o SAIS na mesma proxy.

## Licença

Software livre e gratuito, distribuído pela **[Licença Pública da União Europeia (EUPL) v. 1.2](LICENSE)**. Qualquer pessoa ou instituição pode usar, estudar, modificar e redistribuir. Quem distribuir uma versão modificada deve mantê-la nos mesmos termos, com o código-fonte aberto.

© 2026 Jean Informática. Licenciada nos termos da EUPL. Contribuições são bem-vindas: veja o [CONTRIBUTING.md](CONTRIBUTING.md). Falhas de segurança: [SECURITY.md](SECURITY.md).
