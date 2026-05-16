#!/usr/bin/env bash
# Pre-screen card pairs for potential duplicates based on text similarity
# Usage: audit-duplicates.sh [options]
#   --cards <json>    JSON array of card objects (from select-cards.sh output)
#   --cards-file <f>  File containing JSON array of card objects
#   --threshold N     Similarity threshold 0-1 (default: 0.3)
#   --quiet           Suppress stderr diagnostic output
#
# Output: JSON with candidate duplicate pairs sorted by similarity

set -e

THRESHOLD=0.3
QUIET=false
CARDS_INPUT=""
CARDS_FILE=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cards)    CARDS_INPUT="$2"; shift 2 ;;
        --cards-file) CARDS_FILE="$2"; shift 2 ;;
        --threshold) THRESHOLD="$2"; shift 2 ;;
        --quiet)    QUIET=true; shift ;;
        -*)         echo "Unknown option: $1" >&2; shift ;;
        *)          shift ;;
    esac
done

log() { $QUIET || echo "$1" >&2; }

if [ -z "$CARDS_INPUT" ] && [ -z "$CARDS_FILE" ]; then
    echo "Usage: audit-duplicates.sh --cards '<json>' or --cards-file <file>" >&2
    exit 1
fi

# Prepare cards input
if [ -n "$CARDS_FILE" ]; then
    CARDS_JSON=$(cat "$CARDS_FILE")
else
    CARDS_JSON="$CARDS_INPUT"
fi

# Write cards JSON to temp file
CARDS_TMP=$(mktemp)
echo "$CARDS_JSON" > "$CARDS_TMP"

log "Fetching card content for dedup pre-screening..."

# Extract note IDs from cards JSON
NOTE_IDS_FILE=$(mktemp)
CARDS_TMP="$CARDS_TMP" NOTE_IDS_FILE="$NOTE_IDS_FILE" AUDIT_QUIET="$QUIET" python3 << 'PYEOF'
import json, os, sys

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'

cards_file = os.environ['CARDS_TMP']
with open(cards_file) as f:
    raw = f.read().strip()

# Handle both full select-cards.sh output and bare array
try:
    data = json.loads(raw)
    if isinstance(data, dict) and 'cards' in data:
        cards = data['cards']
    elif isinstance(data, list):
        cards = data
    else:
        cards = []
except json.JSONDecodeError:
    cards = []

note_ids = list(set(str(c.get('noteId', c.get('note', 0))) for c in cards))
with open(os.environ['NOTE_IDS_FILE'], 'w') as f:
    f.write('\n'.join(note_ids))

if not quiet:
    print(f"Extracted {len(note_ids)} unique note IDs", file=sys.stderr)
PYEOF

# Fetch note content in batches
BATCH_SIZE=100
log "Fetching note content in batches of $BATCH_SIZE..."

NOTES_TMP=$(mktemp)

AUDIT_QUIET="$QUIET" \
NOTE_IDS_FILE="$NOTE_IDS_FILE" \
NOTES_TMP="$NOTES_TMP" \
BATCH_SIZE="$BATCH_SIZE" \
python3 << 'PYEOF'
import json, subprocess, os

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'
def log(msg):
    if not quiet:
        print(msg, file=sys.stderr)

with open(os.environ['NOTE_IDS_FILE']) as f:
    note_ids = [int(line.strip()) for line in f if line.strip()]

batch_size = int(os.environ.get('BATCH_SIZE', '100'))
all_notes = []

for i in range(0, len(note_ids), batch_size):
    batch = note_ids[i:i+batch_size]
    payload = json.dumps({"action": "notesInfo", "version": 6, "params": {"notes": batch}})
    result = subprocess.run(
        ['curl', '-s', '-X', 'POST', 'http://localhost:8765',
         '-H', 'Content-Type: application/json', '-d', payload],
        capture_output=True, text=True,
        env={**os.environ, 'NO_PROXY': 'localhost,127.0.0.1'}
    )
    batch_data = json.loads(result.stdout)
    if batch_data.get('error'):
        log(f"AnkiConnect error: {batch_data['error']}")
    all_notes.extend(batch_data.get('result', []))

with open(os.environ['NOTES_TMP'], 'w') as f:
    json.dump(all_notes, f, ensure_ascii=False)

log(f"Fetched content for {len(all_notes)} notes")
PYEOF

# Pre-screen for similar pairs
log "Computing text similarity between card pairs..."

THRESHOLD_VAL="$THRESHOLD" \
CARDS_TMP="$CARDS_TMP" \
NOTES_TMP="$NOTES_TMP" \
AUDIT_QUIET="$QUIET" \
python3 << 'PYEOF'
import json, os, re, sys
from collections import Counter

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'
def log(msg):
    if not quiet:
        print(msg, file=sys.stderr)

threshold = float(os.environ.get('THRESHOLD_VAL', '0.3'))

# Load notes
with open(os.environ['NOTES_TMP']) as f:
    notes = json.load(f)

if not notes:
    print(json.dumps({"total_notes": 0, "candidate_pairs": 0, "pairs": []}))
    sys.exit(0)

# Extract text content from notes
def extract_text(note):
    fields = note.get('fields', {})
    parts = []
    for fname, fval in fields.items():
        if isinstance(fval, dict):
            text = fval.get('value', '')
        else:
            text = str(fval)
        # Strip HTML
        text = re.sub(r'<[^>]+>', ' ', text)
        text = re.sub(r'\s+', ' ', text).strip()
        if text:
            parts.append(text)
    return ' '.join(parts)

def tokenize(text):
    # Simple tokenization: split on non-alphanumeric, keep tokens >= 2 chars
    tokens = re.findall(r'[\w一-鿿]{2,}', text.lower())
    return tokens

def jaccard_similarity(tokens_a, tokens_b):
    if not tokens_a or not tokens_b:
        return 0.0
    set_a = set(tokens_a)
    set_b = set(tokens_b)
    intersection = len(set_a & set_b)
    union = len(set_a | set_b)
    if union == 0:
        return 0.0
    return intersection / union

# Build note data
note_data = []
for n in notes:
    nid = n['noteId']
    text = extract_text(n)
    tokens = tokenize(text)
    tags = n.get('tags', [])
    note_data.append({
        'noteId': nid,
        'text': text[:200],  # truncated preview
        'tokens': tokens,
        'tags': tags,
        'model': n.get('modelName', '')
    })

log(f"Pre-screening {len(note_data)} notes for duplicates (threshold={threshold})...")

# Compute pairwise similarity
# Optimization: only compare notes that share at least one tag or have some token overlap
# First pass: build tag-based groups for faster comparison
tag_groups = {}
for nd in note_data:
    for tag in nd['tags']:
        tag_groups.setdefault(tag, []).append(nd['noteId'])

# Candidate pairs: share at least one tag, OR brute force if < 500 notes
candidate_set = set()
if len(note_data) <= 500:
    # Brute force all pairs
    for i in range(len(note_data)):
        for j in range(i+1, len(note_data)):
            candidate_set.add((note_data[i]['noteId'], note_data[j]['noteId']))
else:
    # Only compare notes sharing tags
    for tag, nids in tag_groups.items():
        for i in range(len(nids)):
            for j in range(i+1, len(nids)):
                a, b = min(nids[i], nids[j]), max(nids[i], nids[j])
                candidate_set.add((a, b))
    # Also add some cross-tag comparisons (sample)
    import random
    all_ids = [nd['noteId'] for nd in note_data]
    for _ in range(min(2000, len(note_data) * 2)):
        a, b = random.sample(all_ids, 2)
        a, b = min(a, b), max(a, b)
        candidate_set.add((a, b))

log(f"Comparing {len(candidate_set)} candidate pairs...")

# Build lookup
note_lookup = {nd['noteId']: nd for nd in note_data}

pairs = []
for a_id, b_id in candidate_set:
    a = note_lookup.get(a_id)
    b = note_lookup.get(b_id)
    if not a or not b:
        continue
    sim = jaccard_similarity(a['tokens'], b['tokens'])
    if sim >= threshold:
        # Find shared tags
        shared_tags = list(set(a['tags']) & set(b['tags']))
        # Get question field preview
        a_question = a['text'][:80]
        b_question = b['text'][:80]
        pairs.append({
            'noteA': a_id,
            'noteB': b_id,
            'similarity': round(sim, 3),
            'shared_tags': shared_tags[:5],
            'previewA': a_question,
            'previewB': b_question
        })

# Sort by similarity descending
pairs.sort(key=lambda p: -p['similarity'])

log(f"Found {len(pairs)} candidate duplicate pairs (similarity >= {threshold})")

output = {
    'total_notes': len(note_data),
    'total_pairs_compared': len(candidate_set),
    'threshold': threshold,
    'candidate_pairs': len(pairs),
    'pairs': pairs
}
print(json.dumps(output, ensure_ascii=False, indent=2))
PYEOF

# Cleanup
rm -f "$CARDS_TMP" "$NOTE_IDS_FILE" "$NOTES_TMP"
