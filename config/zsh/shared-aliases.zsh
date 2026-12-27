# Generated from config/shared/aliases.toml and tools.toml.
alias gs='git status'
alias gc='git commit -am'
alias gcam='git commit -a --amend'
alias gcan='git commit --amend --no-edit'
alias gaa='git add --all'
alias gap='git add --patch'
alias grst='git restore --staged'
alias grsoft='git reset --soft'
alias gcheck='git checkout'
alias gcob='git checkout -b'
function c() { git checkout "$@" }
function b() { git branch "$@" }
alias gf='git fetch'
alias gfa='git fetch --all'
alias gfp='git fetch --prune'
alias glg='git log --graph --oneline --decorate'
alias glga='git log --graph --oneline --decorate --all'
alias glgp='git log -p'
alias gst='git stash'
alias gstp='git stash pop'
alias gstl='git stash list'
alias gsts='git stash show -p'
alias ni='npm install'
alias nid='npm install --save-dev'
alias nig='npm install -g'
alias nrd='npm run dev'
alias nrb='npm run build'
alias nrs='npm run start'
alias nrt='npm run test'
alias nrl='npm run lint'
alias nrf='npm run format'
alias nci='npm ci'
alias ncc='npm cache clean --force'
alias nou='npm outdated'
alias nup='npm update'
function ya() { yarn add "$@" }
function yad() { yarn add -D "$@" }
alias yi='yarn install'
alias yag='yarn global add'
alias yrm='yarn remove'
alias yup='yarn upgrade'
alias yui='yarn upgrade-interactive'
alias yout='yarn outdated'
alias ycc='yarn cache clean'
alias yd='yarn dev'
alias yb='yarn build'
alias pi='pnpm install'
alias pna='pnpm add'
alias pnad='pnpm add -D'
alias pr='pnpm remove'
function dl() { docker ps -l -q "$@" }
function dps() { docker ps "$@" }
function dpa() { docker ps -a "$@" }
function di() { docker images "$@" }
function dclo() { dc logs -tf "$@" }
function dcp() { dc ps "$@" }
typeset -ga _dotfiles_runners=(
    bun.lockb:bun:run:update
    bun.lock:bun:run:update
    yarn.lock:yarn::upgrade
    pnpm-lock.yaml:pnpm::update
    package-lock.json:npm:run:update
    package.json:npm:run:update
)
