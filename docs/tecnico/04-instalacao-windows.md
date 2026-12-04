# Instalação no Windows

O instalador gráfico, a instalação manual, a compilação do instalador e as limitações do nginx para Windows.

## Instalador gráfico (recomendado)

Um único `sentinela-lite_setup_v1.2.1_Windows.exe`, com **tudo embutido**:
- nginx oficial (assinatura PGP conferida no build);
- NSSM;
- **win-acme**, para o certificado Let's Encrypt (já traz o próprio runtime .NET);
- as chaves PGP do nginx, para a atualização automática;
- gerador, templates e scripts.

Não depende de Git, Python, OpenSSL, gpg nem de nada instalado antes: usa só o que já vem no Windows (PowerShell e .NET).

| Etapa | O que acontece |
|---|---|
| Pasta | `C:\Program Files\nginx-acesso-restrito` (o agente da UBS vai para `C:\Program Files\nginx-acesso-restrito-agente`). Em `C:\`, qualquer usuário consegue criar pastas e arquivos; em `Program Files`, só Administradores alteram. Os dados em `C:\ProgramData\nginx-acesso-restrito-ip` (estado original, backups com as chaves dos certificados, backup do e-SUS) ficam restritos a SYSTEM e Administradores |
| Perguntas | **Nenhuma**: só os Termos. A 1ª instalação cria o `proxy\.env` mínimo: `PAINEL=1`, `LIBERAR_REDE_LOCAL=1` e `SISTEMAS=ESUS` com `ESUS_ATIVO=0`. O nginx sobe **só com o painel** (porta 8090, rede interna), sem ocupar a 80/443, e o e-SUS não é tocado |
| Configuração inicial | A última tela mostra o endereço e a chave de instalação; **Concluir** abre o navegador na [configuração inicial](10-painel.md#configuração-inicial-criar-o-administrador). Lá se cria o administrador e se cadastra o e-SUS (domínio, endereço interno, rede interna, e-mail do certificado e textos da página). Ao aplicar, a reconfiguração prepara o e-SUS e emite o certificado |
| Configuração | `configurar-windows.ps1`: gera e instala com **backup e reversão automática** (se o `nginx -t` falhar, nada muda) |
| Serviço | `nginx-acesso-restrito` via NSSM, início automático, conta **LocalService** (sem privilégios; volta para SYSTEM só se não subir) |
| Permissões | Só administradores alteram a pasta; o serviço escreve apenas em `logs\` e `temp\`; certificados legíveis só pelo serviço |
| Firewall | Libera para o `nginx.exe` a 80, a 443 (com sistema cadastrado), a porta do painel (8090; quem não é da rede interna tem a conexão fechada pelo nginx) e, com a proxy fechada no firewall, a `PORTA_AGENTES` (padrão 8443). **Fecha para fora a porta interna** do e-SUS (8080). **Só funciona com o Firewall do Windows ligado**: se estiver desligado na rede em uso, o instalador avisa (a proxy seria contornada pela 8080) |
| Certificado | Emitido ao aplicar o primeiro sistema (ou na instalação automatizada, com `/DOMINIO=`), com o win-acme embutido, e renovado sozinho. Se não puder ser emitido, por exemplo porque o domínio ainda não aponta para o servidor ou a porta 80 está fechada, o instalador explica o motivo e a proteção segue no ar com um certificado provisório. Para tentar de novo: menu Iniciar → *Emitir certificado HTTPS* |
| Rede local | Opção marcada por padrão: a faixa local do servidor (ex.: `192.168.0.0/24`) é detectada sozinha e liberada. Com o servidor dentro da Secretaria, os computadores chegam por ela, não pelo IP público |
| Tarefas | Verificação diária de CVEs (Log de Eventos), conferência diária ("Verificar se está tudo certo") e atualização automática do nginx. A assinatura de cada versão nova é conferida pelo próprio .NET (`assinatura-pgp.ps1`) |
| Atualização | Rodar o instalador novo: detecta a versão, **bloqueia downgrade**, preserva `.env`, certificados, logs e backups. Mantém a pasta da instalação anterior. Para levar uma instalação antiga de `C:\nginx-acesso-restrito` para `Program Files`: desinstale (o backup vai para o `ProgramData`), instale de novo e rode **Restaurar backup**. Zonas, bloqueios, agentes, contas do painel e certificados voltam |
| Menu Iniciar | **Painel administrativo**, **Painel: nova chave de instalação** (a chave venceu: gera outra e abre a tela), **Painel: criar administrador** (cria a conta pelo terminal, sem navegador), **Reaplicar configuração**, **Verificar conexão com o e-SUS**, **Alterar configuração** (janela com os campos; valida, salva e aplica; se falhar, volta a anterior), **Verificar se está tudo certo**, **Emitir certificado HTTPS**, **Zonas e bloqueios de IP** (menu com bloqueios, unidades e agentes), Backups e reversão, Configuração avançada (`.env`), Log da instalação, Licença, **Restaurar backup**, Desinstalar |
| Desinstalador | Ícone próprio. Faz backup da configuração em `C:\ProgramData\nginx-acesso-restrito-ip\backup-desinstalacao-*` (com a configuração e as contas do painel, que saem do lugar em uso), remove serviço, firewall, tarefas e a pasta. Instalar de novo começa do zero (configuração inicial e chave de instalação novas). `/MANTER_ESUS=1` deixa o e-SUS como está |
| Restaurador | `nginx-acesso-restrito-restaurar.exe` (menu **Restaurar backup**; `C:\sentinela-lite-backup\restaurar-backup.exe`, que sobrevive à desinstalação; também avulso em Releases). Não instala nada. Duas linhas: **estado original** (tudo como antes do Sentinela, com ou sem a proxy: desinstala se preciso, e-SUS e SAIS ao original, política do Firewall de antes; `/VERYSILENT /ORIGINAL=1`) e **backup do Sentinela** (só com a proxy instalada; sem ela, avisa para instalar antes; lista as desinstalações e os backups do Sentinela, também da segunda cópia; guarda o estado atual, restaura e reaplica, voltando sozinho se falhar; `/VERYSILENT /BACKUP=ultimo` ou `/BACKUP=<nome>`). Código de saída 0 = restaurado |
| Reinstalar por cima (reparar) | Mesma versão já instalada: o instalador pergunta se quer **reinstalar / reparar** e troca só os arquivos do programa. Configuração, certificados e backups ficam como estão |

**Instalação em lote (sem nenhuma tela):** `/VERYSILENT` sozinho instala como acima (só o painel; o e-SUS se cadastra depois, no navegador). Com `/DOMINIO=`, a instalação já cadastra o e-SUS, sem passar pelo painel:

```bat
sentinela-lite_setup_v1.2.1_Windows.exe /VERYSILENT /IPS=203.0.113.10 /DOMINIO=esus.seumunicipio.uf.gov.br /EMAIL=ti@seumunicipio.uf.gov.br
```

| Parâmetro | Obrigatório | O que define |
|---|---|---|
| `/IPS=` | com `/DOMINIO` (ou `/REDELOCAL=1`) | IP público da Secretaria e outras redes internas, separados por vírgula |
| `/DOMINIO=` | não | Domínio do e-SUS. Com ele, a instalação já cadastra o e-SUS (modo automatizado) e os outros parâmetros valem |
| `/EMAIL=` | com `/DOMINIO` | E-mail do certificado Let's Encrypt |
| `/UPSTREAM=` | não (`http://127.0.0.1:8080`) | Endereço interno do e-SUS |
| `/MUNICIPIO=` | não | Município, na página de bloqueio |
| `/REDELOCAL=0` | não (padrão `1`) | Não liberar a rede local do servidor |
| `/PAINEL=0` | não (padrão `1`) | Com `/DOMINIO`: instalar sem o painel administrativo |
| `/ZONAS=1`, `/AGENTES=1`, `/FIREWALL=1`, `/PROXYRESTRITA=1` | não (desligados) | [Recursos adicionais](06-recursos-adicionais.md#configurações-adicionais-opcionais). `/AGENTES` liga junto as zonas; `/PROXYRESTRITA` liga os outros três |
| `/GESTAO=` | com `/FIREWALL` ou `/PROXYRESTRITA` | IPs fixos da equipe de TI |
| `/PORTAAGENTES=` | não (`8443`) | Porta do sinal dos agentes com a proxy fechada |
| `/PERMITIRDOWNGRADE=1` | não | Aceitar instalar esta versão por cima de uma **mais nova** (volta de propósito, ex.: problema crítico na versão nova). Sem ele, o downgrade é recusado. Veja [Versões](07-backup-e-reversao.md#versões-atualização-reversão-e-downgrade) |

Os parâmetros só valem na **primeira** instalação; numa atualização, a configuração existente é mantida.

**Compilar o instalador** (código aberto: tudo é reproduzível a partir do repositório). Requer só o [Inno Setup 6](https://jrsoftware.org/isinfo.php):

```powershell
powershell -ExecutionPolicy Bypass -File instalador-windows\compilar.ps1   # saída em releases\
```

O script:
1. baixa a última versão *stable* do nginx e **confere a assinatura PGP** com as chaves publicadas pelo nginx.org, usando o verificador próprio em .NET (`scripts/assinatura-pgp.ps1`, sem gpg);
2. baixa o NSSM 2.24 e o win-acme 2.4.1 e **confere o SHA-256** fixado de cada um;
3. compila o desinstalador (`desinstalador.iss`), o restaurador (`restaurador.iss`) e o instalador (`nginx-acesso-restrito.iss`). Nenhum binário fica no repositório. Os ícones são gerados por `instalador-windows/icones/gerar_icones.py`.

## Instalação manual

1. Baixe o nginx **stable** mais recente em <https://nginx.org/en/download.html>, confira a assinatura (veja [Segurança do próprio nginx](08-seguranca.md#segurança-do-próprio-nginx-cves)) e extraia na pasta escolhida (de preferência dentro de `C:\Program Files`, que só Administradores alteram) (ex.: `C:\nginx`).
2. Rode `.\gerar.ps1` e instale (PowerShell como Administrador). O instalador faz backup completo, roda `nginx -t` e, se falhar, volta sozinho:
   ```powershell
   cd saida\windows; .\instalar.ps1 -Pasta C:\nginx
   ```
3. Se o nginx ainda não estiver rodando: `cd C:\nginx; start nginx`.
4. Recarregar depois de mudanças manuais: `C:\nginx\recarregar-nginx.bat`.
5. Para rodar como serviço, use **NSSM** ou **WinSW** (veja as limitações abaixo).
6. **Atualização automática** (PowerShell como Administrador; copie também o `assinatura-pgp.ps1` e a pasta `chaves-nginx` com as chaves de <https://nginx.org/en/pgp_keys.html>):
   ```powershell
   cd C:\nginx; .\atualizar-nginx.ps1 -Simular     # baixa e confere a assinatura, sem trocar nada
   .\atualizar-nginx.ps1 -Agendar                   # tarefa diária às 04:00 (SYSTEM)
   # se o nginx roda como serviço: .\atualizar-nginx.ps1 -Agendar -Servico nginx
   ```
   O script pega a última versão do mesmo ramo no nginx.org, **confere a assinatura PGP** com as chaves publicadas pelo nginx.org (recusa se não bater), troca só o `nginx.exe`, roda `nginx -t` e sobe de novo. Se algo falhar, volta o `nginx.exe` anterior. Resultado no Log de Eventos (Aplicativo, origem `nginx-acesso-restrito`).

## Limitações do nginx para Windows

O nginx funciona no Windows, mas o próprio projeto classifica essa versão como **beta** ([nginx.org/en/docs/windows.html](https://nginx.org/en/docs/windows.html)). Atende bem a uma secretaria com uso moderado. Para alto volume, prefira Linux, ou nginx numa VM/container Linux dentro do host Windows.

| Limitação | Impacto | O que fazer |
|---|---|---|
| **Só usa `select()`**. Vários workers podem subir, mas **só um trabalha** | Desempenho bem menor que no Linux (`epoll`) | `worker_processes 1` (já configurado) |
| **Máximo de ~1024 conexões simultâneas** (binário compilado com `FD_SETSIZE=1024`) | Acima disso, recusa conexões. O e-SUS usa WebSocket, que mantém conexões abertas | `worker_connections` ≤ 1000. Muitos usuários simultâneos → Linux |
| **Binário oficial de 32 bits** | Pouca memória por processo | Suficiente para proxy |
| **Não roda como serviço** nativamente | Não sobe sozinho após reiniciar | **NSSM** ou **WinSW** |
| **Conjunto fixo de módulos**, sem módulos dinâmicos, **sem njs/Lua** | Sem ModSecurity/GeoIP2. Inspeção de corpo só via `map` (a técnica usada aqui) | Confira com `nginx -V`: `geo`, `map`, `realip`, `limit_req` e `ssl` estão incluídos |
| **Proxy UDP não suportado** | – | Não afeta este uso |
| **OpenSSL embutido envelhece** (ex.: 1.24.0 traz OpenSSL 1.1.1, fora de suporte) | Correções de TLS dependem de trocar o nginx | Use sempre a versão *stable* mais recente |
| **Sem atualização automática nativa** (não há repositório nem `unattended-upgrades`) | Sem ajuda, instalações Windows ficam semanas ou meses vulneráveis | `atualizar-nginx.ps1 -Agendar` (baixa, confere a assinatura PGP, troca e volta se falhar). Para produção exposta, prefira Linux com o repositório oficial |
| **Sem confinamento equivalente ao systemd** | Uma falha explorada roda com as permissões da conta do nginx | Rode o serviço (NSSM/WinSW) com uma conta **sem privilégios**, nunca como Administrador |
| **Sem logrotate**, e logs ficam travados enquanto o nginx roda | Log cresce sem limite | Tarefa agendada: renomear o log + `nginx -s reopen` |
| **Caminhos**: `include` e `ssl_certificate` relativos à pasta **`conf\`**; `root` e logs relativos à pasta do nginx | Erro `BIO_new_file() failed` / include não encontrado | O gerador já escreve os caminhos certos (`../ssl/...`) |
| **Let's Encrypt**: o Certbot deixou de suportar Windows | – | `letsencrypt.ps1` usa o **win-acme** |
| **Firewall do Windows** bloqueia 80/443 por padrão | Ninguém acessa de fora | O instalador gráfico já cria a regra. Na instalação manual, libere as portas no Windows Defender Firewall |
