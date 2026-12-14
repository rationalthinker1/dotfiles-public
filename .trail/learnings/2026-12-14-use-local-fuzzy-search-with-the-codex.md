---
title: Use local fuzzy search with the Windows Atuin history writer
author: Codex
date: 2026-12-14
branch: master
id: l-19e2d82e
scope: repo
status: active
src: agent
touches:
  - powershell/tools.ps1
---

## Decided
Pair ATUIN_DAEMON__ENABLED=false with ATUIN_SEARCH_MODE=fuzzy in powershell/tools.ps1. In Atuin 18.27 on Windows, a fresh command in an isolated database appeared in the initial list but disappeared on the first matching keystroke with daemon-fuzzy. Local fuzzy kept the match.
## Tried and ruled out
Disabling the daemon for history hooks alone still allows daemon-fuzzy to query a separate index. The default accept_past_line_end only returns the selection at the end of the query. The return-selection action also works mid-query.
## Watch out
Exercise both Ctrl+R and Up via PSReadLine with ATUIN_DATA_DIR isolated. Noninteractive search uses a different path and won't reproduce the missing match.
