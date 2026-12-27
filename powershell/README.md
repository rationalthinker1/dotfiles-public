# PowerShell 7 configuration

A PowerShell counterpart to the ZSH configuration in `config/zsh/`. The goal is **pwsh
usable** — a native Windows shell that feels familiar when you drop into it — not a full
port of the 40-plugin ZSH setup.

The alias and helper layer is now a fairly complete port (see **Ported helpers** below);
what is deliberately *not* ported is everything platform-bound: no plugin manager, no
forgit, no `apt`/`systemctl`/`dock`, no zsh language features that PowerShell lacks.

## What this is

Most of the value in `config/zsh/` is not ZSH at all: it is the ~40 binaries zi fetches from
GitHub releases (fd, rg, bat, eza, fzf, zoxide, delta, lazygit, atuin, …). Those are
cross-platform and run natively on Windows, so this side only needs to replace the thin
shell-specific layer on top of them.

| ZSH | Here |
|---|---|
| zsh-autosuggestions, zsh-syntax-highlighting, history search | PSReadLine (ships with PS7) |
| fzf + fzf-tab | PSFzf (lazy-loaded) |
| zoxide, atuin | same binaries — both support PowerShell natively |
| powerlevel10k | oh-my-posh |
| compinit + zstyle | `Register-ArgumentCompleter`, tool-generated completers |
| zi | winget, falling back to scoop (see `install.ps1`) |
| `aliases.zsh` | `aliases.ps1` — mostly *functions*, see below |

## Install

From a native Windows PowerShell 7 session — **not** pwsh inside WSL:

```powershell
pwsh -ExecutionPolicy Bypass -File \\wsl.localhost\<Distro>\home\<user>\.dotfiles\powershell\install.ps1
```

`-ExecutionPolicy Bypass` is required only while running the installer *from the repo*: a
UNC path is the Internet zone, so the script is refused as "not digitally signed". Once
installed, the profile runs from local disk and needs no such flag. If the repo is already
on a Windows drive, plain `pwsh -File .\powershell\install.ps1` is enough.

Idempotent — safe to re-run. `-SkipTools` skips the package-install step; `-SkipSsh`
skips the SSH key copy.

Each tool carries an id for **both** package managers: winget is tried first, scoop
picks up whatever winget could not supply (`ouch` is scoop-only; `lazygit` needs the
`extras` bucket, which is added on demand). A tool already on PATH from any source —
chocolatey, mise, a manual install — is left alone.

It installs modules and CLI tools, then **copies** the profile to
`%LOCALAPPDATA%\dotfiles\` and points `$PROFILE.CurrentUserAllHosts` there. Symlinking
needs Developer Mode or an elevated shell; when unavailable it writes a stub that
dot-sources the deployed copy instead, which works the same way.

### SSH keys

The last step copies the repo's `.ssh/` into `%USERPROFILE%\.ssh` and locks each private
key's ACL to the current user. Windows git, VS Code and every other native tool use the
Windows OpenSSH client, which reads that directory and has no view of WSL's `~/.ssh`;
without this, `git clone git@github.com:…` fails with `Permission denied (publickey)`
while the same clone succeeds one shell over in WSL.

The keys are copied for the same reason the profile is — OpenSSH cannot read a UNC path's
ACLs and refuses the key rather than guessing. A destination file already matching the
repo by hash is left alone; one that differs is backed up before being replaced, so a key
generated on the machine is never silently lost. `rc` is skipped (it is a WSL-side sshd
hook). Pass **`-SkipSsh`** on any machine where the private keys should not land on the
Windows side.

### Why a copy, not a link into the repo

When the repo lives in WSL, pointing `$PROFILE` at it over `\\wsl.localhost\` breaks in
three separate ways — and all three are silent or misleading:

1. **`wsl --shutdown` kills the shell's config.** The profile simply cannot be read.
2. **Execution policy refuses it.** A UNC path is the *Internet* zone, so every fragment
   is rejected as "not digitally signed" no matter how much you trust the repo.
3. **It is slow.** Every shell start pays 9p/UNC round-trips for five files.

So after install nothing the profile touches lives in WSL — the fragments *and* the
shared tool configs (`atuin`, `mise`, `ripgrep`, the `ref` cheat sheets) are all copied
to local disk. `%LOCALAPPDATA%` is chosen over `Documents\PowerShell` because Documents
is often OneDrive-redirected, which adds cloud sync and placeholder files to something
that must always just be readable.

The trade-off is that repo edits are not live. After changing `powershell/*.ps1`:

```powershell
dotsync    # re-copy from the repo (needs WSL running)
reload     # apply to the current session
```

`dotsync` reads `%LOCALAPPDATA%\dotfiles\.source`, written at install time. `local.ps1`
is never overwritten — it is machine-specific and lives only in the deployed directory.

**From the WSL side, `update-all` (`maintain`) does this for you.** On WSL it refreshes an
existing deployment in phase 2, so the two shells do not drift just because you only ever
run maintenance from zsh. It performs the copy in zsh rather than calling `dotsync`,
deliberately: `dotsync` is *defined by* the profile being synced, so a bad edit that
breaks the profile also removes the one command that could repair it. It only refreshes a
deployment that already exists — creating one is `install.ps1`'s job, since linking
`$PROFILE` is part of that.

The Windows side has its own `maintain` / `update-all` whose phase 4 does the same sync
from this end — see **Maintenance** below. Whichever shell you run maintenance from, the
other one stops drifting.

## Timing a slow launch

Start a child shell with timing enabled. The report stays in memory. No command
history, paths or environment values are recorded.

```powershell
$env:DOTFILES_STARTUP_TIMING = '1'
pwsh
# At the new prompt
$DotfilesStartupMs
# After exiting the child, disable timing in the parent
Remove-Item Env:DOTFILES_STARTUP_TIMING
```

`ProcessToPrompt` measures milliseconds from process creation through the first
prompt call. It excludes Windows Terminal opening the tab. `BeforeProfile` covers
PowerShell startup before this profile. `ProfileTotal` includes all stages from
`Setup` through `local.ps1`. On Windows, `PathAndMiseStart` indexes PATH and
starts `mise.exe` while `ToolConfig` sets up the shared CLI environment.
`MiseGenerate` measures the remaining wait for the activation script.
When `MiseHookStart` appears, the first directory hook runs while
`psreadline.ps1` loads. `MiseActivate` includes the remaining wait and applies
the environment. Otherwise it includes the full activation and hook.
`PoshStart` queues Oh My Posh launcher generation while zoxide and Atuin load.
`PoshGenerate` measures any remaining wait, `PoshLoad` installs the prompt, and
`FirstPrompt` measures the first render. `reload` keeps the initial report.

In WSL, run `DOTFILES_STARTUP_TIMING=1 zsh`, then `print -l -- $DotfilesStartupMs`.
`ZshrcTotal` measures interactive configuration. `FirstPrompt` measures the
additional time until the line editor starts, excluding deferred CLI registration.

### Measure interactive response from WSL

Run these from the repo root in WSL with Python 3.11+, Windows `pwsh.exe` (7)
on PATH, Zsh as the distro's default shell and the supplied prompt themes.
Omit `--project` unless both home directories contain that trusted Git checkout.

```sh
out=$(mktemp -d)
echo "$out"
python3 tests/scripts/benchmark-shell-startup.py --project Projects/portal > "$out/launches.jsonl"
python3 tests/scripts/benchmark-shell-startup.py --trace > "$out/traces.jsonl"
python3 tests/scripts/benchmark-shell-startup.py --cycles > "$out/cycles.jsonl"
python3 tests/scripts/benchmark-shell-startup.py --history > "$out/history.jsonl"
```

Each JSON line describes a new shell. Exclude block zero (warm-up) and compare
matching blocks. Times are in milliseconds. `prompt` uses the PowerShell title or
Zsh bracketed paste signal. `total` ends at the first computed result and includes
any intentional pause or typing. `response` starts at submission. `repeat` runs
from the first result to the second, including the intervening prompt redraw.
The Windows parent uses an existing console and a running WSL instance. These
tests exclude Terminal window creation and cold VM startup.

`--trace` collects the profile stages separately. `--cycles` compares the
configured and plain prompts with and without Atuin's PSReadLine wrapper
in shuffled order inside each disposable PowerShell process. These probes
start with a space, so they skip history recording.

`--history` uses a private Atuin database per PowerShell session. It checks
that five commands are saved in order with successful exit codes and durations.
`win-burst` sends each command immediately after the previous result.
`win-recorded` waits 750 ms before each submission. Times exclude that wait.
`repeat` is the median for commands two through five. `close` includes
flushing pending writes on exit.

## Layout

| File | Role |
|---|---|
| `profile.ps1` | Entry point. Helpers, then sources the fragments below. |
| `psreadline.ps1` | Autosuggestions, key bindings, history filtering. |
| `tools.ps1` | zoxide / atuin / PSFzf / oh-my-posh / completers, shared tool env. |
| `tool-defaults.ps1` | Generated tool settings and argument lists from `config/shared/tools.toml`. |
| `atuin.ps1` | Windows history writer, loaded inside the Atuin module. |
| `default.omp.json` | Default prompt with native Git status. A local `theme.omp.json` or the bundled Powerlevel10k theme takes precedence. |
| `aliases.ps1` | Aliases and helper functions. |
| `maintain.ps1` | `maintain` / `update-all` — the six-phase maintenance run. |
| `hooks.ps1` | Directory hooks — the `chpwd` equivalent. Sourced last. |
| `local.ps1` | Machine-specific, gitignored. Copy from `local.example.ps1`. |

## Things that surprise people coming from ZSH

**Aliases cannot take arguments.** `alias ll='eza -la'` has no direct translation —
`Set-Alias` maps one name to one command, full stop. Anything carrying flags has to be a
function, which is why `aliases.ps1` is nearly all functions.

**Aliases resolve *before* functions.** PowerShell ships built-in aliases for `ls`, `cat`,
`gc`, `gl`, `h`, `ps` and more. Defining `function gc { git commit }` does nothing at all
until the built-in alias is removed — see the removal loop at the top of `aliases.ps1`.

That loop is deliberately *not* wrapped in a helper function. `cp` is an **AllScope**
alias, so every scope holds its own copy: a removal issued from inside a helper drops
only that call's copy, and the global one survives to keep shadowing `function cp` — even
with `-Scope Global`. Removal has to run in the scope the functions are defined in.

**There is no `.zshenv` / `.zshrc` split.** PowerShell has profile *variants* (per-host,
per-user) but no login/interactive distinction. Environment variables that must exist for
non-interactive sessions belong in the machine environment, not in this profile.

**Startup and prompt rendering.** Windows reuses unchanged PATH directory listings
across reloads. Command lookup checks PATHEXT order, drops removed executables
and refreshes the index after a cached miss. Reload to pick up new aliases.

- PSFzf and posh-git load on first use. The Windows Atuin hook starts an
  ordered background writer on the first recorded command. Ctrl+R and Up wait
  up to five seconds for pending writes, then search saved history. Reload and
  normal exit drain the queue. A stuck hook times out after ten seconds.
  Forced exit or a hook timeout can lose entries. Leading-space commands skip recording.
  Ctrl+R searches global history and Up searches the current workspace. In the
  12-line picker, Right Arrow or Tab puts the selection back at the prompt for
  editing, even mid-query. Enter runs it. Use Ctrl+F to move the query cursor right.
- `maintain` and `update-all` load the maintenance helpers on the first call.
  Their switches are available for Tab completion from the first prompt.
- `update-all` prewarms Zoxide, Atuin, the `gh` and `mise` completion scripts,
  and the Store copy of Oh My Posh. WSL does this after phase 2 sync. With
  `--windows`, Windows handles it in phase 4 after package updates, even with
  `-SkipCleanup`. A separate PowerShell process skips missing tools and
  reuses valid entries. It never sources the generated scripts or `local.ps1`.
  If a cache cannot be saved, the next shell can still generate it on demand.
- The first Tab press for `gh` or `mise` loads that command's completer and
  returns matches. After a tool upgrade this may regenerate its completion script.
- Zoxide, Atuin and completion scripts use a local cache under
  `%LOCALAPPDATA%\dotfiles-pwsh`. Entries depend on the machine, shell version,
  executable, generator and relevant settings. Changing the Atuin config or
  damaging an entry triggers regeneration. When writes fail, the profile can
  use validated output in memory if execution policy permits.
  Mise activates against the current directory and Oh My Posh generates a
  fresh session launcher.
- For the Windows Store version of Oh My Posh, the prompt runs a local copy of
  the installed executable from `%LOCALAPPDATA%\dotfiles-pwsh\<package-id>\`.
  This avoids activating the Store app twice per launch. The Store still manages
  updates and the `oh-my-posh` command on PATH. A new package gets its own copy
  so open tabs can keep using the previous version. After closing those tabs,
  you can delete old `ohmyposh.cli_*` directories from that cache.
- Interactive Windows consoles with the default theme start the Oh My Posh
  renderer during profile load. On supported versions it caches the transient
  prompt for the first Enter. Custom themes keep their deferred renderer.
  Only commands listed in the default theme (currently `aws` and `az`) trigger
  its tooltip lookups. Set `POSH_DISABLE_STREAMING` before startup to use one
  process per prompt.

**`$PSScriptRoot` follows the symlink, not its target.** `$PROFILE` is a link (or stub)
pointing at the deployed `profile.ps1`, so the file resolves its own link before looking
for the fragments; otherwise it searches beside the *link* and silently finds nothing.

**`ResolveLinkTarget($true)` is wrong for UNC targets — do not "simplify" back to it.**
The `$true` overload means "return the final target" and looks like the obviously correct
call. For a link whose target is a UNC path it splices the raw reparse data
(`\??\UNC\server\share\…`) onto the link's *own* directory:

```
target:   \\wsl.localhost\Ubuntu\home\u\.dotfiles\powershell\profile.ps1
returned: \\wsl.localhost\Ubuntu\home\u\.dotfiles\UNC\wsl.localhost\…\profile.ps1
```

`ProfileDir` then points somewhere that exists in name only, every fragment `Test-Path`
fails, and the profile completes having done **nothing** — no aliases, no prompt, no
keybindings, and not a word logged. `LinkTarget` and `ResolveLinkTarget($false)` both
return the correct path, so `profile.ps1` tries the raw target first and **verifies each
candidate** against a known sibling file before trusting it. It also warns when zero
fragments load, because that silence is what made the bug invisible.

**`Get-Module -ListAvailable <Name>` is unreliable until the module analysis cache is
warm.** It can return nothing for a module that is definitely installed — lookup by
explicit *path* still works, and a full unfiltered enumeration repopulates the cache.
OneDrive-redirected `Documents` (where user-scope modules land) widens that window.
Practical effect: on a cold cache the PSFzf and posh-git gates in `tools.ps1` can
false-negative, so `Ctrl+T` or `git <tab>` quietly do not wire up. It self-heals on a
later shell start.

**There is no `chpwd`, but there is an equivalent.**
`$ExecutionContext.SessionState.InvokeCommand.LocationChangedAction` fires on every
location change, including zoxide's `cd`. `hooks.ps1` uses it for the two things
`config/zsh/hooks.zsh` does: auto-activating a `.venv` and trust-checked `.dirrc`
sourcing. Handlers are held in a list and dispatched inside a `try`, so one bad
`.dirrc.ps1` cannot break every subsequent `cd`.

## Ported helpers worth knowing

`killport` and `lsp` mirror the zsh functions of the same name. `killport 3000` kills
whatever listens on that port; `killport` with no argument opens an fzf picker over the
listening sockets (Tab to multi-select). On Windows the listener list comes from
`Get-NetTCPConnection`; under pwsh-in-WSL it falls back to `lsof`, parsed the same way
the zsh helper does. `killp` is the process-wide counterpart.

`ref` reads the same `config/zsh/references/*.md` cheat sheets the zsh function does —
`ref rg`, `ref -e jq`, `ref --list`.

`ghard` exists here, unlike in earlier versions, because `git_reset` was ported with it:
the confirmation prompt and dropped-commit summary are the point, so the guard came over
rather than the bare `git reset --hard`.

`extract` prefers `ouch` and otherwise uses the **Windows** toolbox — `tar` (ships with
Windows 10+), `Expand-Archive`, then 7-Zip — not the Unix per-format chain from zsh.

`genpass` uses .NET's CSPRNG rather than shelling out to `openssl`, which is not standard
on Windows.

The **npm/yarn/pnpm** aliases came over wholesale (`ni nid nig nrd nrb nrs nrt nrl nrf
nci ncc nou nup`, `yi yag yrm yup yui yout ycc yd yb`, `pi pna pnad pr`, `pkg pkgj`), plus
`run`, which picks the package manager from the lock file — bun first, since bun projects
often still carry a stale `package-lock.json`. Note `ni` is a **built-in alias for
`New-Item`** and had to be added to the removal loop; anything similar must be too.

Also ported: `serve` `note` `dirsize` `replace-in-files` `unzipd` `bak` `bakt` `psg`
`hgrep` `ports` `myip_local`, the `llt`/`lllt`/`llllt` tree ladder and `l.`, and the git
helpers `gse` `git-clone` `gpuf` `cc`.

Paste a GitHub SSH URL like `git@github.com:owner/repo.git` on its own line in
interactive PowerShell and press Enter. The shell runs `git-clone` and enters
the new directory only if cloning succeeds. Use `git-clone` explicitly for
other hosts, options or a custom destination.

`dotsync` re-copies the repo into the deployed directory (see **Why a copy** above);
`dotfiles` cd's to the git repo when WSL is up, and warns and opens the deployed copy when
it is not.

**Deliberately absent:** `gco` and `grs` (forgit owns those names in zsh — see the reserved
list at `config/zsh/aliases.zsh:886-906`), and everything Linux-only — `dock`, `zi-audit`,
the `apt` and `systemctl` blocks, suffix and global aliases (no PowerShell
equivalent exists), and the WSL `subl`/`code` shims, which are unnecessary because both
binaries are already on PATH natively.

## Maintenance — `maintain` (alias `update-all`)

`maintain.ps1` is the pwsh counterpart of `config/zsh/functions/maintain.zsh`. Same name,
same alias, same contract; a different six phases, because apt, snap, flatpak and zinit do
not exist here.

| Phase | What runs |
|---|---|
| 1. Package managers | `winget upgrade --all`, `scoop update`/`update *`/`cleanup *`, `choco upgrade all` |
| 2. Runtimes & modules | PowerShell modules, `mise upgrade`, `rustup update`, `gh extension upgrade --all`, `claude update` |
| 3. Global packages | npm, pnpm, uv (self + tools), pipx, `cargo install-update`, `atuin sync` |
| 4. Dotfiles deployment | Refresh `%LOCALAPPDATA%\dotfiles` with `dotsync` and prewarm PowerShell caches |
| 5. Cleanup & caches | `mise prune`, scoop/npm/pnpm/yarn/uv/pip/go caches, `%TEMP%` entries older than 30 days |
| 6. Health & integrity | PATH shadows, dead PATH entries, pending reboot, disk report |

```powershell
maintain              # or: update-all
maintain -Plan        # preview the phases without running anything
maintain -Only packages,health -Plan
maintain -Skip 1,cleanup -Plan
maintain -Install     # run install.ps1 first (needs WSL up — the repo lives there)
maintain -NoInstall   # suppress the install prompt (used by WSL's explicit --windows bridge)
maintain -Elevate     # one UAC prompt for winget + chocolatey, no question asked
maintain -NoElevate   # never elevate (chocolatey is then skipped)
maintain -SkipCleanup # skip phase 5, the only phase that deletes anything
maintain -Help
```

In WSL the equivalent preview is `update-all --only packages,health --plan`.
Both shells accept numbers and the names `system`, `runtimes`, `packages`,
`cleanup` and `health`. Phase 4 is `deploy` in PowerShell and `containers`
in WSL. WSL also has phase 7 for `services`.

### One UAC prompt, not one per package

Unelevated, `winget upgrade --all` prints *"The installer will request to run as
administrator. Expect a prompt."* against every machine-scope package, and you sit
through a dialog for each.

**Windows has no sudo credential cache.** The zsh side primes `sudo -v` once and holds it
with a keep-alive loop; there is no equivalent here. UAC consent is granted per *process*,
at creation, and cannot be held or renewed. Microsoft's `sudo.exe` (Windows 11 24H2+,
off by default behind Settings ▸ System ▸ For developers) is a launcher, not a cache — it
prompts every invocation. Only third-party gsudo has a real cache.

So the only way to collapse N prompts into one is to elevate **one** process and do all
the privileged work inside it. That is what phase 1 does: winget and chocolatey are
collected into a single elevated pwsh child — one UAC dialog — which tees its output so
you watch it live and the parent replays the capture into the transcript. Per-step exit
codes come back through a JSON file, because one process has only one exit code.

The dialog is raised **before** the phases start, alongside the `-Install` question, so it
never appears minutes into a run you walked away from. It is the one prompt here that
defaults to **Y**: declining does not save you a dialog, it multiplies one into
one-per-package. Cancelling the UAC dialog is treated as an answer, not a failure — the
same commands then run unelevated.

**scoop is never elevated.** It is a per-user install by design; run as admin it writes
files owned by the admin token into `~\scoop`, and later user-mode updates fail on them.
That is why elevation is scoped to winget and chocolatey rather than applied to the whole
run — and why `maintain` should not be launched from an already-elevated shell if you can
avoid it.

**scoop runs concurrently with the elevated window**, rather than waiting behind it. The
elevated child is started with `-PassThru` and *not* `-Wait`; scoop's bucket refresh and
app upgrades run in the parent meanwhile, and the wait happens after. Phase 1 then costs
roughly the longer of the two instead of their sum — measured at 2.20s vs 2.89s on a
synthetic 2s/0.9s split, i.e. scoop's time is absorbed almost entirely.

That overlap is safe because the two managers share nothing: winget writes Program Files
/ WindowsApps and the machine PATH, scoop writes `~\scoop` and the user PATH — different
stores, different registry values, no common lock. The one shared resource that could
bite is Windows Installer's global `_MSIExecute` mutex (only one MSI machine-wide; the
loser gets 1618, "another installation is already in progress"). winget hits MSIs
constantly, scoop almost never — all 23 apps installed here are portable archives — so
this is safe in practice rather than by guarantee. If it ever fires it surfaces as an
ordinary failed scoop step, recorded not fatal, and a re-run clears it.

What it inherits from the zsh version is the contract, not the step list: a missing tool
is skipped with a reason, a failing step is **recorded and never fatal**, and the run ends
with reclaimed disk plus every failure, returning `$false` if any occurred. Each run is
transcribed to `%LOCALAPPDATA%\dotfiles\logs\maintain\` (10 kept).

Three details worth knowing:

- **Phase 4 is the one with no zsh equivalent**, and the reason this exists on Windows at
  all: the profile is a *copy*, so repo edits are invisible until something syncs them.
  From WSL, `update-all`'s phase 2 does it; this does it from the Windows side. It calls
  `dotsync` rather than re-implementing the copy — the zsh side's reason for not doing
  that (dotsync is defined by the profile it syncs) does not apply, since `maintain`
  itself lives in that same profile.
- **`-Install` shells out with `-ExecutionPolicy Bypass`.** It runs the *repo* copy of
  `install.ps1`, which is reached over `\\wsl.localhost\` — the Internet zone, so without
  the flag pwsh refuses it as "not digitally signed". Same flag and same reason as the
  install command in **Install** above; you do not pass it yourself.
- **winget's exit code is not a boolean.** `0x8A150014` (nothing matched) and `0x8A15002B`
  (nothing applicable) are routine and are allowlisted; everything else, including
  `0x8A15002C` (some package in `--all` failed), is reported as a failure.
- **Only user-installed modules are updated.** `Get-Module -ListAvailable` also returns the
  copy bundled with pwsh and the Windows PowerShell 5.1 copy under `Program
  Files\WindowsPowerShell\Modules`; `Update-PSResource -Scope CurrentUser` cannot touch
  either and fails on both. So the *package manager* is asked what it installed
  (`Get-PSResource` / `Get-InstalledModule`), not the module loader. Without that,
  PSReadLine reports a failure on every stock machine.

The phase-6 PATH audit is read-only and mirrors `maintain::path_dupes` — it prints
commands that resolve from more than one PATH directory (the classic case: a Store
execution-alias stub or an old chocolatey shim winning over the real install) and never
reorders or deletes anything. Its allowlist starts empty on purpose; add entries with
their reason attached as you verify each shadow is deliberate.

## Shared with the ZSH side

| Settings | Edit in the repo |
|---|---|
| Atuin picker, key bindings and filters | `config/atuin/config.toml` |
| ripgrep options and exclusions, also used by the fzf file picker | `config/ripgrep/.ripgreprc` |
| bat theme, fzf commands and preview, zoxide picker, eza flags, fd shortcuts and package runners | `config/shared/tools.toml` |
| Git, package manager and Docker shortcuts | `config/shared/aliases.toml` |
| Native Git aliases, display defaults and ignores | `config/git/aliases.gitconfig` and `config/git/ignore` |
| Editing, word movement, history and completion bindings | `config/shared/keys.toml` |
| Prompt palette and folder, status and Node icons | `powershell/default.omp.json` |
| CLI package IDs for Zinit, WinGet and Scoop | `config/shared/cli.csv` |
| Shared files to deploy alongside the PowerShell profile | `config/shared/deploy.txt` |

`fdf` searches files and `fdd` searches directories. Both include hidden paths,
follow symlinks and use the shared exclusion list. Plain `fd` keeps its native behavior.
The `l`, `ll`, `lls`, `lt`, `ld`, `l.` and `llt` through `llllt` shortcuts use shared eza flags.
Zsh keeps its interactive `cd` helper and `z`. PowerShell uses zoxide for `cd`.

After editing, run `dotsync` in either shell. Open fresh tabs
or run `reload` in PowerShell and `reload_zsh` in Zsh. Windows keeps the deployed
files under `%LOCALAPPDATA%\dotfiles`. The same sync copies the mise config and
reference sheets. Machine-specific overrides belong in `config/zsh/local.zsh`
and the deployed `powershell/local.ps1`.

Python 3.11+ renders tool defaults, aliases, key bindings and Zsh prompt settings
during sync. Commit the generated files alongside the sources so a fresh install
can use them before Python is available. Neither shell runs the generator on startup.

Run `doctor` in each shell to check installed tools, Git aliases, generated files
and the Windows deployment. Git for Windows reads shared defaults through an XDG
include so personal settings in `~/.gitconfig` still win. On an existing Windows
install, run `& "$env:LOCALAPPDATA\dotfiles\powershell\git-settings.ps1"` once
after syncing to enable the include. The installer does this automatically.

```sh
# From the repo in WSL
python3 scripts/generate-tool-defaults.py          # regenerate without deploying
python3 scripts/generate-tool-defaults.py --check  # detect stale output
python3 tests/scripts/tool-parity.py              # compare both profiles with stub commands
```

On Windows, `profile.ps1` sets `MISE_CONFIG_FILE` and `tools.ps1` sets
`ATUIN_CONFIG_DIR` to point at those deployed copies. Both respect existing
overrides. Each launch generates a fresh `mise activate pwsh` script in the
current directory. For a recognized Windows hook, `tools.ps1` overlaps the first
`mise hook-env` process with editor setup. It waits for the live environment
before looking up project tools. Shims and unfamiliar activation scripts use
Mise's original sequence. Later directory changes always use the original
hook. Only the separate completion script is cached.

On Windows with the deployed config, the profile defaults
`ATUIN_DAEMON__ENABLED` to `false`. The auto-started Windows daemon can hold
the history hook's output pipe open after the CLI exits. With the daemon off,
PowerShell uses local fuzzy search so new commands are immediately searchable
without a separate daemon index. Explicit environment overrides take precedence.
The WSL daemon uses its normal configuration.

The rest of `.zshenv`'s XDG remapping (`NPM_CONFIG_*`, `GOPATH`, `PYTHONSTARTUP`, …) is
deliberately **not** mirrored — that is Unix hygiene, and forcing XDG paths on Windows
tools fights the platform.
