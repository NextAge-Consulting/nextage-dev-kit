#!/bin/bash
# gitflow commit: full conventional commit with AI-generated message.
# Usage: commit.sh --message "<full conventional message>" [--model "Claude Opus 4.7"] [--skip-typecheck]
#                  [--complete "<N[,N…]>" --notes <dir>]
#                  [--skip-review-wait "<the human's reason>"]
#                  [--skip-integration "<the human's reason>"]
#        commit.sh --push-only
#
# Modes:
#   default     — typecheck, stage all, commit, push (the normal /commit flow)
#   --push-only — skip typecheck/stage/commit; push current HEAD via safe_push.
#                 Use when a prior /commit succeeded at commit but failed at push
#                 (e.g. bogus upstream inherited from the start-point, transient
#                 network failure). No-op if HEAD == @{u}.
#
# Responsibilities (default mode):
#   - Auto-create or rename branch as needed (see Branch behavior below)
#   - Run project-type-appropriate typecheck (unless --skip-typecheck)
#   - Fold any unpushed /checkpoint commits into this one (after every gate)
#   - Stage all changes
#   - Commit with --no-verify (validation is done by this script)
#   - Push to origin via safe_push (sets upstream correctly on first push)
#   - Mark the --complete issues code complete and move them to Staged. The
#     slash command decides which linked issues are complete; this script only
#     acts on that decision, and only after the push has landed.
#   - Post each newly staged issue's comment from <notes_dir>/<N>.md. Refuses to
#     run at all, before committing, when one is missing.
#
# Branch behavior:
#   - On main/master: derive <type>/<slug> from message, create branch, commit on it.
#     Checkpoint commits on main move to the new branch; local main is reset to
#     the commit they sat on, so main never keeps a checkpoint.
#   - On a wip/ branch `/work --worktree` cut, still unpushed: rename it to the
#     <type>/<slug> derived from the message, then commit on it. Once pushed, the
#     name stays.
#   - On any other branch: commit in place.
#
# Not responsibilities:
#   - Changelog: /deploy is its only writer, under the project's own rule
#   - Version bump + tag: handled by /deploy (local, human-in-the-loop) — not by any GitHub Action

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./branch_helpers.sh
source "$SCRIPT_DIR/branch_helpers.sh"
# shellcheck source=./issue_helpers.sh
source "$SCRIPT_DIR/issue_helpers.sh"
# shellcheck source=./gates.sh
source "$SCRIPT_DIR/gates.sh"

MESSAGE=""
MODEL_NAME="Claude"
SKIP_TYPECHECK=0
PUSH_ONLY=0
REVIEW=0
NO_REVIEW=0
COMPLETE_ISSUES=""
NOTES_DIR=""
SKIP_REVIEW_WAIT=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --message)         MESSAGE="$2"; shift 2 ;;
        --model)           MODEL_NAME="$2"; shift 2 ;;
        --skip-typecheck)  SKIP_TYPECHECK=1; shift 1 ;;
        --push-only)       PUSH_ONLY=1; shift 1 ;;
        --review)          REVIEW=1; shift 1 ;;
        --no-review)       NO_REVIEW=1; shift 1 ;;
        --notes)           NOTES_DIR="$2"; shift 2 ;;
        --skip-integration)
            # The human's choice alone — on a network too slow to reach the test database.
            # The integration gate runs its coverage check and skips the tests; the reason
            # lands in the commit message. The full suite at the pull request and /deploy
            # still runs them (gates.sh run_integration_gate).
            export GITFLOW_SKIP_INTEGRATION="${2:-}"
            if [ -z "$GITFLOW_SKIP_INTEGRATION" ]; then
                echo "commit.sh: --skip-integration needs the human's reason for skipping the integration tests" >&2
                exit 2
            fi
            shift 2 ;;
        --skip-review-wait)
            SKIP_REVIEW_WAIT="${2:-}"
            if [ -z "$SKIP_REVIEW_WAIT" ]; then
                echo "commit.sh: --skip-review-wait needs the human's reason for committing past the review" >&2
                exit 2
            fi
            shift 2 ;;
        --complete)
            COMPLETE_ISSUES=$(parse_issue_csv "$2")
            if [ -z "$COMPLETE_ISSUES" ]; then
                echo "commit.sh: --complete needs issue numbers (got '$2')" >&2
                exit 2
            fi
            shift 2 ;;
        *) echo "commit.sh: unknown option: $1" >&2; exit 2 ;;
    esac
done

if [ "$REVIEW" -eq 1 ] && [ "$NO_REVIEW" -eq 1 ]; then
    echo "commit.sh: --review and --no-review are mutually exclusive" >&2
    exit 2
fi

# ─── Mode: --push-only (retry push for an already-committed branch) ───────
# This exists for the case where a prior /commit landed the commit locally
# but the push step failed (typical cause: bogus upstream config from
# a branch cut from origin/main inherited branch.<name>.merge pointing at
# refs/heads/main, then plain `git push` fails under push.default=simple).
# safe_push corrects the upstream and pushes.
if [ "$PUSH_ONLY" -eq 1 ]; then
    if [ -n "$MESSAGE" ] || [ "$SKIP_TYPECHECK" -eq 1 ] || [ -n "$COMPLETE_ISSUES" ]; then
        echo "commit.sh: --push-only is exclusive with --message / --skip-typecheck / --complete" >&2
        exit 2
    fi
    CURRENT_BRANCH=$(git branch --show-current)
    if [ -z "$CURRENT_BRANCH" ]; then
        echo "commit.sh: --push-only requires a named branch (detached HEAD)" >&2
        exit 3
    fi
    # Clean-tree check: no working / staged diff AND no untracked files
    # (excluding .gitignore'd). Mirrors tree_is_clean in work.sh for
    # consistency — untracked files often signal a half-finished resolution
    # that the user didn't realize was incomplete, and --push-only pushing
    # HEAD without them silently strands the work locally.
    if ! git diff --quiet 2>/dev/null \
       || ! git diff --cached --quiet 2>/dev/null \
       || [ -n "$(git ls-files --others --exclude-standard 2>/dev/null)" ]; then
        echo "commit.sh: --push-only refuses to run with uncommitted or untracked changes." >&2
        echo "  Either /commit (regular flow), or stash/discard/.gitignore the leftovers first." >&2
        exit 5
    fi
    echo "gitflow: --push-only — pushing $CURRENT_BRANCH via safe_push." >&2
    # shellcheck disable=SC2119 # safe_push takes no args by design (reads current branch + upstream from git state)
    safe_push
    echo "gitflow: push complete on $CURRENT_BRANCH." >&2
    exit 0
fi

if [ -z "$MESSAGE" ]; then
    echo "commit.sh: --message is required (unless --push-only)" >&2
    exit 2
fi

CURRENT_BRANCH=$(git branch --show-current)

# A --complete number that is not linked here fails now, before anything is
# committed. The links are still on this branch — migration below carries them.
if [ -n "$COMPLETE_ISSUES" ] && ! validate_complete_issues "$COMPLETE_ISSUES" "$CURRENT_BRANCH"; then
    exit 2
fi
# Every issue about to reach Staged needs its comment written first.
if [ -n "$COMPLETE_ISSUES" ] && ! require_staged_notes "$COMPLETE_ISSUES" "$NOTES_DIR" "$CURRENT_BRANCH"; then
    exit 2
fi

# A main that moved since this work began is reported now — on main that means
# BEFORE a branch is cut from a stale copy. A warning, never a block: most drift
# merges cleanly, and /merge refuses the drift that does not.
main_drift_report main commit.sh || true

# The commit any unpushed checkpoints sit on. Every gate below judges the
# folded content against it; the fold itself waits until they have all passed.
FOLD_BASE=$(checkpoint_fold_base)

# Branch resolution. A new branch is cut from main, and from a branch whose PR was
# handed to someone else: that PR is theirs to review, so new work stacks on top of
# it rather than landing in it. A PR assigned to you, or to nobody, takes the commit.
HANDED_TO=""
if ! is_protected_branch "$CURRENT_BRANCH"; then
    set +e
    HANDED_TO=$(pr_handed_off "$CURRENT_BRANCH")
    handoff_rc=$?
    set -e
    if [ "$handoff_rc" -eq 2 ]; then
        HANDED_TO=""
        echo "commit.sh: could not ask GitHub who has this branch's PR; committing on $CURRENT_BRANCH." >&2
        echo "  If its PR was handed to someone else, this commit joins their review." >&2
    elif [ "$handoff_rc" -ne 0 ]; then
        HANDED_TO=""
    fi
fi

# A Gemini review this PR still owes — asked for and not back, or back and not
# triaged — stops the commit before anything is written: a commit now would leave
# that review behind, and one with --review would ask for a second on top of it.
# The fix for whatever is failing is made in the tree while the review is awaited,
# and lands with /triage's commit. --skip-review-wait is the human's decision alone;
# its reason is recorded in the commit and on the PR.
REVIEW_PR=""
if ! is_protected_branch "$CURRENT_BRANCH" && [ -z "$HANDED_TO" ] && command -v gh >/dev/null 2>&1 \
   && [ "$(jq -r '.GEMINI_NOT_INSTALLED // ""' "$(git rev-parse --show-toplevel)/.claude/sync-substitutions.json" 2>/dev/null)" != "true" ]; then
    REVIEW_PR=$(open_pr_for_branch "$CURRENT_BRANCH")
fi
if [ -n "$REVIEW_PR" ]; then
    set +e
    owed=$(review_owed "$REVIEW_PR")
    owed_rc=$?
    set -e
    if [ "$owed_rc" -eq 2 ]; then
        owed="GitHub could not be asked whether PR #$REVIEW_PR's Gemini review is done"
        owed_rc=0
    fi
    if [ "$owed_rc" -eq 0 ] && [ -z "$SKIP_REVIEW_WAIT" ]; then
        echo "commit.sh: not committing — $owed (PR #$REVIEW_PR)." >&2
        echo "  Keep any fix in the tree, uncommitted, and finish the review cycle:" >&2
        echo "    - review not back yet: .claude/skills/gitflow/scripts/wait-for-pr-ready.sh --pr $REVIEW_PR --review-only" >&2
        echo "    - review back: /triage — its one commit carries this fix too" >&2
        echo "  Committing past it is the human's call: --skip-review-wait \"<their reason>\"." >&2
        exit 14
    fi
    if [ "$owed_rc" -eq 0 ]; then
        echo "gitflow: committing past the review — $owed. Reason: $SKIP_REVIEW_WAIT" >&2
        MESSAGE="${MESSAGE}"$'\n\n'"Review-wait-skipped: ${SKIP_REVIEW_WAIT}"
    else
        SKIP_REVIEW_WAIT=""
    fi
fi

if is_protected_branch "$CURRENT_BRANCH" || [ -n "$HANDED_TO" ]; then
    TARGET_NAME=$(resolve_collision "$(derive_branch_from_message "$MESSAGE")")
    if [ -n "$HANDED_TO" ]; then
        echo "gitflow: $CURRENT_BRANCH's PR is with @${HANDED_TO// /, @} — stacking $TARGET_NAME on it for this commit." >&2
    else
        echo "gitflow: on $CURRENT_BRANCH — auto-creating $TARGET_NAME for commit." >&2
    fi
    PREVIOUS_BRANCH="$CURRENT_BRANCH"
    create_and_switch "$TARGET_NAME"
    CURRENT_BRANCH="$TARGET_NAME"
    # The checkpoints now live on the new branch, so main goes back to the
    # commit they sat on. Done here rather than at the fold: a gate that fails
    # below must not leave main still carrying them.
    if [ "$FOLD_BASE" != "$(git rev-parse HEAD)" ]; then
        git branch -f "$PREVIOUS_BRANCH" "$FOLD_BASE"
    fi
    if [ -n "$HANDED_TO" ]; then
        # The handed-off PR keeps the issues it closes; only those linked since go along.
        set_branch_parent "$CURRENT_BRANCH" "$PREVIOUS_BRANCH"
        carry_incomplete_issues "$PREVIOUS_BRANCH" "$CURRENT_BRANCH"
    else
        # /work <issue#> parks its link on main rather than cutting a branch, so the
        # branch created HERE is the one the issue belongs to.
        migrate_branch_linked_issues "$PREVIOUS_BRANCH" "$CURRENT_BRANCH"
    fi
elif is_wip_branch "$CURRENT_BRANCH" && wip_branch_unpushed "$CURRENT_BRANCH"; then
    # A worktree's placeholder branch takes the name /commit would have cut from main.
    # `git branch -m` carries the branch's config section — its issue links — along.
    TARGET_NAME=$(resolve_collision "$(derive_branch_from_message "$MESSAGE")")
    echo "gitflow: renaming $CURRENT_BRANCH to $TARGET_NAME from the commit message." >&2
    git branch -m "$CURRENT_BRANCH" "$TARGET_NAME"
    CURRENT_BRANCH="$TARGET_NAME"
fi

# Typecheck, biome, knip, semgrep, terraform fmt and the integration tier — gates.sh holds each gate and why it
# is shaped the way it is.
run_typecheck_gate "$SKIP_TYPECHECK" "committing" || exit $?
run_biome_gate "committing" || exit $?
run_knip_gate "committing" || exit $?
run_design_gate "$FOLD_BASE" "committing" || exit $?
run_semgrep_gate "$FOLD_BASE" "committing" || exit $?
run_terraform_gate "$FOLD_BASE" "committing" || exit $?
run_terraform_lock_gate "$FOLD_BASE" "committing" || exit $?
run_project_gate "$FOLD_BASE" "committing" || exit $?
run_integration_gate "$FOLD_BASE" "committing" || exit $?
if [ -n "${GITFLOW_SKIP_INTEGRATION:-}" ]; then
    MESSAGE="${MESSAGE}"$'\n\n'"Integration-tests-skipped: ${GITFLOW_SKIP_INTEGRATION}"
fi

# The headless reviews, side by side — rule prose against the rule-authoring standard,
# new parts against the UI inventory, UI changes against the design system, changed
# Drizzle `sql` templates for a table or column typed as text (drizzle.md §I), and the
# tests of changed TypeScript against the kit's criteria for what earns a test. gates.sh
# runs them; each reuses its own earlier pass when its input is unchanged.
run_headless_reviews "$FOLD_BASE" "committing" || exit 4

# Every gate passed — fold the checkpoints, then stage everything.
fold_checkpoints "$FOLD_BASE"
git add -A

# Abort if nothing staged (avoid empty commits)
if git diff --cached --quiet; then
    echo "gitflow: nothing to commit." >&2
    exit 5
fi

# Commit with --no-verify (validation already run above)
echo "gitflow: committing on $CURRENT_BRANCH: $MESSAGE" >&2
git commit --no-verify -m "$MESSAGE

Co-Authored-By: $MODEL_NAME <noreply@anthropic.com>"

# Push via safe_push — handles missing-upstream AND wrong-upstream (e.g.
# origin/main inherited from the branch's start-point).
# shellcheck disable=SC2119 # safe_push takes no args by design (reads current branch + upstream from git state)
safe_push

# Code complete → Staged, now that the commit is on origin.
if [ -n "$COMPLETE_ISSUES" ]; then
    if ! stage_complete_issues "$COMPLETE_ISSUES" "$CURRENT_BRANCH"; then
        echo "commit.sh: the commit and push landed; only the board update failed. Fix the cause —" >&2
        echo "  /open-pr sets every linked issue to Staged again." >&2
        exit 11
    fi
    echo "gitflow: code complete → Staged: $(format_issue_refs "$COMPLETE_ISSUES")." >&2
    if ! post_staged_notes "$COMPLETE_ISSUES" "$NOTES_DIR" "$CURRENT_BRANCH"; then
        echo "commit.sh: the commit, push and board update landed; only a Staged comment failed (see above)." >&2
        exit 13
    fi
fi

# Trigger Gemini re-review on the new HEAD ONLY when --review was passed.
# Gemini Code Assist's auto-review on PR open is disabled in the kit's
# .gemini/config.yaml; reviews fire only via explicit `/gemini review`
# comment. The slash-command handler (.claude/commands/commit.md) prompts
# the user when neither --review nor --no-review was passed and a PR is
# open, then re-invokes with the appropriate flag — so by the time this
# script runs, the choice is already made.
#
# Posting via `gh pr comment` lands under the developer's GitHub identity
# (not a `[bot]` user), bypassing Gemini's loop-prevention filter.
#
# Skipped when:
#   - --no-review was passed (or --review wasn't), regardless of repo state
#   - GEMINI_NOT_INSTALLED="true" in .claude/sync-substitutions.json
#   - No open PR for the current branch (nothing to comment on)
#   - `gh` CLI is not on PATH
#
# Fail-loud on post failure: if the user asked for a review and the comment
# didn't land, the downstream wait-for-pr-ready.sh gate will see no trigger
# and proceed CI-only — the user would silently lose Gemini coverage on
# this commit. Surface immediately.
if [ "$REVIEW" -eq 1 ]; then
    trigger_gemini_review() {
        command -v gh >/dev/null 2>&1 || {
            echo "commit.sh: --review passed but gh CLI is not on PATH — cannot post /gemini review." >&2
            return 9
        }
        local project_root subs_file gemini_skip pr_number
        project_root=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
        subs_file="${project_root}/.claude/sync-substitutions.json"
        if [ -f "$subs_file" ]; then
            gemini_skip=$(jq -r '.GEMINI_NOT_INSTALLED // ""' "$subs_file" 2>/dev/null || echo "")
            if [ "$gemini_skip" = "true" ]; then
                echo "gitflow: GEMINI_NOT_INSTALLED=true — skipping /gemini review trigger despite --review" >&2
                return 0
            fi
        fi
        pr_number=$(gh pr list --head "$CURRENT_BRANCH" --state open --json number --jq '.[0].number // empty' 2>/dev/null)
        if [ -z "$pr_number" ]; then
            echo "gitflow: --review passed but no open PR for branch $CURRENT_BRANCH — skipping trigger." >&2
            return 0
        fi
        if post_gemini_review "$pr_number" >/dev/null 2>&1; then
            echo "gitflow: posted /gemini review on PR #$pr_number — Gemini will re-review within ~5 min" >&2
            return 0
        fi
        echo "commit.sh: failed to post /gemini review on PR #$pr_number." >&2
        echo "  Commit + push succeeded, but Gemini was NOT triggered. Post the comment manually" >&2
        echo "  or re-invoke /commit with --review (commit will be a no-op if HEAD == origin/branch)." >&2
        return 10
    }
    trigger_gemini_review || exit $?
fi

# A review wait skipped is said on the PR too, where its reviewer reads it.
if [ -n "$SKIP_REVIEW_WAIT" ]; then
    if ! printf 'Committed without waiting for the Gemini review: %s\n' "$SKIP_REVIEW_WAIT" \
            | gh pr comment "$REVIEW_PR" --body-file - >/dev/null 2>&1; then
        echo "commit.sh: the commit landed, but the skipped review wait could not be noted on PR #$REVIEW_PR." >&2
        echo "  Post it by hand: gh pr comment $REVIEW_PR --body \"Committed without waiting for the Gemini review: $SKIP_REVIEW_WAIT\"" >&2
    fi
fi

echo "gitflow: commit complete on $CURRENT_BRANCH." >&2
report_ui_pending
