#!/usr/bin/env bash
# Audit Anki tag system for duplicates and structural issues
# Usage: audit-tags.sh [command] [options]
#
# Commands:
#   duplicates             Find tags with the same leaf name under different parent paths
#   tree [keyword]         Output tag tree structure (optionally filtered by keyword)
#   full                   Run full tag audit (duplicates + tree for LLM review)
#
# Options:
#   --quiet                Suppress stderr, only output JSON to stdout
#   --min-count N          Only report duplicate leaves appearing in >= N paths (default: 2)
#   --exclude-depth N      Exclude tags deeper than N levels from duplicate detection (default: 0=no limit)

set -e

COMMAND="${1:-full}"
shift || true

QUIET=false
MIN_COUNT=2
MAX_DEPTH=0
KEYWORD=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --quiet)      QUIET=true; shift ;;
        --min-count)  MIN_COUNT="$2"; shift 2 ;;
        --exclude-depth) MAX_DEPTH="$2"; shift 2 ;;
        -*) echo "Unknown option: $1" >&2; shift ;;
        *) KEYWORD="$1"; shift ;;
    esac
done

log() { $QUIET || echo "$1" >&2; }

# Fetch all tags
log "Fetching tags from AnkiConnect..."
RAW_TAGS=$(NO_PROXY=localhost,127.0.0.1 curl -s -X POST http://localhost:8765 \
    -H "Content-Type: application/json" \
    -d '{"action":"getTags","version":6,"params":{}}')

TAGS_FILE=$(mktemp)
echo "$RAW_TAGS" > "$TAGS_FILE"

case "$COMMAND" in
    duplicates)
        MIN_COUNT="$MIN_COUNT" MAX_DEPTH="$MAX_DEPTH" \
        AUDIT_QUIET="$QUIET" \
        TAGS_FILE="$TAGS_FILE" \
        python3 << 'PYEOF'
import json, os, sys
from collections import defaultdict

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'
min_count = int(os.environ.get('MIN_COUNT', '2'))
max_depth = int(os.environ.get('MAX_DEPTH', '0'))

def log(msg):
    if not quiet:
        print(msg, file=sys.stderr)

with open(os.environ['TAGS_FILE']) as f:
    tags = json.load(f)['result']

log(f"Total tags: {len(tags)}")

# Build leaf name -> list of full paths mapping
leaf_groups = defaultdict(list)
for tag in tags:
    parts = tag.split('::')
    depth = len(parts)
    if max_depth > 0 and depth > max_depth:
        continue
    leaf = parts[-1]
    leaf_groups[leaf].append(tag)

# Find duplicates (leaf name appearing in >= min_count different parent paths)
duplicates = []
for leaf, paths in sorted(leaf_groups.items(), key=lambda x: -len(x[1])):
    if len(paths) >= min_count:
        # Group by parent path for clarity
        parent_paths = set()
        for p in paths:
            parts = p.split('::')
            if len(parts) > 1:
                parent_paths.add('::'.join(parts[:-1]))
            else:
                parent_paths.add('(root)')

        # Check if all paths share a common ancestor (might be intentional sub-categorization)
        all_parts = [p.split('::') for p in paths]
        common_depth = 0
        for i in range(min(len(p) for p in all_parts)):
            if len(set(p[i] for p in all_parts)) == 1:
                common_depth += 1
            else:
                break

        duplicates.append({
            'leaf': leaf,
            'occurrences': len(paths),
            'paths': sorted(paths),
            'parent_paths': sorted(parent_paths),
            'common_ancestor_depth': common_depth,
            'likely_intentional': common_depth >= 3  # deep shared ancestry = likely intentional
        })

log(f"Found {len(duplicates)} duplicate leaf names (appearing in >= {min_count} paths)")

output = {
    'total_tags': len(tags),
    'duplicate_count': len(duplicates),
    'min_count': min_count,
    'duplicates': duplicates
}
print(json.dumps(output, ensure_ascii=False, indent=2))
PYEOF
        ;;

    tree)
        KEYWORD="$KEYWORD"
        KEYWORD="$KEYWORD" AUDIT_QUIET="$QUIET" TAGS_FILE="$TAGS_FILE" \
        python3 << 'PYEOF'
import json, os, sys
from collections import defaultdict

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'
keyword = os.environ.get('KEYWORD', '').strip()

def log(msg):
    if not quiet:
        print(msg, file=sys.stderr)

with open(os.environ['TAGS_FILE']) as f:
    tags = json.load(f)['result']

if keyword:
    matched = [t for t in tags if keyword.lower() in t.lower()]
    log(f"Tags matching '{keyword}': {len(matched)}")
    tags = matched
else:
    log(f"Total tags: {len(tags)}")

# Build nested tree
def build_tree(tag_list):
    tree = {}
    for tag in tag_list:
        parts = tag.split('::')
        node = tree
        for part in parts:
            if part not in node:
                node[part] = {}
            node = node[part]
    return tree

def tree_to_list(tree, prefix='', depth=0):
    result = []
    for name in sorted(tree.keys()):
        full_path = f'{prefix}::{name}' if prefix else name
        children = tree[name]
        child_count = sum(1 for _ in iter_leaf_count(children))
        result.append({
            'name': name,
            'path': full_path,
            'depth': depth,
            'child_count': len(children),
            'leaf_count': child_count
        })
        if children:
            result.extend(tree_to_list(children, full_path, depth + 1))
    return result

def iter_leaf_count(node):
    for k, v in node.items():
        if not v:
            yield k
        else:
            yield from iter_leaf_count(v)

tree = build_tree(tags)
flat = tree_to_list(tree)

output = {
    'total_tags': len(tags),
    'keyword': keyword if keyword else None,
    'tree': flat
}
print(json.dumps(output, ensure_ascii=False, indent=2))
PYEOF
        ;;

    full)
        KEYWORD="" MIN_COUNT="$MIN_COUNT" MAX_DEPTH="$MAX_DEPTH" \
        AUDIT_QUIET="$QUIET" TAGS_FILE="$TAGS_FILE" \
        python3 << 'PYEOF'
import json, os, sys
from collections import defaultdict

quiet = os.environ.get('AUDIT_QUIET', 'false') == 'true'
min_count = int(os.environ.get('MIN_COUNT', '2'))
max_depth = int(os.environ.get('MAX_DEPTH', '0'))

def log(msg):
    if not quiet:
        print(msg, file=sys.stderr)

with open(os.environ['TAGS_FILE']) as f:
    tags = json.load(f)['result']

log(f"Total tags: {len(tags)}")

# === Part 1: Duplicate detection ===
leaf_groups = defaultdict(list)
for tag in tags:
    parts = tag.split('::')
    depth = len(parts)
    if max_depth > 0 and depth > max_depth:
        continue
    leaf = parts[-1]
    leaf_groups[leaf].append(tag)

duplicates = []
for leaf, paths in sorted(leaf_groups.items(), key=lambda x: -len(x[1])):
    if len(paths) >= min_count:
        all_parts = [p.split('::') for p in paths]
        common_depth = 0
        for i in range(min(len(p) for p in all_parts)):
            if len(set(p[i] for p in all_parts)) == 1:
                common_depth += 1
            else:
                break

        duplicates.append({
            'leaf': leaf,
            'occurrences': len(paths),
            'paths': sorted(paths),
            'common_ancestor_depth': common_depth,
            'likely_intentional': common_depth >= 3
        })

# === Part 2: Top-level tree summary for LLM review ===
top_children = defaultdict(list)
for tag in tags:
    parts = tag.split('::')
    top = parts[0]
    if len(parts) >= 2:
        top_children[top].append('::'.join(parts[1:]))
    else:
        top_children[top] = []

# Build depth-2 summary
tree_summary = {}
for top, children in sorted(top_children.items()):
    level2 = defaultdict(int)
    for child in children:
        l2 = child.split('::')[0] if child else '(leaf)'
        level2[l2] += 1
    tree_summary[top] = {
        'total_tags': len(children) + (1 if not children else 0),
        'sub_categories': dict(sorted(level2.items()))
    }

# === Part 3: Deep paths (>10 levels) that might indicate misplacement ===
deep_tags = [t for t in tags if t.count('::') >= 9]

output = {
    'total_tags': len(tags),
    'duplicate_detection': {
        'duplicate_count': len(duplicates),
        'duplicates': duplicates
    },
    'tree_summary': tree_summary,
    'deep_paths': {
        'count': len(deep_tags),
        'samples': sorted(deep_tags)[:20]
    }
}

log(f"Duplicates: {len(duplicates)}, Deep paths (>9 levels): {len(deep_tags)}")
print(json.dumps(output, ensure_ascii=False, indent=2))
PYEOF
        ;;

    *)
        echo "Usage: audit-tags.sh <duplicates|tree|full> [--quiet] [--min-count N]" >&2
        exit 1
        ;;
esac

rm -f "$TAGS_FILE"
