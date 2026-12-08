#Requires -Version 7.0
<#
.SYNOPSIS
    Day-to-day devbox commands on Windows.

.EXAMPLE
    devbox.ps1 up                 # build/start the Node workbench and link dotfiles in it
    devbox.ps1 open vapi-tpv      # VS Code on a project (workbench, or its own .devcontainer)
    devbox.ps1 shell vapi-tpv     # zsh in the workbench, in that project
    devbox.ps1 status             # devbox containers and their memory
    devbox.ps1 down               # stop the workbench (volumes and toolchains are kept)

.NOTES
    Uses the dotfiles clone at $env:DEVBOX_HOME\.dotfiles, never a \\wsl.localhost\ path:
    the build context and bind sources must be on a drive Docker VMM shares.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('up', 'down', 'open', 'shell', 'status')]
    [string] $Command = 'status',

    [Parameter(Position = 1)]
    [string] $Project
)

$ErrorActionPreference = 'Stop'
$devHome = $env:DEVBOX_HOME
if (-not $devHome) { $devHome = [Environment]::GetEnvironmentVariable('DEVBOX_HOME', 'User') }
if (-not $devHome) { throw 'DEVBOX_HOME is not set — run devbox\windows\setup.ps1 first' }
$env:DEVBOX_HOME = $devHome

$container = 'devbox-workbench'
$compose = Join-Path $devHome '.dotfiles\devbox\workbench\compose.yml'
$containerHome = '/home/dev'

function ConvertTo-Hex { param([string] $Text) -join ([Text.Encoding]::UTF8.GetBytes($Text) | ForEach-Object { $_.ToString('x2') }) }

function Test-WorkbenchRunning {
    (& docker inspect -f '{{.State.Running}}' $container 2>$null) -eq 'true'
}

function Start-Workbench {
    & docker network inspect devbox 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { & docker network create devbox | Out-Null }
    & docker compose -f $compose up -d --build
    if ($LASTEXITCODE -ne 0) { throw 'docker compose up failed' }
    & docker exec $container bash "${containerHome}/.dotfiles/devbox/container/install.sh"
    if ($LASTEXITCODE -ne 0) { throw 'container install.sh failed' }
}

function Get-ProjectPath {
    if (-not $Project) { throw "usage: devbox.ps1 ${Command} <project>" }
    $path = Join-Path $devHome "Projects\${Project}"
    if (-not (Test-Path $path)) { throw "no such project: ${path}" }
    $path
}

switch ($Command) {
    'up' { Start-Workbench }

    'down' { & docker compose -f $compose down }

    'open' {
        $path = Get-ProjectPath
        $devcontainer = Join-Path $path '.devcontainer\devcontainer.json'
        if (Test-Path $devcontainer) {
            # The project brings its own container (e.g. portal). Read workspaceFolder with a
            # regex: devcontainer.json is JSONC, which ConvertFrom-Json cannot be trusted with.
            $match = Select-String -Path $devcontainer -Pattern '"workspaceFolder"\s*:\s*"([^"]+)"' | Select-Object -First 1
            $folder = if ($match) { $match.Matches[0].Groups[1].Value } else { "/workspaces/${Project}" }
            & code --folder-uri "vscode-remote://dev-container+$(ConvertTo-Hex $path)${folder}"
        } else {
            if (-not (Test-WorkbenchRunning)) { Start-Workbench }
            $authority = ConvertTo-Hex ('{"containerName":"/' + $container + '"}')
            & code --folder-uri "vscode-remote://attached-container+${authority}${containerHome}/Projects/${Project}"
        }
    }

    'shell' {
        $null = Get-ProjectPath
        if (-not (Test-WorkbenchRunning)) { Start-Workbench }
        & docker exec -it -w "${containerHome}/Projects/${Project}" $container zsh -l
    }

    'status' {
        & docker ps -a --filter 'network=devbox' --filter "name=${container}" --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
        & docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}'
    }
}
