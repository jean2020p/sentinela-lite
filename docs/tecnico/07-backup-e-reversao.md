# Backup e reversão

O que entra no backup, onde fica (duas cópias) e como voltar a qualquer estado anterior.

## Como funciona o backup

**Toda instalação é reversível.** Antes de mudar qualquer coisa, o instalador guarda o estado de **tudo** que a proxy altera. Se qualquer passo falhar, ele volta sozinho a esse estado.

Os backups ficam em **dois lugares permanentes**: a pasta protegida do sistema e uma cópia à vista, para o caso de alguém apagar uma delas. No Windows, se o `ProgramData` tiver sido apagado, o instalador encontra o backup na área de trabalho e devolve tudo, inclusive o estado original da máquina e o backup original do e-SUS. As duas cópias contêm as chaves dos certificados: não compartilhe.

| | Linux | Windows |
|---|---|---|
| O que entra no backup | configuração (`/etc/nginx/acesso-restrito`), página/ACME, arquivo de include, serviços e timer do systemd, confinamento, configuração do apt | `conf\nginx.conf`, `conf\acesso-restrito\`, `html\acme`, `ssl\`, `recarregar-nginx.bat` |
| Onde ficam | `/var/backups/acesso-restrito/` (os 15 mais recentes) | `C:\Program Files\nginx-acesso-restrito\backup-acesso-restrito\` (os 15 mais recentes) + o `nginx.conf` original de fábrica; estado original da máquina e backup do e-SUS em `C:\ProgramData\nginx-acesso-restrito-ip\` |
| Segunda cópia | `/etc/sentinela-lite-backup/` (root, 700), atualizada a cada instalação, reversão e desinstalação, com os scripts (`restaurar.sh`, `desinstalar.sh`, `reverter.sh`) e um `LEIA-ME.txt` | `C:\sentinela-lite-backup\` (só SYSTEM e Administradores; `scripts\espelhar-backups.ps1`), atualizada a cada instalação, mudança de configuração (inclusive pelo painel) e desinstalação, com o `restaurar-backup.exe`, `configuracao-da-proxy\` e um `LEIA-ME.txt`. Uma pasta com esse nome que não seja dos Administradores, ou que seja uma junção, é posta de lado (`.suspeito-*`) e recriada. Fica de fora só o que está em uso (banco do painel e segredo da proxy), que já está consistente nos backups do Sentinela |
| Listar | `sudo /var/backups/acesso-restrito/reverter.sh` | `.\reverter.ps1` |
| Voltar ao estado antes da última instalação | `sudo .../reverter.sh --ultimo` | `.\reverter.ps1 -Ultimo` |
| Voltar a um backup específico | `sudo .../reverter.sh <nome>` | `.\reverter.ps1 -Backup <nome>` |
| Remover a proxy por completo | `sudo .../reverter.sh --remover` (tira também firewall, confinamento, timer e atualização automática) | `.\reverter.ps1 -Remover` (volta o `nginx.conf` original e tira a regra de firewall e a tarefa de atualização) |

## Versões: atualização, reversão e downgrade

Cada componente grava a versão instalada num `versao.env` (`COMPONENTE`, `VERSAO`, `VERSAO_ANTERIOR`, `INSTALACAO` = `nova` | `atualizacao` | `reinstalacao` | `downgrade`, `INSTALADO_EM`) e acrescenta uma linha no `versao-historico.log` a cada instalação, atualização, reversão e remoção. Os caminhos estão no [Guia, 5.1](../GUIA.md#51-atualizar-para-uma-versão-nova). O diagnóstico mostra a versão na primeira linha.

| | Reversão (rollback) | Downgrade |
|---|---|---|
| O que é | Voltar o servidor ao estado de um backup | Instalar de propósito o pacote de uma versão mais antiga |
| Quando | Algo deu errado: automática quando a instalação falha; manual com `reverter` | A versão nova tem um problema crítico e é preciso voltar o **programa** |
| Bloqueada? | **Nunca** | Sim, a menos que seja pedida: `PERMITIR_DOWNGRADE=1` (Linux) ou `/PERMITIRDOWNGRADE=1` (Windows e agente Windows) |
| A versão registrada | **Linux:** volta junto (a pasta inteira, com os scripts e o `versao.env`, vem do backup; backup da 1.0.0 = sem `versao.env` = 1.0.0). **Windows:** volta a configuração; o programa e a versão seguem os mesmos | Passa a ser a versão instalada, com `INSTALACAO=downgrade` |
| No histórico | `rollback` (manual), `rollback-automatico` (instalação falhou) | `downgrade` |

Depois de uma reversão, instalar de novo a versão mais nova funciona normalmente (é uma atualização).

**Estado original da máquina (antes da primeira instalação), guardado uma única vez e nunca apagado:**

| | Linux (`/var/backups/acesso-restrito/estado-original`) | Windows (`C:\ProgramData\nginx-acesso-restrito-ip\estado-original`) |
|---|---|---|
| O que guarda | `/etc/nginx` inteiro, regras nftables/iptables, serviços, portas em uso, repositórios e pacotes do nginx | Política completa do Firewall do Windows (`netsh advfirewall export`), serviços, tarefas agendadas e portas em uso |
| Quando | 1ª execução do `instalar.sh` ou do `instalar-nginx-oficial.sh` (antes de trocar o nginx) | 1ª execução do instalador gráfico |
| Voltar a ele | `sudo .../reverter.sh --original --confirmar`: remove a proxy e devolve o `/etc/nginx` **inteiro** (pede confirmação porque desfaz também mudanças feitas depois em outros sites; essas ficam no backup de segurança) | Firewall: `netsh advfirewall import firewall.wfw` |

**Desinstalar e desfazer a desinstalação (Windows e Linux, o mesmo comportamento):**

| | Linux | Windows |
|---|---|---|
| Desinstalar | `sudo acesso-restrito desinstalar` (ou `/var/backups/acesso-restrito/desinstalar.sh`; `--sim` sem perguntar, `--manter-esus`) | menu Iniciar → *Desinstalar* (`/MANTER_ESUS=1`) |
| O que fica guardado | backup do Sentinela `AAAAMMDD-HHMMSS-desinstalacao` em `/var/backups/acesso-restrito/sentinela/` (`.env`, `painel.env`, zonas, bloqueios, páginas próprias, contas do painel) | `C:\ProgramData\nginx-acesso-restrito-ip\backup-desinstalacao-*` (`.env`, `painel.env`, configuração, contas do painel em `painel-dados`, certificados, backups) |
| Instalar de novo | começa do zero: `.env` mínimo, nenhum sistema, configuração inicial com chave de instalação nova. O `.env` da pasta do pacote vira `.env.desinstalado-*` | começa do zero, como a primeira instalação |
| Restaurador, linha 1: estado original (com ou sem a proxy) | `sudo acesso-restrito restaurar --original` (sem a proxy: `/var/backups/acesso-restrito/restaurar.sh --original`): `desinstalar.sh --original` (= `reverter.sh --original --confirmar`: `/etc/nginx` inteiro, e-SUS e SAIS ao original). Se o nginx foi instalado pelo Sentinela, não há `/etc/nginx` de antes: remove a proxy e o nginx continua instalado | *Restaurar backup* → *Voltar ao estado original* (`/VERYSILENT /ORIGINAL=1`; sem a proxy, `C:\sentinela-lite-backup\restaurar-backup.exe`): roda o desinstalador, volta o e-SUS e o SAIS ainda ajustados e importa `estado-original\firewall.wfw` (a política atual fica em `firewall-antes-de-voltar-*.wfw`) |
| Restaurador, linha 2: backup do Sentinela (só com a proxy instalada) | `sudo acesso-restrito restaurar` (lista e pergunta) ou `restaurar --ultimo`/`<nome>` | *Restaurar backup* → *Restaurar um backup do Sentinela* (`/VERYSILENT /BACKUP=ultimo` ou `<nome>`; `.\acesso-restrito.ps1 restaurar [--ultimo]`) |
| Reparar sem perder nada | `sudo ./instalar-linux.sh` de novo (acha a instalação existente e usa a configuração em uso) | instalador de novo por cima: **reinstalar / reparar** |

O restaurador guarda o estado atual antes (`antes-de-restaurar`), restaura, reaplica e volta sozinho se a configuração não subir. Os backups de desinstalação nunca são descartados pela limpeza automática (que guarda os 20 backups do Sentinela mais recentes). Uma instalação nova que encontra restos de uma desinstalação da 1.2.0 (que deixava a configuração e as contas do painel no lugar) os guarda primeiro num backup de desinstalação. `reverter.sh --remover` (Linux) continua tirando só a proxy; a reinstalação depois dele também começa do zero (`RESTAURAR_DADOS=1` traz as zonas e os bloqueios guardados por ele).

- **A própria reversão faz backup antes**: dá para desfazer uma reversão (o nome aparece na mensagem final).
- Se o nginx não aceitar o estado revertido, o script volta ao estado anterior sozinho.
- **Certificados não voltam no tempo**: ao reverter, os certificados atuais são mantidos (exceto em `--remover`).
- Trava de segurança: a reversão se recusa a apagar pastas do sistema (ex.: `CONF_DIR=/etc/nginx` por engano).
- Fora do escopo do backup: os pacotes instalados (`nginx` oficial, `unattended-upgrades`). A troca do nginx da distribuição pelo oficial tem backup próprio de `/etc/nginx` em `/var/backups/nginx-antes-oficial-*`.
