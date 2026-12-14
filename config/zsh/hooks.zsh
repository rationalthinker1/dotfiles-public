# =======================================================================================
# Context-Aware Navigation
# =======================================================================================

autoload -Uz add-zsh-hook

# Reset cursor on each new prompt (skip in tmux)
if [[ -z "$TMUX" ]]; then
  function reset_cursor() {
    echo -ne '\e[5 q'
  }
  add-zsh-hook precmd reset_cursor
fi

# 🪟 Set terminal title on each prompt
function _set_terminal_title() {
  print -Pn "\e]0;%n@%m: %~\a"
}
add-zsh-hook precmd _set_terminal_title

# 🐍 Smart directory context hook - Works with Enhancd
# Automatically activates a Python venv after cd
# This uses chpwd hook instead of overriding cd, so it works with Enhancd
# Note: May conflict with direnv - disable if using direnv
#
# Keep this hook silent on stdout. chpwd fires inside command substitutions too, so
# anything echoed here is captured by callers such as `x=$(cd "$dir" && some-command)`
# and corrupts their result. Anything informational belongs on stderr (>&2).
function _context_aware_chpwd() {
  # Auto-activate Python venv
  if [[ -d .venv/bin ]]; then
    [[ -z "$VIRTUAL_ENV" && -f .venv/bin/activate ]] && source .venv/bin/activate
  fi
}

# Add to chpwd_functions array (runs after every directory change)
add-zsh-hook chpwd _context_aware_chpwd

# 🔁 Auto-source `.dirrc` when entering a directory (SAFE version)
function load-local-conf() {
  local dirrc=.dirrc
  [[ -f $dirrc ]] || return 0

  # Only auto-load from trusted directories (HOME and its subdirectories)
  case $PWD in
    $HOME/*|$HOME)
      source "$dirrc"
    ;;
    *)
      # Warn about untrusted .dirrc files. Written to stderr (-u2): this runs from a
      # chpwd hook, which also fires inside command substitutions, so anything on
      # stdout here would be captured by the caller instead of shown to the user.
      print -Pu2 "%F{yellow}⚠️  Found .dirrc in untrusted location: %F{cyan}$PWD%f"
      print -Pu2 "%F{yellow}Run 'source .dirrc' to load it manually%f"
    ;;
  esac
}
add-zsh-hook chpwd load-local-conf

# 🪟 Windows Terminal: report cwd (OSC 9;9) so duplicateTab / splitPane open in the same folder.
# WSL-only: needs wslpath, and must not fire on remote servers where this config also runs.
if [[ -n $WT_SESSION && -n $WSL_DISTRO_NAME && -z $SSH_CONNECTION ]] && whence -p wslpath >/dev/null; then
  function _wt_report_cwd() {
    # Keep terminal escapes out of command substitutions and avoid a fork on redraw.
    [[ $PWD == "$_wt_last_pwd" ]] && return 0
    local win_pwd
    win_pwd=$(wslpath -w "$PWD") || return 0
    printf '\e]9;9;%s\e\\' "$win_pwd"
    typeset -g _wt_last_pwd="$PWD"
  }
  add-zsh-hook precmd _wt_report_cwd
fi

# 🪟 Remote side of Windows Terminal pane duplication: record the cwd so `scripts/wt-ssh`
# can reopen it. Shared per host, so the most recently used folder wins.
if [[ -n $SSH_CONNECTION ]]; then
  function _wt_record_cwd() {
    [[ -d ~/.cache ]] || mkdir -p ~/.cache
    print -r -- $PWD >| ~/.cache/wt-last-cwd
  }
  add-zsh-hook chpwd _wt_record_cwd
  _wt_record_cwd
fi
