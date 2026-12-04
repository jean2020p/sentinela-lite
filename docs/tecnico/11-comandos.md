# Referência de comandos

Tudo o que o painel faz também pode ser feito pela linha de comando. Isso serve para automação, para acesso remoto sem navegador e para quando o painel estiver fora do ar.

| | Como chamar |
|---|---|
| **Linux** | `sudo acesso-restrito <comando>` |
| **Windows** | PowerShell como administrador, na pasta da instalação (`C:\Program Files\nginx-acesso-restrito`): `.\acesso-restrito.ps1 <comando>`. Os atalhos do menu Iniciar → **Sentinela Lite** fazem o mesmo. |

Sem comando, abre um **menu interativo**. Toda alteração nas listas guarda as listas anteriores, roda `nginx -t` e só então recarrega o nginx. Se algo falhar, as listas voltam. Cada alteração fica registrada (quem, quando, o quê).

## Consultar e listar

| Comando | O que faz |
|---|---|
| `consultar <IP>` | O IP está bloqueado? Em qual zona? Acessa quais sistemas? |
| `listar` | Zonas, bloqueios e sistemas |
| `bloqueios` | Bloqueios com quem, quando e validade (manuais e automáticos) |
| `agentes` | Situação de cada agente das UBS (último sinal, IP, versão, máquina) |

## Liberar e bloquear

| Comando | O que faz |
|---|---|
| `liberar <IP\|faixa> <ZONA> [comentário]` | Exceção: coloca o IP numa zona |
| `bloquear <IP\|faixa> [motivo] [--expira 24h]` | Bloqueia (vale mais que zona e rede interna). Validade: `30m`, `24h`, `7d`; sem ela, permanente |
| `remover <IP\|faixa> [--so-zona]` | Tira o IP das zonas e dos bloqueios. Com `--so-zona`, só da zona |
| `desbloquear <IP\|faixa> [--falso-positivo]` | Tira do bloqueio. Com `--falso-positivo`, o bloqueio automático não pega mais esse IP |
| `falso-positivo listar\|remover <IP>` | A lista de IPs que o bloqueio automático ignora |

Com vários clientes (`CLIENTES` no `.env`), `--cliente <C>` faz `liberar`, `bloquear`, `desbloquear`, `remover` e `agente` agirem só no cliente C.

## Agentes das UBS

| Comando | O que faz |
|---|---|
| `agente novo <UNIDADE>` | Cria o token da unidade (mostrado uma vez) |
| `agente listar` | Situação de cada agente |
| `agente revogar <UNIDADE>` | Corta o acesso da unidade na hora |
| `agente desvincular <UNIDADE>` | A UBS trocou de computador: o próximo sinal vincula a máquina nova |

## Diagnóstico

| Comando | O que faz |
|---|---|
| `diagnostico` | Confere se tudo consegue rodar: nginx, certificados, sistemas, firewall, agentes, relógio (hora oficial) e disco. Também roda sozinho todo dia |
| `saude` | Versão rápida, sem internet (a faixa "operando normalmente" do painel) |

## e-SUS e SAIS deste servidor

| Comando | O que faz |
|---|---|
| `sistemas detectar [--backup]` | Onde estão, como rodam e o que falta para ficarem atrás da proxy. Só lê; com `--backup`, guarda a configuração |
| `sistemas ajustar esus\|sais` | Deixa o sistema pronto para a proxy, com backup e volta automática se ele não responder |
| `sistemas reverter esus\|sais` | Volta o sistema à configuração original |

## Backups e migração

| Comando | O que faz |
|---|---|
| `backups listar` | Backups do e-SUS, do SAIS (o `original` é como estavam antes do Sentinela) e do Sentinela |
| `backups guardar esus\|sais\|sentinela` | Guarda a configuração atual |
| `backups restaurar esus\|sais\|sentinela <nome>` | Restaura um backup. O estado atual é guardado antes |
| `backups exportar <arquivo-com-a-senha> <pacote.slmig>` | Pacote de migração, cifrado com a senha do arquivo |
| `backups importar <arquivo-com-a-senha> <pacote.slmig>` | Restaura um pacote de outro servidor |

A senha vai num arquivo, para não aparecer na lista de processos nem no histórico do terminal. Apague o arquivo depois.

## Painel administrativo

| Comando | O que faz |
|---|---|
| `painel setup` | Gera uma chave de instalação nova, válida por 24 horas (cria o administrador pelo navegador, em `/setup`). Use quando a anterior venceu. No Windows, o atalho **Painel: nova chave de instalação** faz o mesmo e abre o navegador |
| `painel criar-admin` | Cria o administrador pelo terminal |
| `painel redefinir-senha [--gerar]` | Senha nova para o administrador. Com `--gerar`, uma senha provisória, trocada no primeiro acesso |
| `painel redefinir-2fa` | Desliga a verificação em duas etapas (perdeu o celular) |
| `painel desbloquear` | Libera a conta depois de muitas tentativas erradas |
| `painel mostrar` | Login, 2FA e situação da conta |
| `painel conferir-auditoria` | Confere se o registro de auditoria foi alterado |

## Configuração (usado pelo painel)

| Comando | O que faz |
|---|---|
| `config mostrar` | Valores atuais do que o painel configura |
| `config situacao` | Há configuração esperando confirmação? |
| `config aplicar <arquivo> [--confirmar-em <segundos>]` | Aplica uma configuração nova. Com `--confirmar-em`, ela volta sozinha se não for confirmada a tempo |
| `config confirmar <id>` / `config reverter <id>` | Mantém ou desfaz uma aplicação |

## Outros scripts

| Linux | Windows | O que faz |
|---|---|---|
| `sudo /var/backups/acesso-restrito/reverter.sh` | menu Iniciar → **Backups e reversão** | Lista os backups da proxy e volta a um deles (`--ultimo`, `--remover`) |
| `sudo acesso-restrito restaurar --original [--sim]` | menu Iniciar → **Restaurar backup** → *Voltar ao estado original* (ou `.\acesso-restrito.ps1 restaurar --original --sim`) | Restaurador, linha 1: tudo como antes do Sentinela, com ou sem a proxy (sem ela: `/var/backups/acesso-restrito/restaurar.sh` ou `C:\sentinela-lite-backup\restaurar-backup.exe`) |
| `sudo acesso-restrito restaurar [--ultimo\|<nome>]` | menu Iniciar → **Restaurar backup** (ou `.\acesso-restrito.ps1 restaurar [--ultimo\|<nome>]`) | Restaurador, linha 2: volta a configuração do Sentinela a um backup (o de uma desinstalação ou outro), guardando o estado atual antes. Só com a proxy instalada |
| `sudo acesso-restrito desinstalar [--sim] [--manter-esus]` | menu Iniciar → **Desinstalar** (ou `.\acesso-restrito.ps1 desinstalar [--sim] [--manter-esus]`) | Guarda a configuração num backup e remove tudo; instalar de novo começa do zero |
| `sudo ./scripts/verificar-requisitos.sh` | `verificar-requisitos.ps1` | Verificação prévia, sem instalar nada |
| `sudo ./instalar-nginx-oficial.sh` | `atualizar-nginx.ps1` | Troca o nginx pelo oficial, ou atualiza |
