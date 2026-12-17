#!/usr/bin/env pwsh
<#
Tests the macOS / Linux install and the hooks of the AI Helper in a Linux container, without a Mac: builds the install zip
the way a user gets it, unpacks it as a normal user in a PowerShell 7 container, runs its launcher, then runs every installed
hook command with the empty environment of an agent started from Finder / the Dock, drives the USB transport against a
fake semaphore on a pseudo-terminal, runs the uninstall in sandbox homes (only our hooks go) and install-webhook against a
fake WiFi semaphore (a small HTTP server). Details of the steps: tools/unix-test/run-all.ps1.

  VS Code task: "AI Helper: test Unix install + hooks in Docker (macOS zip)"   (and "... (Linux zip)")
  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\test-unix-hooks.ps1 [-Platform mac|linux] [-Zip <file>] [-PwshImage <image>] [-Keep]
  pwsh -NoProfile -File ai-helper/tools/test-unix-hooks.ps1

  -Platform   which zip to test: mac (default; the .command launchers) or linux
  -Zip        test this zip instead of building a fresh one (its name does not matter)
  -PwshImage  base image with PowerShell 7, e.g. mcr.microsoft.com/powershell:7.4-ubuntu-22.04 (default: :latest)
  -Keep       do not remove the container afterwards (open it in the Docker extension, or: docker logs <name>)
  -StartDocker  when the daemon does not answer, start Docker Desktop (Windows, macOS) and wait up to 3 minutes for it

Needs the docker command and a running Docker daemon in Linux-container mode: Docker Desktop (with the VS Code Docker extension
the image and the container show up in its panels), or any daemon that `docker context` points at. Nothing is bind-mounted: the
test files are baked into the image (tools/unix-test/Dockerfile, built here and cached) and the zip is copied in with docker cp,
so it also works when VS Code runs in a Dev Container / over SSH, or the daemon is remote.
What it cannot show: how a real macOS lists the board in ioreg, and what opening the port does to a real ESP32-C3. The
macOS code path runs here against a sample ioreg tree and a pseudo-terminal; check the real thing once on a Mac.
Exit code: 0 = every step passed, 1 = a step failed, 2 = Docker is not usable (nothing was tested).
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [ValidateSet('mac', 'linux')][string]$Platform = 'mac',
  [string]$Zip,
  [string]$PwshImage = 'mcr.microsoft.com/powershell:latest',
  [switch]$Keep,
  [switch]$StartDocker
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$testDir = Join-Path $here 'unix-test'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows

function Stop-Setup([string]$message) {
  Write-Host $message
  exit 2
}

# ---- Docker is there and runs Linux containers ----------------------------------------------------------------------
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
  Stop-Setup 'The docker command was not found. Install Docker Desktop (https://www.docker.com/products/docker-desktop) and, for VS Code, the Docker extension (ms-azuretools.vscode-docker).'
}
# $null when the daemon does not answer. "docker info" exits 0 even then (it prints an error and the template with empty fields),
# so the exit code says nothing: an empty server version does.
function Get-DockerDaemon {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { $text = [string](& docker info --format '{{.ServerVersion}}|{{.OSType}}' 2>$null) } finally { $ErrorActionPreference = $old }
  $p = $text.Trim().Split('|')
  if ($p.Count -lt 2 -or -not $p[0]) { return $null }
  return @{ version = $p[0]; os = $p[1] }
}
$daemon = Get-DockerDaemon
if (-not $daemon -and $StartDocker) {
  $launched = $false
  if ($onWindows) {
    $exe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
    if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe; $launched = $true }
  } elseif (Test-Path -LiteralPath '/Applications/Docker.app') { & open -a Docker; $launched = $true }
  if ($launched) {
    Write-Host 'Starting Docker Desktop, waiting for the daemon (up to 3 minutes) ...'
    for ($i = 0; $i -lt 36 -and -not $daemon; $i++) { Start-Sleep -Seconds 5; $daemon = Get-DockerDaemon }
  }
}
if (-not $daemon) {
  Stop-Setup 'The Docker daemon does not answer. Start Docker Desktop (or the daemon your docker context points at), wait until it says "running", and run this again (or add -StartDocker).'
}
if ($daemon.os -ne 'linux') {
  Stop-Setup "Docker is in $($daemon.os) container mode. Switch it to Linux containers (Docker Desktop tray icon > Switch to Linux containers)."
}
Write-Host "Docker $($daemon.version) (Linux containers)"

# ---- the zip under test ----------------------------------------------------------------------------------------------
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ai-helper-unix-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$name = $null
$exit = 1
try {
  if ($Zip) {
    if (-not (Test-Path -LiteralPath $Zip)) { Stop-Setup "The zip $Zip does not exist." }
    $zipPath = (Resolve-Path -LiteralPath $Zip).Path
  } else {
    New-Item -ItemType Directory -Force -Path $scratch | Out-Null
    Write-Host "Building ai-helper-$Platform.zip ..."
    $psHost = (Get-Process -Id $PID).Path
    $psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }
    & $psHost @psArgs (Join-Path $here 'make-installer-zips.ps1') -Platform $Platform -OutDir $scratch | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'make-installer-zips.ps1 failed.' }
    $zipPath = Join-Path $scratch "ai-helper-$Platform.zip"
    if (-not (Test-Path -LiteralPath $zipPath)) { throw "make-installer-zips.ps1 did not write $zipPath" }
  }

  # ---- the image (cached after the first run; the test files are in it) -------------------------------------------
  $imageTag = ($PwshImage -split ':')[-1] -replace '[^A-Za-z0-9_.-]', '-'
  if (-not $imageTag -or $PwshImage -notmatch ':') { $imageTag = 'latest' }
  $image = "ai-helper-unix-test:$imageTag"
  Write-Host "Building the test image $image (base $PwshImage; a few seconds when cached, a minute the first time) ..."
  & docker build --build-arg "PWSH_IMAGE=$PwshImage" -t $image $testDir
  if ($LASTEXITCODE -ne 0) { throw "docker build failed (exit $LASTEXITCODE). Is the base image reachable: docker pull $PwshImage ?" }

  # ---- run: create, copy the zip in, start attached -----------------------------------------------------------------
  $name = 'ai-helper-unix-test-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
  & docker create --name $name --label ai-helper.test=unix-hooks $image -Platform $Platform | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "docker create failed (exit $LASTEXITCODE)." }
  & docker cp $zipPath "${name}:/in/ai-helper-$Platform.zip"
  if ($LASTEXITCODE -ne 0) { throw "docker cp failed (exit $LASTEXITCODE)." }

  Write-Host ''
  Write-Host "Running container $name ..."
  Write-Host ''
  & docker start -a $name
  $exit = [int](& docker inspect -f '{{.State.ExitCode}}' $name)
} catch {
  Write-Host ('ERROR: ' + $_.Exception.Message)
  $exit = 2
} finally {
  if ($name) {
    if ($Keep) { Write-Host "Container kept: $name  (docker logs $name ; remove with: docker rm $name)" }
    else {
      $ErrorActionPreference = 'Continue'      # Windows PowerShell 5.1 turns a native command's stderr into an error otherwise
      & docker rm -f $name 2>&1 | Out-Null
    }
  }
  if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
if ($exit -eq 0) { Write-Host 'Unix hook test: PASSED' }
elseif ($exit -eq 1) { Write-Host 'Unix hook test: FAILED (see the FAIL lines above)' }
else { Write-Host 'Unix hook test: NOT RUN (see the error above)' }
exit $exit
