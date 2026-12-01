# "Verificar conexao com o e-SUS" - atalho da area de trabalho (dois cliques).
# Para usar depois de queda de energia, reinicio ou falha: confere a comunicacao com a
# maquina principal, ve se o IP publico da unidade mudou e, se mudou, envia NA HORA.
# Roda como o usuario comum: dispara a tarefa "nginx-acesso-restrito-agente-agora" (que roda
# como SYSTEM e pode ser iniciada por usuarios autenticados), espera e mostra o resultado.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$res = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente-publico\resultado.txt'
$antes = $(if (Test-Path $res) { (Get-Item $res).LastWriteTimeUtc } else { [DateTime]::MinValue })
& schtasks.exe /run /tn 'nginx-acesso-restrito-agente-agora' | Out-Null
if ($LASTEXITCODE -ne 0) {
    [Windows.Forms.MessageBox]::Show("Nao foi possivel iniciar a verificacao (tarefa do agente ausente ou sem permissao).`r`nReinstale o agente ou avise o suporte.", 'Verificar conexao com o e-SUS', 'OK', 'Error') | Out-Null
    exit 1
}
$fim = (Get-Date).AddSeconds(60); $novo = $false
while ((Get-Date) -lt $fim) {
    Start-Sleep -Milliseconds 700
    if ((Test-Path $res) -and (Get-Item $res).LastWriteTimeUtc -gt $antes) { Start-Sleep -Milliseconds 300; $novo = $true; break }
}
if (-not $novo) {
    [Windows.Forms.MessageBox]::Show('A verificacao nao respondeu em 60 segundos. Verifique a internet desta unidade e tente de novo.', 'Verificar conexao com o e-SUS', 'OK', 'Warning') | Out-Null
    exit 1
}
$txt = [IO.File]::ReadAllText($res)
$icone = $(if ($txt -match 'FALHA') { 'Error' } else { 'Information' })
[Windows.Forms.MessageBox]::Show($txt, 'Verificar conexao com o e-SUS', 'OK', $icone) | Out-Null
