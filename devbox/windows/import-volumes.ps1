#Requires -Version 7.0
<#
.SYNOPSIS
    Restore Docker volumes exported by devbox/migrate/wsl-export.zsh into the Docker VMM engine.

.DESCRIPTION
    Each <volume>.tgz in the migrate folder becomes a volume of the same name, so a compose
    project finds its data (portal_dbdata, …) exactly as before. The <volume>.labels.json
    written alongside restores the compose labels, so compose adopts the volume instead of
    warning that it "was not created by Docker Compose".

    Idempotent: a volume that already holds data is skipped unless -Force.

.PARAMETER From
    Folder holding the tarballs. Default $env:DEVBOX_HOME\migrate.

.PARAMETER Force
    Restore over a volume that already has data (its contents are replaced).
#>
[CmdletBinding()]
param(
    [string] $From,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
if (-not $From) {
    $devHome = $env:DEVBOX_HOME
    if (-not $devHome) { $devHome = [Environment]::GetEnvironmentVariable('DEVBOX_HOME', 'User') }
    if (-not $devHome) { throw 'DEVBOX_HOME is not set — pass -From or run setup.ps1' }
    $From = Join-Path $devHome 'migrate'
}

$tarballs = @(Get-ChildItem -Path $From -Filter '*.tgz' -File)
if (-not $tarballs.Count) { Write-Host "No *.tgz in ${From}"; return }

foreach ($tarball in $tarballs) {
    $volume = $tarball.BaseName
    & docker volume inspect $volume 2>$null | Out-Null
    $exists = $LASTEXITCODE -eq 0

    if ($exists) {
        $firstEntry = & docker run --rm -v "${volume}:/v:ro" alpine:3 sh -c 'ls -A /v | head -n 1'
        if ($firstEntry -and -not $Force) {
            Write-Host "  • ${volume}: already has data — skipped (use -Force to replace)" -ForegroundColor DarkGray
            continue
        }
    } else {
        $labelArgs = @()
        $labelsFile = Join-Path $From "${volume}.labels.json"
        if (Test-Path $labelsFile) {
            $labels = Get-Content -Raw $labelsFile | ConvertFrom-Json -AsHashtable
            if ($labels) { foreach ($key in $labels.Keys) { $labelArgs += @('--label', "${key}=$($labels[$key])") } }
        }
        & docker volume create @labelArgs $volume | Out-Null
    }

    & docker run --rm -v "${volume}:/v" -v "${From}:/in:ro" alpine:3 sh -c "find /v -mindepth 1 -delete && tar -C /v -xzf '/in/$($tarball.Name)'"
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  ✓ ${volume} restored from $($tarball.Name)" -ForegroundColor Green
    } else {
        Write-Host "  ✗ ${volume}: restore failed" -ForegroundColor Red
    }
}
