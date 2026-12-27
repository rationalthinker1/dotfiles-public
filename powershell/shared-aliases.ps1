# Generated from config/shared/aliases.toml and tools.toml.
function gs { git status @args }
function gc { git commit -am @args }
function gcam { git commit -a --amend @args }
function gcan { git commit --amend --no-edit @args }
function gaa { git add --all @args }
function gap { git add --patch @args }
function grst { git restore --staged @args }
function grsoft { git reset --soft @args }
function gcheck { git checkout @args }
function gcob { git checkout -b @args }
function c { git checkout @args }
function b { git branch @args }
function gf { git fetch @args }
function gfa { git fetch --all @args }
function gfp { git fetch --prune @args }
function glg { git log --graph --oneline --decorate @args }
function glga { git log --graph --oneline --decorate --all @args }
function glgp { git log -p @args }
function gst { git stash @args }
function gstp { git stash pop @args }
function gstl { git stash list @args }
function gsts { git stash show -p @args }
function ni { npm install @args }
function nid { npm install --save-dev @args }
function nig { npm install -g @args }
function nrd { npm run dev @args }
function nrb { npm run build @args }
function nrs { npm run start @args }
function nrt { npm run test @args }
function nrl { npm run lint @args }
function nrf { npm run format @args }
function nci { npm ci @args }
function ncc { npm cache clean --force @args }
function nou { npm outdated @args }
function nup { npm update @args }
function ya { yarn add @args }
function yad { yarn add -D @args }
function yi { yarn install @args }
function yag { yarn global add @args }
function yrm { yarn remove @args }
function yup { yarn upgrade @args }
function yui { yarn upgrade-interactive @args }
function yout { yarn outdated @args }
function ycc { yarn cache clean @args }
function yd { yarn dev @args }
function yb { yarn build @args }
function pi { pnpm install @args }
function pna { pnpm add @args }
function pnad { pnpm add -D @args }
function pr { pnpm remove @args }
if (Test-Command 'docker') {
    function dl { docker ps -l -q @args }
    function dps { docker ps @args }
    function dpa { docker ps -a @args }
    function di { docker images @args }
}
if (Test-Command 'docker') {
    function dclo { dc logs -tf @args }
    function dcp { dc ps @args }
}
$global:DotfilesRunners = @(
    @{ Files = @('bun.lockb', 'bun.lock'); Name = 'bun'; Scripts = 'run'; Upgrade = 'update' }
    @{ Files = @('yarn.lock'); Name = 'yarn'; Scripts = ''; Upgrade = 'upgrade' }
    @{ Files = @('pnpm-lock.yaml'); Name = 'pnpm'; Scripts = ''; Upgrade = 'update' }
    @{ Files = @('package-lock.json', 'package.json'); Name = 'npm'; Scripts = 'run'; Upgrade = 'update' }
)
