---
title: Keep the Zinit command cache local until plugins load and warm the interactive Windows prompt
author: Codex
date: 2026-12-14
branch: master
id: l-a7365129
scope: repo
status: active
src: agent
touches:
  - config/zsh/.zshrc
  - powershell/tools.ps1
  - powershell/psreadline.ps1
---

## Decided
In config/zsh/.zshrc, leave the Windows PATH suffix out of Zinit's hash -f through plugin registration. In powershell/tools.ps1, start Enable-PoshStreaming for the interactive default theme so the first Enter can use the cached transient prompt.

## Tried and ruled out
Restoring the Windows paths directly after sourcing Zinit moved the System32 scan into plugin loading. Caching the Oh My Posh launcher on disk saved no measurable end-to-end time because generation already overlaps Zoxide and Atuin.

## Watch out
Check the first command result alongside the initial prompt. PSReadLine presence must be checked before the profile imports it, or short command sessions also appear interactive.
