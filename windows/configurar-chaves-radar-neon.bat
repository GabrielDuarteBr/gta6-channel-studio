<# : Chaves de API do Radar Neon no Windows (arquivo hibrido: .bat + PowerShell)
@echo off
setlocal
title Radar Neon - Configurar as chaves (Claude, imagens, voz e YouTube)
rem Copia para uma pasta local (funciona mesmo aberto de \\wsl.localhost ou de Downloads)
set "SRC=%~f0"
set "WORK=%TEMP%\radar-neon-chaves"
if /i not "%~dp0"=="%WORK%\" (
  if not exist "%WORK%" mkdir "%WORK%"
  copy /y "%SRC%" "%WORK%\configurar-chaves-radar-neon.bat" >nul
  set "SRC=%WORK%\configurar-chaves-radar-neon.bat"
)
rem Roda como usuario comum: o WSL e o Docker Desktop sao por usuario.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$BatchPath='%SRC%'; $code=[IO.File]::ReadAllText($BatchPath,[Text.Encoding]::UTF8); Invoke-Expression $code"
echo.
pause
exit /b
#>


# =============================================================================
#  Radar Neon — colocar as chaves de API no .env (versão 2)
#  1. confere Ubuntu, projeto e Docker Desktop (liga o Docker se estiver fechado)
#  2. traz os commits novos da branch abaixo (a mesma do atualizar-radar-neon.bat)
#  3. para cada chave (Claude, imagens, voz do Google, YouTube):
#     - se já está no .env, TESTA a chave que está lá (o valor não sai do Ubuntu) e diz o que
#       está errado, se estiver (chave recusada, API desativada, restrição, faturamento);
#     - se falta (ou você quer trocar), pede a chave SEM mostrar na tela, testa e grava no .env.
#     Aceita a chave nova do Google AI Studio (começa com "AQ.") e a antiga ("AIza").
#     Se o Google recusar, dá para arrumar no navegador e testar de novo sem colar outra vez.
#  4. sobe o estúdio com as chaves e confere que os agentes receberam cada uma
#  5. confere a chave das imagens de dentro do estúdio (lista os modelos, grátis) e, se você
#     quiser, gera 1 imagem de teste (~R$ 0,12) e abre na Área de Trabalho
#  6. mostra o resumo (o que ficou ok e o que falta) e abre a tela Produção
#  Pré-requisito: o instalar-radar-neon.bat já ter rodado uma vez (Fase 0).
#  Não use os rodar-fase-N.bat antigos para isso: eles voltam o projeto para a versão daquela fase.
#  Nada vai para o YouTube. As chaves ficam só no .env do seu computador e nunca entram no log.
# =============================================================================

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$env:WSL_UTF8 = '1'

# Branch com os commits mais recentes (a mesma do atualizar-radar-neon.bat).
$Branch = 'personagem-arte-estilo'
$PreferredDistro = 'Ubuntu-24.04'
$ProjectRel = 'projetos/gta6-channel-studio'

$Work = Join-Path $env:LOCALAPPDATA 'radar-neon-chaves'
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$LogFile = Join-Path $env:USERPROFILE 'radar-neon-chaves.log'
try { Start-Transcript -Path $LogFile -Append | Out-Null } catch { }

$Desktop = [Environment]::GetFolderPath('Desktop')
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false
$DockerDesktopExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
$DockerCli = Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin\docker.exe'

$TotalSteps = 7
$script:StepNo = 0
$script:Distro = $null
# Resultado de cada chave (sem valores), mostrado no fim e gravado no log.
$script:Outcome = [ordered]@{}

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
# Igual ao anterior, mas manda um segredo pela ENTRADA PADRÃO (nunca na linha de comando).
function Get-LinuxScriptOutputWithSecret([string]$Name, [string]$Content, [hashtable]$Values, [string]$Secret) {
  $wslPath = Save-LinuxScript $Name $Content $Values
  return Remove-Nul ($Secret | & wsl.exe -d $script:Distro --exec bash $wslPath 2>$null)
}
# Lê um texto sem mostrar na tela (aparece * no lugar). Colar: botão direito ou Ctrl+V.
function Read-Secret([string]$Prompt) {
  $secure = Read-Host "  $Prompt" -AsSecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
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
if [ ! -f .env ]; then
  echo "  Criando o .env (senhas novas)..."
  make setup || exit 8
fi
'@

$LinuxUp = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || exit 1
echo "  Subindo o estúdio com as chaves (reconstrói só o que mudou; pode levar alguns minutos)..."
make up || exit 2
'@

# Só diz se cada chave está preenchida no .env; o valor nunca é impresso.
$LinuxKeyStatus = @'
#!/usr/bin/env bash
cd "$HOME/"@@PROJECT@@ || exit 1
if [ ! -f .env ]; then echo SEM_ENV; exit 0; fi
for n in ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_TTS_API_KEY YOUTUBE_API_KEY; do
  v=$(grep -E "^$n=" .env | tail -1 | cut -d= -f2- | tr -d '\r[:space:]')
  if [ -n "$v" ]; then echo "$n=definida"; else echo "$n=vazia"; fi
done
'@

# Confere, dentro do container dos agentes, se cada chave chegou (só sim/não).
$LinuxKeysInAgents = @'
#!/usr/bin/env bash
cd "$HOME/"@@PROJECT@@ || exit 1
docker compose -f infra/docker-compose.yml --env-file .env exec -T agents sh -c '
for n in ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_TTS_API_KEY YOUTUBE_API_KEY; do
  eval "v=\${$n:-}"
  if [ -n "$v" ]; then echo "$n=sim"; else echo "$n=nao"; fi
done' 2>/dev/null || echo SEM_AGENTS
'@

# Testa uma chave lida da entrada padrão e imprime só o resultado (ok, invalida, ...).
# Todas as conferências só LISTAM (modelos, vozes, um canal): não geram nada e não custam.
# Chaves do Google: "AIza..." (Google Cloud) ou "AQ...." (formato novo do Google AI Studio).
$LinuxKeyCheck = @'
#!/usr/bin/env bash
kind=@@KIND@@
IFS= read -r key || true
key=$(printf '%s' "$key" | tr -d '\r')
case "$key" in ''|*[!A-Za-z0-9._~+/=-]*) echo invalida; exit 0 ;; esac
body=$(mktemp)
trap 'rm -f "$body"' EXIT
# A chave vai para o curl pela entrada padrão (-K -), nunca como argumento.
case "$kind" in
  anthropic)
    cfg=$(printf 'url = "https://api.anthropic.com/v1/models?limit=1"\nheader = "x-api-key: %s"\nheader = "anthropic-version: 2023-06-01"\n' "$key") ;;
  tts)
    cfg=$(printf 'url = "https://texttospeech.googleapis.com/v1/voices?languageCode=pt-BR"\nheader = "x-goog-api-key: %s"\n' "$key") ;;
  youtube)
    cfg=$(printf 'url = "https://www.googleapis.com/youtube/v3/channels?part=id&forHandle=%%40RockstarGames"\nheader = "x-goog-api-key: %s"\n' "$key") ;;
  *)
    cfg=$(printf 'url = "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1"\nheader = "x-goog-api-key: %s"\n' "$key") ;;
esac
code=$(printf '%s\n' "$cfg" | curl -sS -m 20 -o "$body" -w '%{http_code}' -K - 2>/dev/null) || code=000
# Motivo do erro (só o código do motivo; a resposta nunca contém a chave).
reason=$(python3 -c '
import json, sys
try:
    err = json.load(open(sys.argv[1])).get("error") or {}
except Exception:
    sys.exit(0)
if not isinstance(err, dict):
    sys.exit(0)
parts = [str(err.get("status", "")), str(err.get("type", "")), str(err.get("message", ""))]
for e in err.get("errors") or []:
    if isinstance(e, dict):
        parts.append(str(e.get("reason", "")))
for d in err.get("details") or []:
    if isinstance(d, dict):
        parts.append(str(d.get("reason", "")))
print(" ".join(parts))
' "$body" 2>/dev/null)
case "$code" in
  200) echo ok; exit 0 ;;
  000) echo sem-rede; exit 0 ;;
esac
case "$reason" in
  *ACCESS_TOKEN_TYPE_UNSUPPORTED*) echo tipo-nao-aceito ;;
  *API_KEY_INVALID*|*keyInvalid*|*authentication_error*|*"API key not valid"*) echo invalida ;;
  *SERVICE_DISABLED*|*accessNotConfigured*|*"has not been used"*) echo api-desativada ;;
  *API_KEY_SERVICE_BLOCKED*) echo restrita-api ;;
  *API_KEY_HTTP_REFERRER_BLOCKED*|*API_KEY_IP_ADDRESS_BLOCKED*|*API_KEY_ANDROID_APP_BLOCKED*|*API_KEY_IOS_APP_BLOCKED*) echo restrita-app ;;
  *BILLING*|*billing*|*"credit balance"*|*"billed users"*) echo faturamento ;;
  *quotaExceeded*|*dailyLimitExceeded*|*RATE_LIMIT*|*RESOURCE_EXHAUSTED*|*rate_limit_error*) echo cota ;;
  *)
    case "$code" in
      401) echo invalida ;;
      429) echo cota ;;
      *) echo "erro-HTTP-$code" ;;
    esac ;;
esac
'@

# Testa a chave que JÁ está no .env sem que o valor saia do Ubuntu.
$LinuxTestExisting = @'
#!/usr/bin/env bash
cd "$HOME/"@@PROJECT@@ || { echo sem-projeto; exit 0; }
name=@@NAME@@
check=@@CHECK@@
v=$(grep -E "^$name=" .env | tail -1 | cut -d= -f2- | tr -d '\r')
v=$(printf '%s' "$v" | tr -d '[:space:]')
v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
if [ -z "$v" ]; then echo vazia; exit 0; fi
# Só o tamanho e o começo (nunca o valor), para o diagnóstico.
case "$v" in
  AQ.*) start='começa com AQ.' ;;
  AIza*) start='começa com AIza' ;;
  sk-ant-*) start='começa com sk-ant-' ;;
  *) start='começo diferente do esperado' ;;
esac
echo "#LOOK ${#v} caracteres, $start"
printf '%s\n' "$v" | bash "$check"
'@

# Grava NOME=valor no .env (permissão 600). O valor chega pela entrada padrão e nunca é impresso.
$LinuxSetKey = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || { echo sem-projeto; exit 0; }
name=@@NAME@@
IFS= read -r value || true
value=$(printf '%s' "$value" | tr -d '\r')
case "$value" in ''|*[!A-Za-z0-9._~+/=-]*) echo invalida; exit 0 ;; esac
if [ ! -f .env ]; then echo sem-env; exit 0; fi
printf '%s' "$value" | python3 -c '
import os, sys
name, value = sys.argv[1], sys.stdin.read()
with open(".env", encoding="utf-8") as f:
    lines = f.read().splitlines()
out, done = [], False
for line in lines:
    if line.startswith(name + "=") or line.startswith(name + " ="):
        if not done:
            out.append(name + "=" + value)
            done = True
        continue
    out.append(line)
if not done:
    out.append(name + "=" + value)
tmp = ".env.tmp-radar-neon"
with open(tmp, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(out) + "\n")
os.chmod(tmp, 0o600)
os.replace(tmp, ".env")
' "$name" || { echo erro; exit 0; }
# Confere a gravação sem imprimir o valor.
saved=$(grep -E "^$name=" .env | tail -1 | cut -d= -f2-)
if [ "$saved" = "$value" ]; then echo ok; else echo erro; fi
'@

# Confere a chave das imagens DE DENTRO do estúdio (o mesmo caminho dos vídeos).
# TESTE=1 gera 1 imagem com o modelo de Configurações (paga) e copia para a Área de Trabalho.
# Linhas "#R ..." são para o PowerShell; as outras são para você ler.
$LinuxImages = @'
#!/usr/bin/env bash
cd "$HOME/"@@PROJECT@@ || { echo "#R FALHOU"; exit 0; }
teste=@@TESTE@@
desk=@@DESKDIR@@
COMPOSE="docker compose -f infra/docker-compose.yml --env-file .env"
out=$(make --no-print-directory imagens TESTE="$teste" 2>&1)
echo "$out" | grep -E '^(Erro:|Atenção:| *✓| *✗)' | sed 's/^ *//; s/^/  /'
json=$(echo "$out" | grep -E '^\{"modelos"' | tail -1)
if [ -z "$json" ]; then echo "#R FALHOU"; exit 0; fi
res=$(printf '%s' "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
models = d.get("modelos") or []
print("#R MODELOS=%d" % len(models))
print("#R ATUAL=%s" % d.get("modeloAtual", ""))
print("#R ATUAL_OK=%s" % ("sim" if d.get("modeloAtualDisponivel") else "nao"))
for m in models[:8]:
    print("#R LISTA=%s" % m.get("id", ""))
t = d.get("teste")
if t:
    print("#R TESTE=%s" % ("ok" if t.get("ok") else "falhou"))
    if t.get("arquivo"):
        print("#R ARQUIVO=%s" % t["arquivo"])
')
echo "$res"
f=$(echo "$res" | sed -n 's/^#R ARQUIVO=//p')
if [ -n "$f" ]; then
  name="radar-neon-imagem-teste.${f##*.}"
  if $COMPOSE cp "worker-media:/data/work/$f" "$desk/$name" >/dev/null 2>&1; then echo "#R DESKTOP=$name"; fi
fi
'@

# ----------------------------------------------------------------- chaves
$CredentialsUrl = 'https://console.cloud.google.com/apis/credentials'
$Keys = @(
  @{
    Name = 'ANTHROPIC_API_KEY'; Kind = 'anthropic'; Pattern = '^sk-ant-'; Prefix = 'sk-ant-'
    Label = 'chave da Anthropic (Claude)'
    Title = 'Claude: escreve o roteiro, revisa o vídeo, traduz a Pauta e responde no Comando'
    Info = @(
      'Sem ela, com o modo simulado desligado, a produção para logo no começo (sem gastar nada).',
      'Onde pegar: console.anthropic.com → API Keys → Create Key (guia, seção 9.3). A conta precisa de créditos.',
      'Recomendado: em Billing/Limits, ponha um limite mensal também do lado da Anthropic.'
    )
    Url = 'https://console.anthropic.com/settings/keys'
    LibraryUrl = ''
    Api = ''
    Section = '9.3'
  },
  @{
    Name = 'GEMINI_API_KEY'; Kind = 'gemini'; Pattern = '^(AIza|AQ\.)'; Prefix = 'AQ. (Google AI Studio) ou AIza (Google Cloud)'
    Label = 'chave do Google para as imagens (Gemini API)'
    Title = 'Imagens das cenas (Google Gemini API / Imagen)'
    Info = @(
      'Sem ela o vídeo sai, mas as cenas usam só as imagens da Biblioteca ou ficam só com o Zeca.',
      'Mais fácil: Google AI Studio → Get API key → Create API key. A chave nova começa com "AQ." e serve.',
      'Para GERAR imagens (Imagen), o projeto da chave precisa de faturamento ativado (no AI Studio: "Set up billing").',
      'Preço aproximado: Imagen 4 Fast ~R$ 0,12 por imagem; o estúdio respeita o teto de gasto (guia, seção 11.1).'
    )
    Url = 'https://aistudio.google.com/app/apikey'
    LibraryUrl = 'https://console.cloud.google.com/apis/library/generativelanguage.googleapis.com'
    Api = 'Generative Language API'
    Section = '11.1'
  },
  @{
    Name = 'GOOGLE_TTS_API_KEY'; Kind = 'tts'; Pattern = '^AIza'; Prefix = 'AIza'
    Label = 'chave do Google Cloud (Text-to-Speech)'
    Title = 'Voz do Zeca (Google Chirp 3 HD)'
    Info = @(
      'Sem ela, com a voz do Google escolhida em Configurações, a produção para no começo (ou use a voz de teste, robótica).',
      'Cota grátis de 1 milhão de caracteres por mês; o estúdio para em 95% e não paga sem você liberar.',
      'Onde pegar (guia, seção 10.1): no Google Cloud, ative a "Cloud Text-to-Speech API" e crie uma chave restrita a ela.',
      'A chave "AQ." do AI Studio é só da Gemini API; para a voz use uma chave "AIza" do Google Cloud.'
    )
    Url = 'https://console.cloud.google.com/apis/credentials'
    LibraryUrl = 'https://console.cloud.google.com/apis/library/texttospeech.googleapis.com'
    Api = 'Cloud Text-to-Speech API'
    Section = '10.1'
  },
  @{
    Name = 'YOUTUBE_API_KEY'; Kind = 'youtube'; Pattern = '^AIza'; Prefix = 'AIza'
    Label = 'chave da YouTube Data API'
    Title = 'YouTube Data API: pesquisa (só metadados, nunca baixa vídeo) e Caçador de parceiros'
    Info = @(
      'Grátis (cota diária do Google). Sem ela a Pauta usa só os sites e feeds.',
      'Onde pegar (guia, seção 9.2): no Google Cloud, ative a "YouTube Data API v3" e crie uma chave restrita a ela.',
      'A chave "AQ." do AI Studio é só da Gemini API; para o YouTube use uma chave "AIza" do Google Cloud.'
    )
    Url = 'https://console.cloud.google.com/apis/credentials'
    LibraryUrl = 'https://console.cloud.google.com/apis/library/youtube.googleapis.com'
    Api = 'YouTube Data API v3'
    Section = '9.2'
  }
)

# Tira espaços, quebras de linha, aspas e caracteres invisíveis que vêm junto ao copiar.
function Clear-PastedKey([string]$Value) {
  if ($null -eq $Value) { return '' }
  return ($Value -replace '[\s"''​-‍⁠﻿]', '')
}
# Descreve a chave SEM mostrar o valor (tamanho e começo).
function Get-KeyLook([string]$Value) {
  $start = 'começo diferente do esperado'
  if ($Value.StartsWith('AQ.')) { $start = 'começa com AQ.' }
  elseif ($Value.StartsWith('AIza')) { $start = 'começa com AIza' }
  elseif ($Value.StartsWith('sk-ant-')) { $start = 'começa com sk-ant-' }
  return ('{0} caracteres, {1}' -f $Value.Length, $start)
}
function Open-Page([string]$Url) {
  if ($Url) { try { Start-Process $Url } catch { Write-Info "Abra no navegador: $Url" } }
}

# Explica o resultado do teste e diz o que fazer. Devolve $true se a chave pode ser usada.
# -Existing: a chave já está no .env (as mensagens não falam em gravar).
function Show-KeyResult([hashtable]$Key, [string]$Result, [switch]$Existing) {
  $isGoogle = $Key.Kind -ne 'anthropic'
  switch -Wildcard ($Result) {
    'ok' { Write-Ok 'chave aceita'; return $true }
    'cota' { Write-Ok 'chave aceita (a cota de hoje está no limite; ela volta amanhã)'; return $true }
    'sem-rede' {
      if ($Existing) { Write-Attention 'Não consegui testar agora (internet?). Mantenho a chave do .env; rode este arquivo de novo depois.' }
      else { Write-Attention 'Não consegui testar agora (internet?). Vou gravar assim mesmo; rode este arquivo de novo depois para testar.' }
      return $true
    }
    'invalida' {
      if ($isGoogle) {
        Write-Attention 'O Google recusou a chave: ela não existe, foi apagada ou foi copiada pela metade.'
        Write-Info 'Copie de novo pelo botão de copiar da página (não selecione com o mouse).'
      } else {
        Write-Attention 'A Anthropic recusou a chave: ela não existe, foi desativada ou foi copiada pela metade.'
        Write-Info 'Crie outra em console.anthropic.com → API Keys (ela só aparece inteira uma vez).'
      }
      return $false
    }
    'tipo-nao-aceito' {
      if ($Key.Kind -eq 'gemini') {
        Write-Attention 'O Google não aceitou esta chave (ACCESS_TOKEN_TYPE_UNSUPPORTED).'
        Write-Info 'Com chave "AQ." isso quase sempre quer dizer que ela foi copiada pela metade, apagada ou é de outra conta.'
        Write-Info 'Copie de novo pelo botão de copiar do AI Studio; se repetir, crie uma chave nova lá (Create API key).'
        Open-Page $Key.Url
      } else {
        Write-Attention "O Google não aceitou esta chave para a $($Key.Api) (tipo de chave não aceito)."
        Write-Info 'A chave "AQ." do Google AI Studio só serve para a Gemini API (imagens). Para esta, crie no Google Cloud:'
        Write-Info 'Credenciais → Criar credenciais → Chave de API (começa com AIza) e restrinja à API certa (vou abrir).'
        Open-Page $CredentialsUrl
      }
      return $false
    }
    'api-desativada' {
      Write-Attention "A chave existe, mas a $($Key.Api) não está ATIVADA no projeto dela."
      Write-Info 'Na página da API (vou abrir), confira se o projeto no topo é o da chave e clique em ATIVAR.'
      Write-Info 'Depois de ativar, espere 1 a 2 minutos e escolha T para testar de novo.'
      Open-Page $Key.LibraryUrl
      return $false
    }
    'restrita-api' {
      Write-Attention "A chave tem uma restrição de API que NÃO inclui a $($Key.Api)."
      Write-Info 'Em Credenciais (vou abrir): clique na chave → "Restrições de API" → marque também a'
      Write-Info "$($Key.Api) → Salvar. Pode levar até 5 minutos; depois escolha T para testar de novo."
      Open-Page $CredentialsUrl
      return $false
    }
    'restrita-app' {
      Write-Attention 'A chave está presa a um site, IP ou aplicativo, e o estúdio não é nenhum deles.'
      Write-Info 'Em Credenciais (vou abrir): clique na chave → "Restrições de aplicativo" → Nenhuma → Salvar.'
      Write-Info '(Deixe a "Restrição de API" só com a API certa: é ela que protege a chave.) Depois escolha T.'
      Open-Page $CredentialsUrl
      return $false
    }
    'faturamento' {
      if ($Key.Kind -eq 'anthropic') {
        Write-Attention 'A conta da Anthropic está sem créditos: console.anthropic.com → Billing (vou abrir).'
        Open-Page 'https://console.anthropic.com/settings/billing'
      } else {
        Write-Attention 'O faturamento do projeto da chave no Google não está ativado.'
        Write-Info 'No AI Studio: "Set up billing" ao lado da chave; ou no Google Cloud: Faturamento → vincular uma conta (vou abrir).'
        Open-Page 'https://console.cloud.google.com/billing'
      }
      Write-Info 'Depois de ativar, escolha T para testar de novo.'
      return $false
    }
    'vazia' { Write-Attention 'A chave do .env está vazia.'; return $false }
    'sem-projeto' { Write-Attention "Não achei o projeto em ~/$ProjectRel no Ubuntu."; return $false }
    'erro-HTTP-5*' {
      Write-Attention "O serviço respondeu com um erro passageiro ($Result); não deu para confirmar a chave."
      if ($Existing) { Write-Info 'Mantenho a chave do .env; rode este arquivo de novo mais tarde para testar.' }
      else { Write-Info 'Vou gravar assim mesmo; rode este arquivo de novo mais tarde para testar.' }
      return $true
    }
    'erro-HTTP-*' {
      Write-Attention "O teste falhou ($Result) sem um motivo conhecido."
      Write-Info "Confira a chave na página dela (guia, seção $($Key.Section))."
      if ($Existing) { return $false }
      return (Read-YesNo 'Gravar assim mesmo?' $false)
    }
    default {
      Write-Attention "Não consegui rodar o teste ($Result)."
      if ($Existing) { Write-Info 'Mantenho a chave do .env; a tela Saúde mostra se os agentes a receberam.' }
      else { Write-Info 'Vou gravar assim mesmo; a tela Saúde mostra se os agentes a receberam.' }
      return $true
    }
  }
}

# T = testar de novo a MESMA chave (depois de arrumar no navegador), O = colar outra, P = pular.
function Read-Choice([string]$Suggest) {
  Write-Host ''
  Write-Host '  T = testar de novo esta chave (depois de arrumar no navegador)' -ForegroundColor Gray
  Write-Host '  O = colar outra chave' -ForegroundColor Gray
  Write-Host '  P = pular esta chave por agora' -ForegroundColor Gray
  while ($true) {
    $answer = Read-Host "  Escolha T, O ou P (Enter = $Suggest)"
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Suggest }
    $a = $answer.Trim().ToUpper().Substring(0, 1)
    if (@('T', 'O', 'P') -contains $a) { return $a }
  }
}
function Get-Suggestion([string]$Result) {
  if (@('invalida', 'tipo-nao-aceito', 'vazia') -contains $Result) { return 'O' }
  return 'T'
}

function Test-ApiKey([hashtable]$Key, [string]$Value) {
  Write-Info ('Testando a chave ({0}; só lista, não gera nada e não custa)...' -f (Get-KeyLook $Value))
  $out = Get-LinuxScriptOutputWithSecret ('testar-{0}.sh' -f $Key.Kind) $LinuxKeyCheck @{ KIND = $Key.Kind } $Value
  $result = [string]($out | Select-Object -Last 1)
  if (-not $result) { $result = 'sem-resposta' }
  return $result
}

# Pede uma chave (sem mostrar na tela), confere, testa na API e grava no .env.
# Devolve $true se gravou.
function Set-ApiKey([hashtable]$Key) {
  $value = ''
  for ($round = 1; $round -le 8; $round++) {
    if ($value -eq '') {
      $value = Clear-PastedKey (Read-Secret "Cole a $($Key.Label) e aperte Enter (só Enter = pular)")
      if ($value -eq '') { Write-Info 'pulado'; $script:Outcome[$Key.Name] = 'pulada'; return $false }
      if ($value -match '[^A-Za-z0-9._~+/=-]' -or $value.Length -lt 20) {
        Write-Attention ('Isso não parece uma chave ({0}). Copie de novo, inteira, pelo botão de copiar da página.' -f (Get-KeyLook $value))
        $value = ''
        continue
      }
      if ($value -notmatch $Key.Pattern) {
        Write-Attention ('Esta chave tem {0}; a {1} costuma começar com {2}. Vou testar assim mesmo.' -f (Get-KeyLook $value), $Key.Label, $Key.Prefix)
      }
    }
    $result = Test-ApiKey $Key $value
    if (Show-KeyResult $Key $result) {
      $saved = [string](Get-LinuxScriptOutputWithSecret 'gravar-chave.sh' $LinuxSetKey @{ PROJECT = $ProjectRel; NAME = $Key.Name } $value | Select-Object -Last 1)
      $value = ''
      if ($saved -eq 'ok') {
        Write-Ok "$($Key.Name) gravada no .env (só no seu computador)"
        $script:Outcome[$Key.Name] = "gravada agora (teste: $result)"
        return $true
      }
      Write-Attention "Não consegui gravar a chave no .env ($saved)."
      $script:Outcome[$Key.Name] = "não gravada ($saved)"
      return $false
    }
    $script:Outcome[$Key.Name] = "não gravada (teste: $result)"
    $choice = Read-Choice (Get-Suggestion $result)
    if ($choice -eq 'P') { $value = ''; Write-Info 'pulado'; return $false }
    if ($choice -eq 'O') { $value = '' }
  }
  $value = ''
  return $false
}

# Testa a chave que já está no .env (o valor não sai do Ubuntu).
# Devolve 'ok' (funciona), 'trocada' (gravou outra) ou 'falha'.
function Resolve-ExistingKey([hashtable]$Key) {
  $check = Save-LinuxScript ('testar-{0}.sh' -f $Key.Kind) $LinuxKeyCheck @{ KIND = $Key.Kind }
  for ($round = 1; $round -le 8; $round++) {
    Write-Info 'Testando a chave que já está no .env (só lista, não gera nada e não custa)...'
    $out = Get-LinuxScriptOutput ('testar-env-{0}.sh' -f $Key.Kind) $LinuxTestExisting @{ PROJECT = $ProjectRel; NAME = $Key.Name; CHECK = $check }
    $result = [string]($out | Select-Object -Last 1)
    if (-not $result) { $result = 'sem-resposta' }
    $look = [string]($out | Where-Object { ([string]$_).StartsWith('#LOOK ') } | Select-Object -First 1)
    if ($look) { Write-Info ('Chave do .env: {0}' -f $look.Substring(6)) }
    if (Show-KeyResult $Key $result -Existing) {
      $script:Outcome[$Key.Name] = "já estava no .env (teste: $result)"
      if (Read-YesNo 'Trocar por outra chave mesmo assim?' $false) {
        if (Set-ApiKey $Key) { return 'trocada' }
        $script:Outcome[$Key.Name] = "já estava no .env (teste: $result)"
      }
      return 'ok'
    }
    $script:Outcome[$Key.Name] = "está no .env, mas NÃO funciona (teste: $result)"
    if ($Key.Kind -ne 'gemini' -and $look -like '*AQ.*') {
      Write-Info 'Esta chave começa com AQ. (Google AI Studio), que é da Gemini API. Para esta API use uma chave'
      Write-Info 'AIza do Google Cloud (Credenciais → Criar credenciais → Chave de API).'
    }
    $choice = Read-Choice (Get-Suggestion $result)
    if ($choice -eq 'P') { Write-Info 'pulado (a chave com problema continua no .env)'; return 'falha' }
    if ($choice -eq 'O') {
      if (Set-ApiKey $Key) { return 'trocada' }
      $script:Outcome[$Key.Name] = "está no .env, mas NÃO funciona (teste: $result); nenhuma outra gravada"
      return 'falha'
    }
  }
  return 'falha'
}
# =============================================================================
Clear-Host
Write-Host ''
Write-Host '  RADAR NEON — configurar as chaves de API (versão 2)' -ForegroundColor Magenta
Write-Host '  Claude (roteiro), imagens, voz do Zeca e YouTube. As chaves ficam só no .env do seu computador.'
Write-Host '  Testa as chaves que já estão no .env e aceita a chave nova do Google AI Studio (começa com AQ.).'
Write-Host "  Log: $LogFile (as chaves nunca entram nele)"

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

# ----------------------------------------------------------------- 3. Versão
Write-Step "Versão mais nova do estúdio (branch $Branch)"
$code = Invoke-LinuxScript -Name 'atualizar.sh' -Content $LinuxUpdate -Values @{ PROJECT = $ProjectRel; BRANCH = $Branch }
if ($code -ne 0) {
  Stop-Run 'Não consegui aplicar os commits (veja a mensagem acima). Se o GitHub pediu login e falhou, rode de novo.'
}


# ----------------------------------------------------------------- 4. Chaves
Write-Step 'Chaves de API: testar as que estão no .env e colocar as que faltam'
$status = Get-LinuxScriptOutput 'status-chaves.sh' $LinuxKeyStatus @{ PROJECT = $ProjectRel }
if ($status -contains 'SEM_ENV') { Stop-Run 'O .env não existe. Rode o instalar-radar-neon.bat.' }
Write-Info 'Nunca cole uma chave no chat do Claude nem em outro lugar: só aqui (ela não aparece na tela).'
Write-Info 'Para colar: botão direito do mouse ou Ctrl+V, depois Enter (aparecem * no lugar da chave).'
Write-Info 'Os testes só LISTAM (modelos, vozes, um canal): não geram nada e não custam.'
# A gravação do log pausa enquanto as chaves são coladas; o resultado de cada uma (sem valores)
# entra no log logo depois.
try { Stop-Transcript | Out-Null } catch { }
$changed = @()
$present = @{}
$working = @{}
foreach ($key in $Keys) {
  Write-Host ''
  Write-Host "  > $($key.Title)" -ForegroundColor Cyan
  if ($status -contains "$($key.Name)=definida") {
    Write-Info "$($key.Name) já está no .env."
    $r = Resolve-ExistingKey $key
    if ($r -eq 'trocada') { $changed += $key.Name }
    $present[$key.Name] = $true
    $working[$key.Name] = ($r -ne 'falha')
  } else {
    Write-Attention "$($key.Name) não está no .env"
    foreach ($line in $key.Info) { Write-Info $line }
    $present[$key.Name] = $false
    $working[$key.Name] = $false
    if (Read-YesNo 'Configurar esta chave agora?' $true) {
      if (Read-YesNo 'Abrir a página para pegar a chave no navegador?' $true) { Open-Page $key.Url }
      if (Set-ApiKey $key) {
        $changed += $key.Name
        $present[$key.Name] = $true
        $working[$key.Name] = $true
      }
    } else {
      Write-Info 'pulado'
      $script:Outcome[$key.Name] = 'falta (pulada)'
    }
  }
}
try { Start-Transcript -Path $LogFile -Append | Out-Null } catch { }
Write-Host ''
foreach ($key in $Keys) {
  $text = $script:Outcome[$key.Name]
  if (-not $text) { $text = 'sem resultado' }
  if ($working[$key.Name]) { Write-Ok ('{0}: {1}' -f $key.Name, $text) }
  else { Write-Attention ('{0}: {1}' -f $key.Name, $text) }
}

# ----------------------------------------------------------------- 5. Subir com as chaves
Write-Step 'Subindo o estúdio com as chaves'
$upCode = Invoke-LinuxScript -Name 'subir.sh' -Content $LinuxUp -Values @{ PROJECT = $ProjectRel }
if ($upCode -ne 0) {
  Stop-Run 'O estúdio não subiu inteiro (veja acima). As chaves já estão gravadas: rode este arquivo de novo; se repetir, mande o log para o Claude.'
}
Write-Ok 'estúdio no ar'
$inAgents = Get-LinuxScriptOutput 'chaves-agentes.sh' $LinuxKeysInAgents @{ PROJECT = $ProjectRel }
$agentsChecked = $inAgents -notcontains 'SEM_AGENTS'
if (-not $agentsChecked) {
  Write-Attention 'Não consegui conferir as chaves dentro dos agentes. Veja em http://localhost:3000/saude (Chaves de API).'
} else {
  foreach ($key in $Keys) {
    if ($inAgents -contains "$($key.Name)=sim") { Write-Ok "$($key.Name): os agentes já estão usando" }
    elseif ($present[$key.Name]) { Write-Attention "$($key.Name) está no .env, mas os agentes não receberam. Rode este arquivo de novo." }
    else { Write-Info "$($key.Name): sem chave" }
  }
}

# ----------------------------------------------------------------- 6. Imagens de ponta a ponta
Write-Step 'Imagens: conferir a chave de dentro do estúdio (o mesmo caminho dos vídeos)'
# Lê a saída do script de imagens: linhas "#R NOME=valor" viram dados; o resto aparece na tela.
function Read-ImagesResult([object[]]$Lines) {
  $r = @{ Failed = $false; Models = -1; Current = ''; CurrentOk = $false; List = @(); Test = ''; File = ''; Desktop = '' }
  foreach ($line in $Lines) {
    $s = [string]$line
    if ($s -eq '#R FALHOU') { $r.Failed = $true; continue }
    if ($s -match '^#R ([A-Z_]+)=(.*)$') {
      $name = $Matches[1]
      $val = $Matches[2]
      switch ($name) {
        'MODELOS' { $r.Models = [int]$val }
        'ATUAL' { $r.Current = $val }
        'ATUAL_OK' { $r.CurrentOk = ($val -eq 'sim') }
        'LISTA' { $r.List += $val }
        'TESTE' { $r.Test = $val }
        'ARQUIVO' { $r.File = $val }
        'DESKTOP' { $r.Desktop = $val }
      }
      continue
    }
    Write-Info $s
  }
  if ($r.Models -lt 0) { $r.Failed = $true }
  return $r
}
$imagesOk = $false
$deskWsl = ConvertTo-WslPath $Desktop
if ($agentsChecked -and ($inAgents -notcontains 'GEMINI_API_KEY=sim')) {
  Write-Attention 'Os agentes estão sem a chave das imagens: as cenas vão usar a Biblioteca ou ficar só com o Zeca.'
  $script:Outcome['Imagens'] = 'sem chave nos agentes'
} else {
  Write-Info 'Listando os modelos de imagem que a chave enxerga (grátis)...'
  $img = Read-ImagesResult (Get-LinuxScriptOutput 'imagens.sh' $LinuxImages @{ PROJECT = $ProjectRel; TESTE = '0'; DESKDIR = $deskWsl })
  if ($img.Failed) {
    Write-Attention 'Não consegui listar os modelos de imagem (motivo acima).'
    Write-Info 'Rode este arquivo de novo depois de arrumar; se repetir, mande o log para o Claude.'
    $script:Outcome['Imagens'] = 'falhou ao listar os modelos (veja o log)'
  } elseif ($img.Models -eq 0) {
    Write-Attention 'A chave funciona, mas não enxerga nenhum modelo de imagem (Imagen/Gemini).'
    Write-Info 'Confira se a chave é da Gemini API (AI Studio) e se o projeto dela tem faturamento ativado (guia, seção 11.1).'
    $script:Outcome['Imagens'] = 'a chave não enxerga modelos de imagem'
  } elseif (-not $img.CurrentOk) {
    Write-Attention ('O modelo escolhido em Configurações ({0}) não aparece para esta chave.' -f $img.Current)
    Write-Info 'Em Configurações → Imagens, troque o modelo por um destes:'
    foreach ($m in $img.List) { Write-Info "  - $m" }
    $script:Outcome['Imagens'] = "modelo $($img.Current) indisponível para a chave (troque em Configurações)"
  } else {
    Write-Ok ('a chave enxerga {0} modelo(s) de imagem; o de Configurações ({1}) está disponível' -f $img.Models, $img.Current)
    $script:Outcome['Imagens'] = 'modelos listados (imagem de teste não gerada)'
    $imagesOk = $true
    Write-Info 'Listar é grátis; GERAR imagem também exige faturamento ativado no projeto da chave.'
    if (Read-YesNo 'Gerar 1 imagem de teste agora para conferir isso? (~R$ 0,12, entra no teto de gasto)' $true) {
      Write-Info 'Gerando (pode levar até 1 minuto)...'
      $test = Read-ImagesResult (Get-LinuxScriptOutput 'imagens-teste.sh' $LinuxImages @{ PROJECT = $ProjectRel; TESTE = '1'; DESKDIR = $deskWsl })
      if ($test.Test -eq 'ok') {
        Write-Ok 'imagem de teste gerada: a chave das imagens está funcionando de ponta a ponta'
        $script:Outcome['Imagens'] = 'imagem de teste gerada'
        if ($test.Desktop) {
          $pic = Join-Path $Desktop $test.Desktop
          Write-Ok "salva na Área de Trabalho: $($test.Desktop)"
          try { Start-Process $pic } catch { }
        }
      } else {
        $imagesOk = $false
        Write-Attention 'A imagem de teste NÃO saiu (motivo acima).'
        Write-Info 'O mais comum: faturamento não ativado no projeto da chave (AI Studio → "Set up billing"),'
        Write-Info 'ou o teto de gasto do dia já foi atingido (Configurações → Orçamento).'
        Open-Page 'https://aistudio.google.com/app/apikey'
        $script:Outcome['Imagens'] = 'modelos listados, mas a imagem de teste falhou (veja o log)'
      }
    }
  }
}

# ----------------------------------------------------------------- 7. Resumo e painel
Write-Step 'Resumo: como os próximos vídeos vão sair'
foreach ($name in $script:Outcome.Keys) { Write-Info ('{0}: {1}' -f $name, $script:Outcome[$name]) }
Write-Host ''
Write-Info 'Com o modo simulado LIGADO (Configurações), roteiro, voz de teste e imagens são de teste e nada custa.'
Write-Info 'Com o modo simulado DESLIGADO:'
if ($working['ANTHROPIC_API_KEY']) { Write-Ok 'roteiro escrito pelo Claude' }
else { Write-Attention 'sem uma chave do Claude que funcione: a produção para logo no começo, sem gastar' }
if ($working['GEMINI_API_KEY'] -and $imagesOk) { Write-Ok 'imagens novas geradas para as cenas (~R$ 0,12 cada, dentro do teto de gasto)' }
elseif ($working['GEMINI_API_KEY']) { Write-Attention 'imagens: a chave está no .env, mas o teste acima falhou; até arrumar, as cenas usam a Biblioteca ou só o Zeca' }
else { Write-Attention 'sem uma chave de imagens que funcione: as cenas usam a Biblioteca ou ficam só com o Zeca' }
if ($working['GOOGLE_TTS_API_KEY']) { Write-Ok 'voz do Google (dentro da cota grátis do mês)' }
else { Write-Attention 'sem uma chave da voz que funcione: com a voz do Google escolhida, a produção para no começo' }
Write-Info 'Tudo continua passando pela sua Aprovação: nada vai para o YouTube sozinho.'
Write-Host ''
Write-Info 'Na tela Produção:'
Write-Info '  - vídeo que FALHOU por falta de chave: "Tentar de novo";'
Write-Info '  - vídeo que saiu sem imagens novas (ainda não aprovado): "Produzir de novo" refaz com as chaves de agora.'
Start-Process 'http://localhost:3000/producao'
Write-Ok 'Tela Produção aberta: http://localhost:3000/producao'
Write-Host ''
Write-Info "Log desta execução: $LogFile"
try { Stop-Transcript | Out-Null } catch { }
