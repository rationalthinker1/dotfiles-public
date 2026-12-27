---
title: Resolve portable WinGet commands after Mise activation
author: Codex
date: 2026-12-14
branch: master
id: l-c0be9147
scope: repo
status: active
src: agent
touches:
  - scripts/generate-tool-defaults.py
  - powershell/tools.ps1
---

## Decided
Generate the WinGet package map at sync time and add missing versioned portable commands after Mise activation. Keep existing PATH entries first.

## Tried and ruled out
Adding the paths while loading tool defaults passed the isolated profile tests but failed in a fresh Windows shell. Mise activation restored its inherited PATH, dropping those directories.

## Watch out
Check an actual PowerShell startup with Mise installed and change directories before checking the commands again. WinGet can leave a version folder without a working link.
