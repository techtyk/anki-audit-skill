#!/usr/bin/env bash
# Select cards for audit based on time range, review status, and history
# Usage: select-cards.sh [options]
#   --days N        Time range in days (default: 365)
#   --limit N       Max cards to return (default: 200)
#   --cooldown N    Cooldown period in days for audited cards (default: 30)
#   --tag TAG       Filter by tag
#   --deck DECK     Filter by deck
#   --seed N        Random seed for reproducible sampling
#   --quiet         Suppress stderr diagnostic output (only JSON to stdout)
#
# Output: JSON with selected card info sorted by audit priority

set -e

DAYS=365
LIMIT=200
COOLDOWN=30
TAG=""
DECK=""
SEED=""
QUIET=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --days)   DAYS="$2";   shift 2 ;;
        --limit)  LIMIT="$2";  shift 2 ;;
        --cooldown) COOLDOWN="$2"; shift 2 ;;
        --tag)    TAG="$2";    shift 2 ;;
        --deck)   DECK="$2";   shift 2 ;;
        --seed)   SEED="$2";   shift 2 ;;
        --quiet)  QUIET=true;  shift ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

# Helper: log to stderr unless --quiet
log() {
    $QUIET || echo "$1" >&2
}

# Build Anki search query
QUERY="added:${DAYS}"
[ -n "$TAG" ]  && QUERY="${QUERY} tag:${TAG}"
[ -n "$DECK" ] && QUERY="${QUERY} deck:${DECK}"

log "Query: $QUERY"

# Step 1: Find card IDs matching the query
CARD_IDS_JSON=$(QUERY="$QUERY" python3 -c "import json,os; print(json.dumps({'action':'findCards','version':6,'params':{'query':os.environ['QUERY']}}))")

RAW_CARDS=$(NO_PROXY=localhost,127.0.0.1 curl -s -X POST http://localhost:8765 \
    -H "Content-Type: application/json" \
    -d "$CARD_IDS_JSON")

CARD_COUNT=$(echo "$RAW_CARDS" | python3 -c "import sys,json; print(len(json.load(sys.stdin)['result']))")
log "Total cards matching query: $CARD_COUNT"

if [ "$CARD_COUNT" -eq 0 ]; then
    echo '{"total": 0, "selected": 0, "cards": []}'
    exit 0
fi

# Step 2: Get card metadata in batches (AnkiConnect may struggle with huge payloads)
BATCH_SIZE=200

# Write raw card IDs to temp file
echo "$RAW_CARDS" | python3 -c "import sys,json; cards=json.load(sys.stdin)['result']; print('\n'.join(str(c) for c in cards))" > /tmp/anki_audit_card_ids.txt

# Fetch cardsInfo in batches and write to temp file
> /tmp/anki_audit_cards_info.json
python3 << PYEOF
import json, subprocess, os

with open('/tmp/anki_audit_card_ids.txt') as f:
    card_ids = [int(line.strip()) for line in f if line.strip()]

batch_size = $BATCH_SIZE
all_cards = []

for i in range(0, len(card_ids), batch_size):
    batch = card_ids[i:i+batch_size]
    payload = json.dumps({"action": "cardsInfo", "version": 6, "params": {"cards": batch}})
    result = subprocess.run(
        ['curl', '-s', '-X', 'POST', 'http://localhost:8765',
         '-H', 'Content-Type: application/json', '-d', payload],
        capture_output=True, text=True,
        env={**os.environ, 'NO_PROXY': 'localhost,127.0.0.1'}
    )
    batch_data = json.loads(result.stdout)
    if batch_data.get('error'):
        print(f"AnkiConnect error: {batch_data['error']}", file=sys.stderr)
    all_cards.extend(batch_data.get('result', []))

with open('/tmp/anki_audit_cards_info.json', 'w') as f:
    json.dump(all_cards, f)
PYEOF

# Step 3: Read audit history for cooldown filtering
HISTORY_FILE="$HOME/.claude/anki-audit/history.json"
COOLDOWN_DAYS="$COOLDOWN"
SEED_VAL="$SEED"
LIMIT_VAL="$LIMIT"

CARDS_INFO_FILE="/tmp/anki_audit_cards_info.json" \
HISTORY_FILE="$HISTORY_FILE" \
COOLDOWN_DAYS="$COOLDOWN_DAYS" \
SEED_VAL="$SEED_VAL" \
LIMIT_VAL="$LIMIT_VAL" \
CARD_COUNT="$CARD_COUNT" \
QUERY_DAYS="$DAYS" \
AUDIT_QUIET="$QUIET" \
python3 << 'PYEOF'
import json, os, random, sys
from datetime import datetime, timedelta

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'

def log(msg):
    if not quiet:
        print(msg, file=sys.stderr)

# Load cards info
with open(os.environ['CARDS_INFO_FILE']) as f:
    cards = json.load(f)

# Load history
history = {}
history_file = os.environ['HISTORY_FILE']
if os.path.exists(history_file):
    try:
        with open(history_file) as f:
            data = json.load(f)
            # Filter out _meta key
            history = {k: v for k, v in data.items() if k != '_meta'}
    except (json.JSONDecodeError, IOError):
        pass

# Cooldown filtering
cooldown_days = int(os.environ.get('COOLDOWN_DAYS', '30'))
now = datetime.now()
cutoff = now - timedelta(days=cooldown_days)

def is_in_cooldown(note_id):
    nid_str = str(note_id)
    if nid_str not in history:
        return False
    last_date = history[nid_str].get('last_audit_date', '')
    if not last_date:
        return False
    try:
        audit_dt = datetime.strptime(last_date, '%Y-%m-%d')
        return audit_dt > cutoff
    except ValueError:
        return False

# Priority scoring
# queue: -1,-2 (suspended) → highest, -3 (buried) → high, 0 (new) → medium, 1 (learning) → low, 2 (review) → lowest
def queue_priority(q):
    mapping = {-2: 0, -1: 0, -3: 1, 0: 2, 3: 2, 1: 3, 2: 4}
    return mapping.get(q, 5)

# Sort: first by queue priority (ascending = higher priority first), then by interval (descending)
filtered_cards = []
cooled_count = 0
for c in cards:
    note_id = c.get('note', 0)
    if is_in_cooldown(note_id):
        cooled_count += 1
        continue
    filtered_cards.append({
        'cardId': c['cardId'],
        'noteId': c.get('note', 0),
        'queue': c.get('queue', 0),
        'interval': c.get('interval', 0),
        'type': c.get('type', 0),
        'reps': c.get('reps', 0),
        'lapses': c.get('lapses', 0),
        'due': c.get('due', 0),
    })

log(f"Cards filtered by cooldown ({cooldown_days}d): {cooled_count}")
log(f"Cards after cooldown filter: {len(filtered_cards)}")

# Sort by priority
filtered_cards.sort(key=lambda c: (queue_priority(c['queue']), -c['interval']))

# Sampling if too many
limit = int(os.environ.get('LIMIT_VAL', '200'))
if len(filtered_cards) > limit:
    seed = os.environ.get('SEED_VAL', '')
    if seed:
        random.seed(int(seed))
    # Sample from each priority tier proportionally
    sampled = filtered_cards[:limit]
    log(f"Sampled down to {limit} cards")
else:
    sampled = filtered_cards

# Output
output = {
    'total': int(os.environ.get('CARD_COUNT', '0')),
    'after_cooldown': len(filtered_cards),
    'selected': len(sampled),
    'cooldown_days': cooldown_days,
    'query_days': int(os.environ.get('QUERY_DAYS', '365')),
    'cards': sampled
}

print(json.dumps(output, ensure_ascii=False, indent=2))
PYEOF

# Cleanup
rm -f /tmp/anki_audit_card_ids.txt /tmp/anki_audit_cards_info.json
