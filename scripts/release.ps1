<#
.SYNOPSIS
    Bundle uestc-thesis-pass into a typst/packages checkout and verify it with typst init & compile.

.EXAMPLE
    .\scripts\release.ps1 -PackagesRepo C:\path\to\packages
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackagesRepo,

    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$manifestPath = Join-Path $repoRoot 'typst.toml'
$manifestText = [System.IO.File]::ReadAllText($manifestPath, $utf8NoBom)

if ($manifestText -notmatch '(?m)^name\s*=\s*"([^"]+)"') {
    throw 'Could not parse package name from typst.toml'
}
$pkgName = $Matches[1]

if ($manifestText -notmatch '(?m)^version\s*=\s*"([^"]+)"') {
    throw 'Could not parse package version from typst.toml'
}
$pkgVersion = $Matches[1]

$packagesRepoPath = (Resolve-Path $PackagesRepo).Path
$pkgDest = Join-Path $packagesRepoPath "packages\preview\$pkgName\$pkgVersion"

if (Test-Path $pkgDest) {
    Remove-Item -Recurse -Force $pkgDest
}
New-Item -ItemType Directory -Force -Path $pkgDest | Out-Null

$includeItems = @(
    'LICENSE',
    'README.md',
    'lib.typ',
    'thumbnail.png',
    'typst.toml',
    'assets',
    'layouts',
    'pages',
    'template',
    'utils'
)

foreach ($item in $includeItems) {
    Copy-Item -Path (Join-Path $repoRoot $item) -Destination $pkgDest -Recurse -Force
}

# Ensure no compiled PDFs from template/ leak into the bundle.
Get-ChildItem -Path (Join-Path $pkgDest 'template') -Filter '*.pdf' -Recurse -ErrorAction SilentlyContinue |
    Remove-Item -Force

# Rewrite template entrypoint import to @preview/<name>:<version>.
$thesisPath = Join-Path $pkgDest 'template\thesis.typ'
$thesisText = [System.IO.File]::ReadAllText($thesisPath, $utf8NoBom)
$expectedImport = '#import "../lib.typ": documentclass'
$packageImport = "#import `"@preview/$pkgName`:$pkgVersion`": documentclass"
if (-not $thesisText.Contains($expectedImport)) {
    throw "Expected import line not found in template/thesis.typ: $expectedImport"
}
$thesisText = $thesisText.Replace($expectedImport, $packageImport)
[System.IO.File]::WriteAllText($thesisPath, $thesisText, $utf8NoBom)

# Remove repository-only exclude entries from the published manifest.
$destManifestPath = Join-Path $pkgDest 'typst.toml'
$destManifestText = [System.IO.File]::ReadAllText($destManifestPath, $utf8NoBom)
$destManifestText = $destManifestText -replace '(?m)^exclude\s*=.*\r?\n', ''
[System.IO.File]::WriteAllText($destManifestPath, $destManifestText, $utf8NoBom)

$files = Get-ChildItem -Path $pkgDest -Recurse -File
$totalKiB = [Math]::Round((($files | Measure-Object -Property Length -Sum).Sum / 1KB), 1)
Write-Host "Bundled $pkgName`:$pkgVersion ($($files.Count) files, $totalKiB KiB) -> $pkgDest"

if (-not $SkipVerify) {
    $tempInit = Join-Path ([System.IO.Path]::GetTempPath()) "typst-init-$pkgName-$pkgVersion-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $packagesDir = Join-Path $packagesRepoPath 'packages'
    try {
        & typst init --package-path $packagesDir "@preview/$pkgName`:$pkgVersion" $tempInit
        if ($LASTEXITCODE -ne 0) { throw "typst init failed with exit code $LASTEXITCODE" }

        Push-Location $tempInit
        try {
            & typst compile --package-path $packagesDir thesis.typ out-standard.pdf
            if ($LASTEXITCODE -ne 0) { throw "Standard compile failed with exit code $LASTEXITCODE" }

            & typst compile --package-path $packagesDir --input doctype=bachelor --input anonymous=true --input twoside=true thesis.typ out-bachelor.pdf
            if ($LASTEXITCODE -ne 0) { throw "Bachelor anonymous compile failed with exit code $LASTEXITCODE" }
        } finally {
            Pop-Location
        }
        Write-Host "Verified @preview/$pkgName`:$pkgVersion via typst init & compile."
    } finally {
        if (Test-Path $tempInit) {
            Remove-Item -Recurse -Force $tempInit
        }
    }
}
