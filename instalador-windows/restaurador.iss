; ============================================================================
;  nginx-acesso-restrito-ip - Restaurador de backup (projeto Inno Setup INDEPENDENTE)
;
;  Um assistente como o instalador, mas que NAO instala. Duas linhas de restauracao:
;
;  1) Voltar ao estado original: tudo como estava antes do Sentinela. Funciona com ou
;     sem a proxy instalada. Se ela estiver instalada, o desinstalador roda antes
;     (guarda a configuracao num backup). O e-SUS e o SAIS voltam ao "original" (se
;     ainda estiverem ajustados) e o Firewall do Windows volta a politica de antes da
;     primeira instalacao (a politica atual fica guardada, para desfazer).
;  2) Restaurar um backup do Sentinela: a configuracao da proxy (IPs, sistemas, painel
;     com as contas, zonas, bloqueios, paginas proprias, certificados). So com a proxy
;     instalada; sem ela, avisa para instalar primeiro. Lista as desinstalacoes
;     (ProgramData, a segunda copia em C:\sentinela-lite-backup e, de versoes antigas,
;     a area de trabalho) e os backups do Sentinela. Guarda o estado atual antes,
;     restaura, reaplica e volta sozinho se a configuracao nao subir.
;
;  Fica em {app} (menu Restaurar backup), em C:\sentinela-lite-backup\restaurar-backup.exe
;  (sobrevive a desinstalacao) e avulso na release.
;  Em lote: /VERYSILENT /ORIGINAL=1   ou   /VERYSILENT /BACKUP=ultimo|<nome>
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

[Files]
; para voltar o e-SUS e o SAIS ao original mesmo sem a proxy instalada (a pasta dela já não existe)
Source: "..\scripts\esus-preparar.ps1"; Flags: dontcopy
Source: "..\scripts\sais-preparar.ps1"; Flags: dontcopy

[Messages]
SetupWindowTitle=Sentinela Lite - Restaurar backup
WelcomeLabel1=Restaurar backup do Sentinela Lite
WelcomeLabel2=Este assistente NÃO instala nada. Ele oferece duas restaurações:%n%n1) Voltar ao estado original: tudo como estava antes do Sentinela (e-SUS, SAIS e Firewall do Windows). Funciona com ou sem a proxy instalada; se ela estiver instalada, é removida antes.%n%n2) Restaurar um backup do Sentinela: a configuração da proxy (IPs, sistemas, painel, zonas, bloqueios). Só com a proxy instalada.%n%nAntes de mudar qualquer coisa, o estado atual é guardado, para dar para desfazer.
WizardReady=Pronto para restaurar
ReadyLabel1=O assistente está pronto para restaurar.
ReadyLabel2a=Clique em Restaurar para continuar.
ReadyLabel2b=Clique em Restaurar para continuar.
ButtonInstall=&Restaurar
WizardInstalling=Restaurando
InstallingLabel=Aguarde: pode levar alguns minutos.
FinishedHeadingLabel=Restauração
FinishedLabelNoIcons=Restauração concluída.
FinishedLabel=Restauração concluída.

[Code]
var
  Pasta, Resultado: string;
  Instalado, Falhou: Boolean;
  Linha, Escolha: Integer;   { Linha: 0 = estado original, 1 = backup do Sentinela }
  Nomes, Tipos, Rotulos, Chaves: TArrayOfString;   { Tipos: desinstalacao | copia | desktop | sentinela }
  PagLinha, PagBackup: TInputOptionWizardPage;

function RunHidden(const exe, params: string): Integer;
begin
  if not Exec(exe, params, '', SW_HIDE, ewWaitUntilTerminated, Result) then Result := -1;
end;

function Ps(const params: string): Integer;
begin
  Result := RunHidden(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), '-NoProfile -ExecutionPolicy Bypass ' + params);
end;

function DadosDir(): string;
begin
  Result := ExpandConstant('{commonappdata}\nginx-acesso-restrito-ip');
end;

function CopiaC(): string;
begin
  Result := ExpandConstant('{sd}\sentinela-lite-backup');
end;

function CopiaDesktop(): string;   { até a 1.2.0 }
begin
  Result := ExpandConstant('{userdesktop}\Backup nginx-acesso-restrito\maquina-e-esus');
end;

function DirDaCopia(const tipo: string): string;
begin
  if tipo = 'copia' then Result := CopiaC() else Result := CopiaDesktop();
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

{ C:\sentinela-lite-backup só vale se for dos Administradores e não for um atalho (na raiz do
  disco qualquer usuário cria pastas: uma "cópia" plantada não pode ser restaurada como administrador) }
function CopiaCConfiavel(): Boolean;
begin
  Result := DirExists(CopiaC()) and (Ps('-NonInteractive -Command "$i=Get-Item -LiteralPath ''' + CopiaC() + ''' -Force; ' +
    'if(($i.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ((Get-Acl -LiteralPath ''' + CopiaC() + ''').GetOwner([Security.Principal.SecurityIdentifier]).Value -notin ''S-1-5-32-544'',''S-1-5-18'')){ exit 1 }; exit 0"') = 0);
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

function AvisoNaoInstalado(): string;
begin
  Result := 'O Sentinela Lite não está instalado neste computador.' + #13#10#13#10 +
    'Restaurar um backup do Sentinela só funciona com a proxy instalada. Instale primeiro ' +
    '(a instalação começa do zero) e depois rode o restaurador de novo ' +
    '(menu Iniciar > Sentinela Lite > Restaurar backup).' + #13#10#13#10 +
    'Para deixar tudo como estava antes do Sentinela, use "Voltar ao estado original", que funciona sem a proxy.';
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
  Instalado := (Pasta <> '') and FileExists(Pasta + '\acesso-restrito.ps1') and FileExists(Pasta + '\proxy\.env');
  ProtegerDados();
  ProcurarDesinstalacao(DadosDir(), 'desinstalacao', '');
  ProcurarSentinela();
  { segunda cópia: só o que não está no ProgramData (que alguém pode ter apagado) }
  if CopiaCConfiavel() then ProcurarDesinstalacao(CopiaC(), 'copia', ' (segunda cópia, ' + CopiaC() + ')');
  ProcurarDesinstalacao(CopiaDesktop(), 'desktop', ' (cópia da área de trabalho)');
  if Instalado then Linha := 1 else Linha := 0;
  { em lote: /ORIGINAL=1, ou /BACKUP=<nome> | /BACKUP=ultimo (a desinstalação mais recente) }
  if ExpandConstant('{param:ORIGINAL|0}') = '1' then
    Linha := 0
  else
  begin
    pedido := ExpandConstant('{param:BACKUP|}');
    if pedido <> '' then
    begin
      Linha := 1;
      if not Instalado then begin SuppressibleMsgBox(AvisoNaoInstalado(), mbError, MB_OK, IDOK); exit; end;
      for i := GetArrayLength(Nomes) - 1 downto 0 do
        if ((CompareText(pedido, 'ultimo') = 0) and (Tipos[i] = 'desinstalacao')) or (CompareText(pedido, Nomes[i]) = 0) then Escolha := i;
      if Escolha < 0 then begin SuppressibleMsgBox('Backup não encontrado: ' + pedido, mbError, MB_OK, IDOK); exit; end;
    end
    else if WizardSilent() then
    begin
      SuppressibleMsgBox('Em lote, informe: /ORIGINAL=1, ou /BACKUP=<nome> ou /BACKUP=ultimo', mbError, MB_OK, IDOK);
      exit;
    end;
  end;
  Result := True;
end;

procedure InitializeWizard();
var
  i: Integer;
  situacao: string;
begin
  if Instalado then situacao := 'O Sentinela Lite está instalado em ' + Pasta + '.'
  else situacao := 'O Sentinela Lite NÃO está instalado neste computador.';
  PagLinha := CreateInputOptionPage(wpWelcome, 'O que você quer restaurar?', situacao,
    'Escolha uma das duas restaurações:', True, False);
  PagLinha.Add('Voltar ao estado original: tudo como estava antes do Sentinela (e-SUS, SAIS e Firewall do Windows). ' +
    'Funciona com ou sem a proxy; se ela estiver instalada, é removida antes.');
  PagLinha.Add('Restaurar um backup do Sentinela: a configuração da proxy (IPs, sistemas, painel, zonas, bloqueios). ' +
    'Só com a proxy instalada.');
  PagLinha.SelectedValueIndex := Linha;

  PagBackup := CreateInputOptionPage(PagLinha.ID, 'Qual backup do Sentinela restaurar?',
    'Do mais recente para o mais antigo.',
    '"Desinstalação" é a configuração que estava em uso quando o Sentinela foi desinstalado. ' +
    '"Backup do Sentinela" são os guardados pelo painel (tela Backups) ou automaticamente.',
    True, True);
  for i := 0 to GetArrayLength(Nomes) - 1 do PagBackup.Add(Rotulos[i]);
  if Escolha >= 0 then PagBackup.SelectedValueIndex := Escolha
  else if GetArrayLength(Nomes) > 0 then PagBackup.SelectedValueIndex := 0;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := (PageID = PagBackup.ID) and (Linha <> 1);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  aviso: string;
begin
  Result := True;
  if CurPageID = PagLinha.ID then
  begin
    Linha := PagLinha.SelectedValueIndex;
    if Linha = 1 then
    begin
      if not Instalado then begin SuppressibleMsgBox(AvisoNaoInstalado(), mbError, MB_OK, IDOK); Result := False; exit; end;
      if GetArrayLength(Nomes) = 0 then
      begin
        MsgBox('Nenhum backup do Sentinela encontrado (procurei em ' + DadosDir() + ' e em ' + CopiaC() + ').', mbInformation, MB_OK);
        Result := False;
      end;
    end
    else
    begin
      aviso := 'Voltar ao estado original deixa tudo como estava ANTES do Sentinela:' + #13#10#13#10;
      if Instalado then aviso := aviso + '- a proxy é REMOVIDA (a configuração dela fica num backup, para restaurar depois, se quiser);' + #13#10;
      aviso := aviso + '- o e-SUS e o SAIS voltam ao original, se ainda estiverem ajustados;' + #13#10 +
        '- o Firewall do Windows volta à política de antes da primeira instalação: regras criadas depois disso, ' +
        'por qualquer programa, deixam de existir (a política atual fica guardada, para desfazer).' + #13#10#13#10 +
        'Sem a proxy, a rota /reset do e-SUS volta a ficar exposta.' + #13#10#13#10 + 'Continuar?';
      if not WizardSilent() then Result := MsgBox(aviso, mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
    end;
  end
  else if CurPageID = PagBackup.ID then
  begin
    Escolha := PagBackup.SelectedValueIndex;
    if Escolha < 0 then begin MsgBox('Escolha um backup.', mbError, MB_OK); Result := False; exit; end;
    if (Tipos[Escolha] = 'desktop') and not WizardSilent() then
      Result := MsgBox('Este backup é a cópia da ÁREA DE TRABALHO (versão 1.2.0 ou anterior):' + #13#10 +
        CopiaDesktop() + '\' + Nomes[Escolha] + #13#10#13#10 +
        'ATENÇÃO: a área de trabalho pode ser alterada por qualquer programa aberto por você. ' +
        'Só restaure se esta cópia foi feita por você e ninguém mexeu nela.' + #13#10#13#10 +
        'Ela não tem as chaves dos certificados, os tokens dos agentes nem as contas do painel: ' +
        'o certificado é emitido de novo, cada agente precisa de token novo e o painel pede um administrador novo.' + #13#10#13#10 +
        'Restaurar mesmo assim?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
  end;
end;

function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo,
  MemoGroupInfo, MemoTasksInfo: String): String;
begin
  if Linha = 0 then
  begin
    Result := 'Voltar ao estado original (como antes do Sentinela):' + NewLine;
    if Instalado then Result := Result + Space + '- remover a proxy (o desinstalador guarda a configuração num backup);' + NewLine;
    Result := Result +
      Space + '- e-SUS e SAIS de volta ao original, se ainda estiverem ajustados;' + NewLine +
      Space + '- Firewall do Windows de volta à política de antes da primeira instalação' + NewLine +
      Space + '  (a atual fica em ' + DadosDir() + '\estado-original).' + NewLine + NewLine +
      'Os backups não são apagados.';
  end
  else
    Result := 'Restaurar o backup do Sentinela:' + NewLine + Space + Rotulos[Escolha] + NewLine + NewLine +
      'O que vai acontecer:' + NewLine +
      Space + '1. o estado atual é guardado (backup do Sentinela "antes de restaurar");' + NewLine +
      Space + '2. a configuração do backup volta para ' + Pasta + ';' + NewLine +
      Space + '3. a configuração é reaplicada (o nginx e o painel reiniciam);' + NewLine +
      Space + '4. se ela não subir, o Sentinela volta sozinho ao estado atual.' + NewLine + NewLine +
      'O e-SUS e o SAIS não são alterados por aqui (os backups deles ficam na tela Backups do painel).';
end;

{ Linha 1: um backup do Sentinela, pela ferramenta da proxy instalada }
procedure RestaurarSentinela();
var
  rt, args, estado, msg, l: string;
  linhas: TArrayOfString;
  i, rc: Integer;
begin
  if (Tipos[Escolha] = 'copia') or (Tipos[Escolha] = 'desktop') then
  begin
    WizardForm.StatusLabel.Caption := 'Trazendo a cópia para o ProgramData...';
    Exec(ExpandConstant('{sys}\robocopy.exe'), '"' + DirDaCopia(Tipos[Escolha]) + '\' + Nomes[Escolha] + '" "' + DadosDir() + '\' + Nomes[Escolha] +
      '" /E /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /NP', '', SW_HIDE, ewWaitUntilTerminated, rc);
    ProtegerDados();
  end;
  rt := DadosDir() + '\sentinela\restauracao.txt';
  DeleteFile(rt);
  if Tipos[Escolha] = 'sentinela' then args := 'backups _restaurar sentinela ' + Nomes[Escolha]
  else args := 'backups restaurar desinstalacao ' + Nomes[Escolha];
  WizardForm.StatusLabel.Caption := 'Restaurando e reaplicando a configuração (leva alguns minutos)...';
  rc := Ps('-File "' + Pasta + '\acesso-restrito.ps1" ' + args);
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

{ Linha 0: tudo como antes do Sentinela }
procedure VoltarOriginal();
var
  rc: Integer;
  feito, erros, wfw, ts: string;
begin
  feito := ''; erros := '';
  ts := GetDateTimeString('yyyymmdd-hhnnss', #0, #0);
  { 1) a proxy (o desinstalador guarda a configuração num backup e já devolve o e-SUS e o SAIS) }
  if Instalado then
  begin
    WizardForm.StatusLabel.Caption := 'Removendo a proxy (o desinstalador guarda a configuração num backup)...';
    if FileExists(Pasta + '\nginx-acesso-restrito-desinstalar.exe') then
      RunHidden(Pasta + '\nginx-acesso-restrito-desinstalar.exe', '/VERYSILENT /SUPPRESSMSGBOXES');
    if RegKeyExists(HKLM, '{#ChaveReg}') then erros := erros + '- a proxy não pôde ser removida (rode o Desinstalar).' + #13#10
    else feito := feito + '- proxy removida; a configuração dela ficou num backup "desinstalação".' + #13#10;
  end;
  { 2) e-SUS e SAIS ainda ajustados (ex.: desinstalado com /MANTER_ESUS=1): de volta ao original }
  if FileExists(DadosDir() + '\esus\estado.env') then
  begin
    WizardForm.StatusLabel.Caption := 'Devolvendo o e-SUS ao estado original (pode levar alguns minutos)...';
    ExtractTemporaryFile('esus-preparar.ps1');
    if Ps('-File "' + ExpandConstant('{tmp}\esus-preparar.ps1') + '" reverter original') = 0 then feito := feito + '- e-SUS de volta ao original.' + #13#10
    else erros := erros + '- o e-SUS não voltou ao original (veja ' + DadosDir() + '\esus).' + #13#10;
  end;
  if FileExists(DadosDir() + '\sais\estado.env') then
  begin
    WizardForm.StatusLabel.Caption := 'Devolvendo o SAIS ao estado original...';
    ExtractTemporaryFile('sais-preparar.ps1');
    if Ps('-File "' + ExpandConstant('{tmp}\sais-preparar.ps1') + '" reverter original') = 0 then feito := feito + '- SAIS de volta ao original.' + #13#10
    else erros := erros + '- o SAIS não voltou ao original (veja ' + DadosDir() + '\sais).' + #13#10;
  end;
  { 3) Firewall do Windows: a política de antes da primeira instalação (a atual fica guardada) }
  wfw := DadosDir() + '\estado-original\firewall.wfw';
  if FileExists(wfw) then
  begin
    WizardForm.StatusLabel.Caption := 'Devolvendo o Firewall do Windows à política original...';
    RunHidden(ExpandConstant('{sys}\netsh.exe'), 'advfirewall export "' + DadosDir() + '\estado-original\firewall-antes-de-voltar-' + ts + '.wfw"');
    if RunHidden(ExpandConstant('{sys}\netsh.exe'), 'advfirewall import "' + wfw + '"') = 0 then
      feito := feito + '- Firewall do Windows de volta à política original (a de antes ficou em estado-original\firewall-antes-de-voltar-' + ts + '.wfw).' + #13#10
    else erros := erros + '- o Firewall do Windows não pôde ser importado (' + wfw + ').' + #13#10;
  end
  else feito := feito + '- Firewall: não há registro da política original (a proxy nunca foi instalada aqui?).' + #13#10;
  Falhou := erros <> '';
  if feito = '' then feito := '- nada a voltar: tudo já estava como antes do Sentinela.' + #13#10;
  Log('restaurador (original): ' + feito + erros);
  if Falhou then Resultado := 'A volta ao estado original NÃO foi completa:' + #13#10 + erros + #13#10 + 'Feito:' + #13#10 + feito
  else Resultado := 'Tudo de volta ao estado original (como antes do Sentinela):' + #13#10 + feito + #13#10 +
    'Os backups continuam em ' + DadosDir() + ' e em ' + CopiaC() + '.';
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssInstall then exit;
  Falhou := True;
  if Linha = 0 then VoltarOriginal() else RestaurarSentinela();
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
