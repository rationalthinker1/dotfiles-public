#!/usr/bin/env zsh
# ==============================================================================
# devbox/migrate/wsl-export.zsh — move a WSL dev setup onto the Windows DEVBOX_HOME
#
# Run INSIDE WSL, after devbox/windows/setup.ps1 has created the Dev Drive. Copies:
#
#   projects   ~/Projects/<name>  → $DEVBOX_HOME/Projects/<name>
#              Working trees as they are — uncommitted work, stashes, untracked .env files —
#              minus rebuildable dependency dirs (node_modules, vendor, …).
#   config     ~/.config/claude, ~/.config/codex → $DEVBOX_HOME/.config/…
#   volumes    Docker volumes of compose projects (portal_dbdata, …) → $DEVBOX_HOME/migrate/
#              <volume>.tgz + <volume>.labels.json, restored on Windows by
#              devbox/windows/import-volumes.ps1. A volume in use by a RUNNING container is
#              skipped unless --stop: tarring a live database directory copies a torn state.
#
# DRY RUN BY DEFAULT — prints what it would do. Add --go to do it. Re-runnable: rsync only
# copies what changed, and an existing tarball is replaced.
#
# Usage:
#   devbox/migrate/wsl-export.zsh [--go] [--dest DIR] [--only projects,config,volumes]
#                                 [--projects a,b] [--volumes v1,v2] [--stop]
#   --dest      the dev home as a WSL path (default: Windows %DEVBOX_HOME% via wslpath)
#   --projects  only these project dirs        (default: every dir in ~/Projects)
#   --volumes   only these volumes             (default: volumes labelled by compose)
# ==============================================================================

emulate -L zsh
setopt extended_glob warn_create_global pipe_fail

local go=false stop=false dest="" only="projects,config,volumes" projects_arg="" volumes_arg=""
while (( $# )); do
    case "${1}" in
        (--go)       go=true ;;
        (--stop)     stop=true ;;
        (--dest)     dest="${2:?--dest needs a path}"; shift ;;
        (--only)     only="${2:?--only needs a list}"; shift ;;
        (--projects) projects_arg="${2:?--projects needs a list}"; shift ;;
        (--volumes)  volumes_arg="${2:?--volumes needs a list}"; shift ;;
        (-h|--help)  sed -n '2,/^# =====/p' "${0}" | sed 's/^# \{0,1\}//'; return 0 ;;
        (*)          print -u2 "✗ unknown argument: ${1}"; return 2 ;;
    esac
    shift
done

function run() {
    if [[ "${go}" == true ]]; then
        "$@"
    else
        print -r -- "  [dry-run] ${(j: :)${(q-)@}}"
    fi
}

if [[ -z "${dest}" ]]; then
    local win_home
    win_home="$(cmd.exe /d /c 'echo %DEVBOX_HOME%' 2>/dev/null | tr -d '\r')"
    if [[ -z "${win_home}" || "${win_home}" == '%DEVBOX_HOME%' ]]; then
        print -u2 "✗ DEVBOX_HOME is not set on Windows — run devbox/windows/setup.ps1, or pass --dest"
        return 1
    fi
    dest="$(wslpath -u "${win_home}")"
fi
if [[ ! -d "${dest}" ]]; then
    print -u2 "✗ ${dest} does not exist — run devbox/windows/setup.ps1 first"
    return 1
fi

local -a sections=("${(@s:,:)only}")
print "dest: ${dest}   mode: $([[ "${go}" == true ]] && print GO || print dry-run)"

# Rebuildable inside the container; copying them over drvfs would take most of the time.
local -a rsync_excludes=(
    --exclude=node_modules --exclude=vendor --exclude=.venv --exclude=__pycache__
    --exclude=.cache --exclude=.turbo --exclude=.next --exclude=dist/.vite
)

if (( ${sections[(Ie)projects]} )); then
    print "\n━━ projects"
    local -a dirs
    if [[ -n "${projects_arg}" ]]; then
        dirs=("${HOME}/Projects/"${^${(s:,:)projects_arg}})
    else
        dirs=("${HOME}/Projects/"*(/N))
    fi
    local dir
    for dir in "${dirs[@]}"; do
        [[ -d "${dir}" ]] || { print -u2 "  ✗ ${dir} not found"; continue }
        print "  ${dir:t}  ($(du -sh --exclude=node_modules --exclude=vendor "${dir}" 2>/dev/null | cut -f1))"
        # -rlt, not -a: owners, groups and permissions do not map onto a Windows drive.
        run rsync -rlt --info=stats0 "${rsync_excludes[@]}" "${dir}/" "${dest}/Projects/${dir:t}/"
    done
fi

if (( ${sections[(Ie)config]} )); then
    print "\n━━ config"
    local name
    for name in claude codex; do
        [[ -d "${HOME}/.config/${name}" ]] || { print "  • ~/.config/${name} not found"; continue }
        print "  ~/.config/${name}  ($(du -sh "${HOME}/.config/${name}" 2>/dev/null | cut -f1))"
        run rsync -rlt --info=stats0 --exclude=shell-snapshots --exclude=debug --exclude=log --exclude=tmp \
            "${HOME}/.config/${name}/" "${dest}/.config/${name}/"
    done
fi

if (( ${sections[(Ie)volumes]} )); then
    print "\n━━ volumes"
    if ! (( $+commands[docker] )) || ! docker info >/dev/null 2>&1; then
        print "  • WSL docker engine not running — skipped"
    else
        local -a volumes
        if [[ -n "${volumes_arg}" ]]; then
            volumes=("${(@s:,:)volumes_arg}")
        else
            volumes=("${(@f)$(docker volume ls -q --filter label=com.docker.compose.project)}")
        fi
        run mkdir -p "${dest}/migrate"
        local volume size
        local -a users
        for volume in "${volumes[@]}"; do
            [[ -n "${volume}" ]] || continue
            users=("${(@f)$(docker ps -q --filter "volume=${volume}")}")
            users=("${(@)users:#}")
            size="$(docker run --rm -v "${volume}:/v:ro" alpine:3 du -sh /v 2>/dev/null | cut -f1)"
            print "  ${volume}  (${size:-?}, $(( ${#users} )) running container(s))"
            if (( ${#users} )) && [[ "${stop}" != true ]]; then
                print "    ⚠ in use — skipped (re-run with --stop to stop its containers first)"
                continue
            fi
            (( ${#users} )) && run docker stop "${users[@]}"
            run docker run --rm -v "${volume}:/v:ro" -v "${dest}/migrate:/out" alpine:3 \
                tar -C /v -czf "/out/${volume}.tgz" .
            if [[ "${go}" == true ]]; then
                docker volume inspect -f '{{json .Labels}}' "${volume}" > "${dest}/migrate/${volume}.labels.json"
            fi
            (( ${#users} )) && run docker start "${users[@]}"
        done
        print -r -- $'\n  Then on Windows:  pwsh $env:DEVBOX_HOME\\.dotfiles\\devbox\\windows\\import-volumes.ps1'
    fi
fi

[[ "${go}" == true ]] || print "\nDry run only. Add --go to copy."
