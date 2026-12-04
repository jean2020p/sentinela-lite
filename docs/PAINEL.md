# Conhecendo o painel

O painel administrativo é onde o Sentinela Lite é configurado e acompanhado, pelo navegador. Este é um passeio pelas telas, na ordem em que você costuma usá-las. As imagens são do modo de demonstração, com dados de exemplo.

O painel é um dos **dois caminhos de configuração**. O outro é o arquivo `.env`, e os dois dão o mesmo resultado: vale a última alteração, feita por qualquer um deles ([detalhes](tecnico/02-configuracao.md#dois-caminhos-o-mesmo-resultado-painel-ou-env)).

**Onde o painel abre.** Depende de onde o servidor está:

| Servidor | Como abrir o painel |
|---|---|
| **Na rede da Secretaria** (máquina local) | Num computador dessa rede: `http://<IP do servidor>:8090`. No próprio servidor: `http://localhost:8090` |
| **Na nuvem (VPS), Linux** | Por um túnel SSH a partir do seu computador: `ssh -L 18091:127.0.0.1:18091 usuario@<IP do servidor>` e abra `http://localhost:18091`. O instalador mostra o comando pronto |
| **Na nuvem (VPS), Windows** | Pelo acesso remoto (Área de Trabalho Remota), no navegador do próprio servidor: `http://localhost:8090` |
| **Com domínio próprio do painel** (qualquer caso) | `https://painel.seumunicipio.uf.gov.br`, com HTTPS. De fora das redes liberadas, só entra quem tem a verificação em duas etapas ligada |

**"Rede interna", no Sentinela, são as redes que você liberou:** o IP público da Secretaria (e de outras unidades, se quiser) e, quando o servidor fica na Secretaria, a rede local dele. Numa VPS não existe rede local da Secretaria: a "rede interna" é o IP público dela.

A porta 8090 usa HTTP sem criptografia. Ela serve para dentro da rede da Secretaria e só aceita as redes liberadas. Numa VPS, não use a 8090 pela internet: prefira o túnel SSH, o acesso remoto ou o domínio próprio com HTTPS. Para abrir de fora, ligue **Rede e acesso → Acesso ao painel de fora**, com o domínio do painel ([detalhes](tecnico/10-painel.md#endereços)).

**Índice**
- [Primeiro acesso](#primeiro-acesso): configuração inicial, entrar e implantar o primeiro sistema
- [Dia a dia](#dia-a-dia): visão geral, consultar IP, exceções, bloqueios, clientes e agentes
- [Configuração](#configuração): hosts, rede e acesso, recursos, página de bloqueio e aplicar
- [Monitoramento](#monitoramento): saúde, origem dos acessos e registros
- [Administração](#administração): backups, auditoria e minha conta

---

## Primeiro acesso

### Configuração inicial

No fim da instalação, o instalador abre o navegador nesta tela, já com a **chave de instalação** preenchida. Você cria o administrador do painel: login (nome, CPF ou e-mail) e uma senha de pelo menos 12 caracteres.

A chave vale **uma vez** e por **24 horas**. Venceu ou perdeu? Ao abrir o painel ainda sem administrador, a tela explica o que fazer: gere uma chave nova no servidor, pelo menu Iniciar → **Sentinela Lite** → **Painel: nova chave de instalação** (Windows, que já abre a tela preenchida) ou `sudo acesso-restrito painel setup` (Linux).

![Configuração inicial: criar o administrador](imagens/painel/01-configuracao-inicial.png)

### Entrar

Depois do primeiro acesso, o painel pede login e senha. Com a verificação em duas etapas ligada, também pede o código do aplicativo autenticador.

![Tela de entrada](imagens/painel/02-entrar.png)

### HTTPS do painel (primeiro passo)

Logo depois de criar o administrador, o painel pergunta se ele deve abrir com **HTTPS e domínio próprio**. **Habilitar e continuar** pede o domínio do painel e o e-mail do certificado (Let's Encrypt, gratuito e renovado sozinho). Com **Abrir também de fora**, o painel abre pela internet, e de fora só entra quem tem a verificação em duas etapas. **Deixar para depois** segue só pelas redes liberadas; dá para habilitar depois em **Rede e acesso**. O que for escolhido aqui é aplicado junto com o primeiro sistema.

![HTTPS do painel](imagens/painel/21-https-do-painel.png)

### Implantar um sistema

Logo depois de criar o administrador, o painel mostra **"Nenhum sistema configurado ainda"** e o que foi encontrado no servidor. Para o e-SUS e o SAIS, ele mostra:
- a pasta, o serviço e como o sistema responde hoje;
- o backup da configuração;
- **se o sistema já pode ficar atrás da proxy**.

Se o sistema ainda usa HTTPS próprio ou as portas 80/443, o painel diz o que falta e oferece **Ajustar para mim** (com backup e volta automática) ou o passo a passo para fazer à mão.

O formulário já vem preenchido com o que foi encontrado. Você completa:
1. **Domínio:** o endereço que os profissionais digitam.
2. **Onde o sistema roda:** em geral, `http://127.0.0.1:8080`.
3. **Rede interna:** o IP público da Secretaria e as redes locais.
4. **Certificado:** o Let's Encrypt é grátis e renova sozinho.

Depois, clique em **Revisar e aplicar**. Antes de seguir, o painel confere se o domínio aponta para o servidor e se o sistema responde.

![Implantar um sistema](imagens/painel/04-implantar-sistema.png)

### Aplicar alterações

Nenhuma alteração da configuração vale na hora: ela vai para um rascunho. A tela **Aplicar alterações** mostra o que muda (antes e depois). Ao clicar em **Aplicar agora**, o servidor valida tudo antes de mexer em qualquer coisa.

Quando a mudança pode cortar o seu acesso (domínio, porta, rede interna, firewall), você tem **2 minutos** para clicar em **Manter**. Sem isso, tudo volta sozinho ao que era. As 30 últimas aplicações ficam no histórico, com **Voltar ao que era antes desta**.

![Aplicar alterações](imagens/painel/07-aplicar.png)

---

## Dia a dia

### Visão geral

O resumo da proteção:
- exceções, bloqueios, agentes conectados e sistemas protegidos;
- **o que precisa de atenção** (agente atrasado, bloqueio vencendo, verificação em duas etapas desligada);
- as últimas alterações e de onde vêm os acessos.

A faixa do topo, em todas as telas, diz se a proteção está **operando normalmente**.

![Visão geral](imagens/painel/03-visao-geral.png)

### Consultar IP

Digite um IP e veja se ele está bloqueado, em qual zona está e quais sistemas consegue acessar. É a primeira tela a usar quando alguém diz que não consegue entrar.

![Consultar IP](imagens/painel/08-consultar-ip.png)

### Exceções

IPs e faixas liberados em uma **zona**, por exemplo uma UBS de IP fixo. Cada exceção tem comentário, quem incluiu e quando.

![Exceções](imagens/painel/09-excecoes.png)

### Bloqueios

IPs bloqueados, com motivo e validade (1 hora, 24 horas, 7 dias, 30 dias ou permanente). Mostra também os **bloqueios automáticos** de robôs. Um bloqueio automático indevido pode ser marcado como **falso positivo**, e o automático não pega mais aquele IP.

![Bloqueios](imagens/painel/10-bloqueios.png)

### Clientes

Para quem atende vários municípios no mesmo servidor: cada cliente tem os seus sistemas, as suas zonas e a sua lista de bloqueio, sem misturar.

![Clientes](imagens/painel/12-clientes.png)

### Agentes

Os agentes das UBS cujo IP muda sozinho. Para cada um, a tela mostra:
- a situação: conectado, atrasado, sem sinal ou com problema;
- o último sinal, o IP atual, a versão e o computador vinculado.

Aqui você **cria** o token de uma unidade nova, **revoga** o acesso na hora ou **desvincula** a unidade quando ela troca de computador.

![Agentes](imagens/painel/11-agentes.png)

---

## Configuração

### Hosts

Os sistemas protegidos pela proxy, com domínio, endereço interno, certificado e quem pode acessar. **+ Implantar sistema** abre o assistente; **Cadastro avançado** mostra todos os campos.

![Hosts](imagens/painel/05-hosts.png)

### Rede e acesso

A **rede interna** (quem abre as rotas restritas, como o `/reset`, e o painel), o e-mail dos avisos do certificado, o **acesso só pelo domínio** (acesso pelo IP é recusado) e a opção para domínios que passam pela Cloudflare.

Aqui também fica o **acesso ao painel de fora (pela internet)**, ligado como os outros recursos. Ligado, o **domínio do painel é obrigatório**, com HTTPS (Let's Encrypt, com o e-mail acima, ou certificado próprio), e de fora só entra quem tem a verificação em duas etapas. Para servidor na nuvem (VPS) ou para a equipe abrir de casa.

![Rede e acesso](imagens/painel/06-rede-e-acesso.png)

### Recursos

Liga e desliga as proteções, cada uma com a explicação de para que serve:
- proteções do HTTPS;
- limites por IP (requisições por segundo e conexões);
- **bloqueio por país** (só os países permitidos chegam aos sistemas);
- **agentes das UBS** e bloqueio automático de robôs;
- firewall restrito e proxy fechada no firewall.

![Recursos](imagens/painel/19-recursos.png)

### Página de bloqueio

O texto da página que aparece para quem é bloqueado: nome da Prefeitura, setor e responsável. O botão de prévia mostra como fica.

![Página de bloqueio](imagens/painel/20-pagina-de-bloqueio.png)

---

## Monitoramento

### Saúde do sistema

Cada verificação, agrupada por assunto:
- proxy, certificados e sistemas respondendo;
- firewall, agentes, relógio (hora oficial) e disco.

O botão **Verificar agora** roda o diagnóstico completo.

![Saúde do sistema](imagens/painel/13-saude.png)

### Origem dos acessos

De que países vêm os acessos (24 horas, 7 ou 30 dias), quantos foram barrados pelo bloqueio por país ou pela lista de bloqueio, e quais IPs mais acessam. O país vem de uma tabela local: o IP não é enviado para fora.

![Origem dos acessos](imagens/painel/14-origem.png)

### Registros

Tudo o que mudou nas listas (quem, quando, o quê) e os eventos dos agentes das UBS.

![Registros](imagens/painel/15-registros.png)

---

## Administração

### Backups

Partes separadas, para não confundir:
1. **Sistemas como estavam ANTES do Sentinela:** o original do e-SUS e do SAIS, que nunca é apagado.
2. **Configurações guardadas depois:** as da instalação, as feitas a pedido e as de antes de cada ajuste.
3. **O próprio Sentinela:** configuração, listas e contas do painel.
4. **Migrar para outro servidor:** um pacote único, cifrado com senha.

Cada linha diz como o sistema estava e tem **Restaurar este**. Antes de restaurar, o estado atual é guardado. Detalhes no [Guia, 5.6 e 5.7](GUIA.md#56-backups-pelo-painel-sistemas-originais-e-o-sentinela).

![Backups](imagens/painel/16-backups.png)

### Auditoria

Quem entrou, de onde e o que fez no painel. Os registros não podem ser alterados nem apagados: cada um guarda a assinatura do anterior.

![Auditoria](imagens/painel/17-auditoria.png)

### Minha conta

Trocar o login e a senha, ligar a **verificação em duas etapas** (Google Authenticator, Microsoft Authenticator e outros, com códigos reserva para entrar sem o celular) e encerrar as outras sessões abertas.

![Minha conta](imagens/painel/18-minha-conta.png)
