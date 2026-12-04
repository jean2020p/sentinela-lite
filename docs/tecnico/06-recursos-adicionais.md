# Recursos adicionais

Zonas de segurança, agentes das UBS, firewall restrito, proxy fechada no firewall e autodiagnóstico.

## Configurações adicionais (opcionais)

O foco da proxy é **proteger a rota `/reset` do e-SUS**, e é só isso que a instalação padrão faz. Os recursos abaixo são **extras, desligados por padrão**. Ligue cada um só quando precisar, depois que a proteção do `/reset` estiver funcionando.

**Por que ligar:** eles reduzem a **superfície de ataque** e protegem além do `/reset`.

| Configuração | Quem alcança o quê |
|---|---|
| Padrão | Qualquer pessoa na internet chega ao e-SUS; só o `/reset` fica restrito |
| Com as **zonas de segurança** | O e-SUS inteiro só responde às redes confiáveis: a Secretaria, a rede local e as unidades cadastradas ou com agente. Para o resto da internet, o e-SUS nem aparece (a página de bloqueio genérica responde no lugar) |
| Com o **firewall restrito** | O **servidor inteiro** (acesso remoto, banco de dados, compartilhamentos, qualquer porta) só aceita as redes confiáveis; de fora, só as portas 80/443 da proxy |
| Com a **proxy fechada no firewall** | Nem as portas 80/443 ficam abertas: **o sistema só é acessível dentro das redes confiáveis e nas unidades onde o agente está instalado e ativo**. Quem está fora nem abre conexão com o sistema |

Um atacante na internet não consegue explorar uma falha num sistema que ele nem alcança. Isso vale para vulnerabilidades **já conhecidas** e para as **ainda desconhecidas** (dia zero). Leia também os [limites da proteção](08-seguranca.md#limites-da-proteção-leia).

| Recurso | O que faz | Quando usar | Variável no `.env` | Instalador do Windows |
|---|---|---|---|---|
| **1. Zonas de segurança** | O e-SUS **inteiro** só abre para a rede interna e para os IPs das unidades cadastradas | Unidades com IP fixo e e-SUS que não precisa abrir para qualquer lugar | `ESUS_ZONAS=TODAS` | opção "Zonas de segurança" (`/ZONAS=1`) |
| **2. Agentes das UBS** | Unidades com IP dinâmico informam sozinhas o IP novo; a proxy atualiza a entrada da unidade | Junto com as zonas, quando o provedor troca o IP das unidades | `OUVINTE=1` | opção "Agentes das UBS" (`/AGENTES=1`) |
| **3. Firewall restrito** | A máquina inteira (acesso remoto, banco, compartilhamentos) só aceita as redes confiáveis; de fora, só 80/443 | Servidor exposto à internet que deve ser fechado para tudo, menos a proxy | `FIREWALL_RESTRITO=1` + `IPS_GESTAO` | opção "Firewall restrito" (`/FIREWALL=1 /GESTAO=<IP>`) |
| **4. Proxy fechada no firewall** | Também as portas 80/443 só aceitam as redes confiáveis e as unidades com agente ativo; o sinal dos agentes passa para uma porta própria (8443) | Quando o sistema deve existir **só** para a rede interna e as UBS com agente | `FIREWALL_PROXY_RESTRITA=1` (exige o 1, o 2 e o 3) | opção "Proxy fechada no firewall" (`/PROXYRESTRITA=1 /GESTAO=<IP>`) |

**Atenção às zonas:** com elas ligadas e nenhuma unidade cadastrada, **só a rede interna acessa o e-SUS**. Cadastre as unidades ou instale os agentes logo em seguida.

**Ligar ou desligar depois da instalação** (vale para todos):

| | Linux | Windows |
|---|---|---|
| 1. Editar | `nano .env` (na pasta do projeto) | menu Iniciar → **Alterar configuração**, seção 5 (marque ou desmarque). Para variáveis sem campo na janela: **Configuração avançada (.env)** |
| 2. Aplicar | `sudo ./instalar-linux.sh` (usa o `.env` da pasta) | na janela, **Salvar e aplicar**. Depois de editar o `.env` à mão: **Reaplicar configuração** |
| 3. Conferir | `sudo acesso-restrito diagnostico` | menu Iniciar → **Verificar se está tudo certo** |

Toda aplicação tem backup e reversão automáticos (veja [Backup e reversão](07-backup-e-reversao.md#como-funciona-o-backup)). Para desligar um recurso, volte a variável para o valor padrão e aplique de novo.

## 1. Zonas de segurança e bloqueio de IPs

**Ligar:** `ESUS_ZONAS=TODAS` no `.env` (ou a lista das zonas, ex.: `UBS_CENTRO,UBS_RURAL`). No Windows, marque a opção no instalador. **Bloquear IPs funciona sempre**, mesmo com as zonas desligadas.

Além da rede interna (`IPS_LIBERADOS`, que libera o `/reset`), dá para restringir o **sistema inteiro** a zonas de IPs públicos, por exemplo as unidades de saúde com IP fixo, e **bloquear** IPs.

| Peça | Como funciona |
|---|---|
| **Zona** | Nome + IPs/faixas (ex.: `UBS_CENTRO` → `200.10.20.30`, `200.10.21.0/24`) |
| **Sistema com zonas** | No `.env`: `ESUS_ZONAS=UBS_CENTRO,UBS_RURAL` (só a rede interna e essas zonas chegam ao sistema), `TODAS` (qualquer zona cadastrada) ou vazio (**acesso livre**, padrão) |
| **Bloqueado** | Nunca acessa nenhum sistema, **nem de dentro de uma zona ou da rede interna**. Na porta 80, a conexão é fechada sem resposta |
| **Quem fica de fora** | Recebe a mesma página genérica (404 com ID), sem pista de que existe uma zona |

**Ferramenta de cadastro** (menu interativo ou comandos):

| | Linux | Windows |
|---|---|---|
| Abrir o menu | `sudo acesso-restrito` | dois cliques em `C:\Program Files\nginx-acesso-restrito\acesso-restrito.bat` (ou menu Iniciar → *Zonas e bloqueios de IP*) |
| Consultar um IP | `sudo acesso-restrito consultar 200.10.20.30` | `acesso-restrito.bat consultar 200.10.20.30` |
| Liberar numa zona (exceção) | `sudo acesso-restrito liberar 200.10.20.30 UBS_CENTRO link da UBS` | `acesso-restrito.bat liberar ...` |
| Bloquear | `sudo acesso-restrito bloquear 198.51.100.7 tentativas no /reset` | `acesso-restrito.bat bloquear ...` |
| Bloquear por um tempo | `sudo acesso-restrito bloquear 198.51.100.7 varredura --expira 7d` (`30m`, `24h`, `7d`) | idem |
| Ver os bloqueios | `sudo acesso-restrito bloqueios` (quem bloqueou, quando, validade, motivo) | `acesso-restrito.bat bloqueios` |
| Desbloquear | `sudo acesso-restrito desbloquear 198.51.100.7` | idem |
| Remover / listar | `remover <IP>` (tira da zona e do bloqueio) / `listar` | idem |

- A **consulta** mostra se o IP está bloqueado, em que zona e rede ele cai e **quais sistemas ele acessa** (e por quê).
- Toda alteração é **validada** (IP/faixa, nome da zona; recusa `/0` e o próprio servidor), guarda as listas anteriores em `listas/historico/` (50 últimas), roda `nginx -t` e aplica; se o nginx recusar, **as listas voltam sozinhas**. Fica registrada em `listas/alteracoes.log` (data, usuário, ação, IP, motivo).
- As listas (`listas/zonas.conf` e `listas/bloqueados.conf`) **não são recriadas** pelo gerador nem pelo instalador: reinstalar ou atualizar mantém os IPs cadastrados. Entram nos backups e na reversão.
- Aplicar uma mudança **recarrega o nginx sem derrubar ninguém** (reload gracioso). No Windows, o serviço roda como LocalService e o Windows nega o `nginx -s reload` para outras contas. Por isso a recarga passa pela tarefa agendada `nginx-acesso-restrito-recarregar`, que roda com a mesma conta. Se a tarefa faltar, o serviço é reiniciado (1 a 2 s). O `recarregar-nginx.bat` (usado também pelo win-acme ao renovar o certificado) faz o mesmo.
- As rotas próprias do servidor (`extras/`) também passam pelas zonas e bloqueios.
- Bloqueio com validade (`--expira`, e todo bloqueio automático) sai sozinho quando vence: o ouvinte confere a cada minuto e o diagnóstico diário também.

### Bloqueio automático de robôs

Com os [agentes](#2-agentes-das-ubs-ip-dinâmico-sem-acumular-exceções) ligados (`OUVINTE=1`), o ouvinte **bloqueia sozinho** o IP que erra a rota dos agentes **20 vezes em 10 minutos**: unidade que não existe, assinatura inválida ou sinal repetido. É o comportamento de um robô varrendo o servidor. O bloqueio vale por **24 horas** e depois sai sozinho.

| Nunca é bloqueado sozinho | Por quê |
|---|---|
| O IP atual de um agente, as zonas e a rede interna/gestão | Cortaria uma unidade inteira ou a equipe de TI. Esses só se bloqueiam à mão, com confirmação |
| O próprio servidor, os sistemas protegidos e a Cloudflare | Mesma proteção contra autobloqueio do comando `bloquear` |
| Um IP já revertido como falso positivo | Veja abaixo |
| Agente com relógio errado, token em outra máquina ou IP divergente | São sinais de um agente de verdade com problema, não de robô; aparecem como **Problema** em `acesso-restrito agentes` |

No máximo 30 bloqueios automáticos por hora: um ataque vindo de muitos IPs não enche a lista. Cada bloqueio fica em `listas/agentes.log` e em `agentes-eventos.jsonl` (`BLOQUEADO_AUTO`). Quando o IP é protegido, o registro é `AUTOBLOQUEIO_RECUSADO`, com o motivo.

**Foi engano (falso positivo)?**

```bash
sudo acesso-restrito bloqueios                                   # lista: os automáticos aparecem com "automático" e a validade
sudo acesso-restrito desbloquear 200.10.20.30 --falso-positivo   # desbloqueia e o automático não pega mais esse IP
sudo acesso-restrito falso-positivo listar                       # IPs que o automático ignora
sudo acesso-restrito falso-positivo remover 200.10.20.30         # volta a valer o automático para ele
```

No Windows, os mesmos comandos com `acesso-restrito.bat`, ou a opção **9** do menu. O bloqueio **manual** continua funcionando para um falso positivo: a lista só vale para o automático.

| Variável | Padrão | Descrição |
|---|---|---|
| `AUTOBLOQUEIO` | `1` | `0` desliga o bloqueio automático (os eventos continuam registrados) |
| `AUTOBLOQUEIO_LIMITE` | `20` | Tentativas suspeitas em 10 min até o bloqueio (5 a 1000) |
| `AUTOBLOQUEIO_HORAS` | `24` | Validade do bloqueio em horas (`0` = até alguém desbloquear) |

## 2. Agentes das UBS: IP dinâmico sem acumular exceções

**Ligar:** `OUVINTE=1` **e** as zonas (`ESUS_ZONAS=TODAS`). No Windows, marque a opção no instalador.

Muitas unidades têm IP público **dinâmico**, que o provedor troca sem aviso. O **agente** é um programa pequeno instalado num computador da UBS. Ele informa à proxy o IP público da unidade, e a proxy **atualiza a entrada daquela unidade**. Assim a lista nunca acumula IPs antigos. Liga com `OUVINTE=1` no `.env` (desligado por padrão). Para o sistema aceitar as unidades, use `ESUS_ZONAS=TODAS` ou a lista das unidades.

| Situação | O que acontece |
|---|---|
| IP **igual** ao atual | Só renova a validade. O nginx não é tocado e nada vai para o log |
| IP **novo ou mudou** | A entrada da unidade é **substituída**, o nginx recarrega sem derrubar conexões e o log registra `NOVO` ou `MUDOU` |
| Agente percebe a troca | Envia **na hora**: ele confere a cada minuto e, sem mudança, só confirma a cada 5 min |
| Sem sinal por 30 min (`AGENTE_EXPIRA`) | O IP sai da lista (`EXPIROU`) |
| Outro computador com o mesmo token | Recusado e registrado (`ALERTA`). Para trocar o PC da unidade: `agente desvincular` |

**Segurança do sinal:**
- cada unidade tem o **seu token**, e o sinal é assinado (HMAC-SHA256);
- a proxy só aceita sinais dentro de uma janela de 5 min, rejeita sinais repetidos (anti-replay), compara a assinatura em tempo constante e limita requisições por IP;
- o IP registrado é o de **origem da conexão**, não o que o agente diz;
- falhas recebem a mesma página 404 genérica;
- o IP é consultado na própria proxy (`/__ar/ip`), sem sites de terceiros.

**Identidade da máquina:**
- o agente gera um ID a partir do serial da placa-mãe (quando confiável) e do MachineGuid (Windows) ou machine-id (Linux), sem usar o MAC;
- o ID é calculado **uma vez** e guardado;
- a cada execução, o agente confere se continua no mesmo computador: uma pasta copiada para outro PC não envia sinais.

| | Máquina principal: Linux | Máquina principal: Windows |
|---|---|---|
| Criar o token da unidade | `sudo acesso-restrito agente novo UBS_CENTRO` | `acesso-restrito.bat agente novo UBS_CENTRO` |
| Ver as unidades (IP, último sinal, máquina) | `sudo acesso-restrito agente listar` | `acesso-restrito.bat agente listar` |
| Trocar o computador da unidade | `sudo acesso-restrito agente desvincular UBS_CENTRO` | `acesso-restrito.bat agente desvincular UBS_CENTRO` |
| Revogar (o IP sai na hora) | `sudo acesso-restrito agente revogar UBS_CENTRO` | `acesso-restrito.bat agente revogar UBS_CENTRO` |
| Log das unidades | `listas/agentes.log` | `conf\acesso-restrito\listas\agentes.log` |

**Instalar o agente na UBS** (o `agente novo` mostra o comando pronto):

```bash
# Windows: instalador gráfico (pede servidor, unidade e token) ou silencioso
sentinela-lite-agente_setup_v<versão>_Windows.exe /VERYSILENT /SERVIDOR=https://esus.seumunicipio.uf.gov.br /UNIDADE=UBS_CENTRO /TOKEN=<token>
# Linux
tar -xzf sentinela-lite-agente_v<versão>_Linux.tar.gz && cd sentinela-lite-agente-<versão>   # pacote da página Releases
sudo ./instalar-agente.sh https://esus.seumunicipio.uf.gov.br UBS_CENTRO <token>
# remover: sudo ./instalar-agente.sh --remover
```

Com a [proxy fechada no firewall](#4-proxy-fechada-no-firewall-o-sistema-só-existe-para-as-redes-confiáveis-e-as-ubs-com-agente) ligada, o servidor leva a porta dos agentes: `https://esus.seumunicipio.uf.gov.br:8443`.

### Hora oficial de Brasília (não depende do relógio da máquina)

O sinal do agente vale por 5 minutos. Por isso a proxy e os agentes **não confiam no relógio da máquina**: eles consultam a hora na internet em 4 fontes, **Google, Microsoft, Cloudflare e NTP.br** (a hora legal do Brasil, do Observatório Nacional), e usam a mediana das que concordam entre si (pelo menos 2, até 10 s de diferença).

| Onde | Quando consulta | Sem as fontes |
|---|---|---|
| Proxy (ouvinte dos agentes e painel) | ao iniciar e a cada 6 h, em segundo plano | usa o relógio da máquina |
| Agente da UBS | a cada 6 h, e de novo se o servidor recusar um sinal | usa a hora do servidor Sentinela; sem ela, o relógio da máquina |

- **O relógio do sistema não é alterado.** A diferença é compensada só dentro do Sentinela. Com o relógio adiantado ou atrasado, os sinais continuam valendo.
- **Datas sempre no horário de Brasília (UTC-3)**, qualquer que seja o fuso configurado na máquina. Isso vale para o painel, os logs dos agentes e as listas.
- O instalador e o diagnóstico conferem o relógio pela hora oficial, e não pelo serviço de horário do Windows: o W32Time pode estar parado com a hora certa. Diferença de até 2 min é **OK**. Acima disso, aparece um **AVISO** para acertar a hora da máquina, porque outros programas dependem dela.

### Portas que precisam estar liberadas para o agente funcionar

O agente só **faz** conexões (HTTPS, TCP), nunca recebe. Na UBS não é preciso abrir porta de entrada; no servidor, a porta do sinal precisa chegar da internet.

| Modo | Porta do sinal | No servidor (entrada, vinda da internet) | Na UBS (saída) |
|---|---|---|---|
| Agentes (recurso 2), com ou sem o firewall restrito | **443** (`https://<domínio>`) | TCP 443 liberada no roteador ou firewall de borda/nuvem | TCP 443 para o servidor (normalmente já liberada) |
| Com a proxy fechada no firewall (recurso 4) | **`PORTA_AGENTES`**, padrão **8443** (`https://<domínio>:8443`) | TCP `PORTA_AGENTES` liberada no roteador ou firewall de borda/nuvem. O Sentinela Lite já a libera no firewall do próprio servidor | TCP `PORTA_AGENTES` para o servidor. Redes com firewall de saída restrito (alguns provedores e órgãos) precisam liberá-la |

- O agente consulta o próprio IP e manda o sinal **pela mesma porta** (`/__ar/ip` e `/__ar/sinal`). Não há outra porta nem site de terceiros envolvido.
- A porta 80 não é usada pelo agente. Ela só serve à renovação do certificado Let's Encrypt.
- Para conferir da UBS: o atalho **"Verificar conexão com o e-SUS"** testa a comunicação e mostra o erro se a porta estiver fechada. Também dá para abrir `https://<domínio>:8443/__ar/ip` no navegador: deve mostrar o IP público da unidade.
- Para usar outra porta no lugar da 8443, veja [Trocar a porta dos agentes](#trocar-a-porta-dos-agentes).

**Botão de emergência:** o instalador cria na área de trabalho o atalho **"Verificar conexão com o e-SUS"**. No Linux, ele fica no menu ou no comando `verificar-conexao-esus`. Depois de uma queda de energia ou reinício, dois cliques fazem o agente:
1. conferir a comunicação com o servidor;
2. ver se o IP mudou;
3. enviar na hora;
4. mostrar o resultado.

Qualquer usuário pode usar o atalho sem ver o token.

## 3. Firewall restrito às redes confiáveis

**Ligar:** `FIREWALL_RESTRITO=1` **e** `IPS_GESTAO=<IP fixo da TI>`. No Windows, marque a opção no instalador; ele pede os IPs da TI. Sem `IPS_GESTAO`, o firewall restrito **não é aplicado**, para você não perder o acesso remoto.

Com o firewall restrito ligado, **quem não está numa rede confiável não chega a nada na máquina**: acesso remoto (SSH, Área de Trabalho Remota), WinRM, banco, compartilhamentos, qualquer porta. Só as portas públicas da proxy continuam abertas (`PORTAS_PUBLICAS`, padrão `80,443`), porque os agentes e o Let's Encrypt passam por elas, e o nginx as protege.

- **Redes confiáveis:** `IPS_LIBERADOS` + zonas manuais (`listas/zonas.conf`) + `IPS_GESTAO`, que é obrigatório e deve conter o IP fixo da TI.
- **Unidades dos agentes não entram no firewall:** o IP que um agente informa vale só para o nginx (portas 80/443). Assim, um token vazado ou uma UBS atrás de CGNAT (IP compartilhado com outros clientes do provedor) não abre o acesso remoto nem o banco. Se uma UBS precisar de outra porta, cadastre a rede dela como zona manual.
- **O que não muda:** a saída da máquina (o servidor continua falando com os centralizadores), o ping e as conexões já abertas.
- **Linux:** uma tabela nftables própria, `inet ar_redes`.
- **Windows:** regras de **bloqueio** para todo endereço fora das redes confiáveis. No Firewall do Windows o bloqueio vence a liberação. Para valer, o Firewall do Windows precisa estar **ligado**; o diagnóstico avisa se não estiver.
- **Proteção contra se trancar fora:** aplicar manualmente é recusado se a sua sessão remota atual ficaria de fora.

Quando você altera as zonas manuais, o firewall é atualizado junto.

**Comandos:**

```bash
sudo /etc/nginx/acesso-restrito/redes-confiaveis.sh status | testar <IP> | aplicar | abrir   # Linux
.\redes-confiaveis.ps1 status | testar <IP> | aplicar | abrir                                 # Windows (na pasta do nginx)
```

O `abrir` é a **emergência**: remove a restrição na hora.

## 4. Proxy fechada no firewall: o sistema só existe para as redes confiáveis e as UBS com agente

> **Com este recurso ligado, o e-SUS só fica acessível dentro das redes confiáveis e nas unidades de saúde onde você instalou o agente e ele está ativo.** Qualquer outro lugar da internet nem consegue abrir conexão com o sistema: não recebe página, certificado ou resposta alguma.

**Ligar:** `FIREWALL_PROXY_RESTRITA=1`, junto com as zonas (`ESUS_ZONAS=TODAS`), os agentes (`OUVINTE=1`) e o firewall restrito (`FIREWALL_RESTRITO=1` + `IPS_GESTAO`). No Windows, marque **"Proxy fechada no firewall"** no instalador: ele liga as outras três e pede os IPs da TI. Desligado por padrão.

**O que muda em relação ao firewall restrito (recurso 3):**

| Porta | Firewall restrito | + Proxy fechada no firewall |
|---|---|---|
| 443 (o sistema) | aberta para qualquer rede; o nginx responde 404 a quem está fora | só **redes confiáveis** e o **IP atual de cada unidade com agente ativo** |
| 80 | aberta para qualquer rede | aberta só se algum domínio usa Let's Encrypt (a renovação do certificado depende dela); ela só valida o certificado ou redireciona para a 443, que continua fechada |
| `PORTA_AGENTES` (padrão 8443) | não existe | **aberta para qualquer rede**, mas só responde ao sinal assinado dos agentes e ao "qual é o meu IP". Não serve o sistema: qualquer outro pedido tem a conexão fechada sem resposta |
| Demais portas (acesso remoto, banco...) | só redes confiáveis | só redes confiáveis (o IP das unidades **nunca** entra aqui) |

**Como funciona:**
1. O agente da UBS manda o sinal assinado pela `PORTA_AGENTES` (`https://<domínio>:8443`), a única porta que um IP novo consegue alcançar.
2. O ouvinte confere a assinatura e põe o IP da unidade na zona dinâmica do nginx **e** no firewall, só para as portas 80/443.
3. A partir daí, os computadores daquela UBS acessam o e-SUS normalmente, por `https://<domínio>`.
4. Se o provedor trocar o IP, o agente percebe em até 1 minuto e avisa: o IP antigo sai e o novo entra.
5. Sem sinal por `AGENTE_EXPIRA` (30 min), ou com o agente revogado, o IP sai do firewall. Conexões já abertas não caem.

**Atenção:**
- **Agentes já instalados precisam do endereço novo**, com a porta: `https://<domínio>:8443`. O `agente novo` já mostra o comando certo. Um agente com o endereço antigo só funciona enquanto o IP da unidade não mudar.
- **Libere a `PORTA_AGENTES` no firewall da rede** (roteador, firewall de borda ou do provedor de nuvem), se houver um na frente do servidor. Sem isso, nenhum agente consegue avisar o IP. Detalhes em [Portas que precisam estar liberadas](#portas-que-precisam-estar-liberadas-para-o-agente-funcionar); para usar outra porta, [Trocar a porta dos agentes](#trocar-a-porta-dos-agentes).
- **Profissional fora da UBS** (em casa, de celular na rua) não acessa. Isso é o objetivo do recurso. Para uma exceção pontual, cadastre o IP como zona manual.
- **UBS atrás de CGNAT:** o IP público é dividido com outros clientes do provedor. Esses clientes passam a alcançar a 443, e só ela. Lá o nginx ainda aplica as zonas, o `/reset` restrito e a página genérica. O acesso remoto e o banco continuam fechados para eles.
- **Não funciona com a Cloudflare** (`USAR_CLOUDFLARE=1`): o firewall veria só os IPs da Cloudflare. O gerador recusa essa combinação.
- **Emergência:** o `redes-confiaveis abrir` remove toda a restrição, inclusive esta.

### Trocar a porta dos agentes

A 8443 é só o padrão. Use outra porta quando a 8443 já estiver em uso no servidor, quando o firewall da rede só liberar determinadas portas ou por política da instituição.

| | Como |
|---|---|
| **Windows (depois de instalado)** | Menu Iniciar → **Alterar configuração** → campo **"Porta dos agentes"** (seção 5) → **Salvar e aplicar** |
| **Windows (instalação silenciosa)** | `/PROXYRESTRITA=1 /PORTAAGENTES=9443` |
| **Linux** | No `.env`, `PORTA_AGENTES=9443`, e aplique com `sudo ./instalar-linux.sh` (usa o `.env` da pasta) |

- Vale qualquer porta de 1 a 65535, **menos** 80, 443, `OUVINTE_PORTA` (18090) e `INSPECAO_PORTA` (18089). O gerador recusa essas.
- Ao aplicar, o nginx passa a escutar na porta nova e o firewall do servidor troca a liberação da porta antiga pela nova, sozinhos.
- **O que você precisa fazer à mão:**
  1. liberar a porta nova no roteador ou firewall de borda/nuvem (e fechar a antiga);
  2. **reapontar os agentes** já instalados para `https://<domínio>:<porta nova>`, reinstalando o agente com o endereço novo. O `agente novo` já mostra o comando com a porta configurada. Até isso ser feito, os agentes continuam mandando o sinal para a porta antiga e deixam de ser atualizados quando o IP da unidade mudar.

**Conferir:** `redes-confiaveis.sh status` (Linux) ou `.\redes-confiaveis.ps1 status` (Windows) lista as redes confiáveis e as unidades com agente ativo. O `testar <IP>` diz se um IP chega à máquina toda, só à proxy (unidade com agente) ou a nada.

## Autodiagnóstico: as rotinas conseguem rodar?

A máquina principal e o agente conferem sozinhos se tudo consegue funcionar. Eles **avisam e registram** quando algo falha.

| Onde | O que confere | Onde registra |
|---|---|---|
| **Máquina principal** (`acesso-restrito diagnostico`: diário e na instalação) | <ul><li>`nginx -t` e serviço no ar</li><li>CVEs do nginx</li><li>certificado vencendo (avisa com 30 dias; erro com 15)</li><li>sistema atrás da proxy responde</li><li>porta interna fechada</li><li>ouvinte no ar</li><li>firewall restrito ativo</li><li>relógio sincronizado (os sinais dependem dele)</li><li>espaço em disco</li><li>Windows: Firewall ligado, recarga graciosa, antivírus (Defender) e política de execução imposta por GPO</li></ul> | <ul><li>Linux: `/var/log/nginx-acesso-restrito-diagnostico.log` + journal</li><li>Windows: `logs\diagnostico.txt` + Log de Eventos (*Aplicativo*, origem `nginx-acesso-restrito`)</li></ul> |
| **Agente** (na instalação; Windows: `agente-ubs.ps1 -Diagnostico`) | <ul><li>configuração</li><li>identidade (não foi copiado de outro PC)</li><li>política de execução</li><li>HTTPS até o servidor</li><li>relógio comparado com o do servidor</li><li>sinal aceito</li><li>tarefa agendada rodando</li><li>antivírus não bloqueou os arquivos</li></ul> | <ul><li>Windows: Log de Eventos (origem `nginx-acesso-restrito-agente`)</li><li>Linux: `/var/log/nginx-acesso-restrito-agente.log`</li></ul> |
