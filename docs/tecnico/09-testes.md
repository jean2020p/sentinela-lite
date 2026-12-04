# Testes

Como testar uma instalação e o que os testes automáticos conferem a cada mudança.

## Testar uma instalação

```bash
# de uma máquina FORA da rede da Secretaria: tudo do reset deve ser bloqueado
./testes/testar.sh esus.seumunicipio.uf.gov.br externo
# de DENTRO da rede: deve liberar
./testes/testar.sh esus.seumunicipio.uf.gov.br interno
```

O script confere:
- as rotas comuns liberadas (sem erro 5xx);
- o redirecionamento HTTP → HTTPS, **sem corpo**;
- um erro do próprio nginx (400) saindo com a página genérica;
- `/reset` e as variações de caminho que o backend Java resolve como `/reset` (caixa, barra dupla, travessia `..`, parâmetro de matriz `/;x/reset`, travessia com ponto e vírgula `/x/..;/reset`, letras codificadas), e que rotas comuns com `;jsessionid` **continuam livres**;
- as operações GraphQL de reset, incluindo tentativas de evasão (lote, alias, escape `\u`, GET, Content-Type, Content-Encoding, corpo vazio);
- que a página de bloqueio traz o ID e **não cita "nginx"**;
- que a porta interna não responde de fora;
- com `TESTAR_LIMITE=1`, uma rajada de 1500 requisições para conferir o **429** (só em homologação).

## Testes automáticos (GitHub Actions)

A cada envio e a cada pull request, o GitHub Actions roda a suíte completa ([`.github/workflows/testes.yml`](../../.github/workflows/testes.yml)) em máquinas limpas. **Fora da rede** é simulado saindo do endereço `127.0.0.2`: a proxy só confia em `127.0.0.1` e nos IPs liberados. Assim, um único servidor testa os dois lados.

| Etapa | Onde | O que confere |
|---|---|---|
| **Estático** | Ubuntu 24.04 | Sintaxe de todos os scripts (bash, PowerShell, Python), `shellcheck`, caracteres de controle e codificação dos `.ps1` |
| **Paridade** | Windows Server 2022 | `gerar.sh` e `gerar.ps1` geram a **mesma** configuração, byte a byte, em 6 cenários (inclusive proxy fechada com a porta dos agentes trocada); e os dois **recusam** 14 cenários inválidos **pelo motivo certo** (cada fixture traz a linha `# espera:` com o erro esperado): autoassinado, injeção no certificado, no e-mail e na pasta, domínio com `https://`, endereço interno com caminho, sem e-mail, opção inválida, zonas só com separadores, porta dos agentes 443, acima de 65535 ou com zero na frente, proxy fechada sem firewall ou com Cloudflare |
| **Linux de ponta a ponta** | Ubuntu 22.04 e 24.04 | Gera os **pacotes `.tar.gz`** (os da página Releases) e instala a partir deles: **instalação nova** pelo `instalar-linux.sh` sem perguntas (nginx oficial instalado sozinho; só a porta do painel, sem ocupar a 80/443; e-SUS intocado; setup), o **primeiro sistema** aplicado pelo `config aplicar` (como o assistente do painel) e "mudar a configuração depois" (`.env` da pasta); `/reset` e GraphQL de fora e de dentro (lista completa do `testar.sh`); erros genéricos (500, 502, 413) sem citar o nginx; limite por IP (429); acesso só pelo domínio; bloqueio de IP; zonas e bloqueado vencendo a zona; agentes das UBS (sinais adulterados, horário velho ou repetido, replay, token errado, IP diferente, **token copiado para outra máquina** e `desvincular`, token revogado, **revogação durante sinais** sem o IP voltar, permissões dos tokens); agente real e **instalador do agente** pelo pacote (instalar e `--remover`); firewall restrito com a **trava anti-bloqueio de SSH** (inclusive pelo `sudo`, sem `SSH_CLIENT`); proxy fechada no firewall e **troca da porta dos agentes** (9443); instalação quebrada voltando sozinha com `/etc/nginx` idêntico; reversão e remoção; segunda cópia em `/etc/sentinela-lite-backup` (root, 700); **desinstalar** e reinstalar **do zero** (inclusive com restos de uma remoção da 1.2.0 e com o pacote em outra pasta); **restaurador** nas duas linhas (backup do Sentinela com o `.env` idêntico, recusado sem a proxy; estado original com e sem a proxy) |
| **Windows de ponta a ponta** | Windows Server 2022 | Compila o instalador e instala em modo silencioso numa máquina sem nada; proteção do `/reset` com a **mesma lista de ataques do Linux** (`testar.sh` pelo bash do Git); erros genéricos (500, 502, 413, stack trace); só domínio; bloqueio (inclusive na porta 80); janela "Alterar configuração"; zonas e bloqueado vencendo a zona; agentes (os mesmos sinais recusados do Linux, token copiado e `desvincular`, token revogado, **revogação durante sinais** com os arquivos íntegros); **permissões**: usuários comuns não leem `.env`, tokens nem logs, e o nginx só lê as listas de rede; lista dinâmica recriada continua legível; instalador do agente; firewall restrito; proxy fechada e **troca da porta dos agentes** (9443); assinatura do nginx sem gpg (original aceito, 1 byte alterado recusado); **atualização do nginx com o serviço no ar**; desinstalação com backup no ProgramData e na segunda cópia `C:\sentinela-lite-backup` (**só administradores**; uma junção plantada no lugar é posta de lado); **reinstalação do zero** (chave de instalação nova) e o **restaurador** nas duas linhas (backup do Sentinela com a configuração idêntica; recusado sem a proxy; estado original com e sem a proxy); **instalação nova sem parâmetros** (só a porta do painel, sem ocupar a 80/443; e-SUS intocado; setup também por `localhost` em IPv6) e o primeiro sistema aplicado pelo `config aplicar` |

Os mesmos roteiros rodam à mão, **só em máquina descartável** (eles instalam, quebram de propósito e removem):

```bash
sudo bash testes/ci/cenarios-linux.sh                                           # Linux
powershell -ExecutionPolicy Bypass -File testes\ci\paridade.ps1                 # Windows (Git Bash instalado)
powershell -ExecutionPolicy Bypass -File testes\ci\cenarios-windows.ps1 -Instalador (Get-Item releases\sentinela-lite_setup_v*_Windows.exe).FullName
```

Para localizar um ID informado por um usuário:

```bash
grep "id=0521f1a8efa4319780413b35c83a47fa" /var/log/nginx/acesso-restrito-access.log
```
```powershell
findstr "id=0521f1a8efa4319780413b35c83a47fa" C:\nginx\logs\acesso-restrito-access.log
```

## Testado em

| Ambiente | nginx | Resultado |
|---|---|---|
| **Ubuntu 22.04 (homologação real) + e-SUS PEC 5.6.5 real** (treinamento, instalado pelo instalador oficial), domínio real com Let's Encrypt | **1.30.8 oficial** (nginx.org), instalado com `instalar-nginx-oficial.sh` a partir do 1.18 da distribuição | **Externo 20/20 (com rajada), interno 6/6.** Acesso pelo IP: TLS recusado sem certificado. Reversão: `--ultimo` devolveu o estado anterior; instalação com configuração quebrada voltou sozinha (28 arquivos com conteúdo idêntico ao de antes); `--remover` tirou tudo (o nginx seguiu ativo para os outros sites) e a remoção foi desfeita com o backup automático. Zonas (`ESUS_ZONAS=UBS_TESTE`): fora da zona 404 genérico, na zona 200, bloqueado (mesmo na zona ou com a faixa /24 bloqueada) 404, porta 80 fechada para bloqueado; listas preservadas na reinstalação. A tela do PEC e o GraphQL funcionam pela proxy. O reset de dentro chega ao e-SUS; de fora, recebe 404. Porta 8080 fechada para fora. Confinamento ativo; atualização automática conferida (reinstalação do pacote → troca a quente; binário trocado à força → `pos-atualizacao.sh` reiniciou e registrou). Rajada de 1500 → ~950 respostas 429 com a página genérica. Renovação do certificado OK |
| Windows 10 | 1.24.0 | Externo 14/14, interno 5/5 (versão anterior do projeto). Serve só para validar a configuração: **versão vulnerável**. `atualizar-nginx.ps1 -Simular`: download e assinatura PGP conferidos; zip adulterado é recusado. `instalar.ps1`/`reverter.ps1` testados com um `nginx.exe` simulado: instalar, reinstalar, reverter, instalação quebrada (volta sozinha, arquivos idênticos), remover (volta o `nginx.conf` de fábrica) e desfazer a remoção. Instalador gráfico: compilado com nginx 1.30.8 (assinatura conferida) e NSSM 2.24 (hash conferido) |
| **Windows 10 Pro 64 bits, máquina limpa** (sem Git, sem OpenSSL) | **1.30.8 oficial**, pelo instalador gráfico (`/VERYSILENT`) | Instalou, gerou o certificado via .NET, serviço como **LocalService**, firewall e tarefa criados. **Externo 19/20 com rajada** (429 ok): a única falha foi a porta 8080, porque o **Firewall do Windows estava desligado** nessa máquina; com o firewall ligado, 8080 ficou fechada de fora e a proxy seguiu respondendo. O instalador passou a **detectar e avisar** esse caso. Atualização (`.env` preservado), `reverter.ps1 -Ultimo` com o serviço no ar e desinstalador (remove serviço, firewall, tarefas, registro e pasta; backup em ProgramData) testados. Zonas e bloqueios pelo `acesso-restrito.bat`: fora da zona 404, na zona 200, bloqueado 404, removido 404, tudo registrado no log |
| **Agentes das UBS + firewall restrito** (homologação Ubuntu e Windows 10) | 1.30.8 | <ul><li>**Sinal:** fora da zona 404; depois do sinal do agente 200. Mesmo IP não toca o nginx nem o log; troca de IP sob 300 requisições simultâneas, todas 200.</li><li>**Recusados:** replay, token errado, horário fora da janela e corpo adulterado. Revogar tira o IP na hora (volta a 404).</li><li>**Vínculo:** vínculo da máquina e `ALERTA` para outro PC.</li><li>**Firewall restrito**, com a origem fora das redes confiáveis: SSH, RDP, WinRM, SMB, LDAP, Postgres e 8080 **fechados**; 80/443 abertos (e-SUS 200 para a unidade); ping responde. Reaplicar devolveu o acesso.</li><li>**Agente Windows:** instalador, tarefa a cada minuto, atalho de emergência e diagnóstico OK.</li></ul> |
| Ubuntu 22.04 (VM) | 1.18.0 da distribuição | Externo 14/14, interno 5/5. **Tem CVEs pendentes**: o `instalar.sh` recusa essa versão |

Frontends analisados: e-SUS PEC **5.6.1** e **5.6.5**. Valide no seu ambiente com `testes/testar.sh` e `testes/operacoes-reset-esus.py`.

**Lições da migração real (já tratadas no `instalar-nginx-oficial.sh`):**
- Mantém o mesmo `include` de `sites-enabled` do `nginx.conf` antigo. Exemplo: `*.conf` não carrega backups `*.disabled`.
- Desativa o `default.conf` do pacote oficial.
- Reinstala o `python3-certbot-nginx`, que a remoção dos módulos da distribuição levaria junto.
- Se outro site usa `listen ... http2` (sintaxe obsoleta), o HTTP/2 vale para todos na porta. Troque por `http2 on;` no server daquele site.
