# Painel administrativo

O painel administrativo é a forma de configurar e acompanhar a proxy pelo navegador. Por ele dá para:

- liberar e bloquear IPs;
- criar os tokens dos agentes e ver se estão conectados;
- cadastrar hosts e clientes;
- ligar e desligar recursos;
- ver de onde vêm os acessos;
- ver se o sistema está **operando normalmente**.

Vem **desligado** (`PAINEL=0`). Desligado, a configuração feita por ele continua valendo, só não há mais acesso pela interface.

## Ligar

No `.env`:

```ini
PAINEL=1
PAINEL_DOMINIO=painel.seumunicipio.ba.gov.br   # domínio só do painel (vazio = só pelo próprio servidor)
PAINEL_EXTERNO=0                               # 0 = só a rede interna abre; 1 = de fora também, com 2FA
```

Depois de editar o `.env`, aplique a configuração de novo:

- **Linux:** gere e instale de novo (`./gerar.sh` e `sudo ./saida/linux/instalar.sh`, ou o `instalar-linux.sh`).
- **Windows:** menu Iniciar > Sentinela Lite > **Reaplicar configuração**.

Em seguida, crie o administrador (um só, criado apenas no servidor, nunca pela web):

| Linux | Windows |
|---|---|
| `sudo acesso-restrito painel criar-admin` | menu Iniciar > Sentinela Lite > **Painel: criar administrador** |

Abra `https://<PAINEL_DOMINIO>/`. Na primeira entrada, ligue a verificação em duas etapas em **Minha conta** e guarde os códigos reserva.

Sem `PAINEL_DOMINIO`, o painel só abre no próprio servidor. No Linux, use um túnel SSH:

```bash
ssh -L 18091:127.0.0.1:18091 usuario@servidor
```

Depois abra `http://127.0.0.1:18091` no seu computador.

## Variáveis

| Variável | Padrão | O que faz |
|---|---|---|
| `PAINEL` | `0` | `1` instala e liga o painel |
| `PAINEL_DOMINIO` | vazio | Domínio do painel, com HTTPS (Let's Encrypt ou `PAINEL_SSL=arquivo` com `PAINEL_SSL_CERT`/`PAINEL_SSL_KEY`). Não pode ser o domínio de um sistema |
| `PAINEL_EXTERNO` | `0` | `0` = só a rede interna (`IPS_LIBERADOS`) abre o painel. `1` = de fora também, e aí só entra quem tem a verificação em duas etapas ligada. Com `GEOBLOQUEIO=1`, de fora só dos países permitidos |
| `PAINEL_2FA` | `0` | `1` = exige a verificação em duas etapas de todos, também na rede interna |
| `PAINEL_SESSAO_MIN` | `15` | Minutos sem uso até a sessão cair (5 a 480) |
| `PAINEL_IPINFO_TOKEN` | vazio | Opcional: token do ipinfo.io para mostrar cidade e provedor ao consultar um IP |
| `PAINEL_PORTA` | `18091` | Porta local do painel (só em 127.0.0.1) |

As variáveis `PAINEL_*` só valem no `.env`: o próprio painel não pode mudá-las.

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
