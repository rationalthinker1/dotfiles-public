#=======================================================================================
# External tool integration
#
# Every block is guarded by a command/module availability check — this file must load
# cleanly on a machine where none of these are installed yet. Generated init scripts go
# through Get-ToolInitScript (defined in profile.ps1). Source shell hooks here and
# keep completion helpers in the module that owns their script block.
#=======================================================================================

#---------------------------------------------------------------------------------------
# Environment for the shared CLI tools (these configs are already tracked in the repo)
#---------------------------------------------------------------------------------------

# WinGet can leave an updated portable app in a versioned subdirectory with
# no link on PATH. Append only known, unambiguous installs for this session.
function Add-WinGetPackagePaths([hashtable] $Packages) {
    $root = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages"
    if (-not $IsWindows -or -not [IO.Directory]::Exists($root)) { return }
    $extra = foreach ($dir in [IO.DirectoryInfo]::new($root).GetDirectories('*_Microsoft.Winget.Source_*')) {
        $name = $Packages[$dir.Name.Split('_')[0]]
        if (-not $name -or (Test-Command $name)) { continue }
        $versions = $dir.GetDirectories("$name-*")
        if ($versions.Count -eq 1 -and [IO.File]::Exists("$($versions[0].FullName)\$name.exe")) {
            $versions[0].FullName
        }
    }
    if ($extra) { $env:PATH += ';' + ($extra -join ';') }
}

# Refresh our own defaults on reload without clobbering user overrides.
function Set-DotfilesDefault([string] $Name, [string] $Value) {
    $current = [Environment]::GetEnvironmentVariable($Name)
    if (-not $current -or $current -ceq $global:DotfilesToolEnv[$Name]) {
        [Environment]::SetEnvironmentVariable($Name, $Value)
        $global:DotfilesToolEnv[$Name] = $Value
    }
}
$defaults = "$PSScriptRoot/tool-defaults.ps1"
if ([IO.File]::Exists($defaults)) { . $defaults }
if ((Test-Command 'bat') -and -not $env:PAGER) { $env:PAGER = 'bat --plain' }

# Point ripgrep at the config already tracked in this repo, if it is reachable.
$rgConfig = Join-Path $script:DotfilesRoot 'config/ripgrep/.ripgreprc'
if ((Test-Command 'rg') -and (Test-Path $rgConfig) -and -not $env:RIPGREP_CONFIG_PATH) {
    $env:RIPGREP_CONFIG_PATH = $rgConfig
}

# Use the deployed Atuin config instead of its default under %APPDATA%.
$atuinConfig = Join-Path $script:DotfilesRoot 'config/atuin'
if ((Test-Command 'atuin') -and (Test-Path $atuinConfig) -and -not $env:ATUIN_CONFIG_DIR) {
    $env:ATUIN_CONFIG_DIR = $atuinConfig
}
if ($IsWindows -and $env:ATUIN_CONFIG_DIR -eq $atuinConfig) {
    # The Windows daemon can hold the history hook's pipe open. Daemon-fuzzy
    # still contacts it independently, so keep reads and writes on the same DB.
    if (-not $env:ATUIN_DAEMON__ENABLED) { $env:ATUIN_DAEMON__ENABLED = 'false' }
    if ($env:ATUIN_DAEMON__ENABLED -eq 'false' -and -not $env:ATUIN_SEARCH_MODE) {
        $env:ATUIN_SEARCH_MODE = 'fuzzy'
    }
}

if ($script:TimeStartup) { Add-DotfilesStartupTiming 'ToolConfig' }

# Recognize only the initial call to the stock Windows hook. A new hook
# implementation, a shim or a different activation format runs unmodified.
function Get-MiseInitialHookOffset([string] $Code, [string] $Exe) {
    if (-not $IsWindows -or $Exe -notlike '*.exe' -or $PWD.Provider.Name -ne 'FileSystem') { return }
    $hook = @'
function Global:_mise_hook {
    if ($env:MISE_SHELL -eq "pwsh"){
        $status = $global:LASTEXITCODE
        $output = & 'MISE_EXE' hook-env $args -s pwsh | Out-String
        if ($output -and $output.Trim()) {
            $output | Invoke-Expression
        }
        # mise hook-env will have set $LASTEXITCODE, restore previous value
        $global:LASTEXITCODE = $status
    }
}
'@
    # Never replace a call inside a function, comment or quoted PATH.
    $errors = $null
    $tree = [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$errors)
    if ($errors -or -not $tree.EndBlock) { return }
    $definition = $call = $null
    foreach ($statement in $tree.EndBlock.Statements) {
        if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $statement.Name -in '_mise_hook', 'Global:_mise_hook') {
            if ($definition) { return }
            $definition = $statement.Extent.Text.Replace("`r`n", "`n")
        } elseif ($statement -is [System.Management.Automation.Language.PipelineAst] -and
                  $statement.Extent.Text -ceq '_mise_hook') {
            if ($call -or -not $definition) { return }
            $call = $statement.Extent
        }
    }
    if ($call -and $definition -ceq $hook.Replace("`r`n", "`n").Replace('MISE_EXE', $Exe)) {
        return $call.StartOffset
    }
}

# Activation embeds PATH and the project's auto-install policy. Generate it
# for this directory and apply its environment before discovering other tools.
if (-not $WarmStartupCache) {
    try { $activation = if ($miseInit) { Receive-ToolInitScript $miseInit } }
    finally { $miseInit = $null }
    if ($script:TimeStartup) { Add-DotfilesStartupTiming 'MiseGenerate' }

    $hookOffset = if ($activation) { Get-MiseInitialHookOffset $activation $miseExe }
    if ($null -ne $hookOffset) {
        # Leave the hook definition intact for cd, prompt and later mise calls.
        $activation = $activation.Remove($hookOffset, '_mise_hook'.Length).Insert($hookOffset, '. $initialMiseHook')
        $initialMiseHook = {
            if ($env:MISE_SHELL -ne 'pwsh') { . $loadReadLine; return }
            $pendingHook = Start-ToolInitProcess $miseExe @('hook-env', '-s', 'pwsh')
            try {
                if ($script:TimeStartup) { Add-DotfilesStartupTiming 'MiseHookStart' }
                . $loadReadLine
            } finally {
                # Match the hook's local scope and preserve the caller's status.
                & {
                    $status = $global:LASTEXITCODE
                    try {
                        $output = Receive-ToolInitScript $pendingHook
                        if ($output -and $output.Trim()) { Invoke-Expression $output }
                    } finally { $global:LASTEXITCODE = $status }
                }
                $pendingHook = $null
            }
        }
    } else { . $loadReadLine }

    if ($activation) {
        Invoke-Expression $activation
        # Reactivation removes the old wrapper. Keep its replacement after the
        # function that called reload returns.
        if ($function:local:mise) { $function:script:mise = $function:local:mise }
        $activation = $initialMiseHook = $null
        if ($script:TimeStartup) { Add-DotfilesStartupTiming 'MiseActivate' }
    }
}

# Mise activation can restore the PATH it inherited before tool defaults loaded.
if ($wingetPackages) { Add-WinGetPackagePaths $wingetPackages }

# pnpm refuses every global command with ERR_PNPM_GLOBAL_BIN_DIR_NOT_IN_PATH until its
# global bin dir is on PATH. .zshenv handles this for zsh; `pnpm setup` would do it by
# rewriting the persistent user PATH, which this profile deliberately leaves alone.
if ($env:LOCALAPPDATA -and (Test-Command 'pnpm')) {
    if (-not $env:PNPM_HOME) { $env:PNPM_HOME = Join-Path $env:LOCALAPPDATA 'pnpm' }
    $pnpmBin = Join-Path $env:PNPM_HOME 'bin'
    if (($env:PATH -split [IO.Path]::PathSeparator) -notcontains $pnpmBin) {
        $env:PATH = "${pnpmBin}$([IO.Path]::PathSeparator)${env:PATH}"
    }
}

# .zshenv:54 sets EDITOR=vim for zsh. Nothing set it here, so `ref -e` and `note` had
# no editor to open. Prefer what is actually installed on Windows over a bare 'vim';
# notepad is the guaranteed backstop, since it ships with the OS.
#
# `code` is deliberately NOT in this chain: it forks and returns immediately, so an
# editor function would carry on before the file was saved. Set it explicitly WITH the
# blocking flag in local.ps1 if you want it — Invoke-Editor splits on whitespace:
#   $env:EDITOR = 'code --wait'
if (-not $env:EDITOR) {
    foreach ($candidate in @('nvim', 'vim', 'notepad')) {
        if (Test-Command $candidate) { $env:EDITOR = $candidate; break }
    }
}

if ($script:TimeStartup) { Add-DotfilesStartupTiming 'PnpmEditor' }

function Get-PoshStorePackage {
    # Importing the Appx module here costs more than starting the Store app.
    $packages = 'Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages'
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($packages)
    if (-not $key) { return }
    try { $ids = @($key.GetSubKeyNames() -like 'ohmyposh.cli_*__96v55e8n804z4') }
    finally { $key.Dispose() }
    if ($ids.Count -ne 1) { return }
    [Microsoft.Win32.Registry]::GetValue("HKEY_CURRENT_USER\$packages\$($ids[0])", 'PackageRootFolder', $null)
}

# Windows pays the Store activation cost on both init and the first render.
# Keep PATH and upgrades with the Store. Only the prompt uses this local copy.
function Get-PoshRenderer([string] $Exe) {
    if (-not $IsWindows -or $Exe -ne "$env:LOCALAPPDATA\Microsoft\WindowsApps\oh-my-posh.exe") {
        return $Exe
    }

    try {
        $root = Get-PoshStorePackage
        if (-not $root) { return $Exe }
        $source = [IO.FileInfo]::new("$root\oh-my-posh.exe")
        if (-not $source.Exists) { return $Exe }
        # Other tabs can still be running the previous package after an update.
        $dir = "$env:LOCALAPPDATA\dotfiles-pwsh\$($source.Directory.Name)"
        $cached = [IO.FileInfo]::new("$dir\oh-my-posh.exe")
        if (-not $cached.Exists -or $cached.Length -ne $source.Length -or
            $cached.LastWriteTimeUtc -ne $source.LastWriteTimeUtc) {
            # A second tab must never start a partially written executable.
            $null = [IO.Directory]::CreateDirectory($dir)
            $temp = "$dir\$PID.tmp"
            try {
                [IO.File]::Copy($source.FullName, $temp, $true)
                [IO.File]::Move($temp, $cached.FullName, $true)
            } finally {
                [IO.File]::Delete($temp)
            }
        }
        return $cached.FullName
    } catch [UnauthorizedAccessException], [IO.IOException], [Security.SecurityException] {
        return $Exe
    }
}

# Share the actual generators with maintenance. Their source text is part of
# the cache signature, so even a slightly different copy would miss on startup.
function Get-ToolCacheEntry([string] $Name) {
    if ($Name -eq 'zoxide') {
        return Get-ToolInitScript -Name 'zoxide' -Generator { param($exe) & $exe init powershell --cmd cd }
    }
    if ($Name -eq 'atuin') {
        $atuinSettings = if ($env:ATUIN_CONFIG_DIR) { [IO.Path]::Combine($env:ATUIN_CONFIG_DIR, 'config.toml') }
        return Get-ToolInitScript -Name 'atuin' -Variant 'on-demand' -ConfigFile $atuinSettings -Generator {
            param($exe)
            $code = & $exe init powershell | Out-String
            # Starting Atuin's optional index warmer alone takes ~500 ms on Windows.
            # Skip only its dedicated try block. Search builds the index on demand.
            $tree = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$null)
            $warmup = $tree.Find({
                param($node)
                $node -is [System.Management.Automation.Language.TryStatementAst] -and
                    $node.Body.Extent.Text.Contains('# Fire and forget the `prepare-search-index` command') -and
                    $node.Body.Extent.Text.Contains('$process.StartInfo.Arguments = "__internal prepare-search-index"')
            }, $true)
            if ($warmup) {
                $code = $code.Remove($warmup.Extent.StartOffset, $warmup.Extent.Text.Length)
            }
            $code
        }
    }
    return Get-ToolInitScript -Name $Name -Generator {
        param($exe)
        if ($Name -eq 'gh') { & $exe completion -s powershell }
        else { & $exe completion powershell }
    }
}

if ($WarmStartupCache) {
    $ready = foreach ($name in 'zoxide', 'atuin', 'oh-my-posh', 'gh', 'mise') {
        try {
            $exe = Get-CommandPath $name
            if (-not $exe) { continue }
            if ($name -eq 'oh-my-posh') {
                if ($exe -ne "$env:LOCALAPPDATA\Microsoft\WindowsApps\oh-my-posh.exe") { continue }
                if ((Get-PoshRenderer $exe) -eq $exe) { throw 'Store renderer unavailable' }
            } elseif ((Get-ToolCacheEntry $name) -isnot [string]) {
                # In-memory fallback scripts cannot help the next process.
                throw 'no cache file saved'
            }
            $name
        } catch {
            Write-Warning "Could not prewarm ${name}: $($_.Exception.Message)"
        }
    }
    if ($ready) { Write-Host "PowerShell caches ready: $($ready -join ', ')" }
    else { Write-Host 'No PowerShell caches prepared' }
    return
}

# Generate a fresh session launcher while zoxide and Atuin load. Apply it
# after the other prompt hooks and key bindings are in place.
$ompInit = $null
$ompExe = Get-CommandPath 'oh-my-posh'
if ($ompExe) {
    # Keep custom and bundled themes ahead of the native Git default.
    $ompTheme = Join-Path $PSScriptRoot 'theme.omp.json'
    $ompDefault = Join-Path $PSScriptRoot 'default.omp.json'
    $bundled = if ($env:POSH_THEMES_PATH) {
        Join-Path $env:POSH_THEMES_PATH 'powerlevel10k_rainbow.omp.json'
    } else { $null }

    $ompConfig = if (Test-Path $ompTheme) { $ompTheme }
                 elseif ($bundled -and (Test-Path $bundled)) { $bundled }
                 elseif (Test-Path $ompDefault) { $ompDefault }
                 else { $null }

    $ompArgs = @('init', 'pwsh')
    if ($ompConfig) { $ompArgs += '--config', $ompConfig }
    $renderer = Get-PoshRenderer $ompExe
    # The generated script embeds the renderer path. Avoid reusing an init
    # file from a different installation of the same Oh My Posh version.
    if ($renderer -ne $ompExe) { $ompArgs += '--print' }
    $ompInit = Start-ToolInitProcess $renderer $ompArgs
}
if ($script:TimeStartup) { Add-DotfilesStartupTiming 'PoshStart' }

try {
    #---------------------------------------------------------------------------------------
    # zoxide — smarter cd. Officially supports PowerShell.
    #---------------------------------------------------------------------------------------

    $init = Get-ToolCacheEntry 'zoxide'
    if ($init) { . $init }
    if ($script:TimeStartup) { Add-DotfilesStartupTiming 'Zoxide' }

    #---------------------------------------------------------------------------------------
    # atuin — shared shell history. PowerShell support landed in atuin 18.11.
    # Binds Ctrl+R itself, overriding the PSReadLine fallback set in psreadline.ps1.
    #---------------------------------------------------------------------------------------

    # Global, not script-scoped: the lazy PSFzf key handlers below are scriptblocks that
    # run long after this file has finished, and would not see a $script: variable.
    $global:DotfilesHasAtuin = $false
    if ((Test-Command 'atuin') -and (Get-Module PSReadLine)) {
        $init = Get-ToolCacheEntry 'atuin'
        if ($init) {
            # atuin's script replaces a loaded Atuin module itself, but warns as it does, and
            # `reload` always hits that. Removing it first is the same swap without the warning.
            if (Get-Module Atuin) { Remove-Module Atuin }
            . $init
            $global:DotfilesHasAtuin = $null -ne (Get-Module Atuin)
            $historyHook = Join-Path $PSScriptRoot 'atuin.ps1'
            if ($IsWindows -and $global:DotfilesHasAtuin -and $env:ATUIN_DAEMON__ENABLED -eq 'false' -and
                [IO.File]::Exists($historyHook)) {
                & (Get-Module Atuin) { param($file, $exe) . $file $exe } $historyHook (Get-CommandPath 'atuin')
            }
        }
    }

    if ($script:TimeStartup) { Add-DotfilesStartupTiming 'Atuin' }
} finally {
    $launcher = if ($ompInit) { Receive-ToolInitScript $ompInit }
    $ompInit = $null
}
if ($script:TimeStartup) { Add-DotfilesStartupTiming 'PoshGenerate' }

#---------------------------------------------------------------------------------------
# PSFzf — fuzzy finding over PSReadLine, loaded lazily.
#
# Importing PSFzf measured ~330ms, a third of a cold start, for a feature that is not
# used on most prompts. So the chords are bound to a stub that imports the module on
# first press. Set-PsFzfOption then rebinds them to the real handlers, meaning the stub
# runs exactly once per session.
#
# The Test-Command guard is load-bearing, not defensive: PSFzf raises a TERMINATING
# error at import when the fzf binary is absent, which -ErrorAction cannot suppress.
#---------------------------------------------------------------------------------------

if ((Test-Command 'fzf') -and (Get-Module PSReadLine)) {

    function Initialize-PSFzf {
        if ($global:PSFzfReady) { return $true }

        Import-Module PSFzf -Global -ErrorAction Ignore
        if (-not (Get-Module PSFzf)) { return $false }

        if ($global:DotfilesHasAtuin) {
            # atuin owns Ctrl+R. Handing the same chord to PSFzf means whichever binds
            # last silently wins and the other stops working — so only take Ctrl+T.
            Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t'
        } else {
            Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' -PSReadlineChordReverseHistory 'Ctrl+r'
        }
        Set-PsFzfOption -TabExpansion

        $global:PSFzfReady = $true
        return $true
    }

    Set-PSReadLineKeyHandler -Key 'Ctrl+t' -Description 'Fuzzy file search (loads PSFzf on first use)' -ScriptBlock {
        if (Initialize-PSFzf) { Invoke-FzfPsReadlineHandlerProvider }
        else { Remove-PSReadLineKeyHandler -Chord 'Ctrl+t' }
    }

    if (-not $global:DotfilesHasAtuin) {
        Set-PSReadLineKeyHandler -Key 'Ctrl+r' -Description 'Fuzzy history (loads PSFzf on first use)' -ScriptBlock {
            if (Initialize-PSFzf) { Invoke-FzfPsReadlineHandlerHistory }
            else {
                Set-PSReadLineKeyHandler -Chord 'Ctrl+r' -Function ReverseSearchHistory
                [Microsoft.PowerShell.PSConsoleReadLine]::ReverseSearchHistory($null, $null)
            }
        }
    }
}

#---------------------------------------------------------------------------------------
# Prompt — oh-my-posh. Chosen over starship so the existing p10k zsh setup is untouched;
# both read Nerd Fonts, which this repo already installs.
#---------------------------------------------------------------------------------------

if ($script:TimeStartup) { Add-DotfilesStartupTiming 'FzfBindings' }
if ($launcher) {
    # Let the old module stop its renderer and unregister its exit handlers.
    # Starting a second renderer on reload can leave pwsh waiting forever on exit.
    if (Get-Module oh-my-posh-core) { Remove-Module oh-my-posh-core }
    Invoke-Expression $launcher
    # The default theme asks the CLI for a tooltip on the first space in
    # every command. Only the commands listed in the theme can produce one.
    $poshModule = Get-Module oh-my-posh-core
    if ($poshModule -and $ompConfig -eq $ompDefault) {
        & $poshModule {
            param($config)
            if (-not ${function:Get-PoshPrompt}) { return }
            $script:DotfilesRenderPrompt = ${function:Get-PoshPrompt}
            $script:DotfilesTooltipCommands = ([IO.File]::ReadAllText($config) | ConvertFrom-Json).tooltips.tips
            function script:Get-PoshPrompt {
                if ($args[0] -eq 'tooltip') {
                    foreach ($option in $args[1]) {
                        if ($option -match '^--command=(.*)$' -and $Matches[1] -notin $script:DotfilesTooltipCommands) {
                            return
                        }
                    }
                }
                # A rapid series of commands can prevent OnIdle from firing.
                # The first transient render happens on Enter, before the next prompt.
                if ($args[0] -eq 'transient' -and $global:DotfilesStreamingPending -and -not $global:_ompStreaming) {
                    Enable-PoshStreaming
                }
                & $script:DotfilesRenderPrompt @args
            }
        } $ompConfig
    }
    # A streamed primary prompt also caches the transient prompt used on Enter.
    # Starting here overlaps the renderer with the remaining profile fragments.
    if ($script:DotfilesInteractiveConsole -and $poshModule -and $ompConfig -eq $ompDefault -and
        ${function:Enable-PoshStreaming} -and -not $global:_ompStreaming -and $null -eq $env:POSH_DISABLE_STREAMING) {
        Enable-PoshStreaming
    }
    # Other hosts and custom themes keep the deferred renderer.
    if (${function:Enable-PoshStreaming} -and -not $global:_ompStreaming -and -not $global:DotfilesStreamingPending) {
        $global:DotfilesStreamingPending = $true
        Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -SupportEvent -Action {
            $global:DotfilesStreamingPending = $false
            if (-not $global:_ompStreaming) { Enable-PoshStreaming }
        }
    }
}

if ($script:TimeStartup) { Add-DotfilesStartupTiming 'PoshLoad' }

#---------------------------------------------------------------------------------------
# Optional quality-of-life modules
#---------------------------------------------------------------------------------------

# posh-git, loaded lazily. Import measured ~290ms, and oh-my-posh already renders git
# state in the prompt, so the only thing wanted here is `git <tab>` completion. This
# registers a stand-in completer that imports posh-git on the first git completion;
# posh-git's own completer then replaces this one for every subsequent Tab.
$env:POSH_GIT_ENABLED = $false

Register-ArgumentCompleter -Native -CommandName git -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)

    Import-Module posh-git -Global -ErrorAction Ignore
    if (-not (Get-Module posh-git)) { return }

    # Serve the keystroke that triggered the load. Expand-GitCommand expects the
    # trailing space PowerShell strips from `git checkout <tab>`, so pad it back
    # the same way posh-git's own completer does.
    $padLength = $cursorPosition - $commandAst.Extent.StartOffset
    $textToComplete = $commandAst.ToString().PadRight($padLength, ' ').Substring(0, $padLength)
    Expand-GitCommand $textToComplete
}

#---------------------------------------------------------------------------------------
# Argument completers — the Register-ArgumentCompleter equivalent of compinit + zstyle
#---------------------------------------------------------------------------------------

$script:ToolCompleters = @{}
function script:Invoke-ToolCompletion {
    param($Name, $Word, $CommandAst, $CursorPosition)

    $savedExitCode = $global:LASTEXITCODE
    $activeHelp = $env:GH_ACTIVE_HELP
    try {
        if (-not $script:ToolCompleters[$Name]) {
            $binary = Get-CommandPath $Name
            $file = Get-ToolCacheEntry $Name
            if (-not $file) { return }

            # Capture the generated handler for this very Tab press. The module
            # keeps gh's helper functions available on later completions too.
            $script:ToolCompleters[$Name] = New-Module -ReturnResult -ArgumentList $file, $Name, $binary -ScriptBlock {
                param($Path, $Name, $Exe)
                Export-ModuleMember -Function @() -Alias @()
                function Register-ArgumentCompleter {
                    param($CommandName, [switch] $Native, [scriptblock] $ScriptBlock)
                    $ScriptBlock
                }
                # The interactive mise wrapper refreshes PATH after each command.
                if ($Name -eq 'mise') { Set-Alias -Name mise -Value $Exe }
                . $Path
            }
        }

        $handler = $script:ToolCompleters[$Name]
        if ($handler -is [scriptblock]) {
            # gh emits an empty string for no matches. PowerShell rejects that
            # as a CompletionResult. Its diagnostic messages go to stderr.
            foreach ($item in (& $handler $Word $CommandAst $CursorPosition 2>$null)) {
                if ($item) { $item }
            }
        }
    } finally {
        if ($Name -eq 'gh') { $env:GH_ACTIVE_HELP = $activeHelp }
        $global:LASTEXITCODE = $savedExitCode
    }
}

if (Test-Command 'gh') {
    Register-ArgumentCompleter -Native -CommandName gh -ScriptBlock { Invoke-ToolCompletion gh @args }
}
if ($miseExe) {
    Register-ArgumentCompleter -Native -CommandName mise -ScriptBlock { Invoke-ToolCompletion mise @args }
}

