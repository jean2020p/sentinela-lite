# Histórico de versões

O número segue `MAIOR.MENOR.CORREÇÃO`: **MENOR** traz melhorias e correções sem obrigar a refazer a configuração; **MAIOR** avisa que algo muda na forma de configurar.

**Como atualizar:** baixe a versão nova na página [Releases](https://github.com/jean2020p/sentinela-lite/releases). No Windows, execute o instalador novo por cima. No Linux, descompacte e rode `sudo ./instalar-linux.sh` na pasta nova: ele encontra a instalação existente e usa a configuração em uso (vindo da 1.1.0, copie antes o `.env` da pasta antiga) (veja o [Guia, 5.1](docs/GUIA.md#51-atualizar-para-uma-versão-nova)).

## 1.2.1 (dezembro de 2026)

Correção da reinstalação e restaurador novo, no Windows e no Linux, com o mesmo comportamento. Quem usa a 1.2.0 atualiza por cima e mantém tudo.

**Correção**
- **Instalar depois de desinstalar agora começa do zero**, como a primeira instalação: sem sistema cadastrado, com a configuração inicial e uma chave de instalação nova. Na 1.2.0, a reinstalação mantinha as contas do painel e parte da configuração, mesmo escolhendo não restaurar. Uma instalação nova que encontra restos de uma desinstalação da 1.2.0 os guarda num backup antes, sem apagar nada.

**Novidades**
- **Restaurador (novo), com duas linhas:** **voltar ao estado original** (tudo como antes do Sentinela, com ou sem a proxy instalada) e **restaurar um backup do Sentinela** (a configuração da proxy, por exemplo a de antes de uma desinstalação; só com a proxy instalada, e sem ela avisa para instalar primeiro). No Windows é um assistente próprio (menu Iniciar → **Restaurar backup**, também avulso em Releases); no Linux, `sudo acesso-restrito restaurar`. Guarda o estado atual antes de mudar qualquer coisa. O instalador não pergunta mais se quer restaurar.
- **Desinstalador no Linux (novo):** `sudo acesso-restrito desinstalar`, como o do Windows. Guarda a configuração (com as contas do painel) num backup, remove a proxy e o painel e devolve o e-SUS e o SAIS ao original.
- **Reinstalar por cima (reparar)** troca só os arquivos do programa: configuração, certificados e backups ficam como estão. No Linux, o instalador também reconhece a instalação existente quando o pacote novo está em outra pasta.
- **Segunda cópia dos backups num lugar fixo:** `C:\sentinela-lite-backup` no Windows (antes, a área de trabalho) e `/etc/sentinela-lite-backup` no Linux (antes, a pasta pessoal). Só administrador/root abre; leva também o restaurador, que funciona sem a proxy. Uma pasta com esse nome plantada por outro usuário é posta de lado.
- Os backups das desinstalações nunca são descartados pela limpeza automática.

## 1.2.0 (dezembro de 2026)

A configuração passa a ser feita **pelo navegador**, no painel administrativo. O instalador só instala e confere o servidor; o resto é feito com cliques. Quem já usa a 1.1.0 atualiza por cima e mantém a configuração (o `.env` continua valendo); na atualização, o painel é ligado (abre só pela rede interna; `PAINEL=0` no `.env` desliga).

**Painel administrativo (novo)** — passeio pelas telas: [Conhecendo o painel](docs/PAINEL.md)
- **Configuração inicial pelo navegador:** no fim da instalação abre a tela para criar o administrador, com uma chave de uso único (24 horas). Logo depois, o painel pergunta pelo HTTPS do painel com domínio próprio (habilitar agora ou deixar para depois). Se a chave vencer, o painel explica como gerar outra: no Windows, o atalho **Painel: nova chave de instalação** gera e já abre a tela preenchida.
- **Implantar um sistema:** mostra o e-SUS e o SAIS encontrados no servidor, o backup e o que falta para ficarem atrás da proxy. **Ajustar para mim** faz o ajuste com backup e volta sozinho se o sistema não responder; também há o passo a passo para fazer à mão.
- **Dois caminhos de configuração, com o mesmo resultado:** pelo painel ou pelo `.env`. Vale a última alteração, feita por qualquer um dos dois. Ao aplicar o `.env`, o que mudou nele deixa de ser sobreposto pelo painel, e a janela **Alterar configuração** (Windows) mostra o que está valendo de fato. Ela também deixou de exigir o domínio do e-SUS (a instalação nova começa sem nenhum sistema).
- **Toda a configuração em telas:** hosts, clientes, rede e acesso, recursos e página de bloqueio (com prévia). As mudanças vão para um rascunho, e a tela **Aplicar** mostra o antes e o depois. Mudança que pode cortar o acesso volta sozinha se não for confirmada em 2 minutos. As 30 últimas aplicações podem ser desfeitas.
- **Acesso ao painel de fora**, em **Rede e acesso**: ligado como os outros recursos, com domínio próprio obrigatório e HTTPS (Let's Encrypt ou certificado próprio). De fora, só entra quem tem a verificação em duas etapas, e o painel não deixa ligar sem ela. Trocar o domínio não reinicia o painel.
- **Dia a dia:** visão geral, consultar IP, exceções, bloqueios (com validade), agentes das UBS (criar, revogar, trocar de computador), importar e exportar listas (JSON, texto, CSV).
- **Monitoramento:** faixa "operando normalmente" em todas as telas, saúde do sistema, origem dos acessos por país e registros.
- **Backups (novo):** em partes separadas, o e-SUS e o SAIS **como estavam antes do Sentinela** (original), as configurações guardadas depois e o próprio Sentinela, cada um com **Restaurar**. O **pacote de migração** leva tudo, cifrado com senha, para outro servidor.
- **Segurança do painel:** login com espera progressiva, verificação em duas etapas (com códigos reserva), sessões com tempo de inatividade, CSRF e CSP, auditoria que não pode ser alterada, acesso de fora só com duas etapas, e páginas públicas sem pistas (sem versão nem servidor). O painel roda numa conta própria e age pela ferramenta com permissões restritas.

**Instalação**
- **Instaladores sem perguntas**, no Windows e no Linux. A instalação nova não mexe no e-SUS nem nas portas 80/443: o nginx sobe só com o painel (rede interna, porta 8090). A proteção passa a valer quando o primeiro sistema é aplicado no painel. Instalação automatizada continua possível (`/DOMINIO=...` no Windows; `.env` pronto no Linux).
- O instalador **detecta o e-SUS e o SAIS**, guarda o backup da configuração deles e diz o que foi encontrado, **sem alterar nada**.
- **Verificação prévia** ampliada: portas do painel (8090 e 18091) livres ou do próprio Sentinela, Python 3.8 com os módulos do painel e `sudo` no Linux. O e-SUS ou o SAIS nas portas 80/443 não impedem mais a instalação.
- Windows: o **log da instalação** e o **acesso ao painel** (endereço e chave) ficam também na pasta de onde o instalador foi executado, legíveis sem administrador.

**Hora oficial de Brasília (novo)**
- A proxy e os agentes não dependem mais do relógio da máquina. Eles consultam a hora em Google, Microsoft, Cloudflare e NTP.br e usam a mediana das fontes que concordam. A diferença é compensada só dentro do Sentinela, sem mexer no relógio do sistema.
- As datas aparecem sempre no horário de Brasília, qualquer que seja o fuso da máquina.
- A verificação do relógio usa a hora oficial. Acabou o aviso falso com o serviço de horário do Windows desativado e a hora certa.

**Proteção**
- **Clientes isolados:** vários municípios no mesmo servidor, cada um com as suas zonas, bloqueios e agentes.
- **Bloqueio por país** (`GEOBLOQUEIO`), pelas listas oficiais de faixas de IP, atualizadas todo dia.
- **Bloqueio automático de robôs** na rota dos agentes, com validade e reversão de falso positivo, e proteção contra bloquear a si mesmo.
- **Porta externa por sistema** e **limite de envio por sistema** (`<SISTEMA>_LIMITE_ENVIO`).
- Agentes: botão **Testar** antes de instalar, versão do agente no servidor, eventos e situação de cada unidade.
- O endereço `::1` (IPv6 local) vale como `127.0.0.1`.

**Documentação**
- [Conhecendo o painel](docs/PAINEL.md), com as telas.
- Guia atualizado: instalação sem perguntas, configuração inicial, backups e migração (5.6 e 5.7).
- [Referência de comandos](docs/tecnico/11-comandos.md).

## 1.1.0 (dezembro de 2026)

Correções de segurança e melhorias herdadas das contribuições de **@weesrnp** (PRs #1 a #6), conferidas na esteira automática e em homologação com o e-SUS PEC 5.6.5 real.

**Segurança**
- **`/reset` com parâmetro de matriz** (`/;x/reset`, `/x/..;/reset`, `/.;/reset`): na 1.0.0 esses caminhos passavam pela proxy, porque o servidor Java ignora o trecho com `;`. O e-SUS 5.6.5 recusava sozinho (erro 400), mas a proteção não pode depender disso. Agora a própria proxy bloqueia (#4).
- **`<SISTEMA>_ZONAS` só com separadores** (ex.: `ESUS_ZONAS=,;`): a 1.0.0 aceitava e gerava uma regra que **liberava o sistema para qualquer IP**. Agora a configuração é recusada com uma mensagem clara (#5).
- **Windows, backup na área de trabalho:** não copia mais o keystore do e-SUS (`certmgr-config`, `.p12`, `.pfx`, `.jks`) (#6).
- **Windows, permissões:** usuários comuns não leem mais o `.env` nem os logs; o nginx só lê as listas de rede, não os tokens dos agentes (#6).
- **Windows, agentes:** revogar uma unidade no mesmo instante em que chega um sinal dela não devolve mais o IP; gravação dos arquivos com trava e substituição atômica, como no Linux (#2).
- **`PORTA_AGENTES`** aceita só portas de 10 a 65535, sem zero na frente (`99999` quebrava o nginx; `0080` virava a porta 80).

**Verificação prévia (novo)**
- Os instaladores (proxy e agente, Linux e Windows) **conferem a máquina antes de mudar qualquer coisa**. Se faltar algo que impeça a proteção de funcionar, **param sem ter alterado nada** (nem instalado pacote) e dizem o que falta e como resolver.
- Conferidos: administrador/root, versão do Windows e 64 bits, PowerShell 5.1, .NET 4.6.2, PowerShell sem modo restrito, **política de grupo bloqueando scripts** (pega mesmo quando o PowerShell nem consegue rodar), comandos e serviços do Windows (firewall, tarefas), systemd, bash e python3, comandos necessários (os que faltam e o gerenciador de pacotes instala são listados), **portas 80/443 usadas por outro programa** (IIS, Apache...; o e-SUS e a própria proxy são reconhecidos), portas internas, configuração atual do nginx já com erro, **SELinux** sem a liberação para o e-SUS, espaço e gravação em disco, relógio e internet, e-SUS respondendo e domínio resolvendo.
- Também pode ser rodada à parte, sem instalar: `sudo ./scripts/verificar-requisitos.sh` (Linux).

**Controle de versão (novo)**
- Proxy e agente, no Linux e no Windows, gravam a **versão instalada** (`versao.env`) e um **histórico** (`versao-historico.log`). O instalador diz se é instalação nova, **atualização da versão X para a Y** ou reinstalação, e o diagnóstico mostra a versão.
- **Downgrade só de propósito:** instalar uma versão mais antiga por cima de uma mais nova é recusado, a menos que seja pedido (`PERMITIR_DOWNGRADE=1` no Linux, `/PERMITIRDOWNGRADE=1` no Windows), para o caso de um problema crítico na versão nova.
- **Reversão (rollback) continua sempre liberada.** No Linux, a versão registrada volta junto com o backup, e reinstalar a versão nova depois funciona normalmente. Reversões manuais e automáticas ficam no histórico.

**Correções**
- **Instalação guiada no Linux (`instalar-linux.sh`):** a 1.0.0 recusava o endereço interno do e-SUS, até o padrão `http://127.0.0.1:8080`, e a **instalação nova parava** com "endereço interno inválido". Quem já tinha um `.env` e respondia **S** não era afetado. Encontrado pelo teste novo que instala a partir do pacote, como na documentação.
- **Instalação no Linux que "dava certo" sem aplicar nada:** o `systemctl reload nginx` não avisa quando o nginx no ar recusa a configuração nova (ex.: `PORTA_AGENTES` trocada para uma porta já ocupada, ou certificado num caminho que o nginx confinado não enxerga). Ele seguia com a configuração antiga, e a instalação dizia "OK". Agora a instalação confere se o nginx aplicou a configuração; se não aplicou, mostra o erro e desfaz tudo.
- **Agente da UBS no Windows parava ao ser atualizado ou reinstalado:** a proteção da pasta aplicava regras de pasta também a cada arquivo já existente, e os arquivos ficavam sem permissão nenhuma (nem o SYSTEM lia o token). O instalador terminava "sem erro", a tarefa agendada não era criada e a unidade deixava de mandar sinal. Na instalação nova não acontecia (a pasta estava vazia). Corrigido; ao atualizar para a 1.1.0, o agente conserta sozinho os arquivos que já tinham ficado assim. Encontrado no teste completo em Windows real.
- **Firewall restrito (Linux):** a trava que impede se trancar fora do servidor agora acha a sessão SSH também quando o comando roda pelo `sudo`, que apaga o `SSH_CLIENT` (#1).
- **Atualização automática do nginx (Windows):** se o nginx novo não subir, volta o executável anterior e sobe o serviço de novo, em vez de deixar a proxy fora do ar; espera o processo antigo soltar o arquivo (#3).
- `agente novo` aponta para a página Releases em vez de citar uma versão fixa do instalador do agente.

**Testes automáticos**
- O Linux instala a partir do **pacote `.tar.gz`** com o instalador guiado, como na documentação; o Windows roda a mesma lista de ataques do `testes/testar.sh`.
- Novos cenários: variações do `/reset`, token copiado para outra máquina, revogação durante sinais, permissões dos segredos, instalador do agente Linux, trava anti-bloqueio de SSH, troca da porta dos agentes, atualização do nginx com o serviço no ar.
- A paridade confere que cada configuração inválida é recusada **pelo motivo certo**.
- `instalador-linux/empacotar.sh` gera os pacotes da página Releases.

## 1.0.0 (novembro de 2026)

Primeira versão pública.
