# Sourced inside Atuin's module so its search widgets and session stay intact.
param([string] $Executable)

if (-not $script:hasExpectedReadLineOverload -or $Executable -notlike '*.exe' -or
    -not ${function:Invoke-AtuinSearch} -or $function:PSConsoleHostReadLine.Module.Name -ne 'Atuin') { return }

$script:historyExe = $Executable
$script:historyWriter = $null
$script:historyPending = $false

function script:New-HistoryWriter {
    # Process.Start itself blocks for ~170 ms here. One ordered worker keeps
    # both launches off the input thread and pairs each end with its own ID.
    $queue = [Collections.Concurrent.BlockingCollection[object]]::new()
    $worker = [powershell]::Create()
    $null = $worker.AddScript({
        param($queue)
        foreach ($item in $queue.GetConsumingEnumerable()) {
            if ($item -is [Threading.Tasks.TaskCompletionSource[bool]]) {
                $item.SetResult($true)
                continue
            }
            $starting = $item -is [Diagnostics.ProcessStartInfo]
            if ($starting) {
                $info = $item
                $id = $null
            } elseif ($id) {
                $info.Arguments = "history end --hook $item -- $id"
                $id = $null
            } else { continue }

            $process = [Diagnostics.Process]::new()
            try {
                $process.StartInfo = $info
                [void]$process.Start()
                $process.StandardInput.Close()
                $process.BeginErrorReadLine()
                $output = $process.StandardOutput.ReadToEndAsync()
                # A stuck hook or inherited pipe must not block reload and exit indefinitely.
                if (-not $process.WaitForExit(10000)) { $process.Kill(); continue }
                if ($starting -and $process.ExitCode -eq 0 -and $output.Wait(1000)) {
                    $id = $output.Result.Trim()
                }
            } catch {
                # History is best-effort, as in Atuin's own shell hook.
                $id = $null
            } finally {
                [void]$info.Environment.Remove('ATUIN_COMMAND_LINE')
                $process.Dispose()
            }
        }
    }).AddArgument($queue)
    $writer = @{ Queue = $queue; Worker = $worker; Result = $worker.BeginInvoke() }
    # PowerShell.Exiting doesn't deliver subscriber MessageData. Its action
    # runs in a different module, outside the Atuin session scope.
    $global:DotfilesAtuinWriter = $writer
    $finish = {
        $writer = $global:DotfilesAtuinWriter
        $writer.Queue.CompleteAdding()
        $null = $writer.Worker.EndInvoke($writer.Result)
    }
    $writer.Subscription = $ExecutionContext.Events.SubscribeEvent(
        $null, $null, 'PowerShell.Exiting', $null, $finish, $true, $false)
    return $writer
}

function global:PSConsoleHostReadLine {
    $ok = $?
    $nativeExit = $global:LASTEXITCODE
    $writerStopped = $script:historyWriter -and
        ($script:historyWriter.Result.IsCompleted -or $script:historyWriter.Queue.IsAddingCompleted)
    if ($script:historyPending -and -not $writerStopped) {
        $code = if ($ok) { 0 } elseif ($nativeExit) { $nativeExit } else { 1 }
        $duration = (Get-History -Count 1).Duration.Ticks * 100
        $script:historyWriter.Queue.Add("--exit=$code --duration=$duration")
    }
    $script:historyPending = $false

    Microsoft.PowerShell.Core\Set-StrictMode -Off
    $line = [Microsoft.PowerShell.PSConsoleReadLine]::ReadLine(
        $Host.Runspace, $ExecutionContext, [Threading.CancellationToken]::None, $ok)
    # Atuin excludes leading spaces. Let Atuin apply all other history filters.
    if ($line -and -not $line.StartsWith(' ') -and -not $writerStopped) {
        if (-not $script:historyWriter) { $script:historyWriter = New-HistoryWriter }
        $info = [Diagnostics.ProcessStartInfo]::new($script:historyExe, 'history start --hook --command-from-env')
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        # Snapshot the directory and environment before a command can change either.
        $info.WorkingDirectory = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
        $info.Environment['ATUIN_COMMAND_LINE'] = $line
        $info.Environment['ATUIN_SHELL'] = 'powershell'
        $script:historyWriter.Queue.Add($info)
        $script:historyPending = $true
    }
    $global:LASTEXITCODE = $nativeExit
    return $line
}

# An immediate Ctrl+R or Up must see the command that just finished.
$script:originalSearch = ${function:Invoke-AtuinSearch}
function script:Invoke-AtuinSearch {
    param([string] $ExtraArgs = '')
    if ($script:historyWriter -and -not $script:historyWriter.Result.IsCompleted -and
        -not $script:historyWriter.Queue.IsAddingCompleted) {
        # A late acknowledgement is safe even if search has already fallen back to disk.
        $ready = [Threading.Tasks.TaskCompletionSource[bool]]::new()
        $script:historyWriter.Queue.Add($ready)
        [void]$ready.Task.Wait(5000)
    }
    & $script:originalSearch -ExtraArgs $ExtraArgs
}

$script:originalOnRemove = $ExecutionContext.SessionState.Module.OnRemove
$ExecutionContext.SessionState.Module.OnRemove = {
    & $script:originalOnRemove
    if ($script:historyWriter) {
        $writer = $script:historyWriter
        $ExecutionContext.Events.UnsubscribeEvent($writer.Subscription)
        $writer.Queue.CompleteAdding()
        $null = $writer.Worker.EndInvoke($writer.Result)
        $writer.Worker.Dispose()
        $writer.Queue.Dispose()
        $global:DotfilesAtuinWriter = $null
    }
}
