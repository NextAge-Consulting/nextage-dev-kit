#!/bin/bash
# UI Screen Guard — puts a screen's recipe and the behaviour rules that govern it in front
# of Claude at the moment a file becomes a screen, so the screen is built from the rules and
# never from another screen standing in for them.
#
# PreToolUse on Edit|Write|MultiEdit. It acts only when a change GAINS a recipe pointer,
# `// ui-recipe: <name>.md`: a new screen written, the pointer added to a file, or the
# pointer changed to another recipe. An edit to a screen that already carries its pointer
# passes untouched, so ordinary screen work costs no context. The change gaining the pointer
# is denied, carrying in full the recipe it
# names and every reference the recipe names by file name, and listing every behaviour
# rule whose `block-types:` is `cross-cutting` by name and opening sentence — each limited
# to the screen's app by its `apps:` line, all from `.claude/skills/ui-patterns/references/`.
# A reference already given in full this session is listed by name instead. Every later
# change to that file in the session passes. One deny per file — never a loop.
#
# PostCompact: forgets which references were given, so the next deny carries them again.
#
# Shell edits reach this hook through bash-edit-guard.sh, which replays each file a Bash
# command changed through every Edit guard, as an Edit whose `new_string` is the lines added
# since HEAD — so a shell edit counts as gaining the pointer only when HEAD lacked it. There
# the change is already on disk, so the same deny tells Claude to review it against the
# rules and fix it in place.
#
# Override (user-authorized only): SKIP_UI_SCREEN_GUARD=1.

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=guard-lib.sh
source "$HOOK_DIR/guard-lib.sh"

INPUT=$(cat)
# The event is read without jq, so PostCompact still knows itself when jq is missing.
EVENT=$(hook_event_of "$INPUT")
[ "$EVENT" = "PostCompact" ] || require_tools PreToolUse jq python3
TOOL_NAME=$(printf '%s' "$INPUT" | jq -r '.tool_name // ""' 2>/dev/null)
FILE_PATH=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // ""' 2>/dev/null)
SESSION_ID=$(printf '%s' "$INPUT" | jq -r '.session_id // ""' 2>/dev/null)
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // ""' 2>/dev/null)

# Markers are per session. Without a session id, key on cwd so the cap still holds
# rather than degrading to a deny on every change.
KEY="$SESSION_ID"
[ -n "$KEY" ] || KEY="cwd-$(printf '%s' "$CWD" | sha256_stdin)"
MARKER_DIR="${TMPDIR:-/tmp}/.claude-ui-screen-${KEY}"
SENT_DIR="$MARKER_DIR/sent"

# Compaction may summarize the rules away, so the next deny carries them in full again.
# Without jq the session id is unknown, so every session's record of what was sent goes.
if [ "$EVENT" = "PostCompact" ]; then
    if [ -n "$SESSION_ID" ]; then
        rm -rf "$SENT_DIR" 2>/dev/null
    else
        rm -rf "${TMPDIR:-/tmp}"/.claude-ui-screen-*/sent 2>/dev/null
    fi
    exit 0
fi

[ "${SKIP_UI_SCREEN_GUARD:-}" = "1" ] && exit 0

case "$TOOL_NAME" in
    Write|Edit|MultiEdit) ;;
    *) exit 0 ;;
esac
[ -n "$FILE_PATH" ] || exit 0

# One spelling per file, so `C:\…` and `/c/…` share one marker.
FILE_PATH=$(path_spelling "$FILE_PATH")
case "$FILE_PATH" in /*) ;; *) FILE_PATH="$(path_spelling "${CWD:-$PWD}/$FILE_PATH")" ;; esac
ROOT=$(project_root_for "$FILE_PATH")
REL=$(path_rel_to "$ROOT" "$FILE_PATH") || REL="$FILE_PATH"
REFS="$ROOT/.claude/skills/ui-patterns/references"
[ -d "$REFS" ] || exit 0

MARKER="$MARKER_DIR/$(printf '%s' "$FILE_PATH" | sha256_stdin)"
[ -f "$MARKER" ] && exit 0

printf '%s' "$INPUT" | python3 -c '
import json, os, re, sys

path, rel, refs, marker, sent_dir = sys.argv[1:6]
try:
    tool_input = (json.loads(sys.stdin.read()) or {}).get("tool_input") or {}
except Exception:
    raise SystemExit(0)
if not isinstance(tool_input, dict):
    raise SystemExit(0)

HEADER = re.compile(r"ui-recipe:\s*([a-z0-9][a-z0-9-]*\.md)")

def head_recipe(text):
    m = HEADER.search("\n".join(text.splitlines()[:20]))
    return m.group(1) if m else None

def pointers(text):
    return set(HEADER.findall(text)) if isinstance(text, str) else set()

# What the change adds against what it replaces. A Write replaces the whole file on disk.
recipe = None
if isinstance(tool_input.get("content"), str):
    before = ""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            before = "".join(f.readline() for _ in range(20))
    except OSError:
        pass
    new = head_recipe(tool_input["content"])
    if new and new not in pointers(before):
        recipe = new
else:
    pairs = [(tool_input.get("old_string"), tool_input.get("new_string"))]
    pairs += [(e.get("old_string"), e.get("new_string")) for e in tool_input.get("edits") or [] if isinstance(e, dict)]
    for old, new in pairs:
        gained = sorted(pointers(new) - pointers(old))
        if gained:
            recipe = gained[0]
            break
if not recipe or not os.path.isfile(os.path.join(refs, recipe)):
    raise SystemExit(0)

def read(name):
    with open(os.path.join(refs, name), encoding="utf-8") as f:
        return f.read()

def front(text):
    if not text.startswith("---"):
        return {}, text
    end = text.find("\n---", 3)
    if end == -1:
        return {}, text
    meta = {}
    for line in text[3:end].splitlines():
        k, sep, v = line.partition(":")
        if sep:
            meta[k.strip()] = v.strip()
    return meta, text[end + 4:].lstrip("\n")

def listed(value):
    return [x.strip() for x in value.strip().strip("[]").split(",") if x.strip()]

def covers(meta):
    apps = listed(meta.get("apps", ""))
    if not apps or not rel.startswith("apps/"):
        return True
    return any(rel == a or rel.startswith(a.rstrip("/") + "/") for a in apps)

names = sorted(n for n in os.listdir(refs) if n.endswith(".md"))
recipe_meta, recipe_body = front(read(recipe))
chosen = [recipe]
for n in re.findall(r"[a-z0-9][a-z0-9-]*\.md", recipe_body):
    if n in names and n not in chosen and covers(front(read(n))[0]):
        chosen.append(n)
def opening(body):
    lines = [s for s in (l.strip() for l in body.splitlines()) if s and not s.startswith("#") and not s.startswith("<!--")]
    text = " ".join(lines[:4])
    end = text.find(". ")
    return text if end == -1 else text[:end + 1]

across = []
for n in names:
    meta, body = front(read(n))
    if n not in chosen and meta.get("block-types", "").strip() == "cross-cutting" and covers(meta):
        across.append("- " + n + " — " + opening(body))

try:
    os.makedirs(sent_dir, exist_ok=True)
    open(marker, "w").close()
except OSError:
    raise SystemExit(0)

full, given = [], []
for n in chosen:
    flag = os.path.join(sent_dir, n)
    if os.path.exists(flag):
        given.append(n)
        continue
    full.append(n)
    try:
        open(flag, "w").close()
    except OSError:
        pass

head = ("📐 " + rel + " is becoming a screen following " + recipe + ". Build it from the rules below, "
        "never from another screen: a working screen carries its own design-accepted "
        "exceptions and leaves out every rule it does not touch. If this change was refused "
        "before landing, make it again to these rules; if it already landed through a shell "
        "command, review it against them and fix it in place. Also read any rule whose "
        "`block-types:` names a block this screen uses that is not listed here "
        "(grep -l \"block-types:.*<Type>\" .claude/skills/ui-patterns/references/*.md). "
        "This file will not be stopped again this session.")
parts = [head]
if given:
    parts.append("Given in full earlier this session: " + ", ".join(given) + ".")
if across:
    parts.append("Rules for every kind of screen — read each that touches this change "
                 "(.claude/skills/ui-patterns/references/<name>):\n" + "\n".join(across))
for n in full:
    parts.append("===== .claude/skills/ui-patterns/references/" + n + " =====\n" + front(read(n))[1].strip())
print(json.dumps({"hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "\n\n".join(parts)}}))
' "$FILE_PATH" "$REL" "$REFS" "$MARKER" "$SENT_DIR"

exit 0
