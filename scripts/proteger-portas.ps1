# Bloqueia no Firewall do Windows o acesso DIRETO, vindo de fora, as portas
# internas dos sistemas (ex.: e-SUS em 8080). Sem isso, quem acessa IP:8080
# contorna a proxy. O Firewall do Windows nao filtra 127.0.0.1, entao a proxy
# continua alcancando o sistema. Regra de bloqueio tem prioridade sobre regras
# de liberacao criadas por instaladores.
# Uso (PowerShell como Administrador, na pasta do nginx):
#   powershell -ExecutionPolicy Bypass -File .\proteger-portas.ps1 [-Remover]
param([switch]$Remover)
$ErrorActionPreference = 'Stop'
$arq = Join-Path $PSScriptRoot 'conf\acesso-restrito\portas-internas.conf'
$nome = 'nginx-acesso-restrito-ip: bloqueia acesso direto'

Get-NetFirewallRule -DisplayName "$nome*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
if ($Remover) { Write-Host 'Regras removidas.'; exit 0 }

$portas = @(Get-Content $arq | Where-Object { $_ -match '^\d+$' })
if (-not $portas) { Write-Host 'Nenhuma porta interna local para proteger.'; exit 0 }
New-NetFirewallRule -DisplayName "$nome ($($portas -join ','))" -Direction Inbound -Action Block `
    -Protocol TCP -LocalPort $portas -Profile Any | Out-Null
Write-Host "Bloqueado acesso externo direto as portas: $($portas -join ', ')"
