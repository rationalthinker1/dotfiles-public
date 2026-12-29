# TODO

## zinit-installed CLI tools are invisible outside an interactive shell

### The problem

Tools installed through zinit (`gh`, `rg`, `fd`, `bat`, `delta`, `fzf`, `zoxide`, `eza`, `atuin`,
`sd`, `dust`, `yazi`, `hyperfine`, `btm`, `graft`, …) are only on `PATH` inside an interactive zsh.
Anything that spawns a shell without going through `.zshrc` gets `command not found` for them:
Claude Code's Bash tool, `git` hooks, cron, `ssh host cmd`, IDE tasks, scripts.

Seen on 2026-12-02: Claude Code reported `gh: command not found` while `gh` was installed at
`~/.local/share/zinit/plugins/cli---cli/gh_2.103.3_linux_amd64/bin/gh`, and so could not open a PR.

### Why it happens

- `.zshenv` (runs for **every** zsh) builds `PATH` from a fixed list: cargo, `~/.local/bin`, bun,
  pnpm, mise shims, and so on. It has no zinit entry.
- zinit adds a tool's directory to `PATH` only when `.zshrc` runs `zi ice … as'program'|as'command'
  pick'…'`. That happens in interactive shells only, and most of the ices are turbo-deferred
  (`wait'2'`), so they land after the first prompt.
- `.zshrc` is never read by a non-interactive shell, so none of those `PATH` additions happen there.
- Versioned release directories (`gh_2.103.3_linux_amd64/bin`) change on every `zi update`, so
  hard-coding each directory in `.zshenv` would break on the next update.

### Evidence

`env -i HOME=$HOME zsh -c 'command -v <tool>'` simulates a clean non-interactive spawn:

```
gh rg fd bat delta fzf zoxide eza atuin sd dust yazi hyperfine btm graft   → all empty (not found)
jq                                                                         → ~/.local/share/mise/shims/jq
```

`jq` resolves only because mise provides it as well. Do **not** test with plain `which <tool>`
from an agent or IDE terminal: those inherit `PATH` from a parent interactive shell, which is why
`atuin`, `eza` and `~/.local/share/zinit/polaris/bin` looked present in Claude Code's shell and
`gh` did not.

### Direction (recommended)

One stable directory on `PATH` for all zinit binaries: `~/.local/share/zinit/polaris/bin`
(`$ZPFX/bin`). It already holds `graft`, `intelephense` and the `git-*` extras, because those
plugins install with `--prefix "${ZPFX}"` / `make PREFIX=$ZPFX`.

1. **`.zshenv`:** add `"${XDG_DATA_HOME}/zinit/polaris/bin"` to the `path=( … )` array, before
   `$path`. `ZPFX` is not set that early, so write the path out. The existing dead-entry filter
   `path=( ${^path}(N-/) )` already copes with machines that don't have zinit.
2. **`.zshrc`:** for each `from'gh-r'` binary ice, link the binary into `$ZPFX/bin` on install and
   on update, so the version in the directory name stops mattering, e.g.
   `atclone'ln -sf "$PWD"/*/bin/gh "$ZPFX/bin/gh"' atpull'%atclone'`.
   A small helper such as `zpfx_link <glob>` (defined in `.zshrc` like `gh_asset`, which the ices
   already call) would avoid repeating that on about 25 lines.
3. Re-run `zi update --all` once so the links exist on this machine.

### Alternatives considered

- **Install `zinit-annex-bin-gem-node` and use `sbin'…'`.** It does the same job (wrappers in
  `$ZPFX/bin`) with no helper, but the annex is not installed and has to be loaded before any ice
  that uses it. `.zshrc` already records an earlier `sbin` being silently dropped for that reason.
- **Generate a `PATH` file after `zi update`** and source it from `.zshenv`. Handles any layout, but
  adds a build step and a stale window between an update and the regeneration.
- **Glob `zinit/plugins/*/**/bin` in `.zshenv`.** Zero maintenance, but it runs a filesystem walk
  on every zsh start, scripts included. `.zshenv` has to stay cheap.

### Constraints to respect

- `.zshenv` runs for every shell: no forks, no globbing across plugin trees.
- This config also runs on headless Ubuntu/Debian servers, WSL 2, macOS and Termux. Some
  `.zshrc` ices are guarded `if'[[ ${HOST_OS} != termux ]]'`. Keep the same guards on any link.
- `typeset -gU path` already dedupes, so a directory that also appears in `.zshrc` is harmless.

### Done when

```bash
env -i HOME=$HOME zsh -c 'for t in gh rg fd bat delta fzf zoxide eza atuin sd dust yazi hyperfine btm graft; do command -v $t >/dev/null || echo MISSING $t; done'
```

prints nothing, and still prints nothing after a `zi update` that bumps `gh`.

### Then clean up

Delete (or shrink to one line) the "Finding my CLI tools (zinit)" section in
`config/claude/CLAUDE.md`. It is the stopgap that tells Claude to look in the zinit directories by
hand, and it stops being true once the tools are on `PATH`.
