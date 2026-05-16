#!/usr/bin/env bash
# Manage audit history for Anki cards
# Usage: audit-history.sh <command> [options]
#
# Commands:
#   show                        Show full audit history summary
#   check <note_id>             Check if a note is in cooldown period
#   add <note_id> <result> <scope> [issue]  Add/update an audit record
#   batch-add <json_file>       Batch add records from a JSON file
#   clean [days]                Remove entries older than N days (default: 90)
#   export                      Export history as formatted text

set -e

HISTORY_DIR="$HOME/.claude/anki-audit"
HISTORY_FILE="$HISTORY_DIR/history.json"

ensure_history_file() {
    mkdir -p "$HISTORY_DIR"
    if [ ! -f "$HISTORY_FILE" ]; then
        echo '{"_meta": {"version": 1, "description": "Anki audit history"}}' > "$HISTORY_FILE"
    fi
}

COMMAND="${1:-show}"
shift || true

case "$COMMAND" in
    show)
        ensure_history_file
        python3 << 'PYEOF'
import json, os
from datetime import datetime

history_file = os.environ.get('HISTORY_FILE',
    os.path.expanduser('~/.claude/anki-audit/history.json'))

with open(history_file) as f:
    data = json.load(f)

entries = {k: v for k, v in data.items() if k != '_meta'}
total = len(entries)
passed = sum(1 for v in entries.values() if v.get('result') == 'pass')
flagged = sum(1 for v in entries.values() if v.get('result') == 'flagged')

print(f"Audit History Summary")
print(f"  Total records: {total}")
print(f"  Passed: {passed}")
print(f"  Flagged: {flagged}")

# Show last 5 entries
if entries:
    sorted_entries = sorted(entries.items(),
        key=lambda x: x[1].get('last_audit_date', ''), reverse=True)
    print(f"\n  Last 5 audited:")
    for nid, info in sorted_entries[:5]:
        print(f"    Note {nid}: {info['last_audit_date']} | {info['result']} | {info.get('scope', '')}")
PYEOF
        ;;

    check)
        NOTE_ID="${1:?Usage: audit-history.sh check <note_id>}"
        COOLDOWN="${2:-30}"
        ensure_history_file
        NOTE_ID="$NOTE_ID" COOLDOWN="$COOLDOWN" HISTORY_FILE="$HISTORY_FILE" python3 << 'PYEOF'
import json, os
from datetime import datetime, timedelta

note_id = os.environ['NOTE_ID']
cooldown = int(os.environ['COOLDOWN'])
history_file = os.environ['HISTORY_FILE']

with open(history_file) as f:
    data = json.load(f)

entries = {k: v for k, v in data.items() if k != '_meta'}

if note_id not in entries:
    print(json.dumps({"in_cooldown": False, "reason": "never_audited"}))
else:
    info = entries[note_id]
    last_date = info.get('last_audit_date', '')
    if not last_date:
        print(json.dumps({"in_cooldown": False, "reason": "no_date"}))
    else:
        audit_dt = datetime.strptime(last_date, '%Y-%m-%d')
        cutoff = datetime.now() - timedelta(days=cooldown)
        in_cd = audit_dt > cutoff
        print(json.dumps({
            "in_cooldown": in_cd,
            "last_audit_date": last_date,
            "cooldown_days": cooldown,
            "result": info.get('result', '')
        }))
PYEOF
        ;;

    add)
        NOTE_ID="${1:?Usage: audit-history.sh add <note_id> <result> <scope> [issue]}"
        RESULT="${2:?result required (pass/flagged)}"
        SCOPE="${3:?scope required}"
        ISSUE="${4:-}"
        ensure_history_file
        NOTE_ID="$NOTE_ID" RESULT="$RESULT" SCOPE="$SCOPE" ISSUE="$ISSUE" \
        HISTORY_FILE="$HISTORY_FILE" python3 << 'PYEOF'
import json, os
from datetime import datetime

note_id = os.environ['NOTE_ID']
result = os.environ['RESULT']
scope = os.environ['SCOPE']
issue = os.environ.get('ISSUE', '')
history_file = os.environ['HISTORY_FILE']

with open(history_file) as f:
    data = json.load(f)

today = datetime.now().strftime('%Y-%m-%d')
entry = {
    'last_audit_date': today,
    'result': result,
    'scope': scope
}
if issue:
    entry['issue'] = issue

data[note_id] = entry

with open(history_file, 'w') as f:
    json.dump(data, f, ensure_ascii=False, indent=2)

print(f"Added: Note {note_id} → {result} ({scope})")
PYEOF
        ;;

    batch-add)
        JSON_FILE="${1:?Usage: audit-history.sh batch-add <json_file>}"
        ensure_history_file
        JSON_FILE="$JSON_FILE" HISTORY_FILE="$HISTORY_FILE" python3 << 'PYEOF'
import json, os
from datetime import datetime

json_file = os.environ['JSON_FILE']
history_file = os.environ['HISTORY_FILE']

with open(json_file) as f:
    new_entries = json.load(f)

with open(history_file) as f:
    data = json.load(f)

today = datetime.now().strftime('%Y-%m-%d')
count = 0
for note_id, info in new_entries.items():
    if note_id == '_meta':
        continue
    entry = {
        'last_audit_date': info.get('last_audit_date', today),
        'result': info.get('result', 'pass'),
        'scope': info.get('scope', '')
    }
    if 'issue' in info:
        entry['issue'] = info['issue']
    data[note_id] = entry
    count += 1

with open(history_file, 'w') as f:
    json.dump(data, f, ensure_ascii=False, indent=2)

print(f"Batch added {count} records to history")
PYEOF
        ;;

    clean)
        DAYS="${1:-90}"
        ensure_history_file
        DAYS="$DAYS" HISTORY_FILE="$HISTORY_FILE" python3 << 'PYEOF'
import json, os
from datetime import datetime, timedelta

days = int(os.environ['DAYS'])
history_file = os.environ['HISTORY_FILE']

with open(history_file) as f:
    data = json.load(f)

cutoff = datetime.now() - timedelta(days=days)
meta = data.get('_meta', {})

before = len(data) - (1 if '_meta' in data else 0)
cleaned = {}
removed = 0
for k, v in data.items():
    if k == '_meta':
        continue
    last_date = v.get('last_audit_date', '')
    if last_date:
        try:
            dt = datetime.strptime(last_date, '%Y-%m-%d')
            if dt < cutoff:
                removed += 1
                continue
        except ValueError:
            pass
    cleaned[k] = v

cleaned['_meta'] = meta
with open(history_file, 'w') as f:
    json.dump(cleaned, f, ensure_ascii=False, indent=2)

print(f"Cleaned: {removed} entries older than {days} days removed (was {before}, now {len(cleaned) - 1})")
PYEOF
        ;;

    export)
        ensure_history_file
        HISTORY_FILE="$HISTORY_FILE" python3 << 'PYEOF'
import json, os

history_file = os.environ['HISTORY_FILE']
with open(history_file) as f:
    data = json.load(f)

entries = {k: v for k, v in data.items() if k != '_meta'}
for nid, info in sorted(entries.items(),
    key=lambda x: x[1].get('last_audit_date', ''), reverse=True):
    issue = f" | issue: {info['issue']}" if 'issue' in info else ''
    print(f"{nid} | {info['last_audit_date']} | {info['result']} | {info.get('scope', '')}{issue}")
PYEOF
        ;;

    *)
        echo "Usage: audit-history.sh <show|check|add|batch-add|clean|export> [options]"
        exit 1
        ;;
esac
