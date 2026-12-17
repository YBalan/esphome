#!/usr/bin/env pwsh
<#
Removes the GPS location from the photos and videos in this repository, without touching a pixel. A phone writes the
latitude and longitude of the place into every photo and video; in a public repository that is the address of the room.

  VS Code tasks: "AI Helper: strip GPS location from photos and videos" and "... check (no changes)"
  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\strip-photo-gps.ps1 [-Path <file or folder> ...] [-Check] [-NoBackup] [-BackupDir <folder>]
  pwsh -NoProfile -File ai-helper/tools/strip-photo-gps.ps1 -Check

What it does (only to a file that has a location; every other file is left alone):
  JPEG   keeps the picture data and the colour profile byte for byte (nothing is re-encoded, so no quality is lost) and drops
         all the metadata: Exif (with the GPS block and the camera maker notes), XMP, vendor segments, the thumbnail, and
         the extra images some phones append after the end of the picture. Only the rotation flag (Orientation, when the photo is rotated) is written
         back, so a portrait photo still shows the right way up.
  MP4    the location atom of the video (moov/udta/meta/ilst/(c)xyz) becomes an ignored "free" atom with zeros inside: same size, same
         offsets, the video is unchanged.
  other  PNG, WebP, HEIC: only reported when they contain a location (none of them does at present).
The files searched are the ones git knows (tracked, staged, untracked, not ignored), or the files under -Path when git is
not there. Before a file is changed the original is copied to ai-helper/dist/photo-originals/<time>/ (git-ignored; -BackupDir
chooses another folder, -NoBackup skips it). The result is read back and must have no location, or the original stays.
  -Check    changes nothing: lists the files that have a location; exit 1 if there are any, 0 if not
Exit code: 0 = done / nothing found, 1 = -Check found a location, 2 = a file could not be handled (it is named).

Not a fix for history: a photo that was committed with its location stays in the git history (and on GitHub, in forks and clones)
until the history is rewritten. This script only keeps new commits clean.
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [string[]]$Path,
  [switch]$Check,
  [switch]$NoBackup,
  [string]$BackupDir
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)      # the repository (ai-helper/tools/..)
$latin1 = [Text.Encoding]::GetEncoding(28591)

function Get-U16([byte[]]$b, [int]$o, [bool]$little) {
  if ($little) { return ([int]$b[$o]) -bor (([int]$b[$o + 1]) -shl 8) }
  return (([int]$b[$o]) -shl 8) -bor ([int]$b[$o + 1])
}
function Get-U32([byte[]]$b, [int]$o, [bool]$little) {
  if ($little) { return ([long]$b[$o]) -bor (([long]$b[$o + 1]) -shl 8) -bor (([long]$b[$o + 2]) -shl 16) -bor (([long]$b[$o + 3]) -shl 24) }
  return (([long]$b[$o]) -shl 24) -bor (([long]$b[$o + 1]) -shl 16) -bor (([long]$b[$o + 2]) -shl 8) -bor ([long]$b[$o + 3])
}
function Test-Bytes([byte[]]$b, [int]$o, [byte[]]$want) {
  if ($o + $want.Length -gt $b.Length) { return $false }
  for ($i = 0; $i -lt $want.Length; $i++) { if ($b[$o + $i] -ne $want[$i]) { return $false } }
  return $true
}

# ---- JPEG -------------------------------------------------------------------------------------------------------------------
# The marker segments of a JPEG up to the end of the picture (EOI). A scan (SOS) runs to the next real marker. Throws when it is not
# a JPEG that ends properly: such a file is reported and never rewritten.
function Read-JpegSegments([byte[]]$b) {
  if ($b.Length -lt 4 -or $b[0] -ne 0xFF -or $b[1] -ne 0xD8) { throw 'not a JPEG' }
  $segs = New-Object System.Collections.Generic.List[object]
  $pos = 2
  $imageEnd = -1
  while ($imageEnd -lt 0) {
    if ($pos + 1 -ge $b.Length) { throw 'the picture does not end (no EOI)' }
    if ($b[$pos] -ne 0xFF) { throw "not a marker at byte $pos" }
    $m = [int]$b[$pos + 1]
    if ($m -eq 0xFF) { $pos++; continue }
    if ($m -eq 0xD9) { $segs.Add([pscustomobject]@{ Marker = $m; Start = $pos; End = $pos + 2 }); $imageEnd = $pos + 2; break }
    if ($m -eq 0x01 -or ($m -ge 0xD0 -and $m -le 0xD8)) { $segs.Add([pscustomobject]@{ Marker = $m; Start = $pos; End = $pos + 2 }); $pos += 2; continue }
    if ($pos + 3 -ge $b.Length) { throw 'truncated segment' }
    $len = Get-U16 $b ($pos + 2) $false
    $end = $pos + 2 + $len
    if ($len -lt 2 -or $end -gt $b.Length) { throw "bad segment length at byte $pos" }
    if ($m -eq 0xDA) {
      $p = $end
      while ($true) {
        $i = [Array]::IndexOf($b, [byte]0xFF, $p)
        if ($i -lt 0 -or $i + 1 -ge $b.Length) { throw 'the scan does not end' }
        $n = [int]$b[$i + 1]
        if ($n -eq 0 -or ($n -ge 0xD0 -and $n -le 0xD7)) { $p = $i + 2 }
        elseif ($n -eq 0xFF) { $p = $i + 1 }
        else { $p = $i; break }
      }
      $segs.Add([pscustomobject]@{ Marker = $m; Start = $pos; End = $p }); $pos = $p; continue
    }
    $segs.Add([pscustomobject]@{ Marker = $m; Start = $pos; End = $end }); $pos = $end
  }
  return [pscustomobject]@{ Segments = $segs; ImageEnd = $imageEnd }
}

# What the Exif segment says: is there a GPS block, and the Orientation (1 = upright). $null when it cannot be read.
function Read-ExifInfo([byte[]]$b, [int]$segStart, [int]$segEnd) {
  try {
    $tiff = $segStart + 10                                        # FF E1 <len 2> 'Exif' 0 0 | TIFF header
    if ($tiff + 8 -gt $segEnd) { return $null }
    $little = ($b[$tiff] -eq 0x49 -and $b[$tiff + 1] -eq 0x49)
    if (-not $little -and -not ($b[$tiff] -eq 0x4D -and $b[$tiff + 1] -eq 0x4D)) { return $null }
    $ifd = $tiff + [int](Get-U32 $b ($tiff + 4) $little)
    if ($ifd + 2 -gt $segEnd) { return $null }
    $count = Get-U16 $b $ifd $little
    $gps = $false; $orientation = 1
    for ($i = 0; $i -lt $count; $i++) {
      $e = $ifd + 2 + (12 * $i)
      if ($e + 12 -gt $segEnd) { return $null }
      $tag = Get-U16 $b $e $little
      if ($tag -eq 0x8825) { $gps = $true }
      if ($tag -eq 0x0112) { $orientation = Get-U16 $b ($e + 8) $little }
    }
    return [pscustomobject]@{ HasGps = $gps; Orientation = $orientation }
  } catch { return $null }
}

# Looks at a JPEG: @{ HasGps; Orientation; Error }.
function Get-JpegLocation([byte[]]$b) {
  $r = [pscustomobject]@{ HasGps = $false; Orientation = 1; Error = '' }
  try { $jpeg = Read-JpegSegments $b } catch { $r.Error = $_.Exception.Message; return $r }
  foreach ($s in $jpeg.Segments) {
    if ($s.Marker -ne 0xE1 -and ($s.Marker -lt 0xE3 -or $s.Marker -gt 0xEF)) { continue }
    $head = $latin1.GetString($b, $s.Start + 4, [math]::Min(40, $s.End - $s.Start - 4))
    if ($s.Marker -eq 0xE1 -and $head.StartsWith("Exif`0`0", [StringComparison]::Ordinal)) {
      $info = Read-ExifInfo $b $s.Start $s.End
      if ($null -eq $info) { $r.Error = 'the Exif block cannot be read'; return $r }
      if ($info.HasGps) { $r.HasGps = $true }
      $r.Orientation = $info.Orientation
    } elseif ($head -like 'http://ns.adobe.com/xap/*') {
      if ($latin1.GetString($b, $s.Start + 4, $s.End - $s.Start - 4) -match 'GPSLatitude|GPSLongitude') { $r.HasGps = $true }
    }
  }
  return $r
}

# The JPEG without its metadata: SOI, JFIF, a minimal Exif with the Orientation only (when it is not 1), the colour profile, then every
# non-metadata segment and the scans exactly as they were, EOI. Whatever follows EOI is not copied.
function ConvertTo-CleanJpeg([byte[]]$b, [int]$orientation) {
  $jpeg = Read-JpegSegments $b
  $ms = New-Object System.IO.MemoryStream
  $ms.WriteByte(0xFF); $ms.WriteByte(0xD8)
  $exifDone = -not ($orientation -ge 2 -and $orientation -le 8)       # 1 (upright), 0 or missing: no flag needed
  foreach ($s in $jpeg.Segments) {
    $m = $s.Marker
    if ($m -eq 0xD8) { continue }
    $keep = $true
    if ($m -eq 0xE1 -or $m -eq 0xFE -or ($m -ge 0xE3 -and $m -le 0xED) -or $m -eq 0xEF) { $keep = $false }
    if ($m -eq 0xE2) { $keep = Test-Bytes $b ($s.Start + 4) ([Text.Encoding]::ASCII.GetBytes("ICC_PROFILE`0")) }
    if (-not $keep) { continue }
    $ms.Write($b, $s.Start, $s.End - $s.Start)
    if (-not $exifDone -and $m -eq 0xE0) {
      $exif = [byte[]](0xFF, 0xE1, 0x00, 0x22, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08,
        0x00, 0x01, 0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, [byte]$orientation, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
      $ms.Write($exif, 0, $exif.Length); $exifDone = $true
    }
  }
  $out = $ms.ToArray()
  if (-not $exifDone) {
    # no JFIF segment: the Exif goes right after SOI
    $exif = [byte[]](0xFF, 0xE1, 0x00, 0x22, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08,
      0x00, 0x01, 0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, [byte]$orientation, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
    $out = [byte[]](@(0xFF, 0xD8) + $exif + $out[2..($out.Length - 1)])
  }
  return , $out
}

# ---- MP4 / MOV ----------------------------------------------------------------------------------------------------------------
# Boxes (size, type) at $start..$end of the file; the 'free' replacement keeps every size and offset.
function Get-Mp4Children([System.IO.FileStream]$fs, [long]$start, [long]$end) {
  $list = New-Object System.Collections.Generic.List[object]
  $pos = $start
  $head = New-Object byte[] 16
  while ($pos + 8 -le $end) {
    [void]$fs.Seek($pos, 'Begin')
    $got = $fs.Read($head, 0, 16)
    if ($got -lt 8) { break }
    $size = Get-U32 $head 0 $false
    $hdr = 8
    if ($size -eq 1) { if ($got -lt 16) { break }; $size = ((Get-U32 $head 8 $false) * 4294967296) + (Get-U32 $head 12 $false); $hdr = 16 }
    elseif ($size -eq 0) { $size = $end - $pos }
    if ($size -lt $hdr -or $pos + $size -gt $end) { break }
    $type = $latin1.GetString($head, 4, 4)
    $list.Add([pscustomobject]@{ Type = $type; Start = $pos; Size = $size; Header = $hdr })
    $pos += $size
  }
  return $list.ToArray()
}
# The location atom ((c)xyz, the text +49.1234+032.5678/) wherever the phone put it: in udta directly, or in udta/meta/ilst (the
# iTunes-style list, which is where Android phones write it). Walks the container boxes down from moov.
function Find-Mp4Location([System.IO.FileStream]$fs) {
  $found = New-Object System.Collections.Generic.List[object]
  $xyz = ([string][char]0xA9) + 'xyz'
  $containers = @('moov', 'trak', 'udta', 'meta', 'ilst', 'mdia', 'minf')
  $walk = $null
  $walk = {
    param([long]$start, [long]$end, [int]$depth)
    foreach ($c in @(Get-Mp4Children $fs $start $end)) {
      if ($c.Type -ceq $xyz) { $found.Add($c); continue }
      if ($depth -lt 8 -and $containers -contains $c.Type) {
        $inner = $c.Start + $c.Header
        if ($c.Type -eq 'meta') { $inner += 4 }                    # meta is a full box: version and flags first
        & $walk $inner ($c.Start + $c.Size) ($depth + 1)
      }
    }
  }
  & $walk 0 $fs.Length 0
  return $found.ToArray()
}
# Any place a location can still be read from in the whole file (the ISO 6709 text the phone writes, +49.1234+032.5678/).
function Test-Mp4HasText([string]$file) {
  $text = $latin1.GetString([IO.File]::ReadAllBytes($file))
  return ($text -match '[+-]\d{2}\.\d{2,}[+-]\d{3}\.\d{2,}') -or ($text -match 'com\.apple\.quicktime\.location|GPSLatitude')
}

# ---- the files ----------------------------------------------------------------------------------------------------------------
# The files to look at: the ones under -Path (a file or a folder, anywhere), or - without -Path - every media file git knows in
# this repository (tracked, staged, untracked, not ignored), or the ones under the repository folder when git is not there.
function Get-MediaFiles {
  $ext = '\.(jpe?g|mp4|mov|m4v|png|webp|heic|heif|tiff?)$'
  $skip = '[\\/](\.git|node_modules|dist)[\\/]'
  if ($Path) {
    $names = @()
    foreach ($p in $Path) {
      $full = (Resolve-Path -LiteralPath $p).Path
      if (Test-Path -LiteralPath $full -PathType Leaf) { $names += $full; continue }
      $names += @(Get-ChildItem -LiteralPath $full -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $ext -and $_.FullName -notmatch $skip } | ForEach-Object { $_.FullName })
    }
    return @($names | Sort-Object -Unique)
  }
  $inGit = $false
  if (Get-Command git -ErrorAction SilentlyContinue) { try { $null = & git -C $root rev-parse --is-inside-work-tree 2>$null; $inGit = ($LASTEXITCODE -eq 0) } catch { $inGit = $false } }
  if ($inGit) {
    $names = @(& git -C $root ls-files -co --exclude-standard | Where-Object { $_ -match $ext } | ForEach-Object { Join-Path $root $_ })
  } else {
    $names = @(Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $ext -and $_.FullName -notmatch $skip } | ForEach-Object { $_.FullName })
  }
  return @($names | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
}
# The path shown and used for the backup copy: relative to the repository when the file is in it, else the file name.
function Get-Relative([string]$full) {
  $base = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
  if ($full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { return $full.Substring($base.Length) }
  return (Split-Path -Leaf $full)
}

$backupRoot = $null
if (-not $Check -and -not $NoBackup) {
  $backupRoot = if ($BackupDir) { $BackupDir } else { Join-Path (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'dist') 'photo-originals') (Get-Date -Format 'yyyyMMdd-HHmmss') }
}

$found = 0; $changed = 0; $problems = 0; $clean = 0
foreach ($file in (Get-MediaFiles)) {
  $rel = Get-Relative $file
  $lower = $file.ToLowerInvariant()
  try {
    if ($lower -match '\.jpe?g$') {
      $b = [IO.File]::ReadAllBytes($file)
      $info = Get-JpegLocation $b
      if ($info.Error) { Write-Host "  PROBLEM   $rel  ($($info.Error); left as it is)"; $problems++; continue }
      if (-not $info.HasGps) { $clean++; continue }
      $found++
      if ($Check) { Write-Host "  location  $rel"; continue }
      $clear = ConvertTo-CleanJpeg $b $info.Orientation
      $after = Get-JpegLocation $clear
      if ($after.Error -or $after.HasGps) { Write-Host "  PROBLEM   $rel  (the cleaned copy still has a location or does not read back; left as it is)"; $problems++; continue }
      if ($backupRoot) { $to = Join-Path $backupRoot $rel; New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null; Copy-Item -LiteralPath $file -Destination $to }
      $tmp = $file + '.strip-tmp'
      [IO.File]::WriteAllBytes($tmp, $clear)
      Move-Item -LiteralPath $tmp -Destination $file -Force
      $changed++
      Write-Host ("  stripped  {0}  ({1:N2} MB -> {2:N2} MB, picture data unchanged)" -f $rel, ($b.Length / 1MB), ($clear.Length / 1MB))
    } elseif ($lower -match '\.(mp4|mov|m4v)$') {
      $fs = [IO.File]::Open($file, 'Open', 'Read', 'Read')
      try { $atoms = @(Find-Mp4Location $fs) } finally { $fs.Dispose() }
      $leftover = (Test-Mp4HasText $file)
      if ($atoms.Count -eq 0 -and -not $leftover) { $clean++; continue }
      $found++
      if ($Check) { Write-Host "  location  $rel"; continue }
      if ($atoms.Count -eq 0) { Write-Host "  PROBLEM   $rel  (a location text is in the file but not in a place this script knows; left as it is)"; $problems++; continue }
      if ($backupRoot) { $to = Join-Path $backupRoot $rel; New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null; Copy-Item -LiteralPath $file -Destination $to }
      $fs = [IO.File]::Open($file, 'Open', 'ReadWrite', 'None')
      try {
        foreach ($a in $atoms) {
          [void]$fs.Seek($a.Start + 4, 'Begin'); $fs.Write([Text.Encoding]::ASCII.GetBytes('free'), 0, 4)
          $zeros = New-Object byte[] ($a.Size - $a.Header)
          [void]$fs.Seek($a.Start + $a.Header, 'Begin'); $fs.Write($zeros, 0, $zeros.Length)
        }
      } finally { $fs.Dispose() }
      if (Test-Mp4HasText $file) { Write-Host "  PROBLEM   $rel  (a location text is still in the file after the change)"; $problems++; continue }
      $changed++
      Write-Host "  stripped  $rel  (location atom set to 'free', size and offsets unchanged)"
    } else {
      $text = $latin1.GetString([IO.File]::ReadAllBytes($file))
      if ($text -match 'GPSLatitude|GPSLongitude|exif:GPS') { $found++; Write-Host "  PROBLEM   $rel  (has a location, but this script does not edit this file type)"; $problems++ } else { $clean++ }
    }
  } catch {
    Write-Host "  PROBLEM   $rel  ($($_.Exception.Message))"; $problems++
  }
}

Write-Host ''
if ($Check) {
  if ($found -eq 0 -and $problems -eq 0) { Write-Host "No file has a GPS location ($clean checked)."; exit 0 }
  Write-Host "$found file(s) have a GPS location. Run the strip task / this script without -Check to remove it."
  exit $(if ($found -gt 0) { 1 } else { 2 })
}
Write-Host "$changed file(s) stripped, $clean without a location, $problems problem(s)."
if ($backupRoot -and $changed -gt 0) { Write-Host "The originals are in $backupRoot (they still have the location: keep them out of git)." }
if ($changed -gt 0) { Write-Host 'Stage the changed files (git add) so the commit holds the clean versions. A photo already committed keeps its location in the git history.' }
exit $(if ($problems -gt 0) { 2 } else { 0 })
