<# : Envio da arte do Zeca no Windows (arquivo hibrido: .bat + PowerShell)
@echo off
setlocal
title Radar Neon - Subir a arte do Zeca
rem Copia para uma pasta local (funciona mesmo aberto de \\wsl.localhost ou de Downloads)
set "SRC=%~f0"
set "WORK=%TEMP%\radar-neon-arte"
if /i not "%~dp0"=="%WORK%\" (
  if not exist "%WORK%" mkdir "%WORK%"
  copy /y "%SRC%" "%WORK%\subir-arte-zeca.bat" >nul
  set "SRC=%WORK%\subir-arte-zeca.bat"
)
rem Roda como usuario comum: o WSL e o Docker Desktop sao por usuario.
powershell -NoProfile -STA -ExecutionPolicy Bypass -Command "$BatchPath='%SRC%'; $code=[IO.File]::ReadAllText($BatchPath,[Text.Encoding]::UTF8); Invoke-Expression $code"
echo.
pause
exit /b
#>

# =============================================================================
#  Radar Neon — subir a arte do artista (camadas do Zeca) sem abrir o painel
#  1. confere Ubuntu, projeto e Docker Desktop (liga o Docker se estiver fechado)
#  2. aplica os commits novos (o envio por aqui precisa da versão mais nova) e sobe o estúdio
#  3. você escolhe o .zip da arte e informa o artista e a prova de direitos (contrato)
#  4. envia com as MESMAS conferências do painel; a arte entra como RASCUNHO
#  5. gera um clipe de teste com a arte nova e põe na Área de Trabalho (opcional)
#  6. pergunta se a arte já passa a ser usada nos próximos vídeos e abre a tela Personagem
#  Pré-requisito: o instalar-radar-neon.bat já ter rodado uma vez (Fase 0).
#  Nada vai para o YouTube: a arte só fica guardada no estúdio do seu computador.
# =============================================================================

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$env:WSL_UTF8 = '1'

$Branch = 'personagem-arte-estilo'
$PreferredDistro = 'Ubuntu-24.04'
$ProjectRel = 'projetos/gta6-channel-studio'

$Work = Join-Path $env:LOCALAPPDATA 'radar-neon-arte'
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$LogFile = Join-Path $env:USERPROFILE 'radar-neon-arte.log'
try { Start-Transcript -Path $LogFile -Append | Out-Null } catch { }

$Desktop = [Environment]::GetFolderPath('Desktop')
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false
$DockerDesktopExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
$DockerCli = Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin\docker.exe'

$TotalSteps = 7
$script:StepNo = 0
$script:Distro = $null

# ----------------------------------------------------------------- utilitários
function Write-Step([string]$Title) {
  $script:StepNo++
  Write-Host ''
  Write-Host ('[{0}/{1}] {2}' -f $script:StepNo, $TotalSteps, $Title) -ForegroundColor Magenta
}
function Write-Ok([string]$Message) { Write-Host "  [OK] $Message" -ForegroundColor Green }
function Write-Info([string]$Message) { Write-Host "  $Message" -ForegroundColor Gray }
function Write-Attention([string]$Message) { Write-Host "  [!] $Message" -ForegroundColor Yellow }
function Stop-Run([string]$Message) {
  Write-Host ''
  Write-Host "  [X] $Message" -ForegroundColor Red
  Write-Host ''
  Write-Host '  Quando resolver, rode este arquivo de novo: ele confere tudo antes de mudar algo.'
  Write-Host "  Log (mande para o Claude se precisar de ajuda): $LogFile"
  try { Stop-Transcript | Out-Null } catch { }
  exit 1
}
function Read-YesNo([string]$Question, [bool]$Default) {
  if ($Default) { $suffix = '[S/n]' } else { $suffix = '[s/N]' }
  $answer = Read-Host "  $Question $suffix"
  if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
  return @('s', 'sim', 'y', 'yes') -contains $answer.Trim().ToLower()
}
function Remove-Nul([object[]]$Lines) {
  return @($Lines | ForEach-Object { ([string]$_ -replace "`0", '').Trim() } | Where-Object { $_ -ne '' })
}
function ConvertTo-WslPath([string]$WindowsPath) {
  $drive = $WindowsPath.Substring(0, 1).ToLower()
  $rest = $WindowsPath.Substring(2) -replace '\\', '/'
  return "/mnt/$drive$rest"
}
# Aspas no padrão da linha de comando do Windows (para caminhos com espaço).
function ConvertTo-CommandLineArg([string]$Value) {
  if ($Value -eq '') { return '""' }
  if ($Value -notmatch '[\s"]') { return $Value }
  $out = '"'
  $slashes = 0
  foreach ($ch in $Value.ToCharArray()) {
    if ($ch -eq '\') { $slashes++; continue }
    if ($ch -eq '"') { $out += ('\' * ($slashes * 2 + 1)) + '"'; $slashes = 0; continue }
    $out += ('\' * $slashes) + $ch
    $slashes = 0
  }
  return $out + ('\' * ($slashes * 2)) + '"'
}
# Valor seguro dentro de um script bash (aspas simples).
function ConvertTo-BashLiteral([string]$Value) { return "'" + $Value.Replace("'", "'\''") + "'" }
function Get-Distros { return Remove-Nul (& wsl.exe --list --quiet 2>$null) }
# Grava um script bash (LF, sem BOM), trocando @@NOME@@ pelos valores, e devolve o caminho no WSL.
function Save-LinuxScript([string]$Name, [string]$Content, [hashtable]$Values) {
  foreach ($key in $Values.Keys) { $Content = $Content.Replace("@@$key@@", (ConvertTo-BashLiteral ([string]$Values[$key]))) }
  $file = Join-Path $Work $Name
  [IO.File]::WriteAllText($file, ($Content -replace "`r`n", "`n"), $Utf8NoBom)
  return (ConvertTo-WslPath $file)
}
# Roda um script no Ubuntu usando o próprio terminal (permite perguntas e login do GitHub).
function Invoke-LinuxScript {
  param([string]$Name, [string]$Content, [hashtable]$Values = @{})
  $wslPath = Save-LinuxScript $Name $Content $Values
  $argList = @('-d', $script:Distro, '--exec', 'bash', $wslPath)
  $line = ($argList | ForEach-Object { ConvertTo-CommandLineArg $_ }) -join ' '
  $proc = Start-Process -FilePath 'wsl.exe' -ArgumentList $line -NoNewWindow -PassThru
  $null = $proc.Handle
  $proc.WaitForExit()
  return [int]$proc.ExitCode
}
# Roda um script no Ubuntu e devolve a saída (checagens sem interação).
function Get-LinuxScriptOutput([string]$Name, [string]$Content, [hashtable]$Values) {
  $wslPath = Save-LinuxScript $Name $Content $Values
  return Remove-Nul (& wsl.exe -d $script:Distro --exec bash $wslPath 2>$null)
}

# ----------------------------------------------------------------- Docker Desktop
function Get-DockerDesktopCandidates {
  $dirs = New-Object System.Collections.Generic.List[string]
  Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Path) { $dirs.Add((Split-Path -Parent $_.Path)) }
  }
  $uninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  foreach ($key in $uninstallKeys) {
    Get-ItemProperty -Path $key -ErrorAction SilentlyContinue |
      Where-Object { $_.DisplayName -like 'Docker Desktop*' } |
      ForEach-Object {
        foreach ($value in @($_.InstallLocation, $_.DisplayIcon, $_.UninstallString)) {
          if (-not $value) { continue }
          $path = ([string]$value -split ',')[0].Trim().Trim('"')
          if ($path -match '^(.+?\.exe)') { $path = Split-Path -Parent $Matches[1] }
          if ($path) { $dirs.Add($path) }
        }
      }
  }
  foreach ($base in @($env:ProgramFiles, $env:ProgramW6432, (Join-Path $env:LOCALAPPDATA 'Programs'), $env:LOCALAPPDATA)) {
    if ($base) {
      $dirs.Add((Join-Path $base 'Docker\Docker'))
      $dirs.Add((Join-Path $base 'Docker'))
      $dirs.Add((Join-Path $base 'DockerDesktop'))
    }
  }
  $cmd = Get-Command docker.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd -and $cmd.Source) { $dirs.Add((Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $cmd.Source)))) }
  return $dirs
}
function Find-DockerDesktop {
  foreach ($dir in (Get-DockerDesktopCandidates)) {
    $exe = Join-Path $dir 'Docker Desktop.exe'
    if (Test-Path -LiteralPath $exe) {
      $script:DockerDesktopExe = (Resolve-Path -LiteralPath $exe).Path
      $cli = Join-Path (Split-Path -Parent $script:DockerDesktopExe) 'resources\bin\docker.exe'
      if (-not (Test-Path -LiteralPath $cli)) {
        $onPath = Get-Command docker.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($onPath) { $cli = $onPath.Source }
      }
      $script:DockerCli = $cli
      return $true
    }
  }
  return $false
}
function Test-DockerEngine {
  if (-not (Test-Path $script:DockerCli)) { return $false }
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'SilentlyContinue'
  $null = & $script:DockerCli info --format '{{.ServerVersion}}' 2>$null
  $ok = ($LASTEXITCODE -eq 0)
  $ErrorActionPreference = $previous
  return $ok
}
function Start-DockerDesktop {
  # Pelo Explorer, o Docker Desktop abre como usuário comum.
  Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $script:DockerDesktopExe)
}
function Wait-DockerEngine([int]$Seconds) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  Write-Host '  ' -NoNewline
  while ((Get-Date) -lt $deadline) {
    if (Test-DockerEngine) { Write-Host ''; return $true }
    Write-Host '.' -NoNewline
    Start-Sleep -Seconds 5
  }
  Write-Host ''
  return $false
}

# ----------------------------------------------------------------- scripts Linux
$LinuxProjectExists = @'
#!/usr/bin/env bash
if [ -d "$HOME/"@@PROJECT@@"/.git" ]; then echo sim; else echo nao; fi
'@

$LinuxDockerCheck = @'
#!/usr/bin/env bash
if docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then echo ok; else echo falha; fi
'@


# ----------------------------------------------------------------- escolher arquivos
function Get-DownloadsFolder {
  try {
    $path = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
    if ($path -and (Test-Path -LiteralPath $path)) { return $path }
  } catch { }
  return (Join-Path $env:USERPROFILE 'Downloads')
}
# Janela "Abrir" do Windows; se não abrir, pede o caminho (dá para arrastar o arquivo para cá).
function Select-File([string]$Title, [string]$Filter, [string]$InitialDir) {
  try {
    Add-Type -AssemblyName System.Windows.Forms
    $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = $Title
    $dialog.Filter = $Filter
    if ($InitialDir -and (Test-Path -LiteralPath $InitialDir)) { $dialog.InitialDirectory = $InitialDir }
    $result = $dialog.ShowDialog($owner)
    $owner.Dispose()
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) { return $dialog.FileName }
    return $null
  } catch {
    $typed = Read-Host "  $Title - cole o caminho do arquivo (ou arraste o arquivo para esta janela) e aperte Enter"
    if ([string]::IsNullOrWhiteSpace($typed)) { return $null }
    $typed = $typed.Trim().Trim('"')
    if (Test-Path -LiteralPath $typed -PathType Leaf) { return (Resolve-Path -LiteralPath $typed).Path }
    Write-Attention "Não achei: $typed"
    return $null
  }
}

# ----------------------------------------------------------------- scripts Linux
# Traz os commits novos (só avança, nunca apaga) e lista o que entrou.
$LinuxUpdate = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || { echo "  [X] projeto não encontrado"; exit 2; }
branch=@@BRANCH@@
before=$(git rev-parse HEAD 2>/dev/null || echo "")
echo "  Buscando os commits novos no GitHub..."
if ! git fetch --quiet origin; then
  echo "  [X] não consegui falar com o GitHub (internet ou login)"
  exit 3
fi
if ! git rev-parse --verify --quiet "origin/$branch" >/dev/null; then
  echo "  [X] a branch $branch não existe no GitHub"
  exit 4
fi
if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "  [!] Há arquivos do projeto alterados neste computador:"
  git status --short --untracked-files=no | sed 's/^/      /'
  if git stash push --quiet -m "radar-neon: guardado antes da atualização em $(date '+%d/%m/%Y %H:%M')"; then
    echo "  [OK] guardei essas alterações (nada foi apagado; para ver: git stash list)"
  else
    echo "  [X] não consegui guardar as alterações; não vou trocar de versão"
    exit 5
  fi
fi
if git show-ref --verify --quiet "refs/heads/$branch"; then
  git checkout --quiet "$branch" || exit 6
else
  git checkout --quiet -b "$branch" --track "origin/$branch" || exit 6
fi
if ! git merge --quiet --ff-only "origin/$branch"; then
  echo "  [X] não consegui aplicar os commits da branch $branch sem perder nada"
  exit 7
fi
after=$(git rev-parse HEAD)
if [ -n "$before" ] && [ "$before" = "$after" ]; then
  echo "  [OK] já estava em dia: nenhum commit novo"
else
  range="$after"
  if [ -n "$before" ]; then
    base=$(git merge-base "$before" "$after" 2>/dev/null || echo "")
    if [ -n "$base" ]; then range="$base..$after"; fi
  fi
  n=$(git rev-list --count "$range")
  echo "  [OK] $n commit(s) aplicado(s) (mais novo primeiro):"
  git log --format='      %h  %s' -n 15 "$range"
  if [ "$n" -gt 15 ]; then echo "      ... e mais $((n - 15)) mais antigos"; fi
fi
if [ ! -f scripts/arte-upload.sh ]; then
  echo "  [X] esta versão ainda não tem o envio da arte por script"
  exit 9
fi
if [ ! -f .env ]; then
  echo "  Criando o .env (senhas novas)..."
  make setup || exit 8
fi
'@

$LinuxUp = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || exit 1
echo "  Subindo o estúdio (reconstrói só o que mudou; da primeira vez, uns 10 minutos)..."
make up || exit 2
'@

# Só diz se a chave de voz do Google está preenchida; o valor nunca é impresso.
$LinuxKeyStatus = @'
#!/usr/bin/env bash
cd "$HOME/"@@PROJECT@@ || exit 1
if [ ! -f .env ]; then echo SEM_ENV; exit 0; fi
v=$(grep -E "^GOOGLE_TTS_API_KEY=" .env | tail -1 | cut -d= -f2- | tr -d '\r[:space:]')
if [ -n "$v" ]; then echo "GOOGLE_TTS_API_KEY=definida"; else echo "GOOGLE_TTS_API_KEY=vazia"; fi
'@

# Envia o pacote (as conferências ficam no scripts/arte-upload.sh e no estúdio) e guarda o resumo.
$LinuxSend = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || exit 1
export ZIP=@@ZIP@@ ARTISTA=@@ARTISTA@@ PROVA=@@PROVA@@
proof=@@PROOF@@
if [ -n "$proof" ]; then export PROVA_ARQUIVO="$proof"; fi
result=@@RESULT@@
out=$(bash scripts/arte-upload.sh 2>&1)
code=$?
echo "$out" | grep -vE '^\{"resumo"|Copying |Copied ' | sed 's/^/  /'
echo "$out" | grep -E '^\{"resumo"' | tail -1 > "$result"
exit "$code"
'@

# Clipe de teste com a versão nova; copia o vídeo para a Área de Trabalho.
$LinuxClip = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || exit 1
desk=@@DESKDIR@@
name=@@VIDEO@@
voz=@@VOZ@@
arte=@@ARTE@@
COMPOSE="docker compose -f infra/docker-compose.yml --env-file .env"
echo "  Gerando o clipe com a arte v$arte (voz, bocas e render; uns 2 a 5 minutos)..."
if [ "$voz" = google ]; then out=$(make zeca ARTE="$arte" VOZ=google 2>&1); else out=$(make zeca ARTE="$arte" 2>&1); fi
echo "$out" | grep -E '^(Vídeo|Expressões|❌)' | sed 's/^/  /'
video=$(echo "$out" | grep -E '^\{"resumo"' | tail -1 | python3 -c 'import json,sys; print(json.load(sys.stdin).get("resumo",{}).get("video",""))' 2>/dev/null)
if [ -n "$video" ] && $COMPOSE cp "render:/data/work/$video" "$desk/$name" >/dev/null 2>&1; then
  echo "  [OK] vídeo na Área de Trabalho: $name"
  exit 0
fi
echo "  [!] o clipe não saiu (veja a mensagem acima)"
exit 1
'@

$LinuxActivate = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || exit 1
make arte-ativar V=@@ARTE@@ | grep -vE '^\{"resumo"|^docker compose' | sed 's/^/  /'
exit "${PIPESTATUS[0]}"
'@

# =============================================================================
Clear-Host
Write-Host ''
Write-Host '  RADAR NEON — subir a arte do Zeca (camadas do artista)' -ForegroundColor Magenta
Write-Host '  Envia o pacote com as mesmas conferências do painel. A arte entra como rascunho.'
Write-Host "  Log: $LogFile"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Attention 'Não precisa abrir como administrador. Se o Ubuntu não for encontrado, feche e abra com dois cliques normais.'
}

# ----------------------------------------------------------------- 1. Ubuntu e projeto
Write-Step 'Ubuntu e projeto'
$null = & wsl.exe --status 2>$null
if ($LASTEXITCODE -ne 0) { Stop-Run 'O WSL não está instalado. Rode primeiro o instalar-radar-neon.bat.' }
$distros = Get-Distros
if ($distros -contains $PreferredDistro) { $script:Distro = $PreferredDistro }
else { $script:Distro = $distros | Where-Object { $_ -like 'Ubuntu*' } | Select-Object -First 1 }
if (-not $script:Distro) { Stop-Run 'Não achei o Ubuntu no WSL. Rode primeiro o instalar-radar-neon.bat.' }
Write-Ok "distro: $($script:Distro)"
$exists = Get-LinuxScriptOutput 'projeto-existe.sh' $LinuxProjectExists @{ PROJECT = $ProjectRel }
if ($exists -notcontains 'sim') {
  Stop-Run "Não achei o projeto em ~/$ProjectRel no Ubuntu. Rode primeiro o instalar-radar-neon.bat."
}
Write-Ok "projeto em ~/$ProjectRel"

# ----------------------------------------------------------------- 2. Docker Desktop
Write-Step 'Docker Desktop'
if (-not (Find-DockerDesktop)) { Stop-Run 'Não achei o Docker Desktop. Rode primeiro o instalar-radar-neon.bat.' }
if (-not (Test-DockerEngine)) {
  Write-Info 'Abrindo o Docker Desktop e esperando o motor ligar (até 5 minutos)...'
  Start-DockerDesktop
  if (-not (Wait-DockerEngine 300)) {
    Stop-Run 'O Docker Desktop não ficou pronto. Abra-o pelo menu Iniciar, espere "Engine running" e rode de novo.'
  }
}
Write-Ok 'Docker Engine ligado'
$dockerOk = $false
for ($i = 1; $i -le 4; $i++) {
  if ((Get-LinuxScriptOutput 'docker-check.sh' $LinuxDockerCheck @{}) -contains 'ok') { $dockerOk = $true; break }
  Write-Info "O Docker ainda não responde dentro do Ubuntu. Aguardando ($i/4)..."
  & wsl.exe --terminate $script:Distro | Out-Null
  Start-Sleep -Seconds 20
}
if (-not $dockerOk) {
  Stop-Run 'O Docker não responde dentro do Ubuntu. Rode o instalar-radar-neon.bat (ele religa a integração) e depois este arquivo.'
}
Write-Ok 'Docker respondendo dentro do Ubuntu'

# ----------------------------------------------------------------- 3. Versão e estúdio
Write-Step "Versão do estúdio (branch $Branch) e estúdio no ar"
$code = Invoke-LinuxScript -Name 'atualizar.sh' -Content $LinuxUpdate -Values @{ PROJECT = $ProjectRel; BRANCH = $Branch }
if ($code -ne 0) {
  Stop-Run 'Não consegui aplicar os commits (veja a mensagem acima). Se o GitHub pediu login e falhou, rode de novo.'
}
$upCode = Invoke-LinuxScript -Name 'subir.sh' -Content $LinuxUp -Values @{ PROJECT = $ProjectRel }
if ($upCode -ne 0) {
  Stop-Run 'O estúdio não subiu inteiro (veja acima). Rode este arquivo de novo; se repetir, mande o log para o Claude.'
}
Write-Ok 'estúdio no ar'

# ----------------------------------------------------------------- 4. Pacote da arte
Write-Step 'Pacote da arte (.zip com as camadas)'
$downloads = Get-DownloadsFolder
$zip = $null
$newest = Get-ChildItem -LiteralPath $downloads -Filter 'zeca-arte*.zip' -File -ErrorAction SilentlyContinue |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($newest) {
  Write-Info ("Achei em Downloads: {0} (de {1:dd/MM/yyyy HH:mm})" -f $newest.Name, $newest.LastWriteTime)
  if (Read-YesNo 'Usar este arquivo?' $true) { $zip = $newest.FullName }
}
if (-not $zip) {
  Write-Info 'Escolha o .zip da arte na janela que vai abrir (pode estar atrás desta).'
  $zip = Select-File 'Escolha o .zip com as camadas do Zeca' 'Pacote da arte (*.zip)|*.zip' $downloads
}
if (-not $zip) { Stop-Run 'Nenhum arquivo escolhido.' }
Write-Ok "pacote: $zip"

# ----------------------------------------------------------------- 5. Artista e direitos
Write-Step 'Artista e prova de direitos'
Write-Info 'A prova de direitos é obrigatória: sem ela o estúdio não usa a arte.'
$artist = ''
while ($artist.Trim().Length -lt 2) { $artist = [string](Read-Host '  Nome do artista') }
Write-Info 'Descreva o contrato: quem cedeu, a data e o que o canal pode fazer com a arte.'
Write-Info 'Exemplo: Contrato de cessão assinado por <artista> em 02/12/2026: uso comercial no YouTube, animação e modificação.'
$proofText = ''
$vague = '^(ok|sim|liberad[oa]|autorizad[oa]|pode usar|tudo certo)\.?$'
for (;;) {
  $proofText = ([string](Read-Host '  Prova de direitos')).Trim()
  if ($proofText.Length -ge 20 -and $proofText -notmatch $vague) { break }
  Write-Attention 'Precisa ser uma descrição do contrato (pelo menos 20 letras), não só "ok" ou "liberado".'
}
$proofFile = ''
if (Read-YesNo 'Tem o contrato em PDF ou foto (PNG/JPG) para anexar?' $false) {
  Write-Info 'Escolha o arquivo do contrato na janela que vai abrir.'
  $picked = Select-File 'Escolha o contrato (PDF, PNG ou JPG)' 'Contrato (*.pdf;*.png;*.jpg;*.jpeg)|*.pdf;*.png;*.jpg;*.jpeg' $downloads
  if ($picked) {
    if ((Get-Item -LiteralPath $picked).Length -gt 8MB) { Write-Attention 'O contrato passa de 8 MB: vou enviar sem o arquivo (anexe depois pelo painel).' }
    else { $proofFile = ConvertTo-WslPath $picked; Write-Ok "contrato: $picked" }
  }
}

# ----------------------------------------------------------------- 6. Enviar
Write-Step 'Enviando a arte para o estúdio'
$resultFile = Join-Path $Work 'resultado-arte.json'
Remove-Item -LiteralPath $resultFile -ErrorAction SilentlyContinue
$sendValues = @{
  PROJECT = $ProjectRel; ZIP = (ConvertTo-WslPath $zip); ARTISTA = $artist.Trim(); PROVA = $proofText
  PROOF = $proofFile; RESULT = (ConvertTo-WslPath $resultFile)
}
$sendCode = Invoke-LinuxScript -Name 'enviar-arte.sh' -Content $LinuxSend -Values $sendValues
$summary = $null
if (Test-Path -LiteralPath $resultFile) {
  try { $summary = ([IO.File]::ReadAllText($resultFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).resumo } catch { }
}
if ($sendCode -ne 0 -or -not $summary -or -not $summary.ok) {
  Stop-Run 'A arte não foi aceita (o motivo está acima). Se for nome ou tamanho de camada, mande o .zip para o Claude conferir.'
}
$version = [int]$summary.versao
Write-Ok "arte v$version guardada como RASCUNHO ($($summary.camadas) camadas, tela $($summary.tela))"

# ----------------------------------------------------------------- 7. Clipe, uso e painel
Write-Step 'Clipe de teste e uso da arte'
if (Read-YesNo "Gerar um clipe de teste com a arte v$version agora?" $true) {
  $voz = 'padrao'
  $status = Get-LinuxScriptOutput 'status-chaves.sh' $LinuxKeyStatus @{ PROJECT = $ProjectRel }
  if ($status -contains 'GOOGLE_TTS_API_KEY=definida') {
    Write-Info 'Com a voz do Google (Chirp 3 HD), o clipe usa ~250 caracteres da cota grátis mensal (R$ 0,00).'
    if (Read-YesNo 'Usar a voz do Google? (Não = voz de teste, robótica)' $true) { $voz = 'google' }
  }
  $videoName = "radar-neon-zeca-arte-v$version.mp4"
  $clipValues = @{ PROJECT = $ProjectRel; DESKDIR = (ConvertTo-WslPath $Desktop); VIDEO = $videoName; VOZ = $voz; ARTE = [string]$version }
  $clipCode = Invoke-LinuxScript -Name 'clipe.sh' -Content $LinuxClip -Values $clipValues
  $videoPath = Join-Path $Desktop $videoName
  if ($clipCode -eq 0 -and (Test-Path -LiteralPath $videoPath)) {
    Write-Ok "Abrindo o vídeo: $videoPath"
    Start-Process -FilePath $videoPath
  } else {
    Write-Attention 'O clipe não saiu. A arte está guardada; dá para gerar pelo painel (Personagem → Clipe de teste).'
  }
}
Write-Info 'Usar a arte faz os PRÓXIMOS vídeos, Shorts e thumbnails saírem com ela (tudo continua passando pela Aprovação).'
if (Read-YesNo "Usar a arte v$version a partir de agora?" $false) {
  $actCode = Invoke-LinuxScript -Name 'ativar-arte.sh' -Content $LinuxActivate -Values @{ PROJECT = $ProjectRel; ARTE = [string]$version }
  if ($actCode -eq 0) { Write-Ok "arte v$version em uso" }
  else { Write-Attention 'Não consegui ativar. Ative pelo painel: Personagem → Arte do artista → "Usar esta arte".' }
} else {
  Write-Info 'Ficou como rascunho. Para usar depois: Personagem → Arte do artista → "Usar esta arte".'
}
Start-Process 'http://localhost:3000/personagem'
Write-Ok 'Tela Personagem aberta: http://localhost:3000/personagem'
Write-Host ''
Write-Info "Log desta execução: $LogFile"
try { Stop-Transcript | Out-Null } catch { }
