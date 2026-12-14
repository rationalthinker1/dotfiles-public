---
title: Overlap the initial Windows mise hook with PSReadLine setup
author: Codex
date: 2026-12-14
branch: master
id: l-e8334f73
scope: repo
status: active
src: agent
touches:
  - powershell/profile.ps1
  - powershell/tools.ps1
  - tests/scripts/profile.tests.ps1
---

## Decided
Use the fresh activation script and overlap its initial hook-env process with editor setup. Get-MiseInitialHookOffset checks the definition and the top-level call. Later directory changes use the original function. An unfamiliar activation keeps the synchronous hook.

## Tried and ruled out
Resolving each optional tool through PowerShell command discovery made the alias phase hundreds of milliseconds slower on a long Windows PATH. Keep the shared index. Finding mise earlier by itself had little impact on time to the first result.

## Watch out
Check for MiseHookStart after a mise upgrade. A missing stage can mean the emitted hook changed. Compare the new behavior before changing the guard. Alternate fresh launches from home and a Git project and check time to the first command result as well as ProfileTotal.
