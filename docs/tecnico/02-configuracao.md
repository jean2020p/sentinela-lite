# Configuração (`.env`)

Todas as variáveis, os recursos de segurança que podem ser desligados e o certificado HTTPS.

## Dois caminhos, o mesmo resultado: painel ou `.env`

O Sentinela Lite pode ser configurado de duas formas, e as duas geram exatamente a mesma configuração do nginx:

| | Painel administrativo | Arquivo `.env` |
|---|---|---|
| **Para quem** | Quem prefere telas, sem editar arquivos | Quem automatiza, administra por terminal ou já tem um `.env` pronto |
| **Onde fica** | `painel.env`: no Linux, `/etc/sentinela-lite/painel.env`; no Windows, `proxy\painel.env` | O `.env`: no Linux, na pasta de onde se instalou (a cópia em uso fica em `/etc/sentinela-lite/sentinela.env`); no Windows, `proxy\.env` |
| **Como aplica** | **Aplicar alterações**, com a volta automática se a mudança cortar o acesso | Linux: `sudo ./instalar-linux.sh`; Windows: menu Iniciar → **Alterar configuração** → **Salvar e aplicar** |

**Regra: vale a última alteração, feita por qualquer um dos dois.**
- O que é mudado pelo painel vai para o `painel.env`, que vale por cima do `.env`.
- O que é mudado no `.env` e aplicado passa a valer, mesmo que o painel tenha definido aquela chave antes. Ao aplicar, a chave sai do `painel.env`, e a versão anterior dele fica no histórico.
- O que um caminho não mexeu continua como o outro deixou.
- A janela **Alterar configuração** (Windows) e o painel mostram sempre o que está valendo de fato.

**Só pelo `.env`:** os ajustes de instalação, que o painel não altera de propósito, porque podem tirar o próprio painel do ar:
- as portas internas (`INSPECAO_PORTA`, `OUVINTE_PORTA`);
- as configurações do próprio painel (`PAINEL`, `PAINEL_PORTA`, `PAINEL_PORTA_REDE`, `PAINEL_2FA`, `PAINEL_SESSAO_MIN` e as demais `PAINEL_*`), menos as do acesso de fora (`PAINEL_EXTERNO`, `PAINEL_DOMINIO`, `PAINEL_SSL*`), que o painel também configura;
- as opções de instalação do Linux (seção 6 do `.env.example`).

O resto, do dia a dia, pode ser feito pelos dois caminhos.

## Variáveis

O [`.env.example`](../../.env.example) é organizado em seções numeradas, na ordem de preenchimento: **1** rede interna, **2** sistemas (um bloco por sistema: *Sistema A* e-SUS, *Sistema B* SAIS, e um **modelo** comentado para acrescentar outros), **3** certificados, **4** página, **5** segurança, **6** instalação no Linux, **7** avançado. As seções 1 a 3 são obrigatórias; o resto já vem no modo mais seguro.

Ordem de prioridade: **variável de ambiente** › `painel.env` (o painel) › `.env` › padrão. Ao aplicar o `.env`, o que mudou nele sai do `painel.env` (vale a última alteração, acima).

| Variável | Exemplo / padrão | Descrição |
|---|---|---|
| `IPS_LIBERADOS` | `203.0.113.10,192.168.0.0/16` | IP público da Secretaria e redes internas. `127.0.0.1` é sempre incluído |
| `USAR_CLOUDFLARE` | `0` | `1` restaura o IP real do visitante atrás da Cloudflare |
| `LETSENCRYPT_EMAIL` | – | Obrigatório se algum sistema usar `letsencrypt` |
| `SISTEMAS` | `ESUS,SAIS` | Prefixos dos sistemas (dá para criar outros, ex.: `OUTRO_*`) |
| `<S>_ATIVO` | `1` / `0` | Liga ou desliga o sistema |
| `<S>_NOME` | `e-SUS PEC` | Nome amigável (comentários/log) |
| `<S>_DOMINIO` | `esus.seumunicipio.uf.gov.br` | Domínio público |
| `<S>_UPSTREAM` | `http://127.0.0.1:8080` | Endereço interno (HTTP; `https://` também funciona) |
| `<S>_SSL` | `letsencrypt` | `letsencrypt` (recomendado) \| `arquivo`, para um certificado válido que você já tenha (com `<S>_SSL_CERT`/`<S>_SSL_KEY`) |
| `<S>_ROTAS_RESTRITAS` | `/reset` | Rotas só para a rede interna (vírgula) |
| `<S>_PROTEGER_GRAPHQL_RESET` | `1` (e-SUS) | Inspeção do GraphQL do fluxo de reset |
| `<S>_PORTA` | `443` | Porta externa do HTTPS: `443` ou uma porta alta (1024 a 65535). A 80 redireciona para ela; o firewall abre a porta sozinho |
| `<S>_LIMITE_ENVIO` | `50m` (recomendado) | Tamanho máximo de um envio (anexo, importação). No e-SUS nunca abaixo de `6m`: o anexo de exame vai até 5 MB. Aumente só se uma importação receber 413 ([detalhes](05-esus-producao.md)) |
| `<S>_CLIENTE` | vazio | Cliente dono do sistema (vários municípios no mesmo servidor; veja `CLIENTES`) |
| `GEOBLOQUEIO` | `0` | `1` = só os países de `GEO_PAISES` chegam aos sistemas (listas oficiais por país, atualizadas todo dia; rede interna, zonas e agentes passam sempre) |
| `GEO_PAISES` | `BR` | Países permitidos, códigos de 2 letras (ex.: `BR,PT`) |
| `CLIENTES` | vazio | Códigos dos clientes isolados (ex.: `ITABUNA,ILHEUS`). Cada um tem `<C>_NOME`, `<C>_IPS_LIBERADOS` (rede interna própria, somada à geral), zonas `<C>__<ZONA>` e lista de bloqueio própria (`listas/bloqueados-<C>.conf`), somada à geral, que vale sempre |
| `TITULO`, `SUBTITULO`, `ORG_NOME`, `ORG_SETOR`, `RESPONSAVEL` | genéricos | Textos da página de bloqueio. Cada município preenche os seus |
| `LIBERAR_REDE_LOCAL` | `1` (instalador) | Inclui sozinho a faixa local do servidor em `IPS_LIBERADOS` |
| `INSPECAO_PORTA` | `18089` | Porta local da inspeção |
| Recursos adicionais | (veja abaixo) | [Variáveis dos recursos adicionais](#variáveis-dos-recursos-adicionais) |
| Endurecimento | (veja abaixo) | [Recursos desativáveis](#recursos-desativáveis) |
| `CONF_DIR`, `WWW_DIR`, `LOG_DIR` | `/etc/nginx/acesso-restrito`, … | Pastas no Linux |

## Variáveis dos recursos adicionais

Todas desligadas por padrão. O que cada recurso faz, em que ordem ligar e os cuidados estão em [Recursos adicionais](06-recursos-adicionais.md#configurações-adicionais-opcionais).

| Variável | Padrão | Descrição |
|---|---|---|
| `ESUS_ZONAS` | vazio | `TODAS` (ou a lista, ex.: `UBS_CENTRO,UBS_RURAL`): o e-SUS inteiro só responde à rede interna e às zonas |
| `OUVINTE` | `0` | `1` liga os agentes das UBS (exige `ESUS_ZONAS`) |
| `AGENTE_EXPIRA` | `1800` | Segundos sem sinal até o IP de uma unidade sair da lista |
| `AUTOBLOQUEIO` | `1` | Com o ouvinte ligado, bloqueia sozinho o robô que varre a rota dos agentes (`0` desliga). Veja [Bloqueio automático de robôs](06-recursos-adicionais.md#bloqueio-automático-de-robôs) |
| `AUTOBLOQUEIO_LIMITE` | `20` | Tentativas suspeitas em 10 min até o bloqueio (de 5 a 1000) |
| `AUTOBLOQUEIO_HORAS` | `24` | Validade do bloqueio automático, em horas (`0` = até alguém desbloquear) |
| `OUVINTE_PORTA` | `18090` | Porta local do ouvinte dos agentes (só `127.0.0.1`) |
| `FIREWALL_RESTRITO` | `0` | `1` fecha o servidor inteiro para quem não está nas redes confiáveis (exige `IPS_GESTAO`) |
| `IPS_GESTAO` | vazio | IPs fixos da equipe de TI (acesso remoto). Obrigatório com o firewall restrito |
| `PORTAS_PUBLICAS` | `80,443` | Portas que o firewall restrito deixa abertas para qualquer rede |
| `FIREWALL_PROXY_RESTRITA` | `0` | `1` fecha também 80/443: o sistema só para as redes confiáveis e as unidades com agente ativo (exige os três acima; não funciona com `USAR_CLOUDFLARE=1`) |
| `PORTA_AGENTES` | `8443` | Porta pública do sinal dos agentes com a proxy fechada. Libere-a no firewall da rede; ao trocar, reaponte os agentes ([como](06-recursos-adicionais.md#trocar-a-porta-dos-agentes)) |

## Recursos desativáveis

Tudo vem no modo **mais seguro**. Cada item pode ser mudado no `.env` (rode `gerar` de novo); os marcados com *instalação* valem ao rodar o `instalar.sh` (também aceitam variável de ambiente na hora).

| Variável | Padrão | O que faz | Quando mudar |
|---|---|---|---|
| `APENAS_DOMINIO` | `1` | Só atende pelos domínios configurados. Acesso pelo IP (`https://IP`) ou por domínio desconhecido: o TLS é recusado sem mostrar o certificado; HTTP é fechado sem resposta. Se outro site do servidor já for o padrão das portas, o instalador não briga com ele e avisa | Para acessar pelo IP (não recomendado) |
| `HTTP2` | `0` | HTTP/2 desligado (concentra boa parte das CVEs recentes) | Só se precisar de HTTP/2; o e-SUS não ganha nada com ele |
| `TLS_SESSION_TICKETS` | `0` | Tickets de sessão TLS desligados (CVE-2026-97629) | Praticamente nunca |
| `TLS_EARLY_DATA` | `0` | 0-RTT desligado (CVE-2026-132779 e replay) | Praticamente nunca |
| `TLS_PROTOCOLOS` | `TLSv1.2 TLSv1.3` | Protocolos aceitos | `TLSv1.2` só como mitigação temporária de falha em TLS 1.3 |
| `LIMITE_REQ_POR_SEGUNDO` | `50` | Requisições por segundo **por IP externo** (`0` desliga). A rede interna nunca é limitada | Muitos usuários atrás do mesmo IP (NAT de uma UBS): aumente |
| `LIMITE_REQ_RAJADA` | `500` | Folga para picos (ex.: primeira carga do PEC, ~100 arquivos) | Junto com o anterior |
| `LIMITE_CONEXOES_POR_IP` | `300` | Conexões simultâneas por IP externo (`0` desliga) | NAT grande: aumente |
| `TEMPO_LIMITE_CLIENTE` | `15` | Segundos para o cliente mandar cabeçalho/corpo: derruba conexões lentas de propósito (`0` = padrão do nginx, 60 s) | Internet muito ruim nas unidades |
| `OCULTAR_ERROS_DO_SISTEMA` | `1` | Erros **5xx do próprio sistema** também saem com a página genérica (os 4xx passam intactos, o app depende deles) | Para depurar o sistema por trás da proxy |
| `BLOQUEAR_ACESSO_DIRETO` | `1` | *Instalação (Linux):* fecha para fora a porta interna do sistema (ex.: 8080) | Só se outro firewall já fizer isso |
| `CONFINAR_NGINX` | `1` | *Instalação (Linux):* confina o nginx no systemd (sem escrita no sistema, sem novos privilégios, sem acesso a dispositivos/kernel). Se o nginx não subir confinado, o instalador desfaz sozinho | Raro: nginx servindo arquivos de `/home` com escrita |
| `ATUALIZACAO_AUTOMATICA` | `1` | *Instalação (Linux):* o nginx se atualiza sozinho pelo repositório oficial + verificação diária das CVEs | Se a sua política exigir atualização manual |

O limite por IP responde **429** com a página genérica. Se usuários legítimos receberem 429, aumente `LIMITE_REQ_POR_SEGUNDO`/`LIMITE_REQ_RAJADA` ou cadastre o IP da unidade em `IPS_LIBERADOS`.

## Certificado HTTPS: Let's Encrypt

A proxy usa **sempre** um certificado válido do Let's Encrypt: gratuito, aceito por todos os navegadores e renovado automaticamente, o mesmo padrão do e-SUS. Certificado autoassinado **não é aceito**: o navegador mostraria "não seguro" para todos os profissionais. Quem já tem um certificado válido comprado pode usar `<S>_SSL=arquivo`.

Requisitos: o domínio aponta para o servidor e a **porta 80 está aberta** para a internet, porque a validação e a renovação passam por ela.

| | Comando | Renovação |
|---|---|---|
| Linux | Automático na instalação. Para tentar de novo: `sudo /etc/nginx/acesso-restrito/letsencrypt.sh` (usa o **certbot**, que é instalado sozinho) | `certbot.timer`; o certificado é copiado e o nginx recarregado automaticamente |
| Windows | Automático na instalação. Para tentar de novo: menu Iniciar → *Emitir certificado HTTPS* (usa o **[win-acme](https://www.win-acme.com/)** embutido) | tarefa agendada do win-acme, que chama `recarregar-nginx.bat` |

Até a primeira emissão, o nginx usa um **certificado provisório** gerado pelo `gerar`, só para ligar. Enquanto ele estiver em uso, o diagnóstico (`acesso-restrito diagnostico`) acusa **ERRO** com o comando para emitir o definitivo.

## Gerar a configuração à mão

```bash
cp .env.example .env          # Windows: copy .env.example .env
# edite o .env: seções 1 (rede interna), 2 (sistemas) e 3 (certificados)
./gerar.sh                    # Linux (ou Git Bash)
powershell -ExecutionPolicy Bypass -File .\gerar.ps1     # Windows
```

A configuração padrão protege só a rota `/reset`; zonas, agentes, firewall restrito e proxy fechada no firewall são [configurações adicionais](06-recursos-adicionais.md#configurações-adicionais-opcionais), desligadas.

Os dois scripts geram o mesmo conteúdo em `saida/`, para Linux e Windows. Ambos criam também um **certificado provisório** por domínio, só para o nginx ligar até o Let's Encrypt emitir o definitivo (no Windows, gerado pelo próprio .NET; no Linux, pelo `openssl`).
