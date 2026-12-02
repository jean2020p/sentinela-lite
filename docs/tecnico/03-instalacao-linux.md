# Instalação no Linux

Ubuntu, Debian e AlmaLinux: o instalador guiado, o passo a passo manual e o que fica instalado.

## Instalador guiado e passo a passo manual

Baixe o `sentinela-lite_v<versão>_Linux.tar.gz` na página **Releases** (ou clone o repositório) e rode **um comando** na pasta descompactada. Ele pergunta o que precisa, cria o `.env`, gera e instala:

```bash
tar -xzf sentinela-lite_v<versão>_Linux.tar.gz
cd sentinela-lite-<versão>
sudo ./instalar-linux.sh
```

Guarde essa pasta: o `.env` fica nela e é usado para mudar a configuração depois.

O `instalar.sh`, chamado por ele, instala sozinho o que faltar (`python3`, `curl`, `openssl`, `nftables`, `certbot`). Se o nginx não existir, ou se o da distribuição tiver vulnerabilidades, ele instala o **nginx oficial** do nginx.org, com backup (para não trocar: `NGINX_OFICIAL=0`). No fim, emite o certificado Let's Encrypt.

Passo a passo manual, para quem prefere:

```bash
cp .env.example .env && nano .env
./gerar.sh
sudo ./saida/linux/instalar.sh          # backup completo + nginx -t + reload; qualquer falha desfaz tudo
```

O primeiro `server` carregado vira o padrão da 443. Se o servidor já tem outro site que deve continuar sendo o padrão:

```bash
sudo CONFD=/etc/nginx/sites-enabled CONF_NOME=zz-acesso-restrito.conf ./saida/linux/instalar.sh
```

**Mudar a configuração depois:** edite o `.env` na pasta do projeto e rode `sudo ./instalar-linux.sh` de novo, respondendo **S** para usar a configuração existente. Os recursos adicionais (zonas, agentes, firewall restrito, proxy fechada no firewall) se ligam assim: veja [Recursos adicionais](06-recursos-adicionais.md#configurações-adicionais-opcionais).

O `instalar.sh` também deixa o servidor **se cuidando sozinho** (cada item é desativável, veja [Recursos desativáveis](02-configuracao.md#recursos-desativáveis)):

| Item | Como funciona |
|---|---|
| Atualização automática | `unattended-upgrades` passa a instalar as versões novas do **nginx.org** (`/etc/apt/apt.conf.d/52acesso-restrito-nginx`). O pacote oficial troca o binário a quente, sem derrubar conexões; se isso falhar, o `pos-atualizacao.sh` valida (`nginx -t`) e reinicia. Se a validação falhar, mantém o nginx antigo rodando e registra no log. No RHEL/Alma usa `dnf-automatic` |
| Verificação diária | `acesso-restrito-verificar.timer` confere a versão contra os avisos do nginx.org e registra alerta no journal (`journalctl -t nginx-acesso-restrito`) |
| Confinamento | drop-in `/etc/systemd/system/nginx.service.d/acesso-restrito-confinamento.conf` |
| Porta interna fechada | tabela nftables `inet acesso_restrito` |
| Agentes das UBS (com `OUVINTE=1`) | serviço `acesso-restrito-ouvinte` (só escuta em `127.0.0.1`; o nginx repassa o sinal) |
| Firewall restrito / proxy fechada (com `FIREWALL_RESTRITO=1`) | tabela nftables `inet ar_redes`, atualizada sozinha quando as zonas ou os IPs dos agentes mudam |

## Gerar os pacotes (quem mantém o projeto)

Os dois `.tar.gz` da página Releases (proteção e agente das UBS), com o `.sha256` de cada um, saem do commit atual:

```bash
instalador-linux/empacotar.sh          # saída em releases/
```

Os testes automáticos instalam a partir desses mesmos pacotes.
