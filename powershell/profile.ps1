#=======================================================================================
# PowerShell 7 profile — dotfiles entry point
#
# Linked from $PROFILE.CurrentUserAllHosts by install.ps1. Mirrors the role of .zshrc:
# interactive setup only. PowerShell has no .zshenv/.zprofile split, so environment
# variables that must exist for non-interactive sessions belong in the machine
# environment (setx / System Properties), NOT here.
#
# Load order matters: PSReadLine before tools (tools bind keys on top of it),
# aliases last so they can shadow anything a module defined.
#=======================================================================================

# Non-interactive sessions (scripts, CI, `pwsh -c ...`) get nothing but a fast exit.
if (-not [Environment]::UserInteractive -or $Host.Name -eq 'Default Host') { return }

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

# ZSH's `(( $+commands[cmd] ))`.
#
# The obvious implementation — Get-Command -CommandType Application — rescans every
# PATH directory on EVERY call and builds a full CommandInfo object. With ~25 probes
# across tools.ps1 and aliases.ps1 that measured ~615ms of a ~680ms startup.
#
# Instead the PATH is enumerated exactly once, lazily, into a name -> path map. Startup
# drops to roughly a tenth of that, and lookups afterwards are O(1).
$script:PathCommandMap = $null

function Get-PathCommandMap {
    if ($null -ne $script:PathCommandMap) { return $script:PathCommandMap }

    $map = [System.Collections.Generic.Dictionary[string, string]]::new(
        [StringComparer]::OrdinalIgnoreCase)

    # On Windows a bare name resolves through PATHEXT (fd -> fd.exe); on Unix the
    # filename is the command name and the executable bit decides.
    $pathExt = @()
    if ($IsWindows) {
        $raw = if ($env:PATHEXT) { $env:PATHEXT } else { '.COM;.EXE;.BAT;.CMD' }
        $pathExt = $raw -split ';' | Where-Object { $_ }
    }

    foreach ($dir in ($env:PATH -split [IO.Path]::PathSeparator)) {
        if ([string]::IsNullOrWhiteSpace($dir)) { continue }

        try {
            $files = [IO.Directory]::EnumerateFiles($dir)
        } catch {
            # Nonexistent or unreadable PATH entry — normal, skip it.
            continue
        }

        foreach ($file in $files) {
            $name = [IO.Path]::GetFileName($file)
            if (-not $map.ContainsKey($name)) { $map[$name] = $file }

            if ($IsWindows) {
                $ext = [IO.Path]::GetExtension($name)
                if ($ext -and ($pathExt -contains $ext)) {
                    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
                    if (-not $map.ContainsKey($stem)) { $map[$stem] = $file }
                }
            }
        }
    }

    $script:PathCommandMap = $map
    return $map
}

# The map is a snapshot of PATH as it stood at first probe. Anything that REWRITES PATH
# mid-profile — `mise activate` in tools.ps1 is the only such thing today — must drop it,
# or every later Test-Command still answers against the pre-activation PATH and reports
# mise-managed tools (node, npm, nvim, …) as absent. Fragments are dot-sourced by this
# file, so they share this scope and can call it directly.
function Reset-PathCommandMap {
    $script:PathCommandMap = $null
}

function Test-Command {
    param([Parameter(Mandatory)][string] $Name)
    return (Get-PathCommandMap).ContainsKey($Name)
}

function Get-CommandPath {
    param([Parameter(Mandatory)][string] $Name)

    $map = Get-PathCommandMap
    if ($map.ContainsKey($Name)) { return $map[$Name] }
    return $null
}

# Tool init scripts (`zoxide init`, `atuin init`, `oh-my-posh init`) cost a process spawn
# each. PowerShell has no zi-turbo equivalent, so cache the generated script and re-run
# the generator only when the tool binary itself changes.
#
# This returns the PATH TO the cached script rather than sourcing it, and callers must
# dot-source the result themselves:
#
#     $init = Get-ToolInitScript -Name 'zoxide' -Generator { zoxide init powershell }
#     if ($init) { . $init }
#
# That is not ceremony. Dot-sourcing *inside* this function would place the init
# script's functions and aliases in the function's own scope, where they are discarded
# the moment it returns — the tool would appear to load and then simply not exist.
function Get-ToolInitScript {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][scriptblock] $Generator
    )

    $exe = Get-CommandPath $Name
    if (-not $exe) { return $null }

    $cacheRoot = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME '.cache' }
    $cacheDir = Join-Path $cacheRoot 'dotfiles-pwsh'
    if (-not (Test-Path $cacheDir)) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    }

    # Key on the binary's identity, so an upgrade invalidates the cache automatically.
    $stamp = Get-Item $exe
    $key = "{0}-{1}-{2}" -f $Name, $stamp.LastWriteTimeUtc.Ticks, $stamp.Length
    $cacheFile = Join-Path $cacheDir "${key}.ps1"

    if (Test-Path $cacheFile) { return $cacheFile }

    # A generator can be a mise shim, and running a shim installs every missing tool in the
    # config first. Profile load must never start an install: a toolchain that failed to
    # install made every `reload` retry it and print the failure. Restored in finally.
    $previousAutoInstall = $env:MISE_EXEC_AUTO_INSTALL
    $env:MISE_EXEC_AUTO_INSTALL = '0'
    $global:LASTEXITCODE = 0
    try {
        $generated = & $Generator | Out-String
    } catch {
        Write-Warning "dotfiles: '${Name}' init failed: $($_.Exception.Message)"
        return $null
    } finally {
        $env:MISE_EXEC_AUTO_INSTALL = $previousAutoInstall
    }
    # A failed generator's partial output must not be cached as the tool's init script.
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($generated)) { return $null }

    # Nor may output that does not parse. A cache hit is never re-checked (parsing every
    # cached script costs ~70 ms per start), so a broken file written here would fail on
    # every start until the tool binary changed. Checking once, at write time, is cheap.
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($generated, [ref]$null, [ref]$parseErrors)
    if ($parseErrors) {
        Write-Warning "dotfiles: '${Name}' init script does not parse ($($parseErrors[0].Message)); not cached."
        return $null
    }

    # Only now drop stale generations, so a failed run above costs no working cache entry.
    # Never the current key: a shell starting alongside this one may already have published
    # it and be dot-sourcing it right now.
    Get-ChildItem -Path $cacheDir -Filter "${Name}-*.ps1" -ErrorAction SilentlyContinue |
        Where-Object FullName -ne $cacheFile |
        Remove-Item -Force -ErrorAction SilentlyContinue

    # Write a per-process temp file and rename it into place. Shells that start together
    # (Windows Terminal restoring tabs) all miss the cache and all regenerate; with
    # Set-Content straight onto the shared path, gh's cache once came out as a partial copy
    # with a whole second copy spliced into it: "Missing closing '}'" on every start. A
    # rename is atomic, so readers see a complete file or none. The .tmp suffix keeps it
    # out of the *.ps1 cleanup above.
    $tempFile = Join-Path $cacheDir "${key}.${PID}.tmp"
    Set-Content -LiteralPath $tempFile -Value $generated -Encoding UTF8
    try {
        Move-Item -LiteralPath $tempFile -Destination $cacheFile -Force -ErrorAction Stop
    } catch {
        # Another shell published this key first and holds it open; its copy is just as good.
        Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $cacheFile)) { return $null }
    }
    return $cacheFile
}

#---------------------------------------------------------------------------------------
# Fragments
#---------------------------------------------------------------------------------------

# hooks.ps1 last of the five: it registers a LocationChangedAction that zoxide's `cd`
# (installed in tools.ps1) triggers, and aliases.ps1 may define functions it calls.
#
# maintain.ps1 sits after aliases.ps1 because it calls `dotsync` and `Get-DotfilesSource`
# from there. Ordering is not strictly required — PowerShell resolves function calls at
# invocation time, not definition time — but declaring after the dependency keeps the
# file readable in load order.
$script:LoadedFragments = 0
foreach ($fragment in @('psreadline.ps1', 'tools.ps1', 'aliases.ps1', 'maintain.ps1', 'hooks.ps1')) {
    $path = Join-Path $script:ProfileDir $fragment
    if (Test-Path -LiteralPath $path) {
        . $path
        $script:LoadedFragments++
    }
}

# Never fail silently again. A wrong ProfileDir used to leave a shell that looked normal
# but had no aliases, no prompt and no keybindings, with nothing said about it.
if ($script:LoadedFragments -eq 0) {
    Write-Warning "dotfiles: no profile fragments found in '${script:ProfileDir}' — the profile loaded as a no-op."
    Write-Warning "dotfiles: `$PROFILE is '${PSCommandPath}'; check that its link target resolves to the repo's powershell/ directory."
}

# Machine-specific overrides — gitignored, mirrors config/zsh/local.zsh. Always last.
$localProfile = Join-Path $script:ProfileDir 'local.ps1'
if (Test-Path $localProfile) { . $localProfile }
