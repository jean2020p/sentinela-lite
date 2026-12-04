# Guia passo a passo do Sentinela Lite

Este guia é para quem **não é especialista**. No Windows tudo é feito com cliques; no Linux, com um comando por tarefa. O instalador já traz tudo de que precisa: não é preciso baixar nem instalar mais nada.

**O que o Sentinela Lite faz:** fica na frente do e-SUS e bloqueia a tela **`/reset`**, que permite trocar o administrador do sistema, para quem está fora da Secretaria de Saúde. O resto do e-SUS continua funcionando normalmente para os profissionais, de qualquer lugar.

**E pode proteger mais:** com os [recursos adicionais](#parte-4-recursos-adicionais-opcionais), o e-SUS, ou o servidor inteiro, só fica acessível pelas redes da instituição. Quem está fora não alcança o sistema, e isso diminui o risco de ataques contra falhas conhecidas e ainda desconhecidas.

> **Importante:** nenhuma proteção é total. O Sentinela Lite não protege contra ataques vindos de **dentro** das redes liberadas (Secretaria, rede local, unidades cadastradas). Mantenha o e-SUS e o Windows ou Linux atualizados, o antivírus ligado e os backups em dia. Veja os [limites da proteção](tecnico/08-seguranca.md#limites-da-proteção-leia).

## Índice

**Parte 1. Instalar**
- [1.1 Separar as informações antes de instalar](#11-separar-as-informações-antes-de-instalar)
- [1.2 Instalar no Windows](#12-instalar-no-windows)
- [1.3 Instalar no Linux](#13-instalar-no-linux)
- [1.4 Configuração inicial no navegador](#14-configuração-inicial-no-navegador)
- [1.5 O que acontece com o e-SUS](#15-o-que-acontece-com-o-e-sus)

**Parte 2. Conferir e usar no dia a dia**
- [2.1 Conferir se a proteção está funcionando](#21-conferir-se-a-proteção-está-funcionando)
- [2.2 Ver se está tudo certo](#22-ver-se-está-tudo-certo)
- [2.3 Mudar a configuração (IPs, domínio, e-mail...)](#23-mudar-a-configuração-ips-domínio-e-mail)
- [2.4 Bloquear ou desbloquear um IP](#24-bloquear-ou-desbloquear-um-ip)
- [2.5 Um usuário foi bloqueado e informou um ID](#25-um-usuário-foi-bloqueado-e-informou-um-id)

**Parte 3. Certificado HTTPS**
- [3.1 O navegador mostra "não seguro"](#31-o-navegador-mostra-não-seguro)

**Parte 4. Recursos adicionais (opcionais)**
- [4.1 Para que servem e como ligar](#41-para-que-servem-e-como-ligar)
- [4.2 Zonas: liberar o e-SUS só para as unidades](#42-zonas-liberar-o-e-sus-só-para-as-unidades)
- [4.3 Agentes: unidades cujo IP muda sozinho](#43-agentes-unidades-cujo-ip-muda-sozinho)
- [4.4 Firewall restrito: fechar o servidor inteiro](#44-firewall-restrito-fechar-o-servidor-inteiro)
- [4.5 Proxy fechada no firewall: o e-SUS só para as redes confiáveis e as UBS com agente](#45-proxy-fechada-no-firewall-o-e-sus-só-para-as-redes-confiáveis-e-as-ubs-com-agente)

**Parte 5. Manutenção**
- [5.1 Atualizar para uma versão nova](#51-atualizar-para-uma-versão-nova)
- [5.2 Voltar uma configuração anterior](#52-voltar-uma-configuração-anterior)
- [5.3 Onde ficam os backups](#53-onde-ficam-os-backups)
- [5.4 Desinstalar e devolver o e-SUS como era](#54-desinstalar-e-devolver-o-e-sus-como-era)
- [5.5 Restaurar: o estado original ou um backup do Sentinela](#55-restaurar-o-estado-original-ou-um-backup-do-sentinela)
- [5.6 Backups pelo painel: sistemas originais e o Sentinela](#56-backups-pelo-painel-sistemas-originais-e-o-sentinela)
- [5.7 Migrar para outro servidor](#57-migrar-para-outro-servidor)

**Parte 6. [Problemas comuns](#parte-6-problemas-comuns)**

---

## Parte 1. Instalar

O instalador **só instala**: não faz nenhuma pergunta e **não mexe no e-SUS**. Depois, no navegador, você cria o administrador e cadastra o e-SUS pelo **painel administrativo**. É só ao aplicar esse cadastro que a proteção passa a valer.

### 1.1 Separar as informações antes de instalar

O painel vai pedir, depois de instalar:

| Informação | Exemplo | Como conseguir |
|---|---|---|
| **IP público da Secretaria** | `203.0.113.10` | Num computador da Secretaria, abra o site <https://ifconfig.me>. O número que aparece é o IP |
| **Endereço do e-SUS (domínio)** | `esus.seumunicipio.uf.gov.br` | É o endereço que os profissionais digitam no navegador. Se não souber, pergunte a quem cuida do site ou do domínio da Prefeitura |
| **E-mail** | `ti@seumunicipio.uf.gov.br` | Recebe os avisos do certificado de segurança (cadeado do navegador) |

Antes de cadastrar o e-SUS no painel, confira:

- [ ] O endereço do e-SUS (domínio) já leva a este servidor. Se o e-SUS já é acessado de fora por esse endereço, está certo.
- [ ] As **portas 80 e 443** do servidor estão liberadas para a internet. Elas costumam ser liberadas no roteador da Secretaria pela empresa de internet ou pela TI. Se depois for ligar a [proxy fechada no firewall](#45-proxy-fechada-no-firewall-o-e-sus-só-para-as-redes-confiáveis-e-as-ubs-com-agente), libere também a porta dos agentes (**8443**).
- [ ] Os usuários foram avisados: ao aplicar o cadastro, o e-SUS **reinicia** (de 1 a 3 minutos).
- [ ] O backup do banco do e-SUS foi feito, como de costume. O Sentinela Lite não mexe no banco, mas é boa prática antes de qualquer manutenção.
- [ ] Você está num usuário **Administrador** do computador.

**O instalador confere a máquina antes de mudar qualquer coisa.** Se faltar algo que impeça a proteção de funcionar, ele **para sem ter mexido em nada** e mostra o que falta e como resolver. Exemplos: porta 80/443 usada por outro programa (IIS, Apache), Windows ou PowerShell antigos, política de grupo bloqueando scripts, systemd ausente no Linux, SELinux sem a liberação para o e-SUS. Os itens marcados como **aviso** não impedem, mas merecem atenção (ex.: relógio sem sincronização). Para conferir um servidor **antes** de instalar, sem mudar nada:

| | Comando (na pasta do pacote ou de onde está o instalador) |
|---|---|
| **Windows** | Basta **abrir o instalador**: a conferência roda antes da primeira tela e, com impedimento, ele explica e fecha sem instalar. O relatório fica em `%TEMP%\sentinela-lite-requisitos.txt`. Depois de instalado: `powershell -ExecutionPolicy Bypass -File "C:\Program Files\nginx-acesso-restrito\proxy\scripts\verificar-requisitos.ps1"` |
| **Linux** | `sudo ./scripts/verificar-requisitos.sh` |

### 1.2 Instalar no Windows

1. Baixe o arquivo **`sentinela-lite_setup_v1.2.1_Windows.exe`** na página **Releases** do repositório.
2. Clique com o botão direito no arquivo e escolha **Executar como administrador**.
3. Aceite os **Termos** e clique em **Instalar**. Não há outras perguntas.
4. A última tela mostra o que o instalador **encontrou** (e-SUS, SAIS), o **backup** feito da configuração deles (nada é alterado), o **endereço da configuração inicial** e a **chave de instalação**. Deixe marcado **"Abrir o painel para criar o administrador"** e clique em **Concluir**: o navegador abre a tela da [seção 1.4](#14-configuração-inicial-no-navegador). Num servidor na nuvem (VPS), faça a instalação pela Área de Trabalho Remota: o navegador abre no próprio servidor.

O instalador cria o serviço, as regras de firewall e as tarefas automáticas, e deixa a atualização automática e a conferência diária ligadas. Se o **Firewall do Windows estiver desligado**, ele avisa e oferece ligar: responda **Sim**.

**Depois de instalar**, tudo fica no menu Iniciar → **Sentinela Lite**:

| Atalho | Para quê |
|---|---|
| **Painel administrativo** | Abre o painel no navegador (`http://localhost:8090`) |
| **Painel: nova chave de instalação** | Gera outra chave da configuração inicial (vale 24 horas) e abre a tela no navegador |
| **Painel: criar administrador** | Cria o administrador pelo terminal, sem navegador |
| **Alterar configuração** | Mudar IPs, domínio, e-mail, recursos adicionais e porta dos agentes, numa janela |
| **Configuração avançada (.env)** | Editar à mão as variáveis que não têm campo na janela (depois, use **Reaplicar configuração**) |
| **Verificar se está tudo certo** | Confere tudo e diz o que corrigir |
| **Emitir certificado HTTPS** | Emite o certificado de novo, se ele não saiu ao aplicar |
| **Zonas e bloqueios de IP** | Menu para bloquear IPs, liberar unidades e criar agentes |
| **Backups e reversão** | Voltar uma configuração anterior |
| **Log da instalação** | O que aconteceu na última instalação ou alteração |
| **Restaurar backup** | Volta ao estado original (tudo como antes do Sentinela) ou a um backup do Sentinela (5.5) |
| **Desinstalar** | Remove e devolve o e-SUS como era |

A pasta **`C:\sentinela-lite-backup`** é a segunda cópia dos backups (só administradores abrem). Não apague e não compartilhe.

**Instalação em lote (sem nenhuma tela):** `sentinela-lite_setup_v1.2.1_Windows.exe /VERYSILENT`. Com `/DOMINIO=` (e `/IPS=`, `/EMAIL=`), o e-SUS já sai cadastrado, sem passar pelo painel. Detalhes em [Instalação no Windows](tecnico/04-instalacao-windows.md).

### 1.3 Instalar no Linux

Funciona em Ubuntu, Debian e AlmaLinux.

1. Baixe o **`sentinela-lite_v1.2.1_Linux.tar.gz`** na página **Releases** do repositório e descompacte no servidor:

   ```bash
   tar -xzf sentinela-lite_v1.2.1_Linux.tar.gz
   cd sentinela-lite-1.2.1
   ```

   Ou, com o `git`: `git clone https://github.com/jean2020p/sentinela-lite.git && cd sentinela-lite`.

2. Rode o instalador. Ele não faz perguntas:

   ```bash
   sudo ./instalar-linux.sh
   ```

O instalador **primeiro confere o servidor** (sem mudar nada; se faltar algo que impeça, para ali e diz o que fazer). Depois instala o que faltar (nginx oficial, certbot, python3) e sobe o painel. No fim, mostra:

- o que encontrou neste servidor (e-SUS, SAIS) e o backup feito da configuração deles; nada é alterado;
- o **endereço da configuração inicial** para servidor **na rede da Secretaria**, para abrir num computador dessa rede, por exemplo `http://192.168.0.10:8090/setup#chave=...`;
- para servidor **na nuvem (VPS)**, o comando do **túnel SSH**: rode no seu computador e abra `http://localhost:18091/setup#chave=...`. O painel continua fechado para a internet;
- a **chave de instalação**.

Abra esse endereço e siga a [seção 1.4](#14-configuração-inicial-no-navegador).

**Não apague a pasta descompactada:** a configuração inicial (`.env`) fica nela.

### 1.4 Configuração inicial no navegador

1. **Administrador.** A tela "Configuração inicial" já vem com a chave de instalação preenchida. Escolha o login e a senha e clique em **Criar administrador e entrar**. No Windows, o endereço e a chave ficam também no arquivo `sentinela-lite-painel-acesso.txt`, na pasta de onde o instalador foi executado.

   ![Configuração inicial](imagens/painel/01-configuracao-inicial.png)

2. **HTTPS do painel (opcional).** Em seguida, o painel pergunta se ele deve abrir com **HTTPS e domínio próprio**:
   - **Habilitar e continuar:** informe o domínio do painel (só dele, apontando para este servidor) e o e-mail do certificado. Marque **Abrir também de fora** se o painel precisar abrir pela internet (servidor na nuvem, equipe em casa). De fora, só entra quem tem a verificação em duas etapas; sem ela na sua conta, o acesso de fora fica para depois.
   - **Deixar para depois:** o painel segue só pelas redes liberadas. Dá para habilitar a qualquer momento em **Rede e acesso**.

   ![HTTPS do painel](imagens/painel/21-https-do-painel.png)

3. **O que foi encontrado neste servidor.** O painel abre a tela **Implantar o primeiro sistema**: "Nenhum sistema configurado ainda" e, se o e-SUS ou o SAIS estiverem nesta máquina, um quadro para cada um. O quadro mostra onde ele está, como responde hoje, o **backup** da configuração feito na instalação e **o que falta** para ele ficar atrás da proteção. Nada foi alterado até aqui. Se faltar algo (por exemplo, o e-SUS com HTTPS próprio na porta 443), escolha:
   - **Ajustar para mim**: o painel faz o ajuste, com backup. O e-SUS reinicia (de 1 a 3 minutos); se ele não voltar a responder, tudo volta sozinho;
   - **Prefiro fazer à mão**: o painel mostra o passo a passo. Depois, clique em **Conferir de novo**.

   Com o quadro em **"Pronto para ficar atrás da proxy"**, clique em **Implantar o e-SUS PEC**.

   ![Implantar um sistema](imagens/painel/04-implantar-sistema.png)

4. **Os dados do sistema.** O formulário já vem preenchido com o que foi encontrado (porta e, se houver, o domínio do certificado). Confira:

| Campo | O que preencher |
|---|---|
| **Qual sistema** | **e-SUS PEC** (já vem escolhido) |
| **Domínio** | O endereço do e-SUS, sem `https://` |
| **Onde o sistema roda** | `http`, `127.0.0.1` e a porta indicada no quadro (no e-SUS, `8080`), se ele está neste servidor |
| **Rede interna** | O IP público da Secretaria. A rede local do servidor já vem preenchida |
| **Certificado** | Let's Encrypt e o e-mail |
| **Página de bloqueio** | Município e setor. Aparecem para quem for bloqueado |

5. Clique em **Revisar e aplicar**. O painel confere se o domínio existe e se o e-SUS responde; se algo parecer errado, ele avisa antes de seguir.
6. Na tela **Aplicar configuração**, confira as alterações e clique em **Aplicar agora**.
7. Se o painel continuar abrindo, clique em **Manter a configuração nova**. Sem essa confirmação, tudo volta sozinho ao estado anterior em 2 minutos.

Pronto: a proteção está valendo. Faça o [teste do celular](#21-conferir-se-a-proteção-está-funcionando). O SAIS e outros sistemas entram pelo mesmo caminho: painel → **Hosts** → **Implantar sistema**.

Para conhecer as outras telas do painel, veja **[Conhecendo o painel](PAINEL.md)**.

**A chave venceu (vale 24 horas) ou se perdeu?** É só gerar outra. Ao abrir o painel sem administrador, a própria tela explica como. Gere a chave nova assim:
- **Windows:** menu Iniciar → **Sentinela Lite** → **Painel: nova chave de instalação**. O navegador abre a tela com a chave nova já preenchida.
- **Linux:** `sudo acesso-restrito painel setup`. A chave nova e o endereço aparecem na tela.

Prefere criar o administrador sem navegador? Windows: menu Iniciar → **Painel: criar administrador**; Linux: `sudo acesso-restrito painel criar-admin`.

### 1.5 O que acontece com o e-SUS

**O instalador não mexe no e-SUS nem no SAIS.** Ele só os encontra e guarda o backup da configuração. Enquanto nenhum sistema está cadastrado, o Sentinela Lite **não usa as portas 80 e 443**, e tudo segue exatamente como estava.

Para ficar atrás da proteção, o e-SUS precisa:

- desligar o HTTPS próprio, porque quem passa a fazer o HTTPS é o Sentinela Lite;
- sair das portas 80 e 443, que passam a ser do Sentinela Lite (ele fica na porta 8080, só por dentro).

Isso é feito quando você escolhe, pelo painel (**Ajustar para mim**, com backup) ou à mão. Ao aplicar o sistema, o Sentinela Lite emite o certificado de segurança (HTTPS). Se ele não puder ser emitido na hora, veja a [seção 3.1](#31-o-navegador-mostra-não-seguro); a proteção funciona do mesmo jeito.

A desinstalação devolve o e-SUS e o SAIS **exatamente** como estavam. Detalhes técnicos: [e-SUS de produção](tecnico/05-esus-producao.md).

---

## Parte 2. Conferir e usar no dia a dia

### 2.1 Conferir se a proteção está funcionando

Use um **celular com o Wi-Fi desligado**, para estar fora da rede da Secretaria:

| Teste | Onde | O que deve aparecer |
|---|---|---|
| Abrir `https://<endereço do e-SUS>/reset` | Celular **sem Wi-Fi** | Página **"Endereço inválido..."** com um ID |
| Abrir `https://<endereço do e-SUS>` | Celular **sem Wi-Fi** | Tela de login do e-SUS, normal |
| Abrir `https://<endereço do e-SUS>/reset` | Computador **da Secretaria** | Tela de redefinição do e-SUS |

Se algum teste der diferente, veja os [problemas comuns](#parte-6-problemas-comuns).

### 2.2 Ver se está tudo certo

- **Windows:** menu Iniciar → **Sentinela Lite** → **Verificar se está tudo certo**.
- **Linux:** `sudo acesso-restrito diagnostico`

Cada item aparece como **OK**, **AVISO** ou **ERRO**, e cada ERRO diz o que fazer. A conferência também roda sozinha todos os dias e registra o resultado:
- **Windows:** no Visualizador de Eventos e no arquivo `logs\diagnostico.txt`.
- **Linux:** em `/var/log/nginx-acesso-restrito-diagnostico.log`.

### 2.3 Mudar a configuração (IPs, domínio, e-mail...)

**Quando:** o IP público da Secretaria mudou, outra rede precisa acessar o `/reset`, ou você quer trocar o e-mail ou os textos.

Há **dois caminhos, com o mesmo resultado**: o painel ou o arquivo `.env`. Use o que preferir. **Vale a última alteração, feita por qualquer um dos dois** (detalhes em [Configuração](tecnico/02-configuracao.md#dois-caminhos-o-mesmo-resultado-painel-ou-env)).

**Pelo painel:** abra o painel e use o menu **Configuração**:
- **Hosts**: domínio, endereço interno e certificado de cada sistema;
- **Rede e acesso**: IP da Secretaria e redes internas;
- **Página de bloqueio**: os textos.

Depois, clique em **Aplicar alterações**.

**Pelo `.env`:**

**Windows**

1. Menu Iniciar → **Sentinela Lite** → **Alterar configuração**.
2. Mude o que precisar na janela. Para mais de um IP, separe por vírgula.
3. Clique em **Salvar e aplicar** e aguarde a mensagem de conclusão.

A janela mostra a configuração que está valendo, inclusive o que foi feito pelo painel. Se algo der errado, a configuração anterior volta sozinha e nada muda.

**Linux**

```bash
cd sentinela-lite-1.2.1      # a pasta de onde você instalou
nano .env                       # mude o valor e salve (Ctrl+O, Enter, Ctrl+X)
sudo ./instalar-linux.sh        # usa o .env da pasta
```

Se uma chave que você mudou no `.env` tinha sido definida pelo painel, o instalador avisa e o valor do `.env` passa a valer. Os nomes de cada variável estão explicados no próprio `.env` e em [Configuração](tecnico/02-configuracao.md).

### 2.4 Bloquear ou desbloquear um IP

**Quando:** um IP está tentando invadir, por exemplo com muitas tentativas no `/reset`. Bloqueado, ele não acessa **nada** do e-SUS, nem de dentro de uma unidade liberada.

**Para abrir o menu:**
- **Windows:** menu Iniciar → **Sentinela Lite** → **Zonas e bloqueios de IP**.
- **Linux:** `sudo acesso-restrito`

**No menu:**

| Digite | Para |
|---|---|
| **3** | Bloquear um IP (pede o IP e o motivo) |
| **4** | Desbloquear (remover) um IP |
| **1** | Consultar um IP: mostra se está bloqueado e o que ele acessa |
| **5** | Ver tudo o que está cadastrado |

Toda alteração é conferida antes de valer, aplicada sem derrubar ninguém e registrada com data, usuário, IP e motivo.

### 2.5 Um usuário foi bloqueado e informou um ID

A página de bloqueio mostra um **ID** (ex.: `0521f1a8efa4319780413b35c83a47fa`). Com ele você descobre o IP, o horário e o endereço que a pessoa tentou abrir:

- **Windows** (Prompt de Comando): `findstr "0521f1a8efa4319780413b35c83a47fa" "C:\Program Files\nginx-acesso-restrito\logs\acesso-restrito-access.log"`
- **Linux:** `grep 0521f1a8efa4319780413b35c83a47fa /var/log/nginx/acesso-restrito-access.log`

O que fazer com o resultado:
- **Era alguém da Secretaria:** o IP público mudou. Atualize na [seção 2.3](#23-mudar-a-configuração-ips-domínio-e-mail).
- **Era uma unidade com as zonas ligadas:** cadastre a unidade na [seção 4.2](#42-zonas-liberar-o-e-sus-só-para-as-unidades).

---

## Parte 3. Certificado HTTPS

### 3.1 O navegador mostra "não seguro"

O certificado é o que mostra o **cadeado** no navegador. A instalação o emite sozinha, de graça (Let's Encrypt), e ele se renova sozinho. Se o navegador mostrar **"não seguro"**, ele ainda não foi emitido. Quase sempre o motivo é um destes:

1. **O endereço do e-SUS ainda não leva a este servidor.** Confira com quem cuida do domínio da Prefeitura.
2. **A porta 80 está fechada para a internet.** Peça a liberação no roteador ou firewall da Secretaria.

Depois de corrigir, emita de novo:

- **Windows:** menu Iniciar → **Sentinela Lite** → **Emitir certificado HTTPS**.
- **Linux:** `sudo /etc/nginx/acesso-restrito/letsencrypt.sh`

Enquanto o certificado não sai, a proteção funciona com um certificado provisório. A conferência da [seção 2.2](#22-ver-se-está-tudo-certo) mostra **ERRO** até ele ser emitido.

---

## Parte 4. Recursos adicionais (opcionais)

### 4.1 Para que servem e como ligar

A proteção do `/reset` já vem pronta. Os recursos abaixo são **extras e começam desligados**. Com eles, o e-SUS deixa de ficar aberto para toda a internet e só responde às redes que a instituição confia. Um atacante de fora não consegue explorar uma falha num sistema que nem consegue alcançar, mesmo que a falha ainda não seja conhecida.

| Recurso | O que muda |
|---|---|
| **Zonas de segurança** | O e-SUS **inteiro** só abre para a Secretaria e para as unidades cadastradas |
| **Agentes das UBS** | Unidades cujo IP muda sozinho continuam liberadas (exige as zonas) |
| **Firewall restrito** | O **servidor inteiro** só aceita conexões das redes confiáveis |
| **Proxy fechada no firewall** | O e-SUS **só fica acessível dentro das redes confiáveis e nas unidades com agente ativo**: quem está fora nem abre conexão. Exige os três anteriores ([detalhes](tecnico/06-recursos-adicionais.md#4-proxy-fechada-no-firewall-o-sistema-só-existe-para-as-redes-confiáveis-e-as-ubs-com-agente)) |

**Como ligar ou desligar:**

- **Windows:** menu Iniciar → **Alterar configuração** → marque ou desmarque na seção 5 → **Salvar e aplicar**.
- **Linux:** no `.env`, `ESUS_ZONAS=TODAS`, `OUVINTE=1`, `FIREWALL_RESTRITO=1` e, se quiser, `FIREWALL_PROXY_RESTRITA=1`, e aplique como na [seção 2.3](#23-mudar-a-configuração-ips-domínio-e-mail).

Ligue **um de cada vez** e confira com a [seção 2.1](#21-conferir-se-a-proteção-está-funcionando) depois de cada um.

### 4.2 Zonas: liberar o e-SUS só para as unidades

> **Atenção:** com as zonas ligadas e nenhuma unidade cadastrada, **só a Secretaria acessa o e-SUS**. Cadastre as unidades logo em seguida.

1. Descubra o IP público de cada unidade: num computador da unidade, abra <https://ifconfig.me>.
2. Abra o menu (**Zonas e bloqueios de IP** no Windows; `sudo acesso-restrito` no Linux).
3. Digite **2** (Liberar IP de uma unidade). Informe:
   - o IP;
   - o nome da unidade, sem espaços (ex.: `UBS_CENTRO`);
   - um comentário (ex.: "link da operadora X").
4. Pronto: a unidade já acessa o e-SUS. O `/reset` continua só para a Secretaria.

Se a unidade tem **IP que muda** (a maioria das conexões residenciais e de pequenas empresas), use os agentes da seção 4.3.

### 4.3 Agentes: unidades cujo IP muda sozinho

Um agente é um programa pequeno, instalado num computador da UBS, que avisa o Sentinela Lite sempre que o IP da unidade muda.

**1. No servidor, crie o token da unidade**
1. Abra o menu (**Zonas e bloqueios de IP** no Windows; `sudo acesso-restrito` no Linux).
2. Digite **6** e informe o nome da unidade (ex.: `UBS_CENTRO`).
3. **Anote o token** que aparece: ele só é mostrado uma vez.

**2. Num computador da UBS, instale o agente**
- **Windows:** rode `sentinela-lite-agente_setup_v1.2.1_Windows.exe` e informe o endereço do e-SUS, o nome da unidade e o token.
- **Linux:** baixe o `sentinela-lite-agente_v1.2.1_Linux.tar.gz` em **Releases**, descompacte (`tar -xzf ...`), entre na pasta e rode `sudo ./instalar-agente.sh https://<endereço do e-SUS> UBS_CENTRO <token>`

O agente confere o IP a cada minuto e avisa na hora quando ele muda. A unidade fica liberada sozinha.

**Portas que precisam estar liberadas:** o agente só sai da UBS para o servidor, por HTTPS. Na UBS não é preciso abrir nada.

| Modo | Endereço que o agente usa | Liberar no roteador ou firewall do servidor |
|---|---|---|
| Normal | `https://<endereço do e-SUS>` | porta **443** |
| Com a proxy fechada no firewall ([4.5](#45-proxy-fechada-no-firewall-o-e-sus-só-para-as-redes-confiáveis-e-as-ubs-com-agente)) | `https://<endereço do e-SUS>:8443` | porta **8443**, ou a que você escolher no campo **"Porta dos agentes"** |

Se a rede da UBS bloqueia saídas, libere lá também a mesma porta. Detalhes e como trocar a porta: [Portas do agente](tecnico/06-recursos-adicionais.md#portas-que-precisam-estar-liberadas-para-o-agente-funcionar).

**Depois de uma queda de energia**, na UBS, dê dois cliques no atalho **"Verificar conexão com o e-SUS"** da área de trabalho. Ele confere a conexão e avisa a troca de IP na hora.

**Trocar o computador da UBS:** o token fica preso ao primeiro computador que o usou. Para usar outro computador:
- **Windows:** `"C:\Program Files\nginx-acesso-restrito\acesso-restrito.bat" agente desvincular UBS_CENTRO`
- **Linux:** `sudo acesso-restrito agente desvincular UBS_CENTRO`

**Cancelar um agente** (o IP da unidade sai na hora): use `agente revogar UBS_CENTRO` no lugar de `desvincular`.

**Ver os agentes:** digite **7** no menu. Mostra o IP de cada unidade e quando ela deu sinal pela última vez.

### 4.4 Firewall restrito: fechar o servidor inteiro

Com ele, **só as redes confiáveis** chegam ao servidor: acesso remoto, banco de dados e compartilhamentos. De fora, só as portas 80 e 443 do Sentinela Lite.

1. Antes de ligar, informe os **IPs da equipe de TI**, de onde vocês acessam o servidor remotamente (campo na seção 5 da janela **Alterar configuração**; no Linux, `IPS_GESTAO` no `.env`).
2. Ligue a opção **Firewall restrito** e aplique.

Sem os IPs da TI, o firewall restrito **não é aplicado**, para ninguém perder o acesso remoto. Ele também se recusa a ser aplicado se a sua conexão remota atual ficaria de fora.

**Emergência** (perdeu o acesso ou algo parou de funcionar), no próprio servidor:
- **Windows** (Prompt de Comando como administrador): `powershell -ExecutionPolicy Bypass -File "C:\Program Files\nginx-acesso-restrito\redes-confiaveis.ps1" abrir`
- **Linux:** `sudo /etc/nginx/acesso-restrito/redes-confiaveis.sh abrir`

### 4.5 Proxy fechada no firewall: o e-SUS só para as redes confiáveis e as UBS com agente

> **Com este recurso ligado, o e-SUS só fica acessível dentro das redes confiáveis e nas unidades de saúde onde o agente está instalado e ativo.** De qualquer outro lugar, nem a página abre.

1. Ligue a opção **Proxy fechada no firewall** (seção 5 da janela **Alterar configuração**; no Linux, `FIREWALL_PROXY_RESTRITA=1` no `.env`). Ela liga junto as zonas, os agentes e o firewall restrito.
2. Confira o campo **"Porta dos agentes"** (padrão **8443**; no Linux, `PORTA_AGENTES`). Troque se quiser usar outra.
3. **Libere essa porta para a internet** no roteador ou firewall da Secretaria. É por ela que os agentes avisam o IP da unidade.
4. Instale (ou reinstale) os agentes com o endereço **com a porta**: `https://<endereço do e-SUS>:8443`. O token criado no menu já mostra o comando certo.

Se trocar a porta depois, repita os passos 3 e 4 com a porta nova. Detalhes: [Proxy fechada no firewall](tecnico/06-recursos-adicionais.md#4-proxy-fechada-no-firewall-o-sistema-só-existe-para-as-redes-confiáveis-e-as-ubs-com-agente).

---

## Parte 5. Manutenção

### 5.1 Atualizar para uma versão nova

O **nginx** (o motor da proteção) se atualiza **sozinho** todos os dias, conferindo a assinatura oficial de cada versão nova. Para atualizar o **Sentinela Lite**:

- **Windows:** baixe o instalador novo em **Releases** e rode como administrador. A configuração, os certificados e os backups são mantidos.
- **Linux:** baixe o pacote novo em **Releases**, descompacte, entre na pasta e rode `sudo ./instalar-linux.sh`. Ele encontra a instalação existente e usa a configuração em uso. Vindo da 1.1.0, copie antes o `.env` da pasta antiga para a nova. Se você baixou com `git`, basta `git pull` e rodar o instalador.

O instalador mostra o que está fazendo: **instalação nova**, **atualização da versão X para a Y** ou **reinstalação** da mesma versão. O agente das UBS também.

**Qual versão está instalada:** a primeira linha do **diagnóstico** mostra, por exemplo, `[OK] Sentinela Lite 1.2.1 (atualização da 1.2.0 em 2026-12-04 10:15)`. O registro completo fica em:

| | Versão instalada | Histórico (uma linha por instalação, atualização, rollback) |
|---|---|---|
| **Windows** | `C:\Program Files\nginx-acesso-restrito\versao.env` | `C:\ProgramData\nginx-acesso-restrito-ip\versao-historico.log` |
| **Linux** | `/etc/nginx/acesso-restrito/versao.env` | `/var/backups/acesso-restrito/versao-historico.log` |
| **Agente (Windows)** | `C:\ProgramData\nginx-acesso-restrito-agente\versao.env` | na mesma pasta, `versao-historico.log` |
| **Agente (Linux)** | `/etc/nginx-acesso-restrito-agente/versao.env` | na mesma pasta, `versao-historico.log` |

**Instalar uma versão mais antiga por cima de uma mais nova é recusado**, para ninguém voltar sem querer. Se a versão nova tiver um problema crítico e for preciso voltar o **programa** para a anterior (downgrade), faça de propósito:

- **Windows:** rode o instalador da versão anterior com `/PERMITIRDOWNGRADE=1` (ex.: `sentinela-lite_setup_v1.2.0_Windows.exe /PERMITIRDOWNGRADE=1`). Na tela, ele ainda pede confirmação.
- **Linux:** na pasta do pacote anterior, `sudo PERMITIR_DOWNGRADE=1 ./instalar-linux.sh`.
- **Agente:** o mesmo `/PERMITIRDOWNGRADE=1` (Windows) ou `sudo PERMITIR_DOWNGRADE=1 ./instalar-agente.sh ...` (Linux).

A configuração é mantida e a volta fica registrada no histórico. Para voltar só a **configuração** a um estado anterior, o caminho é a reversão (5.2), que nunca é bloqueada.

### 5.2 Voltar uma configuração anterior

**Quando:** uma mudança deixou algo errado e você quer voltar como estava.

- **Windows:** menu Iniciar → **Sentinela Lite** → **Backups e reversão**, e escolha o backup.
- **Linux:**

  ```bash
  sudo /var/backups/acesso-restrito/reverter.sh          # lista os backups
  sudo /var/backups/acesso-restrito/reverter.sh --ultimo # volta o último
  ```

Toda reversão guarda também o estado atual: dá para desfazer.

**Reversão (rollback) não é downgrade.** A reversão devolve o servidor ao estado de um backup e **sempre funciona**: é o que mantém o sistema no ar quando algo dá errado. Ela também acontece **sozinha** quando uma instalação ou atualização falha no meio. No Linux, ela volta junto os scripts e a versão registrada (se o backup era da 1.0.0, o diagnóstico passa a mostrar 1.0.0, e reinstalar a versão nova depois funciona normalmente como atualização). No Windows, ela volta a configuração e o programa segue na mesma versão. Toda reversão fica no histórico de versões (5.1).

### 5.3 Onde ficam os backups

Os backups ficam em **dois lugares permanentes**: se alguém apagar um, sobra o outro.

| | Principal | Cópia |
|---|---|---|
| **Windows** | `C:\ProgramData\nginx-acesso-restrito-ip` | `C:\sentinela-lite-backup` |
| **Linux** | `/var/backups/acesso-restrito` | `/etc/sentinela-lite-backup` |

Nos dois sistemas, só o administrador (Windows) ou o root (Linux) abre essas pastas. A cópia é atualizada a cada instalação, mudança de configuração e desinstalação, e leva também o **restaurador** (5.5), que funciona mesmo sem a proxy instalada. Se uma pasta com esse nome já existir e não for do administrador (ou for um atalho), ela é posta de lado (`.suspeito-…`) e recriada.

Eles guardam a configuração, as contas do painel, os certificados, o estado original do servidor e do e-SUS. **Não compartilhe:** contêm as chaves dos certificados.

Dentro da pasta principal: `esus` e `sais` (configurações do e-SUS e do SAIS, com o **original**) e `sentinela` (configuração do próprio Sentinela). Tudo isso aparece no painel, em **Backups** (5.6).

### 5.4 Desinstalar e devolver o e-SUS como era

A desinstalação remove a proteção e **devolve o e-SUS exatamente como estava antes**.

- **Windows:** menu Iniciar → **Sentinela Lite** → **Desinstalar**.
- **Linux:** `sudo acesso-restrito desinstalar` (pede para digitar **SIM**).

Antes de remover, a configuração do Sentinela (IPs, sistemas, painel com as contas, zonas, bloqueios, páginas próprias) é guardada num backup **"desinstalação"**. Os backups não são apagados.

**Instalar de novo começa do zero**, como na primeira vez: sem sistema cadastrado, com a configuração inicial e uma **chave de instalação nova**. Para voltar à configuração de antes, use o restaurador, linha 2 (5.5).

**Reparar sem perder nada:** para consertar arquivos sem desinstalar, rode o instalador de novo **por cima** da instalação. A configuração, os certificados e os backups ficam como estão.

### 5.5 Restaurar: o estado original ou um backup do Sentinela

O **restaurador** não instala nada. Ele tem **duas linhas de restauração**:

| | 1. Voltar ao estado original | 2. Restaurar um backup do Sentinela |
|---|---|---|
| **O que faz** | Deixa **tudo como estava antes do Sentinela**: a proxy é removida (se estiver instalada; a configuração dela fica num backup), o e-SUS e o SAIS voltam ao original e o servidor volta ao estado de antes da primeira instalação (Windows: a política do Firewall; Linux: o `/etc/nginx` inteiro) | Volta a **configuração da proxy** a um backup: IPs, sistemas, painel com as contas, zonas, bloqueios e páginas próprias. Por exemplo, a de antes de uma desinstalação |
| **Precisa da proxy instalada?** | Não: funciona com ou sem ela | **Sim.** Sem a proxy, o restaurador avisa que ela não está instalada e que é preciso **instalar primeiro** (a instalação começa do zero) |
| **Windows** | menu Iniciar → **Sentinela Lite** → **Restaurar backup** → *Voltar ao estado original*. Sem a proxy: `C:\sentinela-lite-backup\restaurar-backup.exe` | menu Iniciar → **Sentinela Lite** → **Restaurar backup** → *Restaurar um backup do Sentinela* |
| **Linux** | `sudo acesso-restrito restaurar --original`. Sem a proxy: `sudo /var/backups/acesso-restrito/restaurar.sh --original` | `sudo acesso-restrito restaurar` (lista e pergunta) ou `--ultimo` (a última desinstalação) |

As duas guardam o estado atual antes de mudar qualquer coisa, e os backups nunca são apagados. A linha 2 também volta sozinha se a configuração do backup não subir, e encontra os backups na segunda cópia (5.3) se a pasta principal tiver sido apagada. O restaurador do Windows também vem avulso em **Releases** (`sentinela-lite-restaurar-backup_v…_Windows.exe`).

**Desfazer uma desinstalação:** instale o Sentinela Lite de novo (ele começa do zero) e use a **linha 2**, escolhendo a desinstalação.

Para voltar **só** o e-SUS ou o SAIS ao original, sem mexer na proxy, use a tela **Backups** do painel (5.6).

### 5.6 Backups pelo painel: sistemas originais e o Sentinela

No painel, menu **Administração → Backups**. A tela tem partes separadas, para não confundir:

| Parte | O que mostra | O que dá para fazer |
|---|---|---|
| **1. Sistemas: como estavam ANTES do Sentinela** | O e-SUS e o SAIS como estavam na primeira vez que o Sentinela os encontrou, antes de qualquer mudança. Nunca é apagado. | **Restaurar este**: devolve o sistema a esse estado. |
| **2. Sistemas: configurações guardadas depois** | Cópias feitas na instalação, a pedido, antes de cada ajuste ou restauração, e as que vieram de outro servidor. Cada linha diz **como o sistema estava** (HTTPS próprio, porta). | **Guardar a configuração atual** e **Restaurar este**. |
| **3. Sentinela Lite** | A configuração da proteção, as listas (exceções, bloqueios, agentes) e as contas do painel. | **Guardar backup do Sentinela agora** e **Restaurar este**. |
| **4. Migrar para outro servidor** | O pacote de migração (5.7). | Baixar e restaurar o pacote. |

**Restaurar um sistema** (e-SUS ou SAIS): antes, a configuração atual dele é guardada (aparece na parte 2, "Antes de restaurar outro backup"). Depois, o sistema é reiniciado e o Sentinela espera ele voltar a responder. Se o backup usa as portas 80/443 e a proxy já atende o sistema nelas, remova o host em **Hosts** antes.

**Restaurar o Sentinela:** o estado atual é guardado antes. A restauração leva alguns minutos, e o painel reinicia no fim (pode pedir para entrar de novo). O resultado aparece no topo da tela de Backups.

### 5.7 Migrar para outro servidor

O **pacote de migração** é um arquivo único (`.slmig`) com o backup do Sentinela e os backups dos sistemas (o original e o mais recente). Ele é **cifrado com uma senha** escolhida por você. Guarde o arquivo e a senha em lugares diferentes: o pacote tem os tokens dos agentes e as contas do painel.

**No servidor antigo:**
1. No painel, **Backups → Migrar para outro servidor**. Isso só funciona de dentro da rede interna.
2. Digite a senha do pacote duas vezes (pelo menos 10 caracteres) e a sua senha do painel.
3. Clique em **Baixar pacote de migração**.

**No servidor novo:**
1. Instale o Sentinela Lite e crie um administrador provisório na configuração inicial (1.4).
2. No painel, **Backups → Trazer de outro servidor**: escolha o arquivo, digite a senha do pacote e a sua senha do painel.
3. Clique em **Restaurar o pacote neste servidor** e aguarde alguns minutos.
4. Entre de novo com uma conta do **servidor antigo**.

O que acontece no servidor novo:
- **A configuração da proteção e as contas do painel passam a ser as do servidor antigo.** O que havia antes no servidor novo fica guardado ("Antes de restaurar outro backup").
- **Os certificados não vão no pacote.** Aponte o domínio para o servidor novo; o Let's Encrypt emite um certificado novo. Certificado próprio: copie os arquivos para os mesmos caminhos.
- **Os backups do e-SUS e do SAIS** aparecem na parte 2 com "veio do servidor ...". Se o e-SUS também mudou de servidor, use **Restaurar este** para aplicar a configuração dele.
- **Os agentes das UBS continuam valendo** (mesmos tokens). Só o endereço do servidor precisa apontar para o novo.

Pela linha de comando (Linux: `sudo acesso-restrito`; Windows: `.\acesso-restrito.ps1`, como administrador):

```
acesso-restrito backups exportar <arquivo-com-a-senha> <pacote.slmig>
acesso-restrito backups importar <arquivo-com-a-senha> <pacote.slmig>
```

---

## Parte 6. Problemas comuns

| O que acontece | Por quê | O que fazer |
|---|---|---|
| O navegador mostra **"não seguro"** | O certificado ainda não foi emitido | [Seção 3.1](#31-o-navegador-mostra-não-seguro) |
| De fora, o **`/reset` abre** a tela do e-SUS | O Firewall do Windows está desligado, ou o e-SUS está sendo acessado direto pela porta interna | Rode **Verificar se está tudo certo**: ele aponta o problema. Ligue o firewall |
| **Ninguém de fora** acessa o e-SUS | As zonas foram ligadas sem unidades cadastradas | Cadastre as unidades ([4.2](#42-zonas-liberar-o-e-sus-só-para-as-unidades)) ou desligue as zonas |
| **Uma unidade** não acessa o e-SUS | O IP da unidade mudou e não há agente | Atualize o IP da unidade ([4.2](#42-zonas-liberar-o-e-sus-só-para-as-unidades)) ou instale o agente ([4.3](#43-agentes-unidades-cujo-ip-muda-sozinho)) |
| A **Secretaria** não abre o `/reset` | O IP público da Secretaria mudou | Veja o IP novo em <https://ifconfig.me> e atualize ([2.3](#23-mudar-a-configuração-ips-domínio-e-mail)) |
| **Dentro da Secretaria** o endereço do e-SUS não abre, mas **de fora abre** | O roteador da Secretaria não deixa acessar o próprio IP público por dentro | Peça à TI ou à empresa de internet para apontar o endereço do e-SUS para o **IP local do servidor** na rede da Secretaria (DNS interno) |
| Um usuário diz que foi **bloqueado** | IP fora das redes liberadas, ou bloqueado | Use o ID da página ([2.5](#25-um-usuário-foi-bloqueado-e-informou-um-id)) |
| **Perdi o acesso remoto** ao servidor | Firewall restrito sem o IP da TI | Use o comando de emergência ([4.4](#44-firewall-restrito-fechar-o-servidor-inteiro)) no próprio servidor |
| A instalação **falhou** | Veja o motivo no log | Menu Iniciar → **Log da instalação**. Nada foi alterado: tudo volta ao estado anterior sozinho |
| O **agente da UBS** não conecta | Internet, token ou porta fechada (o relógio errado não atrapalha: o agente usa a [hora oficial de Brasília](tecnico/06-recursos-adicionais.md#hora-oficial-de-brasília-não-depende-do-relógio-da-máquina)) | Na UBS: menu Iniciar → **Diagnóstico do agente**. Ele diz qual é o problema. Confira as [portas do agente](#43-agentes-unidades-cujo-ip-muda-sozinho) |
| Com a proxy fechada, **nenhum agente** conecta | A porta dos agentes (8443 ou a escolhida) não está liberada no roteador ou firewall da rede | Libere a porta para a internet ([4.5](#45-proxy-fechada-no-firewall-o-e-sus-só-para-as-redes-confiáveis-e-as-ubs-com-agente)) |
| Com a proxy fechada, **uma UBS parou** de acessar depois que o IP mudou | O agente dela foi instalado sem a porta no endereço (ou com a porta antiga) | Reinstale o agente com `https://<endereço do e-SUS>:<porta dos agentes>` ([4.5](#45-proxy-fechada-no-firewall-o-e-sus-só-para-as-redes-confiáveis-e-as-ubs-com-agente)) |
| Com a proxy fechada, um profissional **em casa** não acessa | É o comportamento esperado: só as redes confiáveis e as UBS com agente acessam | Se for uma exceção necessária, cadastre o IP dele como zona ([4.2](#42-zonas-liberar-o-e-sus-só-para-as-unidades)) |

Não achou a resposta? Veja as [perguntas frequentes](sobre.md#perguntas-frequentes). Encontrou um erro no Sentinela Lite ou na documentação? Abra uma *issue* no repositório. A versão gratuita não inclui suporte de instalação e configuração ([por quê](sobre.md#perguntas-frequentes)). Falhas de segurança: siga o [SECURITY.md](../SECURITY.md).
