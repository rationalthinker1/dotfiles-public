#!/usr/bin/env bash
set -euo pipefail

# Validation script for install.sh testing
# Checks all critical installation outcomes

TEST_TYPE="${1:-linux-server}"
PASS=0
FAIL=0

# Color output for readability
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m' # No Color

log_test() {
    local test_name="$1"
    local status="$2"
    local details="${3:-}"

    if [[ "$status" == "PASS" ]]; then
        echo -e "${GREEN}✓ PASS${NC}: $test_name"
        ((++PASS))
    else
        echo -e "${RED}✗ FAIL${NC}: $test_name${details:+ - $details}"
        ((++FAIL))
    fi
}

# 1. Check Vim version >= 9
check_vim() {
    if command -v vim &>/dev/null; then
        local version=$(vim --version 2>/dev/null | awk 'NR==1 {print $5}')
        local major_version="${version%%.*}"
        if [[ -n "$major_version" && "$major_version" -ge 9 ]]; then
            log_test "Vim version >= 9" "PASS" "(v$version)"
        else
            log_test "Vim version >= 9" "FAIL" "version is $version"
        fi
    else
        log_test "Vim installed" "FAIL" "vim command not found"
    fi
}

# 2. Check Rust toolchain
check_rust() {
    if command -v rustc &>/dev/null && command -v cargo &>/dev/null; then
        local rust_version=$(rustc --version 2>/dev/null | awk '{print $2}')
        log_test "Rust toolchain installed" "PASS" "(v$rust_version)"
    else
        log_test "Rust toolchain installed" "FAIL" "rustc or cargo not found"
    fi
}

# 3. Check cargo packages (only broot now)
check_cargo_packages() {
    local packages=("broot")
    for pkg in "${packages[@]}"; do
        if command -v "$pkg" &>/dev/null; then
            log_test "Cargo package: $pkg" "PASS"
        else
            log_test "Cargo package: $pkg" "FAIL" "not found in PATH"
        fi
    done
}

# 4. Check critical Linux packages
check_system_packages() {
    local packages=("zsh" "git" "tmux" "htop" "curl")
    for pkg in "${packages[@]}"; do
        if command -v "$pkg" &>/dev/null; then
            log_test "System package: $pkg" "PASS"
        else
            log_test "System package: $pkg" "FAIL" "not found"
        fi
    done
}

# 5. Check symlinks
check_symlinks() {
    local expected_links=(
        "$HOME/.zshrc"
        "$HOME/.zshenv"
        "$HOME/.vimrc"
        "$HOME/.vim"
        "$HOME/.gitconfig"
        "$HOME/.config/zsh"
        "$HOME/.config/ranger"
        "$HOME/.config/sheldon"
        "$HOME/.config/ripgrep"
        "$HOME/.config/kitty"
        "$HOME/.config/broot"
        "$HOME/.config/alacritty"
        "$HOME/.config/tmux"
        "$HOME/.config/fzf/fzf.zsh"
        "$HOME/.Xresources"
        "$HOME/.ssh/rc"
        "$HOME/.config/zi/init.zsh"
    )

    for link in "${expected_links[@]}"; do
        local link_name=$(basename "$link")
        if [[ -L "$link" ]]; then
            local target=$(readlink -f "$link" 2>/dev/null || echo "")
            if [[ "$target" =~ dotfiles ]]; then
                log_test "Symlink: $link_name" "PASS"
            else
                log_test "Symlink: $link_name" "FAIL" "points to wrong location: $target"
            fi
        elif [[ -e "$link" ]]; then
            log_test "Symlink: $link_name" "FAIL" "exists but is not a symlink"
        else
            log_test "Symlink: $link_name" "FAIL" "does not exist"
        fi
    done

    local codex_link="${CODEX_HOME:-${HOME}/.config/codex}/AGENTS.md"
    local codex_source="${HOME}/.dotfiles/config/codex/AGENTS.md"
    if [[ -L "$codex_link" && "$codex_link" -ef "$codex_source" ]]; then
        log_test "Symlink: Codex AGENTS.md" "PASS"
    else
        log_test "Symlink: Codex AGENTS.md" "FAIL" "$codex_link must be a symlink to $codex_source"
    fi
}

# 6. Check log file exists and has success indicators
check_logs() {
    local log_file="$HOME/.dotfiles/install.log"

    if [[ -f "$log_file" ]]; then
        log_test "Install log exists" "PASS"

        # Check for error markers
        if grep -qi "\\[ERROR\\]" "$log_file"; then
            local error_count=$(grep -ci "\\[ERROR\\]" "$log_file")
            log_test "No errors in log" "FAIL" "$error_count ERROR entries found"
        else
            log_test "No errors in log" "PASS"
        fi

        # Check completion marker
        if grep -qi "Installation complete" "$log_file"; then
            log_test "Installation completed marker" "PASS"
        else
            log_test "Installation completed marker" "FAIL" "completion message not found in log"
        fi
    else
        log_test "Install log exists" "FAIL" "$log_file not found"
        # Skip dependent checks
        ((FAIL+=2))
        echo -e "${RED}✗ FAIL${NC}: No errors in log - log file missing"
        echo -e "${RED}✗ FAIL${NC}: Installation completed marker - log file missing"
    fi
}

# 7. Check Vim plugins installed
check_vim_plugins() {
    if [[ -d "$HOME/.vim/plugged" ]]; then
        local plugin_count=$(find "$HOME/.vim/plugged" -maxdepth 1 -type d 2>/dev/null | wc -l)
        # Subtract 1 for the plugged directory itself
        ((plugin_count--)) || true

        if [[ $plugin_count -gt 10 ]]; then
            log_test "Vim plugins installed" "PASS" "($plugin_count plugins found)"
        else
            log_test "Vim plugins installed" "FAIL" "only $plugin_count plugins found (expected >10)"
        fi
    else
        log_test "Vim plugins installed" "FAIL" "~/.vim/plugged directory not found"
    fi
}

# 8. Check backup directory created
check_backup() {
    if [[ -d "$HOME/.dotfiles/backup" ]]; then
        log_test "Backup directory exists" "PASS"
    else
        log_test "Backup directory exists" "FAIL" "~/.dotfiles/backup not found"
    fi
}

# 9. WSL-specific checks
check_wsl_specific() {
    if [[ "$TEST_TYPE" =~ wsl ]]; then
        if check_pwsh_sync; then
            log_test "WSL: repeatable profile sync" "PASS"
        else
            log_test "WSL: repeatable profile sync" "FAIL"
        fi
        # Docker has no Windows host. Exercise the real renderer with CRLF
        # output and a redirected AppData folder even in the simulated distro.
        local folders
        if folders="$(zsh -fc '
            function cmd.exe {
                printf "USERPROFILE=C:/Users/A B\r\nLOCALAPPDATA=D:/Local\r\n" | iconv -t UTF-16LE -f UTF-8
            }
            function wslpath { [[ $1 == -u ]] && print -r -- "$2" }
            source "$HOME/.dotfiles/wsl/render" windows-paths
        ')" && [[ "$folders" == $'C:/Users/A B\nD:/Local' ]]; then
            log_test "WSL: Windows folder discovery without wslu" "PASS"
        else
            log_test "WSL: Windows folder discovery without wslu" "FAIL"
        fi
        if [[ -n "${WSL_INTEROP:-}" ]]; then
            if folders="$("$HOME/.dotfiles/wsl/render" windows-paths)" &&
                [[ -d "${folders%%$'\n'*}" && -d "${folders#*$'\n'}" ]]; then
                log_test "WSL: Windows profile and local app data are mounted" "PASS"
            else
                log_test "WSL: Windows profile and local app data are mounted" "FAIL"
            fi
            # Queue input before startup to exercise the first line editor entry.
            if printf '%s\n' ' print -l -- $DotfilesStartupMs; exit' |
                DOTFILES_STARTUP_TIMING=1 TERM=xterm-256color timeout 15 script -qec 'zsh -i' /dev/null |
                grep -E '^FirstPrompt [0-9]+' >/dev/null; then
                log_test "WSL: first interactive prompt timed" "PASS"
            else
                log_test "WSL: first interactive prompt timed" "FAIL"
            fi
        fi

        if WT_SESSION=test WSL_DISTRO_NAME=test SSH_CONNECTION= zsh -fc '
            source "$HOME/.dotfiles/config/zsh/.zshenv"
            [[ $HOST_OS == wsl && $path[(I)/mnt/c/Windows/System32] -gt 0 ]] || exit 1
            hash wslpath=/bin/echo
            source "$ZDOTDIR/hooks.zsh"
            source "$ZDOTDIR/hooks.zsh"
            [[ ${(M)#precmd_functions:#_wt_report_cwd} == 1 ]] || exit 1
            _wt_report_cwd >/dev/null
            [[ $_wt_last_pwd == "$PWD" && -z $(_wt_report_cwd) ]]
        '; then
            log_test "WSL: interop and one cwd report per directory" "PASS"
        else
            log_test "WSL: interop and one cwd report per directory" "FAIL"
        fi
    fi
}

check_pwsh_sync() (
    local fixture
    fixture=$(mktemp -d) || return 1
    trap 'rm -rf -- "$fixture"' EXIT
    zsh -fc '
        source "$HOME/.dotfiles/config/zsh/functions/maintain.zsh"
        src="$1/source"
        dest="$1/windows copy"
        mkdir -p "$src/powershell" "$src/config/atuin" "$src/config/shared" "$dest/powershell"
        print -rl -- config/atuin config/shared > "$src/config/shared/deploy.txt"
        print profile > "$src/powershell/profile.ps1"
        print skip > "$src/powershell/local.ps1"
        print mine > "$dest/powershell/local.ps1"
        print one > "$src/config/atuin/config.toml"
        maintain::sync_pwsh "$src" "$dest" || exit 1
        ln "$dest/powershell/profile.ps1" "$1/original" || exit 1
        print two > "$src/config/atuin/config.toml"
        maintain::sync_pwsh "$src" "$dest" || exit 1
        [[ "$dest/powershell/profile.ps1" -ef "$1/original" &&
           -f "$dest/config/shared/deploy.txt" &&
           $(<"$dest/config/atuin/config.toml") == two &&
           $(<"$dest/powershell/local.ps1") == mine ]] || exit 1
        print tools > "$dest/powershell/tools.ps1"
        mkdir "$1/bin"
        print -rl -- "#!/bin/sh" "echo \"\$2\"" > "$1/bin/wslpath"
        print -rl -- "#!/bin/sh" "printf \"%s\\n\" \"\$@\"" > "$1/bin/pwsh.exe"
        chmod +x "$1/bin/"*
        (
            path=("$1/bin" /usr/bin /bin)
            actual=$(maintain::warm_pwsh "$dest") || exit 1
            expected=$(print -rl -- -NoLogo -NoProfile -NonInteractive -WorkingDirectory "~" -File \
                "$dest/powershell/profile.ps1" -WarmStartupCache)
            [[ $actual == "$expected" ]] || exit 1
            path=()
            [[ $(maintain::warm_pwsh "$dest") == *Skipping* ]]
        ) || exit 1
        mkdir "$dest/powershell/blocked.ps1"
        print update > "$src/powershell/blocked.ps1"
        ! maintain::sync_pwsh "$src" "$dest"
    ' - "$fixture"
)

# 10. Desktop-specific checks (fonts)
check_desktop_specific() {
    if [[ "$TEST_TYPE" =~ desktop ]]; then
        if [[ -f "$HOME/.dotfiles/fonts/.installed" ]]; then
            log_test "Desktop: fonts installed marker" "PASS"
        else
            log_test "Desktop: fonts installed marker" "FAIL" "fonts/.installed marker not found"
        fi
    fi
}

# Start from a partial, offline checkout. Never touch the user's plugins or cache.
check_zsh_startup() (
    local src="$HOME/.dotfiles/config/zsh" fixture config bin cache
    fixture=$(mktemp -d) || return 1
    trap 'rm -rf -- "$fixture"' EXIT
    config="$fixture/.config/zsh"
    bin="$fixture/.local/bin"
    cache="$fixture/cache dir"
    mkdir -p "$config/completions" "$bin" || return 1
    cp "$src/.zshenv" "$src/.zshrc" "$src/hooks.zsh" "$src/shared-keys.zsh" "$config/" || return 1
    cp "$src/completions/_ref" "$config/completions/" || return 1
    printf '%s\n' '#!/bin/sh' 'touch "$HOME/network"; exit 1' > "$bin/curl"
    printf '%s\n' '#!/bin/sh' 'echo run >> "$HOME/calls"' 'echo "export KITTY_TEST=ok"' > "$bin/kitty"
    printf '%s\n' '#!/bin/sh' 'echo "$HOME/integration $VERSION"' > "$bin/code"
    chmod +x "$bin"/* || return 1
    echo 'export CODE_TEST=one' > "$fixture/integration one"
    echo 'export CODE_TEST=two' > "$fixture/integration two"

    run_profile() {
        local output
        output=$(env -i HOME="$fixture" ZDOTDIR="$config" XDG_CACHE_HOME="$cache" \
            TERM=xterm-256color TERM_PROGRAM=vscode VERSION="$1" PATH=/usr/bin:/bin \
            zsh -ic 'print -r -- "$_comps[ref]:$KITTY_TEST:$CODE_TEST:$+functions[_context_aware_chpwd]"' 2>&1) || return 1
        [[ "$output" == "_ref:$2:$1:1" && ! -e "$fixture/network" ]] || { echo "$output" >&2; return 1; }
    }

    run_profile one ok || return 1
    local compiled="$cache/zsh/zcompdump.zwc"
    [[ -s $compiled ]] && ln "$compiled" "$fixture/original" || return 1
    run_profile one ok && [[ $compiled -ef "$fixture/original" ]] || return 1
    [[ $(<"$fixture/calls") == run && -s "$cache/zsh/zcompdump" ]] || return 1
    mv "$fixture/integration one" "$fixture/old" || return 1
    echo 'broken (' > "$cache/zsh/zcompdump"
    : > "$cache/zsh/kitty.init"
    run_profile two ok || return 1
    [[ -s $compiled && ! $compiled -ef "$fixture/original" ]] || return 1
    [[ $(<"$fixture/calls") == $'run\nrun' ]] || return 1
    echo 'exit 1' >> "$bin/kitty"
    run_profile two '' && run_profile two '' || return 1
    echo 'exit 0' > "$fixture/blocked"
    cache="$fixture/blocked"
    printf '%s\n' '#!/bin/sh' 'echo "export KITTY_TEST=live"' > "$bin/kitty"
    run_profile two live || return 1

    # Even a failed Zinit load must preserve interop and local path priorities.
    mkdir -p "$fixture/.local/share/zinit/zinit.git"
    printf '%s\n' 'HOST_OS=wsl' 'path=(/mnt/c/first "$path[@]" /mnt/c/second "/mnt/c/two words")' > "$config/local.zsh"
    printf '%s\n' '[[ $path[1] == /mnt/c/first && $path[-1] != /mnt/c/* ]] && filtered=yes' 'return 1' \
        > "$fixture/.local/share/zinit/zinit.git/zinit.zsh"
    env -i HOME="$fixture" ZDOTDIR="$config" TERM=xterm-256color PATH=/usr/bin:/bin zsh -ic \
        '[[ $filtered == yes && $path[1] == /mnt/c/first && $path[-2] == /mnt/c/second && $path[-1] == "/mnt/c/two words" ]]'
)

# Main validation execution
main() {
    echo "=========================================="
    echo "Validation Test Suite"
    echo "Test Type: $TEST_TYPE"
    echo "=========================================="
    echo ""

    check_vim
    check_rust
    check_cargo_packages
    check_system_packages
    check_symlinks
    check_logs
    check_vim_plugins
    check_backup
    check_wsl_specific
    check_desktop_specific
    if check_zsh_startup; then
        log_test "Zsh: offline startup, cache reuse and recovery" "PASS"
    else
        log_test "Zsh: offline startup, cache reuse and recovery" "FAIL"
    fi

    echo ""
    echo "=========================================="
    echo "Test Results: $PASS passed, $FAIL failed"
    echo "=========================================="

    # Exit with failure count (0 = success)
    exit $FAIL
}

main "$@"
