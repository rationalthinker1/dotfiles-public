# Git reads XDG defaults before ~/.gitconfig, so machine-specific settings win.
$ErrorActionPreference = 'Stop'
if ($env:GIT_CONFIG_GLOBAL) {
    Write-Warning 'GIT_CONFIG_GLOBAL is set. Leaving the custom Git configuration alone.'
    return
}
$base = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { "$HOME/.config" }
$dir = [IO.Directory]::CreateDirectory("$base/git").FullName
$config = "$dir/config"
$shared = (Split-Path -Parent $PSScriptRoot).Replace('\', '/') + '/config/git'
if (-not (Test-Path -LiteralPath "$shared/aliases.gitconfig" -PathType Leaf)) {
    throw 'Deploy config/git before configuring Git'
}
if ((git config --file $config --get-all include.path) -notcontains "$shared/aliases.gitconfig") {
    git config --file $config --add include.path "$shared/aliases.gitconfig"
    if ($LASTEXITCODE) { throw 'Could not include shared Git settings' }
}
if (-not (Test-Path -LiteralPath "$dir/ignore") -and -not (git config --file $config --includes --get core.excludesFile) -and
    -not (git config --global --includes --get core.excludesFile)) {
    git config --file $config core.excludesFile "$shared/ignore"
    if ($LASTEXITCODE) { throw 'Could not configure the Git ignore file' }
}
