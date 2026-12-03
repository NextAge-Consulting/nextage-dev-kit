#!/usr/bin/env bash
# Regression suite for ui-screen-guard.sh.
#
# The guard acts only on a change that GAINS a recipe pointer, and then denies ONCE per
# file per session and allows everything after, so every case
# runs under its own session id unless it is testing the cap. Fixtures are a temp project
# with its own references folder; nothing here reads the real repo.
set -uo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ui-screen-guard.sh"
fail=0
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp/t"; mkdir -p "$TMPDIR"
# shellcheck source=test-helpers.sh
source "$(dirname "$H")/test-helpers.sh"

P="$tmp/proj"; R="$P/.claude/skills/ui-patterns/references"
mkdir -p "$P/.git" "$R" "$P/apps/admin/src/routes" "$P/apps/portal/src/routes" "$P/src/lib"
cat > "$R/list-layout.md" <<'EOF'
---
kind: recipe
block-types: [ListScreen]
apps: [apps/admin, apps/portal]
---

# List layout

Columns follow `list-columns.md`. Portal-only rows follow `portal-rows.md`.
EOF
printf -- '---\nkind: behaviour\nblock-types: [Table]\napps: [apps/admin, apps/portal]\n---\n\n# List columns\n\nCOLUMNS-BODY.\n' > "$R/list-columns.md"
printf -- '---\nkind: behaviour\nblock-types: [Row]\napps: [apps/portal]\n---\n\n# Portal rows\n\nPORTAL-BODY.\n' > "$R/portal-rows.md"
printf -- '---\nkind: behaviour\nblock-types: cross-cutting\napps: [apps/admin]\n---\n\n# Saving\n\n  ## Indented heading\n\n  <!-- note -->\nEvery form saves on submit. More detail here.\n' > "$R/saving.md"
printf -- '---\nkind: behaviour\nblock-types: [Dialog]\n---\n\n# Dialogs\n\nDIALOG-BODY.\n' > "$R/dialogs.md"
SCREEN="$P/apps/admin/src/routes/things.tsx"
printf '// ui-recipe: list-layout.md\nexport const x = 1\n' > "$SCREEN"
printf '// ui-content\nexport const y = 1\n' > "$P/src/lib/helper.ts"
printf '// ui-recipe: missing-recipe.md\n' > "$P/apps/admin/src/routes/broken.tsx"

run(){ # $1=tool $2=file $3=session [$4=extra tool_input json]
  python3 -c '
import json,sys
ti={"file_path":sys.argv[2]}; ti.update(json.loads(sys.argv[4] or "{}"))
print(json.dumps({"tool_name":sys.argv[1],"tool_input":ti,"session_id":sys.argv[3],"cwd":sys.argv[5]}))
' "$1" "$2" "$3" "${4:-}" "$P" | CLAUDE_PROJECT_DIR="$P" "$H" 2>/dev/null
}
decision(){ run "$@" | python3 -c '
import json,sys
s=sys.stdin.read().strip()
if not s: print("allow"); raise SystemExit
try: print((json.loads(s).get("hookSpecificOutput") or {}).get("permissionDecision") or "allow")
except Exception: print("BADJSON")
'; }
reason(){ run "$@" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["hookSpecificOutput"]["permissionDecisionReason"])' 2>/dev/null; }
n=0
t(){ n=$((n+1)); d=$(decision "$2" "$3" "s$n-$RANDOM" "${5:-}")
     if [ "$d" = "$1" ]; then echo "  ✓ $4"; else echo "  ✗ FAIL (got $d, want $1) — $4"; fail=1; fi; }
has(){ if printf '%s' "$1" | grep -qF -- "$2"; then echo "  ✓ $3"; else echo "  ✗ FAIL — $3"; fail=1; fi; }
hasnt(){ if printf '%s' "$1" | grep -qF -- "$2"; then echo "  ✗ FAIL — $3"; fail=1; else echo "  ✓ $3"; fi; }

echo "MUST ALLOW — files that are not screens, and tools that do not write:"
t allow Edit "$P/src/lib/helper.ts"              'content file'
t allow Write "$P/apps/admin/src/new.ts"           'new file with no recipe header' '{"content":"export {}\n"}'
t allow Edit "$P/apps/admin/src/routes/broken.tsx" 'a recipe the references do not hold'
t allow Read "$SCREEN"                            'Read'
t allow Bash "$SCREEN"                            'Bash'
t allow Edit "$SCREEN"                            'an edit to a screen that already has its pointer' '{"old_string":"x = 1","new_string":"x = 2"}'
t allow MultiEdit "$SCREEN"                       'a MultiEdit to a screen that already has its pointer' '{"edits":[{"old_string":"x = 1","new_string":"x = 2"}]}'
t allow Write "$SCREEN"                           'rewriting a screen that keeps its pointer' '{"content":"// ui-recipe: list-layout.md\nexport const x = 2\n"}'
t allow Edit "$SCREEN"                            'an edit whose text carries the pointer on both sides' '{"old_string":"// ui-recipe: list-layout.md\nexport","new_string":"// ui-recipe: list-layout.md\nexport default"}'
t allow Edit "$SCREEN"                            'a shell edit to a screen HEAD already had (no pointer in the added lines)' '{"old_string":"","new_string":"export const x = 2"}'

echo "MUST DENY — a change that gains a recipe pointer:"
t deny Write "$P/apps/admin/src/routes/new.tsx"          'Write of a new screen' '{"content":"// ui-recipe: list-layout.md\n"}'
t deny Write "$P/src/lib/helper.ts"                       'Write giving a file a pointer it lacked' '{"content":"// ui-recipe: list-layout.md\nexport const y = 1\n"}'
t deny Edit "$P/src/lib/helper.ts"                        'an edit adding the pointer' '{"old_string":"// ui-content","new_string":"// ui-recipe: list-layout.md"}'
t deny MultiEdit "$P/src/lib/helper.ts"                   'a MultiEdit adding the pointer' '{"edits":[{"old_string":"a","new_string":"// ui-recipe: list-layout.md"}]}'
t deny Edit "$SCREEN"                                     'an edit pointing a screen at another recipe' '{"old_string":"// ui-recipe: dialogs.md","new_string":"// ui-recipe: list-layout.md"}'
t deny Edit "$P/apps/admin/src/routes/shell.tsx"         'a shell edit whose added lines carry the pointer' '{"old_string":"","new_string":"// ui-recipe: list-layout.md\nexport {}"}'
t deny Edit "apps/admin/src/new2.tsx"                     'relative path' '{"new_string":"// ui-recipe: list-layout.md"}'

echo "WHAT THE DENY CARRIES:"
r=$(reason Edit "$SCREEN" "carry-$RANDOM" '{"new_string":"// ui-recipe: list-layout.md"}')
has   "$r" "=====" 'a section per reference'
has   "$r" "# List layout" 'the recipe in full'
has   "$r" "COLUMNS-BODY" 'a reference the recipe names, in full'
hasnt "$r" "PORTAL-BODY" 'not a named reference whose apps line excludes the screen'
has   "$r" "saving.md — Every form saves on submit." 'a cross-cutting rule by name and opening sentence'
hasnt "$r" "More detail here" 'not a cross-cutting rule in full'
hasnt "$r" "DIALOG-BODY" 'not a rule the recipe does not name'
hasnt "$r" "kind: recipe" 'frontmatter left out'
r=$(reason Edit "$P/apps/portal/src/routes/p.tsx" "portal-$RANDOM" '{"new_string":"// ui-recipe: list-layout.md"}')
has   "$r" "PORTAL-BODY" 'the portal screen gets its own app rule'
hasnt "$r" "saving.md" 'and not a cross-cutting rule for another app'

echo "ONCE PER SCREEN PER SESSION — the cap that stops it looping:"
S="cap-$RANDOM"
G='{"new_string":"// ui-recipe: list-layout.md"}'
d1=$(decision Edit "$SCREEN" "$S" "$G"); d2=$(decision Edit "$SCREEN" "$S" "$G")
if [ "$d1" = deny ] && [ "$d2" = allow ]; then echo "  ✓ denied once, then allowed"
else echo "  ✗ FAIL (got $d1/$d2) — per-screen cap"; fail=1; fi
r=$(reason Write "$P/apps/admin/src/routes/two.tsx" "$S" '{"content":"// ui-recipe: list-layout.md\n"}')
has   "$r" "Given in full earlier this session: list-layout.md, list-columns.md." 'a second screen names what was already given'
hasnt "$r" "COLUMNS-BODY" 'and does not repeat it'
if [ "$(decision Edit "$SCREEN" "other-$RANDOM" "$G")" = deny ]; then echo "  ✓ another session is stopped independently"
else echo "  ✗ FAIL — per-session isolation"; fail=1; fi

echo "POSTCOMPACT — the rules are given again:"
S="pc-$RANDOM"
decision Edit "$SCREEN" "$S" "$G" >/dev/null
printf '{"hook_event_name":"PostCompact","session_id":"%s"}' "$S" | "$H" >/dev/null 2>&1
r=$(reason Write "$P/apps/admin/src/routes/three.tsx" "$S" '{"content":"// ui-recipe: list-layout.md\n"}')
has "$r" "COLUMNS-BODY" 'full text again after compaction'
if [ "$(printf '{"hook_event_name":"PostCompact"}' | "$H"; echo "rc=$?")" = "rc=0" ]; then echo "  ✓ PostCompact prints nothing, exits 0"
else echo "  ✗ FAIL — PostCompact output"; fail=1; fi

echo "OVERRIDE:"
if [ "$(SKIP_UI_SCREEN_GUARD=1 decision Edit "$SCREEN" "ov-$RANDOM" '{"new_string":"// ui-recipe: list-layout.md"}')" = allow ]; then echo "  ✓ SKIP_UI_SCREEN_GUARD=1 allows"
else echo "  ✗ FAIL — override"; fail=1; fi

echo "DENY PAYLOAD IS VALID JSON — quotes and backslashes in a reference:"
printf -- '---\nkind: behaviour\nblock-types: [X]\n---\n\n# Q\n\nSay "this" and \\that.\n' > "$R/list-columns.md"
if [ "$(decision Edit "$SCREEN" "q-$RANDOM" '{"new_string":"// ui-recipe: list-layout.md"}')" = deny ]; then echo "  ✓ parses"; else echo "  ✗ FAIL — bad JSON"; fail=1; fi

echo "DEGENERATE INPUT:"
for payload in '' '{' 'null' '{"tool_name":"Edit"}' '{"tool_name":"Edit","tool_input":null}' '{"tool_name":"Edit","tool_input":{"file_path":null}}'; do
  out=$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$P" "$H" 2>/dev/null); rc=$?
  if [ $rc -eq 0 ] && [ -z "$out" ]; then echo "  ✓ allows: ${payload:-<empty>}"
  else echo "  ✗ FAIL (rc=$rc out=$out) — ${payload:-<empty>}"; fail=1; fi
done

echo "TOOL MISSING:"
in=$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s","new_string":"// ui-recipe: list-layout.md"},"session_id":"m"}' "$SCREEN")
assert_refuses_without "$H" deny "$(path_without jq)" jq "$in" 'no jq on PATH'
assert_refuses_without "$H" deny "$(path_with_store_python)" python3 "$in" 'python3 is the Windows Store stub'

[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fail
