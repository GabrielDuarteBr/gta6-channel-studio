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
#  Radar Neon — colocar as chaves de API no .env (sem voltar a versão do projeto)
#  1. confere Ubuntu, projeto e Docker Desktop (liga o Docker se estiver fechado)
#  2. traz os commits novos da branch abaixo (a mesma do atualizar-radar-neon.bat)
#  3. mostra quais chaves já estão no .env e pede as que faltam (ou as que você quer trocar):
#     Claude (roteiro), imagens (Gemini API), voz do Google e YouTube Data API.
#     Cada chave é digitada SEM aparecer na tela, testada na API e gravada só no .env
#     (que fica no seu computador, fora do Git). O log pausa enquanto você digita.
#  4. sobe o estúdio com as chaves novas e confere que os agentes receberam cada uma
#  5. abre a tela Produção (lá, "Tentar de novo" no vídeo que falhou)
#  Pré-requisito: o instalar-radar-neon.bat já ter rodado uma vez (Fase 0).
#  Não use os rodar-fase-N.bat antigos para isso: eles voltam o projeto para a versão daquela fase.
#  Nada vai para o YouTube: as chaves só ficam no .env do seu computador.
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

$Utf8NoBom = New-Object System.Text.UTF8Encoding $false
$DockerDesktopExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
$DockerCli = Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin\docker.exe'

$TotalSteps = 6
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

# Testa uma chave lida da entrada padrão e imprime só o resultado (ok, invalida...).
# Todas as conferências só LISTAM (modelos, vozes, um canal): não geram nada e não custam.
$LinuxKeyCheck = @'
#!/usr/bin/env bash
kind=@@KIND@@
IFS= read -r key || true
key=$(printf '%s' "$key" | tr -d '\r')
case "$key" in ''|*[!A-Za-z0-9_-]*) echo invalida; exit 0 ;; esac
body=$(mktemp)
trap 'rm -f "$body"' EXIT
# A chave vai para o curl pela entrada padrão (-K -), nunca como argumento.
case "$kind" in
  anthropic)
    cfg=$(printf 'url = "https://api.anthropic.com/v1/models?limit=1"\nheader = "x-api-key: %s"\nheader = "anthropic-version: 2023-06-01"\n' "$key") ;;
  tts)
    cfg=$(printf 'url = "https://texttospeech.googleapis.com/v1/voices?languageCode=pt-BR"\nheader = "x-goog-api-key: %s"\n' "$key") ;;
  youtube)
    cfg=$(printf 'url = "https://www.googleapis.com/youtube/v3/channels?part=id&forHandle=%%40RockstarGames&key=%s"\n' "$key") ;;
  *)
    cfg=$(printf 'url = "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1"\nheader = "x-goog-api-key: %s"\n' "$key") ;;
esac
code=$(printf '%s\n' "$cfg" | curl -sS -m 20 -o "$body" -w '%{http_code}' -K - 2>/dev/null) || code=000
reason=$(python3 -c '
import json, sys
try:
    err = json.load(open(sys.argv[1])).get("error") or {}
except Exception:
    sys.exit(0)
reason = ""
if isinstance(err, dict):
    errors = err.get("errors") or []
    if errors and isinstance(errors[0], dict):
        reason = errors[0].get("reason", "")
    for detail in err.get("details") or []:
        if not reason and isinstance(detail, dict):
            reason = detail.get("reason", "")
    reason = reason or err.get("status", "") or err.get("type", "")
    if "credit balance" in str(err.get("message", "")).lower():
        reason = "billing"
print(reason)
' "$body" 2>/dev/null)
case "$code" in
  200) echo ok ;;
  000) echo sem-rede ;;
  401) echo invalida ;;
  429) echo cota ;;
  400|403)
    case "$reason" in
      *keyInvalid*|*API_KEY_INVALID*|*badRequest*|*authentication_error*) echo invalida ;;
      *accessNotConfigured*|*SERVICE_DISABLED*) echo api-desativada ;;
      *BILLING*|*billing*) echo faturamento ;;
      *quotaExceeded*|*dailyLimitExceeded*|*RATE_LIMIT*) echo cota ;;
      *) echo "restrita ${reason:-HTTP $code}" ;;
    esac ;;
  *) echo "erro HTTP $code${reason:+ ($reason)}" ;;
esac
'@

# Grava NOME=valor no .env (permissão 600). O valor chega pela entrada padrão e nunca é impresso.
$LinuxSetKey = @'
#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/"@@PROJECT@@ || { echo sem-projeto; exit 0; }
name=@@NAME@@
IFS= read -r value || true
value=$(printf '%s' "$value" | tr -d '\r')
case "$value" in ''|*[!A-Za-z0-9_-]*) echo invalida; exit 0 ;; esac
if [ ! -f .env ]; then echo sem-env; exit 0; fi
printf '%s' "$value" | python3 -c '
import os, sys
name, value = sys.argv[1], sys.stdin.read()
with open(".env", encoding="utf-8") as f:
    lines = f.read().splitlines()
out, done = [], False
for line in lines:
    if line.startswith(name + "="):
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
' "$name" && echo ok || echo erro
'@

# ----------------------------------------------------------------- chaves
$AnthropicPattern = '^sk-ant-[A-Za-z0-9_-]{20,}$'
$GooglePattern = '^AIza[0-9A-Za-z_-]{35}$'
$Keys = @(
  @{
    Name = 'ANTHROPIC_API_KEY'; Kind = 'anthropic'; Pattern = $AnthropicPattern; Prefix = 'sk-ant-'
    Label = 'chave da Anthropic (Claude)'
    Title = 'Claude: escreve o roteiro, revisa o vídeo, traduz a Pauta e responde no Comando'
    Info = @(
      'Sem ela, com o modo simulado desligado, a produção para logo no começo (sem gastar nada).',
      'Onde pegar: console.anthropic.com → API Keys → Create Key (guia, seção 9.3). A conta precisa de créditos.',
      'Recomendado: em Billing/Limits, ponha um limite mensal também do lado da Anthropic.'
    )
    Url = 'https://console.anthropic.com'
    Api = ''
    Section = '9.3'
  },
  @{
    Name = 'GEMINI_API_KEY'; Kind = 'gemini'; Pattern = $GooglePattern; Prefix = 'AIza'
    Label = 'chave do Google (Gemini API)'
    Title = 'Imagens das cenas (Google Gemini API / Imagen)'
    Info = @(
      'Sem ela o vídeo sai, mas as cenas usam só as imagens da Biblioteca ou ficam só com o Zeca.',
      'Preço aproximado: Imagen 4 Fast ~R$ 0,12 por imagem; o estúdio respeita o teto de gasto.',
      'Onde pegar (guia, seção 11.1): ative a "Generative Language API" e crie uma chave restrita a ela.'
    )
    Url = 'https://console.cloud.google.com/apis/library/generativelanguage.googleapis.com'
    Api = 'Generative Language API'
    Section = '11.1'
  },
  @{
    Name = 'GOOGLE_TTS_API_KEY'; Kind = 'tts'; Pattern = $GooglePattern; Prefix = 'AIza'
    Label = 'chave do Google (Text-to-Speech)'
    Title = 'Voz do Zeca (Google Chirp 3 HD)'
    Info = @(
      'Sem ela, com a voz do Google escolhida em Configurações, a produção para no começo (ou use a voz de teste, robótica).',
      'Cota grátis de 1 milhão de caracteres por mês; o estúdio para em 95% e não paga sem você liberar.',
      'Onde pegar (guia, seção 10.1): ative a "Cloud Text-to-Speech API" e crie uma chave restrita a ela.'
    )
    Url = 'https://console.cloud.google.com/apis/library/texttospeech.googleapis.com'
    Api = 'Cloud Text-to-Speech API'
    Section = '10.1'
  },
  @{
    Name = 'YOUTUBE_API_KEY'; Kind = 'youtube'; Pattern = $GooglePattern; Prefix = 'AIza'
    Label = 'chave da YouTube Data API'
    Title = 'YouTube Data API: pesquisa (só metadados, nunca baixa vídeo) e Caçador de parceiros'
    Info = @(
      'Grátis (cota diária do Google). Sem ela a Pauta usa só os sites e feeds.',
      'Onde pegar (guia, seção 9.2): ative a "YouTube Data API v3" e crie uma chave restrita a ela.'
    )
    Url = 'https://console.cloud.google.com/apis/library/youtube.googleapis.com'
    Api = 'YouTube Data API v3'
    Section = '9.2'
  }
)

# Pede uma chave (sem mostrar na tela), confere o formato, testa na API e grava no .env.
function Set-ApiKey([hashtable]$Key) {
  for ($try = 1; $try -le 3; $try++) {
    $value = Read-Secret "Cole a $($Key.Label) e aperte Enter (só Enter = pular)"
    if ($null -eq $value) { $value = '' }
    $value = $value.Trim()
    if ($value -eq '') { Write-Info 'pulado'; return $false }
    if ($value -notmatch $Key.Pattern) {
      $value = $null
      Write-Attention "Isso não parece uma $($Key.Label) (ela começa com $($Key.Prefix)). Confira se copiou inteira."
      continue
    }
    Write-Info 'Testando a chave (só lista, não gera nada e não custa)...'
    $result = [string](Get-LinuxScriptOutputWithSecret 'testar-chave.sh' $LinuxKeyCheck @{ KIND = $Key.Kind } $value | Select-Object -Last 1)
    $save = $false
    switch -Wildcard ($result) {
      'ok' { Write-Ok 'chave aceita'; $save = $true }
      'cota' { Write-Ok 'chave aceita (a cota de hoje está no limite; ela volta amanhã)'; $save = $true }
      'sem-rede' { Write-Attention 'Não consegui testar agora (internet?). Vou gravar assim mesmo.'; $save = $true }
      'invalida' { Write-Attention 'A chave foi recusada: ela não existe ou foi copiada pela metade.' }
      'api-desativada' { Write-Attention "A chave existe, mas a $($Key.Api) não está ATIVADA no projeto do Google Cloud (guia, seção $($Key.Section))." }
      'faturamento' {
        if ($Key.Kind -eq 'anthropic') { Write-Attention 'A conta da Anthropic está sem créditos (console.anthropic.com → Billing).' }
        else { Write-Attention 'O faturamento do projeto no Google Cloud não está ativado (guia, seção 10.1, passo 2).' }
      }
      'restrita*' {
        if ($Key.Api) { Write-Attention "A chave foi recusada por uma restrição ($result). Ela precisa liberar a $($Key.Api) (guia, seção $($Key.Section))." }
        else { Write-Attention "A chave foi recusada ($result). Confira em console.anthropic.com se ela está ativa." }
      }
      default { Write-Attention "Resposta inesperada ao testar: $result. Vou gravar assim mesmo; a tela Saúde mostra se ficou configurada."; $save = $true }
    }
    if (-not $save) {
      $value = $null
      if (-not (Read-YesNo 'Tentar outra chave?' $true)) { return $false }
      continue
    }
    $saved = [string](Get-LinuxScriptOutputWithSecret 'gravar-chave.sh' $LinuxSetKey @{ PROJECT = $ProjectRel; NAME = $Key.Name } $value | Select-Object -Last 1)
    $value = $null
    if ($saved -eq 'ok') { Write-Ok "$($Key.Name) gravada no .env (só no seu computador)"; return $true }
    Write-Attention "Não consegui gravar a chave no .env ($saved)."
    return $false
  }
  return $false
}

# =============================================================================
Clear-Host
Write-Host ''
Write-Host '  RADAR NEON — configurar as chaves de API' -ForegroundColor Magenta
Write-Host '  Claude (roteiro), imagens, voz do Zeca e YouTube. As chaves ficam só no .env do seu computador.'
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
Write-Step 'Chaves de API (ficam só no .env, fora do Git)'
# As chaves não vão para o log: a gravação do log pausa durante este passo.
try { Stop-Transcript | Out-Null } catch { }
$status = Get-LinuxScriptOutput 'status-chaves.sh' $LinuxKeyStatus @{ PROJECT = $ProjectRel }
if ($status -contains 'SEM_ENV') {
  try { Start-Transcript -Path $LogFile -Append | Out-Null } catch { }
  Stop-Run 'O .env não existe. Rode o instalar-radar-neon.bat.'
}
Write-Info 'Nunca cole uma chave no chat do Claude nem em outro lugar: só aqui (ela não aparece na tela).'
Write-Info 'Para colar: botão direito do mouse ou Ctrl+V, depois Enter.'
$changed = @()
$present = @{}
foreach ($key in $Keys) {
  Write-Host ''
  Write-Host "  > $($key.Title)" -ForegroundColor Cyan
  $isSet = $status -contains "$($key.Name)=definida"
  if ($isSet) {
    Write-Ok "$($key.Name) já está no .env"
    if (Read-YesNo 'Trocar por outra chave?' $false) {
      if (Set-ApiKey $key) { $changed += $key.Name }
    }
  } else {
    Write-Attention "$($key.Name) não está no .env"
    foreach ($line in $key.Info) { Write-Info $line }
    if (Read-YesNo 'Configurar esta chave agora?' $true) {
      if (Read-YesNo 'Abrir a página para pegar a chave no navegador?' $true) { Start-Process $key.Url }
      if (Set-ApiKey $key) { $changed += $key.Name; $isSet = $true }
    } else {
      Write-Info 'pulado'
    }
  }
  $present[$key.Name] = $isSet
}
try { Start-Transcript -Path $LogFile -Append | Out-Null } catch { }
if ($changed.Count -gt 0) { Write-Ok ("gravadas agora: {0}" -f ($changed -join ', ')) }
else { Write-Info 'Nenhuma chave nova.' }

# ----------------------------------------------------------------- 5. Subir com as chaves
Write-Step 'Subindo o estúdio com as chaves'
$upCode = Invoke-LinuxScript -Name 'subir.sh' -Content $LinuxUp -Values @{ PROJECT = $ProjectRel }
if ($upCode -ne 0) {
  Stop-Run 'O estúdio não subiu inteiro (veja acima). As chaves já estão gravadas: rode este arquivo de novo; se repetir, mande o log para o Claude.'
}
Write-Ok 'estúdio no ar'
$inAgents = Get-LinuxScriptOutput 'chaves-agentes.sh' $LinuxKeysInAgents @{ PROJECT = $ProjectRel }
if ($inAgents -contains 'SEM_AGENTS') {
  Write-Attention 'Não consegui conferir as chaves dentro dos agentes. Veja em http://localhost:3000/saude (Chaves de API).'
} else {
  foreach ($key in $Keys) {
    if ($inAgents -contains "$($key.Name)=sim") { Write-Ok "$($key.Name): os agentes já estão usando" }
    elseif ($present[$key.Name]) { Write-Attention "$($key.Name) está no .env, mas os agentes não receberam. Rode este arquivo de novo." }
    else { Write-Info "$($key.Name): sem chave" }
  }
}

# ----------------------------------------------------------------- 6. Resumo e painel
Write-Step 'Como os próximos vídeos vão sair'
Write-Info 'Com o modo simulado LIGADO (Configurações), roteiro e imagens são de teste e nada custa.'
Write-Info 'Com o modo simulado DESLIGADO:'
if ($present['ANTHROPIC_API_KEY']) { Write-Ok 'roteiro escrito pelo Claude' }
else { Write-Attention 'sem a chave do Claude: a produção para logo no começo, sem gastar' }
if ($present['GEMINI_API_KEY']) { Write-Ok 'imagens novas geradas para as cenas (~R$ 0,12 cada, dentro do teto de gasto)' }
else { Write-Attention 'sem a chave das imagens: as cenas usam a Biblioteca ou ficam só com o Zeca' }
if ($present['GOOGLE_TTS_API_KEY']) { Write-Ok 'voz do Google (dentro da cota grátis do mês)' }
else { Write-Attention 'sem a chave da voz: com a voz do Google escolhida, a produção para no começo' }
Write-Info 'Tudo continua passando pela sua Aprovação: nada vai para o YouTube sozinho.'
Write-Info 'Vídeo que falhou por falta de chave: na tela Produção, clique em "Tentar de novo".'
Start-Process 'http://localhost:3000/producao'
Write-Ok 'Tela Produção aberta: http://localhost:3000/producao'
Write-Host ''
Write-Info "Log desta execução: $LogFile"
try { Stop-Transcript | Out-Null } catch { }
