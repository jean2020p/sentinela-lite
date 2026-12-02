# Histórico de versões

O número segue `MAIOR.MENOR.CORREÇÃO`: **MENOR** traz melhorias e correções sem obrigar a refazer a configuração; **MAIOR** avisa que algo muda na forma de configurar.

**Como atualizar:** baixe a versão nova na página [Releases](https://github.com/jean2020p/sentinela-lite/releases). No Windows, execute o instalador novo por cima. No Linux, descompacte, copie o `.env` da pasta antiga para a nova e rode `sudo ./instalar-linux.sh` respondendo **S** (veja o [Guia, 5.1](docs/GUIA.md#51-atualizar-para-uma-versão-nova)).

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
