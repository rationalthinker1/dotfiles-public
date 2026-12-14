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

    # Accept the inline suggestion word-by-word, like zsh-autosuggestions' forward-word.
    Set-PSReadLineKeyHandler -Key 'Ctrl+f' -Function ForwardWord
    Set-PSReadLineKeyHandler -Key 'Alt+Enter' -Function AcceptSuggestion
}

#---------------------------------------------------------------------------------------
# Key bindings
#---------------------------------------------------------------------------------------

# Prefix history search on the arrow keys — the single most useful ZSH habit to keep.
Set-PSReadLineKeyHandler -Key 'UpArrow'   -Function HistorySearchBackward
Set-PSReadLineKeyHandler -Key 'DownArrow' -Function HistorySearchForward

# Readline muscle memory that Windows edit mode does not bind by default.
Set-PSReadLineKeyHandler -Key 'Ctrl+w'     -Function BackwardKillWord
Set-PSReadLineKeyHandler -Key 'Ctrl+u'     -Function BackwardDeleteLine
Set-PSReadLineKeyHandler -Key 'Ctrl+a'     -Function BeginningOfLine
Set-PSReadLineKeyHandler -Key 'Ctrl+e'     -Function EndOfLine
Set-PSReadLineKeyHandler -Key 'Alt+Backspace' -Function BackwardKillWord

# The rest of the emacs kill-ring pair bound in .zshrc:269-278. Ctrl+k/Ctrl+y are the
# half that Windows edit mode leaves unbound.
Set-PSReadLineKeyHandler -Key 'Ctrl+k'     -Function KillLine
Set-PSReadLineKeyHandler -Key 'Ctrl+y'     -Function Yank

# Word-wise movement on Ctrl+arrows, matching .zshrc:281-284.
Set-PSReadLineKeyHandler -Key 'Ctrl+LeftArrow'  -Function BackwardWord
Set-PSReadLineKeyHandler -Key 'Ctrl+RightArrow' -Function ForwardWord

# Menu completion instead of cycling — the closest built-in analogue to fzf-tab.
# PSFzf overrides this in tools.ps1 when it is installed.
Set-PSReadLineKeyHandler -Key 'Tab'       -Function MenuComplete
Set-PSReadLineKeyHandler -Key 'Shift+Tab' -Function TabCompletePrevious

# Ctrl+R stays on the built-in reverse search here; atuin rebinds it in tools.ps1
# when present. Keeping the fallback means history search always works.
Set-PSReadLineKeyHandler -Key 'Ctrl+r' -Function ReverseSearchHistory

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
