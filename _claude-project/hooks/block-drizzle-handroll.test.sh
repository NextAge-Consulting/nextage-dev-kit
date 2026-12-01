#!/usr/bin/env bash
# Regression suite for block-drizzle-handroll.sh.
#
# The subtle contract is the journal test: a .sql in a drizzle migrations dir that the
# journal does not list is hand-created and blocked (it arrived without its snapshot +
# journal entry), whichever tool wrote it — bash-edit-guard.sh replays a shell-created
# file as an Edit. A .sql the journal lists was generated, and filling in its body is
# the correct workflow, so it must stay open. A guard that blocks both makes
# db:generate useless, so both halves are pinned here. The journal and snapshots that
# drizzle-kit generate writes through the shell are judged by the folder they leave,
# against HEAD's journal: generator output passes however the command was wrapped, and
# a folder whose chain is broken fails whatever command made it.
set -uo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/block-drizzle-handroll.sh"
fail=0
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# shellcheck source=test-helpers.sh
source "$(dirname "$H")/test-helpers.sh"

# A real drizzle dir (has meta/_journal.json) and a look-alike that is not drizzle.
mkdir -p "$tmp/drizzle/migrations/meta" "$tmp/plain/migrations"
printf '{"entries":[{"idx":0,"tag":"0031_generated"}]}' > "$tmp/drizzle/migrations/meta/_journal.json"

decision(){
  printf '{"tool_name":"%s","tool_input":{"file_path":%s}}' "$2" \
    "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1")" \
  | "$H" 2>/dev/null | python3 -c '
import json,sys
raw=sys.stdin.read().strip()
if not raw: print("allow"); raise SystemExit
try: print((json.loads(raw).get("hookSpecificOutput") or {}).get("permissionDecision") or "allow")
except Exception: print("malformed")
'
}
t(){ d=$(decision "$2" "$3"); d=${d:-allow}
     if [ "$d" = "$1" ]; then echo "  ✓ $4"; else echo "  ✗ FAIL ($d, want $1) — $4"; fail=1; fi; }

echo "MUST DENY — drizzle bookkeeping, on Write AND Edit:"
t deny "$tmp/drizzle/migrations/meta/_journal.json"        Write 'journal, Write'
t deny "$tmp/drizzle/migrations/meta/_journal.json"        Edit  'journal, Edit'
t deny "$tmp/drizzle/migrations/meta/0001_snapshot.json"   Write 'snapshot, Write'
t deny "$tmp/drizzle/migrations/meta/0001_snapshot.json"   Edit  'snapshot, Edit'

echo "MUST DENY — a .sql in a real drizzle dir that the journal does not list:"
t deny "$tmp/drizzle/migrations/0032_thing.sql"            Write 'new .sql via Write'
t deny "$tmp/drizzle/migrations/0032_thing.sql"            Edit  'shell-created .sql, replayed as an Edit'
t deny "$tmp/drizzle/migrations/0032_thing.sql"            MultiEdit 'unlisted .sql via MultiEdit'

echo "MUST ALLOW — the correct workflow (fill in the generated .sql body):"
t allow "$tmp/drizzle/migrations/0031_generated.sql"       Edit  'Edit a journaled .sql'
t allow "$tmp/drizzle/migrations/0031_generated.sql"       Write 'Write over a journaled .sql'

echo "MUST ALLOW — not a drizzle dir (no meta/_journal.json sibling):"
t allow "$tmp/plain/migrations/001_init.sql"               Write 'hand-written .sql elsewhere'

echo "MULTIEDIT — same contract as Edit (it can only touch an existing file):"
t deny  "$tmp/drizzle/migrations/meta/_journal.json"      MultiEdit 'journal via MultiEdit'
t deny  "$tmp/drizzle/migrations/meta/0001_snapshot.json" MultiEdit 'snapshot via MultiEdit'
t allow "$tmp/drizzle/migrations/0031_generated.sql"      MultiEdit 'edit a journaled .sql via MultiEdit'

echo "WINDOWS-STYLE PATH — backslashes do not hide the migrations dir:"
wd=$(cd "$tmp/drizzle/migrations" && pwd -P); wd="${wd//\//\\}"
t deny  "$wd\\meta\\_journal.json"                        Edit  'journal, backslash path'
t deny  "$wd\\0032_thing.sql"                              Write 'unlisted .sql, backslash path'
t allow "$wd\\0031_generated.sql"                          Edit  'journaled .sql, backslash path'

echo "MUST ALLOW — ordinary files:"
t allow "$tmp/drizzle/migrations/README.md"                Write 'a README beside migrations'
t allow "apps/shared/src/db/schema/user.ts"                Write 'a schema source file'
t allow "$tmp/drizzle/migrations/meta/_journal.json"       Bash  'non-Edit/Write tool is out of scope'

# A shell change replayed by bash-edit-guard.sh, judged against a real HEAD.
# $1 path, $2 replay flag (true/false), $3 the bash_command that made it (omitted when empty).
replay_decision(){
  python3 -c '
import json,sys
p={"tool_name":"Edit","tool_input":{"file_path":sys.argv[1],"old_string":"","new_string":""}}
if sys.argv[2]=="true": p["bash_edit_replay"]=True
if sys.argv[3]: p["bash_command"]=sys.argv[3]
print(json.dumps(p))' "$1" "$2" "$3" \
  | "$H" 2>/dev/null | python3 -c '
import json,sys
raw=sys.stdin.read().strip()
if not raw: print("allow"); raise SystemExit
try: print((json.loads(raw).get("hookSpecificOutput") or {}).get("permissionDecision") or "allow")
except Exception: print("malformed")
'
}
r(){ d=$(replay_decision "$2" "$3" "$4"); d=${d:-allow}
     if [ "$d" = "$1" ]; then echo "  ✓ $5"; else echo "  ✗ FAIL ($d, want $1) — $5"; fail=1; fi; }

# HEAD holds one migration; each case starts from it and leaves the folder a shell
# command would.
repo="$tmp/repo"; M="$repo/apps/x/src/db/migrations"; mkdir -p "$M/meta"
git -C "$repo" init -q && git -C "$repo" config user.email t@example.com && git -C "$repo" config user.name t
O=00000000-0000-0000-0000-000000000000
E0='{"idx":0,"version":"7","when":1,"tag":"0000_init","breakpoints":true}'
E1='{"idx":1,"version":"7","when":2,"tag":"0001_next","breakpoints":true}'
journal(){ printf '{"version":"7","dialect":"postgresql","entries":[%s]}' "$1" > "$M/meta/_journal.json"; }
snap(){ printf '{"id":"%s","prevId":"%s","version":"7"}' "$2" "$3" > "$M/meta/$1_snapshot.json"; }
journal "$E0"; snap 0000 id-a "$O"; printf 'CREATE TABLE a ();\n' > "$M/0000_init.sql"
git -C "$repo" add -A && git -C "$repo" commit -qm init
fresh(){ git -C "$repo" checkout -q -- . && git -C "$repo" clean -fdq; }
generated(){ fresh; journal "$E0,$E1"; snap 0001 id-b id-a; : > "$M/0001_next.sql"; }
J="$M/meta/_journal.json"; S="$M/meta/0001_snapshot.json"; N="$M/0001_next.sql"

echo "MUST ALLOW — drizzle-kit generate's output, replayed from the shell however it was run:"
generated
r allow "$J" true 'npm run db:generate'                                         'journal, bare run'
r allow "$S" true 'npm run db:generate'                                         'snapshot, bare run'
r allow "$N" true 'npm run db:generate'                                         '.sql, bare run'
r allow "$J" true 'npm run db:generate -- --custom --name=example 2>&1 | tail -3' 'journal, wrapped run'
r allow "$S" true 'npm run db:generate -- --custom --name=example 2>&1 | tail -3' 'snapshot, wrapped run'
r allow "$J" true 'cd apps/x && npx drizzle-kit generate; echo done'            'journal, generate then another command'
r allow "$J" true ''                                                            'journal, replay with no command'
fresh; rm -rf "$M/meta" "$M"/*.sql; mkdir -p "$M/meta"; journal "$E0"; snap 0000 id-a "$O"; : > "$M/0000_init.sql"
git -C "$repo" rm -rq --cached apps && r allow "$J" true 'npx drizzle-kit generate' 'the first migration, HEAD has no journal'
git -C "$repo" reset -q
fresh
r allow "$M/meta/0000_snapshot.json" true 'git stash pop'                       'a snapshot the same as HEAD'

echo "MUST DENY — a folder drizzle-kit never leaves, whatever command made it:"
generated; journal "${E0/0000_init/0000_renamed},$E1"
r deny "$J" true 'npm run db:generate'                                          'an existing entry edited'
fresh; journal ""
r deny "$J" true "jq '.entries=[]' meta/_journal.json | sponge meta/_journal.json" 'an existing entry removed'
generated; journal "$E1,$E0"
r deny "$J" true 'npm run db:generate'                                          'entries reordered'
generated; : > "$M/0002_extra.sql"
r deny "$M/0002_extra.sql" true 'npm run db:generate 2>&1 | tail -3'            'an orphan .sql'
generated; snap 0001 id-b id-wrong
r deny "$S" true 'npm run db:generate'                                          'a snapshot with the wrong prevId'
r deny "$J" true 'npm run db:generate'                                          'the same, seen from the journal'
generated; rm "$N"
r deny "$J" true "sed -i '' s/x/y/ meta/_journal.json"                          'a new entry with no .sql'
generated; rm "$S"
r deny "$J" true 'npm run db:generate'                                          'a new entry with no snapshot'
generated; snap 0005 id-z id-b
r deny "$M/meta/0005_snapshot.json" true 'cp a b'                               'a snapshot no entry owns'
fresh; rm "$J"
r deny "$J" true 'rm meta/_journal.json'                                        'the journal deleted'
fresh; printf 'not json' > "$J"
r deny "$J" true 'echo x > meta/_journal.json'                                  'the journal no longer parses'
fresh

echo "MUST DENY — Claude's own Edit of the journal, whatever command it carries:"
r deny "$J" false 'npm run db:generate'                                         'Edit carrying a bash_command, no replay flag'

echo "DENY PAYLOAD MUST BE VALID JSON (a malformed deny is silently discarded):"
tmpout=$(mktemp)
jsonok(){
  printf '{"tool_name":"%s","tool_input":{"file_path":%s}}' "$2" \
    "$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1")" \
  | "$H" 2>/dev/null > "$tmpout"
  if [ ! -s "$tmpout" ]; then echo "  ✗ FAIL — expected a deny, got allow: $1"; fail=1; return; fi
  if python3 -c 'import json,sys;json.load(open(sys.argv[1]))' "$tmpout" 2>/dev/null
    then echo "  ✓ parses: $(basename "$1")"
    else echo "  ✗ FAIL — MALFORMED deny payload: $1"; fail=1; fi; }
jsonok "$tmp/drizzle/migrations/meta/_journal.json" Write
jsonok "$tmp/drizzle/migrations/0032_thing.sql"     Write
mkdir -p "$tmp/q\"uote/migrations/meta"; cp "$tmp/drizzle/migrations/meta/_journal.json" "$tmp/q\"uote/migrations/meta/"
jsonok "$tmp/q\"uote/migrations/0032_thing.sql"     Write
rm -f "$tmpout"

echo "DEGENERATE INPUT (never wedge the session):"
for p in 'not json' '' '{"tool_name":"Write"}' '{"tool_name":"Write","tool_input":{}}'; do
  printf '%s' "$p" | "$H" >/dev/null 2>&1
  if [ $? -le 1 ]; then echo "  ✓ survives: ${p:-（empty）}"; else echo "  ✗ FAIL — crashed on: $p"; fail=1; fi
done

echo "TOOL MISSING — the guard refuses, naming the tool, never allows:"
assert_refuses_without "$H" deny "$(path_without jq)" jq \
  '{"tool_name":"Edit","tool_input":{"file_path":"src/a.ts"}}' 'no jq on PATH'

exit "$fail"
