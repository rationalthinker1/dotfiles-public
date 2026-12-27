#=======================================================================================
# PSReadLine — replaces zsh-autosuggestions, zsh-syntax-highlighting and history search
#
# Ships with PowerShell 7, so this is guaranteed available. Predictive IntelliSense
# (the inline grey suggestion, ZSH's autosuggest equivalent) needs PSReadLine 2.2+;
# ListView needs 2.2+ as well. Both are version-guarded below.
#=======================================================================================

$psrl = Get-Module PSReadLine
# ConsoleHost preloads the editor for interactive sessions. Remember this
# before our own import so a reload cannot turn a command into a live tab.
if ($null -eq $script:DotfilesInteractiveConsole) {
    $script:DotfilesInteractiveConsole = $IsWindows -and $Host.Name -eq 'ConsoleHost' -and
        $psrl -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
}
if (-not $psrl) { $psrl = Import-Module PSReadLine -PassThru -ErrorAction SilentlyContinue }
if (-not $psrl) { return }

Set-PSReadLineOption -EditMode Windows
Set-PSReadLineOption -BellStyle None -HistoryNoDuplicates -HistorySearchCursorMovesToEnd `
    -MaximumHistoryCount 100000 -ShowToolTips

#---------------------------------------------------------------------------------------
# Predictive IntelliSense — the zsh-autosuggestions analogue
#---------------------------------------------------------------------------------------

# Not when output is redirected: PSReadLine then rejects prediction with an error, which
# any `pwsh ... > file` run of this profile would print.
if ($psrl.Version -ge [version]'2.2.0' -and -not [Console]::IsOutputRedirected) {
    # HistoryAndPlugin picks up CompletionPredictor when it is installed; falls back to
    # plain History when it is not, so this is safe either way.
    Set-PSReadLineOption -PredictionSource HistoryAndPlugin

    # InlineView renders the suggestion as trailing grey text on the current line —
    # the faithful zsh-autosuggestions equivalent. ListView drops a dropdown of
    # candidates below the prompt instead; switch in local.ps1 if you prefer it:
    #   Set-PSReadLineOption -PredictionViewStyle ListView
    Set-PSReadLineOption -PredictionViewStyle InlineView

    Set-PSReadLineKeyHandler -Key 'Alt+Enter' -Function AcceptSuggestion
}

#---------------------------------------------------------------------------------------
# Key bindings
#---------------------------------------------------------------------------------------

# Atuin and PSFzf can replace the fallback search and completion bindings.
. "$PSScriptRoot/shared-keys.ps1"

#---------------------------------------------------------------------------------------
# Don't persist obviously sensitive command lines to the history file
#---------------------------------------------------------------------------------------

Set-PSReadLineOption -AddToHistoryHandler {
    param([string] $line)

    if ($line.Length -lt 4) { return $false }
    if ($line -match '(?i)(password|passwd|secret|token|apikey|api_key|credential|-AsPlainText)') {
        return $false
    }
    return $true
}
