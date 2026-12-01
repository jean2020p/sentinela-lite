# e-SUS de produção: instalar e reverter

Como a instalação prepara o e-SUS (SSL próprio, portas) com backup, e como devolver tudo ao estado original.

## Visão geral

A proxy precisa de três coisas no e-SUS do município: **sem o SSL próprio** (certmgr; quem faz o HTTPS é a proxy), **fora das portas 80/443** (passam a ser da proxy) e, opcionalmente, **escutando só em 127.0.0.1**. O instalador faz isso sozinho (`ESUS_PREPARAR=auto`, padrão), **com backup**, e a remoção da proxy devolve o e-SUS **exatamente ao estado anterior** (mesmos arquivos, SSL, porta e certificado), como se nada tivesse acontecido.

**O que é guardado do e-SUS** antes de qualquer mudança: `webserver/config/application.properties` e a pasta `webserver/certmgr/config` inteira (`ssl.properties`, `container.p12`, chaves). O primeiro backup é o **original** e nunca é apagado.

| | Linux | Windows |
|---|---|---|
| Pasta do e-SUS | `/opt/e-SUS/webserver` (`ESUS_DIR`) | `C:\Program Files\e-SUS\webserver` (ou a do serviço `e-SUS-PEC`) |
| Backups do e-SUS | `/var/backups/acesso-restrito/esus/` | `C:\ProgramData\nginx-acesso-restrito-ip\esus\` (sobrevive à desinstalação) |

## Antes de começar (os dois sistemas)

1. Avise os usuários: o e-SUS **reinicia** (o PEC leva de 1 a 3 minutos para voltar).
2. Faça o backup do banco do e-SUS como de costume (a proxy não mexe no banco, mas é boa prática antes de qualquer manutenção).
3. Veja o que vai mudar, **sem mudar nada**:
   - Linux: `sudo ./saida/linux/esus-preparar.sh verificar`
   - Windows: `powershell -ExecutionPolicy Bypass -File proxy\scripts\esus-preparar.ps1 verificar` (na pasta da proxy, depois de instalar) ou rode o instalador, que mostra o resultado no log.

## Linux

```bash
# 1) configurar
cp .env.example .env            # seções 1 a 3; ESUS_UPSTREAM=http://127.0.0.1:8080
./gerar.sh
# 2) (se o nginx for o da distribuição) nginx oficial, com backup do estado original
sudo ./saida/linux/instalar-nginx-oficial.sh
# 3) instalar: backup de tudo -> prepara o e-SUS (com backup) -> proxy; qualquer falha desfaz tudo
sudo ./saida/linux/instalar.sh
# 4) conferir
./testes/testar.sh esus.seumunicipio.uf.gov.br externo     # de fora
./testes/testar.sh esus.seumunicipio.uf.gov.br interno     # de dentro
```

**Reverter no Linux:**

| Quero... | Comando |
|---|---|
| Ver os backups | `sudo /var/backups/acesso-restrito/reverter.sh` e `sudo /var/backups/acesso-restrito/esus-preparar.sh listar` |
| **Tirar a proxy e voltar o e-SUS como era** (rollback completo) | `sudo /var/backups/acesso-restrito/reverter.sh --remover` |
| Rollback completo, incluindo o `/etc/nginx` inteiro de antes | `sudo /var/backups/acesso-restrito/reverter.sh --original --confirmar` |
| Tirar a proxy mas manter o e-SUS como está | `sudo /var/backups/acesso-restrito/reverter.sh --remover --manter-esus` |
| Voltar só o e-SUS ao original | `sudo /var/backups/acesso-restrito/esus-preparar.sh reverter` |
| Voltar só a configuração da proxy (ex.: depois de uma mudança errada) | `sudo /var/backups/acesso-restrito/reverter.sh --ultimo` |
| Desfazer uma reversão | o comando exato aparece na mensagem final de cada reversão |

## Windows

1. Rode `sentinela-lite_setup_v<versão>_Windows.exe` como Administrador e preencha o assistente (IPs liberados, domínio, endereço interno `http://127.0.0.1:8080`, e-mail do Let's Encrypt, textos).
   - Em lote: `setup.exe /VERYSILENT /IPS=203.0.113.10 /DOMINIO=esus.seumunicipio.uf.gov.br /EMAIL=ti@seumunicipio.uf.gov.br`
2. O instalador: guarda o estado original da máquina (firewall etc.) → prepara o e-SUS **com backup** → instala a proxy com backup → serviço, firewall e tarefas. Se algo falhar, a proxy e o e-SUS voltam ao estado anterior.
3. Confira o log: menu Iniciar → *Sentinela Lite* → *Log da instalação*.

**Reverter no Windows:**

| Quero... | Como |
|---|---|
| **Tirar a proxy e voltar o e-SUS como era** (rollback completo) | menu Iniciar → *Desinstalar* (ou `C:\Program Files\nginx-acesso-restrito\nginx-acesso-restrito-desinstalar.exe`). Remove serviço, firewall e tarefas, guarda a configuração da proxy em ProgramData e **devolve o e-SUS ao original** |
| Tirar a proxy mas manter o e-SUS como está | `nginx-acesso-restrito-desinstalar.exe /MANTER_ESUS=1` |
| Voltar só o e-SUS ao original | `powershell -ExecutionPolicy Bypass -File "C:\Program Files\nginx-acesso-restrito\proxy\scripts\esus-preparar.ps1" reverter` |
| Voltar só a configuração da proxy | menu Iniciar → *Backups e reversão* (`reverter.ps1 -Ultimo` ou `-Backup <nome>`) |
| Desfazer a desinstalação | rode o instalador de novo: ele encontra o backup e oferece restaurar (`/RESTAURAR=1` em lote) |
| Firewall do Windows como era antes da 1ª instalação | `netsh advfirewall import "C:\ProgramData\nginx-acesso-restrito-ip\estado-original\firewall.wfw"` |

**Depois de reverter**, o e-SUS volta a usar o SSL próprio (certmgr) e a porta de antes. Se ele usava a porta 80/443, a proxy precisa estar removida (os comandos acima já fazem nessa ordem).

**Testado:** Linux com o e-SUS PEC 5.6.5 real com SSL próprio (formato de produção, porta 8443): instalação preparou o e-SUS e a proxy respondeu 200; `reverter.sh --remover` devolveu o e-SUS com os 4 arquivos **idênticos** (hash) e HTTPS na 8443. Windows com a estrutura do e-SUS (mesma pasta, `standalone.bat`, `certmgr`, serviço `e-SUS-PEC`) em HTTPS: instalador preparou, desinstalador devolveu os arquivos idênticos em 13 s, reinstalação com `/RESTAURAR=1` preparou de novo.
