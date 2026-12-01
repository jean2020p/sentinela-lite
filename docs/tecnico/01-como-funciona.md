# Como funciona

O que a proxy faz em cada requisição, por que bloquear só a URL não basta e o que acontece com os erros.

```
                                   ┌──────────────── rede interna (IPS_LIBERADOS) ───────────────┐
Internet ──► nginx :443 (HTTPS) ───┤  /reset e operações GraphQL de reset  ──►  e-SUS (HTTP)    │
             certificado próprio   └─────────────────────────────────────────────────────────────┘
                     │
                     ├── qualquer IP: demais rotas ──────────────────────────►  e-SUS :8080 (HTTP)
                     ├── externo + /reset ou GraphQL de reset ──► 404 + página com ID
                     └── sais.seumunicipio... ───────────────────────────────►  SAIS  :3000 (HTTP)
```

## Por que não basta bloquear a URL `/reset`

No e-SUS PEC, `/reset` é **uma tela do React**. A troca de administrador acontece de fato por **operações GraphQL** enviadas a `POST /api/graphql`. Um atacante não precisa abrir a tela: ele pode chamar a API direto. Por isso a proxy faz duas coisas:

1. Bloqueia a rota `/reset` (inclusive `/RESET`, `/reset/...`) para quem é externo.
2. **Lê o corpo das requisições GraphQL** e bloqueia, para quem é externo, as operações do fluxo de reset. Os nomes foram tirados do frontend de cada versão do PEC. A proxy bloqueia **todas as gerações ao mesmo tempo**, então serve para o município que ainda não atualizou e também para quem já atualizou:

| Versão do PEC | Campos GraphQL bloqueados para quem é externo |
|---|---|
| **5.6.1** | `validateResetAdmin`, `profissionalByCpfContraChave`, `chaveByCpf`, `validatePermissaoNovoAdmin`, `denifinirNovoAdministrador` (o erro de digitação é do próprio e-SUS), `salvarProfissionalContraChave`, `redefinirSenhaAdminInstalacao` |
| **5.6.5** | `autorizarContraChave`, `profissionalRedefinicaoAdministrador`, `redefinirSenhaAdministrador`, `alterarAdministrador`, `cadastrarAdministrador`, `chaveByCpf` |
| ambas | `contraChaveAtivacaoMunicipio`: consulta que **devolve a contra-chave de ativação do município** |

> **Correção oficial na 5.6.5 (26/11/2026).** O Ministério reescreveu o fluxo: a ativação e a redefinição por contra-chave passaram a ser validadas em tempo real no Centralizador Nacional ([notas da versão](https://sisaps.saude.gov.br/sistemas/esusaps/blog/versao-5-6-5/)). **Atualize o e-SUS.** A proxy continua útil como segunda camada e protege quem ainda está em versão anterior.

Para quem é externo, o GraphQL também só aceita o formato que o frontend usa: **POST + JSON sem compressão**. São bloqueados ainda:
- nomes escondidos com escape JSON (`\u0076alidate…`);
- corpo em UTF-16;
- corpo vazio ou maior que 10 MB (este recebe 413).

> **A cada atualização do e-SUS, rode o verificador no instalador novo.** Os nomes mudam entre versões: da 5.6.1 para a 5.6.5, seis de sete mudaram.
> ```bash
> python3 testes/operacoes-reset-esus.py eSUS-AB-PEC-<versão>-Linux64.jar   # só lê o arquivo, não executa nada
> ```
> O script lista os campos de administrador e contra-chave do frontend e aponta os que estão **FALTANDO** no `map` de `templates/comum.conf.template`.

### Como a inspeção funciona

O `if` do nginx roda **antes** de o corpo da requisição ser lido. Por isso a decisão é feita em dois passos:
- `location = /api/graphql` lê o corpo (em memória), calcula `$ar_gql_bloquear` e repassa a requisição a uma **porta de inspeção local** (`127.0.0.1:18089`).
- Essa porta bloqueia ou encaminha ao e-SUS.

Tudo isso usa só módulos do nginx padrão (`map`, `geo`, `realip`, `limit_req`). Não precisa de Lua nem njs, que não existem no nginx para Windows.

## Respostas genéricas: nada revela o nginx

| Resposta | O que sai |
|---|---|
| Rota restrita / operação bloqueada (403 e 404) | **404** com a página genérica e o ID (403 vira 404 para não confirmar que a rota existe) |
| Qualquer outro erro do nginx (400, 405, 408, 413, 414, 429, 494–497, 500–505…) | O **código real** com a mesma página genérica ("Código: 502") |
| Erro 5xx do sistema | Página genérica (`OCULTAR_ERROS_DO_SISTEMA=1`) |
| Erro 4xx do sistema | Passa intacto (o e-SUS responde 401/400 sem corpo; o app depende do código) |
| Acesso pelo IP ou domínio desconhecido | HTTPS: TLS recusado, **sem certificado** (que revelaria o domínio). HTTP: conexão fechada sem resposta (`APENAS_DOMINIO=1`) |
| Redirecionamento (ex.: HTTP → HTTPS) | Só o cabeçalho `Location`, **sem corpo** (o corpo padrão do nginx cita "nginx") |

A página não usa SSI: o código e o ID entram direto no `return` do nginx (`erro-paginas.conf`). **Limite conhecido:** o cabeçalho `Server: nginx` continua (sem versão). O nginx oficial não permite removê-lo sem um módulo de terceiros (`headers-more`), que aumentaria a superfície de ataque. Com a Cloudflare na frente (`USAR_CLOUDFLARE=1`), o cabeçalho visto de fora é o da Cloudflare.

## Rotas próprias do servidor (extras)

Para manter no mesmo domínio uma rota que não é do sistema (ex.: um painel de firewall em `/gk/`), crie `/etc/nginx/acesso-restrito/extras/<sistema>/<nome>.conf` com o bloco `location`. O `instalar.sh` não apaga essa pasta. Não crie extras que se sobreponham às rotas restritas.

## Ajustes nos sistemas atrás da proxy

**e-SUS PEC**
- Deixe o e-SUS em **HTTP interno** (`ESUS_UPSTREAM=http://127.0.0.1:8080`). Se ele estiver com HTTPS próprio (certmgr), use `https://127.0.0.1:8080`; as duas formas funcionam.
- Nas configurações de servidor da instalação do e-SUS (administrador da instalação), ajuste o **link da instalação** para `https://<ESUS_DOMINIO>`.
- A porta 80 passa a ser da proxy. O SSL próprio do e-SUS (certmgr) é desligado pela instalação, com backup (veja o passo a passo acima).
- **Instalação no Ubuntu:** gere antes o locale `sudo locale-gen pt_BR.UTF-8`. Sem ele, o PostgreSQL embutido do e-SUS não sobe e o instalador fica parado esperando a porta 5433. Para um ambiente de teste, use `java -jar eSUS-AB-PEC-<versão>-Linux64.jar -console -continue -treinamento`.

### Porta interna: a proxy só protege se ninguém chegar direto no sistema

O instalador do e-SUS deixa o PEC escutando em **`0.0.0.0:8080`**. Na homologação usada nos testes, `http://IP-DO-SERVIDOR:8080/api/graphql` **respondia direto da internet**. Do jeito padrão, a proxy é **contornada**. Por isso:

| | Proteção aplicada |
|---|---|
| **Linux** | O `instalar.sh` cria a tabela nftables `inet acesso_restrito`, que descarta conexões **novas vindas de fora** nas portas internas locais dos sistemas ativos (ex.: 8080 do e-SUS, 3000 do SAIS). O 127.0.0.1 da proxy e as conexões já abertas não são afetados. Fica persistente via `acesso-restrito-firewall.service`. Para desligar (só se outro firewall já fechar essas portas): `BLOQUEAR_ACESSO_DIRETO=0` |
| **Windows** | Rode `proteger-portas.ps1` como Administrador. Ele cria uma regra de **bloqueio** de entrada no Firewall do Windows, que vence regras de liberação criadas por instaladores e não afeta o 127.0.0.1 |
| **Camada extra (opcional)** | No e-SUS, `server.address=127.0.0.1` em `webserver/config/application.properties` faz o PEC escutar só localmente. Confira depois de cada atualização do e-SUS |

O `testar.sh` (modo `externo`) confere que a porta interna **não responde de fora**. Ajuste com `PORTAS_INTERNAS="8080 3000"`.

**[SAIS Relatórios](https://sais.jeaninformatica.com.br/)** (exemplo inativo; para ativar, use `SAIS_ATIVO=1`). No `.env` do SAIS:
```
SSL_DESATIVADO=true
APP_BASE_URL=https://sais.seumunicipio.uf.gov.br
```
A proxy envia `X-Forwarded-For` com o IP real e `X-Forwarded-Proto: https`. O `TRUST_PROXY` padrão do SAIS (1 salto) já funciona.
