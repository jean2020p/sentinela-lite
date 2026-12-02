; ============================================================================
;  nginx-acesso-restrito-ip - Instalador do AGENTE DA UBS (Windows, Inno Setup 6)
;  Compilado por instalador-windows\compilar.ps1.
;
;  Vai na maquina da UBS. Informa a maquina principal (proxy) o IP publico da
;  unidade: na inicializacao e a cada minuto; se o IP mudar, avisa na hora.
;  O assistente pede o endereco da proxy, a unidade e o token (gerado na maquina
;  principal: acesso-restrito agente novo <UNIDADE>). Ao final, roda o diagnostico
;  (relogio, servidor, firewall de saida, antivirus, GPO) e mostra o resultado.
;  Na tela de conexao, o botao "Testar conexao" confere endereco, porta, certificado,
;  relogio e token ANTES de instalar (rota /__ar/teste: nao altera nada no servidor).
;  Na atualizacao, os campos vem preenchidos (o token em branco mantem o atual).
;  Instalacao em lote:
;    setup.exe /VERYSILENT /SERVIDOR=https://esus.seumunicipio.uf.gov.br /UNIDADE=UBS_CENTRO /TOKEN=<64 hex>
;    (o teste roda e vai para o log; /EXIGIRCONEXAO=1 aborta sem instalar se o teste falhar)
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
Name: "{group}\Testar conexão com o servidor"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\agente-ubs.ps1"" -Testar"; IconFilename: "{app}\agente.ico"; Comment: "Confere endereço, porta, certificado, relógio e token (não envia sinal)"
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
  BotaoTestar: TNewButton;
  Saida: TNewMemo;
  TokenAtual, ServidorAtual, UnidadeAtual, InseguroAtual: string;
  TesteOk: Boolean;
  TesteDe: string;   { dados (servidor|unidade|token) do último teste aprovado }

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

{ Configuração já instalada (atualização/reinstalação): preenche os campos; o token não
  aparece na tela, e o campo vazio mantém o token atual. }
procedure LerConfAtual();
var
  l: TArrayOfString;
  i, p: Integer;
  k, v: string;
begin
  TokenAtual := ''; ServidorAtual := ''; UnidadeAtual := ''; InseguroAtual := '0';
  if not LoadStringsFromFile(ExpandConstant('{commonappdata}\nginx-acesso-restrito-agente\agente.conf'), l) then exit;
  for i := 0 to GetArrayLength(l) - 1 do
  begin
    p := Pos('=', l[i]);
    if p > 1 then
    begin
      k := Trim(Copy(l[i], 1, p - 1)); v := Trim(Copy(l[i], p + 1, 1000));
      if (Length(v) >= 2) and (v[1] = '"') and (v[Length(v)] = '"') then v := Copy(v, 2, Length(v) - 2);
      if k = 'SERVIDOR' then ServidorAtual := v
      else if k = 'UNIDADE' then UnidadeAtual := v
      else if k = 'TOKEN' then TokenAtual := v
      else if k = 'INSEGURO' then InseguroAtual := v;
    end;
  end;
end;

function TokenEscolhido(): string;
begin
  Result := Lowercase(Trim(Pag.Values[2]));
  if Result = '' then Result := TokenAtual;
end;

function Inseguro(): string;
begin
  Result := ExpandConstant('{param:INSEGURO|}');
  if Result = '' then Result := InseguroAtual;
  if Result <> '1' then Result := '0';
end;

function ValidarCampos(avisar: Boolean): Boolean;
var
  m: string;
begin
  m := '';
  if Pos('https://', Lowercase(Trim(Pag.Values[0]))) <> 1 then m := 'Informe o endereço completo, começando por https://'
  else if Length(Trim(Pag.Values[1])) < 2 then m := 'Informe o nome da unidade (ex.: UBS_CENTRO).'
  else if Length(TokenEscolhido()) <> 64 then m := 'O token tem 64 caracteres (gerado na máquina principal).';
  Result := m = '';
  if (not Result) and avisar then MsgBox(m, mbError, MB_OK);
end;

{ Botão "Testar": o mesmo teste do agente (agente-ubs.ps1 -Testar), com a configuração
  digitada, ANTES de instalar. Não altera nada no servidor (rota /__ar/teste). }
function RodarTeste(): Boolean;
var
  conf, saidaArq, dados: string;
  txt: AnsiString;
  rc: Integer;
begin
  Result := False;
  ExtractTemporaryFile('agente-ubs.ps1');
  conf := ExpandConstant('{tmp}\teste-agente.conf'); saidaArq := ExpandConstant('{tmp}\teste-agente.txt');
  DeleteFile(saidaArq);
  SaveStringToFile(conf, 'SERVIDOR=' + Trim(Pag.Values[0]) + #13#10 + 'UNIDADE=' + Uppercase(Trim(Pag.Values[1])) + #13#10 +
    'TOKEN=' + TokenEscolhido() + #13#10 + 'INSEGURO=' + Inseguro() + #13#10, False);
  if Saida <> nil then Saida.Text := 'Testando a conexão com ' + Trim(Pag.Values[0]) + '...';
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
       '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{tmp}\agente-ubs.ps1') +
       '" -Testar -ConfArquivo "' + conf + '" -Saida "' + saidaArq + '"', '', SW_HIDE, ewWaitUntilTerminated, rc) then rc := -1;
  DeleteFile(conf);   { o token não fica em arquivo temporário }
  if not LoadStringFromFile(saidaArq, txt) then
    txt := '[FALHA]  o PowerShell não executou o teste (código ' + IntToStr(rc) + ').' + #13#10 + 'Resultado: FALHOU';
  Log('Teste de conexão do agente:' + #13#10 + txt);
  if Saida <> nil then Saida.Text := txt;
  Result := rc = 0;
  dados := Trim(Pag.Values[0]) + '|' + Uppercase(Trim(Pag.Values[1])) + '|' + TokenEscolhido();
  TesteOk := Result;
  if Result then TesteDe := dados else TesteDe := '';
end;

procedure BotaoTestarClick(Sender: TObject);
begin
  if not ValidarCampos(True) then exit;
  BotaoTestar.Enabled := False;
  try
    RodarTeste();
  finally
    BotaoTestar.Enabled := True;
  end;
end;

procedure InitializeWizard();
begin
  LerConfAtual();
  Pag := CreateInputQueryPage(wpLicense, 'Conexão com o servidor', 'Máquina principal e identificação da unidade',
    'Informe o endereço do servidor (máquina principal), o nome da unidade e o token, e clique em Testar. O token é gerado ' +
    'na máquina principal (painel ou: acesso-restrito agente novo <UNIDADE>).');
  Pag.Add('Endereço do servidor (ex.: https://esus.seumunicipio.uf.gov.br):', False);
  Pag.Add('Unidade (ex.: UBS_CENTRO):', False);
  if TokenAtual <> '' then
    Pag.Add('Token (deixe em branco para manter o atual, terminado em ' + Copy(TokenAtual, 61, 4) + '):', True)
  else
    Pag.Add('Token (64 caracteres):', True);
  Pag.Values[0] := ExpandConstant('{param:SERVIDOR|}'); if Pag.Values[0] = '' then Pag.Values[0] := ServidorAtual;
  Pag.Values[1] := ExpandConstant('{param:UNIDADE|}'); if Pag.Values[1] = '' then Pag.Values[1] := UnidadeAtual;
  Pag.Values[2] := ExpandConstant('{param:TOKEN|}');

  BotaoTestar := TNewButton.Create(Pag);
  BotaoTestar.Parent := Pag.Surface;
  BotaoTestar.Caption := 'Testar conexão';
  BotaoTestar.Width := ScaleX(130); BotaoTestar.Height := ScaleY(25);
  BotaoTestar.Top := Pag.Edits[2].Top + Pag.Edits[2].Height + ScaleY(10);
  BotaoTestar.Left := Pag.Edits[2].Left;
  BotaoTestar.OnClick := @BotaoTestarClick;

  Saida := TNewMemo.Create(Pag);
  Saida.Parent := Pag.Surface;
  Saida.Top := BotaoTestar.Top + BotaoTestar.Height + ScaleY(6);
  Saida.Left := Pag.Edits[2].Left; Saida.Width := Pag.SurfaceWidth - Saida.Left;
  Saida.Height := Pag.SurfaceHeight - Saida.Top;
  Saida.ReadOnly := True; Saida.ScrollBars := ssVertical; Saida.WordWrap := True;
  Saida.Font.Name := 'Consolas';
  Saida.Text := 'Clique em "Testar conexão" para conferir endereço, porta, certificado, relógio e token antes de instalar.';
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = Pag.ID then
  begin
    if Silencioso() then exit;   { silencioso: validação e teste no PrepareToInstall }
    if not ValidarCampos(True) then begin Result := False; exit; end;
    { sem teste aprovado para estes dados: testa agora; se falhar, pergunta }
    if TesteDe <> Trim(Pag.Values[0]) + '|' + Uppercase(Trim(Pag.Values[1])) + '|' + TokenEscolhido() then
      if not RodarTeste() then
        Result := MsgBox('O teste de conexão FALHOU (veja o resultado na tela).' + #13#10#13#10 +
                         'Instalar mesmo assim? (ex.: computador preparado antes de ir para a UBS; o agente tenta a cada minuto)',
                         mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
  end;
end;

{ Instalação silenciosa: o teste roda e vai para o log; com /EXIGIRCONEXAO=1, teste
  reprovado aborta SEM instalar nada. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not Silencioso() then exit;
  if not ValidarCampos(False) then begin Result := 'Parâmetros /SERVIDOR, /UNIDADE e /TOKEN inválidos ou ausentes.'; exit; end;
  if (not RodarTeste()) and (ExpandConstant('{param:EXIGIRCONEXAO|0}') = '1') then
    Result := 'O teste de conexão falhou e /EXIGIRCONEXAO=1 foi informado: nada foi instalado. Detalhes no log da instalação.';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  p: string;
begin
  if CurStep <> ssPostInstall then exit;
  WizardForm.StatusLabel.Caption := 'Configurando o agente e rodando o diagnóstico...';
  p := '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\configurar-agente.ps1') + '" -Servidor "' +
       Trim(Pag.Values[0]) + '" -Unidade "' + Uppercase(Trim(Pag.Values[1])) + '" -Token "' + TokenEscolhido() + '"';
  if Inseguro() = '1' then p := p + ' -Inseguro';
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
