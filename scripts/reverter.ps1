# Reverte a proxy para um backup feito pelo instalar.ps1, ou a remove por completo.
# Antes de qualquer reversao e feito um backup do estado atual: da para desfazer
# a propria reversao.
# Uso (PowerShell como Administrador, na pasta do nginx):
#   .\reverter.ps1                  lista os backups
#   .\reverter.ps1 -Ultimo          volta ao estado anterior a ultima instalacao
#   .\reverter.ps1 -Backup <nome>   volta a um backup especifico
#   .\reverter.ps1 -Remover         remove a proxy (volta o nginx.conf original, tira
#                                   servicos auxiliares, firewall e tarefas agendadas)
param([string]$Pasta = $PSScriptRoot, [switch]$Ultimo, [string]$Backup = '', [switch]$Remover)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'acesso-restrito-backup.ps1')
$raiz = Get-ArPastaBackups $Pasta

if (-not $Ultimo -and -not $Backup -and -not $Remover) {
    Write-Host "Backups em $raiz (mais recente primeiro):"
    Show-ArBackups $Pasta
    Write-Host ''; Write-Host 'Reverter:  .\reverter.ps1 -Ultimo | -Backup <nome> | -Remover'
    exit 0
}
$alvo = $null
if ($Ultimo) {
    $u = @(Get-ChildItem $raiz -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d{8}-' } | Sort-Object Name -Descending)
    if ($u.Count -eq 0) { Write-Host "Nenhum backup em $raiz."; exit 1 }
    $alvo = $u[0].FullName
} elseif ($Backup) {
    $alvo = Join-Path $raiz $Backup
    if (-not (Test-Path (Join-Path $alvo 'existiam.txt'))) { Write-Host "Backup nao encontrado: $Backup"; Show-ArBackups $Pasta; exit 1 }
}

$seg = New-ArBackup $Pasta 'antes-de-reverter'
Write-Host "Estado atual guardado em: $seg"
if ($Remover) { Write-Host 'Removendo a proxy...' } else { Write-Host "Voltando para: $(Split-Path $alvo -Leaf)" }

# Restore-ArBackup executa antes da limpeza para ainda usar a tarefa de recarga graciosa
# e manter o servico base nginx-acesso-restrito servindo o nginx.conf original (como no Linux).
if (Restore-ArBackup $Pasta $alvo) {
    if ($Remover) {
        $nssm = Join-Path $Pasta 'nssm.exe'
        foreach ($svc in @('nginx-acesso-restrito-ouvinte', 'nginx-acesso-restrito-painel')) {
            if (Get-Service $svc -ErrorAction SilentlyContinue) {
                try { Stop-Service $svc -Force -ErrorAction SilentlyContinue } catch { }
                if (Test-Path $nssm) { try { & $nssm remove $svc confirm | Out-Null } catch { } }
                if (Get-Service $svc -ErrorAction SilentlyContinue) {
                    try { & sc.exe delete $svc | Out-Null } catch { }
                }
            }
        }
        $pp = Join-Path $Pasta 'proteger-portas.ps1'
        if (Test-Path $pp) { try { & $pp -Remover | Out-Null } catch { } }
        $rc = Join-Path $Pasta 'redes-confiaveis.ps1'
        if (Test-Path $rc) { try { & $rc abrir | Out-Null } catch { } }
        try { Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip:*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue } catch { }
        try { Get-ScheduledTask -TaskName 'nginx-acesso-restrito-*', 'SentinelaConfigReverter-*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue } catch { }
        try {
            $pAbs = [IO.Path]::GetFullPath($Pasta).TrimEnd('\')
            if ($pAbs.Length -gt 3) {
                $pw = [Management.Automation.WildcardPattern]::Escape($pAbs)
                Get-ScheduledTask -ErrorAction SilentlyContinue |
                    Where-Object { (@($_.Actions | ForEach-Object { $_.Execute + ' ' + $_.Arguments }) -join ' ') -like "*$pw*" } |
                    Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
            }
        } catch { }
        Write-Host "OK: proxy removida. Para desfazer: .\reverter.ps1 -Backup $(Split-Path $seg -Leaf)"
    } else {
        Write-Host "OK: configuracao revertida. Para desfazer: .\reverter.ps1 -Backup $(Split-Path $seg -Leaf)"
    }
    # historico de versoes: no Windows o rollback volta a CONFIGURACAO (o programa segue na
    # mesma versao); voltar o programa e o instalador da versao anterior com /PERMITIRDOWNGRADE=1
    try {
        $v = '-'; $va = Join-Path $Pasta 'versao.env'
        if (Test-Path $va) { $m = Select-String -Path $va -Pattern '^VERSAO=(.+)$' | Select-Object -First 1; if ($m) { $v = $m.Matches[0].Groups[1].Value } }
        $tipo = $(if ($Remover) { 'remocao' } else { 'rollback' }); $para = $(if ($Remover) { '-' } else { $v })
        $nota = $(if ($Remover) { '' } else { "`tconfiguracao revertida para $(Split-Path $alvo -Leaf)" })
        Add-Content -Path (Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\versao-historico.log') -Encoding UTF8 -Value ("{0}`t{1}`t{2} -> {3}{4}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $tipo, $v, $para, $nota)
    } catch { }
    exit 0
}
Write-Host 'ERRO: o nginx nao aceitou o estado revertido; voltando ao estado anterior...'
if (Restore-ArBackup $Pasta $seg) { Write-Host 'Estado anterior restaurado.' }
exit 1
