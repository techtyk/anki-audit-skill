#!/usr/bin/env bash
# Execute approved audit decisions from the HTML report
# Usage: execute-approval.sh <decisions_json_file> [--confirm]
#   --confirm    Actually execute changes (without it, only preview)
#
# This script reads the JSON file exported from the HTML audit report
# and performs the approved changes.

set -e

DECISIONS_FILE="${1:?Usage: execute-approval.sh <decisions.json> [--confirm]}"
CONFIRM=false
[ "${2:-}" = "--confirm" ] && CONFIRM=true

if [ ! -f "$DECISIONS_FILE" ]; then
    echo "Error: File not found: $DECISIONS_FILE" >&2
    exit 1
fi

echo "=== Anki Audit: Approval Execution ===" >&2
echo "" >&2

# Parse and preview decisions
DECISIONS_FILE="$DECISIONS_FILE" CONFIRM="$CONFIRM" \
python3 << 'PYEOF'
import json, os, sys

decisions_file = os.environ['DECISIONS_FILE']
confirm = os.environ.get('CONFIRM', 'false') == 'true'

with open(decisions_file) as f:
    data = json.load(f)

audit_date = data.get('audit_date', 'unknown')
total = data.get('total_items', 0)
decided = data.get('decided_items', 0)
decisions = data.get('decisions', [])

approved = [d for d in decisions if d.get('action') == 'approved']
rejected = [d for d in decisions if d.get('action') == 'rejected']

print(f"Audit date: {audit_date}", file=sys.stderr)
print(f"Total items: {total}, Decided: {decided}", file=sys.stderr)
print(f"Approved: {len(approved)}, Rejected: {len(rejected)}", file=sys.stderr)
print("", file=sys.stderr)

if not approved:
    print("No approved items to execute.", file=sys.stderr)
    print(json.dumps({"status": "no_actions", "approved": 0, "executed": 0}))
    sys.exit(0)

# Group approved items by type
tag_dups = [d for d in approved if d.get('type') == 'tag_duplicate']
card_dups = [d for d in approved if d.get('type') == 'card_duplicate']
tag_deep = [d for d in approved if d.get('type') == 'tag_deep_path']

print("=== Execution Plan ===", file=sys.stderr)
print(f"  Tag duplicates to merge: {len(tag_dups)}", file=sys.stderr)
print(f"  Card duplicates to handle: {len(card_dups)}", file=sys.stderr)
print(f"  Deep path tags to review: {len(tag_deep)}", file=sys.stderr)
print("", file=sys.stderr)

# Output the execution plan as JSON
plan = {
    "status": "preview" if not confirm else "executed",
    "audit_date": audit_date,
    "approved_count": len(approved),
    "tag_duplicates": len(tag_dups),
    "card_duplicates": len(card_dups),
    "deep_paths": len(tag_deep),
    "actions": []
}

# For tag duplicates: we need to look up the original audit data
# to get the actual tag paths. Since the decisions JSON only has IDs,
# we output a plan that the Agent will execute using merge-tags.sh
for d in tag_dups:
    plan["actions"].append({
        "id": d["id"],
        "type": "tag_duplicate",
        "action": "merge_tags",
        "instruction": f"Tag duplicate approved (ID: {d['id']}). Agent needs to look up the tag paths from the original audit and decide which to keep. Use merge-tags.sh to merge.",
        "severity": d.get("severity", "medium")
    })

# For card duplicates: similar - output instructions for Agent
for d in card_dups:
    plan["actions"].append({
        "id": d["id"],
        "type": "card_duplicate",
        "action": "review_and_merge",
        "instruction": f"Card duplicate approved (ID: {d['id']}). Agent needs to read both cards, decide which to keep, and update/delete accordingly. Use snapshot.sh before any deletion.",
        "severity": d.get("severity", "medium")
    })

# For deep paths: informational
for d in tag_deep:
    plan["actions"].append({
        "id": d["id"],
        "type": "tag_deep_path",
        "action": "review_structure",
        "instruction": f"Deep path tag approved for review (ID: {d['id']}). Agent needs to evaluate if the tag path should be simplified. Use merge-tags.sh if restructuring.",
        "severity": d.get("severity", "low")
    })

print(json.dumps(plan, ensure_ascii=False, indent=2))

if not confirm:
    print("", file=sys.stderr)
    print("This is a PREVIEW. Add --confirm to execute.", file=sys.stderr)
    print("Note: Actual execution is done by the Agent following the instructions above.", file=sys.stderr)
PYEOF
