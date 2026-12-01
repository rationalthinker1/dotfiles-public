---
description: "Turn on (or off) the Codex review loop for this session, in a worktree on its own branch: Codex reviews the branch, Claude fixes or pushes back, until Codex approves"
argument-hint: "[rounds] [--from <ref>] [--here] [task…] | off | status"
allowed-tools: Bash(node /home/razaf/.config/claude/hooks/codex-loop.mjs:*), Bash(git worktree add:*), EnterWorktree
---

!`a="$ARGUMENTS"; case "$a" in off|status) node /home/razaf/.config/claude/hooks/codex-loop.mjs $a ;; *) node /home/razaf/.config/claude/hooks/codex-loop.mjs arm $a ;; esac`

The output above is the codex-loop script's. Arguments given: `$ARGUMENTS`

- If it says the loop is **NOT on yet**: the user asked for the loop to run in a worktree, so do its numbered steps now,
  in order (create the worktree with that git command from local HEAD, enter it with EnterWorktree, then run the `arm`
  line from inside it). If it notes uncommitted files in the main checkout that may belong to this task, ask the user
  before moving any. Then continue with the next bullet using the `arm` output.
- If it says the loop is **ON**: from now on, each time you finish a turn with changed files, Codex reviews the change and
  its findings come back to you as the Stop hook's feedback. Fix the ones you agree with; push back on the ones you
  don't, with your reasons, which go back to Codex. Tell the user in one line that the loop is on and on which branch,
  and give them the `tail -f` line from the output as a code block. Then, if it shows a task, do that task now, in the
  worktree.
- If it says OFF or a status, relay it in one line.
- If it shows an error, show it to the user and stop.
