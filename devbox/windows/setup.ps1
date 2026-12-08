#Requires -Version 7.0
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Bootstrap a devbox laptop: Dev Drive, DEVBOX_HOME, Docker Desktop (Docker VMM), this
    machine's projects, and the shared Node workbench container.

.DESCRIPTION
    Idempotent — every step checks existing state first and reports what it skipped. Safe to
    re-run after a reboot, a Docker Desktop upgrade, or an edit to this machine's project list.

    Run from an ELEVATED PowerShell 7 session (Windows features and the Dev Drive need it):
        pwsh -ExecutionPolicy Bypass -File \\wsl.localhost\<Distro>\home\<user>\.dotfiles\devbox\windows\setup.ps1

    Layout it produces (DEVBOX_HOME, a user environment variable):
        <Dev Drive>:\devhome\
            Projects\          repos from devbox\projects\<computername>.txt
            .dotfiles\         a clone of this repo (containers mount it)
            .config\claude\    Claude Code config, shared by every container
            .config\codex\
            .config\git\identity.gitconfig   git identity, kept out of the tracked repo
            .ssh\              copied from %USERPROFILE%\.ssh
            migrate\           volume tarballs from devbox/migrate/wsl-export.zsh

.PARAMETER DevDriveLetter
    Use this letter for a NEW Dev Drive, or pick this one among several existing. Default:
    the first existing Dev Drive, else the first free letter from D.

.PARAMETER DevDriveSizeGB
    Maximum size of a new VHDX-backed Dev Drive. It is dynamically expanding, so this is a
    ceiling, not an allocation. Default 200.

.PARAMETER VhdPath
    Where a new Dev Drive's VHDX lives. Default %SystemDrive%\DevDrives\devhome.vhdx.

.PARAMETER SkipDocker
    Skip installing/checking Docker Desktop and starting the workbench.

.PARAMETER SkipClone
    Skip cloning the dotfiles repo and this machine's projects.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[D-Zd-z]$')]
    [string] $DevDriveLetter,
    [ValidateRange(32, 4096)]
    [int] $DevDriveSizeGB = 200,
    [string] $VhdPath = "$env:SystemDrive\DevDrives\devhome.vhdx",
    [string] $HomeFolder = 'devhome',
    [switch] $SkipDocker,
    [switch] $SkipClone
)

$ErrorActionPreference = 'Stop'
$script:DotfilesRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).ProviderPath
$script:Done = @()
$script:Failed = @()
$script:ManualSteps = @()
$script:RebootNeeded = $false
$minDockerDesktop = [version] '4.101.0'

function Write-Step { param([string] $Message) Write-Host "`n▶ ${Message}" -ForegroundColor Cyan }
function Write-Ok   { param([string] $Message) Write-Host "  ✓ ${Message}" -ForegroundColor Green; $script:Done += $Message }
function Write-Skip { param([string] $Message) Write-Host "  • ${Message}" -ForegroundColor DarkGray }
function Write-Warn { param([string] $Message) Write-Host "  ⚠ ${Message}" -ForegroundColor Yellow }
function Add-Failure { param([string] $Message) Write-Warn $Message; $script:Failed += $Message }

# A repo on \\wsl.localhost\ is owned by a Linux uid, which git on Windows calls "dubious
# ownership" and refuses. safe.directory=* is scoped to these calls only.
function Invoke-Git { & git -c 'safe.directory=*' @args }

#---------------------------------------------------------------------------------------
# 1. Preflight
#---------------------------------------------------------------------------------------
Write-Step 'Preflight'
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw "Docker VMM needs x86_64 Windows; this is $env:PROCESSOR_ARCHITECTURE. Stay on the WSL 2 backend."
}
$build = [Environment]::OSVersion.Version.Build
if ($build -lt 22621) {
    throw "Dev Drive needs Windows 11 22H2 or later (build 22621); this is build $build."
}
Write-Skip "x86_64, Windows build $build"

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Warn 'git not found — installing Git for Windows'
    winget install --id Git.Git -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
    $env:PATH = "$env:ProgramFiles\Git\cmd;$env:PATH"
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git is still missing after winget install Git.Git' }
    Write-Ok 'Git for Windows installed'
}

#---------------------------------------------------------------------------------------
# 2. Windows features Docker VMM runs on
#---------------------------------------------------------------------------------------
Write-Step 'Windows features'
foreach ($feature in 'HypervisorPlatform', 'VirtualMachinePlatform') {
    $state = (Get-WindowsOptionalFeature -Online -FeatureName $feature).State
    if ($state -eq 'Enabled') {
        Write-Skip "${feature} already enabled"
        continue
    }
    $result = Enable-WindowsOptionalFeature -Online -FeatureName $feature -All -NoRestart
    if ($result.RestartNeeded) { $script:RebootNeeded = $true }
    Write-Ok "${feature} enabled"
}

#---------------------------------------------------------------------------------------
# 3. Dev Drive
#
# ReFS with Defender's performance mode: realtime scanning is what makes node_modules,
# composer and git slow on a plain NTFS folder. Backed by a dynamically expanding VHDX so no
# repartitioning is needed. A VHDX does not reattach by itself after a reboot, so a startup
# task mounts it — before any logon, hence before Docker Desktop starts and looks for the
# shared drive (a drive that appears later needs File sharing → Apply & restart).
#---------------------------------------------------------------------------------------
Write-Step 'Dev Drive'

function Get-DevDriveLetters {
    Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystemType -eq 'ReFS' } | ForEach-Object {
        $query = (& fsutil devdrv query "$($_.DriveLetter):" 2>&1) -join ' '
        if ($query -match 'This is a (trusted )?developer volume') { [string] $_.DriveLetter }
    }
}

function Get-FreeDriveLetter {
    $used = (Get-PSDrive -PSProvider FileSystem).Name
    'D'..'Z' | Where-Object { $_ -notin $used } | Select-Object -First 1
}

$existing = @(Get-DevDriveLetters)
$letter = $null
if ($DevDriveLetter -and ($existing -contains $DevDriveLetter.ToUpper())) {
    $letter = $DevDriveLetter.ToUpper()
    Write-Skip "using existing Dev Drive ${letter}:"
} elseif ($existing.Count -gt 0 -and -not $DevDriveLetter) {
    $letter = $existing[0]
    Write-Skip "using existing Dev Drive ${letter}:$(if ($existing.Count -gt 1) { " (also found: $($existing[1..99] -join ', '))" })"
} else {
    if (-not (Test-Path $VhdPath)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $VhdPath) | Out-Null
        $script = New-TemporaryFile
        Set-Content -Path $script -Value "create vdisk file=`"$VhdPath`" maximum=$($DevDriveSizeGB * 1024) type=expandable"
        diskpart /s $script | Out-Null
        Remove-Item $script
        if (-not (Test-Path $VhdPath)) { throw "diskpart did not create ${VhdPath}" }
        Write-Ok "created ${VhdPath} (expandable, ${DevDriveSizeGB} GB max)"
    }
    if (-not (Get-DiskImage -ImagePath $VhdPath).Attached) {
        Mount-DiskImage -ImagePath $VhdPath | Out-Null
    }
    $disk = Get-DiskImage -ImagePath $VhdPath | Get-Disk
    if ($disk.PartitionStyle -eq 'RAW') {
        $letter = if ($DevDriveLetter) { $DevDriveLetter.ToUpper() } else { Get-FreeDriveLetter }
        Initialize-Disk -Number $disk.Number -PartitionStyle GPT
        $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter $letter
        Format-Volume -Partition $partition -DevDrive -FileSystem ReFS -NewFileSystemLabel $HomeFolder -Confirm:$false -Force | Out-Null
        Write-Ok "formatted Dev Drive ${letter}:"
    } else {
        $letter = [string] ($disk | Get-Partition | Where-Object DriveLetter | Select-Object -First 1).DriveLetter
        if (-not $letter) { throw "${VhdPath} is attached but has no drive letter — assign one in Disk Management" }
        Write-Skip "VHDX already formatted, mounted at ${letter}:"
    }
}

if ((Test-Path $VhdPath) -and (Get-DiskImage -ImagePath $VhdPath).Attached) {
    $taskName = 'devbox-mount-devdrive'
    if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
        Write-Skip "startup task ${taskName} already registered"
    } else {
        $command = "if (-not (Get-DiskImage -ImagePath '$VhdPath').Attached) { Mount-DiskImage -ImagePath '$VhdPath' }"
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -Command `"$command`""
        $trigger = New-ScheduledTaskTrigger -AtStartup
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -RunLevel Highest
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal | Out-Null
        Write-Ok "startup task ${taskName} mounts the VHDX at boot"
    }
}

#---------------------------------------------------------------------------------------
# 4. DEVBOX_HOME
#---------------------------------------------------------------------------------------
Write-Step 'DEVBOX_HOME'
$devHome = "${letter}:\${HomeFolder}"
foreach ($sub in 'Projects', '.config\claude', '.config\codex', '.config\git', '.ssh', 'migrate') {
    New-Item -ItemType Directory -Force -Path (Join-Path $devHome $sub) | Out-Null
}
if ([Environment]::GetEnvironmentVariable('DEVBOX_HOME', 'User') -eq $devHome) {
    Write-Skip "DEVBOX_HOME already ${devHome}"
} else {
    [Environment]::SetEnvironmentVariable('DEVBOX_HOME', $devHome, 'User')
    Write-Ok "DEVBOX_HOME=${devHome} (user environment; restart VS Code / terminals to pick it up)"
}
$env:DEVBOX_HOME = $devHome

# Must exist as a FILE before any container starts: Docker creates a missing bind source
# as a directory, which git then fails to read as an include.
$identityFile = Join-Path $devHome '.config\git\identity.gitconfig'
$gitName = (& git config --global user.name) 2>$null
$gitEmail = (& git config --global user.email) 2>$null
if ($gitName -and $gitEmail) {
    $identity = "[user]`n`tname = ${gitName}`n`temail = ${gitEmail}`n"
    if ((Test-Path $identityFile) -and ((Get-Content -Raw $identityFile) -eq $identity)) {
        Write-Skip 'git identity unchanged'
    } else {
        Set-Content -Path $identityFile -Value $identity -NoNewline
        Write-Ok "git identity → ${identityFile}"
    }
} elseif (-not (Test-Path $identityFile)) {
    New-Item -ItemType File -Path $identityFile | Out-Null
    $script:ManualSteps += "Set git identity on Windows (git config --global user.name/user.email), then re-run — ${identityFile} is empty"
}

$sshSource = Join-Path $env:USERPROFILE '.ssh'
$sshTarget = Join-Path $devHome '.ssh'
if (Test-Path $sshSource) {
    $copied = 0
    foreach ($file in Get-ChildItem -File $sshSource) {
        $dest = Join-Path $sshTarget $file.Name
        if (-not (Test-Path $dest)) { Copy-Item $file.FullName $dest; $copied++ }
    }
    if ($copied) { Write-Ok "copied ${copied} file(s) from ${sshSource}" } else { Write-Skip '.ssh up to date' }
} else {
    $script:ManualSteps += "No ${sshSource} — run powershell\install.ps1 (it copies the SSH keys) before cloning private repos"
}

#---------------------------------------------------------------------------------------
# 5. Dotfiles + this machine's projects
#---------------------------------------------------------------------------------------
if ($SkipClone) {
    Write-Step 'Clone (skipped: -SkipClone)'
} else {
    Write-Step 'Dotfiles clone'
    $dotfilesTarget = Join-Path $devHome '.dotfiles'
    if (Test-Path (Join-Path $dotfilesTarget '.git')) {
        Write-Skip "${dotfilesTarget} already cloned (pull it yourself to update)"
    } else {
        $origin = Invoke-Git -C $script:DotfilesRoot remote get-url origin
        Invoke-Git clone -c core.autocrlf=false $origin $dotfilesTarget
        if ($LASTEXITCODE -eq 0) { Write-Ok "cloned dotfiles → ${dotfilesTarget}" } else { Add-Failure "git clone ${origin} failed" }
    }

    Write-Step "Projects for $($env:COMPUTERNAME)"
    $listName = "$($env:COMPUTERNAME.ToLower()).txt"
    $list = Join-Path $script:DotfilesRoot "devbox\projects\${listName}"
    if (-not (Test-Path $list)) {
        $script:ManualSteps += "No devbox\projects\${listName} — generate it on this machine with devbox/export-projects.zsh, or write one (name<TAB>git-url[<TAB>branch])"
        Write-Warn "no project list ${list}"
    } else {
        foreach ($line in Get-Content $list) {
            if ($line -match '^\s*(#|$)') { continue }
            $name, $url, $branch = $line -split "`t"
            $target = Join-Path $devHome "Projects\${name}"
            if (Test-Path $target) { Write-Skip "${name} present"; continue }
            if (-not $url -or $url -eq '-') { Write-Warn "${name}: no remote recorded — copy it with devbox/migrate/wsl-export.zsh"; continue }
            $cloneArgs = @('clone', '-c', 'core.autocrlf=false')
            if ($branch) { $cloneArgs += @('--branch', $branch) }
            Invoke-Git @cloneArgs $url $target
            if ($LASTEXITCODE -eq 0) { Write-Ok "cloned ${name}" } else { Add-Failure "git clone ${name} (${url}) failed" }
        }
    }
}

#---------------------------------------------------------------------------------------
# 6. Docker Desktop on Docker VMM
#
# The VMM choice and the File sharing list are set in Docker Desktop's UI; this script does
# not write Docker's settings file, whose keys are not a documented interface. It checks the
# result instead: a bind mount of DEVBOX_HOME proves sharing works, and a WSL2 kernel in
# `docker info` means the engine is still on the WSL 2 backend.
#---------------------------------------------------------------------------------------
if ($SkipDocker) {
    Write-Step 'Docker (skipped: -SkipDocker)'
} else {
    Write-Step 'Docker Desktop'
    $uninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Docker Desktop'
    $installed = (Get-ItemProperty $uninstallKey -ErrorAction SilentlyContinue).DisplayVersion
    if (-not $installed) {
        winget install --id Docker.DockerDesktop -e --accept-package-agreements --accept-source-agreements
        Write-Ok 'Docker Desktop installed'
        $script:ManualSteps += 'Start Docker Desktop once, then re-run this script'
    } elseif ([version] $installed -lt $minDockerDesktop) {
        winget upgrade --id Docker.DockerDesktop -e --accept-package-agreements --accept-source-agreements
        Write-Ok "Docker Desktop ${installed} → upgraded (Docker VMM on Windows needs ${minDockerDesktop}+)"
    } else {
        Write-Skip "Docker Desktop ${installed}"
    }

    $dockerBin = "$env:ProgramFiles\Docker\Docker\resources\bin"
    if ((Test-Path $dockerBin) -and ($env:PATH -notlike "*${dockerBin}*")) { $env:PATH = "${dockerBin};$env:PATH" }

    & docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        $script:ManualSteps += 'Docker engine not reachable — start Docker Desktop, then re-run'
        Write-Warn 'Docker engine not reachable'
    } else {
        $kernel = & docker info --format '{{.KernelVersion}}'
        if ($kernel -match 'WSL2') {
            $script:ManualSteps += 'Docker Desktop → Settings → General → Virtual Machine Manager → Docker VMM → Apply & restart'
            Write-Warn "engine kernel ${kernel} — still on the WSL 2 backend"
        } else {
            Write-Skip "engine kernel ${kernel}"
        }

        & docker run --rm -v "${devHome}\Projects:/p:ro" alpine:3 true 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Skip "${letter}:\ is shared with Docker"
        } else {
            $script:ManualSteps += "Docker Desktop → Settings → Resources → File sharing → add ${letter}:\ → Apply & restart"
            Write-Warn "bind mount of ${devHome}\Projects failed — ${letter}:\ is not shared yet"
        }

        & docker network inspect devbox 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Skip 'network devbox exists' }
        else { & docker network create devbox | Out-Null; Write-Ok 'created network devbox' }
    }

    # Settings for "Attach to Running Container", keyed by container name.
    $attachDir = Join-Path $env:APPDATA 'Code\User\globalStorage\ms-vscode-remote.remote-containers\nameConfigs'
    $attachSource = Join-Path $script:DotfilesRoot 'devbox\workbench\vscode-attach.json'
    $attachTarget = Join-Path $attachDir 'devbox-workbench.json'
    New-Item -ItemType Directory -Force -Path $attachDir | Out-Null
    if ((Test-Path $attachTarget) -and ((Get-FileHash $attachTarget).Hash -eq (Get-FileHash $attachSource).Hash)) {
        Write-Skip 'VS Code attach config unchanged'
    } else {
        Copy-Item $attachSource $attachTarget -Force
        Write-Ok "VS Code attach config → ${attachTarget}"
    }
}

#---------------------------------------------------------------------------------------
# Summary
#---------------------------------------------------------------------------------------
Write-Step 'Summary'
Write-Host "  DEVBOX_HOME = ${devHome}"
if ($script:Failed.Count) { $script:Failed | ForEach-Object { Write-Host "  ✗ $_" -ForegroundColor Red } }
if ($script:RebootNeeded) { $script:ManualSteps = @('Reboot Windows (features were enabled), then re-run') + $script:ManualSteps }
if ($script:ManualSteps.Count) {
    Write-Host "`n  Still to do:" -ForegroundColor Yellow
    $i = 0
    $script:ManualSteps | ForEach-Object { $i++; Write-Host "   ${i}. $_" -ForegroundColor Yellow }
} else {
    Write-Host "`n  Ready. Start the workbench:  pwsh $(Join-Path $devHome '.dotfiles\devbox\windows\devbox.ps1') up" -ForegroundColor Green
}
