# Run with pwsh -NoProfile -File tests/scripts/profile.tests.ps1 on Windows.
# A private profile with just hooks avoids touching real tools and their caches.
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'This test needs Windows PATHEXT resolution.' }
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$sourceDir = Join-Path $PSScriptRoot '../../powershell'
$null = [IO.Directory]::CreateDirectory($root)
try {
    foreach ($file in 'profile.ps1', 'hooks.ps1', 'maintain.ps1') {
        Copy-Item -LiteralPath (Join-Path $sourceDir $file) -Destination $root
    }
    $env:LOCALAPPDATA = $root
    $env:PATH = "$root;$root\missing"
    $env:PATHEXT = '.EXE;.CMD'
    foreach ($file in 'probe', 'probe.cmd', 'probe.exe', 'probe.v2.cmd', 'probe.txt') {
        [IO.File]::WriteAllText((Join-Path $root $file), '')
    }

    $script:visits = 0
    $ExecutionContext.SessionState.InvokeCommand.LocationChangedAction = { $script:visits++ }
    $env:DOTFILES_STARTUP_TIMING = '0'
    [IO.File]::WriteAllText("$root\psreadline.ps1", '$script:editorLoads++')
    $script:editorLoads = 0
    . "$root\profile.ps1"
    if ($script:editorLoads -ne 1) { throw 'A missing tools fragment disabled the editor' }
    if ($global:DotfilesStartupMs) { throw 'Startup timing should be opt-in' }
    $switches = (Get-Command maintain).Parameters.Keys -join ','
    $completion = (TabExpansion2 'update-all -Sk' 14).CompletionMatches.CompletionText
    if ('-SkipCleanup' -notin $completion -or '-Skip' -notin $completion -or
        ${function:Show-MaintainUsage}) { throw 'Maintenance loaded before use or lost switch completion' }
    $helpText = update-all -Help 6>&1 | Out-String
    if ($helpText -notmatch 'Usage: maintain' -or $function:maintain.File -ne "$root\maintain.ps1" -or
        $switches -ne ((Get-Command maintain).Parameters.Keys -join ',')) {
        throw 'First maintenance call lost its arguments or changed the interface'
    }
    if ((update-all -Plan -Only health,3,packages) -ne 'Phases: packages,health' -or
        (maintain -Plan -Skip 1,deploy -SkipCleanup) -ne 'Phases: runtimes,packages,health' -or
        (maintain -Plan -Only cleanup -SkipCleanup) -ne 'Phases: none') {
        throw 'Maintenance phase selection drifted'
    }
    . "$root\hooks.ps1"
    $script:DotfilesLocationHandlers = @({ $script:visits++ })
    Push-Location $root
    try {
        if ($script:visits -ne 2) { throw 'Reload dropped or duplicated a location handler' }
    } finally { Pop-Location }

    if ((Get-CommandPath probe) -ne "$root\probe.exe") { throw 'Wrong PATHEXT order' }
    if ((Get-CommandPath PROBE.CMD) -cne "$root\probe.cmd") { throw 'Explicit extension ignored' }
    if ((Get-CommandPath probe.v2) -ne "$root\probe.v2.cmd") { throw 'Dotted command name lost' }
    if (Test-Command probe.txt) { throw 'Non-executable file accepted' }
    $env:PATHEXT = '.CMD;.EXE'
    if ((Get-CommandPath probe) -ne "$root\probe.cmd") { throw 'Stale PATHEXT order' }
    $env:PATHEXT = '.EXE;.CMD'
    if (Test-Command added) { throw 'Unexpected initial match' }
    [IO.File]::WriteAllText("$root\added.cmd", '')
    if (-not (Test-Command added)) { throw 'New install hidden by a cached miss' }
    $first = [IO.Directory]::CreateDirectory("$root\first").FullName
    Copy-Item "$root\probe.cmd" "$first\probe.cmd"
    $env:PATH = "$first;$env:PATH"
    if ((Get-CommandPath probe) -ne "$first\probe.cmd") { throw 'Stale PATH order' }

    $script:generatedCount = 0
    $generate = { param($exe) $script:generatedCount++; "'$exe'" }
    $cache = Get-ToolInitScript probe $generate
    foreach ($bad in 'function broken {', "'incomplete but parseable'") {
        $header = [IO.File]::ReadAllLines($cache)[0]
        [IO.File]::WriteAllText($cache, $header + [char]10 + $bad)
        $cache = Get-ToolInitScript probe $generate
        if (-not (Test-ToolInitScript $cache) -or (. $cache) -ne "$first\probe.cmd") { throw 'Cache repair failed' }
    }
    $variant = Get-ToolInitScript probe $generate -Variant 'other'
    if ($variant -eq $cache -or (Get-ToolInitScript probe $generate) -ne $cache -or $script:generatedCount -ne 4) {
        throw 'Valid cache was not reused across variants'
    }
    [IO.File]::Delete("$first\probe.cmd")
    if ((Get-CommandPath probe) -ne "$root\probe.exe") { throw 'Removed executable still cached' }
    $env:PATHEXT = '.CMD;.EXE'
    $other = Get-ToolInitScript probe $generate
    if ($other -eq $cache -or (. $other) -ne "$root\probe.cmd") { throw 'Reused another installation' }
    $settings = "$root\settings.toml"
    [IO.File]::WriteAllText($settings, 'one')
    $configured = { "'$([IO.File]::ReadAllText($settings))'" }
    $init = Get-ToolInitScript probe $configured -ConfigFile $settings
    [IO.File]::WriteAllText($settings, 'two')
    if ((. $init) -ne 'one') { throw 'First configuration lost' }
    $init = Get-ToolInitScript probe $configured -ConfigFile $settings
    if ((. $init) -ne 'two') { throw 'Ignored configuration change' }
    Copy-Item $settings "$first\settings.toml"
    if ((Get-ToolInitScript probe $configured -ConfigFile "$first\settings.toml") -ne $init) {
        throw 'Duplicate cache for identical settings'
    }
    $env:LOCALAPPDATA = "$root\probe.txt"
    try {
        $init = Get-ToolInitScript probe $generate
        if ((. $init) -ne "$root\probe.cmd") { throw 'Blocked cache disabled a working tool' }
    } finally { $env:LOCALAPPDATA = $root }
    $env:PATHEXT = '.EXE;.CMD'

    # Simultaneous restored tabs should run a cold generator only once.
    [IO.File]::WriteAllText("$root\cold.ps1", @'
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\profile.ps1"
$init = Get-ToolInitScript probe -Variant 'parallel' -Generator {
    [IO.File]::AppendAllText("$PSScriptRoot\calls", 'x')
    Start-Sleep -Milliseconds 150
    "'ready'"
}
if ((. $init) -ne 'ready') { throw 'Incomplete cold cache' }
'@)
    $tabs = foreach ($i in 1..3) {
        Start-Process "$PSHOME\pwsh.exe" -NoNewWindow -PassThru -ArgumentList "-NoProfile -File `"$root\cold.ps1`""
    }
    foreach ($tab in $tabs) {
        if (-not $tab.WaitForExit(15000) -or $tab.ExitCode -ne 0) { throw 'Cold tab failed' }
    }
    if ([IO.File]::ReadAllText("$root\calls") -ne 'x') { throw 'Generated more than once' }

    # Exercise real .exe startup independently of the user's installed CLI tools.
    if (Receive-ToolInitScript (Start-ToolInitProcess "$root\gone.exe" @()) 3>$null) {
        throw 'Missing executable produced an init script'
    }
    Push-Location $root
    try {
        $env:DOTFILES_TEST_LAUNCH = 'before'
        $pending = Start-ToolInitProcess $env:ComSpec @('/d', '/c', 'set', 'DOTFILES_TEST_LAUNCH')
        $env:DOTFILES_TEST_LAUNCH = 'after'
        if (-not $pending.Started -or (Receive-ToolInitScript $pending).Trim() -ne 'DOTFILES_TEST_LAUNCH=before') {
            throw 'Background generator lost its initial environment'
        }
        $pending = Start-ToolInitProcess $env:ComSpec @('/d', '/c', 'cd')
    } finally { Pop-Location }
    if ((Receive-ToolInitScript $pending).Trim() -ne $root) { throw 'Generator used the wrong directory' }
    $pending = Start-ToolInitProcess $env:ComSpec @('/d', '/c', 'echo', 'partial', '&', 'exit', '/b', '1')
    if ((Receive-ToolInitScript $pending) -or $LASTEXITCODE -ne 1) { throw 'Accepted partial generator output' }

    Copy-Item -LiteralPath (Join-Path $sourceDir 'tools.ps1') -Destination $root
    # Model the native generator without installing mise. A hook must see
    # the activated PATH and finish before the rest of the script continues.
    & {
        $miseExe = "$root\mise.exe"
        $sample = @'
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
$steps.Add('activated')
_mise_hook
$steps.Add('finished')
'@
        $sample = $sample.Replace("`r`n", "`n").Replace('MISE_EXE', $miseExe)
        $steps = [Collections.Generic.List[string]]::new()
        $miseInit = 'activate'
        $loadReadLine = { $steps.Add('editor') }
        function Start-ToolInitProcess($file, $arguments) {
            if ($file -ne $miseExe -or ($arguments -join ' ') -ne 'hook-env -s pwsh') { throw 'Incorrect hook' }
            $steps.Add('started')
            return 'hook'
        }
        function Receive-ToolInitScript($pending) {
            if ($pending -eq 'activate') { return $sample }
            if ($pending -ne 'hook') { throw 'Incorrect pending process' }
            $global:LASTEXITCODE = 0
            return '$steps.Add("applied")'
        }
        $savedShell = $env:MISE_SHELL
        try {
            $env:MISE_SHELL = 'pwsh'
            $global:LASTEXITCODE = 17
            . "$root\tools.ps1"
            if (($steps -join ',') -ne 'activated,started,editor,applied,finished' -or $LASTEXITCODE -ne 17 -or
                -not $function:_mise_hook.ToString().Contains('hook-env $args')) {
                throw 'Lost activation order, exit status or the original directory hook'
            }
            $env:MISE_SHELL = $null
            $steps.Clear()
            $miseInit = 'activate'
            . "$root\tools.ps1"
            if (($steps -join ',') -ne 'activated,editor,finished') { throw 'Ran a disabled hook' }
        } finally { $env:MISE_SHELL = $savedShell }
        foreach ($changed in $sample.Replace('hook-env', 'other'), "$sample`n_mise_hook",
                 $sample.Replace("`n_mise_hook`n", "`nfunction Later { _mise_hook }`n")) {
            if ($null -ne (Get-MiseInitialHookOffset $changed $miseExe)) { throw 'Rewrote an unfamiliar activation' }
        }
    }
    # A prior activation can leave a wrapper which refreshes the environment
    # after every command, including generation of a new activation script.
    function mise { throw 'Profile called the old mise wrapper' }
    [IO.File]::WriteAllText("$root\mise.cmd", @'
@echo $global:MiseProbe_%1 = $true
@if "%1"=="completion" echo Register-ArgumentCompleter -Native -CommandName mise -ScriptBlock { 'install' }
'@)
    [IO.File]::WriteAllText("$root\gh.cmd", @'
@echo function Get-GhTestValue { 'issue' }
@echo Register-ArgumentCompleter -CommandName gh -ScriptBlock { param($word) $env:GH_ACTIVE_HELP = '0'; if ($word -eq 'iss') { Get-GhTestValue } else { '' } }
'@)
    $env:POSH_THEMES_PATH = [IO.Directory]::CreateDirectory("$root\theme folder").FullName
    $theme = Join-Path $env:POSH_THEMES_PATH 'powerlevel10k_rainbow.omp.json'
    [IO.File]::WriteAllText($theme, '{}')
    [IO.File]::WriteAllText("$root\oh-my-posh.cmd", '@echo $global:ThemeProbe = "%~4"')
    function global:prompt { 'test prompt' }
    $env:DOTFILES_STARTUP_TIMING = '1'
    $noise = . "$root\profile.ps1"
    if ($script:editorLoads -ne 2) { throw 'Shim activation skipped or duplicated editor setup' }
    if ($global:ThemeProbe -ne $theme) { throw 'Oh My Posh theme path lost' }
    # Exercise Store updates without depending on an installed package or
    # touching the user's real renderer. The fixture files are never run.
    $storeAlias = "$root\Microsoft\WindowsApps\oh-my-posh.exe"
    $script:storeDir = [IO.Directory]::CreateDirectory("$root\package-one").FullName
    function Get-PoshStorePackage { $script:storeDir }
    if ((Get-PoshRenderer $storeAlias) -ne $storeAlias) { throw 'Missing package lost the Store fallback' }
    [IO.File]::WriteAllText("$storeDir\oh-my-posh.exe", 'first')
    $firstRenderer = Get-PoshRenderer $storeAlias
    if ($firstRenderer -ne "$root\dotfiles-pwsh\package-one\oh-my-posh.exe" -or
        [IO.File]::ReadAllText($firstRenderer) -ne 'first') { throw 'Renderer copy failed' }
    if ((Get-PoshRenderer "$root\oh-my-posh.cmd") -ne "$root\oh-my-posh.cmd") { throw 'Replaced a custom renderer' }
    [IO.File]::WriteAllText($firstRenderer, '')
    if ([IO.File]::ReadAllText((Get-PoshRenderer $storeAlias)) -ne 'first') { throw 'Renderer repair failed' }
    $script:storeDir = [IO.Directory]::CreateDirectory("$root\package-two").FullName
    [IO.File]::WriteAllText("$storeDir\oh-my-posh.exe", 'second')
    if ([IO.File]::ReadAllText((Get-PoshRenderer $storeAlias)) -ne 'second' -or
        [IO.File]::ReadAllText($firstRenderer) -ne 'first') { throw 'Store upgrade broke an existing tab' }
    if (-not $global:MiseProbe_activate -or $global:MiseProbe_completion -or
        $script:ToolCompleters.Count -or (Test-Path "$root\dotfiles-pwsh\gh-*.ps1")) {
        throw 'Expected immediate mise activation and deferred completions'
    }
    $env:GH_ACTIVE_HELP = '1'
    $global:LASTEXITCODE = 42
    foreach ($pass in 1..2) {
        if ((TabExpansion2 'gh iss' 6).CompletionMatches.CompletionText -ne 'issue') {
            throw "Lost GitHub CLI completion on pass $pass"
        }
    }
    $null = TabExpansion2 'gh unknown' 10
    if ($env:GH_ACTIVE_HELP -ne '1' -or $LASTEXITCODE -ne 42 -or $global:MiseProbe_completion -or
        (Get-Command Get-GhTestValue -ErrorAction Ignore) -or
        (Get-Command Register-ArgumentCompleter).CommandType -ne 'Cmdlet') {
        throw 'Completion leaked state or loaded an unrelated tool'
    }
    if ((TabExpansion2 'mise ins' 8).CompletionMatches.CompletionText -ne 'install' -or
        -not $global:MiseProbe_completion -or (Get-Command mise).CommandType -ne 'Function') {
        throw 'Mise completion failed or replaced the interactive wrapper'
    }
    if ($noise -or -not $DotfilesStartupMs.Contains('hooks.ps1') -or
        $DotfilesStartupMs.Contains('FirstPrompt')) { throw 'Invalid startup diagnostics' }
    if ((prompt) -ne 'test prompt' -or -not $DotfilesStartupMs.Contains('FirstPrompt')) {
        throw 'First prompt output or timing lost'
    }
    $report = $DotfilesStartupMs
    $env:POSH_THEMES_PATH = $null
    Copy-Item -LiteralPath "$sourceDir\default.omp.json" -Destination $root
    # Model the renderer that owns the Space and Enter handlers. A normal
    # command should never reach its tooltip renderer, even before OnIdle.
    function Initialize-TestPrompt {
        $global:_ompStreaming = $false
        $global:StreamStarts = 0
        New-Module -Name oh-my-posh-core -ScriptBlock {
            function Get-PoshPrompt($type, $options) { "$type $($options -join ' ')" }
            function Enable-PoshStreaming {
                $global:_ompStreaming = $true
                $global:StreamStarts++
            }
            Export-ModuleMember -Function Enable-PoshStreaming
        } | Import-Module -Global
    }
    [IO.File]::AppendAllText("$root\oh-my-posh.cmd", [Environment]::NewLine + '@echo Initialize-TestPrompt')
    . "$root\profile.ps1"
    if ($global:ThemeProbe -ne "$root\default.omp.json") { throw 'Default Git theme was not loaded' }
    & (Get-Module oh-my-posh-core) {
        if (Get-PoshPrompt tooltip @('--column=4', '--command=git')) { throw 'Unneeded tooltip render' }
        foreach ($cmd in 'aws', 'az') {
            if ((Get-PoshPrompt tooltip @('--column=4', "--command=$cmd")) -ne "tooltip --column=4 --command=$cmd") {
                throw "Lost the $cmd tooltip"
            }
        }
        if ($global:StreamStarts) { throw 'Started the renderer before input' }
        $null = Get-PoshPrompt transient
        $null = Get-PoshPrompt transient
        if ($global:StreamStarts -ne 1) { throw 'Expected one persistent renderer for rapid commands' }
    }
    if ($script:ToolCompleters.Count -or
        (TabExpansion2 'gh iss' 6).CompletionMatches.CompletionText -ne 'issue' -or
        (maintain -Help 6>&1 | Out-String) -notmatch 'Usage: maintain') {
        throw 'Reload broke deferred commands'
    }
    $script:DotfilesInteractiveConsole = $true
    $env:POSH_DISABLE_STREAMING = $null
    . "$root\profile.ps1"
    if ($global:StreamStarts -ne 1) { throw 'Default interactive prompt missed the first render cache' }
    & (Get-Module oh-my-posh-core) { $null = Get-PoshPrompt transient }
    if ($global:StreamStarts -ne 1) { throw 'First Enter started a second renderer' }
    $env:POSH_DISABLE_STREAMING = '1'
    . "$root\profile.ps1"
    if ($global:StreamStarts) { throw 'Ignored the streaming opt-out' }
    $env:POSH_DISABLE_STREAMING = $null
    [IO.File]::WriteAllText("$root\theme.omp.json", '{}')
    . "$root\profile.ps1"
    if ($global:StreamStarts) { throw 'Preloaded the renderer for a custom theme' }
    if ($global:ThemeProbe -ne "$root\theme.omp.json") { throw 'Reload did not pick the local theme' }
    & (Get-Module oh-my-posh-core) {
        if ((Get-PoshPrompt tooltip @('--command=git')) -ne 'tooltip --command=git') {
            throw 'The default tooltip filter leaked into a custom theme'
        }
    }
    if ((prompt) -ne 'test prompt' -or $report -ne $DotfilesStartupMs -or $global:DotfilesFirstPrompt) {
        throw 'Reload reset timings or left a prompt wrapper behind'
    }
    # On reactivation mise removes its old wrapper and defines a new local
    # function. The real reload command sources the profile in a nested scope.
    [IO.File]::WriteAllText("$root\mise.cmd", @'
@echo Remove-Item -ErrorAction Ignore function:mise
@echo function mise { 'reactivated' }
'@)
    & { . "$root\profile.ps1" }
    if ((Get-Command mise).CommandType -ne 'Function' -or (mise) -ne 'reactivated') {
        throw 'Reload lost the mise shell wrapper'
    }
    # A failed generator can write a valid but incomplete script to stdout.
    $global:MiseProbe_activate = $false
    [IO.File]::WriteAllText("$root\mise.cmd", '@echo $global:MiseProbe_activate = $true' + "`r`n@exit /b 1")
    . "$root\profile.ps1"
    if ($global:MiseProbe_activate) { throw 'Partial mise activation was evaluated' }

    # Warm the deployed copy in a child. Neither the local profile nor any
    # generated code should run during maintenance, even with no PSReadLine.
    $warm = [IO.Directory]::CreateDirectory("$root\warm deployment").FullName
    $script:ProfileDir = [IO.Directory]::CreateDirectory("$warm\powershell").FullName
    foreach ($file in 'profile.ps1', 'tools.ps1', 'tool-defaults.ps1') { Copy-Item "$sourceDir\$file" $script:ProfileDir }
    [IO.File]::WriteAllText("$script:ProfileDir\local.ps1", "throw 'loaded local profile'")
    $savedPath = $env:PATH
    $savedAtuin = $env:ATUIN_CONFIG_DIR
    $atuinDefaults = 'ATUIN_DAEMON__ENABLED', 'ATUIN_SEARCH_MODE', 'ATUIN_INLINE_HEIGHT', 'ATUIN_KEYMAP__EMACS__RIGHT'
    $savedDefaults = @{}
    foreach ($name in $atuinDefaults) {
        $savedDefaults[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $null)
    }
    $env:PATH = $warm
    $env:LOCALAPPDATA = $warm
    $env:ATUIN_CONFIG_DIR = $null
    try {
        if ((Update-MaintainStartupCache) -notmatch 'No PowerShell caches') { throw 'Missing tools broke warmup' }
        $null = [IO.Directory]::CreateDirectory("$warm\config\atuin")
        $settings = "$warm\config\atuin\config.toml"
        [IO.File]::WriteAllText($settings, 'one')
        foreach ($tool in 'zoxide', 'atuin', 'gh', 'mise') {
            [IO.File]::WriteAllText("$warm\$tool.cmd", @'
@echo %~n0 %*>>"%~dp0calls"
@if "%~n0"=="atuin" echo %ATUIN_DAEMON__ENABLED%,%ATUIN_SEARCH_MODE%,%ATUIN_INLINE_HEIGHT%,%ATUIN_KEYMAP__EMACS__RIGHT%>"%~dp0search"
@echo throw 'executed generated code'
'@)
        }
        $null = Update-MaintainStartupCache
        $null = Update-MaintainStartupCache
        if ([IO.File]::ReadAllText("$warm\search").Trim() -ne 'false,fuzzy,,') {
            throw 'Expected local Atuin search with picker height and Right Arrow left to config.toml'
        }
        $calls = [IO.File]::ReadAllLines("$warm\calls") -join ','
        if ($calls -ne 'zoxide init powershell --cmd cd,atuin init powershell,gh completion -s powershell,mise completion powershell') {
            throw "Unexpected generator calls: $calls"
        }
        $entry = (Get-Item "$warm\dotfiles-pwsh\zoxide-*.ps1").FullName
        [IO.File]::WriteAllText($entry, 'damaged')
        [IO.File]::WriteAllText($settings, 'two')
        [IO.File]::WriteAllText("$warm\gh.cmd", "@echo 'partial'`r`n@exit /b 1")
        $report = Update-MaintainStartupCache
        if ($report -notmatch 'Could not prewarm gh' -or -not (Test-ToolInitScript $entry) -or
            @(Get-Item "$warm\dotfiles-pwsh\atuin-*.ps1").Count -ne 2 -or
            (Get-Content "$warm\dotfiles-pwsh\gh-*.ps1" -Raw) -match 'partial') {
            throw "Cache recovery failed: $report"
        }
    } finally {
        $env:PATH = $savedPath
        $env:LOCALAPPDATA = $root
        $env:ATUIN_CONFIG_DIR = $savedAtuin
        foreach ($name in $atuinDefaults) { [Environment]::SetEnvironmentVariable($name, $savedDefaults[$name]) }
    }

    # A second sync used to leave the active file stale under config\atuin.
    $script:DotfilesRoot = [IO.Directory]::CreateDirectory("$root\deploy").FullName
    $script:ProfileDir = [IO.Directory]::CreateDirectory("$root\deploy\powershell").FullName
    $null = [IO.Directory]::CreateDirectory("$root\source\config\shared")
    [IO.File]::WriteAllText("$root\source\config\shared\deploy.txt", "config/atuin")
    $null = [IO.Directory]::CreateDirectory("$root\source\config\atuin")
    $null = [IO.Directory]::CreateDirectory("$root\source\powershell")
    [IO.File]::WriteAllText("$root\deploy\.source", "$root\source")
    [IO.File]::WriteAllText("$root\source\powershell\local.ps1", 'other')
    [IO.File]::WriteAllText("$root\deploy\powershell\local.ps1", 'mine')
    [IO.File]::WriteAllText("$root\source\powershell\tools.ps1", 'sample')
    $script:DotfilesInteractiveConsole = $true
    $ExecutionContext.InvokeCommand.CommandNotFoundAction = {
        param($name, $event)
        if ($name -eq 'missing-fixture') {
            $event.CommandScriptBlock = { 'fallback' }
            $event.StopSearch = $true
        }
    }
    . (Join-Path $sourceDir 'aliases.ps1')
    . (Join-Path $sourceDir 'aliases.ps1')
    if ((missing-fixture) -ne 'fallback') { throw 'Lost the previous command resolver on reload' }
    & {
        function git {
            $script:cloneArgs = $args
            $global:LASTEXITCODE = $script:cloneExit
        }
        $url = 'git@github.com:example-org/demo.repo.git'
        $paste = [scriptblock]::Create($url)
        $null = [IO.Directory]::CreateDirectory("$root\demo.repo")
        Push-Location $root
        try {
            $script:cloneExit = 1
            & $paste
            if ($PWD.Path -ne $root) { throw 'Failed clone changed the directory' }
            $script:cloneExit = 0
            & $paste
            if ($PWD.Path -ne "$root\demo.repo" -or ($script:cloneArgs -join ' ') -cne "clone $url") {
                throw 'Bare GitHub URL did not clone and enter the repo'
            }
            $script:cloneArgs = $null
            foreach ($line in "$url extra", 'git@example.com:example-org/demo.repo.git', 'git@github.com:owner/repo') {
                try { & ([scriptblock]::Create($line)) } catch {}
                if ($script:cloneArgs) { throw "Unexpected clone for $line" }
            }
        } finally { Pop-Location }
    }
    foreach ($version in 'one', 'two') {
        [IO.File]::WriteAllText("$root\source\config\atuin\config.toml", $version)
        dotsync 6>$null
        if ([IO.File]::ReadAllText("$root\deploy\config\atuin\config.toml") -ne $version -or
            (Test-Path "$root\deploy\config\atuin\atuin")) { throw 'Repeated sync nested the config' }
    }
    $stamp = [datetime]::UtcNow.Date.AddDays(-2)
    $files = "$root\deploy\powershell\tools.ps1", "$root\deploy\config\atuin\config.toml"
    foreach ($file in $files) { [IO.File]::SetLastWriteTimeUtc($file, $stamp) }
    dotsync 6>$null
    foreach ($file in $files) {
        if ([IO.File]::GetLastWriteTimeUtc($file) -ne $stamp) { throw "Unchanged file rewritten: $file" }
    }
    if ([IO.File]::ReadAllText("$root\deploy\powershell\local.ps1") -ne 'mine') { throw 'Local profile overwritten' }

    # Use a private module and no Atuin executable or real history.
    New-Module -Name Atuin -ScriptBlock {
        $script:hasExpectedReadLineOverload = $true
        function PSConsoleHostReadLine {}
        function Invoke-AtuinSearch([string] $ExtraArgs) { $ExtraArgs }
        $ExecutionContext.SessionState.Module.OnRemove = { $global:AtuinRemoved = $true }
    } | Import-Module -Global
    $module = Get-Module Atuin
    & $module { param($file) . $file 'fixture.exe' } (Join-Path $sourceDir 'atuin.ps1')
    $writer = & $module {
        if ($script:historyWriter) { throw 'Loaded history writer before the first command' }
        $script:historyWriter = New-HistoryWriter
        if ((Invoke-AtuinSearch -ExtraArgs '--shell-up-key-binding') -ne '--shell-up-key-binding') {
            throw 'History search lost its keybinding arguments'
        }
        $script:historyWriter.Queue.CompleteAdding()
        if (-not $script:historyWriter.Result.AsyncWaitHandle.WaitOne(3000) -or
            (Invoke-AtuinSearch -ExtraArgs '--fallback') -ne '--fallback') {
            throw 'Stopped history worker broke search'
        }
        $script:historyWriter
    }
    Remove-Module Atuin
    if (-not $global:AtuinRemoved -or -not $writer.Result.IsCompleted -or $global:DotfilesAtuinWriter -or
        (Get-EventSubscriber -Force | Where-Object SubscriptionId -eq $writer.Subscription.SubscriptionId)) {
        throw 'Atuin reload leaked its writer or exit subscription'
    }
    'PowerShell profile checks passed'
} finally {
    [IO.Directory]::Delete($root, $true)
}
