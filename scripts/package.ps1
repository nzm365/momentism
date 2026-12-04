# Builds the release executable and packs it for distribution:
#   dist\momentism-<version>-windows-x64.zip
#     momentism.exe, LICENSE, THIRD-PARTY-LICENSES.txt, README.md, README.ja.md
#
# Run from a shell that has cargo and MinGW-w64 on PATH (see "Building" in README.md).

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root
$target = 'x86_64-pc-windows-gnu'

# Source paths end up inside the executable (panic messages). Replace the builder's home
# directory so the distributed file does not carry a user name. Different flags mean a full
# rebuild, so this uses its own target directory and leaves the everyday one alone.
$env:RUSTFLAGS = "--remap-path-prefix=$env:USERPROFILE=~ --remap-path-prefix=$root=."
cargo build --release --target-dir target\dist
if ($LASTEXITCODE -ne 0) { throw 'cargo build failed' }
$exe = Join-Path $root 'target\dist\release\momentism.exe'
$bytes = [IO.File]::ReadAllBytes($exe)
$text = [Text.Encoding]::GetEncoding(28591).GetString($bytes) + [Text.Encoding]::Unicode.GetString($bytes)
if ($text.IndexOf($env:USERNAME, [StringComparison]::OrdinalIgnoreCase) -ge 0) { throw "the executable still contains the user name '$env:USERNAME'" }

$version = (Select-String -Path Cargo.toml -Pattern '^version = "(.+)"').Matches[0].Groups[1].Value
$stage = Join-Path $root "dist\momentism-$version-windows-x64"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage | Out-Null

# --- THIRD-PARTY-LICENSES.txt -------------------------------------------------
# Every crate linked into the executable, with the license texts shipped in the crate.
$cargoHome = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE '.cargo' }
$sources = Get-ChildItem (Join-Path $cargoHome 'registry\src') -Directory
$lines = cargo tree --target $target -e normal --prefix none -f '{p}|{l}|{r}' | ForEach-Object { $_ -replace ' \(\*\)$', '' } | Sort-Object -Unique
if ($LASTEXITCODE -ne 0) { throw 'cargo tree failed' }

$slintText = $null
$slintCrates = @()
$byText = [ordered]@{}   # license text -> crates that ship exactly this text
$noText = @()
foreach ($line in $lines) {
    $package, $license, $repository = $line -split '\|'
    $package = $package -replace ' \(proc-macro\)$', ''
    if ($package -notmatch '^(\S+) v(\S+)$') { continue }   # the application itself carries a path
    $name, $ver = $Matches[1], $Matches[2]
    $label = "$name $ver ($license)"
    $dir = $sources | ForEach-Object { Join-Path $_.FullName "$name-$ver" } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $dir) { throw "source of $name $ver not found under $cargoHome" }

    if ($license -match 'Slint-Royalty-free') {
        # Slint is used under its royalty-free license; ship that text once.
        $slintCrates += $label
        $file = Join-Path $dir 'LICENSES\LicenseRef-Slint-Royalty-free-2.0.md'
        if (-not $slintText -and (Test-Path $file)) { $slintText = Get-Content $file -Raw -Encoding UTF8 }
        continue
    }
    $files = Get-ChildItem $dir -File | Where-Object { $_.Name -match '^(LICEN[SC]E|COPYING|UNLICENSE|NOTICE)' } | Sort-Object Name
    if (-not $files) { $noText += "$label  $repository"; continue }
    foreach ($file in $files) {
        $text = (Get-Content $file.FullName -Raw -Encoding UTF8).Trim() -replace "`r`n", "`n"
        if (-not $byText.Contains($text)) { $byText[$text] = @() }
        $byText[$text] += "$label [$($file.Name)]"
    }
}
if (-not $slintText) { throw 'Slint royalty-free license text not found' }

$rule = '=' * 78
$out = New-Object System.Text.StringBuilder
[void]$out.AppendLine("Third-party software included in momentism.exe $version")
[void]$out.AppendLine('')
[void]$out.AppendLine('Momentism itself is under the MIT license (see LICENSE). The executable also')
[void]$out.AppendLine('contains the libraries below. Where a library offers a choice of licenses,')
[void]$out.AppendLine('every license text shipped with it is reproduced.')
[void]$out.AppendLine('')
[void]$out.AppendLine($rule)
[void]$out.AppendLine('Slint (https://slint.dev), used under the Slint Royalty-free Desktop, Mobile,')
[void]$out.AppendLine('and Web Applications License, version 2.0:')
$slintCrates | ForEach-Object { [void]$out.AppendLine("  $_") }
[void]$out.AppendLine($rule)
[void]$out.AppendLine($slintText.Trim())
[void]$out.AppendLine('')
foreach ($text in $byText.Keys) {
    [void]$out.AppendLine($rule)
    $byText[$text] | ForEach-Object { [void]$out.AppendLine("  $_") }
    [void]$out.AppendLine($rule)
    [void]$out.AppendLine($text)
    [void]$out.AppendLine('')
}
if ($noText) {
    [void]$out.AppendLine($rule)
    [void]$out.AppendLine('These crates ship no license file; see their repositories for the text:')
    $noText | ForEach-Object { [void]$out.AppendLine("  $_") }
}
$utf8 = New-Object System.Text.UTF8Encoding $false
[IO.File]::WriteAllText((Join-Path $stage 'THIRD-PARTY-LICENSES.txt'), ($out.ToString() -replace "`r?`n", "`r`n"), $utf8)

# --- zip ----------------------------------------------------------------------
Copy-Item $exe, 'LICENSE', 'README.md', 'README.ja.md' $stage
$zip = "$stage.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path "$stage\*" -DestinationPath $zip
$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
"$hash  $(Split-Path $zip -Leaf)" | Set-Content "$zip.sha256" -Encoding ascii
"packed $zip"
"sha256 $hash"
"crates: $($slintCrates.Count) Slint, $(($byText.Values | ForEach-Object { $_ }).Count) license files, $($noText.Count) without a license file"
