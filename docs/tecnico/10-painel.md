# Painel administrativo

O painel administrativo é a forma de configurar e acompanhar a proxy pelo navegador. Por ele dá para:

- liberar e bloquear IPs;
- criar os tokens dos agentes e ver se estão conectados;
- cadastrar hosts e clientes;
- ligar e desligar recursos;
- ver de onde vêm os acessos;
- ver se o sistema está **operando normalmente**.

Desligado (`PAINEL=0`), a configuração feita por ele continua valendo: só não há mais acesso pela interface, e tudo segue pelo `.env` e pelo comando `acesso-restrito`.

## Ligar

Na **instalação nova**, o painel vem **sempre ligado**: os instaladores só instalam, sem perguntas, e tudo o mais se configura por ele. Sem nenhum sistema cadastrado, o nginx atende só o painel (porta 8090, rede interna) e não ocupa a 80 nem a 443; o e-SUS segue como estava. Numa atualização, vale o `PAINEL` do `.env` existente.

### Configuração inicial: criar o administrador

Ao terminar, o instalador prepara a **tela de configuração inicial** (`/setup`), onde você define o login e a senha do administrador. Em seguida, o painel pergunta pelo **HTTPS do painel com domínio próprio** (`/implantar/acesso`): habilitar agora (domínio e e-mail do certificado, e, opcionalmente, o acesso de fora) ou deixar para depois (Rede e acesso). Depois ele abre o [assistente de implantação](#implantar-um-sistema), para cadastrar o primeiro sistema.

- **Windows:** o instalador mostra o endereço e, ao clicar em **Concluir**, abre o navegador nessa tela.
- **Linux:** o instalador mostra no terminal os dois jeitos de abrir: num computador da rede da Secretaria, por exemplo `http://192.168.0.10:8090/setup#chave=...`, e, para servidor na nuvem (VPS), pelo túnel SSH (`ssh -L 18091:127.0.0.1:18091 ...` e `http://localhost:18091/setup#chave=...`).
- **Windows numa VPS:** conclua a instalação pelo acesso remoto; o navegador abre no próprio servidor.

A tela pede uma **chave de instalação**. Ela já vem preenchida quando você abre o endereço completo:

- vale **uma única vez** e por **24 horas**;
- 10 tentativas erradas apagam a chave;
- a tela só abre **de dentro** (redes liberadas, túnel SSH ou o próprio servidor), e só enquanto o painel não tem administrador. De fora, ou depois de criado o administrador, o endereço não existe (404);
- se a chave venceu, foi usada ou errada demais e ainda não há administrador, a tela explica como gerar outra (abaixo). Quem abre o painel nesse estado é levado a ela, em vez de cair numa tela de entrar sem conta.

No endereço, a chave fica depois do `#`. Essa parte o navegador não envia ao servidor, então a chave não aparece em log nenhum, nem no do nginx. O servidor guarda só o hash dela.

Perdeu a chave, ou ela venceu? Gere outra; a anterior deixa de valer:

| Linux | Windows |
|---|---|
| `sudo acesso-restrito painel setup`: mostra a chave nova, até quando vale e o endereço | Menu Iniciar → Sentinela Lite → **Painel: nova chave de instalação**: mostra a chave e abre o navegador na tela, já preenchida. Pelo PowerShell (administrador, na pasta da instalação): `.\acesso-restrito.ps1 painel setup` |

### Implantar um sistema

O assistente (`/implantar`) cadastra um sistema em uma tela só. Ele aparece depois da configuração inicial, na **Visão geral** enquanto não há sistema, e em **Hosts** → **Implantar sistema**.

| Etapa | O que pede |
|---|---|
| Sistema | **e-SUS PEC** (só enquanto ele não está implantado; já traz o `/reset` e o GraphQL do reset restritos à rede interna) ou **outro sistema**, com código e nome |
| Endereço público | O domínio |
| Onde o sistema roda | Protocolo, endereço e porta internos (e-SUS: `http://127.0.0.1:8080`) |
| Rede interna | `IPS_LIBERADOS`: o IP público da Secretaria e as redes locais (as do servidor já vêm preenchidas) |
| Certificado | Let's Encrypt (com o e-mail) ou certificado próprio (caminhos do certificado e da chave) |
| Página de bloqueio | Só no primeiro sistema: município e setor |

Antes de seguir, o painel confere se o domínio resolve (e não aponta para um IP interno) e se o sistema responde no endereço interno. Se algo falhar, ele mostra o aviso; clicar de novo segue mesmo assim, por exemplo quando o domínio ainda vai ser apontado.

O cadastro vai para o rascunho e o assistente termina na tela **Aplicar alterações**, que mostra as diferenças e aplica com reversão automática. Um sistema novo pede a confirmação em 2 minutos (**Manter**). Ao aplicar, a proxy passa a atender o domínio nas portas 80/443 e emite o certificado. Ajustes finos (porta externa, cliente, zonas, rotas restritas de outros sistemas) ficam em **Hosts** → **Cadastro avançado**.

### e-SUS e SAIS encontrados neste servidor

O instalador **detecta** o e-SUS PEC e o SAIS desta máquina e guarda o **backup** da configuração deles, sem alterar nada.

- **Onde procura o e-SUS:** a pasta do serviço `e-SUS-PEC`, ou `C:\Program Files\e-SUS\webserver` / `/opt/e-SUS/webserver`.
- **Onde procura o SAIS:** o serviço do `sais.exe`, ou `C:\sais` / `/opt/sais`.
- **O que guarda:** o `application.properties` e a pasta `certmgr/config` do e-SUS; o `.env` e a pasta `ssl` do SAIS.
- **Onde guarda:** `C:\ProgramData\nginx-acesso-restrito-ip\esus|sais` / `/var/backups/acesso-restrito/esus|sais`. O primeiro backup é o `original`.

No assistente de implantação, cada sistema encontrado tem um quadro com:

- a pasta e o serviço;
- como ele responde hoje (HTTP ou HTTPS próprio, porta, domínio do certificado);
- o backup;
- **o que falta** para ele ficar atrás da proxy.

Quem configura decide:

| Opção | O que acontece |
|---|---|
| **Ajustar para mim** | Backup e ajuste. No e-SUS: desliga o SSL do certmgr e muda a porta para a 8080. No SAIS: `SSL_DESATIVADO=true`, `HTTPS_ENABLED=false` e `APP_PORT=3000` se estava na 80/443. Depois reinicia o serviço e espera responder; se não responder, volta sozinho |
| **Prefiro fazer à mão** | O painel mostra o passo a passo, com os arquivos e os valores. Depois, **Conferir de novo** |
| **Desfazer o ajuste** | Volta à configuração original. Só aparece enquanto o sistema não está protegido pela proxy |

Com o sistema pronto, **Implantar** abre o formulário já preenchido (domínio do certificado, porta interna). O painel **não deixa implantar** um e-SUS ou SAIS desta máquina que ainda use a 80/443 ou HTTPS próprio: aplicar derrubaria a proxy. Pela linha de comando:

| Linux | Windows |
|---|---|
| `sudo acesso-restrito sistemas detectar` | `.\acesso-restrito.ps1 sistemas detectar` |
| `sudo acesso-restrito sistemas ajustar esus` (ou `sais`) | `.\acesso-restrito.ps1 sistemas ajustar esus` |
| `sudo acesso-restrito sistemas reverter esus` (ou `sais`) | `.\acesso-restrito.ps1 sistemas reverter esus` |

A desinstalação da proxy devolve ao original o que foi ajustado.

### Endereços

"Rede interna" são as redes liberadas em `IPS_LIBERADOS`: o IP público da Secretaria e, quando o servidor fica na Secretaria, a rede local dele. Numa VPS não há rede local da Secretaria; a rede interna é o IP público dela.

| Servidor | Endereço |
|---|---|
| Na rede da Secretaria | `http://<IP deste servidor>:8090`; no próprio servidor, `http://localhost:8090` |
| Na nuvem (VPS), Linux | Túnel SSH: `ssh -L 18091:127.0.0.1:18091 usuario@<IP do servidor>` e `http://localhost:18091` (a porta interna do painel, sem passar pela internet) |
| Na nuvem (VPS), Windows | Pelo acesso remoto, no próprio servidor: `http://localhost:8090` |

A 8090 é HTTP comum, sem certificado: serve para dentro da rede da Secretaria, sem o aviso de "certificado não confiável". Ela só aceita as redes liberadas; das outras, a conexão é fechada. **Numa VPS, não use a 8090 pela internet** (a senha passaria sem criptografia): use o túnel, o acesso remoto ou o domínio próprio abaixo.

Para abrir **de fora**, com domínio próprio e HTTPS, use o painel: **Rede e acesso** → **Acesso ao painel de fora (pela internet)**:

1. Ligue **Abrir o painel de fora**. Antes, ligue a verificação em duas etapas na sua conta (**Minha conta**): de fora, só entra quem a tem, e o painel não deixa ligar sem ela.
2. Informe o **domínio do painel** (obrigatório com o acesso de fora). Ele é só do painel, não pode ser o de um sistema, e precisa apontar para este servidor.
3. Escolha o **certificado**: Let's Encrypt (usa o e-mail da seção Certificados e precisa da porta 80 aberta) ou um certificado próprio (caminho do certificado e da chave no servidor).
4. **Salvar no rascunho**, **Aplicar agora** e **Manter**. Se você perder o acesso, tudo volta sozinho em 2 minutos.

Desligado, o painel abre só pelas redes liberadas. Um domínio que já exista continua valendo, também só para elas. O painel relê o domínio do nginx sozinho: trocar o domínio não reinicia o serviço do painel.

Pelo `.env`, o outro caminho, com o mesmo resultado:

```ini
PAINEL_DOMINIO=painel.seumunicipio.ba.gov.br   # domínio só do painel, com HTTPS (Let's Encrypt)
PAINEL_EXTERNO=1                               # de fora só entra quem tem a verificação em duas etapas
```

Depois de editar o `.env`, aplique a configuração de novo:

- **Linux:** gere e instale de novo (`./gerar.sh` e `sudo ./saida/linux/instalar.sh`, ou o `instalar-linux.sh`).
- **Windows:** menu Iniciar > Sentinela Lite > **Reaplicar configuração**.

**Instalação silenciosa, Linux sem terminal, ou atualização com o painel recém-ligado:** o instalador não mostra a chave. Gere a chave com `painel setup` (tabela acima) e abra a tela de configuração inicial. Também dá para criar o administrador direto no terminal, sem navegador:

| Linux | Windows |
|---|---|
| `sudo acesso-restrito painel criar-admin` (pergunta login e senha) ou `criar-admin --gerar` (senha provisória, trocada no primeiro acesso) | menu Iniciar > Sentinela Lite > **Painel: criar administrador** |

A chave e a senha provisória aparecem só na tela, nunca em arquivo de log.

## Variáveis

| Variável | Padrão | O que faz |
|---|---|---|
| `PAINEL` | `0` | `1` instala e liga o painel |
| `PAINEL_DOMINIO` | vazio | Domínio do painel para abrir **de fora**, com HTTPS (Let's Encrypt ou `PAINEL_SSL=arquivo` com `PAINEL_SSL_CERT`/`PAINEL_SSL_KEY`). Não pode ser o domínio de um sistema |
| `PAINEL_EXTERNO` | `0` | `0` = só a rede interna (`IPS_LIBERADOS`) abre o painel. `1` = de fora também, e aí só entra quem tem a verificação em duas etapas ligada. Com `GEOBLOQUEIO=1`, de fora só dos países permitidos |
| `PAINEL_2FA` | `0` | `1` = exige a verificação em duas etapas de todos, também na rede interna |
| `PAINEL_SESSAO_MIN` | `15` | Minutos sem uso até a sessão cair (5 a 480) |
| `PAINEL_IPINFO_TOKEN` | vazio | Opcional: token do ipinfo.io para mostrar cidade e provedor ao consultar um IP |
| `PAINEL_PORTA_REDE` | `8090` | Porta do painel na rede interna (HTTP, só `IPS_LIBERADOS`) |
| `PAINEL_PORTA` | `18091` | Porta local do serviço do painel (só em 127.0.0.1; o nginx fica na frente) |

Das variáveis `PAINEL_*`, o painel muda só as do acesso de fora: `PAINEL_EXTERNO`, `PAINEL_DOMINIO`, `PAINEL_SSL`, `PAINEL_SSL_CERT` e `PAINEL_SSL_KEY`. As outras (portas, 2FA obrigatória, tempo de sessão) só valem no `.env`, porque uma mudança errada nelas tiraria o próprio painel do ar.

## Como fica instalado

| | Linux | Windows |
|---|---|---|
| Serviço | `sentinela-painel` (systemd) | `nginx-acesso-restrito-painel` (NSSM) |
| Conta | `sentinela-painel`, própria e sem privilégio | SYSTEM |
| Python | o do sistema (3.8 ou mais novo) | embutido em `{app}\python` (oficial, SHA-256 conferido na compilação) |
| Código | `/usr/local/lib/sentinela-lite/painel` | `{app}\proxy\painel` |
| Dados (administrador, sessões, auditoria) | `/var/lib/sentinela-painel` (700) | `C:\ProgramData\nginx-acesso-restrito-ip\painel` (só administradores e SYSTEM) |
| Log | `journalctl -u sentinela-painel` | `{app}\logs\painel.log` |

**As ações.** O painel não mexe nas listas nem no nginx por conta própria. Cada ação passa pela ferramenta `acesso-restrito`, numa lista fechada.

No Linux, a conta do painel tem um `sudo` restrito em `/etc/sudoers.d/sentinela-painel`. Ele permite só estas ações:

- `liberar`, `bloquear`, `remover`, `desbloquear`;
- `falso-positivo remover`;
- `agente novo|revogar|desvincular`;
- `diagnostico` e `saude`;
- `config mostrar|situacao|aplicar|confirmar|reverter`.

Nada além disso, e nenhuma variável de ambiente passa, a não ser `AR_QUEM` (quem fez) e `AR_IP_ADMIN` (protege o IP de quem está administrando).

**O que a conta do painel lê.** Ela lê o estado dos agentes (grupo `sentinela-painel`), mas **nunca** os tokens: lê `agentes-unidades.conf`, a lista das unidades sem os tokens.

**O nginx na frente.** Com `PAINEL_DOMINIO`, o nginx publica o painel em `acesso-restrito/painel/painel.conf`, que:

- limita as tentativas no `/login` e no `/2fa`;
- bloqueia os IPs da lista geral;
- manda ao painel o IP real, se é rede interna (calculado pelo nginx, nunca o do cliente) e um **segredo** (`X-AR-Proxy`).

O painel só confia nesses cabeçalhos quando o segredo confere. Sem ele, o pedido vale como de fora.

O segredo fica:

- no Linux, em `/etc/sentinela-lite/painel-segredo`;
- no Windows, em `C:\ProgramData\nginx-acesso-restrito-ip\painel-segredo`.

Ele não muda entre reinstalações.

## Backups

Menu **Administração → Backups**. Passo a passo para quem opera: [Guia, 5.6 e 5.7](../GUIA.md#56-backups-pelo-painel-sistemas-originais-e-o-sentinela).

| Parte | Origem | Ações |
|---|---|---|
| 1. Sistemas como estavam antes do Sentinela | backup `original` de `esus/` e `sais/` (feito na primeira detecção, nunca apagado) | restaurar |
| 2. Sistemas: guardados depois | os outros backups de `esus/` e `sais/` (instalação, a pedido, antes de ajustar ou restaurar, importados) | guardar agora, restaurar |
| 3. Sentinela Lite | `sentinela/`: `.env`, `painel.env`, listas (sem o estado do momento), `extras/` e o banco do painel com a chave do 2FA | guardar agora, restaurar |
| 4. Migração | pacote `.slmig` cifrado com senha | baixar, restaurar (só da rede interna; pede a senha da conta) |

Pastas: Windows `C:\ProgramData\nginx-acesso-restrito-ip\{esus,sais,sentinela}`; Linux `/var/backups/acesso-restrito/{esus,sais,sentinela}` (só root). O Sentinela guarda os 20 backups mais recentes dele; os importados e os dos sistemas não são apagados.

Como funciona:
- **Ferramenta:** `acesso-restrito backups listar | guardar esus|sais|sentinela | restaurar esus|sais|sentinela <nome> | exportar <arq-senha> <saída> | importar <arq-senha> <pacote>`. A lógica comum fica em `scripts/sentinela-backup.py`, igual nos dois sistemas.
- **Restaurar um sistema:** usa o `esus-preparar` / `sais-preparar reverter <nome>`, que guarda o estado atual antes e espera o sistema voltar a responder.
- **Restaurar o Sentinela:** roda fora do painel (Linux: `systemd-run`; Windows: tarefa agendada `nginx-acesso-restrito-restaurar-backup`, como SYSTEM), porque a reinstalação reinicia o painel. O estado atual é guardado antes (`antes-de-restaurar`). Se a configuração não for aceita pelo nginx, tudo volta ao que era. A situação fica em `sentinela/restauracao.txt` e aparece no topo da tela.
- **Contas do painel:** a ferramenta deixa o banco em `<dados do painel>/restaurar`; o painel troca ao iniciar e guarda o anterior em `antes-de-restaurar-<data>`.
- **Pacote:** zip cifrado com PBKDF2-HMAC-SHA256 (600 mil iterações) e cifra autenticada (HMAC-SHA256 em modo contador, depois MAC), a mesma construção do segredo do 2FA. Senha errada ou arquivo alterado: recusado sem mexer em nada. Na importação, só entram caminhos esperados (nada de `..` nem caminho absoluto), até 64 MB.

## Saúde: "está operando normalmente?"

Toda tela do painel mostra uma faixa no topo:

- **verde:** "Operando normalmente";
- **amarela:** "Atenção" e o aviso;
- **vermelha:** "Fora do normal" e o problema.

Os dados vêm de `acesso-restrito saude`, uma verificação rápida e sem internet. Ela confere:

- nginx válido e rodando;
- certificados e se cada sistema responde;
- firewall, ouvinte, relógio e disco;
- lista de países;
- configuração esperando confirmação;
- o resultado do diagnóstico diário.

A esses dados o painel junta o que ele mesmo vê (agentes e configuração que voltou sozinha). A tela **Saúde do sistema** mostra cada verificação agrupada por assunto e roda o diagnóstico completo.

## Esqueceu a senha ou perdeu o celular

| | Linux | Windows (PowerShell como administrador, na pasta da instalação) |
|---|---|---|
| Senha nova (encerra as sessões) | `sudo acesso-restrito painel redefinir-senha` | `.\acesso-restrito.ps1 painel redefinir-senha` |
| Apagar a verificação em duas etapas | `sudo acesso-restrito painel redefinir-2fa` | `.\acesso-restrito.ps1 painel redefinir-2fa` |
| Liberar o login depois de muitos erros | `sudo acesso-restrito painel desbloquear` | `.\acesso-restrito.ps1 painel desbloquear` |
| Ver o administrador e a auditoria | `sudo acesso-restrito painel mostrar` | `.\acesso-restrito.ps1 painel mostrar` |

Sem o celular, também dá para entrar com um dos **códigos reserva**.
