; ============================================================================
;  nginx-acesso-restrito-ip - Instalador/Atualizador para Windows (Inno Setup 6)
;  Compilado por instalador-windows\compilar.ps1 (que passa /D... ao ISCC).
;
;  Um unico .exe com tudo embutido: nginx oficial (assinatura PGP conferida no
;  build), NSSM (hash conferido), gerador, templates e scripts do projeto.
;  - Instalacao nova: sem perguntas (so os termos). O .env minimo sobe so o
;    painel (rede interna, porta 8090); o e-SUS e detectado, com backup, e nao e
;    alterado. Administrador e sistemas: pelo painel, no navegador.
;  - Atualizacao: mesmo AppId; detecta a versao instalada, bloqueia downgrade,
;    para o servico, troca os arquivos e PRESERVA .env, ssl, logs e backups.
;  - Pos-instalacao: proxy\scripts\configurar-windows.ps1 (gera, instala com
;    backup/reversao, servico NSSM como LocalService, firewall, tarefas).
;  - Desinstalador: projeto separado (desinstalador.iss), com icone proprio.
;  Instalacao automatizada (o e-SUS ja sai cadastrado e ajustado):
;    setup.exe /VERYSILENT /IPS=203.0.113.10 /DOMINIO=esus.seumunicipio.uf.gov.br
;      [/UPSTREAM=http://127.0.0.1:8080] [/EMAIL=ti@...] [/MUNICIPIO=...]
;  Codigo livre (licenca EUPL 1.2).
; ============================================================================

#define Repositorio "https://github.com/jean2020p/sentinela-lite"
#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif
#ifndef NginxVersao
  #define NginxVersao "?"
#endif
#ifndef Stage
  #define Stage "build\stage"
#endif
#ifndef OutDir
  #define OutDir "..\releases"
#endif

#define MyAppName "Sentinela Lite"
#define Servico "nginx-acesso-restrito"
#define ChaveReg "SOFTWARE\nginx-acesso-restrito-ip"

[Setup]
; AppId FIXO: liga as instalações da mesma aplicação (detecção de atualização).
AppId={{380EF340-BD57-4B52-AF29-D71DF117959B}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}: proteção gratuita para o e-SUS PEC (nginx {#NginxVersao})
AppPublisher=Jean Informática (software livre, EUPL 1.2)
AppPublisherURL=https://jeaninformatica.com.br/
AppSupportURL={#Repositorio}
AppUpdatesURL={#Repositorio}
AppCopyright=© 2026 Jean Informática. Licenciada nos termos da EUPL
AppComments=Proxy nginx que restringe rotas sensíveis (ex.: /reset do e-SUS PEC) à rede interna
DefaultDirName={code:GetDirPadrao}
DisableDirPage=yes
DefaultGroupName=Sentinela Lite
DisableProgramGroupPage=yes
OutputDir={#OutDir}
OutputBaseFilename=sentinela-lite_setup_v{#MyAppVersion}_Windows
SetupIconFile=icones\instalador.ico
; Tela de termos: resumo curto. O texto completo vai em {app}\proxy\LICENSE (atalho no menu).
LicenseFile=termos.txt
; Desinstalação pelo desinstalador próprio (projeto separado), como no SAIS.
CreateUninstallRegKey=no
Uninstallable=no
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
CloseApplications=no
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Dirs]
Name: "{app}\logs"
Name: "{app}\temp"
Name: "{app}\ssl"

[InstallDelete]
; Código do projeto sempre limpo (sem arquivos órfãos de versões anteriores).
Type: filesandordirs; Name: "{app}\proxy\templates"
Type: filesandordirs; Name: "{app}\proxy\scripts"
Type: filesandordirs; Name: "{app}\proxy\saida"
; Atalho renomeado (agora: "Alterar configuração" e "Configuração avançada (.env)").
Type: files; Name: "{group}\Editar configuração (.env).lnk"
; Grupo do menu Iniciar com o nome antigo do projeto (agora: Sentinela Lite).
Type: filesandordirs; Name: "{commonprograms}\nginx-acesso-restrito-ip"

[Files]
; nginx oficial. O nginx.conf só na primeira vez: depois ele é o gerado pela proxy.
Source: "{#Stage}\nginx\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion; Excludes: "conf\nginx.conf"
Source: "{#Stage}\nginx\conf\nginx.conf"; DestDir: "{app}\conf"; Flags: onlyifdoesntexist
Source: "{#Stage}\nssm.exe"; DestDir: "{app}"; Flags: ignoreversion
; Python oficial embutido: roda o painel administrativo (PAINEL=1), sem instalar Python no servidor
Source: "{#Stage}\python\*"; DestDir: "{app}\python"; Flags: recursesubdirs createallsubdirs ignoreversion
; verificação prévia: extraída para a pasta temporária e rodada ANTES de qualquer mudança
Source: "{#Stage}\proxy\scripts\verificar-requisitos.ps1"; Flags: dontcopy
; Projeto (gerador, templates, scripts). O .env do cliente nunca é sobrescrito.
Source: "{#Stage}\proxy\*"; DestDir: "{app}\proxy"; Flags: recursesubdirs createallsubdirs ignoreversion; Excludes: ".env"
Source: "{#OutDir}\nginx-acesso-restrito-desinstalar.exe"; DestDir: "{app}"; Flags: ignoreversion

[Registry]
Root: HKLM; Subkey: "{#ChaveReg}"; ValueType: string; ValueName: "InstallDir"; ValueData: "{app}"; Flags: uninsdeletekey
Root: HKLM; Subkey: "{#ChaveReg}"; ValueType: string; ValueName: "Version"; ValueData: "{#MyAppVersion}"

[INI]
; atalho do painel (rede interna, porta padrão 8090)
Filename: "{app}\painel.url"; Section: "InternetShortcut"; Key: "URL"; String: "http://localhost:8090/"

[Icons]
Name: "{group}\Alterar configuração"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\configurador.ps1"""
Name: "{group}\Configuração avançada (.env)"; Filename: "{win}\notepad.exe"; Parameters: """{app}\proxy\.env"""
Name: "{group}\Reaplicar configuração"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\proxy\scripts\configurar-windows.ps1"""
Name: "{group}\Zonas e bloqueios de IP"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\acesso-restrito.ps1"""
Name: "{group}\Backups e reversão"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\reverter.ps1"""
Name: "{group}\Log da instalação"; Filename: "{win}\notepad.exe"; Parameters: """{app}\logs\instalacao.log"""
Name: "{group}\Painel administrativo"; Filename: "{app}\painel.url"
Name: "{group}\Painel: nova chave de instalação"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\acesso-restrito.ps1"" painel setup"; Comment: "A chave venceu (vale 24 horas)? Gera outra e abre a configuração inicial"
Name: "{group}\Painel: criar administrador"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\acesso-restrito.ps1"" painel criar-admin"
Name: "{group}\Verificar se está tudo certo"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\acesso-restrito.ps1"" diagnostico"
Name: "{group}\Emitir certificado HTTPS"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\letsencrypt.ps1"""
Name: "{group}\Licença (EUPL)"; Filename: "{win}\notepad.exe"; Parameters: """{app}\proxy\LICENSE"""
Name: "{group}\Desinstalar"; Filename: "{app}\nginx-acesso-restrito-desinstalar.exe"

[Run]
Filename: "{code:EnderecoSetup}"; Description: "Abrir o painel para criar o administrador (recomendado)"; \
  Flags: postinstall shellexec nowait skipifsilent; Check: TemSetup
Filename: "{win}\notepad.exe"; Parameters: """{src}\sentinela-lite-instalacao.log"""; \
  Description: "Ver o log da instalação"; Flags: postinstall nowait skipifsilent unchecked runasoriginaluser; Check: TemLogNaOrigem

[Code]
var
  JaInstalado, Restaurar, EhDowngrade: Boolean;
  BackupRestaurar, VersaoPrev: string;
  PagRede, PagSistema, PagEmail, PagPagina, PagGestao: TInputQueryWizardPage;
  PagExtras, PagPainel: TInputOptionWizardPage;
  PagAcesso: TOutputMsgMemoWizardPage;   { painel: endereço e chave de instalação (uso único), mostrados uma vez }
  AcessoPainel, UrlSetup, DetectadoTxt: string;   { DetectadoTxt: e-SUS/SAIS encontrados (so leitura) }
  ChkRedeLocal: TNewCheckBox;

{ ---- Versão / instalação existente ------------------------------------------ }

function DirRegistrado(): string;
begin
  Result := '';
  RegQueryStringValue(HKLM, '{#ChaveReg}', 'InstallDir', Result);
end;

function GetDirPadrao(Param: string): string;
begin
  Result := DirRegistrado();
  { Program Files: só Administradores alteram (em C:\ qualquer usuário pode criar pastas).
    Atualização mantém a pasta da instalação anterior. }
  if Result = '' then Result := ExpandConstant('{autopf}\nginx-acesso-restrito');
end;

{ Dados da proxy em ProgramData (estado original, backups com as CHAVES dos certificados,
  backup do e-SUS): só SYSTEM e Administradores. Por padrão, no ProgramData qualquer
  usuário lê e CRIA arquivos, o que permitiria ler as chaves ou plantar um "backup". }
procedure ProtegerDados();
var
  d, ic: string;
  rc: Integer;
begin
  d := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip');
  ic := ExpandConstant('{sys}\icacls.exe');
  { ANTES de tomar posse: item cujo dono não é Administradores/SYSTEM foi criado por um
    usuário comum (ex.: um "backup" plantado para ser restaurado como administrador).
    Vai para quarentena (pasta inteira: ...-suspeito-<data>; item: quarentena\<data>). }
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -Command "$d=''' + d + '''; $ok=''S-1-5-32-544'',''S-1-5-18''; ' +
    'function Get-Dono($p){ try { (Get-Acl -LiteralPath $p).GetOwner([Security.Principal.SecurityIdentifier]).Value } catch { '''' } }; ' +
    'if (Test-Path -LiteralPath $d) { $ts=Get-Date -Format yyyyMMddHHmmss; ' +
    'if ((Get-Dono $d) -notin $ok) { $s=$d+''-suspeito-''+$ts; Rename-Item -LiteralPath $d $s; ' +
    'icacls $s /setowner ''*S-1-5-32-544'' /T /C /Q | Out-Null; icacls $s /inheritance:r /grant:r ''*S-1-5-18:(OI)(CI)F'' ''*S-1-5-32-544:(OI)(CI)F'' /C /Q | Out-Null; icacls ($s+''\*'') /reset /T /C /Q | Out-Null } ' +
    'else { $q=Join-Path $d (''quarentena\''+$ts); ' +
    'foreach ($i in @(Get-ChildItem -LiteralPath $d -Recurse -Force | Sort-Object { $_.FullName.Length })) { ' +
    'if ($i.FullName -notlike ($d+''\quarentena\*'') -and (Test-Path -LiteralPath $i.FullName) -and (Get-Dono $i.FullName) -notin $ok) { ' +
    'New-Item -ItemType Directory -Force $q | Out-Null; ' +
    'Move-Item -LiteralPath $i.FullName (Join-Path $q ($i.FullName.Substring($d.Length+1) -replace ''\\'',''_'')) -Force } } } }"', '', SW_HIDE, ewWaitUntilTerminated, rc);
  ForceDirectories(d);
  Exec(ic, '"' + d + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F', '', SW_HIDE, ewWaitUntilTerminated, rc);
  Exec(ic, '"' + d + '" /setowner *S-1-5-32-544 /T /C /Q', '', SW_HIDE, ewWaitUntilTerminated, rc);
  Exec(ic, '"' + d + '\*" /reset /T /C /Q', '', SW_HIDE, ewWaitUntilTerminated, rc);
end;

function VersaoAnterior(): string;
begin
  Result := '';
  RegQueryStringValue(HKLM, '{#ChaveReg}', 'Version', Result);
end;

procedure StrToVersion(const s: string; var maj, min, pat: Integer);
var
  t: string; p: Integer;
begin
  t := s; maj := 0; min := 0; pat := 0;
  p := Pos('.', t); if p = 0 then begin maj := StrToIntDef(t, 0); exit; end;
  maj := StrToIntDef(Copy(t, 1, p - 1), 0); t := Copy(t, p + 1, Length(t));
  p := Pos('.', t); if p = 0 then begin min := StrToIntDef(t, 0); exit; end;
  min := StrToIntDef(Copy(t, 1, p - 1), 0); pat := StrToIntDef(Copy(t, p + 1, Length(t)), 0);
end;

function CmpVersao(const v1, v2: string): Integer;
var
  a1, a2, a3, b1, b2, b3: Integer;
begin
  StrToVersion(v1, a1, a2, a3); StrToVersion(v2, b1, b2, b3);
  if a1 <> b1 then Result := a1 - b1
  else if a2 <> b2 then Result := a2 - b2
  else Result := a3 - b3;
end;

function EhSilencioso(): Boolean;
var
  cmd: string;
begin
  cmd := Uppercase(GetCmdTail());
  Result := WizardSilent() or (Pos('/VERYSILENT', cmd) > 0) or (Pos('/SILENT', cmd) > 0);
end;

{ backup-desinstalacao-AAAAMMDD-HHMMSS (só dígitos e hífen depois do prefixo) }
function NomeBackupValido(const n: string): Boolean;
var
  i: Integer;
  s: string;
begin
  Result := (Length(n) = Length('backup-desinstalacao-') + 15) and (CompareText(Copy(n, 1, 21), 'backup-desinstalacao-') = 0);
  if not Result then exit;
  s := Copy(n, 22, 15);
  for i := 1 to Length(s) do
    if not (((s[i] >= '0') and (s[i] <= '9')) or ((i = 9) and (s[i] = '-'))) then begin Result := False; exit; end;
end;

{ texto dentro de '...' no PowerShell: aspas simples dobradas }
function PsTexto(const s: string): string;
begin
  Result := s;
  StringChangeEx(Result, '''', '''''', True);
end;

{ Backup da última desinstalação (ProgramData), se houver: permite restaurar. }
function BackupDesinstalacaoEm(const base: string): string;
var
  rec: TFindRec;
  melhor: string;
begin
  Result := ''; melhor := '';
  if FindFirst(base + 'backup-desinstalacao-*', rec) then
  try
    repeat
      if ((rec.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0) and NomeBackupValido(rec.Name) and (CompareText(rec.Name, melhor) > 0) and
         FileExists(base + rec.Name + '\proxy\.env') then melhor := rec.Name;
    until not FindNext(rec);
  finally
    FindClose(rec);
  end;
  if melhor <> '' then Result := base + melhor;
end;

{ Procura no ProgramData e, se essa pasta tiver sido apagada, na cópia redundante da
  área de trabalho (feita pelo configurador e pelo desinstalador). }
function UltimoBackupDesinstalacao(): string;
begin
  Result := BackupDesinstalacaoEm(ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip') + '\');
  if Result = '' then
    Result := BackupDesinstalacaoEm(ExpandConstant('{userdesktop}\Backup nginx-acesso-restrito\maquina-e-esus') + '\');
end;

{ Linhas do relatório que começam com a marca dada (ex.: '[FALTA]'). }
function LinhasCom(const txt, marca: string): string;
var
  l: TStringList;
  i: Integer;
begin
  Result := '';
  l := TStringList.Create;
  try
    l.Text := txt;
    for i := 0 to l.Count - 1 do
      if Pos(marca, l[i]) = 1 then Result := Result + '- ' + Trim(Copy(l[i], Length(marca) + 1, 1000)) + #13#10;
  finally
    l.Free;
  end;
end;

{ Verificação prévia: roda ANTES de qualquer mudança (nada é copiado nem alterado antes
  dela). Com impedimento, a instalação não acontece. Relatório em %TEMP%. }
function VerificarRequisitos(const extra: string): Boolean;
var
  rc: Integer;
  rel, copia: string;
  txt: AnsiString;
begin
  Result := True;
  ExtractTemporaryFile('verificar-requisitos.ps1');
  rel := ExpandConstant('{tmp}\requisitos.txt');
  copia := ExpandConstant('{%TEMP}\sentinela-lite-requisitos.txt');
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
       '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{tmp}\verificar-requisitos.ps1') +
       '" -Saida "' + rel + '"' + extra, '', SW_HIDE, ewWaitUntilTerminated, rc) then rc := -1;
  if not LoadStringFromFile(rel, txt) then
  begin
    { o próprio PowerShell não rodou o script: política de grupo, AppLocker/WDAC, antivírus... }
    txt := '[FALTA]   o PowerShell nao executou a verificacao (codigo ' + IntToStr(rc) + '): politica de grupo que bloqueia scripts, ' +
           'AppLocker/WDAC, antivirus ou PowerShell danificado. Os scripts da protecao tambem nao rodariam.' + #13#10 +
           'NADA foi alterado nesta maquina.' + #13#10;
    rc := 1;
  end;
  SaveStringToFile(copia, txt, False);
  Log(txt);
  if rc <> 0 then
  begin
    Result := False;
    if not EhSilencioso() then
      MsgBox('A verificação prévia encontrou impedimento(s). A instalação NÃO foi feita e nada foi alterado.' + #13#10#13#10 +
             LinhasCom(txt, '[FALTA]') + #13#10 + 'Relatório completo: ' + copia, mbError, MB_OK);
  end
  else if (LinhasCom(txt, '[AVISO]') <> '') and not EhSilencioso() then
    Result := MsgBox('A verificação prévia passou, com aviso(s):' + #13#10#13#10 + LinhasCom(txt, '[AVISO]') + #13#10 +
                     'Deseja continuar a instalação?', mbConfirmation, MB_YESNO) = IDYES;
end;

function InitializeSetup(): Boolean;
var
  prev, quando, extra: string;
  rc: Integer;
begin
  { 1º: verificação prévia, antes de QUALQUER mudança (inclusive as permissões abaixo) }
  extra := '';
  if DirRegistrado() <> '' then extra := ' -Pasta "' + DirRegistrado() + '"';
  if not VerificarRequisitos(extra) then begin Result := False; exit; end;
  Result := True;
  ProtegerDados();   { antes de procurar backups para restaurar }
  prev := VersaoAnterior();
  VersaoPrev := prev;
  EhDowngrade := False;
  JaInstalado := (prev <> '') and FileExists(AddBackslash(DirRegistrado()) + 'proxy\.env');
  if not JaInstalado then
  begin
    { Reinstalação depois de desinstalar: oferece restaurar a configuração anterior. }
    BackupRestaurar := UltimoBackupDesinstalacao();
    if BackupRestaurar <> '' then
    begin
      quando := Copy(ExtractFileName(BackupRestaurar), Length('backup-desinstalacao-') + 1, 15);
      if EhSilencioso() then
        { a cópia da área de trabalho pode ser alterada por qualquer programa do usuário:
          sem alguém olhando, só se restaura o backup protegido do ProgramData }
        Restaurar := (ExpandConstant('{param:RESTAURAR|0}') = '1') and
                     (Pos(Lowercase(ExpandConstant('{userdesktop}')), Lowercase(BackupRestaurar)) <> 1)
      else if Pos(Lowercase(ExpandConstant('{userdesktop}')), Lowercase(BackupRestaurar)) = 1 then
        Restaurar := MsgBox('Encontrei uma cópia da configuração anterior na ÁREA DE TRABALHO (' + quando + '):' + #13#10 +
                            BackupRestaurar + #13#10#13#10 +
                            'ATENÇÃO: a área de trabalho pode ser alterada por qualquer programa aberto por você. ' +
                            'Só restaure se esta cópia foi feita por você e ninguém mexeu nela.' + #13#10#13#10 +
                            'Deseja RESTAURAR essa configuração (IPs, domínio, certificados, textos e backups)?' + #13#10 +
                            'Sim = restaurar     Não = configurar do zero', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES
      else
        Restaurar := MsgBox('Encontrei a configuração de uma instalação anterior, guardada na desinstalação (' + quando + '):' + #13#10 +
                            BackupRestaurar + #13#10#13#10 +
                            'Deseja RESTAURAR essa configuração (IPs, domínio, certificados, textos e backups)?' + #13#10 +
                            'Sim = restaurar     Não = configurar do zero', mbConfirmation, MB_YESNO) = IDYES;
      { Backup achado só na cópia da área de trabalho (o ProgramData foi apagado): traz
        tudo de volta ANTES de instalar, inclusive o estado original da máquina e o
        backup original do e-SUS, para a desinstalação futura saber voltar ao início. }
      if Restaurar and (Pos(Lowercase(ExpandConstant('{userdesktop}')), Lowercase(BackupRestaurar)) = 1) then
      begin
        Exec(ExpandConstant('{sys}\robocopy.exe'), '"' + ExpandConstant('{userdesktop}\Backup nginx-acesso-restrito\maquina-e-esus') + '" "' +
          ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip') + '" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP', '', SW_HIDE, ewWaitUntilTerminated, rc);
        ProtegerDados();
        BackupRestaurar := UltimoBackupDesinstalacao();
      end;
    end;
    exit;
  end;
  if CmpVersao('{#MyAppVersion}', prev) < 0 then
  begin
    { Downgrade só de propósito (ex.: a versão nova teve um problema crítico e é preciso
      voltar o PROGRAMA para a anterior): /PERMITIRDOWNGRADE=1, e na tela ainda confirma.
      Voltar só a CONFIGURAÇÃO para um estado anterior é outra coisa: "Backups e reversão". }
    if ExpandConstant('{param:PERMITIRDOWNGRADE|0}') = '1' then
    begin
      EhDowngrade := True;
      if EhSilencioso() then exit;
      Result := (MsgBox('Está instalada a versão ' + prev + ', MAIS NOVA que esta ({#MyAppVersion}).' + #13#10#13#10 +
                 'Deseja VOLTAR o programa para a versão {#MyAppVersion}? A configuração (.env), os certificados ' +
                 'e os backups são preservados, e a volta fica registrada no histórico de versões.',
                 mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES);
      exit;
    end;
    if not EhSilencioso() then
      MsgBox('Já existe uma versão MAIS NOVA instalada (' + prev + ').' + #13#10 +
             'Este instalador é da versão {#MyAppVersion}.' + #13#10#13#10 +
             'Para voltar a configuração a um estado anterior: menu Iniciar > Sentinela Lite > Backups e reversão.' + #13#10 +
             'Para voltar o programa para esta versão (problema crítico na mais nova): execute este instalador com /PERMITIRDOWNGRADE=1.', mbError, MB_OK);
    Result := False;
    exit;
  end;
  if EhSilencioso() then exit;
  if CmpVersao('{#MyAppVersion}', prev) = 0 then
    Result := (MsgBox('A versão ' + prev + ' já está instalada.' + #13#10#13#10 +
               'Deseja REINSTALAR / reparar? A configuração (.env), os certificados e os backups são preservados.',
               mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES)
  else
    Result := (MsgBox('Está instalada a versão ' + prev + '.' + #13#10#13#10 +
               'Deseja ATUALIZAR para a versão {#MyAppVersion} (nginx {#NginxVersao})?' + #13#10 +
               'A configuração (.env), os certificados e os backups são preservados.',
               mbConfirmation, MB_YESNO) = IDYES);
end;

{ ---- Assistente de configuração (só na primeira instalação) ----------------- }

procedure AbrirIfconfig(Sender: TObject);
var
  rc: Integer;
begin
  ShellExec('open', 'https://ifconfig.me', '', '', SW_SHOWNORMAL, ewNoWait, rc);
end;

procedure AbrirDocumentacao(Sender: TObject);
var
  rc: Integer;
begin
  ShellExec('open', '{#Repositorio}/blob/main/docs/tecnico/06-recursos-adicionais.md', '', '', SW_SHOWNORMAL, ewNoWait, rc);
end;

procedure InitializeWizard();
var
  Link, Explica: TNewStaticText;
begin
  PagRede := CreateInputQueryPage(wpSelectDir, 'Rede interna',
    'Quem pode acessar as rotas restritas (ex.: /reset do e-SUS)',
    'Informe o IP público da Secretaria de Saúde e/ou faixas internas, separados por vírgula ' +
    '(ex.: 203.0.113.10, 192.168.0.0/16). Para descobrir o IP público, use o link abaixo numa ' +
    'máquina da rede. O restante do sistema continua acessível de qualquer lugar.');
  PagRede.Add('IPs liberados:', False);
  PagRede.Values[0] := ExpandConstant('{param:IPS|}');
  { link clicável: abre o ifconfig.me no navegador }
  Link := TNewStaticText.Create(PagRede);
  Link.Parent := PagRede.Surface;
  Link.Caption := 'Descobrir o IP público desta rede (abre https://ifconfig.me no navegador)';
  Link.Cursor := crHand;
  Link.Font.Color := clBlue;
  Link.Font.Style := [fsUnderline];
  Link.OnClick := @AbrirIfconfig;
  Link.Left := PagRede.Edits[0].Left;
  Link.Top := PagRede.Edits[0].Top + PagRede.Edits[0].Height + ScaleY(10);
  { Servidor dentro da Secretaria: os computadores chegam com IP local, não com o público. }
  ChkRedeLocal := TNewCheckBox.Create(PagRede);
  ChkRedeLocal.Parent := PagRede.Surface;
  ChkRedeLocal.Left := PagRede.Edits[0].Left;
  ChkRedeLocal.Top := Link.Top + Link.Height + ScaleY(16);
  ChkRedeLocal.Width := PagRede.SurfaceWidth - ChkRedeLocal.Left;
  ChkRedeLocal.Caption := 'Liberar também a rede local deste servidor (recomendado)';
  ChkRedeLocal.Checked := ExpandConstant('{param:REDELOCAL|1}') = '1';
  Explica := TNewStaticText.Create(PagRede);
  Explica.Parent := PagRede.Surface;
  Explica.Left := ChkRedeLocal.Left + ScaleX(18);
  Explica.Top := ChkRedeLocal.Top + ChkRedeLocal.Height + ScaleY(2);
  Explica.Width := PagRede.SurfaceWidth - Explica.Left;
  Explica.WordWrap := True;
  Explica.Caption := 'Se o servidor do e-SUS fica dentro da Secretaria, os computadores da rede chegam a ele pela rede local ' +
    '(ex.: 192.168.0.x), e não pelo IP público. A faixa da rede é detectada automaticamente. ' +
    'Desmarque só se o servidor fica fora (data center ou nuvem).';

  PagSistema := CreateInputQueryPage(PagRede.ID, 'Sistema protegido: e-SUS PEC',
    'Endereço público e endereço interno',
    'O domínio público é o que os profissionais digitam no navegador (precisa apontar para este servidor). ' +
    'O endereço interno é onde o e-SUS responde neste computador (HTTP normal). Se o e-SUS estiver ' +
    'neste servidor com SSL próprio ou nas portas 80/443, ele é ajustado automaticamente, COM BACKUP; ' +
    'a desinstalação da proxy o devolve ao estado original.');
  PagSistema.Add('Domínio público (ex.: esus.seumunicipio.uf.gov.br):', False);
  PagSistema.Add('Endereço interno do e-SUS:', False);
  PagSistema.Values[0] := ExpandConstant('{param:DOMINIO|}');
  PagSistema.Values[1] := ExpandConstant('{param:UPSTREAM|http://127.0.0.1:8080}');

  { Certificado: SEMPRE Let's Encrypt (válido e gratuito, o mesmo que o e-SUS usa).
    Autoassinado não é oferecido: o navegador mostraria "não seguro" a todos. }
  PagEmail := CreateInputQueryPage(PagSistema.ID, 'Certificado HTTPS (Let''s Encrypt)',
    'Certificado válido e gratuito, renovado automaticamente',
    'O HTTPS é feito pela própria proxy com um certificado Let''s Encrypt, o mesmo padrão usado pelo e-SUS. ' +
    'Requisitos: o domínio público aponta para este servidor e a porta 80 está aberta para a internet. ' +
    'Até a primeira emissão, a proxy usa um certificado provisório só para ligar. ' +
    'Informe um e-mail para os avisos do Let''s Encrypt (ex.: vencimento).');
  PagEmail.Add('E-mail:', False);
  PagEmail.Values[0] := ExpandConstant('{param:EMAIL|}');

  PagPagina := CreateInputQueryPage(PagEmail.ID, 'Página de bloqueio',
    'Textos mostrados a quem for bloqueado',
    'Aparecem no rodapé da página genérica de bloqueio e de erros. Podem ser mudados depois em proxy\.env.');
  PagPagina.Add('Município (ex.: Seu Município):', False);
  PagPagina.Add('Setor:', False);
  PagPagina.Add('Responsável técnico (opcional, ex.: Nome – Cargo):', False);
  PagPagina.Values[0] := ExpandConstant('{param:MUNICIPIO|}');
  PagPagina.Values[1] := 'Secretaria Municipal de Saúde';

  { Painel administrativo: LIGADO por padrão na instalação nova (pode desmarcar e administrar pelo .env) }
  PagPainel := CreateInputOptionPage(PagPagina.ID, 'Painel administrativo',
    'Configurar e acompanhar a proxy pelo navegador (recomendado).',
    'Pelo painel você libera e bloqueia IPs, cadastra hosts e agentes e vê se está tudo funcionando, sem editar arquivos.' + #13#10#13#10 +
    'Na rede interna ele abre em http://<IP deste servidor>:8090 (neste computador: http://localhost:8090), sem certificado e só ' +
    'para a rede interna. Para abrir de fora, depois, configure um domínio próprio com HTTPS.' + #13#10#13#10 +
    'Ao terminar a instalação, o assistente mostra o login e uma senha provisória (só uma vez: anote).',
    False, False);
  PagPainel.Add('Instalar o painel administrativo (recomendado)');
  PagPainel.Values[0] := ExpandConstant('{param:PAINEL|1}') = '1';
  { página final: endereço do setup do painel (só aparece se o painel ainda não tem administrador) }
  PagAcesso := CreateOutputMsgMemoPage(wpInstalling, 'Painel administrativo: falta criar o administrador',
    'Ao concluir, o navegador abre a tela de configuração inicial do painel.',
    'Lá você define o login e a senha do administrador e, em seguida, cadastra o e-SUS:', '');
  AcessoPainel := '';
  UrlSetup := '';

  { Extras: DESLIGADOS por padrão. O foco da proxy é a proteção da rota /reset. }
  PagExtras := CreateInputOptionPage(PagPainel.ID, 'Configurações adicionais (opcionais)',
    'A proteção da rota /reset já vem ativada. Estas opções são extras e reduzem a exposição do sistema.',
    'Com elas, o e-SUS (ou o servidor inteiro) só responde às redes da instituição: quem está fora não alcança o sistema, o que diminui o risco de ataques contra falhas conhecidas e desconhecidas. ' +
    'Deixe desmarcado se não tiver certeza: cada opção pode ser ligada depois. Antes de ligar, leia a documentação (link abaixo).' + #13#10#13#10 +
    '- Zonas de segurança: o e-SUS inteiro só abre para a rede interna e para os IPs das unidades que você cadastrar. Os demais recebem a página de bloqueio.' + #13#10 +
    '- Agentes das UBS: unidades com IP dinâmico informam sozinhas o IP novo à proxy. Exige as zonas.' + #13#10 +
    '- Firewall restrito: a máquina inteira (acesso remoto, banco, compartilhamentos) só aceita as redes confiáveis; de fora, só as portas 80/443.' + #13#10 +
    '- Proxy fechada no firewall: o e-SUS só fica acessível nas redes confiáveis e nas unidades com agente ativo; quem está fora nem abre conexão. Liga também as três opções acima.',
    False, False);
  PagExtras.Add('Zonas de segurança (restringir o e-SUS a IPs cadastrados)');
  PagExtras.Add('Agentes das UBS (unidades com IP dinâmico)');
  PagExtras.Add('Firewall restrito (máquina inteira)');
  PagExtras.Add('Proxy fechada no firewall (só redes confiáveis e unidades com agente)');
  PagExtras.Values[0] := ExpandConstant('{param:ZONAS|0}') = '1';
  PagExtras.Values[1] := ExpandConstant('{param:AGENTES|0}') = '1';
  PagExtras.Values[2] := ExpandConstant('{param:FIREWALL|0}') = '1';
  PagExtras.Values[3] := ExpandConstant('{param:PROXYRESTRITA|0}') = '1';
  { link clicável para a documentação, logo abaixo das opções }
  PagExtras.CheckListBox.Height := ScaleY(104);
  Link := TNewStaticText.Create(PagExtras);
  Link.Parent := PagExtras.Surface;
  Link.Caption := 'Documentação da proxy: {#Repositorio}';
  Link.Cursor := crHand;
  Link.Font.Color := clBlue;
  Link.Font.Style := [fsUnderline];
  Link.OnClick := @AbrirDocumentacao;
  Link.Left := PagExtras.CheckListBox.Left;
  Link.Top := PagExtras.CheckListBox.Top + PagExtras.CheckListBox.Height + ScaleY(8);

  PagGestao := CreateInputQueryPage(PagExtras.ID, 'Firewall restrito', 'IPs da equipe de TI',
    'Estes IPs SEMPRE chegam a esta máquina, mesmo com o firewall restrito. Informe o IP fixo de onde a TI acessa ' +
    'o servidor (separe por vírgula). Sem ele, você pode perder o acesso remoto. Emergência: redes-confiaveis.ps1 abrir.');
  PagGestao.Add('IPs/faixas da equipe de TI:', False);
  PagGestao.Values[0] := ExpandConstant('{param:GESTAO|}');
end;

{ Instalação automatizada: /DOMINIO=... (e /IPS, /EMAIL...) configura o e-SUS já na instalação, como
  antes. Sem ela, o instalador só instala: nenhuma pergunta; o administrador, o e-SUS e os outros
  sistemas são cadastrados depois, pelo painel no navegador. }
function ModoAutomatico(): Boolean;
begin
  Result := Trim(ExpandConstant('{param:DOMINIO|}')) <> '';
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  if PageID = PagAcesso.ID then
    Result := AcessoPainel = ''
  else if (not ModoAutomatico()) and ((PageID = PagRede.ID) or (PageID = PagSistema.ID) or (PageID = PagPainel.ID) or
     (PageID = PagEmail.ID) or (PageID = PagPagina.ID) or (PageID = PagExtras.ID) or (PageID = PagGestao.ID)) then
    Result := True
  else if JaInstalado and ((PageID = wpWelcome) or (PageID = wpLicense) or (PageID = wpSelectDir) or (PageID = wpReady) or
     (PageID = PagRede.ID) or (PageID = PagSistema.ID) or (PageID = PagPainel.ID) or
     (PageID = PagEmail.ID) or (PageID = PagPagina.ID) or (PageID = PagExtras.ID) or (PageID = PagGestao.ID)) then
    Result := True
  else if Restaurar and ((PageID = PagRede.ID) or (PageID = PagSistema.ID) or (PageID = PagPainel.ID) or
     (PageID = PagEmail.ID) or (PageID = PagPagina.ID) or (PageID = PagExtras.ID) or (PageID = PagGestao.ID)) then
    Result := True
  else if (PageID = PagGestao.ID) and not PagExtras.Values[2] and not PagExtras.Values[3] then
    Result := True;
end;

function SoTem(const s, permitidos: string): Boolean;
var
  i: Integer;
begin
  Result := Length(s) > 0;
  for i := 1 to Length(s) do
    if Pos(s[i], permitidos) = 0 then begin Result := False; exit; end;
end;

function Antes(const s, sep: string): string;   { parte antes de sep (ou tudo) }
var
  p: Integer;
begin
  p := Pos(sep, s);
  if p > 0 then Result := Copy(s, 1, p - 1) else Result := s;
end;

{ Domínio colado de qualquer jeito -> só o nome:
  "https://Esus.Cidade.gov.br:443/dashboard.php?x=1" -> "esus.cidade.gov.br" }
function LimparDominio(const s: string): string;
var
  d: string;
  p: Integer;
begin
  d := Lowercase(Trim(s));
  p := Pos('://', d);
  if p > 0 then d := Copy(d, p + 3, Length(d));
  d := Antes(Antes(Antes(d, '/'), '?'), '#');
  p := Pos('@', d);
  if p > 0 then d := Copy(d, p + 1, Length(d));
  d := Antes(d, ':');
  while (Length(d) > 0) and (d[Length(d)] = '.') do d := Copy(d, 1, Length(d) - 1);
  Result := d;
end;

{ Nome de domínio de verdade: rótulos de 1 a 63 caracteres, sem "-" nas pontas,
  terminando em letras (ex.: .br). IP não serve: o HTTPS e a proteção dependem do nome. }
function DominioValido(const d: string): Boolean;
var
  i, ini: Integer;
  rotulo: string;
begin
  Result := False;
  if (Length(d) < 4) or (Length(d) > 253) or (Pos('.', d) = 0) or (Pos('..', d) > 0) then exit;
  if not SoTem(d, 'abcdefghijklmnopqrstuvwxyz0123456789.-') then exit;
  ini := 1;
  rotulo := '';
  for i := 1 to Length(d) + 1 do
    if (i > Length(d)) or (d[i] = '.') then
    begin
      rotulo := Copy(d, ini, i - ini);
      if (Length(rotulo) < 1) or (Length(rotulo) > 63) or (rotulo[1] = '-') or (rotulo[Length(rotulo)] = '-') then exit;
      ini := i + 1;
    end;
  if (Length(rotulo) < 2) or not SoTem(rotulo, 'abcdefghijklmnopqrstuvwxyz') then exit;
  Result := True;
end;

{ Endereço interno: sem esquema vira http://; tira a barra final. }
function LimparUpstream(const s: string): string;
var
  u: string;
begin
  u := Trim(s);
  if Pos('https://', Lowercase(u)) = 1 then u := 'https://' + Copy(u, 9, Length(u))
  else if Pos('http://', Lowercase(u)) = 1 then u := 'http://' + Copy(u, 8, Length(u))
  else if u <> '' then u := 'http://' + u;
  while (Length(u) > 0) and (u[Length(u)] = '/') do u := Copy(u, 1, Length(u) - 1);
  Result := u;
end;

{ Só http(s)://endereço[:porta], sem caminho (é o que o gerador aceita). }
function UpstreamValido(const u: string): Boolean;
var
  h, porta: string;
  p: Integer;
begin
  Result := False;
  if Pos('https://', u) = 1 then h := Copy(u, 9, Length(u))
  else if Pos('http://', u) = 1 then h := Copy(u, 8, Length(u))
  else exit;
  if not SoTem(Lowercase(h), 'abcdefghijklmnopqrstuvwxyz0123456789.-:[]') then exit;
  if h[1] <> '[' then
  begin
    p := Pos(':', h);
    if p = 1 then exit;
    if p > 0 then
    begin
      porta := Copy(h, p + 1, Length(h));
      if (porta = '') or not SoTem(porta, '0123456789') or (Length(porta) > 5) or (StrToIntDef(porta, 0) < 1) or (StrToIntDef(porta, 0) > 65535) then exit;
    end;
  end;
  Result := True;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  d, u: string;
begin
  Result := True;
  { Na instalação silenciosa o Inno também chama esta função. Recusar uma tela ou
    perguntar algo (a resposta padrão é "Não") TRAVA a instalação. Por isso, no modo
    silencioso, nada é recusado aqui: um valor faltando faz o configurador falhar com
    código de erro (a configuração anterior é mantida). As travas dos extras ficam no
    código: agentes ligam as zonas e o firewall restrito sem IPS_GESTAO não é aplicado. }
  if EhSilencioso() then exit;
  if CurPageID = PagRede.ID then
  begin
    if not SoTem(Trim(PagRede.Values[0]), '0123456789abcdefABCDEF:./, ') then
    begin
      MsgBox('Informe pelo menos um IP ou faixa (ex.: 203.0.113.10, 192.168.0.0/16).', mbError, MB_OK);
      Result := False;
    end;
  end
  else if CurPageID = PagSistema.ID then
  begin
    d := LimparDominio(PagSistema.Values[0]);
    u := LimparUpstream(PagSistema.Values[1]);
    if not DominioValido(d) then
    begin
      MsgBox('Domínio público inválido: "' + Trim(PagSistema.Values[0]) + '"' + #13#10#13#10 +
             'Informe só o nome do domínio, por exemplo:' + #13#10 + '    esus.seumunicipio.uf.gov.br' + #13#10#13#10 +
             'Sem https://, sem caminho (como /dashboard.php) e sem porta. ' +
             'Endereço IP não serve: o HTTPS e a proteção dependem do domínio.', mbError, MB_OK);
      Result := False;
    end
    else if not UpstreamValido(u) then
    begin
      MsgBox('Endereço interno do e-SUS inválido: "' + Trim(PagSistema.Values[1]) + '"' + #13#10#13#10 +
             'Use http://endereço:porta, por exemplo:' + #13#10 + '    http://127.0.0.1:8080' + #13#10#13#10 +
             'Sem caminho depois da porta (como /pec ou /login).', mbError, MB_OK);
      Result := False;
    end
    else
    begin
      if (d <> Trim(PagSistema.Values[0])) or (u <> Trim(PagSistema.Values[1])) then
        MsgBox('Ajustei para o formato esperado:' + #13#10#13#10 +
               'Domínio público:  ' + d + #13#10 + 'Endereço interno:  ' + u, mbInformation, MB_OK);
      PagSistema.Values[0] := d;
      PagSistema.Values[1] := u;
    end;
  end
  else if CurPageID = PagEmail.ID then
  begin
    if Pos('@', PagEmail.Values[0]) < 2 then
    begin
      MsgBox('Informe um e-mail válido para o Let''s Encrypt.', mbError, MB_OK);
      Result := False;
    end;
  end
  else if CurPageID = PagExtras.ID then
  begin
    if PagExtras.Values[3] and not (PagExtras.Values[0] and PagExtras.Values[1] and PagExtras.Values[2]) then
    begin
      MsgBox('A proxy fechada no firewall depende das zonas, dos agentes e do firewall restrito: essas opções também foram marcadas.' + #13#10#13#10 +
             'Com ela, o e-SUS SÓ fica acessível dentro das redes confiáveis e nas unidades onde o agente estiver instalado e ativo. ' +
             'Os agentes usam a porta 8443: https://<domínio>:8443.', mbInformation, MB_OK);
      PagExtras.Values[0] := True; PagExtras.Values[1] := True; PagExtras.Values[2] := True;
    end;
    if PagExtras.Values[1] and not PagExtras.Values[0] then
    begin
      MsgBox('Os agentes das UBS alimentam as zonas de segurança: a opção "Zonas de segurança" também foi marcada.', mbInformation, MB_OK);
      PagExtras.Values[0] := True;
    end;
    if PagExtras.Values[0] then
      Result := MsgBox('Com as zonas de segurança, o e-SUS só abre para a rede interna (IPs liberados) e para as unidades cadastradas.' + #13#10#13#10 +
                       'Até você cadastrar as unidades (menu Iniciar > "Zonas e bloqueios de IP") ou instalar os agentes, ' +
                       'os profissionais de FORA da rede interna NÃO acessam o e-SUS.' + #13#10#13#10 +
                       'Continuar com as zonas ligadas?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
  end
  else if CurPageID = PagGestao.ID then
  begin
    if not SoTem(Trim(PagGestao.Values[0]), '0123456789abcdefABCDEF:./, ') then
    begin
      MsgBox('Informe pelo menos um IP ou faixa da equipe de TI (ex.: 200.10.20.30).', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

function UsaLetsEncrypt(): Boolean;
begin
  Result := (not JaInstalado) and (not Restaurar);
end;

{ ---- Instalação --------------------------------------------------------------- }

procedure RunHidden(const exe, params: string; var rc: Integer);
begin
  if not Exec(exe, params, '', SW_HIDE, ewWaitUntilTerminated, rc) then rc := -1;
end;

{ Antes de copiar: para o serviço (o nginx.exe em execução fica travado). }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  rc: Integer;
  d: string;
begin
  Result := '';
  { Estado ORIGINAL da máquina (uma única vez, nunca apagado): política completa do
    Firewall do Windows (netsh advfirewall export), serviços, tarefas e portas em uso. }
  d := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip\estado-original');
  if not FileExists(d + '\info.txt') then
    RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -ExecutionPolicy Bypass -Command "$d=''' + d + '''; New-Item -ItemType Directory -Force $d | Out-Null; ' +
      'netsh advfirewall export (Join-Path $d ''firewall.wfw'') | Out-Null; ' +
      'Get-NetFirewallProfile | Select-Object Name,Enabled,DefaultInboundAction | Format-Table | Out-File (Join-Path $d ''firewall-perfis.txt''); ' +
      'Get-Service | Select-Object Name,Status,StartType | Export-Csv (Join-Path $d ''servicos.csv'') -NoTypeInformation; ' +
      'Get-ScheduledTask | Select-Object TaskPath,TaskName,State | Export-Csv (Join-Path $d ''tarefas.csv'') -NoTypeInformation; ' +
      'Get-NetTCPConnection -State Listen | Select-Object LocalAddress,LocalPort,OwningProcess | Export-Csv (Join-Path $d ''portas.csv'') -NoTypeInformation; ' +
      'Set-Content (Join-Path $d ''info.txt'') (''data='' + (Get-Date -Format ''dd/MM/yyyy HH:mm:ss'') + [Environment]::NewLine + ' +
      '''Estado da maquina ANTES da primeira instalacao da proxy. Firewall: netsh advfirewall import firewall.wfw'')"', rc);
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'stop "{#Servico}"', rc);
  { o painel roda o Python da pasta do programa: parado, os arquivos podem ser trocados (o configurar religa) }
  RunHidden(ExpandConstant('{sys}\sc.exe'), 'stop "{#Servico}-painel"', rc);
  Sleep(2000);
end;

{ PAINEL=1 no .env (a última definição vale) }
function PainelLigado(): Boolean;
var
  linhas: TArrayOfString;
  i: Integer;
  t: string;
begin
  Result := False;
  if not LoadStringsFromFile(ExpandConstant('{app}\proxy\.env'), linhas) then exit;
  for i := 0 to GetArrayLength(linhas) - 1 do
  begin
    t := Trim(linhas[i]);
    if Pos('PAINEL=', t) = 1 then Result := Trim(Copy(t, 8, 10)) = '1';
  end;
end;

{ A chave existe no .env (com qualquer valor)? }
function EnvTemChave(chave: string): Boolean;
var
  linhas: TArrayOfString;
  i: Integer;
begin
  Result := False;
  if not LoadStringsFromFile(ExpandConstant('{app}\proxy\.env'), linhas) then exit;
  for i := 0 to GetArrayLength(linhas) - 1 do
    if Pos(chave + '=', Trim(linhas[i])) = 1 then Result := True;
end;

{ Valor de uma chave do .env (a última definição vale) ou o padrão. }
function ValorEnv(chave, padrao: string): string;
var
  linhas: TArrayOfString;
  i: Integer;
  t: string;
begin
  Result := padrao;
  if not LoadStringsFromFile(ExpandConstant('{app}\proxy\.env'), linhas) then exit;
  for i := 0 to GetArrayLength(linhas) - 1 do
  begin
    t := Trim(linhas[i]);
    if (Pos(chave + '=', t) = 1) and (Trim(Copy(t, Length(chave) + 2, 50)) <> '') then
      Result := Trim(Copy(t, Length(chave) + 2, 50));
  end;
end;

{ Painel sem administrador: gera a chave de instalação (uso único, 24 h) e monta o endereço do setup.
  A chave vai depois do "#": o navegador não a manda ao servidor (não fica em log nenhum).
  Ela passa por um arquivo temporário do instalador, apagado logo em seguida. }
procedure CriarAcessoPainel();
var
  arq, chave: string;
  linhas: TArrayOfString;
  i, rc: Integer;
begin
  arq := ExpandConstant('{tmp}\painel-setup.txt');
  DeleteFile(arq);
  RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\acesso-restrito.ps1') +
    '" painel setup --arquivo "' + arq + '"', rc);
  if not LoadStringsFromFile(arq, linhas) then exit;   { já tinha administrador (atualização): nada a mostrar }
  DeleteFile(arq);
  chave := '';
  for i := 0 to GetArrayLength(linhas) - 1 do
    if Pos('CHAVE=', linhas[i]) = 1 then chave := Trim(Copy(linhas[i], 7, 100));
  if chave = '' then exit;
  UrlSetup := 'http://localhost:' + ValorEnv('PAINEL_PORTA_REDE', '8090') + '/setup#chave=' + chave;
  AcessoPainel :=
    DetectadoTxt +
    'Endereço (neste computador):' + #13#10 +
    '    ' + UrlSetup + #13#10#13#10 +
    'De outro computador da rede interna, troque "localhost" pelo IP deste servidor.' + #13#10#13#10 +
    'Chave de instalação:  ' + chave + #13#10 +
    'Vale por 24 horas e uma única vez. Venceu ou perdeu? Gere outra: menu Iniciar > Sentinela Lite > Painel: nova chave de instalação.' + #13#10#13#10 +
    'Depois de criar o administrador, o painel pede o sistema a proteger (domínio do e-SUS, endereço interno, ' +
    'IP da Secretaria e e-mail do certificado). Até lá, o e-SUS segue funcionando como estava.' + #13#10#13#10 +
    'Recomendado: ligue a verificação em duas etapas em "Minha conta" (é ela que permite entrar de fora da rede interna).' + #13#10#13#10 +
    'Atalho do painel: menu Iniciar > Sentinela Lite > Painel administrativo.';
  PagAcesso.RichEditViewer.Lines.Text := AcessoPainel;
end;

{ e-SUS e SAIS deste servidor: só detecta e guarda o backup da configuração (NADA é alterado).
  O ajuste (sair da 80/443, desligar o HTTPS próprio) é decisão de quem configura, pelo painel. }
function ValLinhas(linhas: TArrayOfString; chave: string): string;
var
  j: Integer;
begin
  Result := '';
  for j := 0 to GetArrayLength(linhas) - 1 do
    if Pos(chave + '=', linhas[j]) = 1 then Result := Trim(Copy(linhas[j], Length(chave) + 2, 500));
end;

function ResumoSistemas(): string;
var
  arq, nome, pre, v: string;
  linhas: TArrayOfString;
  k, rc: Integer;
begin
  Result := '';
  arq := ExpandConstant('{tmp}\sistemas.txt');
  DeleteFile(arq);
  { UTF-8 sem BOM: com BOM a primeira linha nao seria reconhecida }
  RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "[IO.File]::WriteAllLines(''' + arq + ''', [string[]](& ''' +
    ExpandConstant('{app}\acesso-restrito.ps1') + ''' sistemas detectar --backup))"', rc);
  if not LoadStringsFromFile(arq, linhas) then exit;
  for k := 0 to 1 do
  begin
    if k = 0 then begin pre := 'ESUS'; nome := 'e-SUS PEC'; end else begin pre := 'SAIS'; nome := 'SAIS'; end;
    if ValLinhas(linhas, pre + '_ENCONTRADO') = '1' then
    begin
      v := '';
      if ValLinhas(linhas, pre + '_SSL') = '1' then v := ', com HTTPS próprio';
      Result := Result + nome + ' encontrado em ' + ValLinhas(linhas, pre + '_PASTA') + ' (porta ' + ValLinhas(linhas, pre + '_PORTA') + v + ').' + #13#10 +
        '    Nada foi alterado. Backup da configuração: ' + ValLinhas(linhas, pre + '_BACKUP') + #13#10;
      if ValLinhas(linhas, pre + '_PRONTO') = '1' then
        Result := Result + '    Já pode ficar atrás da proxy: endereço interno http://127.0.0.1:' + ValLinhas(linhas, pre + '_PORTA_PROXY') + '.' + #13#10#13#10
      else
        Result := Result + '    Para ficar atrás da proxy, ele precisa sair das portas 80/443 e desligar o HTTPS próprio. ' +
          'O painel mostra o passo a passo, ou faz o ajuste por você (com backup e volta automática).' + #13#10#13#10;
    end;
  end;
end;

function TemSetup(): Boolean;
begin
  Result := UrlSetup <> '';
end;

function EnderecoSetup(Param: string): string;
begin
  Result := UrlSetup;
end;

{ Cópias na pasta de onde o instalador foi executado (ex.: Downloads): abrem sem administrador.
  O log original (logs\instalacao.log) é só para administradores; na cópia, valores que parecem
  segredo (64 caracteres hexadecimais) viram ***. Pasta sem permissão de gravação: segue sem a cópia. }
function ArquivoNaOrigem(const nome: string): string;
begin
  Result := AddBackslash(ExpandConstant('{src}')) + nome;
end;

function TemLogNaOrigem(): Boolean;
begin
  Result := FileExists(ArquivoNaOrigem('sentinela-lite-instalacao.log'));
end;

procedure CopiarLogParaOrigem();
var
  rc: Integer;
begin
  RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { $t=''''; foreach($f in ''' +
    PsTexto(ExpandConstant('{%TEMP}\sentinela-lite-requisitos.txt')) + ''',''' + PsTexto(ExpandConstant('{app}\logs\instalacao.log')) +
    '''){ if(Test-Path $f){ $t+=[IO.File]::ReadAllText($f)+[Environment]::NewLine } }; ' +
    '$t=$t -replace ''[0-9a-fA-F]{64}'',''***''; [IO.File]::WriteAllText(''' + PsTexto(ArquivoNaOrigem('sentinela-lite-instalacao.log')) +
    ''',$t,(New-Object Text.UTF8Encoding($true))) } catch { exit 1 }"', rc);
end;

procedure GravarAcessoNaOrigem();
var
  l: TArrayOfString;
begin
  SetArrayLength(l, 1);
  l[0] := 'Sentinela Lite - configuração inicial do painel administrativo' + #13#10#13#10 + AcessoPainel + #13#10#13#10 +
          'A chave vale uma única vez: depois de criar o administrador, este arquivo pode ser apagado.' + #13#10;
  SaveStringsToUTF8File(ArquivoNaOrigem('sentinela-lite-painel-acesso.txt'), l, False);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  resp, params, municipio: string;
  aviso: AnsiString;
  linhas: TArrayOfString;
  portaAg: Integer;
  rc: Integer;
begin
  if CurStep <> ssPostInstall then exit;
  params := '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\proxy\scripts\configurar-windows.ps1') +
            '" -Pasta "' + ExpandConstant('{app}') + '" -Versao "{#MyAppVersion}"';
  if VersaoPrev <> '' then params := params + ' -VersaoAnterior "' + VersaoPrev + '"';
  if EhDowngrade then params := params + ' -Downgrade';
  { Restaurar a configuração guardada na última desinstalação. }
  if Restaurar and not FileExists(ExpandConstant('{app}\proxy\.env')) then
  begin
    WizardForm.StatusLabel.Caption := 'Restaurando a configuração anterior...';
    RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -ExecutionPolicy Bypass -Command "$b=''' + PsTexto(BackupRestaurar) + '''; $a=''' + PsTexto(ExpandConstant('{app}')) + '''; ' +
      'foreach($i in ''proxy\.env'',''ssl'',''backup-acesso-restrito'',''conf\acesso-restrito\extras'',''conf\acesso-restrito\listas''){ $s=Join-Path $b $i; $d=Join-Path $a $i; ' +
      'if(Test-Path $s -PathType Container){ New-Item -ItemType Directory -Force $d | Out-Null; Copy-Item (Join-Path $s ''*'') $d -Recurse -Force } ' +
      'elseif(Test-Path $s){ New-Item -ItemType Directory -Force (Split-Path $d) | Out-Null; Copy-Item $s $d -Force } }"', rc);
  end;
  { Atualização de uma versão anterior à 1.2.0 (sem PAINEL no .env): liga o painel, a novidade da 1.2.0.
    Quem pôs PAINEL=0 de propósito continua sem ele. }
  if FileExists(ExpandConstant('{app}\proxy\.env')) and not EnvTemChave('PAINEL') then
    SaveStringToFile(ExpandConstant('{app}\proxy\.env'), #13#10 + 'PAINEL=1' + #13#10, True);
  { Primeira instalação, sem /DOMINIO: o .env mínimo. Nenhum sistema ainda (o nginx sobe só com o painel,
    sem ocupar a 80/443, e o e-SUS fica como está); a rede local deste servidor abre o painel. }
  if (not FileExists(ExpandConstant('{app}\proxy\.env'))) and not ModoAutomatico() then
  begin
    SetArrayLength(linhas, 9);
    linhas[0] := 'IPS_LIBERADOS=';
    linhas[1] := 'LIBERAR_REDE_LOCAL=' + ExpandConstant('{param:REDELOCAL|1}');
    linhas[2] := 'SISTEMAS=ESUS';
    linhas[3] := 'ESUS_ATIVO=0';
    linhas[4] := 'ESUS_DOMINIO=';
    linhas[5] := 'SAIS_ATIVO=0';
    linhas[6] := 'PAINEL=1';
    linhas[7] := 'LETSENCRYPT_EMAIL=';
    linhas[8] := 'ESUS_PREPARAR=0';   { o e-SUS so e ajustado a pedido, pelo painel ("Ajustar para mim") }
    resp := ExpandConstant('{app}\proxy\respostas.tmp');
    SaveStringsToUTF8File(resp, linhas, False);
    params := params + ' -Respostas "' + resp + '"';
  end
  { Primeira instalação automatizada (/DOMINIO=...): as respostas viram o .env (em UTF-8). }
  else if not FileExists(ExpandConstant('{app}\proxy\.env')) then
  begin
    municipio := Trim(PagPagina.Values[0]);
    if municipio = '' then municipio := 'Seu Município';
    SetArrayLength(linhas, 17);
    linhas[0] := 'IPS_LIBERADOS=' + Trim(PagRede.Values[0]);
    linhas[1] := 'ESUS_DOMINIO=' + LimparDominio(PagSistema.Values[0]);   { tambem na instalacao silenciosa }
    linhas[2] := 'ESUS_UPSTREAM=' + LimparUpstream(PagSistema.Values[1]);
    linhas[3] := 'ESUS_SSL=letsencrypt';
    linhas[4] := 'LETSENCRYPT_EMAIL=' + Trim(PagEmail.Values[0]);
    linhas[5] := 'ORG_NOME=Sistema fornecido pela Prefeitura Municipal de ' + municipio;
    linhas[6] := 'ORG_SETOR=' + Trim(PagPagina.Values[1]);
    linhas[7] := 'RESPONSAVEL=' + Trim(PagPagina.Values[2]);
    linhas[8] := 'SAIS_ATIVO=0';
    { configurações adicionais (desligadas, a menos que marcadas no assistente) }
    { proxy fechada no firewall liga as tres anteriores (tambem na instalacao silenciosa) }
    if PagExtras.Values[0] or PagExtras.Values[1] or PagExtras.Values[3] then linhas[9] := 'ESUS_ZONAS=TODAS' else linhas[9] := 'ESUS_ZONAS=';   { agentes exigem zonas }
    if PagExtras.Values[1] or PagExtras.Values[3] then linhas[10] := 'OUVINTE=1' else linhas[10] := 'OUVINTE=0';
    if PagExtras.Values[2] or PagExtras.Values[3] then linhas[11] := 'FIREWALL_RESTRITO=1' else linhas[11] := 'FIREWALL_RESTRITO=0';
    if PagExtras.Values[3] then linhas[14] := 'FIREWALL_PROXY_RESTRITA=1' else linhas[14] := 'FIREWALL_PROXY_RESTRITA=0';
    linhas[12] := 'IPS_GESTAO=' + Trim(PagGestao.Values[0]);
    if ChkRedeLocal.Checked then linhas[13] := 'LIBERAR_REDE_LOCAL=1' else linhas[13] := 'LIBERAR_REDE_LOCAL=0';
    { porta do sinal dos agentes com a proxy fechada: /PORTAAGENTES=<n>; invalida ou reservada volta ao padrao }
    portaAg := StrToIntDef(Trim(ExpandConstant('{param:PORTAAGENTES|8443}')), 0);
    if (portaAg < 1) or (portaAg > 65535) or (portaAg = 80) or (portaAg = 443) or (portaAg = 18089) or (portaAg = 18090) then portaAg := 8443;
    linhas[15] := 'PORTA_AGENTES=' + IntToStr(portaAg);
    if PagPainel.Values[0] then linhas[16] := 'PAINEL=1' else linhas[16] := 'PAINEL=0';
    resp := ExpandConstant('{app}\proxy\respostas.tmp');
    SaveStringsToUTF8File(resp, linhas, False);
    params := params + ' -Respostas "' + resp + '"';
  end;
  WizardForm.StatusLabel.Caption := 'Gerando e aplicando a configuração da proxy...';
  RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), params, rc);
  if (rc = 2) and not EhSilencioso() then
  begin
    { Leigo não sabe ligar o firewall: o instalador oferece e faz. }
    if MsgBox('A proteção foi instalada, mas o FIREWALL DO WINDOWS ESTÁ DESLIGADO.' + #13#10#13#10 +
              'Desligado, qualquer um pode acessar o e-SUS direto pela porta interna (ex.: 8080) e ' +
              'CONTORNAR a proteção do /reset.' + #13#10#13#10 +
              'Deseja que o instalador LIGUE o Firewall do Windows agora? (recomendado)' + #13#10 +
              'As regras da proteção já estão criadas; o acesso ao e-SUS pelo endereço (domínio) continua normal.',
              mbConfirmation, MB_YESNO) = IDYES then
    begin
      RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
        '-NoProfile -Command "Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True"', rc);
      if rc = 0 then MsgBox('Firewall do Windows ligado.', mbInformation, MB_OK)
      else MsgBox('Não foi possível ligar o firewall automaticamente. Ligue em: Painel de Controle > Firewall do Windows Defender.', mbError, MB_OK);
    end;
    rc := 0;
  end;
  { e-SUS e SAIS: detecta e guarda o backup (também na silenciosa); o resumo vai para a página final }
  if rc = 0 then DetectadoTxt := ResumoSistemas();
  { Painel sem administrador: chave de instalação e endereço do setup na página final (nunca na silenciosa) }
  if (rc = 0) and not EhSilencioso() and PainelLigado() then
  begin
    WizardForm.StatusLabel.Caption := 'Preparando a configuração inicial do painel administrativo...';
    CriarAcessoPainel();
  end;
  { log e acesso ao painel também na pasta do instalador (abrem sem administrador) }
  CopiarLogParaOrigem();
  if AcessoPainel <> '' then
  begin
    GravarAcessoNaOrigem();
    if FileExists(ArquivoNaOrigem('sentinela-lite-painel-acesso.txt')) then
      PagAcesso.RichEditViewer.Lines.Text := AcessoPainel + #13#10#13#10 +
        'Este texto também foi salvo em: ' + ArquivoNaOrigem('sentinela-lite-painel-acesso.txt');
  end;
  { Certificado: se não deu para emitir agora, explica o que conferir (o arquivo traz o motivo). }
  if (rc = 0) and not EhSilencioso() and FileExists(ExpandConstant('{app}\logs\certificado-pendente.txt')) then
  begin
    LoadStringFromFile(ExpandConstant('{app}\logs\certificado-pendente.txt'), aviso);
    MsgBox('A proteção está funcionando, mas o certificado HTTPS ainda não pôde ser emitido.' + #13#10#13#10 + aviso, mbInformation, MB_OK);
  end
  else if (rc <> 0) and not EhSilencioso() then
    MsgBox('A configuração da proxy NÃO foi concluída (código ' + IntToStr(rc) + ').' + #13#10#13#10 +
           'A configuração anterior foi mantida. Veja o log (cópia na pasta do instalador):' + #13#10 +
           ArquivoNaOrigem('sentinela-lite-instalacao.log') + #13#10#13#10 +
           'Corrija proxy\.env e use "Reaplicar configuração" no menu Iniciar.', mbError, MB_OK);
end;
