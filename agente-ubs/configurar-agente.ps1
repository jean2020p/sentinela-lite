# Configura o agente da UBS no Windows (chamado pelo instalador; pode ser rodado a mao).
#   powershell -ExecutionPolicy Bypass -File configurar-agente.ps1 -Servidor https://esus.seumunicipio.uf.gov.br -Unidade UBS_CENTRO -Token <64 hex>
#   ... -Remover          remove a tarefa e a configuracao
# Grava a configuracao (so SYSTEM e Administradores leem: o token e segredo), cria a
# tarefa agendada (na inicializacao e a cada minuto, como SYSTEM) e roda o diagnostico.
# Saida: 0 = ok; 1 = configurado, mas o diagnostico achou problema; 2 = parametro invalido.
param([string]$Servidor = '', [string]$Unidade = '', [string]$Token = '', [switch]$Inseguro, [switch]$Remover,
      [string]$Versao = '', [string]$VersaoAnterior = '', [switch]$Downgrade)   # versao: passada pelo instalador
$ErrorActionPreference = 'Stop'
$Dir = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente'
$Tarefa = 'nginx-acesso-restrito-agente'

if ($Remover) {
    Unregister-ScheduledTask -TaskName $Tarefa -Confirm:$false -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName "$Tarefa-agora" -Confirm:$false -ErrorAction SilentlyContinue
    if (Test-Path $Dir) { Remove-Item $Dir -Recurse -Force }
    $pub = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente-publico'; if (Test-Path $pub) { Remove-Item $pub -Recurse -Force }
    Write-Host 'Agente removido.'; exit 0
}
$Servidor = $Servidor.TrimEnd('/'); $Unidade = $Unidade.ToUpper()
if ($Servidor -notmatch '^https://[A-Za-z0-9.:-]+$') { Write-Host "Servidor invalido: '$Servidor' (use https://, ex.: https://esus.seumunicipio.uf.gov.br)"; exit 2 }
if ($Unidade -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$') { Write-Host "Unidade invalida: '$Unidade' (ex.: UBS_CENTRO)"; exit 2 }
if ($Token -cnotmatch '^[0-9a-f]{64}$') { Write-Host 'Token invalido (64 caracteres hexadecimais; gere na maquina principal: acesso-restrito agente novo <UNIDADE>)'; exit 2 }

# Pasta em ProgramData criada ANTES por um usuario comum (ele seria o dono e poderia
# reabrir as permissoes e ler o token): vai para quarentena e e recriada do zero.
function New-PastaProtegida([string]$p, [string[]]$extra = @()) {
    if (Test-Path $p) {
        $dono = (Get-Acl $p).GetOwner([Security.Principal.SecurityIdentifier]).Value
        if ($dono -notin 'S-1-5-32-544', 'S-1-5-18') {
            $q = "$p.suspeita-$(Get-Date -Format 'yyyyMMddHHmmss')"
            Rename-Item $p $q -Force
            & icacls $q /setowner '*S-1-5-32-544' /T /C | Out-Null
            & icacls $q /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
            if (Get-ChildItem $q -Force) { & icacls (Join-Path $q '*') /reset /T /C | Out-Null }
            Write-Host "AVISO: $p tinha outro dono ($dono); movida para $q (confira) e recriada."
        }
    }
    New-Item -ItemType Directory -Force $p | Out-Null
    & icacls $p /setowner '*S-1-5-32-544' /T /C | Out-Null
    # Regras com heranca SO na pasta; os itens dentro dela passam a herdar dela (/reset).
    # Com /T as mesmas regras iam tambem para cada ARQUIVO, onde (OI)(CI) e invalido: o
    # arquivo ficava sem permissao nenhuma (nem o SYSTEM lia o token) e, ao atualizar ou
    # reinstalar o agente, ele parava. O /reset tambem conserta quem ja ficou assim.
    & icacls $p /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' @extra | Out-Null
    if (Get-ChildItem $p -Force) { & icacls (Join-Path $p '*') /reset /T /C | Out-Null }
}
# so SYSTEM (S-1-5-18) e Administradores (S-1-5-32-544): o token e segredo
New-PastaProtegida $Dir
$conf = "SERVIDOR=$Servidor`r`nUNIDADE=$Unidade`r`nTOKEN=$Token`r`nINTERVALO=300`r`nINSEGURO=$(if ($Inseguro) { 1 } else { 0 })`r`n"
[IO.File]::WriteAllText((Join-Path $Dir 'agente.conf'), $conf, (New-Object Text.UTF8Encoding($false)))
Remove-Item (Join-Path $Dir 'estado.json') -Force -ErrorAction SilentlyContinue
# versao instalada (versao.env) e historico (uma linha por instalacao), na pasta protegida
if ($Versao) {
    $vArq = Join-Path $Dir 'versao.env'; $ant = $VersaoAnterior
    if (-not $ant -and (Test-Path $vArq)) { $m = Select-String -Path $vArq -Pattern '^VERSAO=(.+)$' | Select-Object -First 1; if ($m) { $ant = $m.Matches[0].Groups[1].Value } }
    $tipo = $(if (-not $ant) { 'nova' } elseif ($ant -eq $Versao) { 'reinstalacao' } elseif ($Downgrade) { 'downgrade' } else { 'atualizacao' })
    $agoraV = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    [IO.File]::WriteAllText($vArq, "# Sentinela Lite: versao instalada (gravado pelo instalador; nao edite)`r`nCOMPONENTE=agente`r`nVERSAO=$Versao`r`nVERSAO_ANTERIOR=$ant`r`nINSTALACAO=$tipo`r`nINSTALADO_EM=$agoraV`r`n", (New-Object Text.UTF8Encoding($false)))
    Add-Content -Path (Join-Path $Dir 'versao-historico.log') -Encoding UTF8 -Value ("{0}`t{1}`t{2} -> {3}" -f $agoraV, $tipo, $(if ($ant) { $ant } else { '-' }), $Versao)
    Write-Host "Agente da UBS $Versao ($tipo$(if ($ant -and $ant -ne $Versao) { " da $ant" }))."
}
try { if (-not [Diagnostics.EventLog]::SourceExists('nginx-acesso-restrito-agente')) { New-EventLog -LogName Application -Source 'nginx-acesso-restrito-agente' } } catch { }

$script = Join-Path $PSScriptRoot 'agente-ubs.ps1'
$acao = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$t1 = New-ScheduledTaskTrigger -AtStartup
$t2 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 3650)
$cfg = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
Register-ScheduledTask -TaskName $Tarefa -Action $acao -Trigger $t1, $t2 -Settings $cfg -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
Write-Host "Agente configurado: unidade $Unidade -> $Servidor (a cada minuto e na inicializacao)."

# Verificacao de EMERGENCIA (atalho "Verificar conexao com o e-SUS" na area de trabalho):
# tarefa sob demanda como SYSTEM que usuarios autenticados podem INICIAR (sem ver o token).
$agora = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Agora"
Register-ScheduledTask -TaskName "$Tarefa-agora" -Action $agora -Settings $cfg -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
$svc = New-Object -ComObject 'Schedule.Service'; $svc.Connect()
$t = $svc.GetFolder('\').GetTask("$Tarefa-agora"); $sd = $t.GetSecurityDescriptor(4)
# AU = usuarios autenticados: ler e executar (o Windows grava GRGX como 0x1200a9)
if ($sd -notmatch '\(A;;[^;]+;;;AU\)') { $t.SetSecurityDescriptor($sd + '(A;;GRGX;;;AU)', 0) }
$pub = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente-publico'
New-PastaProtegida $pub @('*S-1-5-11:(OI)(CI)R')   # 11 = usuarios autenticados (so leitura)

# identidade desta maquina (calculada UMA vez e guardada; reinstalar mantem a mesma)
& powershell -NoProfile -ExecutionPolicy Bypass -File $script -CriarIdentidade

& powershell -NoProfile -ExecutionPolicy Bypass -File $script -Diagnostico
exit $(if ($LASTEXITCODE -eq 0) { 0 } else { 1 })
