# Configuracao pos-instalacao no Windows (chamado pelo instalador grafico).
# Pode ser rodado de novo a qualquer momento para reaplicar a configuracao
# depois de editar proxy\.env (PowerShell como Administrador):
#   powershell -ExecutionPolicy Bypass -File "C:\Program Files\nginx-acesso-restrito\proxy\scripts\configurar-windows.ps1"
# Passos: .env (respostas do assistente) -> gerar.ps1 -> instalar.ps1 (backup e
# reversao automatica) -> permissoes da pasta -> servico (NSSM, conta LocalService)
# -> firewall -> tarefas de verificacao e atualizacao.
# Saida: 0 = ok; 1 = falhou (a configuracao anterior e mantida pelo instalar.ps1);
#        2 = instalado, mas o Firewall do Windows esta desligado (proxy contornavel).
param(
    [string]$Pasta = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent),
    [string]$Respostas = '',
    [string]$Servico = 'nginx-acesso-restrito',
    [switch]$SemServico,  # so gera e instala a configuracao (sem servico, permissoes, firewall e tarefas)
    [string]$Versao = '',          # so o instalador passa: grava a versao instalada (versao.env)
    [string]$VersaoAnterior = '',  # versao que estava instalada (registro do Windows)
    [switch]$Downgrade             # o instalador confirmou voltar para uma versao mais antiga
)
$ErrorActionPreference = 'Stop'
$proxy = Join-Path $Pasta 'proxy'
$log = Join-Path $Pasta 'logs\instalacao.log'
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
function Write-Passo([string]$m) { $l = "$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')  $m"; Write-Host $l; Add-Content -Path $log -Value $l -Encoding UTF8 }
function Invoke-Ps([string]$arquivo, [string[]]$argumentos) {   # roda outro .ps1 e devolve o codigo de saida
    $ErrorActionPreference = 'Continue'   # no PS 5.1, stderr do processo filho viraria excecao com 'Stop'
    $saida =& powershell -NoProfile -ExecutionPolicy Bypass -File $arquivo @argumentos 2>&1 | Out-String
    Add-Content -Path $log -Value $saida -Encoding UTF8
    return $LASTEXITCODE
}
$utf8 = New-Object Text.UTF8Encoding($false)
$script:esusMexido = ''

# Versao instalada: <pasta>\versao.env (o programa daquela versao ja foi copiado pelo
# instalador) e uma linha por instalacao em ProgramData\...\versao-historico.log (fica
# mesmo depois de desinstalar). Reinstalar depois de desinstalar: a anterior vem do historico.
if ($Versao) {
    $pdv = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip'; New-Item -ItemType Directory -Force $pdv | Out-Null
    $hist = Join-Path $pdv 'versao-historico.log'
    $ant = $VersaoAnterior
    if (-not $ant -and (Test-Path $hist)) {
        $ult = @(Get-Content $hist -Encoding UTF8 | Where-Object { $_ -match '->\s*(\d+\.\d+\.\d+)' } | Select-Object -Last 1)
        if ($ult -and $ult[0] -match '->\s*(\d+\.\d+\.\d+)') { $ant = $Matches[1] }
    }
    $tipo = $(if (-not $ant) { 'nova' } elseif ($ant -eq $Versao) { 'reinstalacao' } elseif ($Downgrade) { 'downgrade' } else { 'atualizacao' })
    $agoraV = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    [IO.File]::WriteAllText((Join-Path $Pasta 'versao.env'), ("# Sentinela Lite: versao instalada (gravado pelo instalador; nao edite)`r`nCOMPONENTE=proxy`r`nVERSAO=$Versao`r`nVERSAO_ANTERIOR=$ant`r`nINSTALACAO=$tipo`r`nINSTALADO_EM=$agoraV`r`n"), $utf8)
    Add-Content -Path $hist -Encoding UTF8 -Value ("{0}`t{1}`t{2} -> {3}" -f $agoraV, $tipo, $(if ($ant) { $ant } else { '-' }), $Versao)
}

# Faixas privadas das placas de rede deste servidor (ex.: 192.168.0.0/24), sem as virtuais.
function Get-RedesLocais {
    @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)' -and $_.PrefixLength -ge 8 -and $_.PrefixLength -le 30 -and $_.InterfaceAlias -notmatch 'vEthernet|VirtualBox|VMware|Loopback' } |
        ForEach-Object {
            $b = ([Net.IPAddress]$_.IPAddress).GetAddressBytes(); [Array]::Reverse($b); $n = [BitConverter]::ToUInt32($b, 0)
            $m = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $_.PrefixLength))
            $o = [BitConverter]::GetBytes([uint32]($n -band $m)); [Array]::Reverse($o); "$(([Net.IPAddress]$o).ToString())/$($_.PrefixLength)"
        } | Sort-Object -Unique)
}

# Copia REDUNDANTE dos backups na area de trabalho de quem instalou (alem do ProgramData,
# que so Administradores acessam): se alguem apagar uma, sobra a outra. SEM segredos (a
# area de trabalho e lida por qualquer programa do usuario): nada de chaves dos
# certificados (o Let's Encrypt emite de novo) nem tokens dos agentes (agentes.conf).
function Copy-BackupAreaDeTrabalho {
    try {
        $desk = [Environment]::GetFolderPath('Desktop')
        if (-not $desk -or $desk -match 'systemprofile') { return }   # rodando como SYSTEM (tarefa): sem area de trabalho
        $dst = Join-Path $desk 'Backup nginx-acesso-restrito'
        $pd = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip'
        $bk = Join-Path $Pasta 'backup-acesso-restrito'
        foreach ($par in @(@($pd, 'maquina-e-esus'), @($bk, 'configuracao-da-proxy'))) {
            if (Test-Path $par[0]) { & robocopy $par[0] (Join-Path $dst $par[1]) /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP /XD ssl quarentena certmgr-config /XF agentes.conf *.key *-key.pem privkey.pem *.p12 *.pfx *.jks remover-pasta.bat painel.db chave-2fa painel-segredo | Out-Null }
        }
        $leia = "Copia de seguranca (redundante) dos backups da proxy nginx-acesso-restrito-ip.`r`n" +
                "Atualizada a cada instalacao, reaplicacao e desinstalacao. Ultima: $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')`r`n`r`n" +
                "maquina-e-esus\        = copia de C:\ProgramData\nginx-acesso-restrito-ip`r`n" +
                "                         (estado original da maquina, backup do e-SUS, backup da desinstalacao)`r`n" +
                "configuracao-da-proxy\ = copia de $bk`r`n" +
                "                         (cada versao da configuracao da proxy)`r`n`r`n" +
                "Sem as chaves dos certificados, os tokens dos agentes das UBS e as contas do painel (ficam so no ProgramData).`r`n" +
                "Restaurando daqui: o certificado e emitido de novo automaticamente e cada agente precisa de token novo.`r`n`r`n" +
                "Como usar:`r`n" +
                "- Voltar a configuracao da proxy: menu Iniciar > nginx-acesso-restrito > Backups e reversao.`r`n" +
                "- Se C:\ProgramData\nginx-acesso-restrito-ip foi apagada: copie o conteudo de maquina-e-esus\ de volta`r`n" +
                "  para essa pasta. Depois de desinstalar e instalar de novo (comeca do zero), o restaurador`r`n" +
                "  (menu Iniciar > Sentinela Lite > Restaurar backup) tambem encontra o backup aqui.`r`n" +
                "- Voltar so o e-SUS ao original: powershell -ExecutionPolicy Bypass -File `"$Pasta\proxy\scripts\esus-preparar.ps1`" reverter`r`n"
        [IO.File]::WriteAllText((Join-Path $dst 'LEIA-ME.txt'), $leia, $utf8)
        Write-Passo "Copia dos backups na area de trabalho: $dst"
    } catch { Write-Passo "AVISO: nao consegui copiar os backups para a area de trabalho ($($_.Exception.Message))." }
}

try {
    Write-Passo "=== Configurando nginx-acesso-restrito-ip em $Pasta ==="

    # 1) .env: na primeira instalacao, monta a partir do modelo + respostas do assistente
    $envArq = Join-Path $proxy '.env'
    if ($Respostas -and (Test-Path $Respostas)) {
        $r = @{}
        foreach ($l in [IO.File]::ReadAllLines($Respostas, $utf8)) { if ($l -match '^([A-Z_][A-Z0-9_]*)=(.*)$') { $r[$Matches[1]] = $Matches[2] } }
        $linhas = [IO.File]::ReadAllLines((Join-Path $proxy '.env.example'), $utf8)
        for ($i = 0; $i -lt $linhas.Count; $i++) {
            if ($linhas[$i] -match '^#?([A-Z_][A-Z0-9_]*)=' -and $r.ContainsKey($Matches[1])) { $linhas[$i] = "$($Matches[1])=$($r[$Matches[1]])" }
        }
        [IO.File]::WriteAllText($envArq, (($linhas -join "`n") + "`n"), $utf8)
        Remove-Item $Respostas -Force
        Write-Passo '.env criado a partir das respostas do assistente.'
    }
    if (-not (Test-Path $envArq)) { throw "Configuracao nao encontrada: $envArq" }

    # 1b) LIBERAR_REDE_LOCAL=1: com o servidor DENTRO da Secretaria, os computadores chegam
    #     pelo IP local (ex.: 192.168.0.25), nao pelo IP publico. A cada aplicacao, garante
    #     que a(s) faixa(s) local(is) deste servidor estejam em IPS_LIBERADOS.
    $linhasEnv = [IO.File]::ReadAllLines($envArq, $utf8)
    if (@($linhasEnv | Where-Object { $_ -match '^\s*LIBERAR_REDE_LOCAL\s*=\s*1\s*$' }).Count) {
        $locais = Get-RedesLocais
        for ($i = 0; $i -lt $linhasEnv.Count; $i++) {
            if ($linhasEnv[$i] -match '^\s*IPS_LIBERADOS\s*=(.*)$') {
                $atuais = @(($Matches[1].Trim().Trim('"') -split '[,\s]+') | Where-Object { $_ })
                $faltam = @($locais | Where-Object { $atuais -notcontains $_ })
                if ($faltam) { $linhasEnv[$i] = 'IPS_LIBERADOS=' + ((@($atuais) + $faltam) -join ','); Write-Passo "Rede local deste servidor liberada para as rotas restritas: $($faltam -join ', ')" }
            }
        }
        [IO.File]::WriteAllText($envArq, (($linhasEnv -join "`n") + "`n"), $utf8)
    }

    # 2) gera a configuracao
    Write-Passo 'Gerando a configuracao (gerar.ps1)...'
    Push-Location $proxy
    try { $c = Invoke-Ps (Join-Path $proxy 'gerar.ps1') @($envArq) } finally { Pop-Location }
    if ($c -ne 0) { throw 'gerar.ps1 falhou (veja o log): confira os valores em proxy\.env' }

    # 2b) e-SUS deste servidor (ESUS_PREPARAR=auto|1|0 no .env): antes de a proxy
    #     assumir as portas, desliga o SSL proprio e tira o e-SUS da 80/443, COM BACKUP
    #     em ProgramData (o primeiro e o "original"). Reverter so o e-SUS:
    #     powershell -ExecutionPolicy Bypass -File proxy\scripts\esus-preparar.ps1 reverter
    # painel.env (configuracao feita pelo painel) vale por cima do .env: vem primeiro
    $pnlArq = Join-Path $proxy 'painel.env'
    $envTxt = @($(if (Test-Path $pnlArq) { [IO.File]::ReadAllLines($pnlArq, $utf8) } else { @() })) + @([IO.File]::ReadAllLines($envArq, $utf8))
    # painel.env vem antes do .env em $envTxt: a primeira definicao vale; vazia = o padrao (como no Linux)
    function Get-EnvVal([string]$k, [string]$p) { foreach ($l in $envTxt) { if ($l -match "^\s*$k\s*=(.*)$") { $v = $Matches[1].Trim().Trim('"'); if ($v) { return $v } else { return $p } } }; return $p }
    $prep = Get-EnvVal 'ESUS_PREPARAR' 'auto'
    # sem sistema publicado (instalacao nova: os sistemas entram pelo assistente do painel), o nginx nao
    # usa a 80/443 e o e-SUS fica como esta; a preparacao acontece quando o primeiro sistema for aplicado
    $psGerado = Join-Path $proxy 'saida\windows\conf\acesso-restrito\portas-sistemas.conf'
    $temSistema = (Test-Path $psGerado) -and [bool](@(Get-Content $psGerado | Where-Object { $_ -match '^\d+$' }).Count)
    if ($prep -ne '0' -and -not $temSistema) { Write-Passo 'Nenhum sistema publicado ainda: o e-SUS fica como esta (as portas 80/443 seguem livres).' }
    if ($prep -ne '0' -and $temSistema) {
        $estEsus = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\esus\estado.env'
        $antes = $(if (Test-Path $estEsus) { Get-Content $estEsus -Raw } else { '' })
        $ea = @('aplicar'); if ((Get-EnvVal 'ESUS_ESCUTAR_LOCAL' '0') -eq '1') { $ea += '-EscutarLocal' }
        Write-Passo 'Verificando o e-SUS deste servidor (esus-preparar)...'
        $c = Invoke-Ps (Join-Path $PSScriptRoot 'esus-preparar.ps1') $ea
        if ($c -eq 3) {
            if ($prep -eq '1') { throw 'ESUS_PREPARAR=1, mas o e-SUS nao foi encontrado neste servidor' }
            Write-Passo 'e-SUS nao esta neste servidor: nada a preparar.'
        } elseif ($c -ne 0) {
            throw 'a preparacao do e-SUS falhou (o e-SUS foi devolvido ao estado anterior; veja o log)'
        } else {
            $depois = $(if (Test-Path $estEsus) { Get-Content $estEsus -Raw } else { '' })
            if ($depois -ne $antes -and $depois -match 'ULTIMO_BACKUP=(.+)') { $script:esusMexido = $Matches[1].Trim(); Write-Passo "e-SUS preparado (backup em $script:esusMexido)." }
            else { Write-Passo 'e-SUS ja estava pronto: nada alterado.' }
        }
    }

    # 3) instala na pasta do nginx (backup + nginx -t + reversao automatica)
    Write-Passo 'Instalando a configuracao (instalar.ps1)...'
    $c = Invoke-Ps (Join-Path $proxy 'saida\windows\instalar.ps1') @('-Pasta', $Pasta)
    if ($c -ne 0) { throw 'instalar.ps1 falhou e manteve a configuracao anterior (veja o log)' }
    if ($SemServico) { Write-Passo '=== Concluido (-SemServico) ==='; exit 0 }

    # 4) permissoes: so administradores alteram a pasta; o servico (LocalService) le
    #    tudo, escreve so em logs\ e temp\ e le os certificados. SIDs: 544 Administradores,
    #    18 SYSTEM, 19 LocalService, 545 Usuarios. Sem /T (heranca faz o resto).
    Write-Passo 'Ajustando permissoes da pasta...'
    foreach ($d in 'logs', 'temp', 'ssl') { New-Item -ItemType Directory -Force (Join-Path $Pasta $d) | Out-Null }
    & icacls $Pasta /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-19:(OI)(CI)RX' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
    foreach ($d in 'logs', 'temp') { & icacls (Join-Path $Pasta $d) /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-19:(OI)(CI)M' | Out-Null }
    & icacls (Join-Path $Pasta 'ssl') /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-19:(OI)(CI)R' | Out-Null
    # Segredos (tokens dos agentes, estado, .env, chaves nos backups): usuarios comuns nao leem.
    # O nginx (LocalService) so precisa LER as listas de rede (nao agentes.conf nem os JSONs).
    $soAdm = @('*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
    $soAdmArq = @('*S-1-5-32-544:F', '*S-1-5-18:F')
    if (Test-Path $envArq) { & icacls $envArq /inheritance:r /grant:r @soAdmArq | Out-Null }
    foreach ($d in 'backup-acesso-restrito', 'proxy\saida') {
        $p = Join-Path $Pasta $d; if (Test-Path $p) { & icacls $p /inheritance:r /grant:r @soAdm | Out-Null }
    }
    $p = Join-Path $Pasta 'conf\acesso-restrito\listas'
    if (Test-Path $p) {
        & icacls $p /inheritance:r /grant:r @soAdm '*S-1-5-19:RX' | Out-Null
        foreach ($arqNginx in 'zonas.conf', 'bloqueados.conf', 'zonas-dinamicas.conf') {
            $fp = Join-Path $p $arqNginx
            if (Test-Path $fp) { & icacls $fp /inheritance:r /grant:r @soAdmArq '*S-1-5-19:R' | Out-Null }
        }
        foreach ($arqSec in 'agentes.conf', 'agentes-estado.json', 'agentes-maquinas.json', 'agentes.log', 'alteracoes.log') {
            $fp = Join-Path $p $arqSec
            if (Test-Path $fp) { & icacls $fp /inheritance:r /grant:r @soAdmArq | Out-Null }
        }
        $hist = Join-Path $p 'historico'
        if (Test-Path $hist) { & icacls $hist /inheritance:r /grant:r @soAdm | Out-Null }
    }

    # 5) servico Windows (NSSM), conta LocalService (sem privilegios)
    $nssm = Join-Path $Pasta 'nssm.exe'
    $existe = [bool](Get-Service $Servico -ErrorAction SilentlyContinue)
    if (-not $existe) {
        Write-Passo "Criando o servico $Servico..."
        & $nssm install $Servico (Join-Path $Pasta 'nginx.exe') | Out-Null
        & $nssm set $Servico AppDirectory $Pasta | Out-Null
        & $nssm set $Servico DisplayName 'nginx - acesso restrito (proxy)' | Out-Null
        & $nssm set $Servico Description 'Proxy nginx-acesso-restrito-ip: HTTPS e bloqueio de rotas restritas.' | Out-Null
        & $nssm set $Servico Start SERVICE_AUTO_START | Out-Null
        & $nssm set $Servico ObjectName 'NT AUTHORITY\LocalService' '' | Out-Null
        & $nssm set $Servico AppExit Default Restart | Out-Null
    }
    # So os privilegios que o nginx usa: sem SeImpersonate (com ele, uma falha no nginx
    # viraria SYSTEM pelas tecnicas "potato"). SeCreateGlobal: evento do "nginx -s reload".
    & sc.exe privs $Servico 'SeChangeNotifyPrivilege/SeCreateGlobalPrivilege' | Out-Null
    if ((Get-Service $Servico).Status -eq 'Running') { Restart-Service $Servico -Force } else { Start-Service $Servico }
    Start-Sleep 3
    $ok = ((Get-Service $Servico).Status -eq 'Running') -and @(Get-Process nginx -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq (Join-Path $Pasta 'nginx.exe') }).Count -gt 0
    if (-not $ok) {   # algumas versoes do Windows nao aceitam a lista reduzida de privilegios
        Write-Passo 'AVISO: o nginx nao subiu com privilegios reduzidos; tentando com os padrao do LocalService.'
        Stop-Service $Servico -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$Servico" -Name RequiredPrivileges -ErrorAction SilentlyContinue
        Start-Service $Servico -ErrorAction SilentlyContinue; Start-Sleep 3
        $ok = ((Get-Service $Servico).Status -eq 'Running')
    }
    # Sem "plano B" como SYSTEM: o nginx fica exposto a internet e, rodando como SYSTEM,
    # uma falha nele daria controle total da maquina. Se nao subir, a instalacao para.
    if (-not $ok) {
        $e = Get-Content (Join-Path $Pasta 'logs\error.log') -Tail 5 -ErrorAction SilentlyContinue
        throw "o servico $Servico nao iniciou como LocalService. Ultimas linhas de logs\error.log: $($e -join ' | ')"
    }
    Write-Passo "Servico $Servico em execucao."

    # 6) firewall: libera 80/443 e fecha as portas internas (ex.: e-SUS 8080) para fora
    Write-Passo 'Configurando o Firewall do Windows...'
    $nome = 'nginx-acesso-restrito-ip: libera HTTP/HTTPS'
    Get-NetFirewallRule -DisplayName $nome -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    # 80 + portas externas dos sistemas (443 e as de <SISTEMA>_PORTA) + porta dos agentes com a
    # proxy fechada no firewall (FIREWALL_PROXY_RESTRITA=1)
    $psArq = Join-Path $Pasta 'conf\acesso-restrito\portas-sistemas.conf'
    $portasProxy = @('80') + @($(if (Test-Path $psArq) { @(Get-Content $psArq | Where-Object { $_ -match '^\d+$' }) } else { @() }))
    if ((Get-EnvVal 'FIREWALL_PROXY_RESTRITA' '0') -eq '1' -and (Get-EnvVal 'OUVINTE' '0') -eq '1') { $portasProxy += (Get-EnvVal 'PORTA_AGENTES' '8443') }
    New-NetFirewallRule -DisplayName $nome -Direction Inbound -Action Allow -Protocol TCP -LocalPort $portasProxy -Program (Join-Path $Pasta 'nginx.exe') | Out-Null
    # painel pela rede interna (HTTP, PAINEL_PORTA_REDE): a porta abre no firewall; quem nao e da rede
    # interna tem a conexao fechada pelo proprio nginx
    $regraPnl = 'nginx-acesso-restrito-ip: painel (rede interna)'
    Get-NetFirewallRule -DisplayName $regraPnl -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $ppArq = Join-Path $Pasta 'conf\acesso-restrito\portas-painel.conf'
    $portaPnlRede = @($(if (Test-Path $ppArq) { @(Get-Content $ppArq | Where-Object { $_ -match '^\d+$' }) } else { @() }))
    if ($portaPnlRede.Count) { New-NetFirewallRule -DisplayName $regraPnl -Direction Inbound -Action Allow -Protocol TCP -LocalPort $portaPnlRede -Program (Join-Path $Pasta 'nginx.exe') | Out-Null }
    $c = Invoke-Ps (Join-Path $Pasta 'proteger-portas.ps1') @()
    if ($c -ne 0) { Write-Passo 'AVISO: proteger-portas.ps1 falhou (veja o log).' }
    # As regras so valem com o Firewall do Windows LIGADO no perfil da rede em uso.
    # Desligado, a porta interna do sistema (ex.: 8080) segue aberta e a proxy e contornada.
    $perfis = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | ForEach-Object {
        switch ($_.NetworkCategory.ToString()) { 'DomainAuthenticated' { 'Domain' } 'Private' { 'Private' } default { 'Public' } } } | Sort-Object -Unique)
    $desligados = @($perfis | Where-Object { -not (Get-NetFirewallProfile -Profile $_).Enabled })
    $avisoFirewall = $desligados.Count -gt 0
    if ($avisoFirewall) {
        Write-Passo "AVISO FIREWALL DESLIGADO: o Firewall do Windows esta desligado no perfil da rede em uso ($($desligados -join ', ')). A porta interna do sistema continua acessivel de fora e a proxy pode ser CONTORNADA. Ligue o firewall (wf.msc) ou faca o sistema escutar so em 127.0.0.1."
    }

    # 6b) recarga GRACIOSA: tarefa que roda como LocalService (a conta do servico), unica
    #     que pode dar "nginx -s reload" no nginx-servico; sem derrubar conexoes
    $rec = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c cd /d `"$Pasta`" && nginx.exe -t > logs\recarga.log 2>&1 && nginx.exe -s reload >> logs\recarga.log 2>&1"
    Register-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar' -Action $rec -User 'NT AUTHORITY\LOCALSERVICE' -Force | Out-Null
    if ((Get-CimInstance Win32_Service | Where-Object { $_.Name -eq $Servico }).StartName -notmatch 'LocalService') {
        Unregister-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar' -Confirm:$false   # servico como SYSTEM: reload direto funciona
    }

    # 7) tarefas: verificacao diaria de CVEs e atualizacao automatica do nginx (a assinatura
    #    e conferida pelo proprio .NET, sem programas extras)
    $acao = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$Pasta\verificar-nginx.ps1`" -EventLog"
    # faixas de IP por pais (bloqueio por pais e origem dos acessos): todo dia; a 1a carga ja agora
    $listasGeo = Join-Path $Pasta 'conf\acesso-restrito\listas'; $paisesGeo = Get-EnvVal 'GEO_PAISES' 'BR'
    $argGeo = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Pasta\geo-paises.ps1`" -Listas `"$listasGeo`" -Paises $paisesGeo"
    if ($env:GEO_FONTE) { $argGeo += " -Fonte `"$($env:GEO_FONTE)`"" }   # testes: listas locais em vez da internet
    Register-ScheduledTask -TaskName 'nginx-acesso-restrito-geo' -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argGeo) `
        -Trigger (New-ScheduledTaskTrigger -Daily -At 6am) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    $permGeo = Join-Path $listasGeo 'paises-permitidos.conf'
    $geoAtual = $(if ((Test-Path $permGeo) -and ([IO.File]::ReadAllText($permGeo, $utf8) -match '(?m)^# Paises permitidos: ([A-Z, ]+) \(')) { $Matches[1].Replace(' ', '') } else { '' })
    if (-not (Test-Path (Join-Path $listasGeo 'paises.db')) -or $geoAtual -ne $paisesGeo.ToUpper()) { Start-ScheduledTask -TaskName 'nginx-acesso-restrito-geo' }
    if ((Get-EnvVal 'GEOBLOQUEIO' '0') -eq '1') { Write-Passo "Bloqueio por pais LIGADO: so $paisesGeo chega aos sistemas (rede interna, zonas e agentes sempre passam)." }
    Register-ScheduledTask -TaskName 'nginx-acesso-restrito-verificar' -Action $acao -Trigger (New-ScheduledTaskTrigger -Daily -At 7am) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    $c = Invoke-Ps (Join-Path $Pasta 'atualizar-nginx.ps1') @('-Agendar', '-Pasta', $Pasta, '-Servico', $Servico)
    if ($c -eq 0) { Write-Passo 'Atualizacao automatica do nginx agendada (todo dia, 04:00).' } else { Write-Passo 'AVISO: nao consegui agendar a atualizacao automatica do nginx (veja o log).' }

    # 8) ouvinte dos agentes das UBS (OUVINTE=1): servico NSSM como SYSTEM, so em 127.0.0.1
    $svcOuv = "$Servico-ouvinte"
    if ((Get-EnvVal 'OUVINTE' '0') -eq '1') {
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $args_ = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Pasta\ouvinte.ps1`" -Pasta `"$Pasta`" -Porta $(Get-EnvVal 'OUVINTE_PORTA' '18090') -Expira $(Get-EnvVal 'AGENTE_EXPIRA' '1800') -AutoBloqueio $(Get-EnvVal 'AUTOBLOQUEIO' '1') -AutoLimite $(Get-EnvVal 'AUTOBLOQUEIO_LIMITE' '20') -AutoHoras $(Get-EnvVal 'AUTOBLOQUEIO_HORAS' '24')"
        if (-not (Get-Service $svcOuv -ErrorAction SilentlyContinue)) {
            Write-Passo "Criando o servico $svcOuv (ouvinte dos agentes das UBS)..."
            & $nssm install $svcOuv $ps | Out-Null
            & $nssm set $svcOuv DisplayName 'nginx - acesso restrito (ouvinte dos agentes das UBS)' | Out-Null
            & $nssm set $svcOuv Description 'Recebe o IP publico assinado dos agentes das UBS e atualiza as redes confiaveis.' | Out-Null
            & $nssm set $svcOuv Start SERVICE_AUTO_START | Out-Null
            & $nssm set $svcOuv AppExit Default Restart | Out-Null
            & $nssm set $svcOuv AppStdout (Join-Path $Pasta 'logs\ouvinte.log') | Out-Null
            & $nssm set $svcOuv AppStderr (Join-Path $Pasta 'logs\ouvinte.log') | Out-Null
        }
        & $nssm set $svcOuv AppDirectory $Pasta | Out-Null
        # direto no registro: passando pelo "nssm set", o PowerShell 5.1 tira as aspas
        # internas e o caminho com espaco (Program Files) se parte
        Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$svcOuv\Parameters" -Name AppParameters -Value $args_
        # parar antes: depois de falhas o NSSM deixa o servico "Pausado" e o Start-Service nao sai disso
        Stop-Service $svcOuv -Force -ErrorAction SilentlyContinue; Start-Service $svcOuv; Start-Sleep 2
        if ((Get-Service $svcOuv).Status -ne 'Running') { throw "o servico $svcOuv nao ficou em execucao (veja $Pasta\logs\ouvinte.log)" }
        Write-Passo "Ouvinte dos agentes em execucao (127.0.0.1:$(Get-EnvVal 'OUVINTE_PORTA' '18090'))."
    } elseif (Get-Service $svcOuv -ErrorAction SilentlyContinue) {
        Stop-Service $svcOuv -Force -ErrorAction SilentlyContinue; & $nssm remove $svcOuv confirm | Out-Null
        Write-Passo 'OUVINTE=0: servico do ouvinte removido.'
    }

    # 8b) painel administrativo (PAINEL=1): servico NSSM so em 127.0.0.1, com o Python embutido.
    #     So reinicia se algo do painel mudou: o "aplicar" feito PELO painel roda este script
    #     dentro do proprio servico (reiniciar ali interromperia a aplicacao no meio).
    $svcPnl = "$Servico-painel"
    if ((Get-EnvVal 'PAINEL' '0') -eq '1') {
        $py = Join-Path $Pasta 'python\python.exe'
        if (-not (Test-Path $py)) {
            $cmdPy = Get-Command python.exe -ErrorAction SilentlyContinue | Where-Object { $_.Source -notmatch 'WindowsApps' } | Select-Object -First 1
            $py = $(if ($cmdPy) { $cmdPy.Source } else { '' })
        }
        $pnlPy = Join-Path $proxy 'painel\sentinela-painel.py'
        if (-not $py -or -not (Test-Path $pnlPy)) { Write-Passo 'AVISO: painel NAO instalado (falta o Python embutido ou o codigo do painel; reinstale). O resto segue normal.' }
        else {
            $dadosPnl = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\painel'
            New-Item -ItemType Directory -Force $dadosPnl | Out-Null
            & icacls $dadosPnl /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
            $segPnl = ([IO.File]::ReadAllText((Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\painel-segredo'))).Trim()
            $portaPnl = Get-EnvVal 'PAINEL_PORTA' '18091'
            $amb = @("PAINEL_PORTA=$portaPnl", "PAINEL_DADOS=$dadosPnl", "PAINEL_CONF_DIR=$Pasta\conf\acesso-restrito",
                     "PAINEL_FERRAMENTA=$Pasta\acesso-restrito.ps1", "PAINEL_LOG_ACESSO=$Pasta\logs\acesso-restrito-access.log",
                     "PAINEL_DOMINIO=$((Get-EnvVal 'PAINEL_DOMINIO' '').ToLower())", "PAINEL_SEGREDO_PROXY=$segPnl",
                     "PAINEL_2FA=$(Get-EnvVal 'PAINEL_2FA' '0')", "PAINEL_SESSAO_MIN=$(Get-EnvVal 'PAINEL_SESSAO_MIN' '15')",
                     "PAINEL_IPINFO_TOKEN=$(Get-EnvVal 'PAINEL_IPINFO_TOKEN' '')")   # so PAINEL_*: o painel nao muda (mudar reinicia o servico)
            $novoPnl = -not (Get-Service $svcPnl -ErrorAction SilentlyContinue)
            if ($novoPnl) {
                Write-Passo "Criando o servico $svcPnl (painel administrativo)..."
                & $nssm install $svcPnl $py | Out-Null
                & $nssm set $svcPnl DisplayName 'Sentinela Lite - painel administrativo' | Out-Null
                & $nssm set $svcPnl Description 'Painel administrativo da proxy (so em 127.0.0.1; de fora, pelo nginx com HTTPS).' | Out-Null
                & $nssm set $svcPnl Start SERVICE_AUTO_START | Out-Null
                & $nssm set $svcPnl AppExit Default Restart | Out-Null
                & $nssm set $svcPnl AppStdout (Join-Path $Pasta 'logs\painel.log') | Out-Null
                & $nssm set $svcPnl AppStderr (Join-Path $Pasta 'logs\painel.log') | Out-Null
            }
            $chavePnl = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcPnl\Parameters"
            $codigoPnl = (@(Get-ChildItem (Join-Path $proxy 'painel\sentinela') -Recurse -File | Sort-Object FullName | Get-FileHash | ForEach-Object Hash) -join '')
            # o dominio do painel muda pelo proprio painel ("Aplicar"): ele rele o dominio do nginx sozinho;
            # nao entra na assinatura (reiniciar no meio derrubaria a aplicacao que ele mesmo pediu)
            $assinaturaNova = "$py|`"$pnlPy`" servir|$((@($amb | Where-Object { $_ -notlike 'PAINEL_DOMINIO=*' })) -join ';')|$codigoPnl"
            $assinaturaArq = Join-Path $dadosPnl 'servico.assinatura'
            $assinaturaVelha = $(if (Test-Path $assinaturaArq) { [IO.File]::ReadAllText($assinaturaArq) } else { '' })
            & $nssm set $svcPnl Application $py | Out-Null
            & $nssm set $svcPnl AppDirectory $dadosPnl | Out-Null
            # direto no registro: pelo "nssm set" o PowerShell 5.1 tira as aspas internas
            Set-ItemProperty $chavePnl -Name AppParameters -Value "`"$pnlPy`" servir"
            Set-ItemProperty $chavePnl -Name AppEnvironmentExtra -Value $amb -Type MultiString
            if ($novoPnl -or $assinaturaNova -ne $assinaturaVelha -or (Get-Service $svcPnl).Status -ne 'Running') {
                Stop-Service $svcPnl -Force -ErrorAction SilentlyContinue; Start-Service $svcPnl -ErrorAction SilentlyContinue; Start-Sleep 3
                [IO.File]::WriteAllText($assinaturaArq, $assinaturaNova, $utf8)
            }
            if ((Get-Service $svcPnl).Status -ne 'Running') { Write-Passo "AVISO: o servico $svcPnl nao ficou em execucao (veja $Pasta\logs\painel.log). O resto segue normal." }
            else {
                # autoteste: o painel abre de verdade pelo nginx (porta da rede interna)? Se nao, reinicia o
                # servico (pega o segredo e a porta de novo) e testa outra vez; persistindo, diz o motivo
                $prPnl = Get-EnvVal 'PAINEL_PORTA_REDE' '8090'
                $testePnl = { try { (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$prPnl/estatico/painel.css" -TimeoutSec 10).StatusCode -eq 200 } catch { $false } }
                $okPnl = & $testePnl
                if (-not $okPnl) {
                    Write-Passo 'Painel: primeira conferencia falhou; reiniciando o servico do painel...'
                    Restart-Service $svcPnl -Force -ErrorAction SilentlyContinue; Start-Sleep 4
                    $okPnl = & $testePnl
                }
                if (-not $okPnl) {
                    $donoPnl = @(Get-NetTCPConnection -State Listen -LocalPort ([int]$portaPnl) -ErrorAction SilentlyContinue | ForEach-Object {
                        $pp = Get-CimInstance Win32_Process -Filter "ProcessId=$($_.OwningProcess)" -ErrorAction SilentlyContinue
                        if ($pp -and $pp.ParentProcessId -ne (Get-CimInstance Win32_Service -Filter "Name='$svcPnl'").ProcessId) { "$($pp.Name) (PID $($pp.ProcessId))" } })
                    if ($donoPnl) { Write-Passo "AVISO: o painel NAO abre: a porta interna $portaPnl esta ocupada por outro programa: $($donoPnl -join ', '). Feche-o ou mude PAINEL_PORTA no .env e reaplique." }
                    else { Write-Passo "AVISO: o painel NAO abre pela rede interna (http://127.0.0.1:$prPnl). Veja $Pasta\logs\painel.log." }
                }
                $domPnl = Get-EnvVal 'PAINEL_DOMINIO' ''
                Write-Passo "Painel administrativo em execucao: na rede interna http://<IP deste servidor>:$(Get-EnvVal 'PAINEL_PORTA_REDE' '8090') (neste computador: http://localhost:$(Get-EnvVal 'PAINEL_PORTA_REDE' '8090'))$(if ($domPnl) { "; de fora: https://$domPnl/" })."
                $env:PAINEL_DADOS = $dadosPnl
                & $py $pnlPy mostrar *> $null
                if ($LASTEXITCODE -ne 0) { Write-Passo 'Crie o administrador do painel: menu Iniciar > Sentinela Lite > Painel: criar administrador.' }
                Remove-Item Env:\PAINEL_DADOS -ErrorAction SilentlyContinue
            }
        }
    } elseif (Get-Service $svcPnl -ErrorAction SilentlyContinue) {
        Stop-Service $svcPnl -Force -ErrorAction SilentlyContinue; & $nssm remove $svcPnl confirm | Out-Null
        Write-Passo 'PAINEL=0: servico do painel removido (a configuracao feita por ele continua valendo).'
    }

    # 9) firewall restrito as redes confiaveis (FIREWALL_RESTRITO=1; com 0 remove a restricao)
    #    Sem -Automatico: com as travas (exige IPS_GESTAO e recusa se a sessao remota
    #    atual ficaria de fora). Com FIREWALL_RESTRITO=0, remove a restricao.
    $c = Invoke-Ps (Join-Path $Pasta 'redes-confiaveis.ps1') @('aplicar')
    if ((Get-EnvVal 'FIREWALL_RESTRITO' '0') -eq '1') {
        if ($c -eq 0) { Write-Passo 'Firewall restrito as redes confiaveis aplicado (emergencia: .\redes-confiaveis.ps1 abrir).' }
        elseif ($c -eq 2) { Write-Passo 'Firewall restrito configurado, mas o Firewall do Windows esta desligado: a restricao NAO vale ate ligar.' }
        else { Write-Passo 'AVISO: o firewall restrito NAO foi aplicado (falta IPS_GESTAO ou a sessao remota atual ficaria de fora; veja o log). A proxy segue funcionando.' }
    }

    # 9b) certificado Let's Encrypt: se o certificado em uso ainda e o PROVISORIO, emite
    #     agora, sozinho (win-acme embutido). Falhou? A proxy segue no ar com o provisorio e
    #     o instalador explica o que conferir (logs\certificado-pendente.txt).
    $provisorio = $false
    foreach ($f in @(Get-ChildItem (Join-Path $Pasta 'conf\acesso-restrito\sistemas\*.conf') -ErrorAction SilentlyContinue) + @(Get-ChildItem (Join-Path $Pasta 'conf\acesso-restrito\painel\*.conf') -ErrorAction SilentlyContinue)) {
        $txt = [IO.File]::ReadAllText($f.FullName, $utf8)
        if ($txt -match '(?m)^\s*ssl_certificate\s+([^;]+);') {
            $cp = $Matches[1].Trim(); if (-not [IO.Path]::IsPathRooted($cp)) { $cp = [IO.Path]::GetFullPath((Join-Path (Join-Path $Pasta 'conf') $cp)) }
            try { $cx = New-Object Security.Cryptography.X509Certificates.X509Certificate2($cp); if ($cx.Issuer -eq $cx.Subject) { $provisorio = $true } } catch { }
        }
    }
    if ($provisorio -and (Get-EnvVal 'LETSENCRYPT_EMAIL' '')) {
        Write-Passo 'Emitindo o certificado HTTPS (Let''s Encrypt; ate 2 minutos)...'
        $c = Invoke-Ps (Join-Path $Pasta 'letsencrypt.ps1') @('-Automatico')
        if ($c -eq 0) { Write-Passo 'Certificado HTTPS emitido (renovacao automatica).' }
        else { Write-Passo 'AVISO: o certificado HTTPS ainda nao foi emitido (veja logs\certificado-pendente.txt). A protecao segue no ar com o certificado provisorio.' }
    }

    # 10) autodiagnostico: diario (Log de Eventos + logs\diagnostico.txt) e agora
    $diag = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$Pasta\acesso-restrito.ps1`" diagnostico"
    Register-ScheduledTask -TaskName 'nginx-acesso-restrito-diagnostico' -Action $diag -Trigger (New-ScheduledTaskTrigger -Daily -At 7:10am), (New-ScheduledTaskTrigger -AtStartup) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Start-Sleep 2
    $c = Invoke-Ps (Join-Path $Pasta 'acesso-restrito.ps1') @('diagnostico')
    if ($c -ne 0) { Write-Passo "AVISO: o diagnostico encontrou problema(s): veja $Pasta\logs\diagnostico.txt" } else { Write-Passo 'Diagnostico: tudo certo.' }

    Copy-BackupAreaDeTrabalho
    if ($avisoFirewall) { Write-Passo '=== Concluido COM AVISO (firewall desligado) ==='; exit 2 }
    Write-Passo '=== Concluido ==='
    exit 0
} catch {
    Write-Passo "ERRO: $($_.Exception.Message)"
    if ($script:esusMexido) {
        Write-Passo 'Revertendo tambem o e-SUS (mudado nesta execucao)...'
        Invoke-Ps (Join-Path $PSScriptRoot 'esus-preparar.ps1') @('reverter', '-Backup', (Split-Path $script:esusMexido -Leaf)) | Out-Null
    }
    Copy-BackupAreaDeTrabalho
    exit 1
}
