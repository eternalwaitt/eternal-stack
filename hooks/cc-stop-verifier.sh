#!/usr/bin/env bash
set -Eeuo pipefail

if [[ "${CLAUDE_GUARD_DISABLED:-0}" == "1" ]]; then
  exit 0
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=hooks/lib/json.sh
source "$SCRIPT_DIR/lib/json.sh"
# shellcheck source=hooks/lib/state.sh
source "$SCRIPT_DIR/lib/state.sh"
# shellcheck source=hooks/lib/code-patterns.sh
source "$SCRIPT_DIR/lib/code-patterns.sh"
# shellcheck source=hooks/lib/paths.sh
source "$SCRIPT_DIR/lib/paths.sh"
# shellcheck source=hooks/lib/cleanup.sh
source "$SCRIPT_DIR/lib/cleanup.sh"

# Completion gate flow:
# [assistant done-claim]
#        |
#        v
# [evidence discipline] -> [ledger checks] -> [fresh verification checks]
#        |                                     |
#        v                                     v
#   block on violation                 block stale/missing runs
#                                                |
#                                                v
#                                      [review/risk checks] -> allow

cc_json_read_stdin
cc_json_require_jq || exit 0
cc_json_valid || exit 0
cc_state_init

if jq -e '.stop_hook_active == true' <<<"$HOOK_INPUT" >/dev/null; then
  exit 0
fi

message="$(cc_json_get '.last_assistant_message // .message // .response')"
message_lower="$(printf '%s' "$message" | tr '[:upper:]' '[:lower:]')"
state="$(cc_state_read)"
cwd="$(cc_project_cwd)"

claims_done=false
claims_verification=false
# Non-alnum-and-underscore boundaries so "abandoned" (done), "autocomplete"
# (complete), "prefixed" (fixed), "bypasses" (passes), "worshipped" (shipped), and
# identifiers that embed a keyword — "done_flag", "fix_completed", "tests_pass_state"
# — do not false-match; `_` is an identifier char, so it is excluded from the boundary.
if [[ "$message_lower" =~ (^|[^[:alnum:]_])(done|complete|completed|implemented|fixed|passes|shipped|deployed|tests[[:space:]]+pass)([^[:alnum:]_]|$) ]]; then
  claims_done=true
fi
# Asserted verification without recorded runs — tighter than claims_done; excludes
# casual "check"/"done" alone and identifier-embedded words (unverified, typecheck_pass_state).
# Evaluate each sentence/clause independently so negation or hypotheticals in one
# clause do not suppress a positive verification claim in another.
_sv_positive_verification_claim() {
  local clause="$1"
  [[ "$clause" =~ (^|[^[:alnum:]_])((not[[:space:]]+(yet[[:space:]]+)?)?(tests[[:space:]]+pass(ed|ing)?|the[[:space:]]+tests[[:space:]]+(are[[:space:]]+)?passing|the[[:space:]]+test[[:space:]]+passed|verified|build[[:space:]]+(succeeds|pass(es|ed)?)|lint[[:space:]]+pass(es|ed)?|typecheck[[:space:]]+pass(es|ed)?|checks[[:space:]]+pass(ed|ing)?|ran[[:space:]]+(the[[:space:]]+)?tests|confirmed[[:space:]]+working))([^[:alnum:]_]|$) ]] \
    && [[ ! "${BASH_REMATCH[2]}" =~ ^not[[:space:]] ]]
}
_sv_unsupported_verification_clause() {
  local clause="$1"
  [[ "$clause" =~ (^|[^[:alnum:]_])(cannot|can[[:space:]]+not|could[[:space:]]+not)[[:space:]]+(verify|confirm|claim)([^[:alnum:]_]|$) ]] \
    || [[ "$clause" =~ (^|[^[:alnum:]_])(i[[:space:]]+)?(have|has)[[:space:]]+not[[:space:]]+(yet[[:space:]]+)?verified([^[:alnum:]_]|$) ]] \
    || [[ "$clause" =~ (^|[^[:alnum:]_])(assuming|if[[:space:]]+(all[[:space:]]+)?(the[[:space:]]+)?(build[[:space:]]+(succeeds|pass(es|ed)?)|tests?[[:space:]]+(are[[:space:]]+)?passing|tests?[[:space:]]+pass(ed|ing)?|lint[[:space:]]+pass(es|ed)?|typecheck[[:space:]]+pass(es|ed)?|checks[[:space:]]+pass(ed|ing)?)|when[[:space:]]+(all[[:space:]]+)?(the[[:space:]]+)?(build[[:space:]]+(succeeds|pass(es|ed)?)|tests?[[:space:]]+(are[[:space:]]+)?passing|tests?[[:space:]]+pass(ed|ing)?|lint[[:space:]]+pass(es|ed)?|typecheck[[:space:]]+pass(es|ed)?|checks[[:space:]]+pass(ed|ing)?)|if[[:space:]]+verified)([^[:alnum:]_]|$) ]] \
    || [[ "$clause" =~ (tests?[[:space:]]+pass(ed|ing)?|the[[:space:]]+tests[[:space:]]+(are[[:space:]]+)?passing|the[[:space:]]+test[[:space:]]+passed|verified|build[[:space:]]+(succeeds|pass(es|ed)?)|lint[[:space:]]+pass(es|ed)?|typecheck[[:space:]]+pass(es|ed)?|checks[[:space:]]+pass(ed|ing)?|ran[[:space:]]+(the[[:space:]]+)?tests|confirmed[[:space:]]+working)[[:space:]]*\? ]]
}
_sv_questioned_verification_claim() {
  local clause="$1"
  [[ "$clause" =~ (tests?[[:space:]]+pass(ed|ing)?|the[[:space:]]+tests[[:space:]]+(are[[:space:]]+)?passing|the[[:space:]]+test[[:space:]]+passed|verified|build[[:space:]]+(succeeds|pass(es|ed)?)|lint[[:space:]]+pass(es|ed)?|typecheck[[:space:]]+pass(es|ed)?|checks[[:space:]]+pass(ed|ing)?|ran[[:space:]]+(the[[:space:]]+)?tests|confirmed[[:space:]]+working)[[:space:]]*\? ]]
}
_sv_clause=""
while IFS= read -r _sv_clause || [[ -n "$_sv_clause" ]]; do
  _sv_clause="${_sv_clause#"${_sv_clause%%[![:space:]]*}"}"
  _sv_clause="${_sv_clause%"${_sv_clause##*[![:space:]]}"}"
  [[ -n "$_sv_clause" ]] || continue
  if _sv_positive_verification_claim "$_sv_clause" && ! _sv_unsupported_verification_clause "$_sv_clause" && ! _sv_questioned_verification_claim "$_sv_clause"; then
    claims_verification=true
    break
  fi
done < <(printf '%s\n' "$message_lower" | sed -E 's/([.!?;])/\1\n/g')

browser_qa_outstanding=false
if [[ "$message_lower" =~ (outstanding|still[[:space:]]+pending|still[[:space:]]+outstanding|remaining|left) ]] \
  && [[ "$message_lower" =~ (manual[[:space:]]+(browser[[:space:]]+)?(qa|pass)|browser[[:space:]]+(qa|pass)|real[[:space:]]+browser|pnpm[[:space:]]+dev) ]]; then
  browser_qa_outstanding=true
fi

cc_deferred_status_update() {
  local shared_re nonfinal_only_re work_state_only_re explicit_defer_re
  shared_re='(nothing[[:space:]]+is[[:space:]]+live[[:space:]]+yet|before[[:space:]]+i[[:space:]]+(ssh|deploy|proceed)|do[[:space:]]+you[[:space:]]+want[[:space:]]+me[[:space:]]+to[[:space:]]+proceed|awaiting[[:space:]]+(your[[:space:]]+)?(answer|approval|confirmation|go/no-go|go[[:space:]-]*no[[:space:]-]*go)|waiting[[:space:]]+for[[:space:]]+(your[[:space:]]+)?(answer|approval|confirmation|go/no-go|go[[:space:]-]*no[[:space:]-]*go))'
  nonfinal_only_re='(not[[:space:]-]+(claiming[[:space:]-]+)?completion|not[[:space:]-]+done|not[[:space:]-]+complete|work[[:space:]]+is[[:space:]]+paused|paused[[:space:]]+(mid|until|awaiting|while)|no[[:space:]]+live[[:space:]]+change|not[[:space:]]+live[[:space:]]+yet)'
  work_state_only_re='(awaiting|waiting|approval|confirmation|go/no-go|go[[:space:]-]*no[[:space:]-]*go|in_progress|in[[:space:]-]+progress|pending|paused|blocked)'
  explicit_defer_re='(before[[:space:]]+i[[:space:]]+(ssh|deploy|proceed)|do[[:space:]]+you[[:space:]]+want[[:space:]]+me[[:space:]]+to[[:space:]]+proceed|awaiting|waiting|approval|confirmation|go/no-go|go[[:space:]-]*no[[:space:]-]*go)'
  # Some phrases are explicit enough on their own; weaker phrases must pair a
  # non-final claim with a pending/blocked work-state cue to avoid false passes.
  if [[ "$message_lower" =~ (nothing|none)[[:space:]]+(pending|remaining|outstanding|left)|no[[:space:]]+(pending|remaining|outstanding|left) ]] \
    && [[ ! "$message_lower" =~ $explicit_defer_re ]]; then
    return 1
  fi
  if [[ "$message_lower" =~ $shared_re ]] || { [[ "$message_lower" =~ $nonfinal_only_re ]] && [[ "$message_lower" =~ $work_state_only_re ]]; }; then
    return 0
  fi
  return 1
}

if [[ "$claims_done" == "true" ]] && cc_deferred_status_update; then
  claims_done=false
fi

# Triviality fast-path: a completion claim is "trivial" only when EVERY path the
# session changed — by any means — is non-runtime (documentation, asset,
# generated, vendor, or a known metadata file). The change set is the UNION of
# the Edit/Write/MultiEdit `.edits` keys AND the git working tree
# (`git status --porcelain`), so a source file mutated via Bash (`sed -i`, a
# redirect, `git apply`, a codegen script) cannot hide behind a docs-only edit
# set. Returns 0 only when the classifier proves the whole union is non-runtime;
# a non-git tree, an empty set, classifier/node/git absence, or any runtime path
# leaves every gate in force (fail-safe).
cc_trivial_nonruntime_diff() {
  local classifier="$SCRIPT_DIR/../scripts/diff-triviality.mjs"
  [[ -f "$classifier" ]] || return 1
  command -v node >/dev/null 2>&1 || return 1
  command -v git >/dev/null 2>&1 || return 1
  local root edit_paths git_paths all_paths verdict
  root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [[ -n "$root" ]] || return 1
  edit_paths="$(jq -r '((.edits // {}) | keys)[]?' <<<"$state" 2>/dev/null)"
  # Working-tree changes by ANY means; strip the 2-char XY status + space, and
  # for renames keep the destination path (after " -> "). Capture git's status
  # separately from the sed pipe so a git failure is not masked by sed's exit code:
  # if git errored, git_paths would be empty and a docs-only edit set could wrongly
  # activate the fast path. Fail closed (return 1 -> full verification) instead.
  local git_status
  git_status="$(git -C "$root" -c core.quotepath=false status --porcelain=v1 --untracked-files=all 2>/dev/null)" || return 1
  git_paths="$(sed -e 's/^...//' -e 's/.* -> //' <<<"$git_status")" || return 1
  all_paths="$(printf '%s\n%s\n' "$edit_paths" "$git_paths" | grep -v '^[[:space:]]*$' | sort -u)"
  [[ -n "$all_paths" ]] || return 1
  verdict="$(printf '%s\n' "$all_paths" | node "$classifier" classify --root "$root" --stdin-json --json 2>/dev/null)" || return 1
  jq -e '.trivial == true' <<<"$verdict" >/dev/null 2>&1
}

# The stale-verification gate only has cause to fire for changes the last green
# run no longer describes. When every path edited AFTER that run is non-runtime
# (documentation, asset, metadata), the verified executable state is unchanged
# and re-running the suite proves nothing new — that friction is what made the
# gate fire on "fix code, run tests, update the changelog" turns, because
# cc_trivial_nonruntime_diff classifies the whole worktree and any earlier code
# change (or unrelated dirty file) keeps the fast-path shut. Scope is the only
# difference: same classifier, same fail-safe direction — no classifier, no
# node, no git root, an empty list, or any runtime path leaves the gate in force.
cc_post_verification_edits_nonruntime() {
  local paths="$1"
  local classifier="$SCRIPT_DIR/../scripts/diff-triviality.mjs"
  [[ -n "${paths//[[:space:]]/}" ]] || return 1
  [[ -f "$classifier" ]] || return 1
  command -v node >/dev/null 2>&1 || return 1
  command -v git >/dev/null 2>&1 || return 1
  local root verdict
  root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [[ -n "$root" ]] || return 1
  verdict="$(printf '%s\n' "$paths" | node "$classifier" classify --root "$root" --stdin-json --json 2>/dev/null)" || return 1
  jq -e '.trivial == true' <<<"$verdict" >/dev/null 2>&1
}

# Name the paths and the gate so the agent can re-run the one command that went
# stale instead of re-running every gate in the project.
cc_stale_verification_detail() {
  local paths="$1"
  local root line shown="" total=0 last_run detail=""
  root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)"
  while IFS= read -r line; do
    [[ -n "${line//[[:space:]]/}" ]] || continue
    total=$((total + 1))
    if (( total <= 5 )); then
      # Recorded edits are absolute and may use a different symlink spelling of
      # the root than git reports (macOS /tmp vs /private/tmp), so try both
      # prefixes and fall back to the absolute path.
      [[ -z "$root" ]] || line="${line#"$root/"}"
      [[ -z "$cwd" ]] || line="${line#"$cwd/"}"
      shown="${shown:+$shown }$line"
    fi
  done <<<"$paths"
  if (( total > 0 )); then
    detail=" Changed after the last recorded verification: $shown"
    if (( total > 5 )); then
      detail="$detail (+$((total - 5)) more)"
    fi
    detail="$detail."
  fi
  last_run="$(jq -r '
    [.verificationRuns[]?, .qualityRuns[]?, .testRuns[]?, .browserRuns[]?]
    | map(select((.at // "") != ""))
    | sort_by(.at)
    | last
    | if . == null then "" else "\(.value // "") (\(.at // ""))" end
  ' <<<"$state" 2>/dev/null || true)"
  if [[ -n "${last_run// /}" && "$last_run" != " ()" ]]; then
    detail="$detail Last recorded verification: $last_run."
  fi
  printf '%s' "$detail"
}

if violation="$(cc_evidence_discipline_violation "$message")"; then
  cc_state_append_value evidenceDisciplineViolations "$violation"
  python3 "$SCRIPT_DIR/cc-hindsight-lesson.py" >/dev/null 2>&1 &
  if [[ "$claims_done" != "true" ]]; then
    cc_json_allow_context "Stop" "$violation"
    exit 0
  elif [[ "$violation" != Evidence-before-agreement* ]]; then
    cc_json_block "$violation"
    exit 0
  fi
  # Wording alone never bypasses or blocks actual completion checks.
fi

NORM_JQ='
def norm:
  ascii_downcase
  | sub("^/"; "")
  | sub("^skill\\("; "")
  | sub("\\)$"; "")
  | sub("^eternal-control-"; "")
  | sub("^etrnl-"; "")
  | if . == "writing-plans" then "plan"
    elif . == "code-review" then "review"
    elif . == "execute-plan" or . == "run-plan" or . == "dev-execute" then "execute"
    elif . == "audit-docs" then "documentation-health"
    elif . == "audit-code" then "code-health"
    elif . == "parallel-fan-out" then "parallel"
    elif . == "devils-advocate" then "stress-test"
    elif . == "agent-file-doctor" then "agent-files"
    else . end;
'

# The requested-skill block tells the agent it may state why a skill does not
# apply instead of invoking it. That promise was unbacked: the gate compared
# requestedSkills against skillCalls and nothing else, so no wording could
# satisfy it and the block repeated on every turn for as long as the request
# stayed fresh. A waiver must NAME the skill and give a reason, so an unrelated
# sentence cannot clear the gate. Callers record accepted waivers with a
# timestamp so the rationale is needed once instead of in every later message; a
# request newer than the waiver blocks again, because that is a new ask.
cc_skill_request_waived() {
  local name="$1" raw="$2" named=1
  local reason_re='(unavailable|not[[:space:]]+(installed|available|applicable|relevant|invoking|running|needed)|nothing[[:space:]]+to|no[[:space:]]+need|not[[:space:]]+apply|does[[:space:]]+not[[:space:]]+apply|already[[:space:]]+(ran|run|done|covered|passing|green)|instead|skipping|skipped)'
  [[ -n "$name" ]] || return 1
  # The recorded id ("etrnl-dev-test") always counts. The normalized alias counts
  # only when it is a compound identifier ("dev-test", "code-health"): norm
  # reduces some skills to a bare English word — "execute", "plan", "review" —
  # and accepting those would let an unrelated sentence waive the request.
  [[ -n "$raw" && "$message_lower" == *"$raw"* ]] && named=0
  [[ "$name" == *-* && "$message_lower" == *"$name"* ]] && named=0
  (( named == 0 )) || return 1
  [[ "$message_lower" =~ $reason_re ]]
}

cc_email_triage_requested() {
  [[ "${ETRNL_EMAIL_TRIAGE:-0}" == 1 ]] || return 1
  jq -e "$NORM_JQ"'
    ([.requestedSkills[]?.value // empty | norm] | any(. == "email-triage"))
      or ((.lastPrompt // "" | ascii_downcase) | test("/email-triage|email[- ]triage"))
  ' <<<"$state" >/dev/null
}

# CONSTRAINT: cc_email_triage_requested is deliberately broad and is the ONLY
# path that can set email_triage_verified=true, so it must never be narrowed —
# under-triggering would silently delete the whole triage gate. Sessions that
# merely DISCUSS or investigate the email-triage skill (e.g. "can we
# investigate our email-triage skill?") are handled by EXCLUSION instead: the
# gate is skipped only when the session recorded zero vivaz-email executions
# AND the prompt carries no explicit triage-run request. Any actual triage
# session either asks for a run explicitly (skill invocation, "/email-triage
# agencia", "triage an inbox", "reach Inbox Zero", "continue email queue
# work") or executes vivaz-email — both keep the gate armed.
cc_email_triage_run_explicitly_requested() {
  jq -e "$NORM_JQ"'
    ([.requestedSkills[]?.value // empty | norm] | any(. == "email-triage"))
      or ((.lastPrompt // "" | ascii_downcase)
        | test("/email-triage|inbox[ -]*zero|(email|triage|reply|action)[ -]+queue|triage[ -]+(run|the|an?|my|our|both|all|agencia|victor)[ -]+|triage[ -]+(inbox|email|mail)|(run|start|launch|continue|resume|recover|finish)[^\n]{0,40}(triage|guarded[ -]run)|guarded[ -]run"))
  ' <<<"$state" >/dev/null
}

cc_email_triage_session_ran_vivaz_email() {
  jq -e '
    [.successfulCommands[]?
      | (.command // "")
      | select(test("(^|[[:space:];&|])([^[:space:];&|]*/)?vivaz-email([[:space:]]|$)"))]
    | length > 0
  ' <<<"$state" >/dev/null
}

# Gate arming predicate used at every consumption site in place of the bare
# broad matcher. Keeps cc_email_triage_requested untouched (see constraint
# above) and excludes only the investigation shape: no explicit triage-run
# request AND zero vivaz-email executions in the session state.
cc_email_triage_gate_active() {
  cc_email_triage_requested || return 1
  if cc_email_triage_run_explicitly_requested; then
    return 0
  fi
  cc_email_triage_session_ran_vivaz_email
}

cc_email_triage_request_at() {
  jq -r "$NORM_JQ"'
    . as $st
    | [$st.requestedSkills[]?
      | select((.value // "" | norm) == "email-triage")
      | (.at // "")]
    | map(select(. != ""))
    | (max // ($st.startedAt // ""))
  ' <<<"$state"
}

cc_email_triage_run_command_after() {
  local since="$1"
  jq -e --arg since "$since" '
    [.successfulCommands[]?
      | select((.at // "") >= $since)
      | (.command // "")
      | select(test("(^|[[:space:];&|])([^[:space:];&|]*/)?vivaz-email[[:space:]]+triage[[:space:]]+(run|guarded-run)([[:space:]]|$)"))]
    | length > 0
  ' <<<"$state" >/dev/null
}

cc_email_triage_output_run_id_after() {
  local since="$1" cmd run_id
  cmd="$(jq -r --arg since "$since" '
    [.successfulCommands[]?
      | select((.at // "") >= $since)
      | (.command // "")
      | select(test("(^|[[:space:];&|])([^[:space:];&|]*/)?vivaz-email[[:space:]]+triage[[:space:]]+(queue|report)([[:space:]]|$)"))
      | select(test("(^|[[:space:]])--run-id(=|[[:space:]]+)"))]
    | last // ""
  ' <<<"$state")"
  run_id=""
  if [[ "$cmd" =~ --run-id(=|[[:space:]]+)([A-Za-z0-9_.:-]+) ]]; then
    run_id="${BASH_REMATCH[2]}"
  fi
  printf '%s\n' "$run_id"
}

cc_email_triage_evidence_after() {
  local since="$1" output_run_id
  if cc_email_triage_run_command_after "$since"; then
    return 0
  fi
  output_run_id="$(cc_email_triage_output_run_id_after "$since")"
  [[ -n "$output_run_id" ]]
}

cc_email_triage_latest_account_after() {
  local since="$1" cmd account
  cmd="$(jq -r --arg since "$since" '
    [.successfulCommands[]?
      | select((.at // "") >= $since)
      | (.command // "")
      | select(test("(^|[[:space:];&|])([^[:space:];&|]*/)?vivaz-email[[:space:]]+triage[[:space:]]+(run|guarded-run)([[:space:]]|$)"))]
    | last // ""
  ' <<<"$state")"
  account=""
  if [[ "$cmd" =~ --account(=|[[:space:]]+)([A-Za-z0-9_-]+) ]]; then
    account="${BASH_REMATCH[2]}"
  fi
  printf '%s\n' "$account"
}

cc_email_triage_cli() {
  local candidate resolved
  for candidate in "${VIVAZ_EMAIL_BIN:-}" "${VIVAZ_EMAIL_CLI:-}"; do
    [[ -n "$candidate" ]] || continue
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
    if resolved="$(command -v "$candidate" 2>/dev/null)"; then
      printf '%s\n' "$resolved"
      return 0
    fi
  done
  if command -v vivaz-email >/dev/null 2>&1; then
    command -v vivaz-email
    return 0
  fi
  return 1
}

cc_email_triage_verify_latest() {
  local verify_json
  if ! verify_json="$(cc_email_triage_verify_json_after "$1")"; then
    return 1
  fi
  jq -e '.ok == true and (.data.verified == true)' <<<"$verify_json" >/dev/null
}

cc_email_triage_verify_applied() {
  local verify_json
  if ! verify_json="$(cc_email_triage_verify_json_after "$1")"; then
    return 1
  fi
  jq -e '
    .ok == true
    and (.data.verified == true)
    and ((.data.inbox_zero_verified // false) == true)
    and (((.data.inbox_count // 1) | tonumber) == 0)
    and (
      ((.data.gmail_mutated // false) == true)
      or ((.data.queue_ready_without_mutation // false) == true)
    )
  ' <<<"$verify_json" >/dev/null
}

cc_email_triage_verify_json_after() {
  local since="$1" account cli output_run_id
  if ! cli="$(cc_email_triage_cli)"; then
    return 1
  fi
  output_run_id="$(cc_email_triage_output_run_id_after "$since")"
  if [[ -n "$output_run_id" ]]; then
    "$cli" triage verify --run-id "$output_run_id"
    return $?
  fi
  account="$(cc_email_triage_latest_account_after "$since")"
  if [[ -n "$account" ]]; then
    "$cli" triage verify --latest --account "$account"
  else
    "$cli" triage verify --latest
  fi
}

cc_email_triage_message_has_queue() {
  local lower
  lower="$(printf '%s' "$message" | tr '[:upper:]' '[:lower:]')"
  { [[ "$message" == *"# Email Reply Queue"* ]] || [[ "$message" == *"# Human Review Email Queue"* ]]; } \
    && { [[ "$message" == *"## Next Step"* ]] || [[ "$message" == *"Decision packet:"* ]]; } \
    && { [[ "$lower" == *"approve/send"* ]] || [[ "$lower" == *"show the next item"* ]] || [[ "$message" == *"No reply actions are currently queued"* ]] || [[ "$message" == *"No Manual Review or action items are currently open"* ]]; }
}

cc_email_triage_message_has_report() {
  local lower
  lower="$(printf '%s' "$message" | tr '[:upper:]' '[:lower:]')"
  [[ "$message" == *"# Email Triage Report"* ]] \
    && [[ "$message" == *"## Top Action Items"* ]] \
    && [[ "$message" == *"## Reply Queue"* ]] \
    && [[ "$message" == *"## Action Items"* || "$message" == *"Run: triage_"* ]] \
    && [[ "$lower" =~ latest[[:space:]-]*(thread|message|state)|most[[:space:]-]+recent[[:space:]-]+thread ]] \
    && [[ "$lower" =~ pre[[:space:]-]*existing|preexisting|action[[:space:]-]*backlog|existing[[:space:]-]*action|already[[:space:]-]*open ]]
}

cc_email_triage_message_has_runtime_output() {
  cc_email_triage_message_has_queue || cc_email_triage_message_has_report
}

cc_email_triage_message_claims_complete_with_active_queue() {
  [[ "$message_lower" =~ ([[:alnum:]_-]+[[:space:]]+)?triage[[:space:]]+complete ]] \
    && [[ "$message" != *"No reply actions are currently queued"* ]]
}

cc_plan_execution_requested() {
  jq -e "$NORM_JQ"'
    .planExecutionRequested == true
  ' <<<"$state" >/dev/null
}

cc_documentation_health_requested() {
  jq -e "$NORM_JQ"'
    ([.requestedSkills[]?.value // empty | norm] | any(. == "documentation-health" or . == "docs-health" or . == "documentation-audit"))
      or ((.lastPrompt // "" | ascii_downcase) | test("documentation[- ]health|docs[- ]health|documentation[- ]audit|docs[- ]audit|documentation[- ]drift|docs[- ]drift"))
  ' <<<"$state" >/dev/null
}

cc_code_health_requested() {
  jq -e "$NORM_JQ"'
    ([.requestedSkills[]?.value // empty | norm] | any(. == "code-health" or . == "repo-health" or . == "codebase-health" or . == "health"))
      or ((.lastPrompt // "" | ascii_downcase) | test("code[- ]health|repo[- ]health|codebase[- ]health|no skips|whole codebase audit|entire codebase audit"))
  ' <<<"$state" >/dev/null
}

cc_advice_or_search_requested() {
  local prompt lower pattern
  prompt="$(jq -r '.lastPrompt // ""' <<<"$state")"
  prompt="${prompt:0:500}"
  lower="$(printf '%s' "$prompt" | tr '[:upper:]' '[:lower:]')"
  pattern='(^|[^a-z0-9_])(which [^[:cntrl:]]{0,80} should i|what [^[:cntrl:]]{0,80} should i buy|what [^[:cntrl:]]{0,80} should i choose|where can i find|best [^[:cntrl:]]{0,80} for|look up [^[:cntrl:]]{0,80}(price|pricing|availability|review|news)|compare [^[:cntrl:]]{0,80}(prices|pricing|models|plans|options)|recommend [^[:cntrl:]]{0,80}(buy|purchase|choose|for)|(shopping|buying|purchase)[^[:cntrl:]]{0,80}(iphone|airpods|apple watch|travel|restaurant|price|store|retail)|iphone|airpods|apple watch|travel|restaurant)([^a-z0-9_]|$)'
  [[ "$lower" =~ $pattern ]]
}

cc_state_has_edits() {
  jq -e '(((.edits // {}) | length) > 0) or (((.newSourceFiles // {}) | length) > 0)' <<<"$state" >/dev/null
}

cc_state_has_work_changes() {
  cc_state_has_edits
}

cc_advice_message_has_source_evidence() {
  local lower_message
  lower_message="$(printf '%s' "$message" | tr '[:upper:]' '[:lower:]')"
  [[ "$lower_message" =~ https?:// ]] \
    && [[ "$lower_message" =~ (^|[^[:alnum:]])(as[[:space:]]+of|accessed|published|updated|today|yesterday|202[0-9]|january|february|march|april|may|june|july|august|september|october|november|december)([^[:alnum:]]|$) ]]
}

EMAIL_TRIAGE_COMPLETION_RE='(email[[:space:]]+triage[[:space:]]+report|#[[:space:]]*email[[:space:]]+triage[[:space:]]+report|run:[[:space:]]+triage_|inbox[[:space:]-]*zero|triage[[:space:]-]*verified|verify[[:space:]]+reports|inbox_count|gmail_mutated|queue_ready_without_mutation|inbox[[:space:]]+candidates|action[[:space:]]+backlog|archive[[:space:]]+plan)'

cc_email_triage_completion_message() {
  [[ "$message_lower" =~ $EMAIL_TRIAGE_COMPLETION_RE ]]
}

if [[ "$claims_done" != "true" ]] \
  && cc_email_triage_gate_active \
  && cc_email_triage_completion_message; then
  claims_done=true
fi

if [[ "$claims_done" == "true" ]]; then
  email_triage_verified=false
  # Non-runtime ("trivial") diffs skip exactly three gates below — the
  # zero-verification gate, the stale-verification gate, and the
  # second-pass-code-review gate — because docs/asset/generated/vendor/metadata
  # changes execute nothing, so demanding a verification run or a code review is
  # friction, not risk. Triviality is computed over the git working tree unioned
  # with the session edit set (see cc_trivial_nonruntime_diff), so a Bash-mutated
  # runtime file cannot slip through. Ledger, schema/migration, requested-skill,
  # evidence-discipline, and audit-report gates still apply unconditionally.
  trivial_diff=false
  if cc_trivial_nonruntime_diff; then
    trivial_diff=true
  fi
  MIGRATION_CMD_REGEX='((npx|bunx|yarn(\s+dlx)?|pnpm(\s+(dlx|exec))?|npm(\s+(run|exec))?)\s+([^;&|]+\s+)*?(--\s+)?)?\bprisma\b\s+\bmigrate\b\s+(status|deploy|resolve)\b'
  if [[ "$browser_qa_outstanding" == "true" ]]; then
    cc_json_block "Outstanding browser QA is not a completion state. Run the planned dev server and browser workflow when available, record the browser QA artifact, or mark the task blocked with the exact missing tool/error."
    exit 0
  fi
  # P1 agent-output-contract backstop: a reviewer subagent recorded a still-failing
  # contract verdict (SubagentStop caught a malformed/gamed contract). The verdict
  # clears on a passing re-run, so this only fires while a violation is unresolved.
  if cc_state_has_contract_violation; then
    cc_json_block "A reviewer subagent's output contract failed validation (agent-output-contract). Re-run the reviewer so it emits a valid ETRNL_CONTRACT: v1 block — status must match findings, and a fenced-critical (security/tenant/money/auth/validation/a11y) bug must show the source->consequence chain — then claim completion."
    exit 0
  fi
  review_guidance="The active workflow contract requires one independent review after implementation. Use node \"$SCRIPT_DIR/../scripts/companion.mjs\" run scripts/execution-ledger.mjs -- request-review --host claude --checkpoint <path> --session <session>, then node \"$SCRIPT_DIR/../scripts/companion.mjs\" review-and-resume --host claude --ledger <path> from the outer host. If unavailable, preserve the checkpoint and report the blocker."
  ledger_args=(check-stop --session "$(cc_session_id)")
  if cc_plan_execution_requested; then
    ledger_args+=(--require-ledger --require-tasks --require-plan-phases)
  fi
  if ! ledger_status="$(node "$SCRIPT_DIR/../scripts/execution-ledger.mjs" "${ledger_args[@]}" 2>&1)"; then
    if [[ "$ledger_status" == *"[missing-independent-review]"* ]]; then
      ledger_status+=". $review_guidance"
    fi
    cc_json_block "$ledger_status"
    exit 0
  fi
  if cc_etrnl_state_available; then
    stop_status_json=""
    stop_err=""
    stop_err_file="$(mktemp "${TMPDIR:-/tmp}/cc-stop-status.XXXXXX")"
    cc_register_cleanup "$stop_err_file"
    if command -v timeout >/dev/null 2>&1; then
      stop_status_cmd=(timeout 5 node "$(cc_etrnl_state_script)" stop-status --session "$(cc_session_id)" --json --cwd "$cwd")
    elif command -v gtimeout >/dev/null 2>&1; then
      stop_status_cmd=(gtimeout 5 node "$(cc_etrnl_state_script)" stop-status --session "$(cc_session_id)" --json --cwd "$cwd")
    else
      stop_status_cmd=(node "$(cc_etrnl_state_script)" stop-status --session "$(cc_session_id)" --json --cwd "$cwd")
    fi
    if ! stop_status_json="$("${stop_status_cmd[@]}" 2>"$stop_err_file")"; then
      stop_err="$(head -n 1 "$stop_err_file" 2>/dev/null || true)"
      stop_reason="ETRNL stop-status check failed. Verification is stale after compact."
      [[ -z "$stop_err" ]] || stop_reason="$stop_reason $stop_err"
      if cc_plan_execution_requested || cc_state_has_edits; then
        cc_json_block "$stop_reason"
      else
        cc_json_allow_context "Stop" "Advisory: compact verification is stale. Rerun the relevant verification gate before final delivery when edits or plan execution are active."
      fi
      exit 0
    fi
    if [[ -z "$stop_status_json" ]] || ! jq -e . >/dev/null 2>&1 <<<"$stop_status_json"; then
      stop_reason="ETRNL stop-status returned invalid JSON. Verification is stale after compact."
      [[ -z "$stop_status_json" ]] || stop_reason="$stop_reason Output: ${stop_status_json:0:200}"
      cc_json_block "$stop_reason"
      exit 0
    fi
    stop_reason="$(jq -r 'if .staleVerificationAfterCompact == true then (.blockReason // .message // "Verification is stale after compact.") else "" end' <<<"$stop_status_json")"
    if [[ -n "$stop_reason" ]]; then
      current_tree_hash="$(cc_worktree_hash "$cwd")"
      last_green_tree_hash="$(jq -r '.latestVerificationTreeHash // .handoff.latestVerificationTreeHash // ""' <<<"$stop_status_json")"
      if [[ -z "$last_green_tree_hash" ]]; then
        last_green_tree_hash="$(cc_ledger_latest_verification_tree_hash "$(cc_session_id)")"
      fi
      if cc_tree_hash_verification_fresh "$current_tree_hash" "$last_green_tree_hash"; then
        stop_reason=""
      fi
    fi
    if [[ -n "$stop_reason" ]]; then
      if cc_plan_execution_requested || cc_state_has_edits; then
        cc_json_block "$stop_reason"
      else
        cc_json_allow_context "Stop" "Advisory: compact verification is stale. Rerun the relevant verification gate before final delivery when edits or plan execution are active."
      fi
      exit 0
    fi
  fi
  if cc_advice_or_search_requested && ! cc_state_has_edits; then
    if ! cc_advice_message_has_source_evidence; then
      cc_json_block "Advice/search completion requires current source evidence, not repo preflight. Use web/current docs where needed, include dated source context, and cite URLs before answering."
      exit 0
    fi
    exit 0
  fi
  if cc_email_triage_gate_active; then
    email_triage_since="$(cc_email_triage_request_at)"
    if ! cc_email_triage_evidence_after "$email_triage_since"; then
      cc_json_block "email-triage phase 1 must clear INBOX first. Run vivaz-email triage guarded-run --account <id> --max-inbox 500 --apply --allow-apply-before-enrichment --progress and verify Inbox Zero before opening the action queue."
      exit 0
    fi
    if ! cc_email_triage_verify_latest "$email_triage_since"; then
      cc_json_block "email-triage completion requires the latest vivaz-email triage ledger to verify successfully."
      exit 0
    fi
    if ! cc_email_triage_verify_applied "$email_triage_since"; then
      cc_json_block "email-triage Inbox Zero completion requires provider-verified INBOX zero and either gmail_mutated true or queue_ready_without_mutation true. Use vivaz-email triage guarded-run --account <id> --max-inbox 500 --apply --allow-apply-before-enrichment --progress, verify inbox_count is 0, then open the action queue."
      exit 0
    fi
    if ! cc_email_triage_message_has_runtime_output; then
      cc_json_block "email-triage completion must paste the generated runtime queue item, including a decision packet or '# Human Review Email Queue' with '## Next Step', or an explicit audit report. A one-line inbox-zero summary is not actionable."
      exit 0
    fi
    if cc_email_triage_message_claims_complete_with_active_queue; then
      cc_json_block "email-triage queue is not complete after opening one active item. Do not say triage complete; present the active queue item and wait for the repository owner's decision."
      exit 0
    fi
    email_triage_verified=true
  fi
  if [[ "$email_triage_verified" != "true" && "$trivial_diff" != "true" ]] \
    && jq -e '((.verificationRuns | length) == 0)' <<<"$state" >/dev/null \
    && { cc_state_has_work_changes || [[ "$claims_verification" == "true" ]]; }; then
    cc_json_block "You are trying to claim completion without verification evidence. Re-read the request, map each requested outcome to changed files or command results, run project preflight, verify user-visible behavior, then answer with evidence."
    exit 0
  fi
  if cc_documentation_health_requested; then
    doc_health_input="$(jq -cn --argjson state "$state" --arg message "$message" '{state:$state,message:$message}')"
    if ! doc_health_status="$(node "$SCRIPT_DIR/../scripts/documentation-health-ledger-check.mjs" 2>/dev/null <<<"$doc_health_input")"; then
      cc_json_block "documentation-health completion checker failed. Re-run the documentation-health gate or inspect scripts/documentation-health-ledger-check.mjs before claiming completion."
      exit 0
    fi
    case "$doc_health_status" in
      missing-inventory)
        cc_json_block "documentation-health completion requires a fresh inventory command: node ~/.claude/scripts/code-health-inventory.mjs --json --include-untracked. A surface-level doc skim is not enough."
        exit 0
        ;;
      missing-report|missing-coverage-counters|missing-source-truth|missing-ledger|missing-scorecard|missing-inventory-classification)
        cc_json_block "documentation-health completion requires the final report to include coverage counters, source-of-truth mapping, documentation classifications, a findings ledger with severity/disposition/verification, and a scorecard. Expand the report before claiming completion."
        exit 0
        ;;
      missing-comment-health-counters|missing-comment-health-check|missing-comment-health-section)
        cc_json_block "documentation-health completion requires a real TSDoc/JSDoc/comment-health scan command and counters. Sampled comment-health claims are not completion evidence."
        exit 0
        ;;
      missing-ledger-rows|open-findings|invalid-disposition|accepted-risk-missing-owner|missing-action-resolution-plan)
        cc_json_block "documentation-health completion requires parsed findings rows with terminal dispositions plus an action-item resolution plan. Open, TODO, follow-up, blank, or ownerless accepted-risk rows are not closed."
        exit 0
        ;;
      baseline-without-remediation)
        cc_json_block "documentation-health cannot treat baseline or ratchet creation as remediation. Baseline files quantify existing debt; they do not close TSDoc/JSDoc or documentation action items. Continue by fixing the findings, producing a remediation plan, or recording the baseline as blocked/accepted_risk_with_owner only if the user explicitly requested baseline work."
        exit 0
        ;;
      invalid-timestamp)
        cc_json_block "documentation-health completion has malformed or untrusted command timestamps. Re-run the inventory, comment-health, and validation gates before claiming completion."
        exit 0
        ;;
      missing-validation)
        cc_json_block "documentation-health completion requires at least one deterministic validation gate after the inventory, such as documentation-health-ledger-check.mjs, markdown/link tooling, skill-contract-check.mjs, tests/test-hooks.sh, or scripts/doctor.sh."
        exit 0
        ;;
      "")
        ;;
      *)
        cc_json_block "documentation-health completion checker returned an unhandled blocking status: $doc_health_status. Fix the report or checker wiring before claiming completion."
        exit 0
        ;;
    esac
  fi
  if cc_code_health_requested; then
    code_health_input="$(jq -cn --argjson state "$state" --arg message "$message" '{state:$state,message:$message}')"
    if ! code_health_status="$(node "$SCRIPT_DIR/../scripts/code-health-ledger-check.mjs" 2>/dev/null <<<"$code_health_input")"; then
      cc_json_block "code-health completion checker failed. Re-run the code-health gate or inspect scripts/code-health-ledger-check.mjs before claiming completion."
      exit 0
    fi
    case "$code_health_status" in
      "")
        ;;
      missing-inventory)
        cc_json_block "code-health completion requires a fresh inventory command: node ~/.claude/scripts/code-health-inventory.mjs --json --include-untracked. A surface-level repo skim is not enough."
        exit 0
        ;;
      missing-report|missing-coverage-counters|missing-coverage-map|missing-action-items|missing-resolution-plan|missing-final-gate-status)
        cc_json_block "code-health completion requires coverage counters, coverage map, action items, a resolution plan, and final gate status. Expand the report before claiming completion."
        exit 0
        ;;
      missing-ledger|missing-ledger-rows|open-findings|invalid-disposition|accepted-risk-missing-owner|open-action-items|unreconciled-action-items)
        cc_json_block "code-health completion requires every action item and finding to have a terminal disposition: fixed, false_positive_with_evidence, accepted_risk_with_owner, or blocked. Open/TODO/follow-up/blank rows are not completion."
        exit 0
        ;;
      invalid-timestamp)
        cc_json_block "code-health completion has malformed or untrusted command timestamps. Re-run the inventory and validation gates before claiming completion."
        exit 0
        ;;
      missing-validation)
        cc_json_block "code-health completion requires a deterministic validation gate after inventory and findings integration, such as tests/test-hooks.sh, tests/test-workflow-tools.sh, scripts/doctor.sh, or the target repo health stack."
        exit 0
        ;;
      *)
        cc_json_block "code-health completion checker returned an unhandled blocking status: $code_health_status. Fix the report or checker wiring before claiming completion."
        exit 0
        ;;
    esac
  fi
  # Keep .verificationRuns[].value extraction because run entries are stored as {value, at}.
  # The migration regex intentionally accepts equivalent status command wrappers.
  if jq -e --arg migration_cmd_regex "$MIGRATION_CMD_REGEX" '
    def touched_schema:
      (.edits // {})
      | to_entries
      | any(.key | test("(schema\\.prisma|prisma/migrations/|packages/db/prisma/)"; "i"));
    touched_schema and ((.verificationRuns // []) | map(.value | ascii_downcase) | any(test($migration_cmd_regex)) | not)
  ' <<<"$state" >/dev/null; then
    cc_json_block "You are claiming completion after schema-related edits without migration evidence. Run prisma migrate status/deploy (or equivalent) and include the result before calling this done."
    exit 0
  fi
  # Current state stores edits as path -> timestamp; older state may use {at}.
  # The checker prints its verdict on the first line; a "stale" verdict adds one
  # line per path edited after the last recorded verification.
  timestamp_output="$(printf '%s' "$state" | CLAUDE_GUARD_CWD="$cwd" python3 -c '
import json
import os
import re
import sys
from datetime import datetime, timezone

quality_re = re.compile(r"(^|[\s;&|])(tsc|eslint|oxlint|biome|prettier|typecheck|lint|test|build|pytest|ruff|mypy|pyright|cargo\s+(test|clippy|build|check)|go\s+(test|vet)|composer\s+test)([\s;&|]|$)|(pnpm|npm|yarn|bun)\s+(run\s+)?(typecheck|lint|test|build|check)([\s;&|]|$)", re.I)
test_re = re.compile(r"(^|[\s;&|])(test|pytest|vitest|jest|mocha|ava|tap|cargo\s+test|go\s+test|composer\s+test)([\s;&|]|$)|(pnpm|npm|yarn|bun)\s+(run\s+)?test([\s;&|]|$)", re.I)
# Mirrors cc_command_runs_project_gate_script / cc_command_runs_project_health_gate
# for repos whose gates are scripts (`bash tests/test-hooks.sh`,
# `bash scripts/doctor.sh`) rather than package-manager tasks. No primary-token
# check is needed here: this only re-classifies commands the observer already
# accepted as verification runs.
project_gate_re = re.compile(r"(^|[\s;&|/])tests?/[^\s;&|]*\.(sh|bash|zsh|mjs|cjs|js|ts|py)([\s;&|]|$)|(^|[\s;&|])node(\s+[^\s;&|]+)*\s+--test([\s;&|]|$)", re.I)
health_gate_re = re.compile(r"(^|[\s;&|/])doctor\.(sh|bash)([\s;&|]|$)", re.I)
source_re = re.compile(r"\.(js|jsx|ts|tsx|mjs|cjs|py|rs|go|php|rb|java|kt|swift|sh|bash|zsh)$", re.I)
test_path_re = re.compile(r"(\.test\.|\.spec\.|/tests?/|__tests__)", re.I)
exempt_re = re.compile(r"(/(node_modules|dist|build|coverage|\.next|generated|__generated__|migrations)/|\.md$)", re.I)

def parse_ts(value):
    if value in (None, ""):
        return None
    if not isinstance(value, str):
        raise ValueError("timestamp is not a string")
    stamp = value[:-1] + "+00:00" if value.endswith("Z") else value
    parsed = datetime.fromisoformat(stamp)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.timestamp()

def latest_run(items):
    values = []
    for item in items:
        epoch = parse_ts(item.get("at") if isinstance(item, dict) else None)
        if epoch is not None:
            values.append(epoch)
    return max(values, default=0)

def classified_runs(state, bucket, *patterns):
    runs = list(state.get(bucket) or [])
    if runs:
        return runs
    return [
        item for item in state.get("verificationRuns") or []
        if any(pattern.search(str(item.get("value") or "")) for pattern in patterns)
    ]

# Every state timestamp is second-granular (`date -u +%Y-%m-%dT%H:%M:%SZ`), so an
# edit and a verification recorded in the same second tie and read as "the run
# came first". editGeneration is the exact ordering signal: it bumps on every
# non-exempt source edit, and commandLastEditGeneration stores its value at the
# moment each command was recorded. A run still carrying the current generation
# therefore had no source edit after it. Used only to break exact ties, never as
# a general freshness source: a blocked re-run of the same command overwrites
# that entry with a later generation.
def run_generation_current(state, runs):
    current = state.get("editGeneration")
    if not isinstance(current, (int, float)) or isinstance(current, bool):
        return False
    generations = state.get("commandLastEditGeneration") or {}
    for item in runs:
        recorded = generations.get(str(item.get("value") or ""))
        if isinstance(recorded, (int, float)) and not isinstance(recorded, bool) and recorded == current:
            return True
    return False

def ran_after(state, latest_run_epoch, latest_edit_epoch, runs):
    if latest_run_epoch > latest_edit_epoch:
        return True
    if latest_run_epoch and latest_run_epoch == latest_edit_epoch:
        return run_generation_current(state, runs)
    return False

def project_has_tests(cwd):
    if not cwd or not os.path.isdir(cwd):
        return False
    if os.path.isdir(os.path.join(cwd, "tests")):
        return True
    seen = 0
    for root, dirs, files in os.walk(cwd):
        dirs[:] = [item for item in dirs if item not in {".git", "node_modules", "dist", "build", "coverage", ".next"}]
        for name in files:
            seen += 1
            if test_path_re.search(f"{root}/{name}"):
                return True
            if seen > 2000:
                return False
    return False

try:
    state = json.load(sys.stdin)
    edits = []
    edit_entries = []
    source_edits = []
    non_test_source_edits = []
    test_edits = []
    for path, value in (state.get("edits") or {}).items():
        stamp = value.get("at") if isinstance(value, dict) else value
        epoch = parse_ts(stamp)
        if epoch is None:
            continue
        edits.append(epoch)
        edit_entries.append((epoch, str(path)))
        normalized = str(path).replace("\\", "/")
        if source_re.search(normalized) and not exempt_re.search(normalized):
            source_edits.append(epoch)
            if test_path_re.search(normalized):
                test_edits.append(epoch)
            else:
                non_test_source_edits.append(epoch)
    verifies = []
    for bucket in ("verificationRuns", "qualityRuns", "testRuns", "browserRuns"):
        for item in state.get(bucket) or []:
            epoch = parse_ts(item.get("at") if isinstance(item, dict) else None)
            if epoch is not None:
                verifies.append(epoch)
except Exception as exc:
    print(f"malformed:{exc}")
else:
    latest_edit = max(edits, default=0)
    latest_verify = max(verifies, default=0)
    latest_source_edit = max(source_edits, default=0)
    latest_non_test_source_edit = max(non_test_source_edits, default=0)
    latest_test_edit = max(test_edits, default=0)
    quality_runs = classified_runs(state, "qualityRuns", quality_re, project_gate_re, health_gate_re)
    test_runs = classified_runs(state, "testRuns", test_re, project_gate_re)
    latest_quality = latest_run(quality_runs)
    latest_test = latest_run(test_runs)
    cwd = os.environ.get("CLAUDE_GUARD_CWD", "")
    if latest_edit and (not latest_verify or latest_edit > latest_verify):
        # Paths follow the verdict so the caller can classify them: an edit set
        # that is entirely non-runtime after the last green run leaves the
        # verified behavior intact, and the caller drops the block for it.
        print("stale")
        for _, path in sorted(set(
            (epoch, path) for epoch, path in edit_entries if not latest_verify or epoch > latest_verify
        )):
            print(path)
    elif latest_source_edit and not ran_after(state, latest_quality, latest_source_edit, quality_runs):
        print("missing-quality")
    elif latest_test_edit and not ran_after(state, latest_test, latest_test_edit, test_runs):
        print("missing-tests")
    elif latest_non_test_source_edit and project_has_tests(cwd) and not ran_after(state, latest_test, latest_non_test_source_edit, test_runs):
        print("missing-tests")
    else:
        print("fresh")
')"
  timestamp_status="${timestamp_output%%$'\n'*}"
  stale_paths=""
  if [[ "$timestamp_status" == "stale" && "$timestamp_output" == *$'\n'* ]]; then
    stale_paths="${timestamp_output#*$'\n'}"
  fi
  if [[ "$timestamp_status" == malformed:* ]]; then
    cc_json_block "Guard state contains malformed verification timestamps. Re-run the project preflight so stale-verification checks can compare ISO timestamps safely."
    exit 0
  fi
  if [[ "$trivial_diff" != "true" && "$timestamp_status" == "stale" ]] \
    && ! cc_post_verification_edits_nonruntime "$stale_paths"; then
    current_tree_hash="$(cc_worktree_hash "$cwd")"
    last_green_tree_hash=""
    if [[ -n "${stop_status_json:-}" ]] && jq -e . >/dev/null 2>&1 <<<"${stop_status_json:-}"; then
      last_green_tree_hash="$(jq -r '.latestVerificationTreeHash // .handoff.latestVerificationTreeHash // ""' <<<"$stop_status_json")"
    fi
    if [[ -z "$last_green_tree_hash" ]]; then
      last_green_tree_hash="$(cc_ledger_latest_verification_tree_hash "$(cc_session_id)")"
    fi
    if ! cc_tree_hash_verification_fresh "$current_tree_hash" "$last_green_tree_hash"; then
      cc_json_block "You are trying to claim completion with stale verification.$(cc_stale_verification_detail "$stale_paths") Re-run that gate (or the project preflight), then answer with evidence."
      exit 0
    fi
  fi
  if [[ "$timestamp_status" == "missing-quality" ]]; then
    cc_json_block "You are trying to claim completion without real quality verification after source edits. Run the relevant lint, typecheck, test, or build command; browser/curl checks alone do not prove code quality."
    exit 0
  fi
  if [[ "$timestamp_status" == "missing-tests" ]]; then
    cc_json_block "You are trying to claim completion without a real test run after source or test edits. Run the relevant test command, or state the exact technical blocker."
    exit 0
  fi
  # Only RECENT skill requests can block. requestedSkills is append-only and is
  # never cleared, so without a cutoff one match blocked every later stop for the
  # rest of the session no matter what the user asked next. The request is a fact
  # about one turn; a stale one is not evidence that the current answer ignored
  # anything. Entries without a parseable timestamp count as stale rather than as
  # permanently blocking.
  skill_request_cutoff="$(( $(date -u +%s) - 3600 ))"
  unserved_skills="$(jq -r --argjson cutoff "$skill_request_cutoff" "$NORM_JQ"'
    def stamp: ((. // "") | try fromdateiso8601 catch 0);
    [.requestedSkills[]?
      | {name: ((.value // "") | norm), raw: ((.value // "") | ascii_downcase), at: (.at | stamp)}
      | select(.name != "" and .name != "email-triage")
      | select(.at >= $cutoff)] as $requested
    | [.skillCalls[]?.value // empty | norm] as $served
    | [.skillRequestWaivers[]?
      | {name: ((.value // "") | norm), at: (.at | stamp)}] as $waived
    | [$requested[] as $r
      | select(($served | index($r.name)) == null)
      | select(([$waived[] | select(.name == $r.name and .at >= $r.at)] | length) == 0)
      | "\($r.name)\t\($r.raw)"]
    | unique | .[]
  ' <<<"$state" 2>/dev/null || true)"
  if [[ -n "${unserved_skills//[[:space:]]/}" ]]; then
    outstanding=()
    waived=()
    while IFS=$'\t' read -r skill_name skill_raw; do
      [[ -n "$skill_name" ]] || continue
      if cc_skill_request_waived "$skill_name" "$skill_raw"; then
        waived+=("$skill_name")
      else
        outstanding+=("${skill_raw:-$skill_name}")
      fi
    done <<<"$unserved_skills"
    # Record waivers before any block below can exit: the rationale was given in
    # THIS message, so it must not have to be repeated in the next one.
    if (( ${#waived[@]} > 0 )); then
      for skill_name in "${waived[@]}"; do
        cc_state_append_value skillRequestWaivers "$skill_name" >/dev/null || true
      done
    fi
    if (( ${#outstanding[@]} > 0 )); then
      outstanding_list=""
      for skill_raw in "${outstanding[@]}"; do
        [[ -z "$outstanding_list" ]] && outstanding_list="$skill_raw" || outstanding_list="$outstanding_list, $skill_raw"
      done
      cc_json_block "A requested skill was not recorded: ${outstanding_list}. Invoke it, or name it and state why it does not apply, before claiming completion."
      exit 0
    fi
  fi
  workflow_state_json=""
  if workflow_state_json="$(node "$SCRIPT_DIR/../scripts/execution-ledger.mjs" workflow-state --session "$(cc_session_id)" 2>/dev/null)"; then
    if jq -e 'type == "object"' <<<"$workflow_state_json" >/dev/null 2>&1; then
      state="$(jq -cn --argjson state "$state" --argjson workflow "$workflow_state_json" '$state + $workflow')"
    fi
  fi
  if ! execute_gate_status="$(node "$SCRIPT_DIR/../scripts/execute-evidence-check.mjs" 2>/dev/null <<<"$state")"; then
    cc_json_block "etrnl-dev-execute evidence checker failed. Re-run source gates or inspect scripts/execute-evidence-check.mjs before claiming completion."
    exit 0
  fi
  case "$execute_gate_status" in
    missing-workflow-contract)
      cc_json_block "Execute has no workflow contract. Resolve the actual scope and risk with companion select, then attach the contract to the owned run. Do not dispatch agents to replace missing context."
      exit 0
      ;;
    invalid-workflow-contract)
      cc_json_block "The active workflow contract is invalid or unsupported. Re-resolve it from explicit intent, scope, and risk before claiming completion."
      exit 0
      ;;
    missing-mechanical-verification)
      cc_json_block "The active workflow contract requires a captured command run with exit code 0. Use execution-ledger.mjs run-check --name <gate> -- <executable> [args]; a typed status does not prove a command ran."
      exit 0
      ;;
    missing-independent-review)
      cc_json_block "$review_guidance"
      exit 0
      ;;
    missing-plan-phases)
      cc_json_block "The active workflow contract requires a plan with completed or explicitly skipped phases."
      exit 0
      ;;
    missing-packet)
      cc_json_block "The active workflow contract requires packet-bound task evidence. Record a task with packet hash and lineage before claiming completion."
      exit 0
      ;;
    missing-agent)
      cc_json_block "etrnl-dev-execute in legacy mode touched source without write-mode implementation subagent evidence. Dispatch etrnl-executor/Task workers with structured packets for parallel-safe work, or state the exact sequential-degraded blocker before claiming completion."
      exit 0
      ;;
    missing-reviewers)
      cc_json_block "etrnl-dev-execute legacy source completion needs reviewer subagent evidence. Run etrnl-spec-reviewer and etrnl-quality-reviewer after implementation, then include the review evidence before claiming completion."
      exit 0
      ;;
    missing-tdd-evidence)
      cc_json_block "etrnl-dev-execute source completion needs TDD evidence. Record a red/green verification row, or an explicit not-test-first rationale, before claiming completion."
      exit 0
      ;;
    missing-simplifier)
      cc_json_block "etrnl-dev-execute non-trivial source completion needs code-simplifier evidence. Run or record the simplifier pass after implementation before claiming completion."
      exit 0
      ;;
    missing-reuse-binding)
      cc_json_block "etrnl-dev-execute created new source files without reuse binding evidence. Record searched paths, existing analogs, the reuse decision, and new-surface justification before claiming completion."
      exit 0
      ;;
    missing-type-review)
      cc_json_block "etrnl-dev-execute touched a TypeScript contract/schema/state boundary without advanced TypeScript disposition. Run or record typescript-advanced-types evidence before claiming completion."
      exit 0
      ;;
    missing-install-proof)
      cc_json_block "etrnl-dev-execute touched Eternal Stack install surfaces without install proof. Record source gate, staged install/doctor/canary, and rollback evidence, or state the explicit blocker."
      exit 0
      ;;
  esac
  if [[ "$trivial_diff" != "true" ]] && jq -e '
    def source_edit_count:
      (.edits // {})
      | to_entries
      | map(select(.key | test("\\.(js|jsx|ts|tsx|mjs|cjs|py|rs|go|php|rb|java|kt|swift|sh|bash|zsh)$"; "i")))
      | map(select(.key | test("(\\.test\\.|\\.spec\\.|/tests?/|__tests__|/node_modules/|/dist/|/build/|/coverage/|/generated/|/__generated__/|/migrations/)"; "i") | not))
      | length;
    (((.reviewTriggers // []) | length) > 0)
      or (((.largeEdits // []) | length) > 0)
      or (((.newSourceFiles // {}) | length) >= 2)
      or (((.repeatedEditFiles // {}) | length) > 0)
      or (source_edit_count >= 3)
  ' <<<"$state" >/dev/null; then
    if ! jq -e '
      ([.reviewRuns[]?.value // empty, .verificationRuns[]?.value // empty, .skillCalls[]?.value // empty] | map(ascii_downcase))
      | any(test("etrnl-spec-reviewer|etrnl-quality-reviewer|etrnl-dev-pr|code[ -]?review|review-log|coderabbit|adversarial|redline|second[ -]?pass|stress-test"))
    ' <<<"$state" >/dev/null; then
      cc_json_block "This change is large or risky enough to need a second-pass review before completion. Run etrnl-spec-reviewer and etrnl-quality-reviewer, etrnl-dev-pr, CodeRabbit, an adversarial/stress review, or record a review-log artifact."
      exit 0
    fi
  fi
fi

exit 0
