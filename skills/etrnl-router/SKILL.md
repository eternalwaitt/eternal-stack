---
name: etrnl-router
description: Route coding changes, specialist reviews, release work and recovery in Claude Code or Codex. Use direct source inspection for self-contained questions and narrow diff reviews.
---
# Eternal Stack companion

Start with the user's outcome and the project's own instructions. Inspect relevant source. Preserve unrelated changes and existing authorizations. Clarify only consequential unknowns. Resolve routine choices from the project and keep moving.

## Choose the lightest useful path

- For a self-contained explanation or narrow read-only diff review, inspect the source, check relevant behavior and answer directly. Skip history and routing commands unless a project rule, prior decision or specialist question calls for them.
- For continuation or work that depends on earlier decisions, run `node {{ETRNL_COMPANION}} context --brief --request "<request>" [--session <owned-session>]`. Inspect relevant existing overview entries. Use full context only for omitted details. Historical evidence needs revalidation. Resolve ambiguous runs before adopting one with `resume --session NEW --from-session PRIOR --run-id RUN`.
- For changes and specialist work, resolve intent, scope and risk from evidence. Release readiness alone is a read-only review. Choose ship for authorized release execution. No selection grants external authority.

```sh
node {{ETRNL_COMPANION}} select --intent <build|fix|explain|review|ship> --scope <contained|coupled|broad> --risk <low|high> --brief
```

Use the returned contract. Read required entries from `capabilities[].path`. Request optional guidance by adding `--capability ID`. Use `list` only for discovery. Available files are not loaded until read. For explicitly approved budget changes use `--authorized-budget '<JSON>'` within the canonical limits.

Direct work uses native checks. Update existing project facts when the change affects them. Skip new bookkeeping unless the project requires it. For managed work preserve the exact selected contract, including any approved budget, through ledger initialization. Maintain authored status and acknowledge it when required. The state guide is at `docs/project-state.md` under the returned library root in Core. Use indexed helpers through `node {{ETRNL_COMPANION}} run scripts/<helper>.mjs -- [args]`. Keep checks and reviews bound to the actual work.

For a new app, identify who uses it, trace their main journey and exercise it where possible. Recommend reversible defaults and preserve the full accepted scope. Brainstorm only when helpful. Report the result, checks and concrete limits in plain language. Never claim missing host tools, reviewers or callbacks ran.
