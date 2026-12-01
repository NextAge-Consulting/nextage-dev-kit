#!/bin/bash

# Block hand-authoring of Drizzle migration bookkeeping.
#
# Drizzle's migration state is three coupled files per migration: the `.sql`,
# its `meta/NNNN_snapshot.json`, and an entry in `meta/_journal.json`. Only
# `drizzle-kit generate` (use `--custom` for data-only migrations) writes all
# three atomically. Hand-editing the journal or a snapshot, or hand-creating a
# `.sql`, desyncs the snapshot chain — the next `db:generate` diffs against a
# missing/mismatched snapshot, which is painful to unravel.
#
# The guard judges the migrations folder, never who wrote it. It meets a change two ways:
#
#   - Claude's Edit, Write or MultiEdit, before the change lands. drizzle-kit never
#     writes through these tools, so one aimed at `meta/_journal.json` or a
#     `meta/*_snapshot.json` is a hand edit, and is blocked.
#   - A shell command's change, replayed here by bash-edit-guard.sh after it is on
#     disk (`bash_edit_replay: true`). drizzle-kit writes through the shell, and so
#     does `sed` on the journal, so the folder as it now stands is checked against
#     the journal HEAD holds:
#       1. every entry HEAD's journal has is unchanged, in order — the journal only grows;
#       2. each new entry has its `<tag>.sql` and its `meta/<idx>_snapshot.json`;
#       3. each new snapshot's `prevId` is the `id` of the snapshot before it;
#       4. a changed snapshot belongs to a journal entry.
#     drizzle-kit's output passes however the command around it was written.
#
# Either way, a `.sql` in a Drizzle migrations folder (one with meta/_journal.json)
# must be listed by the journal — one it does not list was hand-created. Writing or
# editing the body of a listed `.sql` is the correct workflow and passes.
#
# There is intentionally no bypass token: the legitimate path (db:generate, then
# Edit the generated .sql body) is always open, so a bypass is never needed.

# shellcheck source=guard-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/guard-lib.sh"

INPUT=$(cat)
require_tools PreToolUse jq
TOOL_NAME=$(printf '%s' "$INPUT" | jq -r '.tool_name' 2>/dev/null)

# Only the file-writing tools carry a file_path we guard. MultiEdit carries one too,
# and omitting it here let a multi-edit walk straight past this guard.
case "$TOOL_NAME" in
    Edit|Write|MultiEdit) ;;
    *) exit 0 ;;
esac

FILE_PATH=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // ""' 2>/dev/null)
[ -z "$FILE_PATH" ] && exit 0
# A Windows path (`C:\…\migrations\…`) matches the patterns below once normalized.
FILE_PATH=$(path_spelling "$FILE_PATH")
REPLAY=$(printf '%s' "$INPUT" | jq -r '.bash_edit_replay // false' 2>/dev/null)

# The reason rides through a JSON encoder: a path can carry quotes or backslashes, and
# an unparseable deny is silently discarded.
deny() {
    jq -cn --arg r "$1" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
    exit 0
}

GUIDANCE="Never hand-author Drizzle migration files. Run \`npm run db:generate\` (add \`--custom --name=<name>\` for a data-only migration) to scaffold the .sql + snapshot + journal entry together, then Edit ONLY the generated .sql body. See constitution §XI (canonical path, not the quick hack)."

snapshot_name() { printf '%04d_snapshot.json' "$1"; }

# Print one line per way the migrations folder $1 breaks the chain, measured against the
# journal HEAD holds. Nothing printed means the folder is sound.
chain_problems() {
    local dir=$1 journal="$1/meta/_journal.json" head entries count i idx tag snap prev want got
    if [ ! -f "$journal" ]; then
        git -C "$dir" cat-file -e HEAD:./meta/_journal.json 2>/dev/null \
            && echo "meta/_journal.json was deleted."
        return
    fi
    if ! jq -e '.entries | type == "array"' "$journal" >/dev/null 2>&1; then
        echo "meta/_journal.json is not a valid Drizzle journal."
        return
    fi
    head=$(git -C "$dir" show HEAD:./meta/_journal.json 2>/dev/null)
    printf '%s' "$head" | jq -e '.entries | type == "array"' >/dev/null 2>&1 || head='{"entries":[]}'

    # 1. The journal only grows: HEAD's entries are still there, unchanged, in order.
    got=$(jq -r --argjson head "$head" '
        .entries as $now
        | [$head.entries | to_entries[] | select($now[.key] != .value) | .value.tag][0] // empty' "$journal")
    if [ -n "$got" ]; then
        echo "The journal entry \"$got\" that HEAD has was changed or removed — the journal only grows."
        return
    fi

    # 2 and 3. Each new entry has its .sql and snapshot, and its snapshot chains.
    count=$(printf '%s' "$head" | jq '.entries | length')
    entries=$(jq -r --argjson n "$count" '.entries[$n:][] | "\(.idx)\t\(.tag)"' "$journal")
    [ -z "$entries" ] && return
    while IFS=$'\t' read -r idx tag; do
        if ! [[ "$idx" =~ ^[0-9]+$ ]]; then
            echo "The journal entry \"$tag\" has no numeric idx."
            continue
        fi
        i=$((10#$idx))
        [ -f "$dir/$tag.sql" ] || echo "The journal entry \"$tag\" has no $tag.sql."
        snap="$dir/meta/$(snapshot_name "$i")"
        if [ ! -f "$snap" ]; then
            echo "The journal entry \"$tag\" has no meta/$(snapshot_name "$i")."
            continue
        fi
        [ "$i" -eq 0 ] && continue
        prev="$dir/meta/$(snapshot_name $((i - 1)))"
        want=$(jq -r '.id // empty' "$prev" 2>/dev/null)
        got=$(jq -r '.prevId // empty' "$snap" 2>/dev/null)
        if [ -z "$want" ] || [ "$got" != "$want" ]; then
            echo "meta/$(snapshot_name "$i") does not follow meta/$(snapshot_name $((i - 1))): its prevId is not that snapshot's id."
        fi
    done <<< "$entries"
}

# A .sql in a Drizzle folder that the journal does not list. Prints the deny reason.
unlisted_sql() {
    local journal="${FILE_PATH%/*}/meta/_journal.json" tag
    # Only treat it as Drizzle if the journal exists — avoids false positives on
    # unrelated tools that keep hand-written .sql migrations.
    [ -f "$journal" ] || return 1
    tag=${FILE_PATH##*/}; tag=${tag%.sql}
    jq -e --arg t "$tag" 'any(.entries[]?; .tag == $t)' "$journal" >/dev/null 2>&1 && return 1
    printf '%s' "🚫 DRIZZLE MIGRATION BLOCKED

$FILE_PATH would be a hand-created Drizzle migration: its dir has meta/_journal.json, and the journal has no entry for it. Creating the .sql without the matching snapshot + journal entry breaks db:generate.

$GUIDANCE"
}

IS_JOURNAL=0; IS_SNAPSHOT=0; IS_SQL=0
printf '%s' "$FILE_PATH" | grep -qE '/migrations/meta/_journal\.json$' && IS_JOURNAL=1
printf '%s' "$FILE_PATH" | grep -qE '/migrations/meta/[^/]*_snapshot\.json$' && IS_SNAPSHOT=1
printf '%s' "$FILE_PATH" | grep -qE '/migrations/[^/]+\.sql$' && IS_SQL=1

# --- Claude's own Edit/Write: the journal and snapshots are never hand-touched ---
if [ "$REPLAY" != "true" ]; then
    [ "$IS_JOURNAL" = 1 ] && deny "🚫 DRIZZLE JOURNAL BLOCKED

$FILE_PATH is Drizzle's migration journal — hand-editing it desyncs the snapshot chain.

$GUIDANCE"
    [ "$IS_SNAPSHOT" = 1 ] && deny "🚫 DRIZZLE SNAPSHOT BLOCKED

$FILE_PATH is a Drizzle schema snapshot — it is generated, never hand-written.

$GUIDANCE"
    if [ "$IS_SQL" = 1 ] && reason=$(unlisted_sql); then deny "$reason"; fi
    exit 0
fi

# --- A shell command's change, already on disk: judge the folder it left ---
if [ "$IS_SQL" = 1 ]; then
    if reason=$(unlisted_sql); then deny "$reason"; fi
    exit 0
fi
[ "$IS_JOURNAL" = 1 ] || [ "$IS_SNAPSHOT" = 1 ] || exit 0
MIG_DIR=${FILE_PATH%/meta/*}

PROBLEMS=$(chain_problems "$MIG_DIR")
if [ "$IS_SNAPSHOT" = 1 ] && [ -f "$FILE_PATH" ] && [ -f "$MIG_DIR/meta/_journal.json" ]; then
    n=${FILE_PATH##*/}; n=${n%%_*}
    if ! [[ "$n" =~ ^[0-9]+$ ]] \
       || ! jq -e --argjson i "$((10#$n))" 'any(.entries[]?; .idx == $i)' "$MIG_DIR/meta/_journal.json" >/dev/null 2>&1; then
        PROBLEMS="${PROBLEMS:+$PROBLEMS
}${FILE_PATH##*/} belongs to no journal entry."
    fi
fi
[ -z "$PROBLEMS" ] && exit 0

deny "🚫 DRIZZLE MIGRATION CHAIN BROKEN

A shell command left $MIG_DIR in a state drizzle-kit never writes:
$(printf '%s\n' "$PROBLEMS" | sed 's/^/  - /')

Put the folder back as drizzle-kit wrote it (\`git diff -- $MIG_DIR\` shows what changed). $GUIDANCE"
