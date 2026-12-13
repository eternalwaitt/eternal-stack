# Install

## Ask your coding assistant to guide setup

Open the Eternal Stack v0.12.0 checkout in Claude Code or Codex and ask the assistant to guide the setup. It checks that you have the right checkout, looks at existing installations and prerequisites, and starts with the default installation for everyday use:

> Read the repository instructions and this setup guide. First confirm that this checkout contains the Eternal Stack v0.12.0 or newer. Check which of Claude Code or Codex I use, whether an Eternal Stack installation already exists, and whether the prerequisites are available. Explain what the default Core installation changes. Use only the documented Core procedure unless I ask otherwise. Start with its dry run and show me what it would change. If this is the right checkout, the selected app and prerequisites are clear, and no incompatible installation blocks the update, continue with the Core installation and verify that the companion is available in my chosen coding app. Stop only for a missing prerequisite, an incompatible installation, or a decision that would materially change setup. Report what you checked and any limitations.

The shared companion ships in v0.12.0 and is available on the public default branch. Use v0.12.0 or newer. If the checkout is older or an existing installation is incompatible, the assistant should explain that before proceeding. Core is the default package; the alternative optional packages below are for people who specifically need their additional integrations.

## Portable core (default)

Core setup requires Git and Node.js 22 or newer. Run the installer from a v0.12.0 or newer checkout. The selected Claude Code or Codex app must be available for use afterward.

`./scripts/install.sh` or `--profile core` installs the current shared baseline, one native `etrnl-router` skill, and the private on-demand library. Use `--host claude|codex|both`, `--dry-run`, and `--uninstall`. Explicit `--claude-home PATH` and `--codex-home PATH` target fixture or alternate homes. Both hosts are preflighted before writes. Existing text is preserved; edited managed sections and incompatible legacy installations are rejected rather than overwritten. Core registers no hooks, writes no host settings, and provisions no services or plugins. It installs the router and private library as Core-owned assets. For Codex, it updates the managed section of an existing `AGENTS.override.md` when that is the effective instruction file; otherwise it writes `AGENTS.md` and does not create a new override. Its `.etrnl-core.json` ownership manifest supports idempotent updates and removal. Preview first, then apply the profile from the checkout you intend to install:

```bash
./scripts/install.sh --dry-run
./scripts/install.sh
```

The commands above describe v0.12.0 and newer. Earlier tags retain their previous installation behavior.

Optional Codex installation preserves the effective startup file by default and never creates a shadow override. Explicit startup replacement targets a nonempty existing override or the base file.

The rest of this document describes the **alternative optional orchestration packages**, selected by `--profile orchestrated` or `--profile full`. They are not installed by default and do not layer on top of Core. Existing incompatible installs must be migrated before switching profiles. `--host` selects hosts only for Core; the optional profiles stage both host homes. Their installed behavior differs by host. See the [host capability matrix](host-capabilities.md). `ETRNL_ENABLE_STRICT=0` is a reduced-hook mode, not observer-only: stop and spawn enforcement remain.


Public home: [github.com/eternalwaitt/eternal-stack](https://github.com/eternalwaitt/eternal-stack). Product overview: [README.md](../README.md). Repository and technical doc map: [AGENTS.md](../AGENTS.md). Hook reference: [hooks.md](hooks.md). Guard rules: [guards.md](guards.md). Rollout sequencing: [migration.md](migration.md). Env var tuning after install: [configuration.md](configuration.md) — see its `Codex-first efficiency profile` section for the low-context runbook (RTK, MCP prune, hook profile, spawn model routing).

```bash
./scripts/install.sh --profile orchestrated
./scripts/doctor.sh
```

On Claude Code, the optional orchestrated install registers strict blockers: pretool guard, spawn guard (enforce), post-write quality and sycophancy checks, repeated-failure diagnosis, subagent recording, compact recovery, RTK `rg` compat, and the `Stop` verifier. Copied legacy Codex scripts alone are inactive. `--native-continuity --claude-version 2.1.296 --codex-version 0.159.2` explicitly registers the current companion adapters in Claude `settings.json` and Codex `hooks.json`, with preservation, removal and rollback documented in [native adapters](native-adapters.md). Version declarations and matching entries do not prove callback execution. `--profile orchestrated` also installs prompt routing, prompt expansion, once-per-session `CLAUDE.md` reinjection, the advisory rate limiter, post-tool observation, session cleanup, scripts, docs, rules, skills, and agents. Global memory/backlog/codegraph services stay opt-in via `--profile full`.

Breaking install behavior: managed `~/.claude/settings.json` is backed up before install. Unless `--preserve-settings` is supplied, stack-owned hooks under `~/.claude/hooks/cc-*` are dropped so the template can be re-merged cleanly; foreign hook entries are preserved. All other top-level user settings (`permissions`, `skillOverrides`, `enabledPlugins`, `statusLine`, model/env tuning, and similar native Claude Code keys) are preserved. Live migration of memory systems, plugins, MCPs, broad permissions, and private overlays is a separate local rollout step, not an automatic install-time side effect.

Full stack install:

```bash
./scripts/install.sh --profile full --yes
./scripts/doctor.sh
~/.claude/scripts/doctor-etrnl.sh
```

The full profile runs the orchestrated install plus CodeGraph, Beads, and Hindsight provisioning. It fails closed in non-interactive mode unless `--yes` is supplied. Use `--skip-codegraph`, `--skip-beads`, or `--skip-hindsight` only when the skip is intentional and recorded in the rollout evidence.

Reduced-hook orchestration install (advisory hooks without pretool/post-write blockers; spawn guard stays on enforce):

```bash
ETRNL_ENABLE_STRICT=0 ./scripts/install.sh --profile orchestrated
./scripts/doctor.sh
~/.claude/scripts/doctor-etrnl.sh
```

The installer:

- backs up existing Claude settings and `CLAUDE.md`
- resets managed `~/.claude/settings.json` by dropping stack-owned hooks whose commands live under `~/.claude/hooks/cc-*` before applying the selected etrnl stack while preserving foreign hook entries and all other user top-level settings; `--preserve-settings` skips the reset entirely and merges into the existing file
- backs up pre-existing repo-owned hooks, skills, and agent files so rollback can restore them or remove newly installed copies
- copies reusable hooks, hook libraries, fixtures, docs, skills, generated `etrnl-*` slash command shims, and ETRNL agent templates
- copies etrnl assets:
  - public `AGENTS.md` baseline
  - tiny `CLAUDE.md` wrapper
  - namespaced rules to `~/.claude/rules/etrnl/`, plus the cross-host eternal-saas pack (`global/` + `project/`) staged under `~/.claude/docs/templates/rules/eternal-saas/` so Claude Code does not auto-load stack-specific rules in every repo
  - `init-project-rules.sh` — installs the rule pack into a target project for Claude, Codex, and Cursor
  - rollback script
  - canaries
  - hook test harness
  - execution ledger, task-packet, wave-check, review-log, browser-QA, context-state, workflow-health, prompt-budget, changelog release, update drift, settings audit, and port guard helpers
- stores startup templates under `~/.claude/docs/templates/`
- only overwrites existing `AGENTS.md`/`CLAUDE.md` when `ETRNL_INSTALL_STARTUP=1`
- moves legacy repo-owned skill folders into the install backup before copying `etrnl-*` skills
  - legacy examples: `writing-plans`, `execute-plan`, `etrnl-run-plan`, `eternal-control-writing-plans`, or `eternal-*` etrnl folders
- installs `~/.claude/commands/etrnl-*.md` slash command shims generated from the matching repo-owned skill contracts
- installs repo-owned `etrnl-*` agents into `~/.claude/agents/` by default
- writes `~/.claude/etrnl/install.json` with the source checkout, commit, version, installed source fingerprint, and settings mode
- writes the selected stack profile into install metadata
- copies stack profile manifests and Hindsight config templates under `~/.claude/templates/` and `~/.codex/templates/`
- installs `~/.claude/scripts/update-check.mjs`, `update.sh`, and `uninstall.sh` so installed Claude sessions can explain, detect, and repair drift from the source checkout
- installs `~/.claude/scripts/tool-stack-check.mjs` and `bootstrap-tools.sh` so CodeGraph, Beads, MCP config, and repo-local indexes/databases can be checked or bootstrapped from the installed Eternal Stack
- installs `~/.claude/scripts/stack-profile-check.mjs` so profile manifests can be validated before install, staged rollout, and doctor runs
- installs repo-owned `etrnl-*` skills and bundled skills from `skills/bundled/` into `~/.claude/skills/` and `~/.codex/skills/`
- installs scripts, script libraries, and `~/.codex/etrnl/install.json` into `~/.codex` so Codex sessions can run the same skill helpers without depending on `~/.claude`
- runs `settings-audit.mjs --fix` so duplicate hook commands are compacted and the legacy race-prone rate limiter is replaced with `cc-rate-limiter.sh`
- runs the hook and workflow-tool test harnesses plus the post-upgrade canary
- uses strict blocker hooks by default inside the optional orchestrated profile (`PreToolUse` guard, post-write quality/sycophancy, `PostToolUseFailure`, `SubagentStop`); set `ETRNL_ENABLE_STRICT=0` to install the reduced-hook template instead
- records the evidence-before-agreement lesson to ETRNL state first, then exports it to Hindsight only when the Hindsight canary is green

## Hindsight Marketplace Access

The full profile installs Hindsight through the Claude CLI marketplace identifier `vectorize-io/hindsight`. That requires marketplace access in the active Claude CLI account. Without that access, the Hindsight install step can fail before plugin configuration is written. Use `--skip-hindsight` when marketplace access is unavailable or when you intentionally want CodeGraph/Beads without Hindsight.
The local daemon template defaults to port `9077`; check port availability or change `apiPort` in the installed Hindsight config before starting another local daemon.

Post-install verification:

```bash
./scripts/doctor.sh
~/.claude/scripts/doctor-etrnl.sh
node ~/.claude/scripts/settings-audit.mjs ~/.claude/settings.json --json
node ~/.claude/scripts/update-check.mjs --json
node ~/.claude/scripts/update-check.mjs --explain
node ~/.claude/scripts/tool-stack-check.mjs --explain --project "$PWD"
node ~/.claude/scripts/stack-profile-check.mjs ~/.claude/templates/stack-profile.full.json
node ~/.codex/scripts/update-check.mjs --json
node ~/.codex/scripts/skill-update-prompt.mjs --agent codex --skill etrnl-dev-plan --json
~/.claude/scripts/post-upgrade-canary.sh
```

`settings-audit.mjs` should report no duplicate hooks, no legacy `rate-limiter.sh` registrations, and no risky top-level settings such as `autoCompactWindow` or `skipAutoPermissionPrompt` when you want a stock Claude Code posture. A normal install no longer removes those keys; it only drops and re-merges stack-owned `hooks`. Its JSON output also lists plugin hook manifests and known outside-settings sources for audit visibility. `update-check.mjs --json` should show the recorded source checkout, installed/source commits, version, dirty-state flag, installed skill/agent counts, settings mode, stale installed script count, and whether a local or remote update is available.

Project rules:

```bash
# Install rule pack into a target project (Claude + Cursor)
~/.claude/scripts/init-project-rules.sh --profile eternal-saas /path/to/project

# Preview what would be installed
~/.claude/scripts/init-project-rules.sh --dry-run --profile eternal-saas /path/to/project

# Check for drift or local modifications
~/.claude/scripts/init-project-rules.sh --check --profile eternal-saas /path/to/project
```

Profiles: `eternal-saas` (SaaS monorepo) and `eternal-saas-tcg` (TCG collector variant). Every invocation requires an explicit `--profile`; no auto-detection runs against unrelated repos. The pack installs modules to `.claude/rules/eternal-saas/` and `.cursor/rules/eternal-saas/`. `--check` returns `current`, `stale`, or `locally-modified` without writing any files. `--force` is required to overwrite locally-modified files.

After install, populate `.claude/rules/eternal-saas/project/local-overrides.md` with project-specific rules not covered by the pack. See `docs/rules.md` for the full module catalog and host-activation reference.

Rollback:

```bash
~/.claude/scripts/rollback-local.sh
```

Rollback removes current repo-owned `etrnl-*` agent, Claude/Codex skill, Codex script, and critical hook files, restores backed-up versions when they existed before install, and validates settings JSON when `jq` is available. Current snapshots include every copied helper dependency, preserve custom helper files, and refuse removal of a newly installed owned helper whose content has changed. Native-aware backups restore previous native groups and install identity while retaining later unrelated settings; older legacy backups retain their broader settings restore behavior. It also restores the staged eternal-saas pack (`docs/templates/rules/eternal-saas`, or the legacy `rules/eternal-saas` location for backups taken before the pack moved) and any backed-up Codex startup files (`AGENTS.md`, `AGENTS.override.md`).

Update:

```bash
~/.claude/scripts/update.sh
```

The installed updater (`~/.claude/scripts/update.sh`) delegates back to the recorded source checkout and runs the normal installer. To fetch the upstream branch before reinstalling, run `./scripts/update.sh --pull` while inside the recorded source checkout and only when that checkout is clean (no uncommitted changes). Dirty source checkouts are never reset or stashed automatically.

Startup update checks are cached and local-first.

- `ETRNL_UPDATE_CHECK=0`: disable startup update checks.
- `ETRNL_REMOTE_UPDATE_CHECK=1`: also check the git upstream.
- `ETRNL_AUTO_UPDATE=0`: disable automatic local etrnl repair from the recorded source checkout. Local auto-update is off by default; opt in explicitly with `ETRNL_AUTO_UPDATE=1`.
- `ETRNL_TOOL_UPDATE_CHECK=0`: disable CodeGraph/Beads checks inside update-check.
- `ETRNL_SKILL_UPDATE_CHECK=0`: disable the per-skill update check entirely. When enabled (default), stale repo-owned skills or tool stack trigger an advisory update note — run the reported update command when practical unless the user explicitly declines.

Tool bootstrap:

```bash
~/.claude/scripts/bootstrap-tools.sh install --profile full --yes
~/.claude/scripts/bootstrap-tools.sh project --project "$PWD"
```

Core installs do not bootstrap global tools. Full-profile bootstrap installs or verifies CodeGraph via npm `@colbymchenry/codegraph`, refreshes global CodeGraph MCP registration, installs or verifies Beads via npm `@beads/bd`, installs or verifies the `hindsight-memory` Claude plugin from `vectorize-io/hindsight`, and writes a token-free Hindsight config. Set `ETRNL_BOOTSTRAP_PROJECTS=1` when the current source checkout should also receive project-local `.codegraph` and `.beads` state during install.

Hindsight modes:

- `local-daemon` is the default full-profile mode. It uses `templates/hindsight/claude-code.local-daemon.json`, `apiPort: 9077`, `llmProvider: claude-code`, dynamic bank isolation, and `retainToolCalls: false`.
- `external-api` requires `HINDSIGHT_API_URL`; the token comes from `HINDSIGHT_API_TOKEN` and is not written to tracked files.
- `docker-server` requires Docker and is checked explicitly before bootstrap.

Beads remains backlog-only. The installer never runs raw `bd setup claude`, raw `bd setup codex`, or injects `bd prime --full` startup doctrine.

For the optional package, Claude prompt routing may run the installed freshness checker when a skill is invoked. Codex users can invoke the helper explicitly; Codex skill availability does not run it automatically. The check is read-only by default, advisory, and not an activation gate: local repair from the recorded source checkout requires `ETRNL_AUTO_UPDATE=1` (and still respects dirty-source protection). Remaining remote or tool-stack drift is reported as an advisory; update it separately when useful.
