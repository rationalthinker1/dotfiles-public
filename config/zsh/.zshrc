#!/usr/bin/env zsh
# ==============================================================================
# .zshrc - Interactive Shell Configuration
# ==============================================================================
# This file runs for INTERACTIVE shells only (not scripts)
#
# LOAD ORDER:
#   1. .zshenv     (environment variables - already loaded)
#   2. .zprofile   (login shells only - already loaded if login shell)
#   3. .zshrc      ← YOU ARE HERE (interactive config)
#   4. .zlogin     (after .zshrc in login shells)
#
# USE THIS FILE FOR:
# - Aliases and functions
# - Shell options (setopt)
# - Key bindings
# - Prompt configuration
# - Plugin loading
# - Completions
#
# DO NOT PUT HERE:
# - Environment variables (→ .zshenv)
# - PATH modifications (→ .zshenv)
# ==============================================================================

if [[ ${DOTFILES_STARTUP_TIMING:-} == 1 ]]; then
    zmodload zsh/datetime zsh/mathfunc
    typeset -ga DotfilesStartupMs=()
    typeset -F _startup_begin=$EPOCHREALTIME _startup_mark=$EPOCHREALTIME
    function _startup_stage() {
        local -F now=$EPOCHREALTIME
        DotfilesStartupMs+=( "$1 $(( int(1000 * (now - _startup_mark)) ))" )
        _startup_mark=$now
    }
fi
# Environment variables and PATH are defined in .zshenv

# Note: .zshenv is always sourced first by ZSH (guaranteed by ZSH specification)
# If ZDOTDIR is not set, your shell environment is fundamentally misconfigured

# ==============================================================================
# ⚡ Powerlevel10k Instant Prompt (MUST BE NEAR TOP!)
# ==============================================================================
# Enable instant prompt to show prompt immediately while plugins load in background
# This MUST come before any code that produces console output or modifies the terminal
# P10k probes $commands[stty], which makes zsh enumerate all of System32 over
# the WSL mount. Restore interop before local overrides and mise read PATH.
if [[ $HOST_OS == wsl ]]; then
    _interop_dirs=( "${(@M)path:#/mnt/c/*}" )
    path=( "${(@)path:#/mnt/c/*}" )
fi
if [[ -r "${XDG_CACHE_HOME}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
    source "${XDG_CACHE_HOME}/p10k-instant-prompt-${(%):-%n}.zsh"
fi
if [[ $HOST_OS == wsl ]]; then
    path+=( "${_interop_dirs[@]}" )
    unset _interop_dirs
fi

# Add to PATH without checking directory existence (optimized for WSL startup speed)
# Non-existent dirs in PATH are harmless - shell handles them fine
function add_to_path_if_exists() {
    # Directory existence check removed for performance (was 20% of startup time in WSL)
    # [[ -d "${1}" ]] || return 1
    
    # Prepend to path array - typeset -U automatically deduplicates!
    path=("${1}" "${path[@]}")
}

# Source file only if it exists and is readable
function source_if_exists() {
    [[ -f "$1" && -r "$1" ]] && source "$1"
}

# ==============================================================================
# Load Local Overrides
# ==============================================================================
source_if_exists "${ZDOTDIR}/local.zsh"

# ==============================================================================
# Secret Management with pass
# ------------------------------------------------------------------------------
# pass is a GPG-encrypted password/secret manager. Quick reference:
#
#   Setup:
#     gpg --gen-key                        # generate a GPG key (one-time)
#     pass init "your@email.com"           # initialize the store
#
#   Store a secret:
#     pass insert api/openai               # opens $EDITOR, type value, save
#     echo "sk-xyz" | pass insert --echo api/openai  # pipe value directly
#
#   Retrieve:
#     pass api/openai                      # print to stdout
#     pass -c api/openai                   # copy to clipboard (clears after 45s)
#
#   List / remove:
#     pass ls                              # list all entries
#     pass rm api/openai                   # delete an entry
#
#   GPG agent caching (avoid re-prompting every shell):
#     mkdir -p "$GNUPGHOME" && chmod 700 "$GNUPGHOME"
#     echo "default-cache-ttl 86400" >> "$GNUPGHOME/gpg-agent.conf"
#     echo "max-cache-ttl 604800"    >> "$GNUPGHOME/gpg-agent.conf"
#     gpgconf --kill gpg-agent
# ==============================================================================
# On WSL, probing $commands after a PATH change can rescan all of System32.
# whence -p stops at the first executable and ignores aliases and functions.
if whence -p pass >/dev/null; then
    # Helper function to safely load secrets
    function load_secret() {
        local secret_path="${1}"
        local env_var="${2}"

        if pass show "${secret_path}" &>/dev/null; then
            export "$env_var"="$(pass show "${secret_path}")"
        fi
    }
    
    # Load API keys from pass (if configured)
    # Uncomment and configure after running: pass init <gpg-key-id>
    # load_secret "openai/api_key" "OPENAI_API_KEY"
    # load_secret "github/token" "GITHUB_TOKEN"
fi

#=======================================================================================
# macOS-Specific Settings
#=======================================================================================
# Note: launchctl configuration is in .zprofile (login-only)

#=======================================================================================
# Android Development Environment
#=======================================================================================
# Only load on desktop environments to avoid unnecessary JDK search on servers
if [[ "${HOST_LOCATION}" == "desktop" && -d "${HOME}/android" ]]; then
    # Dynamically find Java installation (prefer newer versions)
    for jdk_version in 21 17 11 8; do
        jdk_path="/usr/lib/jvm/jdk-${jdk_version}"
        if [[ -d "${jdk_path}" ]]; then
            export JAVA_HOME="${jdk_path}"
            break
        fi
    done
    
    # Fallback: use update-alternatives on Debian/Ubuntu
    if [[ -z "${JAVA_HOME}" ]] && whence -p update-java-alternatives >/dev/null; then
        export JAVA_HOME="$(update-java-alternatives -l 2>/dev/null | awk 'NR==1 {print $3}')"
    fi
    
    # Only set Android paths if Java was found
    if [[ -n "${JAVA_HOME}" && -d "${JAVA_HOME}" ]]; then
        export ANDROID_HOME="${HOME}/android"
        export ANDROID_SDK_ROOT="${ANDROID_HOME}"
        # WSL-specific: Expose Android paths to Windows
        if [[ "${HOST_OS}" == "wsl" ]]; then
            export WSLENV="ANDROID_HOME/p:${WSLENV}"
        fi
        add_to_path_if_exists "${ANDROID_HOME}/cmdline-tools/latest/bin"
        add_to_path_if_exists "${ANDROID_HOME}/platform-tools"
        add_to_path_if_exists "${ANDROID_HOME}/tools"
        add_to_path_if_exists "${ANDROID_HOME}/tools/bin"
    else
        echo "WARNING: Android directory exists but no JDK found" >&2
    fi
fi

# ==============================================================================
# Shell Settings
# ==============================================================================

# 🔒 Fix Ctrl+Q messing with terminal (e.g. Vim visual block mode)
# See: https://stackoverflow.com/a/21806557
if [[ -t 0 ]]; then
    stty -ixon
fi

# 🕓 History configuration
HISTSIZE=10000000
SAVEHIST="${HISTSIZE}"
HISTFILE="${XDG_STATE_HOME}/zsh/history"
# A dotfiles pull can land before install.sh has migrated the existing history.
if [[ ! -e "${HISTFILE}" && -f "${ZDOTDIR}/.zsh_history" ]]; then
    HISTFILE="${ZDOTDIR}/.zsh_history"
elif [[ ! -d "${XDG_STATE_HOME}/zsh" ]]; then
    (umask 077; mkdir -p "${XDG_STATE_HOME}/zsh") || HISTFILE="${ZDOTDIR}/.zsh_history"
fi
WORDCHARS=''  # Fix weird behavior with word movement (https://github.com/ohmyzsh/ohmyzsh/issues/5108)

# 📖 Zsh options (behavior tweaks)
# e.g. typing "gti status" → zsh offers: correct 'gti' to 'git' [nyae]?
setopt CORRECT                    # Auto-correct misspelled commands
# e.g. typing "projects" at the prompt runs "cd projects"
setopt AUTO_CD                    # Just type folder name to cd into it
# e.g. "cd Doc<Tab>" immediately lists "Documents/  Downloads/  ..."
setopt AUTO_LIST                  # Show completion options automatically
# e.g. pressing <Tab> a second time opens a menu you can arrow through
setopt AUTO_MENU                  # Show menu on multiple tab presses
# e.g. after "cd /var/log", running "popd" jumps back to where you were
setopt AUTO_PUSHD                 # Automatically push dirs onto directory stack
# e.g. cd-ing into /tmp twice stores it only once in "dirs" output
setopt PUSHD_IGNORE_DUPS          # Avoid duplicate directories in pushd stack
# e.g. "cd -2" jumps to the 2nd most recent dir on the stack
setopt PUSHD_MINUS                # Swap meaning of pushd +1 and -1
# e.g. "popd" prints nothing instead of echoing the whole dir stack
setopt PUSHD_SILENT               # Don't print directory stack after pushd/popd
# e.g. "cd /us|/local" (cursor at |) + <Tab> completes to /usr/local
setopt COMPLETE_IN_WORD           # Complete words in the middle
# e.g. completing "cd /usr/lo|cal" moves the cursor to the end of the word
setopt ALWAYS_TO_END              # Cursor jumps to end after completion
# e.g. "rm ^*.bak" deletes everything EXCEPT *.bak files
setopt EXTENDED_GLOB              # Enhanced globbing (wildcards, etc.)
# e.g. "rm -r build/*" also removes hidden files like build/.cache
setopt GLOB_DOTS                  # Include hidden files in glob matches (no need for .*)
# e.g. "ls -la  # show details" — the # part is ignored at the prompt
setopt INTERACTIVE_COMMENTS       # Allow comments in interactive shell
# e.g. "make > build.log > /dev/tty" writes output to file AND terminal (tee-like)
setopt MULTIOS                    # Allow tee-like behavior with pipes
# e.g. <Tab> with no completions stays silent instead of beeping
setopt NO_BEEP                    # Silence the annoying bell
# e.g. Ctrl+S no longer freezes the terminal (frees it for fwd-search bindings)
setopt NO_FLOW_CONTROL            # Disable Ctrl+S/Ctrl+Q flow control (frees up Ctrl+S for fwd search)
# e.g. PROMPT='$(git branch --show-current) %# ' re-evaluates on every redraw
setopt PROMPT_SUBST               # Allow prompt string substitution
# e.g. "jobs" shows "[1]  + 12345 running    npm run dev" (includes PID)
setopt LONG_LIST_JOBS             # Show PID in jobs list
# e.g. "sleep 5 &" prints "[1] + done sleep 5" the moment it finishes
setopt NOTIFY                     # Report background job status immediately
# e.g. closing the terminal keeps "npm run dev &" running instead of killing it
setopt NO_HUP                     # Don't kill background jobs on shell exit
# e.g. "exit" closes the shell even with a suspended vim (no warning printed)
setopt NO_CHECK_JOBS              # Don't warn about running jobs when exiting
# e.g. "ls log*" → log1 log2 log10 (instead of log1 log10 log2)
setopt NUMERIC_GLOB_SORT          # Sort globs numerically (file1, file2, file10 instead of file1, file10, file2)
# Globbing stays CASE-SENSITIVE (zsh's default) — deliberately no NO_CASE_GLOB. For a
# one-off case-insensitive match use EXTENDED_GLOB's (#i): `ls (#i)*.jpg` matches PHOTO.JPG.
# Tab completion is unaffected either way: its case-insensitivity is the matcher-list zstyle.
#
# NO_CASE_GLOB was set here once. It makes zsh readdir() EVERY path component of every
# glob, and `emulate -L zsh` (what most plugins use) does not reset it, so it leaks into
# their globs too. On Termux that was fatal: Android denies listing /data, so every absolute
# glob under /data/data/com.termux matched nothing — the functions/*.zsh loop below sourced
# no files (no maintain/update-all) and vcs_info found no backends ("configured unknown
# backend: 'git'"). Elsewhere it was the same readdir cost on /mnt/c and network mounts.
# e.g. "git show HEAD^" or "scp host:*.log ." passes the pattern through untouched
unsetopt NOMATCH                  # Pass through unmatched globs literally instead of erroring (e.g. `git show HEAD^`, `scp host:*.log`)
# SH_WORD_SPLIT is deliberately left OFF (zsh's default; it exists for sh/ksh emulation).
# Enabling it globally rewrites the meaning of every unquoted expansion in the ~40
# third-party plugin scripts sourced below, none of which were written against it — the
# first symptom was PATH entries containing spaces being split into two broken entries
# ("/mnt/c/Program" + "Files/PowerShell/7"). Split explicitly at the call site instead:
#   files="a b c"
#   for f in ${=files};      do ...   # split on IFS  (direct SH_WORD_SPLIT equivalent)
#   for f in ${(s: :)files}; do ...   # split on an explicit separator
#   for f in ${(f)lines};    do ...   # split on newlines
# If a whole function wants bash semantics: setopt local_options SH_WORD_SPLIT

# 🧠 History behavior
# e.g. "sudo !!" re-runs the previous command as root; "!ssh" re-runs your last ssh
setopt BANG_HIST                  # !foo expands to last "foo" command
# e.g. history file stores ": 1718736000:3;make deploy" (timestamp + duration)
setopt EXTENDED_HISTORY           # Save timestamp + duration in history
# e.g. run "ls" in terminal A, press Up in terminal B — it's already there
setopt SHARE_HISTORY              # Share history across sessions (implies INC_APPEND_HISTORY + INC_APPEND_HISTORY_TIME)
# e.g. " export TOKEN=abc123" (leading space) is never written to history
setopt HIST_IGNORE_SPACE          # Don't save commands starting with space
# e.g. "git   commit" is saved in history as "git commit"
setopt HIST_REDUCE_BLANKS         # Collapse multiple spaces
# e.g. history full at 50000 lines → duplicate commands are dropped before unique ones
setopt HIST_EXPIRE_DUPS_FIRST     # Expire old dupes before new entries
# e.g. Ctrl+R "ssh" cycles through distinct matches, skipping repeats
setopt HIST_FIND_NO_DUPS          # Don't show duplicate results when searching
# e.g. running "ls" again deletes the older "ls" entry (history keeps only one)
setopt HIST_IGNORE_ALL_DUPS       # Remove all previous dups when adding new one (implies HIST_IGNORE_DUPS)
# e.g. pressing Up after running "ls" 10 times shows "ls" only once
setopt HIST_SAVE_NO_DUPS          # Never save duplicates to history file
# e.g. "!!" expands the command inline first; press Enter again to execute
setopt HIST_VERIFY                # Verify history expansions before execution (prevents accidental !! or !foo)
# e.g. two terminals exiting at once can't corrupt ~/.zsh_history
setopt HIST_FCNTL_LOCK            # Use fcntl() for safer history file locking across concurrent sessions

# ==============================================================================
# Cursor Shape
# ==============================================================================
# Beam cursor while editing, block cursor while a command runs.
# Skip in tmux (cursor-shape escapes can glitch some terminals there); outside tmux
# the reset_cursor precmd hook in hooks.zsh restores the beam on every new prompt.
if [[ -z "${TMUX}" ]]; then
    function zle-line-finish() {
        echo -ne '\e[1 q'  # Block cursor when command runs
    }
    zle -N zle-line-finish
fi

# ==============================================================================
# Keybindings (Emacs mode)
# ==============================================================================

# Use emacs keymap (vi-mode config was removed - see git history if reviving it)
bindkey -e

# ⌨️ Ctrl-based navigation
bindkey '^a' beginning-of-line        # Ctrl+A: Go to beginning of line
bindkey '^e' end-of-line              # Ctrl+E: Go to end of line
bindkey '^u' backward-kill-line       # Ctrl+U: Delete to start of line
bindkey '^k' kill-line                # Ctrl+K: Delete to end of line
bindkey '^w' backward-kill-word       # Ctrl+W: Delete word backward
bindkey '^y' yank                     # Ctrl+Y: Paste (yank)
bindkey '^b' backward-char            # Ctrl+B: Move backward one char
bindkey '^f' forward-char             # Ctrl+F: Move forward one char
bindkey '^d' delete-char-or-list      # Ctrl+D: Delete char or show completions
bindkey '^h' backward-delete-char     # Ctrl+H: Backspace

# ⌨️ Word movement (Ctrl+Arrow keys and Alt+Arrow keys)
bindkey "^[[1;5C" forward-word        # Ctrl+Right: Forward word
bindkey "^[[1;5D" backward-word       # Ctrl+Left: Backward word
bindkey "^[[1;3C" forward-word        # Alt+Right: Forward word
bindkey "^[[1;3D" backward-word       # Alt+Left: Backward word

# ⌨️ Home/End keys (multiple terminal types)
bindkey '\e[1~'   beginning-of-line   # Linux console
bindkey '\e[H'    beginning-of-line   # xterm
bindkey '\eOH'    beginning-of-line   # gnome-terminal
bindkey '\e[4~'   end-of-line         # Linux console
bindkey '\e[F'    end-of-line         # xterm
bindkey '\eOF'    end-of-line         # gnome-terminal

# ⌨️ Other useful keys
bindkey '\e[2~'   overwrite-mode      # Insert
bindkey '\e[3~'   delete-char         # Delete
bindkey '\e[5~'   up-line-or-history  # Page Up
bindkey '\e[6~'   down-line-or-history # Page Down

# ==============================================================================
# Smart History Search (Up/Down arrows search by prefix)
# ==============================================================================
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search

bindkey '^[[A' up-line-or-beginning-search     # Up arrow
bindkey '^[[B' down-line-or-beginning-search   # Down arrow
bindkey '^P' up-line-or-beginning-search       # Ctrl+P
bindkey '^N' down-line-or-beginning-search     # Ctrl+N

# ==============================================================================
# Edit Command Line in $EDITOR (Ctrl+X Ctrl+E)
# ==============================================================================
autoload -Uz edit-command-line
zle -N edit-command-line
bindkey '^x^e' edit-command-line      # Ctrl+X Ctrl+E: Open in $EDITOR

# Ctrl+R reverse history search is provided by the atuin plugin (loaded below)

# ==============================================================================
# ZSH Settings
# ==============================================================================

# 📁 File & directory colors (for `ls`, `eza`, etc.)
export LS_COLORS='di=34:ln=35:so=32:pi=33:ex=31:bd=46;34:cd=43;34:su=41;30:sg=46;30:tw=42;30:ow=43;30'
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"

# 🔎 Completion engine behavior
zstyle ':completion:*' completer _expand _complete _match _prefix _approximate _list _history
zstyle ':completion:*:match:*' original only
zstyle -e ':completion:*:approximate:*' max-errors \
'reply=($((($#PREFIX+$#SUFFIX)/3>7?7:($#PREFIX+$#SUFFIX)/3))numeric)'

# 💬 Completion display formatting
zstyle ':completion:*:messages'     format '%F{yellow}-- %d --%f'
zstyle ':completion:*:warnings'     format '%F{red}⚠ No matches for: %F{yellow}%d%f'
zstyle ':completion:*:descriptions' format '%F{blue}completing %B%d%b%f'
zstyle ':completion:*:corrections'  format '%F{green}%d (errors: %e)%f'
zstyle ':completion:*:options'      description 'yes'
zstyle ':completion:*:default'      list-prompt '%S%M matches%s'
zstyle ':completion:*'              verbose yes

# 🔁 Completion behavior
zstyle ':completion:*:matches'      group 'yes'
zstyle ':completion:*'              group-name ''
zstyle ':completion:*'              use-cache true
zstyle ':completion:*'              cache-path "${ZSH_CACHE_DIR}/zcompcache"
zstyle ':completion:*'              rehash true
zstyle ':completion:*'              menu select interactive
zstyle ':completion:*'              matcher-list 'm:{a-zA-Z}={A-Za-z}' 'r:|[._-]=* r:|=*' 'l:|=* r:|=*'
zstyle ':completion:*'              accept-exact '*(N)'        # Faster exact matches
zstyle ':completion:*'              squeeze-slashes true       # Cleanup paths (foo//bar -> foo/bar)
zstyle ':completion:*:*:*:*:processes' command "ps -u ${USER} -o pid,user,comm -w -w"  # Better process completion

# 🚫 Sort git branches during `git checkout` completion
zstyle ':completion:*:git-checkout:*' sort false

# 🐳 Legacy Docker completions (OMZ plugin compat)
zstyle ':omz:plugins:docker' legacy-completion yes

# 🎨 FZF tab preview config
zstyle ':fzf-tab:complete:cd:*' fzf-preview 'eza -1 --color=always $realpath'
zstyle ':fzf-tab:complete:ls:*' fzf-preview 'eza -1 --color=always $realpath'
zstyle ':fzf-tab:complete:eza:*' fzf-preview 'eza -1 --color=always $realpath'
zstyle ':fzf-tab:complete:kill:argument-rest' fzf-preview 'ps aux | grep -v grep | grep -i $word'
zstyle ':fzf-tab:complete:kill:argument-rest' fzf-flags '--preview-window=down:3:wrap'
zstyle ':fzf-tab:complete:kill:*' fzf-preview '[[ $group == "[process ID]" ]] && ps aux | grep $word'
zstyle ':fzf-tab:complete:git-(add|diff|restore):*' fzf-preview 'git diff --color=always $word'
zstyle ':fzf-tab:complete:git-log:*' fzf-preview 'git log --color=always $word'
zstyle ':fzf-tab:complete:git-show:*' fzf-preview 'git show --color=always $word'
# `ref <TAB>` / `ref -e <TAB>`: render the highlighted cheat sheet. $word is the candidate
# under the cursor (a bare topic name); ZDOTDIR is exported, so fzf's shell expands it.
# cat fallback because bat is zi-turbo loaded (wait'2') and may not be on PATH yet.
zstyle ':fzf-tab:complete:ref:*' fzf-preview '(bat --color=always --style=plain --language=markdown "${ZDOTDIR}/references/${word}.md" 2>/dev/null || cat "${ZDOTDIR}/references/${word}.md")'
zstyle ':fzf-tab:complete:ref:*' fzf-flags '--preview-window=right:60%:wrap'
zstyle ':fzf-tab:*' switch-group ',' '.'
zstyle ':fzf-tab:*' fzf-command ftb-tmux-popup

# 🔧 Kill command completions (process list)
zstyle ':completion:*:*:kill:*:processes' list-colors '=(#b) #([0-9]#)*=0=01;31'
zstyle ':completion:*:*:kill:*' menu yes select
zstyle ':completion:*:*:kill:*' force-list always
zstyle ':completion:*:*:kill:*' insert-ids single

# 📂 CD improvements (parent directory completion, recent dirs)
zstyle ':completion:*:*:cd:*' tag-order local-directories directory-stack path-directories
zstyle ':completion:*:*:cd:*:directory-stack' menu yes select
zstyle ':completion:*:-tilde-:*' group-order 'named-directories' 'path-directories' 'users' 'expand'

# 📋 Man page completions (section numbers)
zstyle ':completion:*:manuals' separate-sections true
zstyle ':completion:*:manuals.*' insert-sections true

# 🔍 Ignore completion for commands we don't have
zstyle ':completion:*:functions' ignored-patterns '(_*|pre(cmd|exec))'
zstyle ':completion:*:*:*:users' ignored-patterns \
    adm amanda apache avahi beaglidx bin cacti canna clamav daemon \
    dbus distcache dovecot fax ftp games gdm gkrellmd gopher \
    hacluster haldaemon halt hsqldb ident junkbust ldap lp mail \
    mailman mailnull mldonkey mysql nagios named netdump news nfsnobody \
    nobody nscd ntp nut nx openvpn operator pcap postfix postgres privoxy \
    pulse pvm quagga radvd rpc rpcuser rpm shutdown squid sshd sync uucp \
    vcsa xfs '_*'

# 🎯 Hostname completion from known hosts
# Disabled: can cause hangs on servers with large known_hosts files
# zstyle ':completion:*:hosts' hosts \
#     ${${${${(f)"$(cat {/etc/ssh/ssh_,~/.ssh/}known_hosts(|2)(N) 2>/dev/null)"}%%[#| ]*}//,/ }//\]:[0-9]*/ }

# 🔒 Enable bracketed paste mode for safer pasting
# This prevents pasted text from being executed immediately
# Note: Bracketed paste is enabled automatically in modern ZSH
if (( ${+options[bracketed_paste]} )); then
    # e.g. pasting "rm -rf /tmp/junk<Enter>" lands on the prompt unexecuted
    setopt BRACKETED_PASTE
fi
autoload -Uz bracketed-paste-magic
zle -N bracketed-paste bracketed-paste-magic
# NOTE: url-quote-magic disabled - causes severe per-character typing lag
# autoload -Uz url-quote-magic
# zle -N self-insert url-quote-magic


# ==============================================================================
# ZINIT (ZI) Plugin Manager Setup
# ==============================================================================

(( $+functions[_startup_stage] )) && _startup_stage Setup
# Zinit redirects a missing cache directory even when its parent is writable.
[[ -d $ZSH_CACHE_DIR ]] || (umask 077; mkdir -p "$ZSH_CACHE_DIR") 2>/dev/null
ZINIT_HOME="${XDG_DATA_HOME}/zinit/zinit.git"
# Zinit runs hash -f and plugins reuse the command table. Keep the interop
# tail out of both scans. Leave paths prioritized by local.zsh in place.
if [[ $HOST_OS == wsl && -r $ZINIT_HOME/zinit.zsh ]]; then
    _interop_dirs=()
    while [[ $path[-1] == /mnt/c/* ]]; do
        _interop_dirs=( "$path[-1]" "${_interop_dirs[@]}" )
        path[-1]=()
    done
fi
if [[ -r $ZINIT_HOME/zinit.zsh ]] && source "$ZINIT_HOME/zinit.zsh" && (( $+functions[zinit] )); then
    # A .zwc built on a host without Zinit has no compile-time 'zi' alias.
    (( $+functions[zi] )) || functions[zi]='zinit "$@"'
    autoload -Uz _zinit; (( ${+_comps} )) && _comps[zinit]=_zinit
    # zinit re-runs compinit itself after installing a plugin's completions, and its
    # dump path defaults to ${ZDOTDIR}/.zcompdump (zinit-install.zsh:658) — i.e. it
    # writes a 50KB dump into the *repo* on every completion install, diverging from
    # the real one this file builds below. Point it at the same file so there is one
    # dump, in the cache, where it belongs.
    ZINIT[ZCOMPDUMP_PATH]="$ZSH_CACHE_DIR/zcompdump"
fi

# Completions GENERATED at install time land here — currently `_mise`, written by
# install.sh (see its "zsh completions" block). mise ships no completion file of its own
# and `mise activate zsh` does not install one, so without this the zsh side had mise's
# tools but no `mise ins<TAB>`; the PowerShell side had the mirror-image gap and no tools.
#
# A FILE on fpath, not an `eval "$(mise completion zsh)"` in this file: the eval form
# costs a subprocess on EVERY shell start, which is the exact cost the 24h compinit cache
# below exists to avoid. Generated once per install run instead, and free thereafter.
#
# MUST be prepended BEFORE compinit runs — a late fpath entry is never scanned (the same
# reason the zinit ice below uses blockf). The `${fpath:#…}` removes any existing copy so
# re-sourcing this file cannot grow the array.
typeset _zsh_site_functions="${XDG_DATA_HOME}/zsh/site-functions"
if [[ -d "${_zsh_site_functions}" ]]; then
    fpath=("${_zsh_site_functions}" "${(@)fpath:#${_zsh_site_functions}}")
fi
unset _zsh_site_functions

# Completions WRITTEN BY HAND and tracked in this repo land here — currently _portop,
# _diskwatch and _kernwatch, whose upstreams ship no completion generator at all (each
# file's header records what was checked and why it could not be captured instead), and
# the completions for this repo's own functions: _run, _ref, _dock, and _dc (the docker
# compose wrappers in aliases.zsh).
#
# The sibling of the block above, and deliberately a separate directory: that one is
# REGENERATED by install.sh and lives under ${XDG_DATA_HOME}, so it is disposable state;
# this one is version controlled and arrives at ${ZDOTDIR}/completions through the
# existing config/zsh symlink, so it needs no SHARED_LINKS entry of its own.
#
# Same two constraints as above, for the same reasons: prepended BEFORE compinit, since
# compinit scans fpath once and a later entry is never seen; and filtered through
# ${(@)fpath:#…} so re-sourcing this file cannot grow the array. The -d guard keeps a
# partially deployed checkout from putting a nonexistent path into fpath, which compaudit
# would then complain about.
typeset _zsh_repo_functions="${ZDOTDIR}/completions"
if [[ -d "${_zsh_repo_functions}" ]]; then
    fpath=("${_zsh_repo_functions}" "${(@)fpath:#${_zsh_repo_functions}}")
fi
unset _zsh_repo_functions

# Completions SHIPPED BY grok's installer land in ${GROK_HOME}/completions/zsh (_grok).
# The installer would append its own `fpath=(...)` + `compinit -C` to this file; that
# compinit has no -d, so it reloads the stale default ${ZDOTDIR}/.zcompdump over the
# real dump and silently drops every hand-written completion (_ref, _run, _dock). Here
# instead: same shape as the two blocks above — prepended BEFORE compinit, deduped via
# ${(@)fpath:#…}, and -d-guarded so a missing directory never reaches compaudit.
typeset _zsh_grok_functions="${GROK_HOME}/completions/zsh"
if [[ -d "${_zsh_grok_functions}" ]]; then
    fpath=("${_zsh_grok_functions}" "${(@)fpath:#${_zsh_grok_functions}}")
fi
unset _zsh_grok_functions

# Initialize ZSH completion system before any plugins that depend on it (e.g. fzf-tab)
zmodload -F zsh/stat b:zstat 2>/dev/null

# Use builtins on cache hits. Replacing a binary with an older copy must invalidate it too.
function _cache_stamp() {
    local -A info
    (( $+builtins[zstat] )) && zstat -F '%s.%9.' -H info -- "$1" 2>/dev/null || return 1
    REPLY="$info[device]:$info[inode]:$info[mtime]:$info[ctime]:$info[size]"
}

function _write_zsh_cache() {
    local tmp
    [[ -d $ZSH_CACHE_DIR && -w $ZSH_CACHE_DIR && ! -d $1 ]] || return 0
    tmp=$(mktemp "$1.XXXXXXXX" 2>/dev/null) || return 0
    { print -r -- "$2" >| "$tmp" && command mv -f -- "$tmp" "$1" ||
        command rm -f -- "$tmp" } 2>/dev/null
}

# Only reuse a dump we built for this host, shell and completion search path.
# -D skips reading even a truncated dump with a valid header. compdump publishes
# by rename, so another tab can never see a partially generated replacement.
autoload -Uz compinit
function () {
    local dump="$ZSH_CACHE_DIR/zcompdump" key="$HOST:$ZSH_VERSION:$FPATH" REPLY stamp
    if [[ -s $dump && -O $dump && -r $dump && -f $dump.meta && -O $dump.meta && -r $dump.meta && -z $dump(#qN.mh+24) ]] &&
        _cache_stamp "$dump" && [[ $(<"$dump.meta") == "$key:$REPLY" ]]; then
        compinit -C -d "$dump"
        [[ -s $dump.zwc && ! $dump -nt $dump.zwc ]] && zcompile -t "$dump.zwc" &>/dev/null && return
    elif compinit -i -d "$dump" -D && [[ -w $ZSH_CACHE_DIR && -d $ZSH_CACHE_DIR && ! -d $dump ]]; then
        compdump && _cache_stamp "$dump" || return
        _write_zsh_cache "$dump.meta" "$key:$REPLY"
    else
        return
    fi
    # Keep the compiled dump in step with the daily refresh. A new tab
    # can still use the text version while the bytecode is being built.
    if [[ -w $ZSH_CACHE_DIR && ! -d $dump.zwc ]]; then
        stamp=$REPLY
        { zcompile -U "$dump.$$.zwc" "$dump" && _cache_stamp "$dump" && [[ $REPLY == "$stamp" ]] &&
            command mv -f -- "$dump.$$.zwc" "$dump.zwc" || command rm -f -- "$dump.$$.zwc" } 2>/dev/null
    fi
}
(( $+functions[_startup_stage] )) && _startup_stage ZinitAndCompletion

# Cache only complete, successful generators. Keep the result in memory when
# the cache is read-only. The VS Code result is a filename, never shell code.
function _cached_tool_init() {
    local tool=$1 file="$ZSH_CACHE_DIR/$1.init" exe key data REPLY
    exe=$(whence -p "$tool") || return 1
    shift
    if _cache_stamp "$exe"; then
        key="$HOST:$OSTYPE:$MACHTYPE:$ZSH_VERSION:$exe:$REPLY:$*"
        if [[ $tool == atuin ]] && _cache_stamp "$ATUIN_CONFIG_DIR/config.toml"; then
            key+=":$ATUIN_CONFIG_DIR:$REPLY"
        fi
        if [[ -f $file && -O $file && -r $file ]]; then
            data=$(<"$file")
            _tool_init=${data#*$'\n'}
            if [[ -n $_tool_init && ${data%%$'\n'*} == "$key:${#_tool_init}" ]]; then
                [[ $tool != code || ( $_tool_init == /* && -f $_tool_init && -r $_tool_init ) ]] && return 0
            fi
        fi
    fi
    _tool_init=$("$exe" "$@" 2>/dev/null) && [[ -n $_tool_init ]] || return 1
    if [[ $tool == code ]]; then
        [[ $_tool_init == /* && -f $_tool_init && -r $_tool_init ]] || return 1
    else
        command zsh -fn <<< "$_tool_init" 2>/dev/null || return 1
    fi
    [[ -n $key ]] && _write_zsh_cache "$file" "$key:${#_tool_init}"$'\n'"$_tool_init"
    return 0
}

# Package installs on Termux work even without a plugin manager.
if [[ $HOST_OS == termux ]]; then
    _cached_tool_init zoxide init zsh --cmd z && eval "$_tool_init"
    _cached_tool_init atuin init zsh && eval "$_tool_init"
fi

# A minimal checkout still gets completion, aliases, hooks and local settings.
if (( $+functions[zinit] )); then
# ==============================================================================
# THEMING
# ==============================================================================

# ⚡ Powerlevel10k - Fast, customizable prompt with instant-prompt support
# Shows git status, command duration, exit codes, and more
# Configure: run `p10k configure` to customize appearance
# Disable configuration wizard on servers and non-interactive sessions
zi ice depth'1'
zi light romkatv/powerlevel10k

# ==============================================================================
# COMPLETION / INTERACTIVE ENHANCEMENTS
# ==============================================================================

# 🎨 Syntax Highlighting - DISABLED (re-enable after PATH optimization)
# The issue: syntax highlighting checks EVERY keystroke against 48 PATH entries
# Once typing is fast, you can re-enable with the lighter plugin
if [[ "${HOST_LOCATION}" == "desktop" && -z "${SSH_TTY:-}" ]]; then
    zi ice lucid wait'2' depth'1'  # Increased wait time
    zi light zsh-users/zsh-syntax-highlighting  # Lighter alternative
fi
# if [[ "${HOST_LOCATION}" == "desktop" && -z "${SSH_TTY:-}" ]]; then
#     zi ice lucid wait'1' depth'1'
#     zi light zdharma-continuum/fast-syntax-highlighting
# fi

# 💡 FZF - Fuzzy finder for files, commands, history
# Usage: Ctrl+T (files), Ctrl+R (history), Alt+C (directories)
# Integrates with many other plugins for fuzzy search everywhere
export FZF_DEFAULT_COMMAND="rg --files --smart-case --hidden --follow --glob '!{.git,node_modules,vendor,oh-my-zsh,antigen,build,snap/*,*.lock}'"
export FZF_CTRL_T_COMMAND="${FZF_DEFAULT_COMMAND}"
export FZF_ALT_C_COMMAND="fd --type d"
export FZF_DEFAULT_OPTS="--height 40% --layout=reverse --border --info=inline"
export FZF_CTRL_T_OPTS="--preview 'bat --style=numbers --color=always --line-range :500 {}'"
# `nocompile` (bare, NOT nocompile'!') silences "No files for compilation found" +
# "∞zinit-compile-plugin-hook hook returned with 1". fzf's repo root holds no
# *.plugin.zsh for zwc byte-compilation, but with an atclone present and no nocompile
# ice zinit still runs the compile hook first and fails. Note the ice values differ in
# meaning: bare `nocompile` never compiles, while `nocompile'!'` (used on the gh-r
# binaries below) merely DEFERS compilation until after atclone/atpull — it would not
# silence this. Nothing is lost: the hook found nothing to compile either way.
# Keybindings (Ctrl+T, Alt+C) + completion come from `fzf --zsh` (built-in since
# fzf 0.48) in the same atload — replaces the old key-bindings.zsh + /dev/null
# snippet hack. This runs AFTER Atuin, so leave its history binding alone.
function _load_fzf_widgets() {
    add_to_path_if_exists "${XDG_DATA_HOME}/zinit/plugins/junegunn---fzf/bin"
    [[ $(bindkey '^R') == *' atuin-search'* ]] && local FZF_CTRL_R_COMMAND=''
    local _tool_init
    _cached_tool_init fzf --zsh && eval "$_tool_init"
}
zi ice lucid wait'0' depth'1' nocompile atclone'./install --bin' atpull'%atclone' \
    atload'_load_fzf_widgets'
zi light junegunn/fzf

# 📂 FZF-Tab - Replaces tab completion with FZF interface
# Usage: Press TAB for fuzzy-searchable completion menu with previews
zi ice lucid wait'1' depth'1'
zi light Aloxaf/fzf-tab

# 🔍 FZF-Tab-Source - Provides additional completion sources for fzf-tab
# Enhances fzf-tab with better context-aware completions
# No branch/ver ice here on purpose. This line used to carry branch'main', which is NOT an
# ice in zinit v3.15.3 (absent from ${ZINIT[ice-list]}) — and an unrecognised ice makes the
# parser `break`, discarding it AND every ice after it. Upstream's default branch is already
# main, so the pin was redundant; dropping it is what the plugin has effectively been doing
# all along. If you ever do need to pin a git ref, the real ice is ver'…' (zinit-install.zsh
# runs `git checkout ${ICE[ver]}`) — and put it LAST. Run `zi-audit` after any ice edit.
zi ice lucid wait'1' depth'1'
zi light Freed-Wu/fzf-tab-source

# 🔄 ZSH Autosuggestions - Fish-like command suggestions from history
# Usage: Type command, press → (right arrow) to accept suggestion
# Shows grayed-out suggestion based on command history as you type
# Turbo-loaded; atload'!_zsh_autosuggest_start' rebinds the widgets it needs after
# the deferred load (the ! makes zinit track the atload for proper unloading)
zi ice wait lucid depth'1' atload'!_zsh_autosuggest_start'
zi light zsh-users/zsh-autosuggestions

# 🔁 ZSH Completions - Additional completion definitions for 1000+ commands
# Provides tab completions for commands not covered by default ZSH
# blockf: don't let the plugin prepend to fpath (compinit already ran above, so a
# late fpath entry would never be seen). Instead zinit creinstalls the completion
# files into its own completions dir, which IS in fpath before compinit.
zi ice blockf depth'1' atpull'zi creinstall -q .'
zi light zsh-users/zsh-completions

# 🫵 You-Should-Use - Reminds you of existing aliases when you use full commands
# Usage: Automatic - alerts you "Found alias gst for git status" when you type long commands
# Helps you learn and use your aliases to save typing
zi ice wait'2' lucid depth'1'
zi light MichaelAquilina/zsh-you-should-use

# 🧙‍♂️ JQ ZSH Plugin - Interactive jq query builder
# Usage: Type JSON command | (press Alt+J) - opens interactive jq builder
# Helps construct complex jq queries visually
zi ice wait'2' lucid depth'1'
zi light reegnz/jq-zsh-plugin

# 🔥 Fancy Completions - Enhanced completions for modern CLI tools
# Provides smart completions for gh (GitHub CLI), docker, kubectl, etc.
# blockf + creinstall for the same post-compinit reason as zsh-completions above
# branch'main' dropped — see the note above fzf-tab-source. This line was the one that
# actually hurt: `branch` sat AHEAD of atpull, so `atpull'zi creinstall -q .'` was silently
# discarded and completions were never reinstalled on update.
# No lucid: it exists only to suppress zinit's `zle -M "Loaded <id>"` notice
# (zinit.zsh:2484), which is emitted for TURBO loads. With no wait ice this loads during
# .zshrc, before zle exists, so lucid never had anything to suppress.
zi ice blockf depth'1' atpull'zi creinstall -q .'
zi light z-shell/zsh-fancy-completions

# ==============================================================================
# NAVIGATION & FILE MANAGEMENT TOOLS
# ==============================================================================

# 📁 Zoxide - Fast, smart directory jumper based on frequency
# Usage: `z <pattern>` - jump to most-frequent matching directory
_ZO_FZF_OPTS="--bind=ctrl-z:ignore --exit-0 --height=40% --inline-info --no-sort --reverse --select-1 --preview='eza -la {2..}'"
zi ice if'[[ ${HOST_OS} != termux ]]' lucid wait'1' as"command" from"gh-r" \
    atclone"./zoxide init zsh --cmd z > init.zsh" \
    atpull"%atclone" src"init.zsh" nocompile'!'
zi load ajeetdsouza/zoxide

# 📁 BD - Quickly go back to a parent directory by name
# Usage: `bd src` - jump back to /home/user/projects/src from deep subdirectory
# Example: In /home/user/projects/src/components/ui → `bd projects` → /home/user/projects
zi ice wait'2' lucid as'program' pick'bd'
zi light vigneshwaranr/bd

# 📁 Rename - Perl-based batch file renamer with regex support
# Usage: `rename 's/\.txt$/.md/' *.txt` - rename all .txt files to .md
zi ice wait'2' lucid as'program' pick'rename'
zi light ap/rename

# 📊 Eza - Modern ls replacement with colors, icons, and git integration
# Usage: Already aliased to `ls`, `l`, `la`, `ll`, `tree`
# Shows file permissions, size, git status, and uses colors automatically
# NO sbin ice here, deliberately: sbin comes from zinit-annex-bin-gem-node, which is not
# installed. zinit parses the ice list with `|| break` (zinit.zsh:2335), so an unrecognised
# ice discards itself AND every ice after it — this line used to silently lose sbin,
# atclone and nocompile alike, which is why _eza never appeared. as'program' already puts
# the plugin dir on PATH and the asset drops `eza` at its root, so sbin bought nothing.
# The old atclone is gone too: it copied completions/eza.zsh, but the binary tarball has
# no completions/ dir — upstream ships those as a separate completions-<ver>.tar.gz asset.
# No lucid — see the note above zsh-fancy-completions: it only suppresses the turbo
# "Loaded" notice, and this line has no wait ice.
zi ice if'[[ ${HOST_OS} != termux ]]' from'gh-r' as'program' nocompile'!'
zi load eza-community/eza

# ==============================================================================
# SEARCH / DEV TOOLS
# ==============================================================================

# 🔎 Ripgrep - Lightning-fast recursive grep with smart defaults
# Usage: `rg "pattern"` - searches files recursively, respects .gitignore
# Auto-pipes through less with `rg()` function in aliases.zsh
export RIPGREP_CONFIG_PATH="${XDG_CONFIG_HOME}/ripgrep/.ripgreprc"
zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='*/rg' nocompile'!'
zi load BurntSushi/ripgrep

# 🌳 ast-grep - AST-based structural code search, lint, and rewriting (Rust, 20+ languages)
# Usage: `ast-grep -p 'console.log($MSG)'` - find code by AST structure, not text
#        `ast-grep -p '$A && $A()' -r '$A?.()' -l ts` - rewrite code structurally
#        `ast-grep scan` - lint a project with custom YAML rules (sgconfig.yml)
# Note: the old `sg` short name is deprecated upstream - use `ast-grep`
# sbin dropped for the same reason as eza above (annex not installed → it silently ate
# the nocompile that followed it). The asset drops both `ast-grep` and `sg` at the plugin
# root, which as'program' already puts on PATH.
zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' nocompile'!'
zi load ast-grep/ast-grep

# 🌱 graft - prebuilt code graph (symbols, file:line spans, call edges) for coding agents
# Usage: `graft init` once per repo, then `graft ask "how does X work" --source`,
#        `graft callers <symbol> --depth all`, `graft skeleton <file>`, `graft map`
# Also serves the same graph over MCP (`graft mcp`), which Claude Code picks up.
#
# npm, not gh-r: upstream ships no release binary — the bin is a node script (dist/cli.js)
# that pulls in ~12 tree-sitter grammars as native addons, so there is nothing to download
# and chmod. as'null' over an empty repo is zinit's documented way to let atclone/atpull
# own an install it has no other opinion about.
#
# --prefix "${ZPFX}" rather than npm's own NPM_CONFIG_PREFIX (~/.local/share/npm) is the
# point of doing this through zi at all: the install lands inside zinit's tree, which is
# already on PATH, and `zi update` owns its lifecycle. Note the two prefixes are BOTH on
# PATH with npm's first — so a stray `npm i -g @nanonets/graft` would shadow this copy
# and win silently. maintain's path-dupe audit is what catches that; don't allowlist it.
#
# run-atpull is load-bearing. The null repo never gets a new commit, so without it atpull
# never fires, and graft would install once and stay frozen at that version forever —
# there is no `ver`/tag for zinit to notice moving.
#
# npm_native_rebuild is load-bearing too (functions/npm-native.zsh). npm 12 blocks install
# scripts by default, so the install alone leaves tree-sitter-kotlin — no linux prebuild,
# it must compile — unbuilt, and graft dies with "No native build was found … abi=…" on
# an unchanged node. The rebuild allows only the grammars' native-build scripts; graft's
# own telemetry postinstall stays blocked. A later node major bump is repaired by
# maintain calling the same function after `mise upgrade` — this atclone ran before it.
#
# Roughly 45 packages, ~35s on a fresh install and the same on every `zi update`; wait'2'
# lucid keeps all of it off the startup path.
#
# Not on Termux: tree-sitter-cli refuses the platform outright ("Cannot install
# tree-sitter-cli for platform android, architecture arm64"), so every `zi update` there
# failed the atpull hook. The same goes for intelephense below.
if [[ "${HOST_OS}" != "termux" ]] && whence -p npm >/dev/null; then
    zi ice wait'2' lucid id-as'graft' as'null' nocompile \
        atclone'npm install --global --prefix "${ZPFX}" @nanonets/graft && npm_native_rebuild "${ZPFX}"' \
        atpull'%atclone' run-atpull
    zi light zdharma-continuum/null
fi

# 🐘 intelephense - PHP language server (LSP) used by coc.nvim / .vim/coc-settings.json
# Usage: launched by the editor as `intelephense --stdio`; nothing to run by hand.
#
# npm, not gh-r: upstream ships it only on npm as a node bin. Same as'null' shape as graft
# above — atclone owns an install zinit has no other opinion about, --prefix "${ZPFX}" lands
# it inside zinit's tree (already on PATH, lifecycle owned by `zi update`), and run-atpull
# reinstalls unconditionally since the null repo never advances a commit to trigger atpull.
#
# Same shadow caveat as graft: a stray `npm i -g intelephense` in ~/.local/share/npm/bin
# sits earlier on PATH and wins silently — maintain's path-dupe audit catches it, so keep
# the global copy uninstalled rather than allowlisting the dupe.
# Not on Termux: its protobufjs postinstall crashes in node's module loader there.
if [[ "${HOST_OS}" != "termux" ]] && whence -p npm >/dev/null; then
    zi ice wait'2' lucid id-as'intelephense' as'null' nocompile \
        atclone'npm install --global --prefix "${ZPFX}" intelephense' \
        atpull'%atclone' run-atpull
    zi light zdharma-continuum/null
fi

# 🦇 Bat - Cat clone with syntax highlighting and git integration
# Usage: Already aliased to `cat` - shows line numbers and syntax colors
# Original cat available as `rcat`
export BAT_THEME="OneHalfDark"
zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' mv"bat* -> bat" pick"bat/bat" nocompile'!'
zi load sharkdp/bat

# 🔍 FD - Simple, fast alternative to `find`
# Usage: `fd pattern` - finds files by name, faster than find
# `fd -e js` - find by extension, `fd -t d` - find directories only
zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' mv"fd* -> fd" pick"fd/fd" nocompile'!'
zi load sharkdp/fd

# 🧼 SD - Intuitive find & replace CLI (better than sed)
# Usage: `sd before after file.txt` - simpler syntax than sed
# `sd '\d+' '[$0]' file.txt` - regex with capture groups
# The release tarball nests the binary in sd-vX.Y.Z-<triple>/, so `pick` is required
# for zinit to find it — without it the plugin installs but `sd` never reaches PATH.
zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='*/sd' nocompile'!'
zi load chmln/sd

# 🧠 JQ - Command-line JSON processor
# Usage: `echo '{"key":"value"}' | jq .key` - extract JSON fields
# Works with jq-zsh-plugin for interactive query building (Alt+J)
# jqlang/jq ships a raw, uncompressed binary (jq-linux-amd64) as its release asset.
# as'program' adds the plugin dir to PATH; mv'jq* -> jq' normalizes the per-arch asset
# name (jq-linux-amd64, jq-macos-arm64, …) to plain `jq`, keeping it arch-agnostic.
# extract'' (empty) suppresses "[ziextract] Error: didn't recognize archive type" —
# gh-r unconditionally runs ziextract unless the extract ice is *set at all*, and this
# asset is a bare binary with nothing to unpack. The mv still runs — but this is NOT
# cosmetic: suppressing ziextract also suppresses the chmod +x it would have done, which
# is what the atclone below exists to replace.
# atclone'chmod +x jq' is load-bearing, not belt-and-braces: ziextract is what normally
# sets the executable bit, and extract'' disables it. A FRESH install still lands 0755,
# but an *update* leaves the re-downloaded binary 0644 and jq silently stops working the
# next time upstream cuts a release. atpull'%atclone' repeats the chmod on every update.
# cloudflared has the same bare-binary shape and survives only because it chmods too.
zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' extract'' mv'jq* -> jq' pick'jq' nocompile'!' \
    atclone'chmod +x jq' atpull'%atclone'
zi load jqlang/jq

# 💥 UP - Interactive pipe builder for shell commands
# Usage: `up` - opens visual editor to build/test pipelines interactively
# Helps construct complex command pipelines with live preview
# akavel/up ships raw per-OS binaries. The Linux asset is named plain `up`; the others
# carry a suffix (up-darwin, up-freebsd, …). So the mv is needed only off Linux — an
# unconditional mv'up* -> up' self-renames on Linux ("mv: 'up' and 'up' are the same
# file"), and narrowing it to mv'up-* -> up' instead warns "mv ice didn't match any
# file" there. Selecting the ice per-OS is the only form that is quiet on both.
# extract'' suppresses the bogus ziextract error, as with jqlang/jq above.
function () {
    if [[ "${OSTYPE}" == darwin* ]]; then
        zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' extract'' mv'up-* -> up' pick'up' nocompile'!'
    else
        zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' extract'' pick'up' nocompile'!'
    fi
    zi load akavel/up
}

# ------------------------------------------------------------------------------
# gh_asset — expand a GitHub release-asset template for the running platform.
#
# WHY: gh-r assets built for `*-unknown-linux-gnu` are compiled against whatever glibc
# the CI runner had, and hard-fail on anything older — on Debian 12 (glibc 2.36) atuin,
# qsv, yazi and gping all died with "libc.so.6: version `GLIBC_2.38' not found". The musl
# builds are statically linked and run on every glibc vintage, which is why they were
# adopted wholesale. But musl's allocator is markedly slower than glibc's under
# allocation-heavy, multithreaded load — precisely the profile of the tools installed
# here — so "musl everywhere" bought portability by taxing every machine, including the
# ones whose glibc was never too old.
#
# So the libc is now chosen PER MACHINE rather than asserted per template: prefer gnu for
# the speed, drop to musl only where the local glibc is too old to run a gnu asset. That
# IS detectable at declaration time — the machine expanding the template is the machine
# that will run the binary — by comparing the local glibc against the newest requirement
# we have actually been bitten by (2.38). What is *not* detectable is the requirement of
# a specific asset, hence a floor rather than an exact answer; ${GH_ASSET_GLIBC_MIN}
# raises it if a future asset demands newer, and ${GH_ASSET_LIBC} forces one outright.
# Both belong in local.zsh (sourced at the top of this file, long before any ice).
#
# Placeholders (upstreams disagree on arch spelling, hence three):
#   {arch}   → x86_64 | aarch64     (atuin, yazi, qsv, doggo, tealdeer)
#   {arch2}  → x86_64 | arm64       (gping)
#   {goarch} → amd64  | arm64       (cloudflared — Go's own GOARCH spelling)
#   {libc}   → gnu    | musl        (atuin, yazi, gping — both variants published)
#   {libc:X} → as {libc}, but aarch64 forced to X (qsv, jnv — see below)
#
# {libc:X} exists because several Rust release matrices publish musl for x86_64 ONLY and
# leave aarch64 Linux on gnu — verified against qsv v22.0.1 and jnv v0.7.1. On aarch64
# there is nothing to choose, so the template names the one build that exists; an old-glibc
# ARM box hits the wall above and nothing selectable here fixes that. Conversely tealdeer
# publishes musl ONLY, so it keeps a literal `musl` — a placeholder would invent an asset.
#
# Takes the Linux template, then the macOS one; macOS falls back to the Linux template
# when omitted. Returns the literal asset name for bpick.
#
#   zi ice from'gh-r' bpick"$(gh_asset 'yazi-{arch}-unknown-linux-{libc}.zip' \
#                                      'yazi-{arch}-apple-darwin.zip')"
#
# Kept as a plain string expander rather than a `zi` wrapper on purpose: zinit's ices are
# global state consumed by the following `zi load`, and zinit-reset exists precisely
# because ices get snapshotted into <plugin>/._zinit/ and replayed forever. Ice
# declarations stay literal and greppable; only the filename is computed.
# ------------------------------------------------------------------------------
# Assigns the answer to ${_gh_asset_libc} rather than printing it, and is primed once in
# the parent shell below. Every gh_asset call site is a `bpick"$(gh_asset …)"` command
# substitution, i.e. a subshell, so a cache filled *inside* gh_asset dies with it — strace
# showed getconf forking once per template. Priming in the parent lets all of them inherit
# one answer; the in-function calls survive only as a fallback for a direct caller.
typeset -g _gh_asset_libc=''

function _gh_asset_resolve_libc() {
    [[ -n "${_gh_asset_libc}" ]] && return
    if [[ -n "${GH_ASSET_LIBC}" ]]; then
        _gh_asset_libc="${GH_ASSET_LIBC}"
        return
    fi
    local ver
    # "glibc 2.39" → 2.39. Falls back to ldd's first line; both come up empty on a musl
    # host (Alpine), which correctly lands on musl.
    ver="${${(z)"$(getconf GNU_LIBC_VERSION 2>/dev/null)"}[2]}"
    [[ -z "${ver}" ]] && ver="${${${(f)"$(ldd --version 2>/dev/null)"}[1]}##* }"
    autoload -Uz is-at-least
    if [[ -n "${ver}" ]] && is-at-least "${GH_ASSET_GLIBC_MIN:-2.38}" "${ver}"; then
        _gh_asset_libc='gnu'
    else
        _gh_asset_libc='musl'
    fi
}

function gh_asset() {
    local tmpl arch arch2 goarch libc arm_libc
    [[ "${OSTYPE}" == darwin* ]] && tmpl="${2:-${1}}" || tmpl="${1}"
    case "${CPUTYPE}" in
        (aarch64|arm64) arch='aarch64' arch2='arm64'  goarch='arm64' ;;
        (*)             arch='x86_64'  arch2='x86_64' goarch='amd64' ;;
    esac
    # Both forms resolve lazily, so a template with no {libc} — every macOS one — forks
    # nothing. {libc:X} pins aarch64 to X, the only build those upstreams publish for it.
    if [[ "${tmpl}" == *'{libc:'*'}'* ]]; then
        arm_libc="${${tmpl#*\{libc:}%%\}*}"
        if [[ "${arch}" == 'aarch64' ]]; then
            libc="${arm_libc}"
        else
            _gh_asset_resolve_libc
            libc="${_gh_asset_libc}"
        fi
        tmpl="${tmpl/\{libc:${arm_libc}\}/${libc}}"
    fi
    if [[ "${tmpl}" == *'{libc}'* ]]; then
        _gh_asset_resolve_libc
        tmpl="${tmpl//\{libc\}/${_gh_asset_libc}}"
    fi
    tmpl="${tmpl//\{arch\}/${arch}}"
    tmpl="${tmpl//\{arch2\}/${arch2}}"
    print -r -- "${tmpl//\{goarch\}/${goarch}}"
}

# One getconf for the whole shell. Skipped on macOS, where no template carries {libc}.
[[ "${OSTYPE}" == linux* ]] && _gh_asset_resolve_libc

# 📊 QSV - Ultra-fast CSV toolkit with Python integration
# Usage: `qsv stats data.csv` - advanced CSV statistics and operations
# More features than xsv: SQL queries, Python expressions, etc.
# The x86_64-gnu archive extracts 7 executables (~983MB): qsv plus dp/lite/mcp/py311-313.
# `pick` only selects what lands on PATH, it does not stop extraction, and
# ziextract additionally parks the previous version in ._backup on every update — which
# is how this one plugin reached 2.2GB. _qsv_prune drops both; atpull repeats it per update.
# The asset embeds the version (qsv-22.0.1-x86_64-unknown-linux-musl.zip), so the
# templates glob it. Two upstream gaps this has to work around, both verified against the
# v22.0.1 asset list: musl is published for x86_64 ONLY, hence {libc} rather than a literal
# (aarch64 Linux resolves to gnu and will hit the same glibc wall on an old ARM distro —
# nothing selectable here fixes that), and the only darwin build is aarch64, so the macOS
# template globs the arch rather than constructing an Intel-Mac name upstream never publishes.
#
# _qsv_prune — keep qsv, qsvmcp and one usable qsvpy; delete the rest. cwd = plugin dir.
#
# Dropped: ._backup, qsvdp (CKAN DataPusher+) and qsvlite (a strict subset of qsv, the xsv
# migration path) — 128MB of variants nothing here invokes. Kept binaries total ~500MB
# against the 983MB the archive extracts, and the 2.2GB this plugin once reached.
#
# WHY qsvmcp: the MCP-optimized build (geocode, mcp, polars, profile, synthesize, to, viz).
# It is NOT a server — it exposes no `mcp` subcommand and shares src/main.rs with qsv. It is
# the trimmed binary an MCP server drives; upstream ships the server itself as the separate
# qsv-mcp-server-<ver>.mcpb bundle. `qsvmcp --update-mcp-skills` writes the skills JSON.
#
# WHY a python binary at all: the plain prebuilt enables every feature EXCEPT python, so
# `qsv py` needs a qsvpy31N. Those are already in the archive — a from-source build with
# --features python is a ~2GB, very long compile for the same bytes, so never do that.
#
# WHY the loader is the oracle: qsvpy31N dynamically links libpython3.N.so.1.0 and, per
# upstream #1451, aborts at exec when that library is absent — even for subcommands that
# never touch Python. That is also why it stays a SEPARATE command and never replaces qsv.
# Nothing static predicts availability well (dathere/qsv#584: a copy next to the binary is
# not found — there is no $ORIGIN rpath; only ldconfig or LD_LIBRARY_PATH counts), so just
# run each candidate newest-first and keep the first that starts. Ubuntu 24.04 has
# libpython3.12 in ldconfig and lands on qsvpy312. Note the interpreter is the linked one,
# NOT whatever `python3` on PATH resolves to (mise ships 3.14 here) — `qsv py` sees 3.12's
# site-packages, or an active venv of the matching version.
#
# WHERE it applies: only x86_64-unknown-linux-gnu and aarch64-apple-darwin ship qsvpy31x.
# The musl and aarch64-linux-gnu archives ship none, so this is a no-op there.
#
# WHEN THE HOST HAS NO MATCHING LIBPYTHON: qsv v22.0.1 ships qsvpy311/312/313 only, and
# Ubuntu 26.04 (resolute) carries python3.14 and nothing else — neither main nor universe
# has a libpython3.11/3.12/3.13 — so every candidate aborted and the prune deleted all
# three. That is not recoverable with apt, and it failed silently while erasing its own
# evidence: afterwards the plugin dir is indistinguishable from a musl host that never
# shipped a qsvpy at all. So _qsv_fetch_python installs the newest CPython qsv actually
# ships a build for, and qsvpy becomes a wrapper rather than a symlink.
#
# WHY mise supplies it: its python-build-standalone tarballs already carry
# lib/libpython3.N.so.1.0 (the distro's -stdlib package does not), and mise is a hard
# dependency here anyway. The interpreter is deliberately NOT pinned in
# config/mise/config.toml — that would install a second python on every machine, including
# the ones whose apt libpython already works, and shift which python3 the shims resolve.
# The consequence is that `mise prune` sees a version no tracked config references and
# reclaims it; maintain::mise_prune protects it by exact tool@version instead. That is also
# why this must never become a `mise use`.
#
# WHAT the wrapper has to set, verified against qsvpy312 + a python-build-standalone 3.12:
# LD_LIBRARY_PATH alone is enough to link AND to import the stdlib — sys.prefix resolves to
# the mise install. PYTHONHOME only silences "Could not find platform dependent libraries
# <exec_prefix>" on stderr. macOS needs DYLD_LIBRARY_PATH and is UNVERIFIED here (SIP
# strips DYLD_* for hardened-runtime binaries), which is why the wrapper is smoke-tested
# after it is written and removed again if it cannot start.

# Ensures a CPython ${1} (e.g. 3.13) exists and prints its prefix. Idempotent: an existing
# install short-circuits before any network call, so atpull does not re-download on every
# plugin update. The prefix is baked into the wrapper, so a later patch bump would strand
# it — harmless, because atpull rewrites the wrapper and the smoke test below catches it.
function _qsv_fetch_python() {
    local ver="${1}" prefix
    (( $+commands[mise] )) || { print -u2 -- "qsv: mise not found; cannot supply libpython${ver}"; return 1; }
    prefix="$(mise where "python@${ver}" 2>/dev/null)"
    [[ -d "${prefix}" ]] && { print -r -- "${prefix}"; return 0; }
    print -u2 -- "qsv: no system libpython${ver}; installing python@${ver} via mise…"
    mise install "python@${ver}" >&2 || return 1
    prefix="$(mise where "python@${ver}" 2>/dev/null)"
    [[ -d "${prefix}" ]] || return 1
    print -r -- "${prefix}"
}

# Writes the qsvpy launcher: ${1} is the real binary, ${2} the interpreter prefix.
function _qsv_write_wrapper() {
    local bin="${1}" prefix="${2}" var='LD_LIBRARY_PATH'
    [[ "${OSTYPE}" == darwin* ]] && var='DYLD_LIBRARY_PATH'
    {
        print -r -- '#!/bin/sh'
        print -r -- '# Generated by _qsv_prune (config/zsh/.zshrc) — every zi update rewrites it.'
        print -r -- "PYTHONHOME='${prefix}'; export PYTHONHOME"
        print -r -- "${var}='${prefix}/lib'\${${var}:+:\$${var}}; export ${var}"
        print -r -- "exec '${PWD}/${bin}' \"\$@\""
    } > qsvpy
    chmod +x -- qsvpy
}

function _qsv_prune() {
    local f py prefix
    local -a keep=(qsv qsvmcp) cands
    rm -rf ._backup
    # Newest first; the first that starts is the one whose libpython this host resolves.
    cands=(qsvpy3<->(NOn))
    for f in "${cands[@]}"; do
        chmod +x -- "${f}"
        ./"${f}" --version >/dev/null 2>&1 && { py="${f}"; break; }
    done
    # Nothing on this host links: keep the newest build and bring it an interpreter.
    if [[ -z "${py}" && -n "${cands[1]}" ]]; then
        prefix="$(_qsv_fetch_python "3.${cands[1]#qsvpy3}")" && py="${cands[1]}"
    fi
    [[ -n "${py}" ]] && keep+=("${py}")
    # Runs before the relink, so the previous version's qsvpy is cleared first.
    for f in qsv[a-z]*(N); do
        (( ${keep[(Ie)${f}]} )) || rm -rf -- "${f}"
    done
    if [[ -n "${py}" && -n "${prefix}" ]]; then
        _qsv_write_wrapper "${py}" "${prefix}"
        ./qsvpy --version >/dev/null 2>&1 || {
            print -u2 -- "qsv: ${py} still cannot load libpython from ${prefix}; dropping the wrapper"
            rm -f -- qsvpy
        }
    elif [[ -n "${py}" ]]; then
        ln -sfn -- "${py}" qsvpy
    else
        (( ${#cands} )) && print -u2 -- "qsv: no usable interpreter for ${cands[*]}; 'qsv py' unavailable"
    fi
    return 0
}

# 🧠 Atuin - Magical shell history with sync, stats, and better search
# Usage: Ctrl+R for powerful history search, `atuin stats` for analytics
# Stores full context (directory, duration, exit code) and syncs across machines
# The template names the file exactly so it can't match the atuin-server-* assets that
# ship in the same release.
zi ice if'[[ ${HOST_OS} != termux ]]' as"command" from"gh-r" mv"atuin*/atuin -> atuin" \
    bpick"$(gh_asset 'atuin-{arch}-unknown-linux-{libc}.tar.gz' 'atuin-{arch}-apple-darwin.tar.gz')" \
    atclone"./atuin init zsh > init.zsh; ./atuin gen-completions --shell zsh > _atuin" \
    atpull"%atclone" src"init.zsh"
zi light atuinsh/atuin

# 🎨 Delta - Better git diffs with syntax highlighting
zi ice if'[[ ${HOST_OS} != termux ]]' wait'0' lucid from'gh-r' as'command' pick='*/delta' nocompile='!'
zi load dandavison/delta

# These are all wait'2' tools. On WSL even registering them costs time, so
# queue them once ZLE has drawn the first prompt. Keep the synchronous path
# for zsh -ic (in particular, zinit-reset's scheduler burst) and other hosts.
function _register_cli_tools() {
    if [[ -n "$1" ]]; then
        local fd=$1
        zle -F "$fd"
        exec {fd}<&-
    fi
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' pick'qsv' nocompile'!' \
        atclone'_qsv_prune' atpull'%atclone' \
        bpick"$(gh_asset 'qsv-*-{arch}-unknown-linux-{libc:gnu}.zip' 'qsv-*-apple-darwin.zip')"
    zi load dathere/qsv

# 🗂️ Yazi - blazing fast terminal file manager
# bpick names the .zip explicitly so it can't match the .deb shipped alongside it.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' pick'*/yazi' nocompile'!' \
        bpick"$(gh_asset 'yazi-{arch}-unknown-linux-{libc}.zip' 'yazi-{arch}-apple-darwin.zip')"
    zi load sxyazi/yazi

# ==============================================================================
# ADDITIONAL MODERN CLI TOOLS
# ==============================================================================

# 🔍 GitHub CLI - Essential for git-heavy workflow
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='*/bin/gh' nocompile'!'
    zi load cli/cli

# 📊 Bottom - Modern system monitor
# pick'btm', not '*/btm': this asset extracts FLAT (btm + completion/ at the plugin root),
# so the subdirectory glob matched nothing and the pick was a dead no-op. Harmless only
# because as'command' puts the dir on PATH regardless. `zi-audit` flags this as
# pick-no-match, which is also the alarm if upstream ever changes the layout back.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='btm' nocompile='!'
    zi load ClementTsang/bottom

# ⚡ Hyperfine - Command benchmarking
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='*/hyperfine' nocompile='!'
    zi load sharkdp/hyperfine

# 🧼 Dust - Fast Rust-based alternative to du
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='*/dust' nocompile='!'
    zi load bootandy/dust

# 📁 Duf - Modern df alternative
# pick'duf', not '*/duf' — extracts flat (duf + duf.1 at the root); see btm above.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='duf' nocompile='!'
    zi load muesli/duf

# 💽 Diskwatch - read-only disk diagnostics TUI (devices, volumes, filesystems, IO,
# SMART, hot files, insights across 8 tabs). Complements dust/duf: those answer
# "what is eating the space", this answers "what is the hardware actually doing".
# Usage: `diskwatch`; 1-8 switch tabs. No system deps on Linux; `smartmontools`
# (smartctl) is optional and unlocks the full SMART attribute table instead of the
# bare verified/failing flag.
#
# The asset names carry NO version and NO wildcard is safe here: upstream publishes
# both diskwatch-linux-{arch}.tar.gz (glibc) and diskwatch-linux-{arch}-static.tar.gz
# (musl), so the plain name is a strict PREFIX of the static one and any trailing *
# would match two assets. Both templates below are therefore literal and exact.
#
# -static (musl) on Linux for the glibc reason documented on atuin above, and here it
# is strictly better than elsewhere: these are genuinely statically linked (`file` says
# "statically linked"), so there is no loader to trip over on an old Debian at all.
# Unlike qsv/jnv, upstream ships musl for BOTH x86_64 and aarch64, so there is no libc
# choice left to make and no {libc} placeholder — the suffix is a literal.
# (An armv5te asset also exists, for Marvell Kirkwood NAS boxes. gh_asset maps only
# aarch64 vs everything-else, so it is unreachable from here — irrelevant for this
# fleet, and a real armel host would need its own branch, not a template tweak.)
#
# The tarball extracts FLAT to a single file named after the asset — not `diskwatch`
# — so it needs the mv normalize + bare pick that tealdeer uses. The anon function is
# akavel/up's pattern and exists to expand the platform name ONCE: bpick and mv both
# need it, and two `$(gh_asset …)` command substitutions would be two forks on every
# shell start for one identical answer. Exact `mv` source rather than a glob so it
# cannot also grab the .tar.gz if a future zinit stops deleting the archive.
    function () {
        local base="$(gh_asset 'diskwatch-linux-{arch}-static' 'diskwatch-macos-{arch}')"
        zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' nocompile'!' \
            bpick"${base}.tar.gz" mv"${base} -> diskwatch" pick'diskwatch'
        zi load matthart1983/diskwatch
    }

# 🐶 Doggo - Modern dig alternative with better output
# v1.2.0 renamed its release assets (doggo_1.1.7_Linux_x86_64.tar.gz ->
# doggo-linux-x86_64.tar.gz). zinit's auto-detection still infers the old capitalized
# form and errors with "bpick ice found no release assets", so pin bpick explicitly.
# Go binary, so there's no libc variant to choose — only os/arch.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='doggo' nocompile='!' \
        bpick"$(gh_asset 'doggo-linux-{arch}.tar.gz' 'doggo-darwin-{arch}.tar.gz')"
    zi load mr-karan/doggo

# ☁️ Cloudflared - Cloudflare Tunnel client
# Usage: `cloudflared tunnel --url http://localhost:3000` - publish a local port
# Cloudflare spells arch the Go way (amd64, not x86_64), hence {goarch}. The two
# platforms ship different shapes: Linux publishes a bare, unversioned binary named
# cloudflared-linux-amd64, while macOS ships a .tgz that extracts to plain
# `cloudflared`. So the rename is scoped to the Linux name — on macOS the glob simply
# finds nothing to move and `pick` takes the extracted binary as-is.
#
# On Linux this prints "[ziextract] Error: didn't recognize archive type of
# cloudflared-linux-amd64 (no extraction has been done)" on install/update. It is
# cosmetic and expected — the asset is a bare ELF, not an archive. No ice suppresses
# it: zinit sets that warning whenever no extractor matches (zinit-install.zsh:1756),
# and --norm/extract'-' only govern whether the source file is deleted afterwards.
# The mv, chmod and pick all still run, which is why the binary works regardless.
#
# rm -rf ._backup for the reason documented on qsv above: zinit parks the previous
# version there on every update, and this is a 39MB binary.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' pick'cloudflared' nocompile'!' \
        bpick"$(gh_asset 'cloudflared-linux-{goarch}' 'cloudflared-darwin-{goarch}.tgz')" \
        mv'cloudflared-linux-* -> cloudflared' \
        atclone'rm -rf ._backup; chmod +x cloudflared' atpull'%atclone'
    zi load cloudflare/cloudflared

# 🦎 Lazygit - TUI for git
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='lazygit' nocompile='!'
    zi load jesseduffield/lazygit

# 🐳 Lazydocker - TUI for docker
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='lazydocker' nocompile='!'
    zi load jesseduffield/lazydocker

# 🔧 Procs - Modern ps alternative
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='procs' nocompile='!'
    zi load dalance/procs

# 🔌 Portop - htop-style TUI for ports: what's bound, and which process/unit/container
# Usage: `portop` (TUI), `portop 8080` / `portop redis` (pre-filtered), `portop --json`
#        to pipe a snapshot into jq. `portop --save-baseline` then `--diff` exits 3 on
#        drift, so a cron job can page you the moment an unexpected port starts listening.
# Config lives at ~/.config/portop/config.yml — portop's own XDG default, written by its
# settings screen (`,`), so nothing here needs to point it anywhere.
#
# Linux-only by construction, not by packaging: portop parses /proc/net/{tcp,udp,...}
# directly, so upstream builds `goos: [linux]` ONLY (.goreleaser.yaml) and its install.sh
# hard-fails on Darwin. Unguarded, this would hand every macOS shell a gh-r "no asset
# found" on each start, so the whole declaration sits inside the if — which zi-audit
# reports as conditional-absent rather than drift (same shape as zsh-syntax-highlighting).
#
# bpick is pinned for two reasons, both verified against the v0.0.5 asset list. The
# release ships portop_<ver>_linux_<arch>.deb beside the tarball — identical prefix — so
# the pattern must end in .tar.gz or zinit can drop a Debian package onto PATH. And
# goreleaser spells arch the Go way (amd64/arm64, not x86_64), hence {goarch}; the
# version sits inside the asset name, hence the glob. Go binary, so there is no libc
# variant to choose. The tarball extracts FLAT (portop + README.md + LICENSE at the
# root), so pick'portop', not '*/portop' — same layout as btm and duf above.
    if [[ "${OSTYPE}" == linux* ]]; then
        zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick='portop' nocompile='!' \
            bpick"$(gh_asset 'portop_*_linux_{goarch}.tar.gz')"
        zi load padovanl/portop
    fi

# 🧬 Kernwatch - Linux kernel observability TUI: CPU contention, scheduling, memory
# pressure, block IO, IRQs, cgroups, modules and eBPF across 14 connected views,
# with CPU stack profiling (F), baselines and flame-graph export.
# Usage: `kernwatch --view dense` (live counters, no privileges needed),
#        `kernwatch --demo-tour` (synthetic guided tour, touches nothing).
#        `--trace` runs a bounded 30s BPF capture and DOES need kernel permissions —
#        and sudo's secure_path will not see a zinit-installed binary, so that is
#        `sudo "$(command -v kernwatch)" --trace`, not a bare `sudo kernwatch`.
# Note it has no --version flag; --help is the version banner.
#
# Linux-only, and more deliberately than portop: upstream REMOVED the macOS/Windows
# demo/replay viewers in 0.3.0 because they collected no kernel telemetry, so the
# release matrix is four Linux targets and nothing else. Same guard, same reason —
# zi-audit reads the `if` as conditional-absent rather than drift.
#
# bpick has TWO ways to go wrong here, so it is exact on both counts (verified against
# the v0.4.1 asset list):
#   1. Same prefix trap as diskwatch — kernwatch-linux-{arch}.tar.gz (glibc) sits beside
#      kernwatch-linux-{arch}-static.tar.gz (musl), so the plain name is a strict prefix.
#   2. The publish step uploads `./*.tar.gz ./*.sha256 SHA256SUMS`, so every archive has
#      a real .sha256 sidecar asset. A trailing * after .tar.gz — the form upstream's own
#      README uses for `gh release download` — would match the checksum file too.
# -static (musl) for the glibc reason on atuin; upstream ships it for both arches, so
# there is no {libc} choice to make and the suffix is a literal.
#
# The archive holds the binary named after the asset, plus LICENSE, README.md,
# licenses/ and bpf-provenance.json — so, like diskwatch, it needs the mv normalize
# and a bare pick, with the anon function expanding the platform name once for both.
# Nothing else has to be installed alongside: the BPF object is baked into the binary
# at compile time (aya::include_bytes_aligned! in src/probes.rs), not loaded from disk.
    if [[ "${OSTYPE}" == linux* ]]; then
        function () {
            local base="$(gh_asset 'kernwatch-linux-{arch}-static')"
            zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' nocompile'!' \
                bpick"${base}.tar.gz" mv"${base} -> kernwatch" pick'kernwatch'
            zi load matthart1983/kernwatch
        }
    fi

# 📚 Tealdeer - fast tldr client (community usage examples for CLI commands)
# Usage: `tldr tar` shows worked examples; `tldr --update` refreshes the page cache
# Ships a raw per-arch binary (tealdeer-linux-x86_64-musl, no archive): extract''
# suppresses the bogus ziextract error (same as jq above) and mv normalizes to `tldr`.
# The extension-less names have no wildcard, so bpick can't also grab the .sha256.
# Literal `musl`, not {libc}: upstream publishes no gnu Linux build at all (v1.9.0), so
# there is no choice to make and a placeholder would only invent a nonexistent asset.
# Harmless — tldr shells out to a cache lookup, nothing musl's allocator can slow down.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' extract'' mv'tealdeer* -> tldr' \
        bpick"$(gh_asset 'tealdeer-linux-{arch}-musl' 'tealdeer-macos-{arch}')" \
        pick'tldr' nocompile'!'
    zi load tealdeer-rs/tealdeer

# 🌐 xh - HTTPie-style HTTP client in Rust; http() in aliases.zsh prefers it
# Usage: `xh :3000/api/users name=alice` POSTs JSON; `xh -d example.com/file.zip` downloads
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'*/xh' nocompile'!'
    zi load ducaale/xh

# 🔎 jless - interactive JSON viewer/pager
# Usage: `jless data.json` or `curl -s api | jless`; hjkl/arrows navigate, / searches
# The zip holds the binary at its root, so a bare pick suffices.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'jless' nocompile'!'
    zi load PaulJuliusMartinez/jless

# 🧭 jnv - interactive jq playground (live filter over a JSON document)
# Usage: `jnv data.json` or `curl -s api | jnv`; type a jq filter, see results live
# bpick avoids dist-manifest.json/installer assets; tar.xz nests jnv-<triple>/jnv.
# Same libc split as qsv (verified against v0.7.1): musl for x86_64, gnu for aarch64 Linux.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'*/jnv' nocompile'!' \
        bpick"$(gh_asset 'jnv-{arch}-unknown-linux-{libc:gnu}.tar.xz' 'jnv-{arch}-apple-darwin.tar.xz')"
    zi load ynqa/jnv

# 📦 Ouch - universal (de)compressor; extract() in aliases.zsh prefers it
# Usage: `ouch d file.tar.zst` extracts, `ouch c dir out.tar.gz` compresses,
#        `ouch l archive.zip` lists contents
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'*/ouch' nocompile'!'
    zi load ouch-org/ouch

# 🦇 bat-extras - batman/batgrep/batdiff/batwatch built on bat
# Usage: `batman ls` (man pages via bat), `batgrep pattern` (ripgrep + bat preview),
#        `batdiff` (git diff via bat/delta)
# The release zip ships every script in bin/; pick'bin/batman' puts bin/ on PATH and
# the atclone chmod makes the sibling scripts executable too.
    zi ice wait'2' lucid from'gh-r' as'program' pick'bin/batman' \
        atclone'chmod +x bin/*' atpull'%atclone' nocompile'!'
    zi load eth-p/bat-extras

# 📈 Gping - ping with a live latency graph; ping() in aliases.zsh prefers it
# Usage: `gping example.com cloudflare.com` graphs both hosts side by side
# Assets are named gping-Linux-musl-x86_64.tar.gz / gping-macOS-arm64.tar.gz (capitalized
# OS); zinit can't infer them, so pin bpick. musl over gnu for the glibc reason in atuin.
# The only upstream here that spells arm64 rather than aarch64, hence {arch2}.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'gping' nocompile'!' \
        bpick"$(gh_asset 'gping-Linux-{libc}-{arch2}.tar.gz' 'gping-macOS-{arch2}.tar.gz')"
    zi load orf/gping

# 🔍 ripgrep-all (rga) - rg across PDFs, sqlite, zip, docx, subtitles; rga() in
# aliases.zsh falls back to plain rg when this isn't installed yet
# Usage: `rga "invoice 2024" ~/Documents`; `rga --rg-help` for rg passthrough flags
# The tarball nests rga + its required rga-preproc helper in a versioned dir; pick
# puts that dir on PATH so both resolve.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'program' pick'*/rga' nocompile'!'
    zi load phiresky/ripgrep-all

# 🔢 Hexyl - hex viewer with colored output; xxd() in aliases.zsh prefers it
# Usage: `hexyl file.bin | head`, `hexyl -n 128 file` for just the first 128 bytes
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'*/hexyl' nocompile'!'
    zi load sharkdp/hexyl

# 🧩 Grex - build a regex from example strings (pemistahl/grex)
# Usage: `grex 2026-08-05 2025-12-31` → a pattern matching both; add more examples
#        to generalize it
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'grex' nocompile'!'
    zi load pemistahl/grex

# 🎨 Pastel - generate, convert, and inspect terminal colors (sharkdp)
# Usage: `pastel color ff8800`, `pastel distinct 5`, `pastel gradient red blue`
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'*/pastel' nocompile'!'
    zi load sharkdp/pastel

# 🔤 txc - offline text utilities: 143 operations (encode, hash, case, convert,
# inspect, generate) as args, over a pipe, or in a full-screen TUI. The point is
# that nothing leaves the machine — it replaces the "paste into an online base64/
# JWT/hash tool" habit, which is how secrets end up in someone's server log.
# Usage: `txc url-encode "a b"`, `echo x | txc ue`, `txc snake foo | txc upper`,
#        bare `txc` opens the TUI (ctrl+y copies, ctrl+p chains output into input).
#
# Two arch-spelling gotchas in ONE release, which is why both gh_asset templates
# are needed and why they differ (verified against the v0.4.1 asset list):
#   Linux slugs say aarch64  -> txc-0.4.1-linux-aarch64.tar.gz   ({arch})
#   macOS slugs say arm64    -> txc-0.4.1-macos-arm64.tar.gz     ({arch2})
# txc-0.4.1-macos-aarch64.tar.gz is a 404; this is the one upstream in here that
# spells it differently per OS, so {arch2} is NOT usable for both (cf. gping,
# which says arm64 on both sides).
#
# Linux is musl-ONLY — upstream publishes no gnu tarball at all, so there is no
# {libc} choice to make and nothing to resolve, same as tealdeer. The release also
# carries .deb, .rpm and Windows .zip archives; ending the glob at .tar.gz is what
# keeps those out. The version is in the name, hence the leading glob, and the
# tarball nests everything under txc-<ver>-<slug>/, hence pick'*/txc'.
#
# The shipped zsh completion is copied to the plugin root so zinit installs it.
# Copying rather than running `txc completions zsh` (atuin's approach) is safe
# here because upstream's release workflow regenerates all five completions and
# fails the build on `git diff --exit-code completions/` — a stale one cannot
# reach a release. It is a 216K file for 143 subcommands; that cost is paid by
# compinit, not by startup, since wait'2' loads it well after the first prompt.
# The `*/` glob matches only the current version dir: zinit parks the previous one
# under ._backup, and a leading dot is not matched by a bare *.
    zi ice if'[[ ${HOST_OS} != termux ]]' wait'2' lucid from'gh-r' as'command' pick'*/txc' nocompile'!' \
        bpick"$(gh_asset 'txc-*-linux-{arch}.tar.gz' 'txc-*-macos-{arch2}.tar.gz')" \
        atclone'cp -- */completions/_txc _txc' atpull'%atclone'
    zi load vorjdux/txc
}

# SHIN_STDIN is off while sourcing .zshrc and instant prompt redirects stdin.
if [[ $HOST_OS == wsl && -o zle && -z $ZSH_EXECUTION_STRING && -z $ZSH_SCRIPT ]]; then
    # /dev/null is immediately readable. The handler closes it on the first event.
    exec {_cli_fd}</dev/null
    zle -F "$_cli_fd" _register_cli_tools
    unset _cli_fd
else
    _register_cli_tools
fi

# ==============================================================================
# GIT ENHANCEMENTS
# ==============================================================================

# 🧠 Forgit - Interactive git operations with FZF
# Usage: `git log` aliased to `gl` - interactive commit browser
# `gd` - interactive diff, `ga` - interactive add, `glo` - interactive log
export forgit_log=gl
export FORGIT_DIFF_GIT_OPTS="-w --ignore-blank-lines"
# branch'main' dropped — see the note above fzf-tab-source.
zi ice lucid wait'0' depth'1'
zi light wfxr/forgit

# 🌐 Git-Open - Open current repo in browser (GitHub/GitLab/Bitbucket)
# Usage: `git open` - opens repo URL in browser
# `git open --issue` - opens issues page
zi ice wait'2' lucid depth'1'
zi light paulirish/git-open

# 🛠️ Git-Extras - Collection of 60+ git utilities
# Usage: `git summary` - repo summary, `git effort` - show file activity
# `git changelog` - generate changelog, `git ignore` - add to .gitignore
# Full list: https://github.com/tj/git-extras/blob/master/Commands.md
# SKIP_CONFLICT_CHECK is load-bearing: the Makefile's install target diffs the command
# list against `git config --get-regexp alias.*` and runs `read -p "… still install it?
# [y/n]"` for every collision. Our tracked git/aliases.gitconfig defines `undo` and
# `sync`, both of which are also git-extras commands, so it always prompts — and zinit
# runs make with output redirected to /dev/null, making the prompt invisible. The
# install then blocks on stdin forever. It only appears to work on a machine where
# stdin is not a tty (read hits EOF immediately).
#
# atclone rather than make'…': zinit's make ice always fires a bare default-target
# build FIRST, without the ice's arguments. git-extras' Makefile uses `PREFIX ?=`, which
# zinit's `grep -w "PREFIX ="` misses, so that first pass keeps PREFIX=/usr/local and
# dies with "Build returned 2" on permissions. One explicit atclone avoids both.
# (Installing git-sync/git-undo is harmless: `git undo` still resolves the alias first.)
zi ice wait'2' lucid depth'1' as'program' pick'$ZPFX/bin/git-*' nocompile \
    atclone'make PREFIX=$ZPFX SKIP_CONFLICT_CHECK=yes install' atpull'%atclone'
zi light tj/git-extras

# ==============================================================================
# NODE & LANGUAGE ENVIRONMENTS
# ==============================================================================

# 🎨 Laravel Artisan Completion - Smart completions for Laravel Artisan
# Usage: `php artisan <TAB>` - shows available artisan commands
# Works with Docker alias `pa` as well
zi ice wait'2' lucid depth'1'
zi light jessarcher/zsh-artisan

# # 🎼 Composer Completion - Tab completion for Composer commands
# # Usage: `composer <TAB>` - shows composer commands and package names
# zi ice wait'2' lucid depth'1' as'completion'
# zi snippet https://github.com/composer/composer/blob/main/res/composer-completion.zsh

# ==============================================================================
# OMZ SNIPPETS (Useful one-liners from Oh-My-Zsh)
# ==============================================================================

zi ice wait'1' lucid blockf
zi snippet OMZP::sudo             # Usage: Press ESC twice to prefix previous command with sudo
zi snippet OMZP::copyfile         # Usage: `copyfile file.txt` - copies file contents to clipboard
zi snippet OMZP::dirhistory       # Usage: Alt+Left/Right arrows to navigate directory history
fi # Zinit
if (( ${+_interop_dirs} )); then
    path+=( "${_interop_dirs[@]}" )
    unset _interop_dirs
fi

#=======================================================================================
# Autocompletion
#=======================================================================================
(( $+functions[_startup_stage] )) && _startup_stage Plugins

# 🔁 Completion system handled by ZINIT
autoload -Uz colors && colors

#Calculator: zcalc
autoload -Uz zcalc

# 📦 Enable zmv for wildcard-based file renaming (e.g., zmv '*.txt' 'prefix_#1.txt')
autoload -Uz zmv

# ==============================================================================
# Custom Application Settings
# ==============================================================================

# Auto-start Docker on WSL if not running (skip on SSH sessions)
# Attempted once per boot: /run/user/${UID} is a tmpfs wiped on reboot, so the flag
# file self-resets. This removes a systemctl+sudo spawn from every later shell.
#
# DISABLED BY DEFAULT: on a 16GB host the WSL VM was exhausting RAM+swap and getting
# hard power-cycled by WSL (reboot(RB_POWER_OFF)); an idle Docker stack was a large
# share of that footprint. Start it on demand with `sudo systemctl start docker`,
# or opt back in to autostart by exporting DOCKER_AUTOSTART=1 in zsh/local.zsh.
if [[ "${DOCKER_AUTOSTART:-0}" == "1" && "${HOST_OS}" == "wsl" && -z "${SSH_TTY:-}" ]] && whence -p systemctl >/dev/null; then
    typeset _docker_flag="/run/user/${UID}/.docker-autostart-attempted"
    if [[ ! -e "${_docker_flag}" ]] && : >| "${_docker_flag}" 2>/dev/null; then
        if ! systemctl is-active --quiet docker 2>/dev/null; then
            # Start Docker without password prompt (requires sudoers NOPASSWD for systemctl)
            # stderr, not stdout: startup output would trigger p10k instant-prompt warnings
            sudo -n systemctl start docker 2>/dev/null && print -ru2 -- "✓ Docker started" || true
        fi
    fi
    unset _docker_flag
fi

# 🗂️ broot (directory visualizer)
source_if_exists "${XDG_CONFIG_HOME}/broot/launcher/bash/br"

# 🎨 Powerlevel10k theme config
source_if_exists "${ZDOTDIR}/.p10k.zsh"

# 🦀 Rust environment variables
# NOTE: Removed - already handled by add_to_path_if_exists "${CARGO_HOME}/bin" at line 113
# source_if_exists "${CARGO_HOME}/env"

# ⚡️ Envman – environment loader
# NOTE: Commented out - envman not installed
# source_if_exists "${XDG_CONFIG_HOME}/envman/load.sh"

# 🧅 Bun – Fast JavaScript runtime and package manager
# install.sh handles first-time installation, including on machines with no Bun yet.
source_if_exists "${BUN_INSTALL}/_bun"

# 🐱 Kitty terminal config + completions
if whence -p kitty >/dev/null; then
    export KITTY_CONFIG_DIRECTORY="${XDG_CONFIG_HOME}/kitty"

    _cached_tool_init kitty + complete setup zsh && eval "$_tool_init"
fi

# 🧬 direnv – per-project environment management
# if (( $+commands[direnv] )); then
#  eval "$(direnv hook zsh)"
# fi

# Note: Most tool completions are now provided automatically via zinit or tool packages
# If you need manual completions for doctl, rustup, bat, fd, or rg, see git history

# VSCode Integration
# Cache the integration path: `code --locate-shell-integration-path` spawns the
# Windows Code.exe shim on WSL (~hundreds of ms) on every VSCode terminal startup.
if [[ $TERM_PROGRAM == vscode ]] && _cached_tool_init code --locate-shell-integration-path zsh; then
    source_if_exists "$_tool_init"
fi
unset _tool_init

#[ ! -f "$HOME/.x-cmd.root/X" ] || . "$HOME/.x-cmd.root/X" # boot up x-cmd.

# ==============================================================================
# mise - version manager for Node.js
# ==============================================================================
# Not on Termux: node/python come from `pkg` there, most of mise/config.toml has no bionic
# build (npm@latest fails to even resolve, and mise re-warns on every prompt), and the
# activate hook would shadow the working pkg binaries with shims that cannot run.
(( $+functions[_startup_stage] )) && _startup_stage ThemeAndTools
if [[ "${HOST_OS}" != "termux" ]] && whence -p mise >/dev/null; then
    eval "$(mise activate zsh)"

    # `mise activate` applies its PATH here at load, but zinit's turbo gh-r plugins prepend
    # their bin dirs later — shadowing mise-managed tools and triggering mise's "tool paths are
    # not first in PATH" warning. Re-float mise's install dirs to the front. It is a cheap array
    # reorder: `(M)…:#pat` keeps only the mise dirs (order preserved), the plain `:#pat` keeps
    # everything else, typeset -U (see .zshenv) dedups; the intentional non-mise order from
    # .zshenv is left untouched.
    #
    # Hook BOTH precmd and preexec. precmd keeps prompts correct — but turbo plugins with a wait
    # (e.g. zoxide at wait'1') load via `sched`, a TIMER that fires ~1s into an idle prompt,
    # AFTER the last precmd. A precmd-only hook can't re-float before a command that runs in that
    # window, so `mise doctor` there still saw the stale order (the lone remaining warning).
    # preexec runs immediately before every command line, so any command — `mise doctor`
    # included — sees mise first even right after a plugin sched-loads.
    #
    # An ACTIVE VIRTUALENV outranks mise. mise pins `python = "latest"`, so its
    # installs/python/*/bin is one of the dirs re-floated above — which buried the
    # `.venv/bin` that `source .venv/bin/activate` had just put first, on the very
    # next command line. The venv looked active (VIRTUAL_ENV set, prompt segment
    # showing) while `python` was mise's 3.14 and every package in the venv came back
    # ModuleNotFoundError. Re-float VIRTUAL_ENV/bin last so it lands ahead of mise;
    # with no venv active this is a no-op and mise still wins.
    autoload -Uz add-zsh-hook
    function _mise_keep_path_first() {
        path=("${(@M)path:#*/mise/installs/*}" "${(@)path:#*/mise/installs/*}")
        [[ -n "${VIRTUAL_ENV}" ]] && path=("${VIRTUAL_ENV}/bin" "${(@)path:#${VIRTUAL_ENV}/bin}")
    }
    add-zsh-hook precmd  _mise_keep_path_first
    add-zsh-hook preexec _mise_keep_path_first
fi
(( $+functions[_startup_stage] )) && _startup_stage Mise

#=======================================================================================
# Source aliases and functions
#=======================================================================================
# Load AFTER sourcing other files because some export path may not be defined
source_if_exists "${ZDOTDIR}/aliases.zsh"
# Source all function files
for _fn_file in "${ZDOTDIR}/functions/"*.zsh(N); do
	source "${_fn_file}"
done
unset _fn_file
source_if_exists "${ZDOTDIR}/hooks.zsh"
[[ "${HOST_OS}" == "termux" ]] && source_if_exists "${ZDOTDIR}/termux.zsh"

# Compile configuration files for faster loading
function compile_if_needed() {
    local source_file="${1}"
    [[ -f $source_file && -w ${source_file:h} ]] || return 0
    [[ "${source_file}" -nt "${source_file}.zwc" ]] && zcompile "${source_file}"
    # Always succeed: this runs last in .zshrc, and a leftover non-zero status here
    # would surface as an error indicator ($?) on the very first prompt.
    return 0
}

compile_if_needed "${ZDOTDIR}/.zshenv"
compile_if_needed "${ZDOTDIR}/.zshrc"
compile_if_needed "${ZDOTDIR}/aliases.zsh"
compile_if_needed "${ZDOTDIR}/hooks.zsh"
[[ "${HOST_OS}" == "termux" ]] && compile_if_needed "${ZDOTDIR}/termux.zsh"
compile_if_needed "${ZDOTDIR}/.p10k.zsh"
compile_if_needed "${ZDOTDIR}/local.zsh"

# On WSL the turbo queue can take several seconds to reach gh, yazi, etc.
# Expose already-installed release binaries from the first command. Only
# accept literal paths and the single leading wildcard used for versioned
# archives. Never evaluate plugin metadata as shell input.
if [[ $HOST_OS == wsl && -n ${ZINIT[PLUGINS_DIR]} ]]; then
    function () {
        local meta pick dir
        local -a bins
        for meta in "${ZINIT[PLUGINS_DIR]}"/*/._zinit(N/); do
            [[ -s $meta/wait && -f $meta/from && -f $meta/as ]] || continue
            [[ $(<"$meta/from") == gh-r && $(<"$meta/as") == command ]] || continue
            dir=${meta:h}
            if [[ -s $meta/pick ]]; then
                pick=$(<"$meta/pick")
                [[ $pick != /* && $pick != *..* ]] || continue
                if [[ $pick == '*/'* ]]; then
                    bins+=( "$dir"/*/"${pick#*/}"(N-.x:h) )
                else
                    bins+=( "$dir/$pick"(N-.x:h) )
                fi
            else
                bins+=( "$dir" )
            fi
        done
        path+=( "${bins[@]}" )
    }
fi

if (( $+functions[_startup_stage] )); then
    _startup_stage AliasesAndHooks
    DotfilesStartupMs+=( "ZshrcTotal $(( int(1000 * (_startup_mark - _startup_begin)) ))" )
    if [[ -o zle && -z $ZSH_EXECUTION_STRING && -z $ZSH_SCRIPT ]]; then
        autoload -Uz add-zle-hook-widget
        function _startup_first_prompt() {
            _startup_stage FirstPrompt
            add-zle-hook-widget -d line-init _startup_first_prompt
            unfunction _startup_stage _startup_first_prompt
            unset _startup_begin _startup_mark
        }
        add-zle-hook-widget line-init _startup_first_prompt
    fi
fi
