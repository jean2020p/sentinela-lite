# Segurança e limites da proteção

Atualização do nginx, vulnerabilidades conhecidas (CVEs) e o que a proxy garante e não garante.

## Limites da proteção (leia)

O Sentinela Lite **reduz riscos, mas não garante que todas as vulnerabilidades sejam mitigadas**, com ou sem a proxy.

**O que a proxy garante, para cada configuração aplicada:**
- **Padrão:** a rota `/reset` e as operações GraphQL de reset ficam **bloqueadas para quem está fora das redes liberadas**.
- **Com as zonas de segurança:** o e-SUS só responde às redes confiáveis cadastradas.
- **Com o firewall restrito:** o servidor só aceita conexões das redes confiáveis, exceto as portas 80/443 da proxy.
- **Com a proxy fechada no firewall:** nem as portas 80/443 ficam abertas. O sistema só é alcançável nas redes confiáveis e nas unidades com agente ativo. Para o resto da internet ficam só a porta dos agentes (`PORTA_AGENTES`, padrão 8443, que responde apenas ao sinal assinado) e a 80 da renovação do certificado.

**O que a proxy NÃO garante:**
- **Proteção dentro das redes confiáveis.** Quem está na Secretaria, na rede local do servidor ou numa unidade cadastrada passa pela proxy como confiável. Um computador infectado, uma senha vazada ou uma pessoa mal-intencionada nessas redes pode explorar falhas do sistema. A proxy não impede isso.
- **Correção das falhas do próprio sistema.** A proxy diminui quem consegue alcançar o e-SUS; ela não corrige o e-SUS, o Windows, o Linux nem o Java.
- **Proteção quando a configuração está errada ou desligada.** Firewall do Windows desligado, porta interna do e-SUS aberta para a internet ou recursos adicionais desligados deixam o sistema exposto. O diagnóstico ("Verificar se está tudo certo") aponta esses casos.
- **Acesso que chega pela própria máquina.** Conexões vindas de `127.0.0.1` contam como rede interna. Se você publicar o e-SUS por um túnel ou proxy que roda no próprio servidor, todos os visitantes chegam como `127.0.0.1` e a proteção do `/reset` não vale para eles. Exemplos: Cloudflare Tunnel (`cloudflared`), ngrok, ou outro site do nginx repassando para a 443. Publique pela porta 443 da proxy, sem intermediário local.
- **Canais que a proxy não inspeciona.** A proxy confere o corpo de cada pedido GraphQL (HTTP). Se uma versão do e-SUS passar a aceitar operações por WebSocket, ou por outra rota que faça o mesmo reset, esse canal precisa ser incluído na proteção. A cada versão nova do PEC, rode `testes/operacoes-reset-esus.py` no instalador novo.

**Por isso, mantenha sempre:**
- o e-SUS, o sistema operacional e o Java atualizados;
- antivírus e Firewall do Windows ligados;
- senhas fortes e acesso administrativo só para quem precisa;
- backups do banco de dados do e-SUS, feitos e testados.

**Fora do propósito desta versão** (podem ficar numa camada própria): prova de trabalho (PoW). O bloqueio automático de robôs, o bloqueio por país e o [painel administrativo](10-painel.md) já fazem parte.

## Segurança do próprio nginx (CVEs)

Uma proxy de segurança rodando sobre um nginx vulnerável troca uma brecha por outra. Por isso o projeto **só aceita versões sem vulnerabilidades conhecidas**. O `verificar-nginx` consulta **na hora** os [avisos oficiais](https://nginx.org/en/security_advisories.html) e lista as CVEs que atingem a versão instalada. Sem internet, usa a lista local [`versoes-seguras.conf`](../../versoes-seguras.conf):

| Ramo | Versão mínima (revisão 2026-11-30) |
|---|---|
| stable | **1.30.8** |
| mainline | **1.31.10** |

Em 2026 o nginx publicou mais de 35 CVEs, várias com possível execução de código (`rewrite`, `map`, HTTP/2, HTTP/3, `ssi`, resolver). Toda versão anterior às da tabela tem falhas conhecidas. **O `nginx-1.24.0` para Windows, muito usado, está nessa situação.**

**Verificação automática**
- `instalar.sh` (Linux) roda `verificar-nginx.sh` e **se recusa a instalar** sobre um nginx vulnerável. Para forçar, ciente do risco: `ACEITAR_NGINX_VULNERAVEL=1`.
- No Windows, rode `verificar-nginx.ps1` na pasta do nginx (`-EventLog` registra o alerta no Log de Eventos).
- Linux e Windows: a [atualização automática](03-instalacao-linux.md#instalador-guiado-e-passo-a-passo-manual) mantém o nginx em dia sem depender de alguém lembrar.

**Linux: use o repositório oficial do nginx.org.** O nginx das distribuições (ex.: Ubuntu 22.04 = 1.18.0 com correções aplicadas pela Canonical) recebe os patches com atraso. Em 30/11/2026, o Ubuntu 22.04 ainda tinha **7 CVEs sem correção**, entre elas a CVE-2026-118899 (loop infinito ao ler o corpo da requisição em TLS 1.3), que afeta diretamente esta proxy. Instale o pacote oficial:

```bash
sudo ./saida/linux/instalar-nginx-oficial.sh
```

O script confere o fingerprint da chave `573B FD6B 3D8F BC64 1079 A6AB ABF5 BD82 7BD9 BF62`, faz backup de `/etc/nginx`, remove os módulos dinâmicos da distribuição e preserva `sites-enabled/`. Depois disso, `apt upgrade`/`dnf upgrade` trazem cada correção no dia em que ela sai.

**Windows: `atualizar-nginx.ps1` faz isto sozinho** (veja a [instalação](05-esus-producao.md#windows)). Para conferir manualmente:

```bash
# no Git Bash
curl -O https://nginx.org/download/nginx-1.30.8.zip -O https://nginx.org/download/nginx-1.30.8.zip.asc
curl -O https://nginx.org/keys/pluknet.key && gpg --import pluknet.key   # chave de quem assinou (ver .asc)
gpg --verify nginx-1.30.8.zip.asc nginx-1.30.8.zip                      # deve dizer "Good signature"
```

Pare o nginx (`nginx -s quit`), troque o `nginx.exe` (mantenha a sua `conf\`) e rode `verificar-nginx.ps1`.

**Endurecimento já aplicado na configuração gerada**

| Medida | Por quê |
|---|---|
| HTTP/2 e HTTP/3 **desligados** | Concentram a maior parte das CVEs de 2024–2026. Não fazem diferença para o e-SUS |
| `ssl_session_tickets off` | Falha de forja de sessão em tickets TLS (CVE-2026-97629) |
| `ssl_early_data off` (0-RTT) | CVE-2026-132779 e ataques de replay |
| Sem `resolver`, `alias`/`try_files`, `mail`, `stream`, `mp4`, `dav`, `slice` | Módulos com CVEs recentes ficam fora da configuração |
| **Sem SSI** (a página usa `return` com variáveis) | Elimina a classe da CVE-2026-56434 |
| `server_tokens off` + respostas genéricas | Não expõe versão, nem página padrão do nginx |
| Limite por IP (`limit_req`/`limit_conn`) e tempo limite do cliente | Reduz falhas de negação de serviço (consumo de CPU, laços, conexões lentas) e tentativas em massa |
| Confinamento systemd (Linux) | Se uma falha for explorada, o processo fica sem escrita no sistema e sem novos privilégios |

### Matriz de mitigação: dá para tratar sem atualizar?

Cada CVE só é explorável se a configuração usar o recurso afetado. Análise das CVEs que atingem versões antigas (ex.: 1.18, 1.24), contra a configuração **gerada por este projeto**. Condições conforme o [CHANGES](https://nginx.org/en/CHANGES-1.30) oficial.

| Situação | CVEs (recurso afetado) | Na nossa configuração |
|---|---|---|
| **Neutralizada: recurso não usado** | HTTP/2 (CVE-2026-123007, -123633, -42926; 2019-9511/13/16) · HTTP/3 (2024-24989/24990/31079/32760/34161/35200, 2026-121810, -95101, -42530, -40460, -90439) · mail (2026-113425, -27651, -28753, 2025-53859) · stream (2026-120967, -123640, -28755) · resolver (2026-123634, -40701, 2021-23017) · alias/try_files (2026-125283, -15176) · mp4/dav/slice (2024-7347, 2026-27654, -27784, -32647, -60005, 2022-41741/42) · scgi/uwsgi/grpc (2026-42946, -42055) · módulo charset (2026-48142, -42934) · AIO (2026-97205) · PROXY protocol (2026-120993) | Não exploráveis: o recurso não aparece na configuração |
| **Neutralizada: diretiva desligada** | tickets TLS (2026-97629) · 0-RTT (2026-132779) | `ssl_session_tickets off`, `ssl_early_data off` |
| **Neutralizada: condição ausente** | SSI (2026-56434) · certificado de cliente (2025-23419) · backend HTTPS (2026-1642) | SSI não é usado; sem certificado de cliente; backend em HTTP interno. Se usar `UPSTREAM=https://` num nginx antigo, a 2026-1642 volta a valer |
| **Mitigável temporariamente** | corpo da requisição em TLS 1.3 (2026-118899) | `TLS_PROTOCOLOS=TLSv1.2` até atualizar |
| **NÃO mitigável com segurança** | módulo `rewrite` (2026-42945, "requisição especialmente formada"; 2026-9256) · `map` com regex (2026-42533) | Usamos `if`/`return` (rewrite) e `map` com regex, que são o núcleo da proteção. As condições exatas não são públicas a ponto de garantir que não são alcançáveis. **Só a atualização resolve** |

**Conclusão: mitigar ajuda, mas não resolve sozinho.**
- Com a configuração deste projeto, a grande maioria das CVEs não é explorável, mesmo num nginx antigo.
- Sobram falhas no núcleo que a proxy precisa usar (`rewrite`, `map`). Para elas não há configuração alternativa segura.
- Cada aviso novo pode atingir outro recurso.
- Por isso a regra do projeto é: **versão corrigida obrigatória** (checada pelo `instalar.sh`/`verificar-nginx`), **mais** endurecimento como segunda camada, para o intervalo entre a publicação de uma CVE e a atualização.

> O endurecimento **reduz a superfície de ataque, mas não substitui a atualização**. Mantenha o nginx nas versões da tabela.
