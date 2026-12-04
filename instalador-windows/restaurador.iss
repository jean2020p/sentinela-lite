; ============================================================================
;  nginx-acesso-restrito-ip - Restaurador de backup (projeto Inno Setup INDEPENDENTE)
;
;  Um assistente como o instalador, mas que NAO instala: so devolve a configuracao
;  do Sentinela Lite a um backup e a reaplica.
;    - acha a instalacao pelo registro (ou /PASTA=C:\... para testes);
;    - lista os backups: os das desinstalacoes (ProgramData\backup-desinstalacao-*,
;      e a copia da area de trabalho se o ProgramData tiver sido apagado) e os do
;      proprio Sentinela (ProgramData\sentinela\*: a pedido, automaticos, antes de
;      restaurar, migracao);
;    - guarda o estado atual ANTES (backup do Sentinela "antes-de-restaurar"),
;      restaura .env, configuracao do painel, listas, paginas proprias, contas do
;      painel e certificados, e reaplica. Se a configuracao nao subir, volta sozinho
;      ao que estava.
;  Em lote: nginx-acesso-restrito-restaurar.exe /VERYSILENT /BACKUP=<nome>|ultimo
;  Compilado por instalador-windows\compilar.ps1. Codigo livre (licenca EUPL 1.2).
; ============================================================================

#define Repositorio "https://github.com/jean2020p/sentinela-lite"
#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif
#ifndef OutDir
  #define OutDir "..\releases"
#endif
#define ChaveReg "SOFTWARE\nginx-acesso-restrito-ip"

[Setup]
AppId={{9C2B7E41-6A0D-4F3B-8E52-3D7A1F0C6B94}
AppName=Sentinela Lite - Restaurar backup
AppVersion={#MyAppVersion}
AppVerName=Sentinela Lite - Restaurar backup
AppPublisher=Jean Informática (software livre, EUPL 1.2)
AppPublisherURL=https://jeaninformatica.com.br/
AppSupportURL={#Repositorio}
AppUpdatesURL={#Repositorio}
AppCopyright=© 2026 Jean Informática. Licenciada nos termos da EUPL
CreateAppDir=no
Uninstallable=no
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
DisableProgramGroupPage=yes
CloseApplications=no
SetupIconFile=icones\restaurador.ico
OutputDir={#OutDir}
OutputBaseFilename=nginx-acesso-restrito-restaurar
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Messages]
SetupWindowTitle=Sentinela Lite - Restaurar backup
WelcomeLabel1=Restaurar um backup do Sentinela Lite
WelcomeLabel2=Este assistente NÃO instala nada: ele devolve a configuração do Sentinela Lite a um backup (IPs liberados, sistemas, domínios, configuração e contas do painel, bloqueios, páginas próprias e certificados) e a reaplica.%n%nAntes, o estado atual é guardado (backup "antes de restaurar"), para você poder voltar a ele por aqui ou pela tela Backups do painel. Se a configuração do backup não subir, o Sentinela volta sozinho ao que estava.%n%nUse depois de reinstalar (a instalação começa do zero) para voltar à configuração de antes da desinstalação.
WizardReady=Pronto para restaurar
ReadyLabel1=O assistente está pronto para restaurar o backup escolhido.
ReadyLabel2a=Clique em Restaurar para continuar.
ReadyLabel2b=Clique em Restaurar para continuar.
ButtonInstall=&Restaurar
WizardInstalling=Restaurando
InstallingLabel=Aguarde: a configuração do backup é restaurada e reaplicada (leva alguns minutos).
FinishedHeadingLabel=Restauração
FinishedLabelNoIcons=Restauração concluída.
FinishedLabel=Restauração concluída.

[Code]
var
  Pasta, Resultado: string;
  Falhou: Boolean;
  Escolha: Integer;
  Nomes, Tipos, Rotulos, Chaves: TArrayOfString;   { Tipos: desinstalacao | desktop | sentinela }
  PagBackup: TInputOptionWizardPage;

function RunHidden(const exe, params: string): Integer;
begin
  if not Exec(exe, params, '', SW_HIDE, ewWaitUntilTerminated, Result) then Result := -1;
end;

function DadosDir(): string;
begin
  Result := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip');
end;

function CopiaDesktop(): string;
begin
  Result := ExpandConstant('{userdesktop}\Backup nginx-acesso-restrito\maquina-e-esus');
end;

{ ProgramData\nginx-acesso-restrito-ip: só SYSTEM e Administradores (guarda chaves e contas). }
procedure ProtegerDados();
var
  ic: string;
begin
  ic := ExpandConstant('{sys}\icacls.exe');
  ForceDirectories(DadosDir());
  RunHidden(ic, '"' + DadosDir() + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F');
  RunHidden(ic, '"' + DadosDir() + '" /setowner *S-1-5-32-544 /T /C /Q');
  RunHidden(ic, '"' + DadosDir() + '\*" /reset /T /C /Q');
end;

{ AAAAMMDD-HHMMSS }
function DataValida(const ts: string): Boolean;
var
  i: Integer;
begin
  Result := Length(ts) = 15;
  if not Result then exit;
  for i := 1 to 15 do
    if not (((ts[i] >= '0') and (ts[i] <= '9')) or ((i = 9) and (ts[i] = '-'))) then begin Result := False; exit; end;
end;

{ AAAAMMDD-HHMMSS -> DD/MM/AAAA HH:MM }
function DataHora(const ts: string): string;
begin
  Result := Copy(ts, 7, 2) + '/' + Copy(ts, 5, 2) + '/' + Copy(ts, 1, 4) + ' ' + Copy(ts, 10, 2) + ':' + Copy(ts, 12, 2);
end;

{ só letras, dígitos, ponto, hífen e sublinhado (o mesmo que a ferramenta aceita) }
function NomeValido(const n: string): Boolean;
var
  i: Integer;
  c: Char;
begin
  Result := (Length(n) >= 1) and (Length(n) <= 100);
  if not Result then exit;
  for i := 1 to Length(n) do
  begin
    c := n[i];
    if not (((c >= '0') and (c <= '9')) or ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
            (c = '.') or (c = '-') or (c = '_')) then begin Result := False; exit; end;
  end;
end;

function JaListado(const nome: string): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 0 to GetArrayLength(Nomes) - 1 do
    if CompareText(Nomes[i], nome) = 0 then Result := True;
end;

{ acrescenta mantendo a lista do mais novo para o mais antigo }
procedure Acrescentar(const tipo, nome, ts, rotulo: string);
var
  i, n: Integer;
begin
  n := GetArrayLength(Nomes);
  SetArrayLength(Nomes, n + 1); SetArrayLength(Tipos, n + 1); SetArrayLength(Rotulos, n + 1); SetArrayLength(Chaves, n + 1);
  i := n;
  while (i > 0) and (CompareStr(Chaves[i - 1], ts) < 0) do
  begin
    Nomes[i] := Nomes[i - 1]; Tipos[i] := Tipos[i - 1]; Rotulos[i] := Rotulos[i - 1]; Chaves[i] := Chaves[i - 1];
    i := i - 1;
  end;
  Nomes[i] := nome; Tipos[i] := tipo; Rotulos[i] := rotulo; Chaves[i] := ts;
end;

procedure ProcurarDesinstalacao(const base, tipo, sufixo: string);
var
  rec: TFindRec;
  ts: string;
begin
  if FindFirst(base + '\backup-desinstalacao-*', rec) then
  try
    repeat
      ts := Copy(rec.Name, 22, 15);
      if ((rec.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0) and (Length(rec.Name) = 36) and DataValida(ts) and
         FileExists(base + '\' + rec.Name + '\proxy\.env') and not JaListado(rec.Name) then
        Acrescentar(tipo, rec.Name, ts, 'Desinstalação de ' + DataHora(ts) + sufixo);
    until not FindNext(rec);
  finally
    FindClose(rec);
  end;
end;

function Motivo(const m: string): string;
begin
  if m = 'manual' then Result := 'guardado a pedido'
  else if m = 'antes-de-restaurar' then Result := 'estado de antes de uma restauração'
  else if m = 'desinstalacao' then Result := 'vindo de uma desinstalação'
  else if m = 'migracao' then Result := 'feito para o pacote de migração'
  else if Pos('importado', m) = 1 then Result := 'importado de outro servidor'
  else if m = '' then Result := 'sem motivo'
  else begin Result := m; StringChangeEx(Result, '-', ' ', True); end;
end;

procedure ProcurarSentinela();
var
  rec: TFindRec;
  base, ts: string;
begin
  base := DadosDir() + '\sentinela';
  if FindFirst(base + '\*', rec) then
  try
    repeat
      ts := Copy(rec.Name, 1, 15);
      if ((rec.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0) and NomeValido(rec.Name) and DataValida(ts) and
         FileExists(base + '\' + rec.Name + '\sentinela.env') and FileExists(base + '\' + rec.Name + '\info.txt') then
        Acrescentar('sentinela', rec.Name, ts, 'Backup do Sentinela de ' + DataHora(ts) + ' (' + Motivo(Copy(rec.Name, 17, 100)) + ')');
    until not FindNext(rec);
  finally
    FindClose(rec);
  end;
end;

function InitializeSetup(): Boolean;
var
  pedido: string;
  i: Integer;
begin
  Result := False;
  Escolha := -1;
  Pasta := ExpandConstant('{param:PASTA|}');
  if Pasta = '' then RegQueryStringValue(HKLM, '{#ChaveReg}', 'InstallDir', Pasta);
  Pasta := RemoveBackslash(Pasta);
  if (Pasta = '') or not FileExists(Pasta + '\acesso-restrito.ps1') or not FileExists(Pasta + '\proxy\.env') then
  begin
    SuppressibleMsgBox('O Sentinela Lite não está instalado neste computador.' + #13#10#13#10 +
      'Para voltar a um backup:' + #13#10 +
      '  1) instale o Sentinela Lite (a instalação começa do zero);' + #13#10 +
      '  2) rode este restaurador (menu Iniciar > Sentinela Lite > Restaurar backup).', mbError, MB_OK, IDOK);
    exit;
  end;
  ProtegerDados();
  ProcurarDesinstalacao(DadosDir(), 'desinstalacao', '');
  ProcurarSentinela();
  { cópia da área de trabalho: só o que não está no ProgramData (que alguém pode ter apagado) }
  ProcurarDesinstalacao(CopiaDesktop(), 'desktop', ' (cópia da área de trabalho)');
  if GetArrayLength(Nomes) = 0 then
  begin
    SuppressibleMsgBox('Nenhum backup encontrado.' + #13#10#13#10 +
      'Procurei em ' + DadosDir() + ' (desinstalações e backups do Sentinela) e em ' + CopiaDesktop() + '.', mbInformation, MB_OK, IDOK);
    exit;
  end;
  { em lote: /BACKUP=<nome> ou /BACKUP=ultimo (a desinstalação mais recente no ProgramData) }
  pedido := ExpandConstant('{param:BACKUP|}');
  if pedido <> '' then
  begin
    for i := GetArrayLength(Nomes) - 1 downto 0 do
      if ((CompareText(pedido, 'ultimo') = 0) and (Tipos[i] = 'desinstalacao')) or (CompareText(pedido, Nomes[i]) = 0) then Escolha := i;
    if Escolha < 0 then
    begin
      SuppressibleMsgBox('Backup não encontrado: ' + pedido, mbError, MB_OK, IDOK);
      exit;
    end;
  end
  else if WizardSilent() then
  begin
    SuppressibleMsgBox('Em lote, informe o backup: /BACKUP=<nome> ou /BACKUP=ultimo', mbError, MB_OK, IDOK);
    exit;
  end;
  Result := True;
end;

procedure InitializeWizard();
var
  i: Integer;
begin
  PagBackup := CreateInputOptionPage(wpWelcome, 'Qual backup restaurar?',
    'Do mais recente para o mais antigo. Instalação atual: ' + Pasta,
    '"Desinstalação" é a configuração que estava em uso quando o Sentinela foi desinstalado. ' +
    '"Backup do Sentinela" são os guardados pelo painel (tela Backups) ou automaticamente.',
    True, True);
  for i := 0 to GetArrayLength(Nomes) - 1 do PagBackup.Add(Rotulos[i]);
  if Escolha >= 0 then PagBackup.SelectedValueIndex := Escolha else PagBackup.SelectedValueIndex := 0;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID <> PagBackup.ID then exit;
  Escolha := PagBackup.SelectedValueIndex;
  if Escolha < 0 then begin MsgBox('Escolha um backup.', mbError, MB_OK); Result := False; exit; end;
  if Tipos[Escolha] = 'desktop' then
    Result := MsgBox('Este backup é a cópia da ÁREA DE TRABALHO:' + #13#10 + CopiaDesktop() + '\' + Nomes[Escolha] + #13#10#13#10 +
      'ATENÇÃO: a área de trabalho pode ser alterada por qualquer programa aberto por você. ' +
      'Só restaure se esta cópia foi feita por você e ninguém mexeu nela.' + #13#10#13#10 +
      'Ela não tem as chaves dos certificados, os tokens dos agentes nem as contas do painel: ' +
      'o certificado é emitido de novo, cada agente precisa de token novo e o painel pede um administrador novo.' + #13#10#13#10 +
      'Restaurar mesmo assim?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
end;

function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo,
  MemoGroupInfo, MemoTasksInfo: String): String;
begin
  Result := 'Backup escolhido:' + NewLine + Space + Rotulos[Escolha] + NewLine + NewLine +
    'O que vai acontecer:' + NewLine +
    Space + '1. o estado atual é guardado (backup do Sentinela "antes de restaurar");' + NewLine +
    Space + '2. a configuração do backup volta para ' + Pasta + ';' + NewLine +
    Space + '3. a configuração é reaplicada (o nginx e o painel reiniciam);' + NewLine +
    Space + '4. se ela não subir, o Sentinela volta sozinho ao estado atual.' + NewLine + NewLine +
    'O e-SUS e o SAIS não são alterados por aqui (os backups deles ficam na tela Backups do painel).';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  rt, args, estado, msg, l: string;
  linhas: TArrayOfString;
  i, rc: Integer;
begin
  if CurStep <> ssInstall then exit;
  Falhou := True;
  if Tipos[Escolha] = 'desktop' then
  begin
    WizardForm.StatusLabel.Caption := 'Trazendo a cópia da área de trabalho para o ProgramData...';
    Exec(ExpandConstant('{sys}\robocopy.exe'), '"' + CopiaDesktop() + '\' + Nomes[Escolha] + '" "' + DadosDir() + '\' + Nomes[Escolha] +
      '" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP', '', SW_HIDE, ewWaitUntilTerminated, rc);
    ProtegerDados();
  end;
  rt := DadosDir() + '\sentinela\restauracao.txt';
  DeleteFile(rt);
  if Tipos[Escolha] = 'sentinela' then args := 'backups _restaurar sentinela ' + Nomes[Escolha]
  else args := 'backups restaurar desinstalacao ' + Nomes[Escolha];
  WizardForm.StatusLabel.Caption := 'Restaurando e reaplicando a configuração (leva alguns minutos)...';
  rc := RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -File "' + Pasta + '\acesso-restrito.ps1" ' + args);
  estado := ''; msg := '';
  if LoadStringsFromFile(rt, linhas) then
    for i := 0 to GetArrayLength(linhas) - 1 do
    begin
      l := linhas[i];
      if Pos('estado=', l) > 0 then estado := Trim(Copy(l, Pos('estado=', l) + 7, 50));
      if Pos('mensagem=', l) = 1 then msg := Trim(Copy(l, 10, 1000));
    end;
  Falhou := estado <> 'ok';
  Log('restaurador: ' + args + ' -> rc=' + IntToStr(rc) + ' estado=' + estado + ' ' + msg);
  if Falhou then
  begin
    if msg = '' then msg := 'código ' + IntToStr(rc) + '; veja ' + Pasta + '\logs\instalacao.log';
    Resultado := 'A restauração NÃO foi concluída: ' + msg + #13#10#13#10 + 'O Sentinela continua como estava.';
  end
  else
    Resultado := 'Configuração restaurada: ' + Rotulos[Escolha] + '.' + #13#10#13#10 + msg + #13#10#13#10 +
      'O painel volta com a configuração e as contas desse backup (se ele tinha contas; senão, ele pede um administrador novo: ' +
      'menu Iniciar > Sentinela Lite > Painel: nova chave de instalação).';
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and (Resultado <> '') then
  begin
    WizardForm.FinishedLabel.Caption := Resultado;
    if Falhou then WizardForm.FinishedHeadingLabel.Caption := 'Restauração não concluída'
    else WizardForm.FinishedHeadingLabel.Caption := 'Restauração concluída';
  end;
end;

function GetCustomSetupExitCode(): Integer;
begin
  if Falhou then Result := 1 else Result := 0;
end;
