---
title: Warm PowerShell caches from the deployed generators after sync
author: Codex
date: 2026-12-14
branch: master
id: l-653c9ad8
scope: repo
status: active
src: agent
touches:
  - powershell/profile.ps1
  - powershell/tools.ps1
  - powershell/maintain.ps1
  - config/zsh/functions/maintain.zsh
---

## Decided
Use profile.ps1 -WarmStartupCache in a fresh PowerShell process after syncing. Get-ToolCacheEntry shares the generators between maintenance, startup and the first completion. With --windows, let Windows handle the warmup after package upgrades.
## Tried and ruled out
Calling the functions already loaded in the current tab would use pre-update code. Duplicating the generators also risks a cache miss because Get-ToolInitScript includes the generator text in its signature.
## Watch out
Keep local.ps1, prompt initialization and project activation outside the warmup. Check the cache files after the next real startup and Tab completion. Timing the warmup by itself does not establish that the next shell reuses its output.
