; ============================================================================
;  nginx-acesso-restrito-ip - Desinstalador (projeto Inno Setup INDEPENDENTE)
;
;  Separado do instalador para ter o PROPRIO icone (o Inno amarra o icone do
;  desinstalador embutido ao do instalador, e o exe nao pode ser editado depois).
;  E um assistente que, em vez de instalar, DESINSTALA:
;    - acha a pasta pela propria localizacao do exe (ou /PASTA=C:\... para testes);
;    - faz backup da configuracao (.env, painel.env, conf, certificados, backups) em
;      ProgramData\nginx-acesso-restrito-ip, que NAO e apagado, e LEVA para dentro dele
;      as contas do painel: a proxima instalacao comeca do zero (chave de instalacao
;      nova). Voltar a configuracao: nginx-acesso-restrito-restaurar.exe (restaurador);
;    - para e remove o servico, as regras de firewall e as tarefas agendadas;
;    - apaga a pasta por um relay .bat no TEMP (o exe vive dentro da pasta).
;  Compilado por instalador-windows\compilar.ps1. Codigo livre (licenca EUPL 1.2).
; ============================================================================

#define Repositorio "https://github.com/jean2020p/sentinela-lite"
#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif
#ifndef OutDir
  #define OutDir "..\releases"
#endif
#define Servico "nginx-acesso-restrito"
#define ChaveReg "SOFTWARE\nginx-acesso-restrito-ip"

[Setup]
AppId={{50463269-3072-42B1-BA24-C0F4B8513F06}
AppName=Sentinela Lite - Desinstalador
AppVersion={#MyAppVersion}
AppVerName=Sentinela Lite - Desinstalador
AppPublisher=Jean Informática (software livre, EUPL 1.2)
AppPublisherURL=https://jeaninformatica.com.br/
AppSupportURL={#Repositorio}
AppUpdatesURL={#Repositorio}
AppCopyright=© 2026 Jean Informática. Licenciada nos termos da EUPL
CreateAppDir=no
Uninstallable=no
PrivilegesRequired=admin
; 64 bits: mesma visão do registro e do System32 que o instalador usou
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
DisableProgramGroupPage=yes
CloseApplications=no
SetupIconFile=icones\desinstalador.ico
OutputDir={#OutDir}
OutputBaseFilename=nginx-acesso-restrito-desinstalar
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Messages]
SetupWindowTitle=Sentinela Lite - Desinstalador
WelcomeLabel1=Desinstalar o Sentinela Lite
WelcomeLabel2=Este assistente vai REMOVER a proxy deste computador: o serviço, as regras de firewall, as tarefas agendadas e a pasta do programa. Se a proxy ajustou o e-SUS deste servidor, ele volta exatamente ao estado original (SSL próprio, porta e arquivos).%n%nAntes, um backup da configuração (.env, contas do painel, certificados e backups) é feito em ProgramData\nginx-acesso-restrito-ip, que NÃO será apagado.%n%nAtenção: sem a proxy, a rota /reset do e-SUS volta a ficar exposta. Atualize o e-SUS ou proteja-o de outra forma.
WizardReady=Pronto para desinstalar
ReadyLabel1=O assistente está pronto para remover a proxy.
ReadyLabel2a=Clique em Desinstalar para continuar.
ReadyLabel2b=Clique em Desinstalar para remover a proxy deste computador.
ButtonInstall=&Desinstalar
WizardInstalling=Desinstalando
InstallingLabel=Aguarde enquanto a proxy é removida.
FinishedHeadingLabel=Desinstalação concluída
FinishedLabelNoIcons=A proxy foi removida. O backup da configuração ficou em ProgramData\nginx-acesso-restrito-ip.%n%nInstalando de novo, tudo começa do zero (configuração inicial e chave de instalação novas). Para voltar à configuração de antes: instale e rode menu Iniciar > Sentinela Lite > Restaurar backup. O estado original da máquina (inclusive a política do Firewall do Windows) está em ProgramData\nginx-acesso-restrito-ip\estado-original.
FinishedLabel=A proxy foi removida. O backup da configuração ficou em ProgramData\nginx-acesso-restrito-ip.%n%nInstalando de novo, tudo começa do zero (configuração inicial e chave de instalação novas). Para voltar à configuração de antes: instale e rode menu Iniciar > Sentinela Lite > Restaurar backup. O estado original da máquina (inclusive a política do Firewall do Windows) está em ProgramData\nginx-acesso-restrito-ip\estado-original.

[Code]
var
  Pasta: string;

function RunHidden(const exe, params: string): Integer;
begin
  if not Exec(exe, params, '', SW_HIDE, ewWaitUntilTerminated, Result) then Result := -1;
end;

function Ps(const cmd: string): Integer;
begin
  Result := RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -Command "' + cmd + '"');
end;

{ ProgramData\nginx-acesso-restrito-ip guarda o backup com as CHAVES dos certificados:
  só SYSTEM e Administradores (por padrão qualquer usuário leria e criaria arquivos lá). }
procedure ProtegerDados();
var
  d, ic: string;
begin
  d := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip');
  ic := ExpandConstant('{sys}\icacls.exe');
  ForceDirectories(d);
  RunHidden(ic, '"' + d + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F');
  RunHidden(ic, '"' + d + '" /setowner *S-1-5-32-544 /T /C /Q');
  RunHidden(ic, '"' + d + '\*" /reset /T /C /Q');
end;

function InitializeSetup(): Boolean;
begin
  Pasta := ExpandConstant('{param:PASTA|}');
  if Pasta = '' then Pasta := ExtractFileDir(ExpandConstant('{srcexe}'));
  Pasta := RemoveBackslash(Pasta);
  { trava: nunca a raiz de um disco nem pastas do sistema }
  if (Length(Pasta) <= 3) or (CompareText(Pasta, RemoveBackslash(ExpandConstant('{win}'))) = 0) or
     (CompareText(Pasta, RemoveBackslash(ExpandConstant('{pf}'))) = 0) or (CompareText(Pasta, RemoveBackslash(ExpandConstant('{pf32}'))) = 0) then
  begin
    MsgBox('Pasta inválida para desinstalar: ' + Pasta, mbError, MB_OK);
    Result := False;
    exit;
  end;
  Result := FileExists(Pasta + '\nginx.exe') and DirExists(Pasta + '\proxy');
  if not Result then
    MsgBox('Este desinstalador deve ficar dentro da pasta da proxy (onde está o nginx.exe).' + #13#10 +
           'Pasta verificada: ' + Pasta, mbError, MB_OK);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  bk, bat: string;
  rc: Integer;
begin
  if CurStep <> ssInstall then exit;

  { 1) backup da configuração (não é apagado) }
  WizardForm.StatusLabel.Caption := 'Fazendo backup da configuração...';
  ProtegerDados();
  bk := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip\backup-desinstalacao-') + GetDateTimeString('yyyymmdd-hhnnss', #0, #0);
  Ps('$p=''' + Pasta + '''; $b=''' + bk + '''; New-Item -ItemType Directory -Force $b | Out-Null; ' +
     'foreach($i in ''proxy\.env'',''proxy\painel.env'',''versao.env'',''conf\acesso-restrito'',''conf\nginx.conf'',''ssl'',''backup-acesso-restrito'',''logs\instalacao.log''){' +
     ' $s=Join-Path $p $i; if(Test-Path $s){ $d=Join-Path $b $i; New-Item -ItemType Directory -Force (Split-Path $d) | Out-Null; Copy-Item $s $d -Recurse -Force } }');

  { 2) serviço }
  WizardForm.StatusLabel.Caption := 'Parando e removendo o serviço...';
  if FileExists(Pasta + '\nssm.exe') then
  begin
    RunHidden(Pasta + '\nssm.exe', 'stop {#Servico}');
    RunHidden(Pasta + '\nssm.exe', 'remove {#Servico} confirm');
    RunHidden(Pasta + '\nssm.exe', 'stop {#Servico}-ouvinte');
    RunHidden(Pasta + '\nssm.exe', 'remove {#Servico}-ouvinte confirm');
    RunHidden(Pasta + '\nssm.exe', 'stop {#Servico}-painel');
    RunHidden(Pasta + '\nssm.exe', 'remove {#Servico}-painel confirm');
  end;
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'stop {#Servico}');
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'delete {#Servico}');
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'stop {#Servico}-painel');
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'delete {#Servico}-painel');
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'stop {#Servico}-ouvinte');
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'delete {#Servico}-ouvinte');

  { 3) firewall, tarefas, registro e processos que ainda rodem a partir da pasta }
  WizardForm.StatusLabel.Caption := 'Removendo firewall, tarefas agendadas e registro...';
  Ps('Get-NetFirewallRule -DisplayName ''nginx-acesso-restrito-ip:*'' -ErrorAction SilentlyContinue | Remove-NetFirewallRule; ' +
     'Get-ScheduledTask -TaskName ''nginx-acesso-restrito-*'' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false; ' +
     'Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { (@($_.Actions | ForEach-Object { $_.Execute }) -join '' '') -like ''*' + Pasta + '*'' } | Unregister-ScheduledTask -Confirm:$false; ' +
     'Get-Process nginx -ErrorAction SilentlyContinue | Where-Object { $_.Path -like ''' + Pasta + '\*'' } | Stop-Process -Force');

  { 3a) contas do painel (banco e chave do 2FA): saem do lugar "vivo" e vão para dentro do backup
    desta desinstalação. Assim a próxima instalação começa do zero (configuração inicial, chave de
    instalação nova), e o restaurador traz tudo de volta se for o caso. O painel já parou (passo 2). }
  Ps('$o=''' + ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip\painel') + '''; if(Test-Path $o){ ' +
     'Move-Item $o (Join-Path ''' + bk + ''' ''painel-dados'') -Force }');

  RegDeleteKeyIncludingSubkeys(HKLM64, '{#ChaveReg}');
  { atalhos do menu Iniciar (nome atual e o nome antigo do projeto) }
  DelTree(ExpandConstant('{commonprograms}\Sentinela Lite'), True, True, True);
  DelTree(ExpandConstant('{commonprograms}\nginx-acesso-restrito-ip'), True, True, True);

  { 3b) e-SUS: se a proxy o preparou, volta ao estado ORIGINAL (SSL, porta, arquivos),
    agora que a proxy já liberou as portas. /MANTER_ESUS=1 deixa o e-SUS como está. }
  if FileExists(ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip\esus\estado.env')) and
     (ExpandConstant('{param:MANTER_ESUS|0}') <> '1') and FileExists(Pasta + '\proxy\scripts\esus-preparar.ps1') then
  begin
    WizardForm.StatusLabel.Caption := 'Devolvendo o e-SUS ao estado original (pode levar alguns minutos)...';
    RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -ExecutionPolicy Bypass -File "' + Pasta + '\proxy\scripts\esus-preparar.ps1" reverter original');
  end;
  { o mesmo para o SAIS, se ele foi ajustado pelo painel ("Ajustar para mim") }
  if FileExists(ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip\sais\estado.env')) and
     (ExpandConstant('{param:MANTER_ESUS|0}') <> '1') and FileExists(Pasta + '\proxy\scripts\sais-preparar.ps1') then
  begin
    WizardForm.StatusLabel.Caption := 'Devolvendo o SAIS ao estado original...';
    RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -ExecutionPolicy Bypass -File "' + Pasta + '\proxy\scripts\sais-preparar.ps1" reverter original');
  end;

  { 3c) cópia REDUNDANTE dos backups (inclusive o desta desinstalação e o do e-SUS) na
    área de trabalho de quem desinstala: se alguém apagar o ProgramData, sobra esta.
    Sem segredos: chaves dos certificados e tokens dos agentes ficam só no ProgramData. }
  WizardForm.StatusLabel.Caption := 'Copiando os backups para a área de trabalho...';
  RunHidden(ExpandConstant('{sys}\robocopy.exe'), '"' + ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip') + '" "' +
    ExpandConstant('{userdesktop}\Backup nginx-acesso-restrito\maquina-e-esus') + '" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP /XD ssl quarentena certmgr-config /XF agentes.conf *.key *-key.pem privkey.pem *.p12 *.pfx *.jks remover-pasta.bat painel.db chave-2fa painel-segredo');
  SaveStringToFile(ExpandConstant('{userdesktop}\Backup nginx-acesso-restrito\LEIA-ME-desinstalacao.txt'),
    'O Sentinela Lite (proxy de proteção do e-SUS) foi desinstalado em ' + GetDateTimeString('dd/mm/yyyy hh:nn', '/', ':') + '.' + #13#10#13#10 +
    'maquina-e-esus\ é a cópia de C:\ProgramData\nginx-acesso-restrito-ip, com o backup desta desinstalação' + #13#10 +
    '(backup-desinstalacao-*), o estado original da máquina e o backup do e-SUS.' + #13#10#13#10 +
    'Para DESFAZER a desinstalação: instale o Sentinela Lite de novo (ele começa do zero) e rode' + #13#10 +
    'menu Iniciar > Sentinela Lite > Restaurar backup. Ele procura o backup no ProgramData e,' + #13#10 +
    'se essa pasta tiver sido apagada, aqui na área de trabalho.' + #13#10#13#10 +
    'Esta cópia NÃO tem as chaves dos certificados, os tokens dos agentes das UBS nem as contas do painel' + #13#10 +
    '(ficam só no ProgramData). Restaurando daqui, o certificado é emitido de novo automaticamente,' + #13#10 +
    'cada agente precisa de token novo e o painel pede um administrador novo.' + #13#10, False);

  { 4) apaga a pasta: relay .bat que espera o exe destravar e se autoapaga. Fica na pasta
    protegida do ProgramData (só administradores): no TEMP do usuário, um programa dele
    poderia trocar o .bat entre a gravação e a execução (rodaria como administrador). }
  WizardForm.StatusLabel.Caption := 'Removendo a pasta do programa...';
  ProtegerDados();
  bat := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip\remover-pasta.bat');
  SaveStringToFile(bat,
    '@echo off' + #13#10 +
    'set n=0' + #13#10 +
    ':laco' + #13#10 +
    'timeout /t 2 /nobreak >nul' + #13#10 +
    'rmdir /s /q "' + Pasta + '" 2>nul' + #13#10 +
    'if exist "' + Pasta + '" ( set /a n+=1 & if %n% lss 60 goto laco )' + #13#10 +
    'del "%~f0"' + #13#10, False);
  Exec(ExpandConstant('{cmd}'), '/c "' + bat + '"', '', SW_HIDE, ewNoWait, rc);
end;
