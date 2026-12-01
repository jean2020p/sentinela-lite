@echo off
rem acesso-restrito: zonas de seguranca e bloqueio de IPs da proxy.
rem Dois cliques abre o menu. Pelo prompt aceita: consultar, liberar, bloquear,
rem remover e listar (ex.: acesso-restrito.bat bloquear 198.51.100.7 motivo).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0acesso-restrito.ps1" %*
