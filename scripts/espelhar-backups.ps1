# Segunda copia dos backups do Sentinela Lite (Windows), num lugar fixo:
#   C:\sentinela-lite-backup   (no Linux: /etc/sentinela-lite-backup)
# Copia de C:\ProgramData\nginx-acesso-restrito-ip (estado original da maquina, backups do e-SUS
# e do SAIS, backups do Sentinela, desinstalacoes) e, com -Pasta, do historico da configuracao da
# proxy (configuracao-da-proxy\). Se alguem apagar uma das duas, sobra a outra.
# So SYSTEM e Administradores acessam (tem as chaves dos certificados e as contas do painel).
# Na raiz do disco qualquer usuario pode criar pastas: uma pasta que ja existia e nao e dos
# Administradores, ou que e um atalho (juncao), e posta de lado antes, nunca usada.
# Uso: powershell -ExecutionPolicy Bypass -File espelhar-backups.ps1 [-Pasta <pasta da proxy>]
param([string]$Pasta = '')
$ErrorActionPreference = 'Stop'
$Destino = Join-Path ($env:SystemDrive + '\') 'sentinela-lite-backup'
$Origem = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip'
$Admins = @('S-1-5-32-544', 'S-1-5-18')

function Test-Confiavel([string]$p) {   # pasta de verdade (nao juncao/link) e dos Administradores ou do SYSTEM
    $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $i -or -not $i.PSIsContainer -or ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    try { $dono = (Get-Acl -LiteralPath $p).GetOwner([Security.Principal.SecurityIdentifier]).Value } catch { return $false }
    return $Admins -contains $dono
}

try {
    if (-not (Test-Path -LiteralPath $Origem)) { Write-Host "Nada a copiar: $Origem nao existe."; exit 0 }
    if ((Test-Path -LiteralPath $Destino) -and -not (Test-Confiavel $Destino)) {
        $lado = "$Destino.suspeito-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        Rename-Item -LiteralPath $Destino -NewName (Split-Path $lado -Leaf)
        Write-Host "AVISO: $Destino nao era dos Administradores (ou era um atalho): posto de lado em $lado e recriado."
    }
    if (-not (Test-Path -LiteralPath $Destino)) { New-Item -ItemType Directory -Path $Destino | Out-Null }   # sem -Force: falha se alguem criou no meio
    & icacls $Destino /setowner '*S-1-5-32-544' /C /Q | Out-Null
    & icacls $Destino /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' /C /Q | Out-Null
    if (-not (Test-Confiavel $Destino)) { throw "$Destino nao pode ser protegida (dono ou tipo inesperado); copia nao feita" }

    # /XJ: nao segue juncoes; o banco do painel em uso, o segredo da proxy e o .bat temporario ficam de fora
    # (as contas do painel ja estao, consistentes, nos backups do Sentinela e das desinstalacoes)
    & robocopy $Origem $Destino /E /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /NP /XD (Join-Path $Origem 'painel') (Join-Path $Origem 'quarentena') /XF painel-segredo remover-pasta.bat | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy falhou (codigo $LASTEXITCODE)" }
    $bk = $(if ($Pasta) { Join-Path $Pasta 'backup-acesso-restrito' } else { '' })
    if ($bk -and (Test-Path -LiteralPath $bk)) {
        & robocopy $bk (Join-Path $Destino 'configuracao-da-proxy') /E /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    }
    # o restaurador fica aqui tambem: "voltar ao estado original" funciona mesmo depois de desinstalar
    $rest = $(if ($Pasta) { Join-Path $Pasta 'nginx-acesso-restrito-restaurar.exe' } else { '' })
    if ($rest -and (Test-Path -LiteralPath $rest)) { Copy-Item -LiteralPath $rest (Join-Path $Destino 'restaurar-backup.exe') -Force }
    & icacls "$Destino\*" /reset /T /C /Q | Out-Null   # tudo dentro herda a protecao da pasta
    $leia = "Segunda copia dos backups do Sentinela Lite (a primeira fica em $Origem).`r`n" +
            "Atualizada a cada instalacao, mudanca de configuracao e desinstalacao. Ultima: $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')`r`n`r`n" +
            "So Administradores acessam: contem as chaves dos certificados e as contas do painel. Nao compartilhe.`r`n`r`n" +
            "Conteudo: o mesmo de $Origem (estado-original, esus, sais, sentinela, backup-desinstalacao-*)`r`n" +
            "e configuracao-da-proxy\ (cada versao da configuracao da proxy).`r`n`r`n" +
            "Como usar (restaurar-backup.exe, nesta pasta, ou menu Iniciar > Sentinela Lite > Restaurar backup):`r`n" +
            "- Voltar ao estado original (tudo como antes do Sentinela): funciona com ou sem a proxy instalada.`r`n" +
            "- Restaurar um backup do Sentinela (configuracao da proxy): so com a proxy instalada.`r`n" +
            "  O restaurador tambem procura aqui, se o backup do ProgramData tiver sido apagado.`r`n" +
            "- Se $Origem foi apagada: copie o conteudo desta pasta (menos configuracao-da-proxy) de volta para la.`r`n" +
            "- No Linux, a copia equivalente fica em /etc/sentinela-lite-backup.`r`n"
    [IO.File]::WriteAllText((Join-Path $Destino 'LEIA-ME.txt'), $leia, (New-Object Text.UTF8Encoding($false)))
    Write-Host "Copia dos backups em $Destino"
    exit 0
} catch {
    Write-Host "AVISO: nao consegui copiar os backups para $Destino ($($_.Exception.Message))."
    exit 1
}
