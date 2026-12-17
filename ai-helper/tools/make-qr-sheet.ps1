#!/usr/bin/env pwsh
<#
Makes the printable QR codes of the AI Helper install links: one A4 sheet with four cards (the README, and the newest zip for
Windows, macOS and Linux), plus each code as an SVG. The files go to ai-helper/qr/ and are committed, so a clone has them; run
this again only when a link changes (another repo, another release tag, another README section) or a card text changes
(each card also says which launcher to run for the USB semaphore: install-usb.bat, .command or .ps1; the texts are in $cards).

  VS Code task: "AI Helper: regenerate QR codes (README + win/mac/linux zips)"
  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\make-qr-sheet.ps1 [-OutDir <folder>] [-Repo owner/name] [-Tag <tag>] [-Branch master] [-Pdf | -NoPdf]
  pwsh -NoProfile -File ai-helper/tools/make-qr-sheet.ps1 -Check

What the codes point to (https://github.com/<owner>/<repo>/...):
  README   blob/<branch>/ai-helper/README.md#install-on-another-computer-zips
  zips     releases/download/<tag>/ai-helper-win.zip, -mac.zip, -linux.zip
The tag form is used, not releases/latest: it never changes, whatever other releases are published later. The workflow
.github/workflows/ai-helper-installers.yml keeps that tag (RELEASE_TAG there is where the tag is read from) and replaces the
zips under it after every merge to master, so the printed codes always give the newest build.
<owner>/<repo> comes from the git remote "origin" (or -Repo); the encoder is qr-code.ps1 (no module, no internet needed).

Files (ai-helper/qr/): ai-helper-qr-sheet.html (the sheet, prints on A4), ai-helper-qr-sheet.pdf (the same, for printing without
a browser), qr-readme.svg, qr-windows.svg, qr-macos.svg, qr-linux.svg. The PDF is made with a Chromium browser that is already
on the machine (Edge, Chrome, Chromium; headless, nothing is sent anywhere) when the sheet changed or the PDF is missing; -Pdf
makes it again, -NoPdf skips it (then print the .html: A4, margins as they are). Running it without changes touches nothing.
  -Check    changes nothing: lists the files that differ from what the current settings would produce (the PDF is not compared:
            it carries a time stamp); exit 1 = out of date, 0 = up to date
Works on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [string]$OutDir,
  [string]$Repo,
  [string]$Tag,
  [string]$Branch = 'master',
  [switch]$Pdf,
  [switch]$NoPdf,
  [switch]$Check
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot                 # ...\ai-helper
$repoRoot = Split-Path -Parent $root
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
if (-not $OutDir) { $OutDir = Join-Path $root 'qr' }
. (Join-Path $PSScriptRoot 'qr-code.ps1')

# ---- where the links point ----------------------------------------------------------------------------------------------
if (-not $Repo) {
  $remote = ''
  try { $remote = [string](& git -C $repoRoot config --get remote.origin.url 2>$null) } catch {}
  if ($remote -match 'github\.com[:/]+([^/\s]+)/([^/\s]+?)(\.git)?/?\s*$') { $Repo = "$($Matches[1])/$($Matches[2])" }
}
if ($Repo -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') { throw 'Cannot tell the GitHub repository (git remote "origin" is not a github.com address). Give it: -Repo owner/name' }
if (-not $Tag) {
  $workflow = Join-Path (Join-Path $repoRoot '.github/workflows') 'ai-helper-installers.yml'
  if (Test-Path -LiteralPath $workflow) { $Tag = [regex]::Match([IO.File]::ReadAllText($workflow), '(?m)^\s*RELEASE_TAG:\s*(\S+)').Groups[1].Value }
  if (-not $Tag) { $Tag = 'ai-helper-latest' }
}
if ($Tag -notmatch '^[A-Za-z0-9._-]+$') { throw "Not a usable release tag: $Tag" }
$readme = [IO.File]::ReadAllText((Join-Path $root 'README.md'))
if ($readme -notmatch '(?m)^###\s+Install on another computer \(zips\)\s*$') { throw 'ai-helper/README.md has no section "Install on another computer (zips)": the README code would not scroll to it. Fix the anchor in this script or restore the section.' }

$base = "https://github.com/$Repo"
$cards = @(
  @{ key = 'readme'; title = 'Start here: README'; what = 'Install, uninstall, MQTT and WiFi setup, which zip to take'; step = 'Your hardware is a USB device, so run <b>install-usb.bat</b> (Windows), <b>install-usb.command</b> (macOS) or <b>install-usb.ps1</b> (Linux).'; url = "$base/blob/$Branch/ai-helper/README.md#install-on-another-computer-zips" },
  @{ key = 'windows'; title = 'Windows'; what = 'ai-helper-win.zip &middot; Windows 10/11, nothing to install'; step = 'Your hardware is a USB device, so unzip and run <b>install-usb.bat</b>.'; url = "$base/releases/download/$Tag/ai-helper-win.zip" },
  @{ key = 'macos'; title = 'macOS'; what = 'ai-helper-mac.zip &middot; needs PowerShell 7 <span class="nb">(brew install --cask powershell)</span>'; step = 'Your hardware is a USB device, so unzip and run <b>install-usb.command</b>.'; url = "$base/releases/download/$Tag/ai-helper-mac.zip" },
  @{ key = 'linux'; title = 'Linux'; what = 'ai-helper-linux.zip &middot; needs PowerShell 7'; step = 'Your hardware is a USB device, so unzip and run <b>install-usb.ps1</b> <span class="nb">(pwsh -NoProfile -File tools/install-usb.ps1)</span>.'; url = "$base/releases/download/$Tag/ai-helper-linux.zip" }
)

# ---- the files ------------------------------------------------------------------------------------------------------------
$template = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<title>AI Helper installers - QR codes</title>
<style>
  @page { size: A4 portrait; margin: 8mm; }
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; background: #fff; color: #000; font-family: "Segoe UI", Arial, Helvetica, sans-serif; }
  header { height: 14mm; text-align: center; }
  header h1 { margin: 0; font-size: 17pt; }
  header p { margin: 1mm 0 0; font-size: 9pt; color: #333; }
  .grid { display: grid; grid-template-columns: 1fr 1fr; grid-auto-rows: 126mm; gap: 0; }
  .card { border: 0.4mm dashed #888; padding: 6mm 5mm 4mm; text-align: center; display: flex; flex-direction: column; align-items: center; }
  .card h2 { margin: 0 0 1.5mm; font-size: 20pt; }
  .qr { width: 70mm; height: 70mm; }
  .qr svg { width: 100%; height: 100%; display: block; }
  .what { margin: 2.5mm 0 1.5mm; font-size: 10.5pt; min-height: 9mm; }
  .step { margin: 0 0 2mm; font-size: 10pt; line-height: 1.25; }
  .step b { white-space: nowrap; }
  .nb { white-space: nowrap; }
  .url { margin: 0; font-family: Consolas, "Courier New", monospace; font-size: 7pt; color: #333; word-break: break-all; }
  footer { margin-top: 1mm; text-align: center; font-size: 8pt; color: #444; }
</style></head>
<body>
<header><h1>AI Helper &ndash; install packages</h1><p>Scan with the phone camera. The links never change: they always give the newest build.</p></header>
<div class="grid">
@@CARDS@@
</div>
<footer>github.com/@@REPO@@ &middot; tag @@TAG@@ &middot; cut along the dashed lines</footer>
</body></html>
'@

$files = [ordered]@{}
$cardHtml = New-Object System.Collections.Generic.List[string]
foreach ($c in $cards) {
  $qr = New-QrMatrix $c.url
  $c.version = $qr.Version
  $files["qr-$($c.key).svg"] = (ConvertTo-QrSvg $qr -Standalone) + "`n"
  $cardHtml.Add('<section class="card"><h2>' + [Net.WebUtility]::HtmlEncode($c.title) + '</h2><div class="qr">' + (ConvertTo-QrSvg $qr) + '</div><p class="what">' + $c.what + '</p><p class="step">' + $c.step + '</p><p class="url">' + [Net.WebUtility]::HtmlEncode($c.url) + '</p></section>')
}
$html = $template.Replace('@@CARDS@@', ($cardHtml -join "`n")).Replace('@@REPO@@', [Net.WebUtility]::HtmlEncode($Repo)).Replace('@@TAG@@', [Net.WebUtility]::HtmlEncode($Tag))
$files['ai-helper-qr-sheet.html'] = ($html -replace "`r`n", "`n").TrimEnd() + "`n"

function Get-NormalizedText([string]$path) { return ([IO.File]::ReadAllText($path) -replace "`r`n", "`n") }

# ---- -Check: compare, change nothing ------------------------------------------------------------------------------------------
if ($Check) {
  $stale = @()
  foreach ($name in $files.Keys) {
    $p = Join-Path $OutDir $name
    if (-not (Test-Path -LiteralPath $p)) { $stale += "$name (missing)" }
    elseif ((Get-NormalizedText $p) -cne $files[$name]) { $stale += "$name (differs)" }
  }
  if (-not (Test-Path -LiteralPath (Join-Path $OutDir 'ai-helper-qr-sheet.pdf'))) { $stale += 'ai-helper-qr-sheet.pdf (missing)' }
  Write-Host "QR codes for $base (tag $Tag), folder $OutDir"
  if ($stale.Count -eq 0) { Write-Host 'Up to date.'; exit 0 }
  foreach ($s in $stale) { Write-Host "  out of date: $s" }
  Write-Host 'Run make-qr-sheet.ps1 (VS Code task "AI Helper: regenerate QR codes") and commit the files.'
  exit 1
}

# ---- write ----------------------------------------------------------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$htmlChanged = $false
foreach ($name in $files.Keys) {
  $p = Join-Path $OutDir $name
  if ((Test-Path -LiteralPath $p) -and ((Get-NormalizedText $p) -ceq $files[$name])) { Write-Host "  unchanged  $name"; continue }
  [IO.File]::WriteAllText($p, $files[$name], $utf8NoBom)
  Write-Host "  written    $name"
  if ($name -like '*.html') { $htmlChanged = $true }
}

# ---- the PDF -----------------------------------------------------------------------------------------------------------------------
function Find-Browser {
  $candidates = @()
  if ($onWindows) {
    foreach ($pf in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, $env:LOCALAPPDATA)) {
      if (-not $pf) { continue }
      $candidates += (Join-Path $pf 'Microsoft\Edge\Application\msedge.exe')
      $candidates += (Join-Path $pf 'Google\Chrome\Application\chrome.exe')
    }
  } elseif ($IsMacOS) {
    $candidates += '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge', '/Applications/Chromium.app/Contents/MacOS/Chromium'
  } else {
    foreach ($n in 'google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser', 'microsoft-edge') {
      $cmd = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($cmd) { $candidates += [string]$cmd.Source }
    }
  }
  foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
  return $null
}

$pdfPath = Join-Path $OutDir 'ai-helper-qr-sheet.pdf'
$needPdf = (-not $NoPdf) -and ($Pdf -or $htmlChanged -or -not (Test-Path -LiteralPath $pdfPath))
if (-not $needPdf) {
  if ($NoPdf) { Write-Host '  skipped    ai-helper-qr-sheet.pdf (-NoPdf)' } else { Write-Host '  unchanged  ai-helper-qr-sheet.pdf' }
} else {
  $browser = Find-Browser
  if (-not $browser) {
    Write-Host '  NOT made   ai-helper-qr-sheet.pdf: no Edge, Chrome or Chromium found. Open ai-helper-qr-sheet.html in a browser and print it (A4).'
  } else {
    $work = Join-Path ([IO.Path]::GetTempPath()) ('ai-helper-qr-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    try {
      $tmpPdf = Join-Path $work 'sheet.pdf'
      $url = ([Uri](Join-Path $OutDir 'ai-helper-qr-sheet.html')).AbsoluteUri
      $browserArgs = @('--headless=new', '--disable-gpu', '--no-first-run', '--no-pdf-header-footer', "--user-data-dir=$(Join-Path $work 'profile')", "--print-to-pdf=$tmpPdf", $url)
      if ($onWindows) {
        $line = ($browserArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
        $proc = Start-Process -FilePath $browser -ArgumentList $line -PassThru -WindowStyle Hidden
        [void]$proc.WaitForExit(90000)
      } else {
        & $browser @browserArgs *> $null
      }
      for ($i = 0; $i -lt 100 -and -not (Test-Path -LiteralPath $tmpPdf); $i++) { Start-Sleep -Milliseconds 200 }
      if (-not (Test-Path -LiteralPath $tmpPdf)) {
        Write-Host "  NOT made   ai-helper-qr-sheet.pdf: $browser printed nothing. Open ai-helper-qr-sheet.html in a browser and print it (A4)."
      } else {
        $pages = [regex]::Matches([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($tmpPdf)), '/Type\s*/Page[^s]').Count
        Copy-Item -LiteralPath $tmpPdf -Destination $pdfPath -Force
        Write-Host "  written    ai-helper-qr-sheet.pdf ($pages page$(if ($pages -ne 1) { 's: expected 1, check the layout' }), made with $(Split-Path -Leaf $browser))"
      }
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

Write-Host ''
Write-Host "Codes for $Repo (tag $Tag):"
foreach ($c in $cards) { Write-Host ('  {0,-20} QR version {1}  {2}' -f $c.title, $c.version, $c.url) }
Write-Host "Print $(Join-Path $OutDir 'ai-helper-qr-sheet.pdf') on A4 (or the .html from a browser); cut along the dashed lines for single cards."
exit 0
