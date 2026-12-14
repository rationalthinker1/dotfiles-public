export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-${HOME}/.config}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-${HOME}/.cache}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-${HOME}/.local/state}"

if [[ -d "${XDG_STATE_HOME}/bash" ]] || (umask 077; mkdir -p "${XDG_STATE_HOME}/bash"); then
    HISTFILE="${XDG_STATE_HOME}/bash/history"
fi

export NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-${XDG_CACHE_HOME}/npm}"
export WGETRC="${WGETRC:-${XDG_CONFIG_HOME}/wget/wgetrc}"

# Keep using an existing legacy Copilot installation until it has been migrated.
if [[ ! -d "${HOME}/.copilot" || -f "${XDG_CONFIG_HOME}/copilot/config.json" || -f "${XDG_CONFIG_HOME}/copilot/settings.json" ]]; then
    export COPILOT_HOME="${COPILOT_HOME:-${XDG_CONFIG_HOME}/copilot}"
fi
