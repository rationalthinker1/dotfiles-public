---
title: Generate shared CLI defaults at sync time and test native argument lists
author: Codex
date: 2026-12-14
branch: master
id: l-fa38ef99
scope: repo
status: active
src: agent
touches:
  - powershell/aliases.ps1
  - config/zsh/aliases.zsh
---

## Decided
Keep Atuin and ripgrep settings in their own configs. Generate native Zsh and PowerShell defaults for the rest at sync time so startup needs neither Python nor a WSL round trip. Keep the generated files in the checkout for initial installs.
## Tried and ruled out
Copying the Zsh dotfile argument .* verbatim to PowerShell produced Windows error 123. PowerShell needs to enumerate dotfiles before invoking eza.
## Watch out
Run tests/scripts/tool-parity.py in WSL to check command arguments in both shells. Use real terminals to test picker keys. Plain non-interactive Zsh probes can also produce unrelated gitstatus warnings without a TTY.
