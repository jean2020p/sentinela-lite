; ============================================================================
;  nginx-acesso-restrito-ip - Instalador do AGENTE DA UBS (Windows, Inno Setup 6)
;  Compilado por instalador-windows\compilar.ps1.
;
;  Vai na maquina da UBS. Informa a maquina principal (proxy) o IP publico da
;  unidade: na inicializacao e a cada minuto; se o IP mudar, avisa na hora.
;  O assistente pede o endereco da proxy, a unidade e o token (gerado na maquina
;  principal: acesso-restrito agente novo <UNIDADE>). Ao final, roda o diagnostico
;  (relogio, servidor, firewall de saida, antivirus, GPO) e mostra o resultado.
;  Instalacao em lote:
;    setup.exe /VERYSILENT /SERVIDOR=https://esus.seumunicipio.uf.gov.br /UNIDADE=UBS_CENTRO /TOKEN=<64 hex>
;  Codigo livre (licenca EUPL 1.2).
; ============================================================================

#define Repositorio "https://github.com/jean2020p/sentinela-lite"
#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif
#ifndef OutDir
  #define OutDir "..\releases"
#endif
#define Origem "..\agente-ubs"

[Setup]
AppId={{9D0B6A21-4E37-4C8B-A1F5-2B7E6C0D93A4}
AppName=Sentinela Lite - Agente da UBS
AppVersion={#MyAppVersion}
AppVerName=Sentinela Lite - Agente da UBS {#MyAppVersion}
AppPublisher=Jean Informática (software livre, EUPL 1.2)
AppPublisherURL=https://jeaninformatica.com.br/
AppSupportURL={#Repositorio}
AppUpdatesURL={#Repositorio}
AppCopyright=© 2026 Jean Informática. Licenciada nos termos da EUPL
DefaultDirName={autopf}\nginx-acesso-restrito-agente
DisableDirPage=yes
DefaultGroupName=Sentinela Lite - Agente da UBS
DisableProgramGroupPage=yes
OutputDir={#OutDir}
OutputBaseFilename=sentinela-lite-agente_setup_v{#MyAppVersion}_Windows
SetupIconFile=icones\agente.ico
UninstallDisplayIcon={app}\agente.ico
; Tela de termos: resumo curto. O texto completo vai em {app}\LICENSE (atalho no menu).
LicenseFile=termos.txt
PrivilegesRequired=admin
; 64 bits: PowerShell e registro nativos (o MachineGuid so existe na visao de 64 bits)
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[InstallDelete]
; Grupo do menu Iniciar com o nome antigo do projeto (agora: Sentinela Lite - Agente da UBS).
Type: filesandordirs; Name: "{commonprograms}\Agente da UBS (nginx-acesso-restrito-ip)"

[Files]
Source: "{#Origem}\agente-ubs.ps1"; DestDir: "{app}"; Flags: ignoreversion
; verificação prévia: extraída para a pasta temporária e rodada ANTES de qualquer mudança
Source: "..\scripts\verificar-requisitos.ps1"; Flags: dontcopy
Source: "{#Origem}\configurar-agente.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Origem}\agente-agora.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "icones\agente.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{commondesktop}\Verificar conexão com o e-SUS"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\agente-agora.ps1"""; IconFilename: "{app}\agente.ico"; Comment: "Depois de queda de energia ou reinício: confere a conexão e avisa a troca de IP na hora"
Name: "{group}\Verificar conexão com o e-SUS"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\agente-agora.ps1"""; IconFilename: "{app}\agente.ico"
Name: "{group}\Diagnóstico do agente"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\agente-ubs.ps1"" -Diagnostico"; IconFilename: "{app}\agente.ico"
Name: "{group}\Log do agente"; Filename: "{win}\notepad.exe"; Parameters: """{commonappdata}\nginx-acesso-restrito-agente\agente.log"""
Name: "{group}\Licença (EUPL)"; Filename: "{win}\notepad.exe"; Parameters: """{app}\LICENSE"""
Name: "{group}\Desinstalar o agente"; Filename: "{uninstallexe}"

[UninstallRun]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\configurar-agente.ps1"" -Remover"; Flags: runhidden; RunOnceId: "RemoverAgente"

[Code]
var
  Pag: TInputQueryWizardPage;
  Resultado: Integer;
  VersaoPrevAg: string;
  DowngradeAg: Boolean;

{ "1.10.2" -> número comparável (cada parte até 999) }
function VersaoNum(const s: string): Integer;
var
  t: string;
  i, p, parte: Integer;
begin
  Result := 0; t := Trim(s) + '.';
  for i := 1 to 3 do
  begin
    p := Pos('.', t);
    if p = 0 then parte := 0 else begin parte := StrToIntDef(Copy(t, 1, p - 1), 0); Delete(t, 1, p); end;
    Result := Result * 1000 + parte;
  end;
end;

function Silencioso(): Boolean;
begin
  Result := WizardSilent() or (Pos('/VERYSILENT', Uppercase(GetCmdTail())) > 0) or (Pos('/SILENT', Uppercase(GetCmdTail())) > 0);
end;

{ Versão já instalada (a do desinstalador registrado). Downgrade só de propósito:
  /PERMITIRDOWNGRADE=1 (ex.: a versão nova teve um problema crítico), e na tela confirma. }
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

{ Verificação prévia (modo agente): roda ANTES de qualquer mudança; com impedimento,
  nada é instalado. Relatório em %TEMP%\sentinela-lite-requisitos.txt. }
function VerificarRequisitos(): Boolean;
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
       '" -Agente -Saida "' + rel + '"', '', SW_HIDE, ewWaitUntilTerminated, rc) then rc := -1;
  if not LoadStringFromFile(rel, txt) then
  begin
    txt := '[FALTA]   o PowerShell nao executou a verificacao (codigo ' + IntToStr(rc) + '): politica de grupo que bloqueia scripts, ' +
           'AppLocker/WDAC, antivirus ou PowerShell danificado. O agente tambem nao rodaria.' + #13#10 +
           'NADA foi alterado nesta maquina.' + #13#10;
    rc := 1;
  end;
  SaveStringToFile(copia, txt, False);
  Log(txt);
  if rc <> 0 then
  begin
    Result := False;
    if not Silencioso() then
      MsgBox('A verificação prévia encontrou impedimento(s). O agente NÃO foi instalado e nada foi alterado.' + #13#10#13#10 +
             LinhasCom(txt, '[FALTA]') + #13#10 + 'Relatório completo: ' + copia, mbError, MB_OK);
  end
  else if (LinhasCom(txt, '[AVISO]') <> '') and not Silencioso() then
    Result := MsgBox('A verificação prévia passou, com aviso(s):' + #13#10#13#10 + LinhasCom(txt, '[AVISO]') + #13#10 +
                     'Deseja continuar a instalação?', mbConfirmation, MB_YESNO) = IDYES;
end;

function InitializeSetup(): Boolean;
begin
  { 1º: verificação prévia, antes de QUALQUER mudança }
  if not VerificarRequisitos() then begin Result := False; exit; end;
  Result := True; DowngradeAg := False; VersaoPrevAg := '';
  RegQueryStringValue(HKLM, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{9D0B6A21-4E37-4C8B-A1F5-2B7E6C0D93A4}_is1',
    'DisplayVersion', VersaoPrevAg);
  if (VersaoPrevAg <> '') and (VersaoNum('{#MyAppVersion}') < VersaoNum(VersaoPrevAg)) then
  begin
    if ExpandConstant('{param:PERMITIRDOWNGRADE|0}') = '1' then
    begin
      DowngradeAg := True;
      if not Silencioso() then
        Result := MsgBox('O agente instalado é da versão ' + VersaoPrevAg + ', MAIS NOVA que esta ({#MyAppVersion}).' + #13#10#13#10 +
                         'Deseja VOLTAR o agente para a versão {#MyAppVersion}?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
    end
    else
    begin
      if not Silencioso() then
        MsgBox('O agente instalado é da versão ' + VersaoPrevAg + ', MAIS NOVA que esta ({#MyAppVersion}).' + #13#10 +
               'Use o instalador mais novo. Para voltar para esta versão mesmo assim (problema crítico na mais nova), ' +
               'execute este instalador com /PERMITIRDOWNGRADE=1.', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

procedure InitializeWizard();
begin
  Pag := CreateInputQueryPage(wpLicense, 'Dados do agente', 'Máquina principal e identificação da unidade',
    'Informe o endereço da proxy (máquina principal), o nome da unidade e o token. O token é gerado na ' +
    'máquina principal com: acesso-restrito agente novo <UNIDADE> (ou acesso-restrito.bat agente novo no Windows).');
  Pag.Add('Endereço da proxy (ex.: https://esus.seumunicipio.uf.gov.br):', False);
  Pag.Add('Unidade (ex.: UBS_CENTRO):', False);
  Pag.Add('Token (64 caracteres):', True);
  Pag.Values[0] := ExpandConstant('{param:SERVIDOR|}');
  Pag.Values[1] := ExpandConstant('{param:UNIDADE|}');
  Pag.Values[2] := ExpandConstant('{param:TOKEN|}');
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = Pag.ID then
  begin
    if Pos('https://', Lowercase(Trim(Pag.Values[0]))) <> 1 then
    begin MsgBox('Informe o endereço completo, começando por https://', mbError, MB_OK); Result := False; end
    else if Length(Trim(Pag.Values[1])) < 2 then
    begin MsgBox('Informe o nome da unidade (ex.: UBS_CENTRO).', mbError, MB_OK); Result := False; end
    else if Length(Trim(Pag.Values[2])) <> 64 then
    begin MsgBox('O token tem 64 caracteres (gerado na máquina principal).', mbError, MB_OK); Result := False; end;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  p: string;
begin
  if CurStep <> ssPostInstall then exit;
  WizardForm.StatusLabel.Caption := 'Configurando o agente e rodando o diagnóstico...';
  p := '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\configurar-agente.ps1') + '" -Servidor "' +
       Trim(Pag.Values[0]) + '" -Unidade "' + Trim(Pag.Values[1]) + '" -Token "' + Lowercase(Trim(Pag.Values[2])) + '"';
  if ExpandConstant('{param:INSEGURO|0}') = '1' then p := p + ' -Inseguro';
  p := p + ' -Versao "{#MyAppVersion}"';
  if VersaoPrevAg <> '' then p := p + ' -VersaoAnterior "' + VersaoPrevAg + '"';
  if DowngradeAg then p := p + ' -Downgrade';
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), p, '', SW_HIDE, ewWaitUntilTerminated, Resultado) then Resultado := -1;
  if (Resultado <> 0) and not WizardSilent() then
    MsgBox('O agente foi instalado, mas o DIAGNÓSTICO encontrou problema(s).' + #13#10#13#10 +
           'Veja o resultado em:' + #13#10 + ExpandConstant('{commonappdata}\nginx-acesso-restrito-agente\diagnostico.txt') + #13#10#13#10 +
           'Causas comuns: token errado ou revogado, relógio fora de hora, firewall/antivírus bloqueando o PowerShell, ' +
           'ou a máquina principal fora do ar. Depois de corrigir: menu Iniciar > Agente da UBS > Diagnóstico do agente.', mbError, MB_OK);
end;
