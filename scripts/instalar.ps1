# Instala a configuracao gerada (saida\windows) na pasta do nginx para Windows.
# Antes de mudar qualquer coisa faz backup completo; valida com "nginx -t" e, se
# falhar, volta sozinho. Reverter depois: .\reverter.ps1 (na pasta do nginx).
# Uso (PowerShell como Administrador, dentro de saida\windows):
#   powershell -ExecutionPolicy Bypass -File .\instalar.ps1 -Pasta C:\nginx
#   -AceitarVulneravel   instala mesmo com nginx vulneravel (nao recomendado)
param([string]$Pasta = 'C:\nginx', [switch]$AceitarVulneravel)
$ErrorActionPreference = 'Stop'
$Origem = $PSScriptRoot
. (Join-Path $Origem 'acesso-restrito-backup.ps1')

if (-not (Test-Path (Join-Path $Pasta 'nginx.exe'))) { throw "nginx.exe nao encontrado em $Pasta" }

# So instala sobre um nginx sem vulnerabilidades conhecidas
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Origem 'verificar-nginx.ps1') -Nginx (Join-Path $Pasta 'nginx.exe')
if ($LASTEXITCODE -ne 0) {
    if (-not $AceitarVulneravel) {
        Write-Host ''; Write-Host 'Instalacao interrompida: o nginx tem vulnerabilidades conhecidas.'
        Write-Host '  Corrija:  .\atualizar-nginx.ps1 -Pasta C:\nginx   (ou -AceitarVulneravel, ciente do risco)'
        exit 1
    }
    Write-Host 'AVISO: prosseguindo com nginx vulneravel (-AceitarVulneravel).'
}

$bk = New-ArBackup $Pasta 'antes-da-instalacao'
Write-Host "Backup em $bk"
try {
    # configuracao: nginx.conf, conf\acesso-restrito (sistemas\ e recriado), pasta acme
    Copy-Item (Join-Path $Origem 'conf\nginx.conf') (Join-Path $Pasta 'conf\nginx.conf') -Force
    $cfg = Join-Path $Pasta 'conf\acesso-restrito'
    foreach ($d in 'sistemas', 'clientes', 'painel') { if (Test-Path "$cfg\$d") { Remove-Item "$cfg\$d" -Recurse -Force } }
    New-Item -ItemType Directory -Force $cfg | Out-Null
    Copy-Item (Join-Path $Origem 'conf\acesso-restrito\*') $cfg -Recurse -Force -Exclude 'listas'
    # zonas e bloqueios: as listas sao do administrador; so cria se nao existirem
    $listasDir = Join-Path $cfg 'listas'
    New-Item -ItemType Directory -Force $listasDir | Out-Null
    foreach ($f in @(Get-ChildItem (Join-Path $Origem 'conf\acesso-restrito\listas') -File)) {
        $dst = Join-Path $listasDir $f.Name; if (-not (Test-Path $dst)) { Copy-Item $f.FullName $dst }
    }
    try {
        $soAdm = @('*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
        $soAdmArq = @('*S-1-5-32-544:F', '*S-1-5-18:F')
        & icacls $listasDir /inheritance:r /grant:r @soAdm '*S-1-5-19:RX' | Out-Null
        # o nginx (LocalService) le as listas; inclui a lista de bloqueio de cada cliente
        $nginxLe = @('zonas.conf', 'bloqueados.conf', 'zonas-dinamicas.conf', 'paises-permitidos.conf') + @(Get-ChildItem $listasDir -Filter 'bloqueados-*.conf' -File | ForEach-Object { $_.Name })
        foreach ($arqNginx in $nginxLe) {
            $fp = Join-Path $listasDir $arqNginx
            if (Test-Path $fp) { & icacls $fp /inheritance:r /grant:r @soAdmArq '*S-1-5-19:R' | Out-Null }
        }
        foreach ($arqSec in 'agentes.conf', 'agentes-estado.json', 'agentes-maquinas.json', 'agentes.log', 'alteracoes.log') {
            $fp = Join-Path $listasDir $arqSec
            if (Test-Path $fp) { & icacls $fp /inheritance:r /grant:r @soAdmArq | Out-Null }
        }
    } catch { }
    # painel administrativo: o segredo que o nginx manda ao painel (X-AR-Proxy), igual entre
    # reinstalacoes; o arquivo do nginx so pode ser lido pelo nginx (LocalService) e admins
    New-Item -ItemType Directory -Force (Join-Path $cfg 'painel') | Out-Null
    $pd = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip'; New-Item -ItemType Directory -Force $pd | Out-Null
    $pseg = Join-Path $pd 'painel-segredo'
    $seg = $(if (Test-Path $pseg) { ([IO.File]::ReadAllText($pseg)).Trim() } else { '' })
    if ($seg -notmatch '^[0-9a-f]{64}$') {
        $b = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
        $seg = -join ($b | ForEach-Object { $_.ToString('x2') }); [IO.File]::WriteAllText($pseg, $seg, (New-Object Text.UTF8Encoding($false)))
        & icacls $pseg /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
    }
    $psc = Join-Path $cfg 'painel-segredo.conf'
    [IO.File]::WriteAllText($psc, "# GERADO pelo instalador: prova ao painel que o pedido veio deste nginx (nao copie)`nproxy_set_header   X-AR-Proxy         `"$seg`";`n", (New-Object Text.UTF8Encoding($false)))
    & icacls $psc /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' '*S-1-5-19:R' | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $Pasta 'html') | Out-Null
    Copy-Item (Join-Path $Origem 'html\acme') (Join-Path $Pasta 'html') -Recurse -Force
    # certificados: nao sobrescreve os existentes (ex.: Let's Encrypt ja emitido)
    foreach ($f in @(Get-ChildItem (Join-Path $Origem 'ssl') -Recurse -File -ErrorAction SilentlyContinue)) {
        $dst = Join-Path $Pasta ('ssl' + $f.FullName.Substring((Join-Path $Origem 'ssl').Length))
        if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null; Copy-Item $f.FullName $dst }
    }
    # ferramentas
    foreach ($f in 'recarregar-nginx.bat', 'letsencrypt.ps1', 'verificar-nginx.ps1', 'atualizar-nginx.ps1', 'assinatura-pgp.ps1', 'proteger-portas.ps1', 'reverter.ps1', 'acesso-restrito-backup.ps1', 'acesso-restrito.ps1', 'acesso-restrito.bat', 'ouvinte.ps1', 'redes-confiaveis.ps1', 'configurador.ps1', 'geo-paises.ps1') {
        Copy-Item (Join-Path $Origem $f) (Join-Path $Pasta $f) -Force
    }
    if (-not (Update-ArNginx $Pasta)) { throw 'nginx -t falhou' }
} catch {
    Write-Host "Falha na instalacao ($($_.Exception.Message)): revertendo para o backup..."
    if (Restore-ArBackup $Pasta $bk) { Write-Host 'Pasta do nginx devolvida ao estado anterior.' }
    else { Write-Host 'ATENCAO: a reversao nao validou no nginx. Veja .\reverter.ps1 -Listar' }
    exit 1
}
Write-Host 'OK: proxy instalada.'
if (-not (Test-ArNginxRodando $Pasta)) { Write-Host "O nginx nao esta rodando. Para iniciar: cd $Pasta; start nginx" }
Write-Host 'Proximos passos (Administrador): .\proteger-portas.ps1  e  .\atualizar-nginx.ps1 -Agendar'
exit 0
