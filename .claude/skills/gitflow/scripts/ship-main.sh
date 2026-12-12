#!/bin/bash
# gitflow ship-main: direct conventional commit straight to main — no branch,
# no PR, no CI. THE CONSCIOUS EXCEPTION for quick infra / emergency work.
#
# Usage: ship-main.sh --message "<conventional message>" [--model "<name>"] [--skip-typecheck]
#                     [--complete "<N[,N…]>" --notes <dir>]
#                     [--skip-integration "<the human's reason>"]
#
# How it differs from /commit: default /commit on main AUTO-CREATES a feature
# branch (the safety for accidental-on-main). /ship-main does the opposite ON
# PURPOSE — it commits on main and pushes directly. You only get here by
# explicitly asking ("ship to main", "infra commit",
# "emergency to main"); it is NEVER inferred from being on main.
#
# Guardrails:
#   - Refuses unless on main/master (a body of work in progress is on its own
#     branch, so it can't trip this by accident).
#   - Under ASSURANCE_LEVEL=strict, refuses anything but docs (exit 16).
#   - In an org repo, refuses a Terraform change unless every root it touches plans
#     "No changes" — anything that changes AWS goes through /open-pr and /deploy.
#   - Runs the same typecheck, biome, knip and semgrep gates as /commit (gates.sh);
#     --skip-typecheck for a true emergency.
#   - Folds any unpushed /checkpoint commits into the one commit it makes, so no
#     `🔖 wip:` subject reaches main for /deploy to read.
#   - Commits with a CONVENTIONAL message so the next /deploy classifies it for
#     bump level exactly like a merged-PR squash commit.
#   - Pushes straight to main; rebases the commit onto origin/main if it advanced.
#
# Requires main to NOT require a PR — the default; the pipeline uses no branch
# protection (see pipeline.md §1.1). A direct push to main triggers NO workflows
# (CI is pull_request-only; deploys are workflow_dispatch-only), so it lands
# silently and instantly. CI is intentionally skipped — this is the exception
# path; the local gates are the safety net.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./branch_helpers.sh
source "$SCRIPT_DIR/branch_helpers.sh"
# shellcheck source=./issue_helpers.sh
source "$SCRIPT_DIR/issue_helpers.sh"
# shellcheck source=./gates.sh
source "$SCRIPT_DIR/gates.sh"
# shellcheck source=_claude-project/skills/gitflow/scripts/repo_kind.sh
source "$SCRIPT_DIR/repo_kind.sh"
# shellcheck source=./settings.sh
source "$SCRIPT_DIR/settings.sh"

MESSAGE=""
MODEL_NAME="Claude"
SKIP_TYPECHECK=0
COMPLETE_ISSUES=""
NOTES_DIR=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --message)         MESSAGE="$2"; shift 2 ;;
        --model)           MODEL_NAME="$2"; shift 2 ;;
        --skip-typecheck)  SKIP_TYPECHECK=1; shift 1 ;;
        --skip-integration)
            # The human's choice alone — on a network too slow to reach the test database.
            # The integration gate runs its coverage check and skips the tests; the reason
            # lands in the commit message. /deploy's full suite still runs them
            # (gates.sh run_integration_gate).
            export GITFLOW_SKIP_INTEGRATION="${2:-}"
            if [ -z "$GITFLOW_SKIP_INTEGRATION" ]; then
                echo "ship-main.sh: --skip-integration needs the human's reason for skipping the integration tests" >&2
                exit 2
            fi
            shift 2 ;;
        --notes) NOTES_DIR="$2"; shift 2 ;;
        --complete)
            COMPLETE_ISSUES=$(parse_issue_csv "$2")
            if [ -z "$COMPLETE_ISSUES" ]; then
                echo "ship-main.sh: --complete needs issue numbers (got '$2')" >&2
                exit 2
            fi
            shift 2 ;;
        *) echo "ship-main.sh: unknown option: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$MESSAGE" ]; then
    echo "ship-main.sh: --message is required" >&2
    exit 2
fi

# --- Guardrail: must be on main/master ------------------------------------
CURRENT_BRANCH=$(git branch --show-current)
if ! is_protected_branch "$CURRENT_BRANCH"; then
    echo "ship-main.sh: refusing — /ship-main only runs on main (you are on '$CURRENT_BRANCH')." >&2
    echo "  /ship-main is the deliberate direct-to-main exception for infra/emergency work." >&2
    echo "  For feature work on a branch, use /commit." >&2
    exit 3
fi

# A --complete number that is not linked here fails now, before anything is
# committed or pushed.
if [ -n "$COMPLETE_ISSUES" ] && ! validate_complete_issues "$COMPLETE_ISSUES" "$CURRENT_BRANCH"; then
    exit 2
fi

# The commit any unpushed checkpoints sit on. The gates judge the folded content
# against it; the fold itself waits until they have all passed.
FOLD_BASE=$(checkpoint_fold_base)

# --- Strict: only docs go straight to main ---------------------------------
# Under ASSURANCE_LEVEL=strict (settings.sh) every change to what runs reaches main
# through a PR, where CI records the full suite. Docs are the documentation half of
# deploy-org.sh's combo classification: anything under project-documentation/, and any
# Markdown file. The change is the folded content against FOLD_BASE plus every
# untracked file.
if ! ASSURANCE_LEVEL=$(kit_setting ASSURANCE_LEVEL); then
    exit 2
fi
if [ "$ASSURANCE_LEVEL" = "strict" ]; then
    if ! SHIP_CHANGED=$(git diff --name-only "$FOLD_BASE" 2>&1) || ! SHIP_UNTRACKED=$(git ls-files --others --exclude-standard 2>&1); then
        echo "ship-main.sh: could not list what this change touches — nothing was shipped." >&2
        exit 16
    fi
    NOT_DOCS=$(printf '%s\n%s\n' "$SHIP_CHANGED" "$SHIP_UNTRACKED" | awk 'NF' | sort -u \
        | { grep -vE '^project-documentation/|\.md$' || true; })
    if [ -n "$NOT_DOCS" ]; then
        echo "ship-main.sh: ASSURANCE_LEVEL=strict — /ship-main ships docs only (project-documentation/ and Markdown), and this change touches:" >&2
        printf '%s\n' "$NOT_DOCS" | sed 's/^/  /' >&2
        echo "  Ship it through /commit and a PR, whose CI runs the full suite. Nothing was shipped." >&2
        exit 16
    fi
    echo "gitflow: ship-main: ASSURANCE_LEVEL=strict — docs only, as strict allows." >&2
fi

# --- Infrastructure: Terraform reaches main only through /deploy ----------
# /deploy applies a Terraform PR before merging it, so main holds only what is
# live. Terraform shipped straight to main would be code nobody applied.
if repo_holds_infra; then
    if ! ORG_ROOTS=$(bash .claude/skills/terraform/scripts/changed-roots.sh "$FOLD_BASE" 2>/dev/null); then
        echo "ship-main.sh: could not tell whether this change touches Terraform — nothing was shipped." >&2
        exit 14
    fi
    # Every change to AWS goes through /deploy's apply. A root the change touches may
    # ship here only when its plan, with the change in place, is "No changes".
    CHANGING=""
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        if [ ! -d "infra/terraform/$root" ] \
           || ! .claude/skills/terraform/scripts/tf.sh "$root" init -input=false -no-color >/dev/null 2>&1; then
            CHANGING="$CHANGING $root"
            continue
        fi
        if .claude/skills/terraform/scripts/tf.sh "$root" plan -detailed-exitcode -input=false -lock=false -no-color >/dev/null 2>&1; then
            plan_rc=0
        else
            plan_rc=$?
        fi
        [ "$plan_rc" -eq 0 ] || CHANGING="$CHANGING $root"
    done <<< "$ORG_ROOTS"
    if [ -n "$CHANGING" ]; then
        echo "ship-main.sh: this change would change AWS, or could not be planned, in:$CHANGING — Terraform that changes AWS goes through /open-pr and /deploy, which applies it before it reaches main. Nothing was shipped." >&2
        exit 14
    fi
fi

# Typecheck, biome, knip, semgrep and the integration tier. gates.sh holds each gate
# and why it is shaped the way it is. Only the typecheck honours --skip-typecheck. Biome, knip and
# semgrep always run: this commits straight to main, so a finding that slips
# through does not wait on a branch for review — it lands on the default branch
# and breaks CI for everyone.
run_typecheck_gate "$SKIP_TYPECHECK" "shipping to main (or --skip-typecheck for a true emergency)" || exit $?
run_biome_gate "shipping to main" || exit $?
run_knip_gate "shipping to main" || exit $?
run_design_gate "$FOLD_BASE" "shipping to main" || exit $?
run_semgrep_gate "$FOLD_BASE" "shipping to main" || exit $?
run_terraform_gate "$FOLD_BASE" "shipping to main" || exit $?
run_terraform_lock_gate "$FOLD_BASE" "shipping to main" || exit $?
run_project_gate "$FOLD_BASE" "shipping to main" || exit $?
run_integration_gate "$FOLD_BASE" "shipping to main" || exit $?
if [ -n "${GITFLOW_SKIP_INTEGRATION:-}" ]; then
    MESSAGE="${MESSAGE}"$'\n\n'"Integration-tests-skipped: ${GITFLOW_SKIP_INTEGRATION}"
fi

# The headless reviews, side by side — rule prose against the rule-authoring standard,
# new parts against the UI inventory, UI changes against the design system, changed
# Drizzle `sql` templates for a table or column typed as text (drizzle.md §I), and the
# tests of changed TypeScript against the kit's criteria for what earns a test. gates.sh
# runs them; each reuses its own earlier pass when its input is unchanged.
run_headless_reviews "$FOLD_BASE" "shipping to main" || exit 4

# --- Fold checkpoints, stage + commit directly on main ---------------------
fold_checkpoints "$FOLD_BASE"
git add -A
if git diff --cached --quiet; then
    echo "gitflow: nothing to commit." >&2
    exit 5
fi

# --- Name the complete issues in the commit itself -------------------------
# /work <issue#> parks its link here rather than cutting a branch, so ship-main
# is the path that consumes it — but only for the issues that are code complete.
# Shipping part of the work to main must not name an unfinished issue: the
# `Closes` line is what /deploy reads to move an issue to the deploy status, and
# on a repository with auto-close on, GitHub closes it on this push. Incomplete
# issues stay parked on main for the work that finishes them.
SHIP_CLOSE_ISSUES="$(read_branch_complete_issues "$CURRENT_BRANCH") $COMPLETE_ISSUES"
SHIP_CLOSE_ISSUES=$(printf '%s' "$SHIP_CLOSE_ISSUES" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed -E 's/ +$//')
SHIP_CLOSES_LINE=$(closes_line_for_issues "$SHIP_CLOSE_ISSUES")
# Each of them reaches Staged below, so each needs its comment written now,
# before the commit.
if [ -n "$SHIP_CLOSE_ISSUES" ] && ! require_staged_notes "$SHIP_CLOSE_ISSUES" "$NOTES_DIR" "$CURRENT_BRANCH"; then
    exit 2
fi
if [ -n "$SHIP_CLOSES_LINE" ]; then
    MESSAGE="$MESSAGE

$SHIP_CLOSES_LINE"
    echo "gitflow: adding '$SHIP_CLOSES_LINE' for the issues marked code complete." >&2
fi

echo "gitflow: ship-main — committing directly on $CURRENT_BRANCH: $MESSAGE" >&2
git commit --no-verify -m "$MESSAGE

Co-Authored-By: $MODEL_NAME <noreply@anthropic.com>"

# --- Push to main; rebase onto origin/main if it advanced -----------------
PUSH_ERR=$(mktemp)
if git push origin "$CURRENT_BRANCH" 2>"$PUSH_ERR"; then
    rm -f "$PUSH_ERR"
    echo "gitflow: pushed directly to $CURRENT_BRANCH." >&2
else
    if grep -qiE "non-fast-forward|fetch first|behind|rejected" "$PUSH_ERR"; then
        rm -f "$PUSH_ERR"
        echo "gitflow: origin/$CURRENT_BRANCH advanced — rebasing the ship-main commit onto it..." >&2
        if ! git pull --rebase origin "$CURRENT_BRANCH" >&2; then
            echo "ship-main.sh: rebase hit conflicts. Resolve them, then: git push origin $CURRENT_BRANCH" >&2
            exit 6
        fi
        if ! git push origin "$CURRENT_BRANCH" >&2; then
            echo "ship-main.sh: push failed after rebase — resolve manually." >&2
            exit 6
        fi
        echo "gitflow: pushed directly to $CURRENT_BRANCH (after rebase)." >&2
    else
        cat "$PUSH_ERR" >&2
        rm -f "$PUSH_ERR"
        echo "ship-main.sh: push to $CURRENT_BRANCH failed (see above)." >&2
        exit 6
    fi
fi

# Consumed: the Closes line now sits on a commit on the default branch. Staged
# first (marking needs the link), then unlink exactly those issues so they
# cannot re-attach to unrelated later work; incomplete ones stay parked. Placed
# after BOTH push paths — every failing path above exits, so reaching here
# means the push landed. Unlinking happens even when the board update fails:
# the commit already names the issue, and a second ship-main must not name it
# again. Written as `if`, not `[ … ] && …`: under `set -e` a false test as the
# last statement of the block aborts the script (bash-rules.md §III).
if [ -n "$SHIP_CLOSE_ISSUES" ]; then
    STAGE_RC=0
    stage_complete_issues "$SHIP_CLOSE_ISSUES" "$CURRENT_BRANCH" || STAGE_RC=$?
    NOTES_RC=0
    if [ "$STAGE_RC" -eq 0 ]; then
        post_staged_notes "$SHIP_CLOSE_ISSUES" "$NOTES_DIR" "$CURRENT_BRANCH" || NOTES_RC=$?
    fi
    unlink_issues_from_branch "$SHIP_CLOSE_ISSUES" "$CURRENT_BRANCH"
    if [ "$STAGE_RC" -ne 0 ]; then
        echo "ship-main.sh: the commit is live on $CURRENT_BRANCH; only the board update failed. Fix the cause —" >&2
        echo "  the next /deploy still moves $(format_issue_refs "$SHIP_CLOSE_ISSUES") to the deploy status." >&2
        exit 11
    fi
    echo "gitflow: code complete → Staged: $(format_issue_refs "$SHIP_CLOSE_ISSUES")." >&2
    if [ "$NOTES_RC" -ne 0 ]; then
        echo "ship-main.sh: the commit is live and the board updated; only a Staged comment failed (see above)." >&2
        exit 13
    fi
fi

echo "gitflow: ship-main complete — live on $CURRENT_BRANCH. (No PR, no CI — it's an exception commit.)" >&2
report_ui_pending
