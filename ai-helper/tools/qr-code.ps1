# A QR Code encoder in plain PowerShell, no module and no download: text -> matrix -> SVG. Dot-source it:
#   . ./qr-code.ps1
#   $qr = New-QrMatrix 'https://example.com/x'        # .Size, .Version, .Mask, .Modules (flat, row by row, 1 = dark)
#   ConvertTo-QrSvg $qr                               # the SVG text (4 modules of quiet zone around it)
# Used by make-qr-sheet.ps1 (the printable QR codes of the install links). Scope, on purpose small: byte mode (any text, UTF-8),
# error correction level M (about 15 % of the code can be damaged), versions 1-10 (up to 213 bytes), mask picked by the penalty rules.
# That fits any URL of this repo; a longer text throws. It follows ISO/IEC 18004 (the same construction as the usual reference
# implementations). Checked against the segno library (same matrix for the same mask) and by decoding the rendered code with jsQR.
# Works on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.

# version -> number of error correction blocks, error correction codewords per block (level M)
$script:QrBlocks = @{ 1 = @(1, 10); 2 = @(1, 16); 3 = @(1, 26); 4 = @(2, 18); 5 = @(2, 24); 6 = @(4, 16); 7 = @(4, 18); 8 = @(4, 22); 9 = @(5, 22); 10 = @(5, 26) }

# GF(256) with the polynomial 0x11D: exp / log tables for the Reed-Solomon code
$script:QrExp = New-Object 'int[]' 512
$script:QrLog = New-Object 'int[]' 256
$qrx = 1
for ($qri = 0; $qri -lt 255; $qri++) {
  $script:QrExp[$qri] = $qrx
  $script:QrLog[$qrx] = $qri
  $qrx = $qrx -shl 1
  if ($qrx -band 0x100) { $qrx = $qrx -bxor 0x11D }
}
for ($qri = 255; $qri -lt 512; $qri++) { $script:QrExp[$qri] = $script:QrExp[$qri - 255] }

function Get-QrGfMul([int]$a, [int]$b) {
  if ($a -eq 0 -or $b -eq 0) { return 0 }
  return $script:QrExp[$script:QrLog[$a] + $script:QrLog[$b]]
}

# the generator polynomial of the given degree, without its leading 1
function Get-QrRsDivisor([int]$degree) {
  $result = New-Object 'int[]' $degree
  $result[$degree - 1] = 1
  $root = 1
  for ($i = 0; $i -lt $degree; $i++) {
    for ($j = 0; $j -lt $degree; $j++) {
      $result[$j] = Get-QrGfMul $result[$j] $root
      if ($j + 1 -lt $degree) { $result[$j] = $result[$j] -bxor $result[$j + 1] }
    }
    $root = Get-QrGfMul $root 2
  }
  return , $result
}

# the error correction codewords of one block of data codewords
function Get-QrRsRemainder([int[]]$data, [int[]]$divisor) {
  $n = $divisor.Length
  $result = New-Object 'int[]' $n
  foreach ($b in $data) {
    $factor = $b -bxor $result[0]
    for ($i = 0; $i -lt $n - 1; $i++) { $result[$i] = $result[$i + 1] }
    $result[$n - 1] = 0
    if ($factor -ne 0) {
      $lf = $script:QrLog[$factor]
      for ($i = 0; $i -lt $n; $i++) {
        if ($divisor[$i] -ne 0) { $result[$i] = $result[$i] -bxor $script:QrExp[$script:QrLog[$divisor[$i]] + $lf] }
      }
    }
  }
  return , $result
}

# modules of a version that carry data and error correction (everything except the fixed patterns)
function Get-QrRawModules([int]$version) {
  $r = (16 * $version + 128) * $version + 64
  if ($version -ge 2) {
    $numAlign = [int][Math]::Floor($version / 7) + 2
    $r -= (25 * $numAlign - 10) * $numAlign - 55
    if ($version -ge 7) { $r -= 36 }
  }
  return $r
}

function Add-QrBits($list, [int]$value, [int]$count) {
  for ($i = $count - 1; $i -ge 0; $i--) { $list.Add(($value -shr $i) -band 1) }
}

# the data of the text as codewords, with the error correction, interleaved in the order they are placed
function New-QrCodewords([byte[]]$bytes, [int]$version) {
  $numBlocks = $script:QrBlocks[$version][0]
  $eccLen = $script:QrBlocks[$version][1]
  $rawCw = [int][Math]::Floor((Get-QrRawModules $version) / 8)
  $dataCw = $rawCw - $numBlocks * $eccLen

  $bits = New-Object 'System.Collections.Generic.List[int]'
  Add-QrBits $bits 4 4                                         # mode: byte
  Add-QrBits $bits $bytes.Length $(if ($version -ge 10) { 16 } else { 8 })
  foreach ($b in $bytes) { Add-QrBits $bits $b 8 }
  $capacityBits = $dataCw * 8
  Add-QrBits $bits 0 ([Math]::Min(4, $capacityBits - $bits.Count))   # terminator
  while ($bits.Count % 8 -ne 0) { $bits.Add(0) }
  $pad = 0xEC
  while ($bits.Count -lt $capacityBits) { Add-QrBits $bits $pad 8; $pad = $pad -bxor 0xFD }   # 0xEC, 0x11, 0xEC, ...
  $data = New-Object 'int[]' $dataCw
  for ($i = 0; $i -lt $dataCw; $i++) {
    $v = 0
    for ($j = 0; $j -lt 8; $j++) { $v = ($v -shl 1) -bor $bits[$i * 8 + $j] }
    $data[$i] = $v
  }

  $numShort = $numBlocks - ($rawCw % $numBlocks)
  $shortLen = [int][Math]::Floor($rawCw / $numBlocks)
  $divisor = Get-QrRsDivisor $eccLen
  $blocks = New-Object 'System.Collections.Generic.List[object]'
  $k = 0
  for ($i = 0; $i -lt $numBlocks; $i++) {
    $datLen = $shortLen - $eccLen + $(if ($i -lt $numShort) { 0 } else { 1 })
    $dat = New-Object 'int[]' $datLen
    [Array]::Copy($data, $k, $dat, 0, $datLen)
    $k += $datLen
    $ecc = Get-QrRsRemainder $dat $divisor
    $block = New-Object 'int[]' ($shortLen + 1)                # a short block has one unused slot where a long block has its last data codeword
    [Array]::Copy($dat, 0, $block, 0, $datLen)
    [Array]::Copy($ecc, 0, $block, $shortLen + 1 - $eccLen, $eccLen)
    $blocks.Add($block)
  }
  $result = New-Object 'System.Collections.Generic.List[int]'
  for ($i = 0; $i -le $shortLen; $i++) {
    for ($j = 0; $j -lt $numBlocks; $j++) {
      if ($i -ne $shortLen - $eccLen -or $j -ge $numShort) { $result.Add($blocks[$j][$i]) }
    }
  }
  return , ($result.ToArray())
}

# the 15 format bits (error correction level M, the mask) into the two places they go; $func marks them as fixed modules
function Set-QrFormat([int[]]$m, [int]$n, [int]$mask, $func) {
  $data = $mask                                              # level M is 00 in the two bits before the mask
  $rem = $data
  for ($i = 0; $i -lt 10; $i++) { $rem = ($rem -shl 1) -bxor (($rem -shr 9) * 0x537) }
  $bits = (($data -shl 10) -bor $rem) -bxor 0x5412
  $put = {
    param([int]$x, [int]$y, [int]$v)
    $m[$y * $n + $x] = $v
    if ($func) { $func[$y * $n + $x] = $true }
  }
  for ($i = 0; $i -le 5; $i++) { & $put 8 $i (($bits -shr $i) -band 1) }
  & $put 8 7 (($bits -shr 6) -band 1)
  & $put 8 8 (($bits -shr 7) -band 1)
  & $put 7 8 (($bits -shr 8) -band 1)
  for ($i = 9; $i -lt 15; $i++) { & $put (14 - $i) 8 (($bits -shr $i) -band 1) }
  for ($i = 0; $i -lt 8; $i++) { & $put ($n - 1 - $i) 8 (($bits -shr $i) -band 1) }
  for ($i = 8; $i -lt 15; $i++) { & $put 8 ($n - 15 + $i) (($bits -shr $i) -band 1) }
  & $put 8 ($n - 8) 1                                        # the always dark module
}

# the penalty of a masked matrix: the four rules of the standard (runs, 2x2 blocks, finder-like patterns, dark share)
function Get-QrPenalty([int[]]$m, [int]$n) {
  $score = 0
  $lines = New-Object 'System.Collections.Generic.List[string]'
  $dark = 0
  for ($y = 0; $y -lt $n; $y++) {
    $chars = New-Object 'char[]' $n
    for ($x = 0; $x -lt $n; $x++) { $v = $m[$y * $n + $x]; $chars[$x] = [char](48 + $v); $dark += $v }
    $lines.Add([string]::new($chars))
  }
  for ($x = 0; $x -lt $n; $x++) {
    $chars = New-Object 'char[]' $n
    for ($y = 0; $y -lt $n; $y++) { $chars[$y] = [char](48 + $m[$y * $n + $x]) }
    $lines.Add([string]::new($chars))
  }
  foreach ($s in $lines) {
    foreach ($run in [regex]::Matches($s, '0{5,}|1{5,}')) { $score += 3 + $run.Length - 5 }                         # rule 1
    foreach ($p in '10111010000', '00001011101') {                                                                  # rule 3
      $i = $s.IndexOf($p, [StringComparison]::Ordinal)
      while ($i -ge 0) { $score += 40; $i = $s.IndexOf($p, $i + 1, [StringComparison]::Ordinal) }
    }
  }
  for ($y = 0; $y -lt $n - 1; $y++) {                                                                               # rule 2
    for ($x = 0; $x -lt $n - 1; $x++) {
      $c = $m[$y * $n + $x]
      if ($c -eq $m[$y * $n + $x + 1] -and $c -eq $m[($y + 1) * $n + $x] -and $c -eq $m[($y + 1) * $n + $x + 1]) { $score += 3 }
    }
  }
  $k = [Math]::Floor([Math]::Abs(100.0 * $dark / ($n * $n) - 50.0) / 5.0)                                          # rule 4
  return $score + 10 * [int]$k
}

# text -> @{ Size; Version; Mask; Modules } (Modules: flat int array, row by row, 1 = dark)
function New-QrMatrix([string]$Text) {
  $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
  $version = 0
  for ($v = 1; $v -le 10; $v++) {
    $rawCw = [int][Math]::Floor((Get-QrRawModules $v) / 8)
    $dataCw = $rawCw - $script:QrBlocks[$v][0] * $script:QrBlocks[$v][1]
    $headerBits = 4 + $(if ($v -ge 10) { 16 } else { 8 })
    if ($bytes.Length * 8 + $headerBits -le $dataCw * 8) { $version = $v; break }
  }
  if ($version -eq 0) { throw "The text is $($bytes.Length) bytes: more than this encoder takes (213 bytes: version 10, level M)." }
  $n = 4 * $version + 17
  $codewords = New-QrCodewords $bytes $version

  $m = New-Object 'int[]' ($n * $n)
  $func = New-Object 'bool[]' ($n * $n)
  $setF = {
    param([int]$x, [int]$y, [int]$v)
    if ($x -ge 0 -and $x -lt $n -and $y -ge 0 -and $y -lt $n) { $m[$y * $n + $x] = $v; $func[$y * $n + $x] = $true }
  }
  for ($i = 0; $i -lt $n; $i++) {                                                  # timing patterns
    & $setF 6 $i (1 - ($i % 2))
    & $setF $i 6 (1 - ($i % 2))
  }
  foreach ($c in @(@(3, 3), @(($n - 4), 3), @(3, ($n - 4)))) {                    # finder patterns with their separators
    for ($dy = -4; $dy -le 4; $dy++) {
      for ($dx = -4; $dx -le 4; $dx++) {
        $dist = [Math]::Max([Math]::Abs($dx), [Math]::Abs($dy))
        & $setF ($c[0] + $dx) ($c[1] + $dy) $(if ($dist -ne 2 -and $dist -ne 4) { 1 } else { 0 })
      }
    }
  }
  if ($version -ge 2) {                                                            # alignment patterns
    $numAlign = [int][Math]::Floor($version / 7) + 2
    $step = [int]([Math]::Ceiling(($version * 4 + 4) / ($numAlign * 2 - 2)) * 2)
    $pos = New-Object 'System.Collections.Generic.List[int]'
    $pos.Add(6)
    $p = $n - 7
    while ($pos.Count -lt $numAlign) { $pos.Insert(1, $p); $p -= $step }
    foreach ($ai in 0..($numAlign - 1)) {
      foreach ($aj in 0..($numAlign - 1)) {
        if (($ai -eq 0 -and $aj -eq 0) -or ($ai -eq 0 -and $aj -eq $numAlign - 1) -or ($ai -eq $numAlign - 1 -and $aj -eq 0)) { continue }
        for ($dy = -2; $dy -le 2; $dy++) {
          for ($dx = -2; $dx -le 2; $dx++) {
            & $setF ($pos[$ai] + $dx) ($pos[$aj] + $dy) $(if ([Math]::Max([Math]::Abs($dx), [Math]::Abs($dy)) -ne 1) { 1 } else { 0 })
          }
        }
      }
    }
  }
  Set-QrFormat $m $n 0 $func                                                       # reserves the format areas (the real bits come with the mask)
  if ($version -ge 7) {                                                            # version information
    $rem = $version
    for ($i = 0; $i -lt 12; $i++) { $rem = ($rem -shl 1) -bxor (($rem -shr 11) * 0x1F25) }
    $vbits = ($version -shl 12) -bor $rem
    for ($i = 0; $i -lt 18; $i++) {
      $a = $n - 11 + ($i % 3)
      $b = [int][Math]::Floor($i / 3)
      $bit = ($vbits -shr $i) -band 1
      & $setF $a $b $bit
      & $setF $b $a $bit
    }
  }

  # the codewords, in the zigzag of two-column strips from the bottom right; the column of the vertical timing pattern is skipped
  $bitIndex = 0
  $total = $codewords.Length * 8
  for ($right = $n - 1; $right -ge 1; $right -= 2) {
    if ($right -eq 6) { $right = 5 }
    for ($vert = 0; $vert -lt $n; $vert++) {
      for ($j = 0; $j -lt 2; $j++) {
        $x = $right - $j
        $upward = ((($right + 1) -band 2) -eq 0)
        $y = if ($upward) { $n - 1 - $vert } else { $vert }
        if (-not $func[$y * $n + $x] -and $bitIndex -lt $total) {
          $m[$y * $n + $x] = ($codewords[$bitIndex -shr 3] -shr (7 - ($bitIndex -band 7))) -band 1
          $bitIndex++
        }
      }
    }
  }

  # try the 8 masks, keep the one with the lowest penalty (the first when there is a tie)
  $bestMask = -1
  $bestScore = [int]::MaxValue
  $best = $null
  for ($mask = 0; $mask -lt 8; $mask++) {
    $w = [int[]]$m.Clone()
    for ($y = 0; $y -lt $n; $y++) {
      for ($x = 0; $x -lt $n; $x++) {
        if ($func[$y * $n + $x]) { continue }
        $flip = switch ($mask) {
          0 { (($x + $y) % 2) -eq 0 }
          1 { ($y % 2) -eq 0 }
          2 { ($x % 3) -eq 0 }
          3 { (($x + $y) % 3) -eq 0 }
          4 { ((([Math]::Floor($y / 2) + [Math]::Floor($x / 3))) % 2) -eq 0 }
          5 { ((($x * $y) % 2) + (($x * $y) % 3)) -eq 0 }
          6 { (((($x * $y) % 2) + (($x * $y) % 3)) % 2) -eq 0 }
          default { (((($x + $y) % 2) + (($x * $y) % 3)) % 2) -eq 0 }
        }
        if ($flip) { $w[$y * $n + $x] = $w[$y * $n + $x] -bxor 1 }
      }
    }
    Set-QrFormat $w $n $mask $null
    $score = Get-QrPenalty $w $n
    if ($score -lt $bestScore) { $bestScore = $score; $bestMask = $mask; $best = $w }
  }
  return [pscustomobject]@{ Size = $n; Version = $version; Mask = $bestMask; Modules = $best }
}

# the matrix as SVG text. Inline (no size, no namespace) for an HTML page, or standalone with a size of Scale pixels per module.
function ConvertTo-QrSvg($Qr, [int]$Border = 4, [switch]$Standalone, [int]$Scale = 8) {
  $n = $Qr.Size
  $t = $n + 2 * $Border
  $d = New-Object System.Text.StringBuilder
  for ($y = 0; $y -lt $n; $y++) {
    $x = 0
    while ($x -lt $n) {
      if ($Qr.Modules[$y * $n + $x] -eq 1) {
        $start = $x
        while ($x -lt $n -and $Qr.Modules[$y * $n + $x] -eq 1) { $x++ }
        $w = $x - $start
        [void]$d.Append("M$($start + $Border),$($y + $Border)h${w}v1h-${w}z")
      } else { $x++ }
    }
  }
  $head = if ($Standalone) { "<svg xmlns=`"http://www.w3.org/2000/svg`" viewBox=`"0 0 $t $t`" width=`"$($t * $Scale)`" height=`"$($t * $Scale)`" shape-rendering=`"crispEdges`">" } else { "<svg viewBox=`"0 0 $t $t`" shape-rendering=`"crispEdges`">" }
  return $head + "<rect width=`"$t`" height=`"$t`" fill=`"#fff`"/><path fill=`"#000`" d=`"$($d.ToString())`"/></svg>"
}
