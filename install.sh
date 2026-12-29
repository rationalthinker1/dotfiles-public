#!/usr/bin/env bash

set -euo pipefail

verify_tool() {
    local tool="${1}"
    local version_cmd="${2}"
    if mise which "${tool}" &>/dev/null; then
        local version=$(mise exec -- ${version_cmd} 2>&1 | head -1)
        echo "✓ ${tool}: ${version}"
        return 0
    else
        echo "⚠ ${tool}: not found (may need manual verification)"
    fi
}

# Create a directory, treating "it is already there" as success.
#
# `mkdir -p` is required by POSIX to be a silent no-op on an existing directory, but the
# rust-coreutils (uutils 0.8.0) that Ubuntu 26.04 ships as its DEFAULT userland exits 1
# with "mkdir: Already exists" instead. Under `set -euo pipefail` that aborts the whole
# install on a rerun — every path here exists by the second run. Since this script is
# re-run for months across machines whose coreutils provider we do not control, never call
# `mkdir -p` directly; go through this.
#
# The dangling-symlink branch is not about uutils: a ~/.config entry left pointing at the
# pre-config/ layout fails `mkdir -p` on GNU too, and link_dotfile would die here before
# reaching the `ln -nfs` that would have repointed it. Only symlinks resolving to nothing
# are removed — a link to a real file is left alone so mkdir fails loudly instead.
ensure_dir() {
    local dir
    for dir in "$@"; do
        [[ -d "${dir}" ]] && continue
        if [[ -L "${dir}" && ! -e "${dir}" ]]; then
            rm -f "${dir}"
        fi
        mkdir -p "${dir}" || { [[ -d "${dir}" ]] || return 1; }
    done
}

# ensure_dir's contract for system paths that need root. Deliberately does NOT clear
# dangling symlinks — nothing outside $HOME should be silently unlinked by this script.
ensure_dir_root() {
    local dir
    for dir in "$@"; do
        [[ -d "${dir}" ]] && continue
        sudo mkdir -p "${dir}" || { [[ -d "${dir}" ]] || return 1; }
    done
}

# Compute relative path from target_dir to source (cross-platform)
relative_path() {
    local source="${1}"
    local target_dir="${2}"
    # GNU coreutils realpath supports --relative-to; macOS does not
    if realpath --relative-to="${target_dir}" "${source}" 2>/dev/null; then
        return
    fi
    python3 -c "import os; print(os.path.relpath('${source}', '${target_dir}'))"
}

# True when a path physically resolves inside this dotfiles repo. Resolves both sides so it
# still holds when ${DOTFILES_ROOT} (or an ancestor of the path) is itself a symlink.
inside_dotfiles() {
    local resolved root
    resolved="$(readlink -f "${1}" 2>/dev/null || true)"
    root="$(readlink -f "${DOTFILES_ROOT}" 2>/dev/null || echo "${DOTFILES_ROOT}")"
    [[ -n "${resolved}" ]] && [[ "${resolved}" == "${root}" || "${resolved}" == "${root}"/* ]]
}

# Link one tracked dotfile into place, backing up whatever was there before.
# Idempotent: a target already pointing at the right relative source is left untouched.
# Extracted from the bulk symlink loop so individual links (notably config/mise/config.toml)
# can be established early, before the steps that consume them.
link_dotfile() {
    local source_path="${1}"
    local target="${2}"
    local dotfile_source="${DOTFILES_ROOT}/${source_path}"

    # Skip if source doesn't exist in dotfiles (e.g. password-store not yet committed).
    # A *dangling* source is different: the tracked file itself is broken (an older install
    # could leave a self-referential symlink there — see the self-aliasing guard below), and
    # silently skipping would hide it.
    if [[ ! -e "${dotfile_source}" ]]; then
        [[ -L "${dotfile_source}" ]] &&
            echo "  ⚠ ${dotfile_source} is a broken symlink — restore it with: git -C ${DOTFILES_ROOT} checkout -- ${source_path}" >&2
        return 0
    fi

    local target_dir
    target_dir="$(dirname "${target}")"

    # Self-aliasing guard. A parent of the target may itself be a symlink into this repo —
    # e.g. a legacy whole-directory link ~/.config/mise -> ~/.dotfiles/mise, from before mise
    # was tracked at file level. The target then IS the tracked file: the backup branch below
    # would "back up" and rm -rf the repo's own copy, and the relative path would collapse to
    # the file's own basename, leaving ~/.dotfiles/mise/config.toml -> config.toml (a symlink
    # to itself). Retire the stale directory link first so the file link lands in a real dir.
    if [[ -L "${target_dir}" ]] && inside_dotfiles "${target_dir}"; then
        echo "  Replacing legacy directory symlink: ${target_dir} -> $(readlink "${target_dir}")"
        rm -f "${target_dir}"
    fi

    # Ensure parent directory exists (needed before computing relative path).
    #
    # ensure_dir rather than `mkdir -p`: master added it so a rerun survives the
    # rust-coreutils userland Ubuntu 26.04 ships, which exits 1 on an existing directory.
    # It also clears a parent symlink that resolves to NOTHING — the complement of the
    # guard directly above, which clears one that still resolves, into this repo. Both have
    # to go before the directory is created, and in this order: the repo-link is live, so
    # ensure_dir's dangling test would pass over it and the aliased path would "succeed".
    ensure_dir "${target_dir}" "${BACKUP_DIR}"

    # Same aliasing, further up the tree: the target is a real file that lives inside the repo.
    # Never back it up or delete it — that destroys tracked config. Report and skip instead.
    if [[ -e "${target}" && ! -L "${target}" ]] && inside_dotfiles "${target}"; then
        echo "  ⚠ Skipping ${target}: it resolves inside ${DOTFILES_ROOT} (aliased parent directory)" >&2
        return 0
    fi

    # Compute relative symlink path so it works across different $HOME environments (host vs container)
    local relative_source
    relative_source="$(relative_path "${dotfile_source}" "${target_dir}")"

    # Refuse to link if the computed path doesn't resolve back to the tracked file — a
    # self-referential or otherwise wrong link is worse than leaving the target alone.
    if [[ -z "${relative_source}" ]] ||
       [[ "$(readlink -f "${target_dir}/${relative_source}" 2>/dev/null || true)" != "$(readlink -f "${dotfile_source}")" ]]; then
        echo "  ⚠ Skipping ${target}: computed link '${relative_source}' does not resolve to ${dotfile_source}" >&2
        return 0
    fi

    # Skip if target is already pointing to the correct relative source
    if [[ -L "${target}" ]]; then
        [[ "$(readlink "${target}")" == "${relative_source}" ]] && return 0
    fi

    # Backup if target exists and is not a symlink to THIS dotfiles repo
    if [[ -e "${target}" ]]; then
        # Only skip if symlink points to our dotfiles directory
        if [[ ! -L "${target}" ]] || ! inside_dotfiles "${target}"; then
            if [[ -f "${target}" || -d "${target}" ]]; then
                echo "  Backing up existing: ${target}"
                # Only drop the original once a copy actually landed in the backup dir —
                # rsync may not be installed yet on a bare machine, and a silently failed
                # backup followed by rm -rf loses the file outright.
                if rsync -a "${target}" "${BACKUP_DIR}/" 2>/dev/null ||
                   cp -a "${target}" "${BACKUP_DIR}/" 2>/dev/null; then
                    rm -rf "${target}"
                else
                    echo "  ⚠ Skipping ${target}: could not back it up to ${BACKUP_DIR}" >&2
                    return 0
                fi
            fi
        fi
    fi

    # Create relative symlink so it resolves correctly on both host and container
    ln -nfs "${relative_source}" "${target}"
}

# Relocate leftovers from the pre-config/ repo layout.
#
# The directories that get symlinked into ~/.config moved from the repo root into config/.
# `git pull` relocates the TRACKED half of that automatically, but anything untracked or
# gitignored — zsh/local.zsh, zsh/cache/, the *.zwc bytecode, .aws/credentials, password
# entries not yet committed — is invisible to git and stays stranded at the old path. A
# machine that has not been updated in months recovers in a single ./install.sh because of
# this function; keep it permanently, it costs one [[ -d ]] test per directory per run.
#
# The dangling ~/.config/* symlinks need no handling here: link_dotfile's `[[ -e target ]]`
# test follows the link, so it is false for a dangling one — the backup branch is skipped
# and ln -nfs simply repoints it at the new source.
migrate_to_config() {
    local dir old new

    if ! command -v rsync &>/dev/null; then
        echo "⚠ rsync not available yet — skipping config/ migration (re-run install.sh after the package phase)"
        return 0
    fi

    for dir in "${MIGRATED_CONFIG_DIRS[@]}"; do
        old="${DOTFILES_ROOT}/${dir}"
        new="${DOTFILES_ROOT}/config/${dir}"

        # Nothing to do on a fresh clone or an already-migrated machine
        [[ -d "${old}" && ! -L "${old}" ]] || continue

        ensure_dir "${new}"
        # --ignore-existing never clobbers a tracked file with a stale copy from the old
        # tree; --remove-source-files unlinks ONLY what actually transferred, so anything
        # skipped survives at the old path and gets reported below instead of vanishing.
        rsync -a --ignore-existing --remove-source-files "${old}/" "${new}/"
        find "${old}" -depth -type d -empty -delete 2>/dev/null || true

        if [[ -d "${old}" ]]; then
            echo "⚠ ${old} still holds files that also exist under config/ — reconcile by hand:"
            find "${old}" -type f | sed 's|^|    |'
        else
            echo "✓ Migrated leftovers: ${dir}/ → config/${dir}/"
        fi
    done
}

# Relocate leftovers from the pre-wsl/ repo layout.
#
# windows-terminal/, wsl.conf and .wslconfig moved from the repo root into wsl/, and the
# two config files became TEMPLATES — wsl/wsl.conf.in and wsl/.wslconfig.in, whose
# host-specific values wsl/render fills in per machine. `git pull` relocates the tracked
# half. What it cannot move is anything untracked at the old paths: a settings.json.bak,
# or a locally-edited wsl.conf that git declines to delete.
#
# The two config files are deliberately NOT merged forward. A root wsl.conf holds one
# machine's literal values — the very thing the templates exist to stop being tracked —
# so it is set aside and reported rather than copied over a template.
migrate_to_wsl_dir() {
    local old_wt="${DOTFILES_ROOT}/windows-terminal"
    local new_wt="${DOTFILES_ROOT}/wsl/windows-terminal"
    local base f

    # A checkout that predates the move has no wsl/ yet; git pull creates it.
    [[ -d "${DOTFILES_ROOT}/wsl" ]] || return 0

    if [[ -d "${old_wt}" && ! -L "${old_wt}" ]]; then
        if command -v rsync &>/dev/null; then
            ensure_dir "${new_wt}"
            rsync -a --ignore-existing --remove-source-files "${old_wt}/" "${new_wt}/"
            find "${old_wt}" -depth -type d -empty -delete 2>/dev/null || true
            if [[ -d "${old_wt}" ]]; then
                echo "⚠ ${old_wt} still holds files that also exist under wsl/ — reconcile by hand:"
                find "${old_wt}" -type f | sed 's|^|    |'
            else
                echo "✓ Migrated leftovers: windows-terminal/ → wsl/windows-terminal/"
            fi
        else
            echo "⚠ rsync not available yet — skipping wsl/ migration (re-run install.sh later)"
        fi
    fi

    for base in wsl.conf .wslconfig; do
        f="${DOTFILES_ROOT}/${base}"
        [[ -f "${f}" && ! -L "${f}" ]] || continue
        mv "${f}" "${DOTFILES_ROOT}/wsl/${base}.pre-template"
        echo "⚠ ${base} is now generated from wsl/${base}.in by wsl/render."
        echo "  Your old copy is at wsl/${base}.pre-template — fold any real change into"
        echo "  the template, then delete it. Host-specific values need no folding: the"
        echo "  username and the memory/swap caps are filled in per machine."
    done
}

#=======================================================================================
# Argument parsing
#=======================================================================================
SKIP_FONTS=false     # set by --skip-fonts to bypass font installation

while [[ $# -gt 0 ]]; do
    case "${1:-}" in
        -h|--help)
            cat <<'EOF'
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Dotfiles Installation Script
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

DESCRIPTION:
  Installs and configures a development environment with:
  • Essential system packages (git, tmux, zsh, etc.)
  • Development tools via mise (Node.js, Python, Rust, Vim, etc.)
  • Claude Code (AI-powered coding assistant)
  • Dotfile symlinks (shell, vim, git, tmux configs)
  • Powerline fonts
  • ZSH configuration (zinit plugins, Powerlevel10k prompt)

USAGE:
  ./install.sh [OPTIONS]

OPTIONS:
  --skip-fonts  Skip Powerline/Nerd font installation
  -h, --help    Show this help message

EXAMPLES:
  # Standard installation
  ./install.sh

  # Test in Docker (Ubuntu 24.04)
  docker run -it --rm -v "$(pwd)":/root/.dotfiles ubuntu:24.04 bash
  cd /root/.dotfiles && ./install.sh

NOTES:
  • Script uses sudo for system operations (apt/pacman, chsh, fonts)
  • Development tools are installed via mise for easy version management
  • Run 'mise upgrade' to update all managed tools later
  • Existing configs are backed up to ~/.dotfiles/backup/

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
            exit 0
            ;;
        --zsh)
            # Accepted for backwards compatibility (zsh is the only shell now)
            shift
            ;;
        --skip-fonts)
            SKIP_FONTS=true
            shift
            ;;
        *)
            echo "Unknown option: ${1}" >&2
            echo "Run './install.sh --help' for usage." >&2
            exit 1
            ;;
    esac
done
readonly SKIP_FONTS

#=======================================================================================
# Configuration
#=======================================================================================
readonly VIM_MIN_VERSION="9"
readonly DOTFILES_ROOT="${HOME}/.dotfiles"
readonly BACKUP_DIR="${DOTFILES_ROOT}/backup"
readonly FONTS_DIR="${DOTFILES_ROOT}/fonts"
export XDG_CONFIG_HOME="${HOME}/.config"
export CLAUDE_CONFIG_DIR="${XDG_CONFIG_HOME}/claude"
export PASSWORD_STORE_DIR="${XDG_CONFIG_HOME}/password-store"
export GNUPGHOME="${XDG_CONFIG_HOME}/gnupg"

# Package definitions
readonly -a DARWIN_PACKAGES=(
    git grep wget curl zsh fontconfig
    csvkit xclip htop p7zip rename unzip
    pdftk  # PDF manipulation tool
    glances ctags up pcre2-utils rsync
    coreutils gnu-sed  # GNU versions of macOS BSD tools
    autoconf automake libtool pkg-config  # Build dependencies
    openssl@3  # Library dependencies
    pass gnupg pinentry-mac  # Secret management
    # NOTE: Python, Node.js, Go, Rust, Vim, Yarn, and uv are installed via mise
)

readonly -a LINUX_PACKAGES=(
    build-essential git tmux htop curl wget zsh fonts-powerline
    xclip p7zip-full zip unzip
    pdftk-java  # PDF manipulation tool
    unrar wipe cmake exuberant-ctags rsync   # unrar: see LINUX_PACKAGE_ALTS
    libncurses-dev util-linux-extra pcre2-utils
    autoconf automake libtool pkg-config  # Build dependencies
    libssl-dev libcurl4-openssl-dev zlib1g-dev libffi-dev libreadline-dev  # Development libraries
    libbz2-dev libsqlite3-dev tk-dev liblzma-dev  # Python build dependencies (required for mise)
    python3-dev libpython3-dev  # Python dev headers (required for building vim with Python3 support)
    man-db less openssh-client software-properties-common  # Essential utilities
    strace gdb lsb-release shellcheck tree lsof ncdu  # Debugging & development tools
    dnsutils  # dig/nslookup/nsupdate (transitional → bind9-dnsutils on Debian 11+/Ubuntu 20.10+)
    earlyoom  # Kills the biggest consumer before RAM+swap exhaustion takes the box down
    pass gnupg2 pinentry-curses  # Secret management
		libx11-dev libxt-dev libxpm-dev libgtk-3-dev
    # NOTE: Python, Node.js, Go, Rust, Vim, Yarn, and uv are installed via mise
)

# Fallbacks for packages that aren't universally available. Ubuntu carries `unrar` in
# multiverse, but Debian ships it only in non-free — a main-only bookworm box has no
# candidate at all. `unrar-free` is in Debian main and handles classic RAR (not RAR5).
readonly -A LINUX_PACKAGE_ALTS=(
    [unrar]="unrar-free"
)

readonly -a ARCH_PACKAGES=(
    # Arch Linux equivalents of LINUX_PACKAGES (Manjaro/EndeavourOS share pacman).
    # base-devel already bundles autoconf/automake/libtool/pkgconf/make/gcc, but they
    # are listed explicitly for parity; --needed makes the duplicates harmless.
    base-devel git tmux htop curl wget zsh powerline-fonts
    xclip p7zip zip unzip
    unrar cmake ctags rsync
    ncurses util-linux pcre2
    autoconf automake libtool pkgconf
    openssl zlib libffi readline  # Library dependencies (Arch ships headers with the lib)
    bzip2 sqlite tk xz            # Python build dependencies (required for mise)
    python                        # Python + headers (required for building vim with Python3)
    man-db less openssh           # Essential utilities
    strace gdb lsb-release shellcheck tree lsof ncdu  # Debugging & development tools
    bind                          # dig/nslookup (Arch's dnsutils equivalent)
    pass gnupg pinentry           # Secret management (gnupg provides gpg2, pinentry provides -curses)
    libx11 libxt libxpm gtk3
    # Not packaged in the official repos (AUR only): pdftk, wipe, software-properties-common
    # NOTE: Python, Node.js, Go, Rust, Vim, Yarn, and uv are installed via mise
)

# Symlink mappings
declare -A SHARED_LINKS=(
    [.vimrc]="${HOME}/.vimrc"
    [.vim]="${HOME}/.vim"
    [config/.aws]="${XDG_CONFIG_HOME:-${HOME}/.config}/.aws"
    [config/atuin]="${XDG_CONFIG_HOME:-${HOME}/.config}/atuin"
    [config/bash/xdg.sh]="${XDG_CONFIG_HOME}/bash/xdg.sh"
    [config/zsh]="${XDG_CONFIG_HOME:-${HOME}/.config}/zsh"
    [config/ranger]="${XDG_CONFIG_HOME:-${HOME}/.config}/ranger"
    [config/sheldon]="${XDG_CONFIG_HOME:-${HOME}/.config}/sheldon"
    [config/ripgrep]="${XDG_CONFIG_HOME:-${HOME}/.config}/ripgrep"
    [config/kitty]="${XDG_CONFIG_HOME:-${HOME}/.config}/kitty"
    # Neovim sits alongside vim (.vimrc/.vim above), sharing no runtime state.
    # See config/nvim/README.md.
    [config/nvim]="${XDG_CONFIG_HOME:-${HOME}/.config}/nvim"
    [config/broot]="${XDG_CONFIG_HOME:-${HOME}/.config}/broot"
    [config/alacritty]="${XDG_CONFIG_HOME:-${HOME}/.config}/alacritty"
    [config/wezterm]="${XDG_CONFIG_HOME:-${HOME}/.config}/wezterm"
    [config/tmux]="${XDG_CONFIG_HOME:-${HOME}/.config}/tmux"
    [config/mise/config.toml]="${XDG_CONFIG_HOME:-${HOME}/.config}/mise/config.toml"
    [config/gh/config.yml]="${XDG_CONFIG_HOME:-${HOME}/.config}/gh/config.yml"
    # config.yml ONLY, not the directory: portop also writes baseline.json beside it
    # (--save-baseline), and that is per-machine runtime state which must never land in
    # the repo. Same file-level treatment as mise and gh above, for the same reason.
    # portop rewrites this file itself whenever the in-app settings screen (",") changes
    # a theme or a keybinding, so edits made there show up as a diff in this repo —
    # that is the point of tracking it, not a bug.
    [config/portop/config.yml]="${XDG_CONFIG_HOME:-${HOME}/.config}/portop/config.yml"
    [config/git/ignore]="${XDG_CONFIG_HOME:-${HOME}/.config}/git/ignore"
    [config/git/aliases.gitconfig]="${XDG_CONFIG_HOME:-${HOME}/.config}/git/aliases.gitconfig"
    [mimeapps.list]="${XDG_CONFIG_HOME:-${HOME}/.config}/mimeapps.list"
    [.Xresources]="${HOME}/.Xresources"
    [rc.sh]="${HOME}/.ssh/rc"
    [config/claude/commands]="${CLAUDE_CONFIG_DIR}/commands"
    [config/claude/agents]="${CLAUDE_CONFIG_DIR}/agents"
    [config/claude/skills]="${CLAUDE_CONFIG_DIR}/skills"
    [config/claude/CLAUDE.md]="${CLAUDE_CONFIG_DIR}/CLAUDE.md"
    [config/codex/AGENTS.md]="${CODEX_HOME:-${XDG_CONFIG_HOME}/codex}/AGENTS.md"
    [config/codex/skills/commit]="${CODEX_HOME:-${XDG_CONFIG_HOME}/codex}/skills/commit"
    [config/codex/skills/elar]="${CODEX_HOME:-${XDG_CONFIG_HOME}/codex}/skills/elar"
    [config/password-store]="${PASSWORD_STORE_DIR}"
    [scripts/memwatch]="${HOME}/.local/bin/memwatch"
)

# Directories that moved from the repo root into config/. Consumed by migrate_to_config to
# rescue untracked/gitignored leftovers on machines cloned before the move. This is exactly
# the set of link sources that land under ~/.config — keep it in sync with SHARED_LINKS and
# ZSH_LINKS above.
readonly -a MIGRATED_CONFIG_DIRS=(
    .aws alacritty atuin broot claude fzf gh git kitty mise
    nvim password-store portop ranger ripgrep sheldon tmux wezterm zi zsh
)

declare -A ZSH_LINKS=(
    [config/zsh/.zshrc]="${HOME}/.zshrc"
    [config/zsh/.zshenv]="${HOME}/.zshenv"
    [config/zsh/.zprofile]="${HOME}/.zprofile"
    [config/zsh/.zlogin]="${HOME}/.zlogin"
    [config/zsh/.zlogout]="${HOME}/.zlogout"
    [config/fzf/fzf.zsh]="${XDG_CONFIG_HOME:-${HOME}/.config}/fzf/fzf.zsh"
    [config/zi/init.zsh]="${XDG_CONFIG_HOME:-${HOME}/.config}/zi/init.zsh"
)


#=======================================================================================
# Environment Detection & Initialization
#=======================================================================================

# Rescue leftovers from the pre-config/ layout BEFORE anything reads a repo path, so every
# step below — starting with the detect_os.sh source right after — sees the final layout.
[[ -d "${DOTFILES_ROOT}" ]] && { migrate_to_config; migrate_to_wsl_dir; }

# Source centralized POSIX-compatible OS detection
# Shared with .zshrc for consistency
if [[ ! -f "${DOTFILES_ROOT}/config/zsh/functions/detect_os.sh" ]]; then
    echo "ERROR: detect_os.sh not found at ${DOTFILES_ROOT}/config/zsh/functions/detect_os.sh"
    echo "Your dotfiles repository may be incomplete or corrupted"
    exit 1
fi

source "${DOTFILES_ROOT}/config/zsh/functions/detect_os.sh"
export LOCAL_CONFIG="${HOME}/.config"
export XDG_CONFIG_HOME="${HOME}/.config"
export ZDOTDIR="${XDG_CONFIG_HOME}/zsh"
export ADOTDIR="${ZDOTDIR}/antigen"
export ZSH="${ZDOTDIR}"
export ZSH_CACHE_DIR="${XDG_CACHE_HOME:-${HOME}/.cache}/zsh"
export ENHANCD_DIR="${XDG_CONFIG_HOME}/enhancd"
export RUSTUP_HOME="${XDG_CONFIG_HOME}/.rustup"
export CARGO_HOME="${XDG_CONFIG_HOME}/.cargo"
export TERM=xterm-256color
export EDITOR=vim
export LESS="-XRF"

#=======================================================================================
# User Detection
#=======================================================================================

echo "Running as user: ${USER}"

#=======================================================================================
# Main Installation
#=======================================================================================

# Validate that dotfiles directory exists
if [[ ! -d "${DOTFILES_ROOT}" ]]; then
    echo "ERROR: ${DOTFILES_ROOT} does not exist"
    echo "Please clone your dotfiles repository first"
    exit 1
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Starting dotfiles installation"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "OS: ${HOST_OS} | Location: ${HOST_LOCATION}"
echo

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing essential packages"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if [[ "${HOST_OS}" == "darwin" ]]; then
    # Install Homebrew if needed
    if ! command -v brew &>/dev/null; then
        echo "Installing Homebrew..."
        /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

        # Detect Homebrew installation path
        if [[ -x "/opt/homebrew/bin/brew" ]]; then
            brew_prefix="/opt/homebrew"
        elif [[ -x "/usr/local/bin/brew" ]]; then
            brew_prefix="/usr/local"
        else
            echo "ERROR: Homebrew installation failed - brew binary not found"
            exit 1
        fi

        # Add Homebrew to shell profile if not already present
        if ! grep -q "brew shellenv" "${HOME}/.zprofile" 2>/dev/null; then
            {
                echo
                echo "eval \"\$(${brew_prefix}/bin/brew shellenv)\""
            } >>"${HOME}/.zprofile"
        fi
        eval "$("${brew_prefix}"/bin/brew shellenv)"
    fi

    # Install packages (brew automatically skips already-installed packages)
    echo "Installing Homebrew packages..."
    failed_packages=()
    for pkg in "${DARWIN_PACKAGES[@]}"; do
        brew install "${pkg}" || failed_packages+=("${pkg}")
    done
    if (( ${#failed_packages[@]} > 0 )); then
        echo "WARNING: The following packages failed to install: ${failed_packages[*]}"
    fi
elif command -v pacman &>/dev/null; then
    # Arch Linux (and pacman-based derivatives: Manjaro, EndeavourOS, ...)
    echo "Detected pacman — installing Arch Linux packages..."
    # Refresh the keyring first so signature checks don't fail on long-idle systems.
    sudo pacman -Sy --noconfirm --needed archlinux-keyring 2>/dev/null || true
    # One transaction: sync DB + full upgrade + install. Arch does not support partial
    # upgrades, so we never `-Sy` then `-S` separately. --needed makes it idempotent.
    if ! sudo pacman -Syu --noconfirm --needed "${ARCH_PACKAGES[@]}"; then
        echo "WARNING: Batch install failed (likely one bad/AUR-only package) — retrying individually..."
        failed_packages=()
        for pkg in "${ARCH_PACKAGES[@]}"; do
            sudo pacman -S --noconfirm --needed "${pkg}" || failed_packages+=("${pkg}")
        done
        if (( ${#failed_packages[@]} > 0 )); then
            echo "WARNING: The following packages failed to install: ${failed_packages[*]}"
            echo "         (some may live in the AUR — install them with a helper, e.g. yay/paru)"
        fi
    fi
elif command -v apt-get &>/dev/null; then
    # Debian / Ubuntu
    export DEBIAN_FRONTEND=noninteractive
    export TZ=America/New_York

    # --allow-releaseinfo-change: accept benign repo metadata changes (Label/Origin)
    # unattended — signatures are still verified. Without it, a PPA renaming itself
    # hard-fails the whole install (e.g. ondrej/php in 2026).
    sudo apt-get -y update --allow-releaseinfo-change || { echo "ERROR: apt-get update failed"; exit 1; }
    # Install packages (apt automatically skips already-installed packages)
    echo "Installing Linux packages..."
    failed_packages=()
    for pkg in "${LINUX_PACKAGES[@]}"; do
        sudo apt-get install -y "${pkg}" && continue
        # Retry with the distro-specific fallback before declaring the package failed
        alt="${LINUX_PACKAGE_ALTS[${pkg}]:-}"
        if [[ -n "${alt}" ]]; then
            echo "  '${pkg}' unavailable on this distro — falling back to '${alt}'"
            sudo apt-get install -y "${alt}" && continue
        fi
        failed_packages+=("${pkg}")
    done
    if (( ${#failed_packages[@]} > 0 )); then
        echo "WARNING: The following packages failed to install: ${failed_packages[*]}"
    fi
else
    echo "WARNING: No supported package manager found (pacman/apt-get) — skipping system package installation"
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Essential packages installed"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "NOTE: Development tools (Python, Node.js, Go, Rust, Vim, Yarn, uv) will be installed via mise"

#---------------------------------------------------------------------------------------
# Install Zinit
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing Zinit"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

zinit_home="${XDG_DATA_HOME:-${HOME}/.local/share}/zinit/zinit.git"

if [[ ! -f "${zinit_home}/zinit.zsh" ]]; then
    ensure_dir "$(dirname "${zinit_home}")"
    git clone https://github.com/zdharma-continuum/zinit.git "${zinit_home}"
else
    echo "✓ Zinit already installed"
fi

#---------------------------------------------------------------------------------------
# Install mise and development tools
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing mise and development tools"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Install mise
if ! command -v mise &>/dev/null; then
    echo "Installing mise to ${HOME}/.local/bin..."
    curl -fsSL https://mise.run | sh
else
    # A stale mise can't install current tool releases (e.g. python-build-standalone
    # layout changes), so keep the binary itself updated on reruns
    echo "✓ mise already installed — checking for updates..."
    mise self-update -y 2>/dev/null || echo "    (self-update unavailable — mise managed externally)"
fi

# Activate mise for the current script session
export PATH="${HOME}/.local/bin:${PATH}"

# The tracked mise config is the single source of truth for tool versions, so it has to be
# linked BEFORE anything installs. `mise use --global` would otherwise write a *real* file
# here on a fresh machine and the repo's pins (notably the concrete vim patch) would never
# apply — the bulk symlink pass runs much later and would only find, and back up, that
# generated file. Linking here also keeps install.sh from rewriting the tracked config.
link_dotfile "config/mise/config.toml" "${XDG_CONFIG_HOME}/mise/config.toml"

echo "Installing development tools via mise (versions pinned in config/mise/config.toml)..."

# `mise install` skips already-installed tools, so this is idempotent and replaces the
# hand-rolled per-tool version comparison. Stderr is deliberately NOT suppressed: vim
# compiles from source here and swallowing its output made a multi-minute build look
# like a hang, then hid the error when it failed.
#
# The vim build flags (ASDF_VIM_CONFIG/LDFLAGS) used to be exported here and mirrored by
# a mise() wrapper in config/zsh/aliases.zsh. They now live in the [env] block of
# config/mise/config.toml — symlinked to ~/.config/mise/config.toml just above — so mise applies
# them to EVERY invocation instead of only the two that remembered to. Any other route to
# the compiler (a script, a non-interactive shell, `command mise`) silently built a
# -python3 vim and broke UltiSnips. See that file for the full rationale; do NOT re-add
# them here. The build now links against the system python3, so python3-dev from the apt
# phase above is what it needs, not a mise python installed first.
mise_install_failed=false
echo "  → Python, Node, Yarn, Rust, uv, Vim (compiled with Python3 support)..."
mise install || mise_install_failed=true

if [[ "${mise_install_failed}" == "true" ]]; then
    echo ""
    echo "⚠ ERROR: one or more mise tools failed to install (see the output above)."
    echo "         Re-run manually to see the full error:  mise install"
    echo "         Installation continues, but tools depending on them will be skipped."
fi

# Verify installations
echo ""
echo "Verifying mise installations..."
verify_tool "node" "node --version"
verify_tool "yarn" "yarn --version"
verify_tool "python" "python --version"
if mise which python &>/dev/null; then
    mise exec -- python -I "${DOTFILES_ROOT}/scripts/generate-tool-defaults.py"
fi
verify_tool "rustc" "rustc --version"
verify_tool "cargo" "cargo --version"
verify_tool "uv" "uv --version"
verify_tool "vim" "vim --version | head -1"
verify_tool "nvim" "nvim --version | head -1"

# Verify the tree-sitter CLI. This is NOT optional tooling — nvim-treesitter's
# `main` branch shells out to it to compile every parser, and without it each one
# fails with `ENOENT ... 'tree-sitter'` while Neovim quietly falls back to regex
# syntax. Nothing errors at runtime: you get an editor that looks fine but has no
# treesitter highlighting, no text objects and no obvious cause. Worth an explicit
# check for exactly that reason.
echo ""
if ! mise which nvim &>/dev/null; then
    echo "⚠ WARNING: neovim is not installed — skipping tree-sitter check"
elif mise exec -- tree-sitter --version &>/dev/null; then
    echo "✓ tree-sitter CLI present (nvim-treesitter can build parsers)"
else
    echo "⚠ WARNING: tree-sitter CLI missing — nvim-treesitter will silently fall"
    echo "           back to regex syntax. Check the cargo:tree-sitter-cli pin in"
    echo "           config/mise/config.toml (it builds from source; needs rust + cc)."
fi

# mise zsh completions.
#
# mise ships no completion file, and `mise activate zsh` (config/zsh/.zshrc) does not
# install one — it only emits a teardown for completions something else registered. So
# the zsh side had mise's TOOLS but no `mise ins<TAB>`, while the PowerShell side had the
# exact mirror image: completions wired in powershell/tools.ps1 and, until recently, no
# activation at all, which is why `mise use npm` there installed npm and left it off PATH.
#
# Generated to a file rather than eval'd at shell start: .zshrc caches its compinit for
# 24h precisely to avoid per-start work, and an `eval "$(mise completion zsh)"` would add
# back a subprocess on every shell. Regenerated unconditionally on each install run, so a
# mise self-update above cannot leave a completion describing the previous version.
echo ""
if command -v mise &>/dev/null; then
    zsh_site_functions="${XDG_DATA_HOME:-${HOME}/.local/share}/zsh/site-functions"
    ensure_dir "${zsh_site_functions}"

    # Write via a temp file: a failed/partial generation must not replace a working _mise
    # with a truncated one that compinit would then load and error on.
    if mise completion zsh > "${zsh_site_functions}/_mise.tmp" 2>/dev/null &&
       [[ -s "${zsh_site_functions}/_mise.tmp" ]]; then
        mv -f "${zsh_site_functions}/_mise.tmp" "${zsh_site_functions}/_mise"

        # Drop the completion dump. .zshrc runs `compinit -C` for 24h after a successful
        # dump, and -C trusts the dump WITHOUT rescanning fpath — so a brand new _mise
        # would be invisible for up to a day. Removing it forces one full compinit on the
        # next shell, which then re-caches. The .zwc is maintain's, and is equally stale.
        zcompdump="${XDG_CACHE_HOME:-${HOME}/.cache}/zsh/zcompdump"
        rm -f "${zcompdump}" "${zcompdump}.zwc"

        echo "✓ mise zsh completions → ${zsh_site_functions}/_mise"
    else
        rm -f "${zsh_site_functions}/_mise.tmp"
        echo "⚠ WARNING: could not generate mise zsh completions (mise completion zsh failed)"
    fi
fi

# Verify vim has Python3 support. Gated on `mise which vim`: without it, `mise exec` would
# try to auto-install the very tool that just failed, re-running a doomed build.
echo ""
if ! mise which vim &>/dev/null; then
    echo "⚠ WARNING: vim is not installed — skipping Python3 support check"
elif mise exec -- vim --version 2>/dev/null | grep -q '+python3'; then
    echo "✓ Vim has Python3 support enabled"
else
    echo "⚠ WARNING: Vim may not have Python3 support"
fi

echo ""
echo "To update all tools to latest versions, run:"
echo "  mise upgrade"

#---------------------------------------------------------------------------------------
# Install pynvim (Neovim's Python provider)
#---------------------------------------------------------------------------------------
# Despite the name this is Neovim's python3 provider, not a vim package — the old
# comment here predated config/nvim/ existing. It is wanted on both sides:
# vim-visual-multi has a has('python3') fast path, and on the Neovim side this is
# what :checkhealth vim.provider looks for. Vim's own +python3 comes from the
# build flags in config/mise/config.toml, not from here.
echo "Installing pynvim (Neovim python3 provider)..."
mise exec -- uv pip install --user pynvim 2>/dev/null || echo "  (skipping - may already be installed)"
mise exec -- python -c 'import pynvim' 2>/dev/null && echo "✓ pynvim installed" || echo "  (pynvim installation may need verification)"

# Install Bun here so an offline shell never retries the download at startup.
# The installer edits shell profiles. Keep those writes away from the linked checkout.
bun_dir="${XDG_CONFIG_HOME}/bun"
if [[ "$HOST_OS" != termux && ! -x "$bun_dir/bin/bun" ]] && ! command -v bun &>/dev/null; then
    if bun_home=$(mktemp -d); then
        if ! curl -fsSL --max-time 30 https://bun.sh/install -o "$bun_home/install.sh" ||
            ! env -u ZDOTDIR HOME="$bun_home" BUN_INSTALL="$bun_dir" bash "$bun_home/install.sh"; then
            echo "⚠ Bun installation failed — rerun install.sh to retry"
        fi
        rm -rf -- "$bun_home"
    fi
fi

#---------------------------------------------------------------------------------------
# Install Claude Code
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing Claude Code"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if command -v claude &>/dev/null || [[ -x "${HOME}/.local/bin/claude" ]]; then
    claude_version=$(claude --version 2>/dev/null || "${HOME}/.local/bin/claude" --version 2>/dev/null || echo "version unknown")
    echo "✓ Claude Code already installed (${claude_version})"
else
    echo "Installing Claude Code via native installer..."
    if curl -fsSL https://claude.ai/install.sh | bash; then
        # Verify installation
        if command -v claude &>/dev/null || [[ -x "${HOME}/.local/bin/claude" ]]; then
            claude_version=$(claude --version 2>/dev/null || "${HOME}/.local/bin/claude" --version 2>/dev/null || echo "version unknown")
            echo "✓ Claude Code installed (${claude_version})"
        else
            echo "⚠ Claude Code installed but not in PATH — add ~/.local/bin to PATH"
        fi
    else
        echo "⚠ Claude Code installation failed (network issue or unsupported platform)"
    fi
fi

# Configure zsh as the default shell (skip in containers - shell is pre-configured)
if [[ "${IS_DEVCONTAINER}" != "true" ]]; then
    target_shell_path="$(command -v zsh || true)"
    if [[ -n "${target_shell_path}" ]]; then
        if ! grep -qxF "${target_shell_path}" /etc/shells 2>/dev/null; then
            echo "${target_shell_path}" | sudo tee -a /etc/shells >/dev/null
        fi
        sudo chsh -s "${target_shell_path}" "${USER}" 2>/dev/null || true
        echo "✓ Default shell set to zsh"
    else
        echo "⚠ zsh not found on PATH - skipping default-shell change"
    fi
else
    echo "✓ Skipping shell change (container environment)"
fi

# Set clock (Linux only, skip in containers - no hardware clock access)
if [[ "${HOST_OS}" != "darwin" && "${IS_DEVCONTAINER}" != "true" ]]; then
    sudo hwclock --hctosys 2>/dev/null || true
fi

#---------------------------------------------------------------------------------------
# Install fonts (desktop Linux only)
#---------------------------------------------------------------------------------------
if [[ "${SKIP_FONTS}" != "true" && "${HOST_LOCATION}" == "desktop" && "${HOST_OS}" == "linux" ]]; then
    if [[ ! -f "${FONTS_DIR}/.installed" ]]; then
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "  Installing fonts"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        install_dir="${FONTS_DIR}/installations"
        ensure_dir "${install_dir}"

        # Extract all font archives
        for zipfile in "${FONTS_DIR}"/*.zip; do
            [[ -f "${zipfile}" ]] && unzip -qo "${zipfile}" -d "${install_dir}"
        done
        
        install_font_folder() {
            local directory="${1}"
            local font_directory="/usr/share/fonts"
            local last_folder
            local -a otf_files
            local -a ttf_files

            if [[ -z "${directory}" ]]; then
                echo "Error: No directory provided"
                return 1
            fi
            if [[ ! -d "${directory}" ]]; then
                echo "Error: Directory does not exist: ${directory}"
                return 1
            fi

            last_folder="$(basename "${directory}")"
            echo "Installing fonts from: ${directory}"

            ensure_dir_root "${font_directory}/opentype/${last_folder}" "${font_directory}/truetype/${last_folder}"

            shopt -s nullglob
            otf_files=("${directory}"/*.otf)
            ttf_files=("${directory}"/*.ttf)
            shopt -u nullglob

            if (( ${#otf_files[@]} > 0 )); then
                sudo cp -t "${font_directory}/opentype/${last_folder}/" -- "${otf_files[@]}" 2>/dev/null || true
            fi
            if (( ${#ttf_files[@]} > 0 )); then
                sudo cp -t "${font_directory}/truetype/${last_folder}/" -- "${ttf_files[@]}" 2>/dev/null || true
            fi

            echo "✓ Installed: ${last_folder}"
        }

        install_font_subdirectories() {
            local directory="${1}"
            local subdirectory

            if [[ -z "${directory}" ]]; then
                echo "Error: No directory provided"
                return 1
            fi
            if [[ ! -d "${directory}" ]]; then
                echo "Error: Directory does not exist: ${directory}"
                return 1
            fi

            for subdirectory in "${directory}"/*; do
                [[ -d "${subdirectory}" ]] || continue
                install_font_folder "${subdirectory}"
            done
        }

        install_font_subdirectories "${install_dir}"

        # ONE forced rebuild for every folder installed above, not one per folder — with 163
        # font archives that was 163 full-system rebuilds, each slower than the last.
        #
        # The old form was `fc-cache -f -v | grep -q "${last_folder}"`, which also killed the
        # install outright: grep -q exits at its first match, SIGPIPEs fc-cache (141), pipefail
        # propagates that as the pipeline status, and since the pipeline was the last command in
        # install_font_folder the function returned 141 — aborting the script via set -e at the
        # unguarded call site in install_font_subdirectories. It only surfaced on machines with
        # enough fonts for fc-cache's output to outlive grep, which is why it ran fine elsewhere.
        if command -v fc-cache &>/dev/null; then
            echo "Updating font cache (once, for all installed fonts)..."
            sudo fc-cache -f || echo "⚠ font cache update failed — run 'sudo fc-cache -f' by hand"
        fi

        rm -rf "${install_dir}"
        touch "${FONTS_DIR}/.installed"
        echo "✓ Fonts installed"
    else
        echo "✓ Fonts already installed"
    fi
fi

#---------------------------------------------------------------------------------------
# Migrate legacy dotfile locations to XDG paths
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Migrating legacy paths to XDG locations"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# config/zsh/.zshenv redirects these tools to XDG paths. Without moving the existing
# files, a machine pulling that change silently loses git identity, npm auth
# tokens, docker logins, GPG keyrings, etc. — the env var points at an empty
# location while the real data sits abandoned at the old path.
migrate_to_xdg() {
    local old="${1}" new="${2}"
    # Symlinked old paths belong to a previous symlink scheme — leave them alone
    [[ -L "${old}" || ! -e "${old}" ]] && return 0
    if [[ -e "${new}" || -L "${new}" ]]; then
        echo "⚠ Skipped ${old} — ${new} already exists, reconcile manually"
        return 0
    fi
    ensure_dir "$(dirname "${new}")"
    mv "${old}" "${new}"
    echo "✓ Migrated ${old} → ${new}"
}

migrate_to_xdg "${HOME}/.gitconfig"      "${XDG_CONFIG_HOME}/git/config"
migrate_to_xdg "${HOME}/.npmrc"          "${XDG_CONFIG_HOME}/npm/npmrc"
migrate_to_xdg "${HOME}/.npm"            "${XDG_CACHE_HOME:-${HOME}/.cache}/npm"
migrate_to_xdg "${HOME}/.docker"         "${XDG_CONFIG_HOME}/docker"
migrate_to_xdg "${HOME}/.wgetrc"         "${XDG_CONFIG_HOME}/wget/wgetrc"
migrate_to_xdg "${HOME}/.viminfo"        "${XDG_DATA_HOME:-${HOME}/.local/share}/vim/viminfo"
migrate_to_xdg "${HOME}/.vim/tmp/undo"   "${XDG_CACHE_HOME:-${HOME}/.cache}/vim/undo"
migrate_to_xdg "${HOME}/.vim/tmp/backup" "${XDG_CACHE_HOME:-${HOME}/.cache}/vim/backup"
migrate_to_xdg "${HOME}/.vim/tmp/swap"   "${XDG_CACHE_HOME:-${HOME}/.cache}/vim/swap"
migrate_to_xdg "${HOME}/.gnupg"          "${GNUPGHOME}"
migrate_to_xdg "${HOME}/.cargo"          "${XDG_CONFIG_HOME}/.cargo"
migrate_to_xdg "${HOME}/.rustup"         "${XDG_CONFIG_HOME}/.rustup"
migrate_to_xdg "${HOME}/go"              "${XDG_DATA_HOME:-${HOME}/.local/share}/go"
# Relocations added after an xdg-audit pass. Targets must match the exports in
# config/zsh/.zshenv exactly — a variable pointing somewhere the data was never moved to is
# worse than no variable at all, because the tool then silently starts from empty.
migrate_to_xdg "${HOME}/.copilot"            "${COPILOT_HOME:-${XDG_CONFIG_HOME}/copilot}"
migrate_to_xdg "${HOME}/.android"           "${ANDROID_USER_HOME:-${XDG_CONFIG_HOME}/android}"
migrate_to_xdg "${HOME}/.node_repl_history""${XDG_STATE_HOME:-${HOME}/.local/state}/node_repl_history"
migrate_to_xdg "${HOME}/.python_history"    "${XDG_STATE_HOME:-${HOME}/.local/state}/python_history"
xdg_state_home="${XDG_STATE_HOME:-${HOME}/.local/state}"
(
    umask 077
    migrate_to_xdg "${HOME}/.bash_history"        "${xdg_state_home}/bash/history"
    migrate_to_xdg "${ZDOTDIR}/.zsh_history"       "${xdg_state_home}/zsh/history"
    migrate_to_xdg "${DOTFILES_ROOT}/config/zsh/.zsh_history" "${xdg_state_home}/zsh/history"
    migrate_to_xdg "${HOME}/.wget-hsts"            "${xdg_state_home}/wget/hsts"
    ensure_dir "${xdg_state_home}/wget"
)
# Note the trailing /.dotnet: DOTNET_CLI_HOME is a HOME substitute and the CLI creates its
# own .dotnet folder inside it, so the data belongs one level deeper than the variable.
#
# Expect the "already exists, reconcile manually" skip here on any machine that runs
# VS Code Server: its bundled vsce-sign is a self-contained .NET binary, and the runtime's
# X509/CRL store resolves ~/.dotnet/corefx from $HOME, NOT from DOTNET_CLI_HOME. So it
# reappears after every migration, with no dotnet SDK installed anywhere. Nothing to
# reconcile — xdg-audit classifies .dotnet as partial coverage for exactly this reason.
migrate_to_xdg "${HOME}/.dotnet"            "${XDG_DATA_HOME:-${HOME}/.local/share}/dotnet/.dotnet"
# Models only. ~/.ollama/config.json and ~/.ollama/history have no env override, so the
# directory legitimately survives this — do not "tidy up" by moving the whole thing.
migrate_to_xdg "${HOME}/.ollama/models"     "${XDG_DATA_HOME:-${HOME}/.local/share}/ollama/models"

# npm config may carry a registry auth token — keep it private
[[ -f "${XDG_CONFIG_HOME}/npm/npmrc" ]] && chmod 600 "${XDG_CONFIG_HOME}/npm/npmrc"
# Remove the old vim tmp dir once its contents have moved
rmdir "${HOME}/.vim/tmp" 2>/dev/null || true

#---------------------------------------------------------------------------------------
# Create dotfile symlinks
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing dotfile symlinks"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

ensure_dir "${BACKUP_DIR}"
ensure_dir "${XDG_CONFIG_HOME}/zi"

# GPG requires strict permissions on its directory
if [[ ! -d "${GNUPGHOME}" ]]; then
    ensure_dir "${GNUPGHOME}"
    chmod 700 "${GNUPGHOME}"
    echo "✓ Created GNUPGHOME at ${GNUPGHOME}"
fi

# Wget expects a literal path in wgetrc and aborts when WGETRC names a missing file.
wgetrc="${XDG_CONFIG_HOME}/wget/wgetrc"
ensure_dir "${XDG_CONFIG_HOME}/wget"
if [[ ! -f "${wgetrc}" ]] || ! grep -qiE '^[[:space:]]*hsts[-_]?file[[:space:]]*=' "${wgetrc}"; then
    printf '\nhsts_file = %s\n' "${xdg_state_home}/wget/hsts" >> "${wgetrc}"
    echo "✓ Configured Wget HSTS state in ${wgetrc}"
fi

# Compose the active link set: SHARED_LINKS plus ZSH_LINKS.
declare -A DOTFILE_LINKS=()
for source_path in "${!SHARED_LINKS[@]}"; do
    DOTFILE_LINKS["${source_path}"]="${SHARED_LINKS[${source_path}]}"
done
for source_path in "${!ZSH_LINKS[@]}"; do
    DOTFILE_LINKS["${source_path}"]="${ZSH_LINKS[${source_path}]}"
done

for source_path in "${!DOTFILE_LINKS[@]}"; do
    link_dotfile "${source_path}" "${DOTFILE_LINKS[${source_path}]}"
done

bash_xdg_source='if [[ $- == *i* && -r "${XDG_CONFIG_HOME:-${HOME}/.config}/bash/xdg.sh" ]]; then . "${XDG_CONFIG_HOME:-${HOME}/.config}/bash/xdg.sh"; fi'
if [[ ! -f "${HOME}/.bashrc" ]] || ! grep -qxF "${bash_xdg_source}" "${HOME}/.bashrc"; then
    printf '\n%s\n' "${bash_xdg_source}" >> "${HOME}/.bashrc"
    echo "✓ Enabled XDG paths in ~/.bashrc"
fi

echo "✓ Dotfile symlinks installed"

#---------------------------------------------------------------------------------------
# Git aliases: portable aliases (diffplus/diffminus) ship as a TRACKED include, while
# identity stays in the per-machine, untracked ${XDG_CONFIG_HOME}/git/config. This block
# is idempotent and also migrates older machines that defined these aliases inline.
#---------------------------------------------------------------------------------------
git_config_file="${XDG_CONFIG_HOME}/git/config"
if [[ -f "${DOTFILES_ROOT}/config/git/aliases.gitconfig" ]]; then
    # Wire the include once (git config --add creates the file if it doesn't exist yet)
    if ! git config --file "${git_config_file}" --get-all include.path 2>/dev/null | grep -qx "aliases.gitconfig"; then
        git config --file "${git_config_file}" --add include.path "aliases.gitconfig"
        echo "✓ Linked tracked git aliases via include.path"
    fi
    # Drop any inline copies so the tracked include is the single source of truth
    git config --file "${git_config_file}" --unset-all alias.diffplus  2>/dev/null || true
    git config --file "${git_config_file}" --unset-all alias.diffminus 2>/dev/null || true
fi

#---------------------------------------------------------------------------------------
# Install Vim plugins
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing Vim plugins"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Check that vim itself installed before asking it to install plugins — otherwise
# `mise exec` would retry the failed vim build instead of reporting the real problem
if ! mise which vim &>/dev/null; then
    echo "WARNING: vim is not installed, skipping plugin installation"
elif [[ -f "${HOME}/.vim/autoload/plug.vim" ]] || [[ -f "${HOME}/.local/share/vim/autoload/plug.vim" ]]; then
    if mise exec -- vim -E -c PlugInstall -c qall!; then
        echo "✓ Vim plugins installed"
    else
        echo "WARNING: Vim plugin installation failed"
    fi
else
    echo "WARNING: vim-plug not found, skipping plugin installation"
fi

#---------------------------------------------------------------------------------------
# Install Neovim plugins
#---------------------------------------------------------------------------------------
# Separate from the vim block above on purpose: Neovim keeps its own plugin
# checkout, so neither install can affect the other.
#
# Neovim uses vim.pack (its built-in manager, 0.12+), NOT vim-plug — so there is
# nothing to bootstrap. vim.pack.add() in lua/plugins/init.lua installs anything
# missing on the first run (at the branch tip; config/nvim/nvim-pack-lock.json is
# per machine and gitignored). Starting Neovim once is the whole install.
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing Neovim plugins"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if ! mise which nvim &>/dev/null; then
    echo "WARNING: neovim is not installed, skipping plugin installation"
elif mise exec -- nvim --headless -c 'qa!'; then
    echo "✓ Neovim plugins installed (vim.pack)"
    # The LANGUAGE SERVERS are not installed here, and cannot be:
    # mason-lspconfig deliberately skips ensure_installed when headless
    # (`if not platform.is_headless`), so the ~11 servers arrive on the first
    # INTERACTIVE nvim launch instead. That is correct behaviour, but it means
    # the first real session spends a minute installing — say so rather than
    # letting it look like a hang.
    echo "  note: language servers install on your first interactive \`nvim\`,"
    echo "        not here — mason skips that step in headless mode. Watch it"
    echo "        with :Mason. Same for nvim-treesitter's parsers."
else
    echo "WARNING: Neovim plugin installation failed"
fi

#---------------------------------------------------------------------------------------
# Configure WSL environment (skip in containers)
#---------------------------------------------------------------------------------------
if [[ "${HOST_OS}" == "wsl" && "${IS_DEVCONTAINER}" != "true" ]]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  Configuring WSL environment"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    
    windows_home=""
    windows_local=""
    if windows_paths="$("${DOTFILES_ROOT}/wsl/render" windows-paths)"; then
        windows_home="${windows_paths%%$'\n'*}"
        windows_local="${windows_paths#*$'\n'}"
        echo "Windows home: ${windows_home}"
    else
        echo "⚠ Cannot read Windows folders through WSL interop, skipping Windows settings"
    fi

    # Deploy the generated WSL configs.
    #
    # Both are rendered for THIS machine by wsl/render: the default username in wsl.conf
    # and the memory/swap caps in .wslconfig are properties of the host, not of the
    # configuration, and hardcoding them has bitten this repo twice — a `[user] default`
    # naming an account that does not exist here, and a 10GB cap written "for this 16GB
    # host" on a 32GB machine.
    #
    # Deliberately NOT "install only if absent", which is what the wsl.conf step used to
    # be. That is precisely how a stale /etc/wsl.conf — hand-trimmed months ago to work
    # around the bad [user] line — survived every install.sh run since. Render, compare,
    # update on a difference; identical is a silent no-op, so this stays idempotent.
    if [[ -x "${DOTFILES_ROOT}/wsl/render" ]]; then
        rendered="$(mktemp)"

        if "${DOTFILES_ROOT}/wsl/render" wsl.conf "${rendered}" 2>/dev/null; then
            if cmp -s "${rendered}" /etc/wsl.conf 2>/dev/null; then
                echo "✓ /etc/wsl.conf already current"
            else
                [[ -f /etc/wsl.conf ]] && sudo cp /etc/wsl.conf "/etc/wsl.conf.bak.$(date +%s)"
                sudo cp "${rendered}" /etc/wsl.conf
                echo "✓ Updated /etc/wsl.conf (run 'wsl --shutdown' to apply)"
            fi
        fi

        if [[ -d "${windows_home}" ]] \
            && "${DOTFILES_ROOT}/wsl/render" wslconfig "${rendered}" 2>/dev/null; then
            if cmp -s "${rendered}" "${windows_home}/.wslconfig" 2>/dev/null; then
                echo "✓ .wslconfig already current"
            else
                [[ -f "${windows_home}/.wslconfig" ]] \
                    && cp "${windows_home}/.wslconfig" "${windows_home}/.wslconfig.bak.$(date +%s)"
                cp "${rendered}" "${windows_home}/.wslconfig"
                echo "✓ Updated .wslconfig (run 'wsl --shutdown' to apply)"
            fi
        fi

        rm -f "${rendered}"
    fi

    # Setup memwatch — records memory pressure so a WSL power-off (RAM+swap
    # exhaustion => 9p stall => reboot(RB_POWER_OFF)) leaves evidence behind.
    # A system unit, not --user: user@${UID}.service is unreliable under WSL.
    # Idempotent: only reinstalls when the rendered unit differs from what's live.
    if [[ -f "${DOTFILES_ROOT}/scripts/memwatch.service" ]] && (( $(id -u) != 0 )); then
        memwatch_unit="/etc/systemd/system/memwatch.service"
        memwatch_staged="$(mktemp)"
        # A system unit can't expand %h, so bake in the invoking user's path.
        sed "s|^ExecStart=.*|ExecStart=${HOME}/.local/bin/memwatch|" \
            "${DOTFILES_ROOT}/scripts/memwatch.service" >"${memwatch_staged}"

        if sudo cmp -s "${memwatch_staged}" "${memwatch_unit}" 2>/dev/null; then
            echo "✓ memwatch.service already current"
        else
            sudo cp "${memwatch_staged}" "${memwatch_unit}"
            sudo systemctl daemon-reload
            sudo systemctl enable --now memwatch.service
            echo "✓ Installed memwatch.service (logs: /var/log/memwatch/)"
        fi
        rm -f "${memwatch_staged}"
        unset memwatch_unit memwatch_staged
    fi

    # Tune earlyoom (installed via LINUX_PACKAGES). Without it nothing ever gets
    # OOM-killed here, so exhaustion escalates to a full VM power-off.
    if [[ -f "${DOTFILES_ROOT}/scripts/earlyoom.default" ]] && command -v earlyoom &>/dev/null; then
        if sudo cmp -s "${DOTFILES_ROOT}/scripts/earlyoom.default" /etc/default/earlyoom 2>/dev/null; then
            echo "✓ earlyoom config already current"
        else
            sudo cp "${DOTFILES_ROOT}/scripts/earlyoom.default" /etc/default/earlyoom
            sudo systemctl restart earlyoom
            echo "✓ Configured earlyoom"
        fi
    fi

    # Setup Windows Terminal only when the app already has a settings directory.
    if [[ -n "${windows_local}" ]]; then
        settings_src="${DOTFILES_ROOT}/wsl/windows-terminal/settings.json"
        settings_dest="${windows_local}/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json"

        if [[ -f "${settings_src}" && -d "${settings_dest%/*}" ]]; then
            if [[ -f "${settings_dest}" && ! -f "${settings_dest}.bak" ]]; then
                cp "${settings_dest}" "${settings_dest}.bak"
            fi
            cp "${settings_src}" "${settings_dest}"
            echo "✓ Windows Terminal configured"
        fi
    fi

    # Alacritty on Windows reads only %APPDATA%\alacritty\alacritty.toml. Copied, not linked:
    # a link into \\wsl.localhost is unreadable until the distro it should start is running.
    # %APPDATA% is LOCALAPPDATA's Roaming sibling; skipped where it has been redirected.
    windows_roaming="${windows_local%/*}/Roaming"
    if [[ -n "${windows_local}" && -d "${windows_roaming}" ]]; then
        alacritty_src="${DOTFILES_ROOT}/config/alacritty/alacritty.windows.toml"
        alacritty_dest="${windows_roaming}/alacritty/alacritty.toml"
        if cmp -s "${alacritty_src}" "${alacritty_dest}"; then
            echo "✓ Windows Alacritty config already current"
        else
            mkdir -p "${alacritty_dest%/*}"
            [[ -f "${alacritty_dest}" ]] \
                && cp "${alacritty_dest}" "${alacritty_dest}.bak.$(date +%s)"
            cp "${alacritty_src}" "${alacritty_dest}"
            echo "✓ Windows Alacritty configured"
        fi
    fi

    # WezTerm, copied for the same reason. It looks in %USERPROFILE%\.config on Windows too.
    if [[ -d "${windows_home}" ]]; then
        wezterm_src="${DOTFILES_ROOT}/config/wezterm/wezterm.lua"
        wezterm_dest="${windows_home}/.config/wezterm/wezterm.lua"
        if cmp -s "${wezterm_src}" "${wezterm_dest}"; then
            echo "✓ Windows WezTerm config already current"
        else
            mkdir -p "${wezterm_dest%/*}"
            [[ -f "${wezterm_dest}" ]] \
                && cp "${wezterm_dest}" "${wezterm_dest}.bak.$(date +%s)"
            cp "${wezterm_src}" "${wezterm_dest}"
            echo "✓ Windows WezTerm configured"
        fi
    fi
fi

#---------------------------------------------------------------------------------------
# Install git hooks
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installing git hooks"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

git_hooks_src="${DOTFILES_ROOT}/git-hooks"
git_hooks_dest="${DOTFILES_ROOT}/.git/hooks"

if [[ -d "${git_hooks_dest}" ]]; then
    for hook in "${git_hooks_src}"/*; do
        hook_name="$(basename "${hook}")"
        dest="${git_hooks_dest}/${hook_name}"
        if [[ "${HOST_OS}" == "darwin" ]]; then
            resolved_hook="$(readlink "${dest}" 2>/dev/null || echo "")"
        else
            resolved_hook="$(readlink -f "${dest}" 2>/dev/null || echo "")"
        fi
        if [[ -L "${dest}" && "${resolved_hook}" == "${hook}" ]]; then
            echo "✓ git hook already linked: ${hook_name}"
        else
            rel_hook="$(relative_path "${hook}" "$(dirname "${dest}")")"
            ln -nfs "${rel_hook}" "${dest}"
            echo "✓ git hook installed: ${hook_name}"
        fi
    done
    # Repo-local clean filter named in .gitattributes: keeps graft's baked absolute home
    # (one machine's username) out of .claude/helpers/graft-*.cjs. Path is relative —
    # git runs filters from the top of the working tree, so a moved clone keeps working.
    if [[ "$(git -C "${DOTFILES_ROOT}" config --get filter.graft-baked.clean)" == "scripts/graft-baked-clean" ]]; then
        echo "✓ git filter already configured: graft-baked"
    else
        git -C "${DOTFILES_ROOT}" config filter.graft-baked.clean "scripts/graft-baked-clean"
        echo "✓ git filter configured: graft-baked"
    fi
else
    echo "⚠ .git/hooks directory not found — skipping git hooks"
fi

#---------------------------------------------------------------------------------------
# Done!
#---------------------------------------------------------------------------------------
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Installation complete!"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"