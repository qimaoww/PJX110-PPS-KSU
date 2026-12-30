#requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$LocalTest,
    [ValidatePattern('^[a-z0-9]+(?:-[a-z0-9]+)*$')][string]$TestLabel,
    [switch]$BuildImageSets
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$dist = Join-Path $repo 'dist'
if ($LocalTest) { $dist = Join-Path $dist 'local-test' }
$versionLine = Get-Content -LiteralPath (Join-Path $repo 'module.prop') | Where-Object { $_ -match '^version=' }
$version = $versionLine -replace '^version=', ''
if ($version -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+(?:-rc[0-9]+)?$') { throw 'Invalid module version' }
New-Item -ItemType Directory -Path $dist -Force | Out-Null
if ($TestLabel -and -not $LocalTest) { throw 'TestLabel is only supported for a local test build' }
$suffix = if ($TestLabel) { "-$TestLabel" } else { '' }
$output = Join-Path $dist "PJX110-PPS-KSU-$version$suffix.zip"
$temporary = Join-Path $dist ('.build-' + [guid]::NewGuid().ToString('N') + '.zip')
$files = @('module.prop','customize.sh','common.sh','service.sh','uninstall.sh','sepolicy.rule','skip_mount','README.md','RECOVERY.md','FIRMWARES.md','FIRMWARES.json','LICENSE','THIRD_PARTY_NOTICES.md')
foreach ($directory in @('bin','lib','ko','templates','webroot','rescue','LICENSES')) {
    $files += Get-ChildItem -LiteralPath (Join-Path $repo $directory) -File -Recurse |
        ForEach-Object { [IO.Path]::GetRelativePath($repo, $_.FullName).Replace('\','/') }
}
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Verify all shell scripts and tables are strict LF before packing.
foreach ($name in ($files | Sort-Object -Unique)) {
    if ($name -match '\.(sh|tsv|sha256)$') {
        $raw = [IO.File]::ReadAllBytes((Join-Path $repo $name))
        if ([Array]::IndexOf($raw, [byte]13) -ge 0) { throw "CRLF line ending detected: $name" }
    }
}

$imageSetCount = 0
if ($BuildImageSets) {
    $catalog = Get-Content -LiteralPath (Join-Path $repo 'FIRMWARES.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $setsDirectory = Join-Path $dist 'image-sets'
    New-Item -ItemType Directory -Path $setsDirectory -Force | Out-Null
    $checksumLines = New-Object System.Collections.Generic.List[string]
    foreach ($firmware in ($catalog | Sort-Object -Property family)) {
        if ($firmware.family -notmatch '^\d+(?:_\d+)?$') { throw 'Invalid image family' }
        $zipName = 'dtbo_' + $firmware.family + '.zip'
        $packedPath = Join-Path $setsDirectory $zipName
        $packedTemp = Join-Path $setsDirectory ('.set-' + [guid]::NewGuid().ToString('N') + '.zip')
        $set = [IO.Compression.ZipFile]::Open($packedTemp, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($profile in @('stock','pps33','pps55')) {
                $image = Join-Path $repo ('images/dtbo_' + $firmware.family + '_' + $profile + '.img')
                $expected = $firmware."${profile}_sha"
                if ((Get-FileHash -LiteralPath $image -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) { throw "Image hash mismatch: $image" }
                $entry = $set.CreateEntry("$profile.img", [IO.Compression.CompressionLevel]::Optimal)
                $entry.LastWriteTime = [DateTimeOffset]::new(1980,1,1,0,0,0,[TimeSpan]::Zero)
                $inputStream = [IO.File]::OpenRead($image)
                $outputStream = $entry.Open()
                try { $inputStream.CopyTo($outputStream) }
                finally { $outputStream.Dispose(); $inputStream.Dispose() }
            }
        } finally { $set.Dispose() }
        # Reopen each compressed triplet and hash its decompressed members.
        $checkSet = [IO.Compression.ZipFile]::OpenRead($packedTemp)
        try {
            if ($checkSet.Entries.Count -ne 3) { throw "Invalid triplet count: $packedTemp" }
            foreach ($profile in @('stock','pps33','pps55')) {
                $entry = $checkSet.GetEntry("$profile.img")
                if ($null -eq $entry) { throw "Missing compressed profile: $profile" }
                $stream = $entry.Open()
                try { $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
                finally { $stream.Dispose() }
                if ($actual -ne $firmware."${profile}_sha") { throw "Compressed image hash mismatch: $profile" }
            }
        } finally { $checkSet.Dispose() }
        Move-Item -LiteralPath $packedTemp -Destination $packedPath -Force
        $zipHash = (Get-FileHash -LiteralPath $packedPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $checksumLines.Add("$zipHash  $zipName")
        $imageSetCount++
    }
    $sumsPath = Join-Path $setsDirectory 'dtbo-images.SHA256SUMS.txt'
    [IO.File]::WriteAllText($sumsPath, ($checksumLines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
}

# Build slim KSU module ZIP (DTBO images are downloaded on demand from GitHub Release dtbo-images).
$zip = [IO.Compression.ZipFile]::Open($temporary, [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($name in ($files | Sort-Object -Unique)) {
        if ($name -match '(^|/)(AGENTS\.md|dist|investigation|tools|patch-mode|images|image_sets)(/|$)') { throw "Forbidden archive path: $name" }
        $source = Join-Path $repo $name
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $source, $name, [IO.Compression.CompressionLevel]::Optimal) | Out-Null
    }
} finally { $zip.Dispose() }

# Validate every archive entry before replacing the prior local ZIP.
$zip = [IO.Compression.ZipFile]::OpenRead($temporary)
try {
    foreach ($entry in $zip.Entries) {
        if ($entry.FullName -match '^(images|image_sets)/') { throw "DTBO image must not be bundled in module ZIP: $($entry.FullName)" }
        $stream = $entry.Open()
        try { $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)) }
        finally { $stream.Dispose() }
        $source = Join-Path $repo $entry.FullName
        $expected = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
        if ($actual -ne $expected) { throw "Archive hash mismatch: $($entry.FullName)" }
    }
    $entryCount = $zip.Entries.Count
} finally { $zip.Dispose() }
Move-Item -LiteralPath $temporary -Destination $output -Force
$moduleHash = (Get-FileHash -LiteralPath $output -Algorithm SHA256).Hash.ToLowerInvariant()
$moduleSums = Join-Path $dist "PJX110-PPS-KSU-$version$suffix.SHA256SUMS.txt"
[IO.File]::WriteAllText($moduleSums, "$moduleHash  $(Split-Path -Leaf $output)`n", [Text.UTF8Encoding]::new($false))
[pscustomobject]@{Path=$output;Entries=$entryCount;ImageSetsBuilt=$imageSetCount;Bytes=(Get-Item -LiteralPath $output).Length;SHA256=$moduleHash}
