#!/usr/bin/env bash
# ==============================================================================
# devbox/container/install.sh — wire the bind-mounted dotfiles into a dev container
#
# Runs INSIDE a container whose $HOME has the dotfiles repo mounted at ~/.dotfiles. It
# never migrates the repo — it only consumes it. Idempotent: run on every container
# create/start; already-correct links are left alone.
#
# Extracted from portal's .devcontainer/install.sh (which carries the history of every
# guard below) so that every devbox container links dotfiles the same way.
#
# Environment:
#   DEVBOX_MISE_TOOLS   tools to `mise install`, space separated   (default: "node npm")
#                       Named tools, NOT a bare `mise install`: the global mise config also
#                       pins vim/neovim/tree-sitter, which a headless container neither
#                       needs nor can compile.
#
# Bash, not zsh: this runs before the container's zsh config exists (it is what creates it).
# ==============================================================================
set -euo pipefail

readonly DOTFILES_ROOT="${HOME}/.dotfiles"
readonly BACKUP_DIR="${HOME}/.local/state/devbox/backup"
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_DATA_HOME="${XDG_DATA_HOME:-${HOME}/.local/share}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-${HOME}/.cache}"
export CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-${XDG_CONFIG_HOME}/claude}"
export PASSWORD_STORE_DIR="${XDG_CONFIG_HOME}/password-store"
export GNUPGHOME="${XDG_CONFIG_HOME}/gnupg"
export PATH="${HOME}/.local/bin:${PATH}"
mise_tools="${DEVBOX_MISE_TOOLS:-node npm}"

# Keep this a subset of ~/.dotfiles/install.sh SHARED_LINKS/ZSH_LINKS, minus host-only
# entries (fonts, memwatch, mimeapps.list): a headless container has no use for them.
declare -A DOTFILE_LINKS=(
    [config/zsh/.zshrc]="${HOME}/.zshrc"
    [config/zsh/.zshenv]="${HOME}/.zshenv"
    [config/zsh/.zprofile]="${HOME}/.zprofile"
    [config/zsh/.zlogin]="${HOME}/.zlogin"
    [config/zsh/.zlogout]="${HOME}/.zlogout"
    [.vimrc]="${HOME}/.vimrc"
    [.vim]="${HOME}/.vim"
    [config/zsh]="${XDG_CONFIG_HOME}/zsh"
    [config/atuin]="${XDG_CONFIG_HOME}/atuin"
    [config/ripgrep]="${XDG_CONFIG_HOME}/ripgrep"
    [config/tmux]="${XDG_CONFIG_HOME}/tmux"
    [config/fzf/fzf.zsh]="${XDG_CONFIG_HOME}/fzf/fzf.zsh"
    [config/zi/init.zsh]="${XDG_CONFIG_HOME}/zi/init.zsh"
    [config/mise/config.toml]="${XDG_CONFIG_HOME}/mise/config.toml"
    [config/gh/config.yml]="${XDG_CONFIG_HOME}/gh/config.yml"
    [config/git/ignore]="${XDG_CONFIG_HOME}/git/ignore"
    [config/git/aliases.gitconfig]="${XDG_CONFIG_HOME}/git/aliases.gitconfig"
    [config/claude/commands]="${CLAUDE_CONFIG_DIR}/commands"
    [config/claude/agents]="${CLAUDE_CONFIG_DIR}/agents"
    [config/claude/skills]="${CLAUDE_CONFIG_DIR}/skills"
    [config/claude/CLAUDE.md]="${CLAUDE_CONFIG_DIR}/CLAUDE.md"
    [config/password-store]="${PASSWORD_STORE_DIR}"
)

function section() {
    printf '\n━━ %s\n' "${1}"
}

# `mkdir -p` exits 1 on an existing directory under the uutils coreutils newer Ubuntu
# images ship, and fails on a dangling symlink under GNU — both abort a `set -e` rerun.
function ensure_dir() {
    local dir
    for dir in "$@"; do
        [[ -d "${dir}" ]] && continue
        if [[ -L "${dir}" && ! -e "${dir}" ]]; then
            rm -f "${dir}"
        fi
        mkdir -p "${dir}" || { [[ -d "${dir}" ]] || return 1; }
    done
}

# Relative links, so the same link resolves on the host and inside the container: both
# keep .dotfiles and .config as siblings under $HOME.
function link_dotfile() {
    local source_path="${1}" target="${2}"
    local dotfile_source="${DOTFILES_ROOT}/${source_path}"
    [[ -e "${dotfile_source}" ]] || return 0

    ensure_dir "$(dirname "${target}")" "${BACKUP_DIR}"
    local relative_source
    relative_source="$(realpath --relative-to="$(dirname "${target}")" "${dotfile_source}")"

    if [[ -L "${target}" && "$(readlink "${target}")" == "${relative_source}" ]]; then
        return 0
    fi
    if [[ -e "${target}" || -L "${target}" ]]; then
        local resolved_path
        resolved_path="$(readlink -f "${target}" 2>/dev/null || true)"
        if [[ ! -L "${target}" || "${resolved_path}" != "${DOTFILES_ROOT}"/* ]]; then
            echo "  backing up ${target}"
            rsync -a "${target}" "${BACKUP_DIR}/" 2>/dev/null || true
            rm -rf "${target}"
        fi
    fi
    ln -nfs "${relative_source}" "${target}"
}

section "Dotfile links"
if [[ ! -d "${DOTFILES_ROOT}/config" ]]; then
    echo "❌ ${DOTFILES_ROOT}/config is missing — is the dotfiles repo mounted at ~/.dotfiles?"
    exit 1
fi
ensure_dir "${XDG_CONFIG_HOME}/zi" "${XDG_CONFIG_HOME}/wget"
if [[ ! -d "${GNUPGHOME}" ]]; then
    ensure_dir "${GNUPGHOME}"
    chmod 700 "${GNUPGHOME}"
fi
# WGETRC (set in config/zsh/.zshenv) must point at an existing file or every wget aborts.
[[ -f "${XDG_CONFIG_HOME}/wget/wgetrc" ]] || touch "${XDG_CONFIG_HOME}/wget/wgetrc"
for source_path in "${!DOTFILE_LINKS[@]}"; do
    link_dotfile "${source_path}" "${DOTFILE_LINKS[${source_path}]}"
done
echo "✓ links in place"

# Windows bind mounts surface every file as 0777, and ssh refuses keys that loose. The host
# .ssh is therefore mounted read-only at ~/.ssh-host and COPIED here with real permissions.
section "SSH"
if [[ -d "${HOME}/.ssh-host" ]]; then
    ensure_dir "${HOME}/.ssh"
    chmod 700 "${HOME}/.ssh"
    rsync -rt --chmod=F600,D700 "${HOME}/.ssh-host/" "${HOME}/.ssh/"
    find "${HOME}/.ssh" -maxdepth 1 -name '*.pub' -exec chmod 644 {} +
    echo "✓ copied from ~/.ssh-host"
else
    echo "• no ~/.ssh-host mount — skipped"
fi

# config/zsh/.zshenv exports GIT_CONFIG_GLOBAL=${XDG_CONFIG_HOME}/git/config, so that file is
# the global config here. Identity is NOT tracked (this repo is published): the host writes
# it to identity.gitconfig, mounted read-only, and it is pulled in by include.path.
section "Git"
git_config_file="${XDG_CONFIG_HOME}/git/config"
ensure_dir "$(dirname "${git_config_file}")"
touch "${git_config_file}"
for include in aliases.gitconfig identity.gitconfig; do
    [[ -e "${XDG_CONFIG_HOME}/git/${include}" ]] || continue
    if ! git config --file "${git_config_file}" --get-all include.path 2>/dev/null | grep -qx "${include}"; then
        git config --file "${git_config_file}" --add include.path "${include}"
        echo "✓ include.path += ${include}"
    fi
done
# Repos on a Windows drive: line endings must stay as committed, and NTFS/ReFS cannot
# represent the exec bit, so every script would otherwise show as a mode change.
git config --file "${git_config_file}" core.autocrlf false
git config --file "${git_config_file}" core.fileMode false
echo "✓ ${git_config_file}"

# Absolute zinit links recorded on another host (/home/<user>/…) are rewritten relative.
section "zinit links"
zinit_dir="${XDG_DATA_HOME}/zinit"
if [[ -d "${zinit_dir}" ]]; then
    fixed=0
    while IFS= read -r link; do
        [[ -e "${link}" ]] && continue
        old_target="$(readlink "${link}")"
        [[ "${old_target}" == /* ]] || continue
        new_target="$(sed "s|^/home/[^/]*|${HOME}|;s|^/root|${HOME}|" <<< "${old_target}")"
        [[ "${new_target}" == "${old_target}" ]] && continue
        ln -nfs "$(realpath --no-symlinks --relative-to="$(dirname "${link}")" "${new_target}")" "${link}"
        (( fixed++ )) || true
    done < <(find "${zinit_dir}" -maxdepth 3 -type l | sort)
    echo "✓ fixed ${fixed} link(s)"
else
    echo "• ${zinit_dir} not found — skipped"
fi

# Retried: a fresh container races its own network (DNS EAGAIN, empty version lists).
section "Toolchain (mise: ${mise_tools})"
if command -v mise >/dev/null 2>&1; then
    mise_ok=false
    for attempt in 1 2 3; do
        # shellcheck disable=SC2086  # word splitting of the tool list is intended
        if mise install ${mise_tools}; then
            mise_ok=true
            break
        fi
        (( attempt < 3 )) && { echo "⚠️  mise install failed (attempt ${attempt}/3)"; sleep $(( attempt * 5 )); }
    done
    if [[ "${mise_ok}" == true ]]; then
        echo "✓ toolchain installed"
    else
        echo "⚠️  mise install failed 3× — re-run:  mise install ${mise_tools}"
    fi
else
    echo "• mise not installed in this image — skipped"
fi

echo
echo "✓ devbox container setup complete"
