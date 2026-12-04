# e-SUS de produção: instalar e reverter

Como a instalação prepara o e-SUS (SSL próprio, portas) com backup, e como devolver tudo ao estado original.

## Visão geral

A proxy precisa de três coisas no e-SUS do município: **sem o SSL próprio** (certmgr; quem faz o HTTPS é a proxy), **fora das portas 80/443** (passam a ser da proxy) e, opcionalmente, **escutando só em 127.0.0.1**.

**Na instalação nova, nada é alterado no e-SUS.** O instalador só **detecta** o e-SUS (e o SAIS), guarda o **backup** da configuração e mostra o que encontrou. Quem faz o ajuste é quem configura, pelo [painel](10-painel.md#e-sus-e-sais-encontrados-neste-servidor):

- **Ajustar para mim:** o ajuste acima, com backup; se o e-SUS não voltar a responder, tudo volta sozinho;
- **à mão:** o passo a passo que o painel mostra.

O painel não deixa implantar um e-SUS deste servidor que ainda ocupe a 80/443. A instalação nova grava `ESUS_PREPARAR=0`. Instalações antigas e a instalação automatizada (`/DOMINIO=` no Windows, ou um `.env` com `ESUS_PREPARAR=auto`) continuam ajustando sozinhas ao instalar.

A remoção da proxy devolve o e-SUS **exatamente ao estado anterior** (mesmos arquivos, SSL, porta e certificado), como se nada tivesse acontecido.

**O que é guardado do e-SUS** antes de qualquer mudança: `webserver/config/application.properties` e a pasta `webserver/certmgr/config` inteira (`ssl.properties`, `container.p12`, chaves). O primeiro backup é o **original** e nunca é apagado.

| | Linux | Windows |
|---|---|---|
| Pasta do e-SUS | `/opt/e-SUS/webserver` (`ESUS_DIR`) | `C:\Program Files\e-SUS\webserver` (ou a do serviço `e-SUS-PEC`) |
| Backups do e-SUS | `/var/backups/acesso-restrito/esus/` | `C:\ProgramData\nginx-acesso-restrito-ip\esus\` (sobrevive à desinstalação) |

## Antes de começar (os dois sistemas)

1. Avise os usuários: o e-SUS **reinicia** (o PEC leva de 1 a 3 minutos para voltar).
2. Faça o backup do banco do e-SUS como de costume (a proxy não mexe no banco, mas é boa prática antes de qualquer manutenção).
3. Veja o que vai mudar, **sem mudar nada**: depois de instalar, o painel mostra, no quadro do e-SUS, como ele responde hoje e o que falta. Pela linha de comando:
   - Linux: `sudo /var/backups/acesso-restrito/esus-preparar.sh verificar`
   - Windows: `powershell -ExecutionPolicy Bypass -File "C:\Program Files
ginx-acesso-restrito\proxy\scripts\esus-preparar.ps1" verificar`

## Linux

1. Instale (sem perguntas; o e-SUS não é alterado, só detectado e guardado no backup):

   ```bash
   tar -xzf sentinela-lite_v1.2.0_Linux.tar.gz
   cd sentinela-lite-1.2.0
   sudo ./instalar-linux.sh
   ```

2. No painel (o endereço aparece no fim da instalação), crie o administrador. No quadro **e-SUS PEC encontrado neste servidor**, use **Ajustar para mim** (com backup e volta automática) ou o passo a passo à mão. Depois, **Implantar o e-SUS PEC** e **Aplicar**.
3. Confira:

   ```bash
   ./testes/testar.sh esus.seumunicipio.uf.gov.br externo     # de fora
   ./testes/testar.sh esus.seumunicipio.uf.gov.br interno     # de dentro
   ```

**Sem o painel (automação):** com um `.env` pronto na pasta (seções 1 a 3, `ESUS_UPSTREAM=http://127.0.0.1:8080` e `ESUS_PREPARAR=auto`), o `sudo ./instalar-linux.sh` cadastra o e-SUS e já faz o ajuste na instalação: backup de tudo, ajuste do e-SUS com backup e a proxy. Qualquer falha desfaz tudo. Se o nginx da distribuição tiver falha conhecida, o instalador para antes de mudar qualquer coisa e indica o `sudo ./instalar-nginx-oficial.sh`.

**Reverter no Linux:**

| Quero... | Comando |
|---|---|
| Ver os backups | `sudo /var/backups/acesso-restrito/reverter.sh` e `sudo /var/backups/acesso-restrito/esus-preparar.sh listar` |
| **Tirar a proxy e voltar o e-SUS como era** (desinstalar) | `sudo acesso-restrito desinstalar`: guarda a configuração do Sentinela num backup, remove a proxy e o painel e devolve o e-SUS ao original. Instalar de novo começa do zero |
| Tirar só a proxy, deixando o painel e a configuração no lugar | `sudo /var/backups/acesso-restrito/reverter.sh --remover` |
| Rollback completo, incluindo o `/etc/nginx` inteiro de antes | `sudo /var/backups/acesso-restrito/reverter.sh --original --confirmar` |
| Tirar a proxy mas manter o e-SUS como está | `sudo acesso-restrito desinstalar --manter-esus` |
| Desfazer a desinstalação | instale de novo e rode `sudo acesso-restrito restaurar` (`--ultimo` = a última desinstalação) |
| Tudo como antes do Sentinela, com ou sem a proxy instalada | `sudo acesso-restrito restaurar --original` (sem a proxy: `sudo /var/backups/acesso-restrito/restaurar.sh --original`) |
| Voltar só o e-SUS ao original | painel → **Backups** → parte 1 → **Restaurar este**, ou `sudo /var/backups/acesso-restrito/esus-preparar.sh reverter` |
| Voltar só a configuração da proxy (ex.: depois de uma mudança errada) | `sudo /var/backups/acesso-restrito/reverter.sh --ultimo` |
| Desfazer uma reversão | o comando exato aparece na mensagem final de cada reversão |

## Windows

1. Rode `sentinela-lite_setup_v1.2.0_Windows.exe` como Administrador. Não há perguntas: o instalador guarda o estado original da máquina (firewall etc.), detecta o e-SUS e guarda o backup da configuração dele, **sem alterar nada**, e instala a proxy com o painel.
2. Ao clicar em **Concluir**, o navegador abre o painel. Crie o administrador. No quadro **e-SUS PEC encontrado neste servidor**, use **Ajustar para mim** (com backup e volta automática) ou o passo a passo à mão. Depois, **Implantar o e-SUS PEC** e **Aplicar**.
3. Confira o log: menu Iniciar → *Sentinela Lite* → *Log da instalação*. Uma cópia fica na pasta de onde o instalador foi executado (`sentinela-lite-instalacao.log`).

**Sem o painel (em lote):** `sentinela-lite_setup_v1.2.0_Windows.exe /VERYSILENT /IPS=203.0.113.10 /DOMINIO=esus.seumunicipio.uf.gov.br /EMAIL=ti@seumunicipio.uf.gov.br`. Com `/DOMINIO=`, o e-SUS já sai cadastrado e ajustado na instalação (com backup). Se algo falhar, a proxy e o e-SUS voltam ao estado anterior.

**Reverter no Windows:**

| Quero... | Como |
|---|---|
| **Tirar a proxy e voltar o e-SUS como era** (rollback completo) | menu Iniciar → *Desinstalar* (ou `C:\Program Files\nginx-acesso-restrito\nginx-acesso-restrito-desinstalar.exe`). Remove serviço, firewall e tarefas, guarda a configuração da proxy em ProgramData e **devolve o e-SUS ao original** |
| Tirar a proxy mas manter o e-SUS como está | `nginx-acesso-restrito-desinstalar.exe /MANTER_ESUS=1` |
| Voltar só o e-SUS ao original | painel → **Backups** → parte 1 → **Restaurar este**, ou `powershell -ExecutionPolicy Bypass -File "C:\Program Files\nginx-acesso-restrito\proxy\scripts\esus-preparar.ps1" reverter` |
| Voltar só a configuração da proxy | menu Iniciar → *Backups e reversão* (`reverter.ps1 -Ultimo` ou `-Backup <nome>`) |
| Desfazer a desinstalação | instale de novo (começa do zero) e rode menu Iniciar → *Restaurar backup* → *Restaurar um backup do Sentinela* (`/VERYSILENT /BACKUP=ultimo` em lote) |
| Tudo como antes do Sentinela, com ou sem a proxy instalada | *Restaurar backup* → *Voltar ao estado original* (sem a proxy: `C:\sentinela-lite-backup\restaurar-backup.exe`) |
| Firewall do Windows como era antes da 1ª instalação | `netsh advfirewall import "C:\ProgramData\nginx-acesso-restrito-ip\estado-original\firewall.wfw"` |

**Depois de reverter**, o e-SUS volta a usar o SSL próprio (certmgr) e a porta de antes. Se ele usava a porta 80/443, a proxy precisa estar removida (os comandos acima já fazem nessa ordem).

**Testado:** Linux com o e-SUS PEC 5.6.5 real com SSL próprio (formato de produção, porta 8443): instalação preparou o e-SUS e a proxy respondeu 200; `reverter.sh --remover` devolveu o e-SUS com os 4 arquivos **idênticos** (hash) e HTTPS na 8443. Windows com a estrutura do e-SUS (mesma pasta, `standalone.bat`, `certmgr`, serviço `e-SUS-PEC`) em HTTPS: instalador preparou, desinstalador devolveu os arquivos idênticos em 13 s, reinstalação seguida do restaurador preparou de novo.

## O que passa pela proxy (e-SUS PEC 5.6 e aplicativos)

Levantado no código do PEC 5.6.1, no APK do e-SUS Território 5.2.5 e num banco real, e conferido com o e-SUS 5.6.5 pela proxy como acesso externo. As respostas foram iguais às do acesso direto. A única diferença intencional é o `/reset`, que dá 404 de fora.

| Quem | Rota | Como envia | Tamanho real |
|---|---|---|---|
| PEC no navegador | `/`, `/static/...`, `/api/graphql`, `/api/auth/...`, `/atmosphere/...` | GraphQL sempre `POST` JSON | pequeno |
| e-SUS Território / app ACS / AD | `/services` (antigos: `/esus/services`) | Thrift JSON (`application/x-thrift`), **uma ficha por requisição**, tempo limite de 60 s no app | ficha ACS de até 3,4 KB (média de 300 a 700 B); cerca de 6 KB por requisição no pior caso |
| Anexo de exame (PDF/JPEG/PNG) | `/api/atendimento/anexarArquivo` | multipart | **o PEC recusa a partir de 5 MB** (front e backend); o maior real visto foi 4,5 MB |
| Importações (fichas zip, cidadão, Bolsa Família, CNES) | `/api/transmissao/importarFichas`, `/api/importarcidadao`, `/api/bolsa-familia/importar`, `/api/cnes/` | multipart | o PEC só tem o limite geral de 5 GB; o maior lote real foi de 19 mil fichas (14 MB descompactados) |
| Painel de chamadas, mapa territorial, recebimento CDS, integrações | `/api/painel-chamadas/...`, `/api/mapaTiles`, `/api/v1/recebimento/ficha`... | REST | pequeno |

- **Limite de envio:** `ESUS_LIMITE_ENVIO`, padrão e recomendado `50m`. Nunca use menos de `6m`, porque quebra o anexo de exames. Aumente só se uma importação receber erro 413.
- **Onde o anexo é gravado:** na pasta configurada no próprio PEC (`ANEXOARQUIVOSDIRETORIO`), que pode ser um NAS mapeado. Quem grava é o servidor do PEC, pela rede interna, então a proxy não participa dessa etapa.
- **Tablets Android antigos:** o app aceita Android 5.0 ou mais novo. Os tablets com Android abaixo do 10 não têm TLS 1.3, então não use `TLS_PROTOCOLOS=TLSv1.3` sozinho. O app nunca ignora erro de certificado: use certificado válido (o Let's Encrypt é o padrão).
- **Upload maior que 16 KB:** o nginx grava o envio num arquivo temporário antes de repassá-lo, e isso funciona com o confinamento do serviço no Linux.
