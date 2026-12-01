@echo off
rem Valida e aplica a configuracao do nginx (o win-acme tambem chama este arquivo
rem depois de renovar o certificado). Com o servico nginx-acesso-restrito no ar, usa a
rem tarefa nginx-acesso-restrito-recarregar (roda como LocalService, a conta do servico):
rem recarga GRACIOSA, sem derrubar conexoes. Sem a tarefa, reinicia o servico.
cd /d "%~dp0"
nginx.exe -t || exit /b 1
sc query nginx-acesso-restrito | find "RUNNING" >nul
if not %errorlevel%==0 (
  nginx.exe -s reload
  exit /b
)
schtasks /run /tn nginx-acesso-restrito-recarregar >nul 2>&1
if %errorlevel%==0 exit /b 0
powershell -NoProfile -Command "Restart-Service nginx-acesso-restrito -Force"
