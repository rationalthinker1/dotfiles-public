---
name: commit
description: Draft a Git commit message or create a requested commit using Conventional Commits and Gitmoji. Use when the user asks for a commit or commit message.
---

# Commit

1. Check `git status --short` and `git diff --cached`. Use the scope the user named. If they asked to commit the current task, identify the edits from that task. If they asked to commit staged changes, use the index as it stands. Ask which changes to include if the scope is still unclear.
2. For a draft, inspect the intended diff without changing the index. For an authorized commit, stage explicit paths or hunks within scope and verify the diff that will be committed. Keep unrelated work out of the commit, including anything already staged. Preserve partial staging unless the user included the remaining edits. If there are no changes in scope, report that.
3. Write an English subject as `<gitmoji> <type>(<scope>): <imperative description>`. Pick the emoji and type that fit the diff, such as `✨ feat`, `🐛 fix`, `📝 docs`, `♻️ refactor`, `✅ test`, or `🔧 chore`. Omit the scope when none fits. Use lowercase for the description, skip the trailing period, and keep every line within 100 characters.
4. Add a body only when the reason or impact needs explanation. Describe facts supported by the diff or the user's context. For dependency updates, name the direct dependencies changed in manifests and omit transitive lockfile churn. Add applicable issue references, breaking-change footers, or human co-author trailers. Omit AI or model attribution.
5. For a message request, return the draft. For an authorized commit, show the subject and create the commit. Check for hooks that publish externally when the repository documents them, and use the repo's local-only option if publication falls outside the request. Verify the resulting commit and report its short hash. Push only when the user asks.
