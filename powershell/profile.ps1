#=======================================================================================
# PowerShell 7 profile — dotfiles entry point
#
# Linked from $PROFILE.CurrentUserAllHosts by install.ps1. Mirrors the role of .zshrc:
# interactive setup only. PowerShell has no .zshenv/.zprofile split, so environment
# variables that must exist for non-interactive sessions belong in the machine
# environment (setx / System Properties), NOT here.
#
# Load order matters: PSReadLine before tool key bindings,
# aliases last so they can shadow anything a module defined.
#=======================================================================================

param([switch] $WarmStartupCache)

# Skip service and embedded hosts. ConsoleHost also loads profiles for pwsh -Command.
if (-not $WarmStartupCache -and (-not [Environment]::UserInteractive -or $Host.Name -eq 'Default Host')) { return }

# Keep the first launch's measurements across reloads. Never print during startup.
$script:TimeStartup = $env:DOTFILES_STARTUP_TIMING -eq '1' -and -not $global:DotfilesStartupMs
if ($script:TimeStartup) {
    $entered = [DateTime]::UtcNow
    $script:StartupClock = [Diagnostics.Stopwatch]::StartNew()
    $started = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime()
    $global:DotfilesStartupMs = [ordered]@{ BeforeProfile = [math]::Round(($entered - $started).TotalMilliseconds) }
    $script:StartupMark = 0
    function Add-DotfilesStartupTiming([string] $Stage) {
        $now = $script:StartupClock.ElapsedMilliseconds
        $global:DotfilesStartupMs[$Stage] = $now - $script:StartupMark
        $script:StartupMark = $now
    }
}

# $PSScriptRoot points at the directory of the file PowerShell *opened*, which for the
# symlinked $PROFILE is ~/.config/powershell — not this repo. Resolve the link so the
# fragments below are found next to the real profile.ps1 rather than beside the symlink.
# A file that must sit beside the real profile.ps1. Any resolution result that does not
# contain it is wrong, however plausible the path looks — so every candidate is verified
# rather than trusted.
$script:ProfileAnchor = 'aliases.ps1'

$script:ProfileDir = $PSScriptRoot
try {
    $self = Get-Item -LiteralPath $PSCommandPath -Force -ErrorAction Stop
    if ($self.LinkType -eq 'SymbolicLink') {

        # ORDER MATTERS, and ResolveLinkTarget($true) is deliberately LAST.
        #
        # `$true` means "return the final target" and is the obvious call, but it is
        # wrong for a link pointing at a UNC path: it splices the raw reparse data
        # (\??\UNC\server\share\...) onto the link's own directory, producing e.g.
        #
        #   \\wsl.localhost\Ubuntu\home\$USER\.dotfiles\UNC\wsl.localhost\...\profile.ps1
        #
        # from a link whose target is plainly \\wsl.localhost\...\powershell\profile.ps1.
        # ProfileDir then points somewhere that exists in name only, every fragment
        # Test-Path fails, and the profile loads as a silent no-op — no aliases, no
        # prompt, no keybindings, with nothing logged. The raw LinkTarget is correct, so
        # it goes first.
        $candidates = [System.Collections.Generic.List[string]]::new()

        foreach ($raw in @($self.LinkTarget, @($self.Target)[0])) {
            if ($raw) { $candidates.Add($raw) }
        }
        foreach ($final in @($false, $true)) {
            try {
                $r = $self.ResolveLinkTarget($final)
                if ($r -and $r.FullName) { $candidates.Add($r.FullName) }
            } catch {
                # This overload throws on some link/filesystem combinations; the raw
                # target above is the answer in those cases anyway.
            }
        }

        foreach ($candidate in $candidates) {
            $target = $candidate
            # Target may be relative on older link representations.
            if (-not [IO.Path]::IsPathRooted($target)) {
                $target = Join-Path (Split-Path -Parent $PSCommandPath) $target
            }
            $dir = Split-Path -Parent $target
            if ($dir -and (Test-Path -LiteralPath (Join-Path $dir $script:ProfileAnchor))) {
                $script:ProfileDir = $dir
                break
            }
        }
    }
} catch {
    # Keep $PSScriptRoot; a stub profile that dot-sources the repo copy lands here too.
}

$script:DotfilesRoot = Split-Path -Parent $script:ProfileDir
$env:DOTFILES_ROOT = $script:DotfilesRoot

#---------------------------------------------------------------------------------------
# Helpers shared by the sourced fragments
#---------------------------------------------------------------------------------------

# Keep unchanged directory listings across PATH changes and profile reloads.
if (-not $script:PathTimes) {
    $script:PathFiles = @{}
    $script:PathTimes = @{}
}

function Reset-PathCommandMap {
    if (-not $IsWindows) { return }
    $script:PathSnapshot = [string]$env:PATH
    $script:ExtensionSnapshot = $env:PATHEXT
    $script:PathExtensions = if ($env:PATHEXT) {
        $env:PATHEXT.Split(';', [StringSplitOptions]::RemoveEmptyEntries)
    } else { '.COM', '.EXE', '.BAT', '.CMD' }
    $script:PathCommands = @{}
    $stem = [Func[string,string]][IO.Path]::GetFileNameWithoutExtension
    $script:PathDirs = foreach ($entry in $script:PathSnapshot.Split([IO.Path]::PathSeparator)) {
        $dir = $entry.Trim('"')
        if (-not $dir) { continue }
        try {
            $info = [IO.DirectoryInfo]::new($dir)
            if (-not $info.Exists) { continue }
            if ($script:PathTimes[$dir] -ne $info.LastWriteTimeUtc) {
                $script:PathFiles[$dir] = [Linq.Enumerable]::ToLookup(
                    [IO.Directory]::EnumerateFiles($dir), $stem, [StringComparer]::OrdinalIgnoreCase)
                $script:PathTimes[$dir] = $info.LastWriteTimeUtc
            }
        } catch [UnauthorizedAccessException], [IO.IOException], [ArgumentException], [NotSupportedException] {
            continue
        }
        $dir
    }
}

function Test-Command {
    param([Parameter(Mandatory)][string] $Name)
    return $null -ne (Get-CommandPath $Name)
}

function Get-CommandPath {
    param([Parameter(Mandatory)][string] $Name)

    if (-not $IsWindows) {
        return $ExecutionContext.InvokeCommand.GetCommand($Name, 'Application').Path
    }
    if ([string]$env:PATH -ne $script:PathSnapshot -or $env:PATHEXT -ne $script:ExtensionSnapshot) {
        Reset-PathCommandMap
    } elseif ($script:PathCommands.ContainsKey($Name)) {
        $cached = $script:PathCommands[$Name]
        if ($cached -and [IO.File]::Exists($cached)) { return $cached }
        # A tool can be installed or removed while this tab is open.
        Reset-PathCommandMap
    }

    # A mise shim directory can contain both a Unix script and a Windows .cmd.
    # Resolve extensions in PATHEXT order within each directory, before moving on.
    # Only inspect extensions in directories that actually contain this name.
    $stem = $Name
    $extensions = $script:PathExtensions
    if ([IO.Path]::GetExtension($Name) -in $extensions) {
        $stem = [IO.Path]::GetFileNameWithoutExtension($Name)
        $extensions = @([IO.Path]::GetExtension($Name))
    }
    foreach ($dir in $script:PathDirs) {
        $files = $script:PathFiles[$dir]
        if (-not $files.Contains($stem)) { continue }
        foreach ($ext in $extensions) {
            foreach ($candidate in $files[$stem]) {
                if ([IO.Path]::GetExtension($candidate) -eq $ext -and [IO.File]::Exists($candidate)) {
                    $script:PathCommands[$Name] = $candidate
                    return $candidate
                }
            }
        }
    }
    $script:PathCommands[$Name] = $null
    return $null
}

$script:PathSnapshot = $null

# These generators embed session state, so each shell needs fresh output.
# Starting a Windows app alias can itself block for longer than the generator.
function Start-ToolInitProcess([string] $File, [string[]] $Arguments) {
    if (-not $IsWindows -or $File -notlike '*.exe' -or $PWD.Provider.Name -ne 'FileSystem') {
        # Command shims need PowerShell's launcher.
        return @{ File = $File; Arguments = $Arguments }
    }

    $process = [Diagnostics.Process]::new()
    $info = $process.StartInfo
    $info.FileName = $File
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    $info.WorkingDirectory = $PWD.ProviderPath
    $info.RedirectStandardOutput = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    # Snapshot the environment before subsequent profile steps can change it.
    $null = $info.Environment
    # Only run the .NET method off-thread. PowerShell stays in this runspace.
    $started = [Threading.Tasks.Task]::Run([Func[bool]]$process.Start)
    return @{ Process = $process; Started = $started }
}

function Receive-ToolInitScript($Pending) {
    $process = $Pending.Process
    if ($process) {
        try {
            [void]$Pending.Started.GetAwaiter().GetResult()
            # Drain the pipe before waiting for exit, including large mise scripts.
            $code = $process.StandardOutput.ReadToEnd()
            $process.WaitForExit()
            $global:LASTEXITCODE = $process.ExitCode
        } catch [ComponentModel.Win32Exception], [IO.IOException], [InvalidOperationException] {
            Write-Warning "dotfiles: could not launch $($process.StartInfo.FileName): $($_.Exception.Message)"
            return
        } finally {
            $process.Dispose()
        }
    } else {
        if (-not [IO.File]::Exists($Pending.File)) { return }
        $arguments = $Pending.Arguments
        $code = & $Pending.File @arguments | Out-String
    }
    if ($LASTEXITCODE -eq 0) { return $code }
}

function Get-InitHash([string] $Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))
        return [BitConverter]::ToString($hash).Replace('-', '')
    } finally { $sha.Dispose() }
}

function Test-ToolInitScript([string] $File, [string] $Signature) {
    if (-not [IO.File]::Exists($File)) { return $false }
    try { $text = [IO.File]::ReadAllText($File) }
    catch [IO.IOException], [UnauthorizedAccessException] { return $false }
    # A truncated script can still parse. Check every byte of the validated output.
    $end = $text.IndexOf([char]10)
    if ($end -ne 131) { return $false } # "# " + two SHA256 hex strings and one space
    $header = $text.Substring(0, $end)
    if ($Signature -and -not $header.StartsWith("# $Signature ")) { return $false }
    return $header.EndsWith(" $(Get-InitHash $text.Substring($end + 1))")
}

# Callers dot-source the returned path or script block in their own scope so
# aliases and functions survive the return from this helper.
function Get-ToolInitScript {
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_.-]+$')][string] $Name,
        [Parameter(Mandatory)][scriptblock] $Generator,
        [string] $Variant,
        [string] $ConfigFile
    )

    $exe = Get-CommandPath $Name
    if (-not $exe) { return $null }

    $stamp = [IO.FileInfo]::new($exe)
    if (-not $stamp.Exists) { return }
    $cacheRoot = if ($IsWindows -and $env:LOCALAPPDATA) { $env:LOCALAPPDATA }
                 elseif ($env:XDG_CACHE_HOME) { $env:XDG_CACHE_HOME }
                 else { [IO.Path]::Combine($HOME, '.cache') }
    $cacheDir = [IO.Path]::Combine($cacheRoot, 'dotfiles-pwsh')
    # Atuin reads settings during generation. Identical configs in disposable
    # history directories should reuse one entry even when their paths differ.
    $config = ''
    if ($ConfigFile -and [IO.File]::Exists($ConfigFile)) {
        try { $config = [IO.File]::ReadAllText($ConfigFile) }
        catch [IO.IOException], [UnauthorizedAccessException] { return }
    }
    $identity = [Environment]::MachineName, $PSVersionTable.PSVersion,
        [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture, $stamp.FullName, $Variant, $config
    $key = Get-InitHash ($identity -join [char]0)
    $cacheFile = [IO.Path]::Combine($cacheDir, "$Name-$key.ps1")
    $signature = Get-InitHash "$($stamp.LastWriteTimeUtc.Ticks):$($stamp.Length):$Generator"
    if (Test-ToolInitScript $cacheFile $signature) { return $cacheFile }

    # Serialize cold starts before spawning a generator. A stalled tab cannot
    # block the entire profile, and atomic rename also works without a mutex.
    $mutex = $null
    $locked = $false
    try {
        try {
            $mutex = [Threading.Mutex]::new($false, "dotfiles-pwsh-$key")
            $locked = $mutex.WaitOne(2000)
        } catch [Threading.AbandonedMutexException] { $locked = $true }
        catch [UnauthorizedAccessException], [IO.IOException], [PlatformNotSupportedException] { }
        if (Test-ToolInitScript $cacheFile $signature) { return $cacheFile }

        # A shim must never auto-install missing tools during profile load.
        $previousAutoInstall = $env:MISE_EXEC_AUTO_INSTALL
        $env:MISE_EXEC_AUTO_INSTALL = '0'
        $global:LASTEXITCODE = 0
        try {
            $generated = & $Generator $exe | Out-String
        } catch {
            Write-Warning "dotfiles: '${Name}' init failed: $($_.Exception.Message)"
            return
        } finally {
            $env:MISE_EXEC_AUTO_INSTALL = $previousAutoInstall
        }
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($generated)) { return }
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($generated, [ref]$null, [ref]$parseErrors)
        if ($parseErrors -or -not $ast.EndBlock.Statements.Count) {
            Write-Warning "dotfiles: '${Name}' generated an invalid init script"
            return
        }

        $tempFile = [IO.Path]::Combine($cacheDir, [IO.Path]::GetRandomFileName())
        try {
            $null = [IO.Directory]::CreateDirectory($cacheDir)
            $header = "# $signature $(Get-InitHash $generated)" + [char]10
            [IO.File]::WriteAllText($tempFile, $header + $generated)
            [IO.File]::Move($tempFile, $cacheFile, $true)
            return $cacheFile
        } catch [IO.IOException], [UnauthorizedAccessException] {
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction Ignore
            if ((Get-ExecutionPolicy) -notin 'Restricted', 'AllSigned') { return $ast.GetScriptBlock() }
        }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        if ($mutex) { $mutex.Dispose() }
    }
}

#---------------------------------------------------------------------------------------
# Fragments
#---------------------------------------------------------------------------------------

# hooks.ps1 runs last. It registers a LocationChangedAction that zoxide's `cd`
# (installed in tools.ps1) triggers, and aliases.ps1 may define functions it calls.
$script:LoadedFragments = 0
if ($script:TimeStartup) { Add-DotfilesStartupTiming 'Setup' }

# Start generation before tools.ps1 sets up the environment for the live hook.
$miseExe = $null
$miseInit = $null
$toolsPath = Join-Path $script:ProfileDir 'tools.ps1'
$hasTools = [IO.File]::Exists($toolsPath)
if ($hasTools) {
    $miseExe = Get-CommandPath 'mise'
}
if ($miseExe) {
    $miseConfig = Join-Path $script:DotfilesRoot 'config/mise/config.toml'
    if (-not $env:MISE_CONFIG_FILE -and [IO.File]::Exists($miseConfig)) {
        $env:MISE_CONFIG_FILE = $miseConfig
    }
    # Even with the OS gate, resolving this plugin runs a bash script on Windows.
    if (-not $env:MISE_DISABLE_TOOLS) { $env:MISE_DISABLE_TOOLS = 'asdf:mise-plugins/mise-vim' }
    if (-not $env:MISE_WINDOWS_SHIM_MODE) { $env:MISE_WINDOWS_SHIM_MODE = 'file' }
    if (-not $WarmStartupCache) { $miseInit = Start-ToolInitProcess $miseExe @('activate', 'pwsh') }
}

if ($WarmStartupCache) {
    # Maintenance runs this file in a fresh process against the just-deployed code.
    # Skip interactive hooks, local overrides and any project-specific activation.
    $ErrorActionPreference = 'Stop'
    . $toolsPath
    return
}

if ($script:TimeStartup) { Add-DotfilesStartupTiming 'PathAndMiseStart' }
$loadReadLine = {
    $psrlPath = Join-Path $script:ProfileDir 'psreadline.ps1'
    if ([IO.File]::Exists($psrlPath)) {
        . $psrlPath
        $script:LoadedFragments++
        if ($script:TimeStartup) { Add-DotfilesStartupTiming 'psreadline.ps1' }
    }
}

# tools.ps1 loads the editor during the first directory hook. Keep it
# available even in a partial deployment without the tool integrations.
if ($hasTools) {
    try {
        . $toolsPath
        $script:LoadedFragments++
        if ($script:TimeStartup) { Add-DotfilesStartupTiming 'Completers' }
    } finally {
        # Drain the generator even when loading the fragment itself fails.
        if ($miseInit) { $null = Receive-ToolInitScript $miseInit }
    }
} else { . $loadReadLine }

foreach ($fragment in @('aliases.ps1', 'hooks.ps1')) {
    $path = Join-Path $script:ProfileDir $fragment
    if ([IO.File]::Exists($path)) {
        . $path
        $script:LoadedFragments++
        if ($script:TimeStartup) { Add-DotfilesStartupTiming $fragment }
    }
}

# Expose the switches for Tab completion before loading the maintenance helpers.
$script:MaintainPath = Join-Path $script:ProfileDir 'maintain.ps1'
if ([IO.File]::Exists($script:MaintainPath)) {
    function script:maintain {
        [CmdletBinding()]
        param(
            [switch] $Install,
            [switch] $NoInstall,
            [ValidateNotNullOrEmpty()][string[]] $Only,
            [ValidateNotNullOrEmpty()][string[]] $Skip,
            [switch] $Plan,
            [switch] $SkipCleanup,
            [switch] $Elevate,
            [switch] $NoElevate,
            [switch] $Help
        )

        $loader = $function:maintain
        . $script:MaintainPath
        if ($function:maintain -eq $loader) {
            throw "Unable to load maintenance from $script:MaintainPath"
        }
        maintain @PSBoundParameters
    }
    Set-Alias -Name update-all -Value maintain -Scope Global -Force
}

# Never fail silently again. A wrong ProfileDir used to leave a shell that looked normal
# but had no aliases, no prompt and no keybindings, with nothing said about it.
if ($script:LoadedFragments -eq 0) {
    Write-Warning "dotfiles: no profile fragments found in '${script:ProfileDir}' — the profile loaded as a no-op."
    Write-Warning "dotfiles: `$PROFILE is '${PSCommandPath}'; check that its link target resolves to the repo's powershell/ directory."
}

# Machine-specific overrides — gitignored, mirrors config/zsh/local.zsh. Always last.
$localProfile = Join-Path $script:ProfileDir 'local.ps1'
if ([IO.File]::Exists($localProfile)) { . $localProfile }

if ($script:TimeStartup) {
    Add-DotfilesStartupTiming 'local.ps1'
    $global:DotfilesStartupMs.ProfileTotal = $script:StartupClock.ElapsedMilliseconds
    # Restore the actual prompt before calling it so later redraws pay nothing.
    $global:DotfilesFirstPrompt = $function:prompt
    function global:prompt {
        $function:global:prompt = $global:DotfilesFirstPrompt
        $clock = [Diagnostics.Stopwatch]::StartNew()
        try { & $global:DotfilesFirstPrompt }
        finally {
            $global:DotfilesStartupMs.FirstPrompt = $clock.ElapsedMilliseconds
            $script:StartupClock.Stop()
            $global:DotfilesStartupMs.ProcessToPrompt = $global:DotfilesStartupMs.BeforeProfile + $script:StartupClock.ElapsedMilliseconds
            $global:DotfilesFirstPrompt = $null
        }
    }
}
