"""Compare isolated Zsh and PowerShell 7 profiles from WSL with stub tools."""

import difflib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib


ROOT = Path(__file__).resolve().parents[2]
NAMES = "BAT_THEME FZF_DEFAULT_OPTS FZF_DEFAULT_COMMAND FZF_CTRL_T_COMMAND FZF_ALT_C_COMMAND FZF_CTRL_T_OPTS _ZO_FZF_OPTS"
ALIASES = "l ll lls lt ld l. llt lllt llllt fdf fdd"


def run(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def check():
    run(sys.executable, ROOT / "scripts/generate-tool-defaults.py", "--check")
    groups = tomllib.loads((ROOT / "config/shared/aliases.toml").read_text())
    shortcuts = " ".join(name for group in groups.values() for name in group)
    atuin = tomllib.loads((ROOT / "config/atuin/config.toml").read_text())
    assert atuin["inline_height"] == 12
    assert atuin["keymap"]["emacs"]["right"] == "return-selection"
    phases = run("zsh", "-fc", """
source config/zsh/functions/maintain.zsh
maintain --plan --only health,3,packages
maintain --plan --only cleanup --skip-cleanup
maintain --plan --skip 1,containers,services --skip-cleanup
if maintain --plan --only= 2>/dev/null; then exit 1; fi
""", cwd=ROOT)
    assert phases.splitlines() == ["Phases: packages,health", "Phases: none", "Phases: runtimes,packages,health"]
    pwsh = ["pwsh.exe", "-NoProfile", "-Command"]
    temp = run("wslpath", "-u", run(*pwsh, "[IO.Path]::GetTempPath()"))
    with tempfile.TemporaryDirectory(dir=temp) as directory:
        root = Path(directory)
        (root / "powershell").mkdir()
        for name in ("profile.ps1", "tools.ps1", "tool-defaults.ps1", "aliases.ps1", "shared-aliases.ps1"):
            shutil.copy(ROOT / "powershell" / name, root / "powershell")
        zsh = root / ".config/zsh"
        zsh.mkdir(parents=True)
        for name in (".zshenv", ".zshrc", "aliases.zsh", "tool-defaults.zsh", "shared-aliases.zsh", "shared-keys.zsh"):
            shutil.copy(ROOT / "config/zsh" / name, zsh)
        for tool in ("atuin", "ripgrep"):
            shutil.copytree(ROOT / "config" / tool, root / "config" / tool)

        # Capture the actual argument vectors. Shell quoting must keep paths intact.
        zprobe = '''
source .config/zsh/.zshenv
source .config/zsh/.zshrc >/dev/null
[[ $ATUIN_CONFIG_DIR == "$HOME/.config/atuin" &&
   $RIPGREP_CONFIG_PATH == "$HOME/.config/ripgrep/.ripgreprc" ]] || exit 1
for key in ${=names}; do print -r -- "$key=${(P)key}"; done
commands[eza]=/bin/true
function eza() { print -rl -- "$@" }
function fd() { print -rl -- "$@" }
for name in ${=shortcuts}; do eval "$name 'two words'"; done
for cmd in git docker npm yarn pnpm bun; do
    functions[$cmd]='print -rl -- "$0" "$@"'
done
for name in ${=simple}; do eval "$name 'two words'"; done
dcu api
for marker in package.json pnpm-lock.yaml yarn.lock bun.lock; do
    touch "$marker"
    for action in dev install outdated upgrade; do run "$action" 'two words'; done
done
export BAT_THEME=private
source .config/zsh/.zshrc >/dev/null
[[ $BAT_THEME == private ]] || exit 1
'''
        env = dict(HOME=directory, PATH="/usr/bin:/bin",
                   TERM="xterm", names=NAMES, shortcuts=ALIASES, simple=shortcuts)
        unix = run("zsh", "-fic", zprobe, env=env, cwd=root)
        for name in ("package.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock"):
            (root / name).unlink()
        win = run(*pwsh, f"""
$ErrorActionPreference = 'Stop'
$names = '{NAMES}'.Split(' ')
foreach ($name in $names) {{ [Environment]::SetEnvironmentVariable($name, $null) }}
$env:LOCALAPPDATA = $PWD.Path
$env:ATUIN_CONFIG_DIR = $env:RIPGREP_CONFIG_PATH = $null
$env:PATH = $PWD.Path
foreach ($tool in 'bat','eza','fd','rg','fzf','atuin','docker') {{ [IO.File]::WriteAllText("$PWD/$tool.cmd", '') }}
$packages = "$PWD/Microsoft/WinGet/Packages"
foreach ($id in 'dandavison.delta','sharkdp.bat') {{
    $name = $id.Split('.')[1]
    $folder = [IO.Directory]::CreateDirectory("$packages/$($id)_Microsoft.Winget.Source_fixture/$name-1")
    [IO.File]::WriteAllText("$folder/$name.exe", '')
}}
. ./powershell/profile.ps1
if (-not (Test-Command delta) -or $env:PATH -like '*bat-1*') {{ throw 'Incorrect WinGet path precedence' }}
if ($env:ATUIN_CONFIG_DIR -ne "$PWD\\config\\atuin" -or
    $env:RIPGREP_CONFIG_PATH -ne "$PWD\\config\\ripgrep\\.ripgreprc") {{ throw 'Incorrect config paths' }}
foreach ($key in $names) {{ "$key=$([Environment]::GetEnvironmentVariable($key))" }}
function eza {{ $args }}
function fd {{ $args }}
foreach ($name in '{ALIASES}'.Split(' ')) {{ & $name 'two words' }}
function Get-DockerHostIp {{ 'fixture' }}
function docker {{
    if ($args[0] -eq 'compose' -and $env:IP_ADDRESS -ne 'fixture') {{ throw 'Missing Docker IP' }}
    'docker'; $args
}}
$env:IP_ADDRESS = 'original'
foreach ($cmd in 'git','npm','yarn','pnpm','bun') {{
    Set-Item "Function:$cmd" {{ $MyInvocation.MyCommand.Name; $args }}
}}
foreach ($name in '{shortcuts}'.Split(' ')) {{ & $name 'two words' }}
dcu api
if ($env:IP_ADDRESS -ne 'original') {{ throw 'Compose changed the shell environment' }}
foreach ($marker in 'package.json','pnpm-lock.yaml','yarn.lock','bun.lock') {{
    [IO.File]::WriteAllText("$PWD/$marker", '')
    foreach ($action in 'dev','install','outdated','upgrade') {{ run $action 'two words' }}
}}
$env:BAT_THEME = 'private'
. ./powershell/profile.ps1
if (($env:PATH.Split(';') -like '*delta-1').Count -ne 1) {{ throw 'Duplicate WinGet path' }}
if ($env:BAT_THEME -ne 'private') {{ throw 'Profile clobbered a local override' }}
""", cwd=root)
        # Banners may render differently on legacy Windows console code pages.
        unix, win = ["\n".join(s for s in text.splitlines() if " Using " not in s) for text in (unix, win)]
        if unix != win:
            raise SystemExit("\n".join(difflib.unified_diff(unix.splitlines(), win.splitlines(), "zsh", "pwsh")))
        assert "docker\ncompose\nlogs\n-tf\ntwo words" in unix
        assert "docker\ncompose\nup\n-d\napi" in unix
        for manager in ("npm", "pnpm", "yarn", "bun"):
            upgrade = "upgrade" if manager == "yarn" else "update"
            script = "run\ndev" if manager in ("npm", "bun") else "dev"
            for command in (script, "install", "outdated", upgrade):
                assert f"{manager}\n{command}\ntwo words" in unix
        print("Shared tool defaults and shortcut arguments match")


if __name__ == "__main__":
    check()
