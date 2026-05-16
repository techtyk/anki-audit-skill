#!/usr/bin/env bash
# Generate interactive HTML audit report from audit results
# Usage: generate-report.sh --tag-results <file> --dup-results <file> --output <file>
#   --tag-results <file>    JSON output from audit-tags.sh full
#   --dup-results <file>    JSON output from audit-duplicates.sh
#   --output <file>         Output HTML file path (default: ~/Desktop/anki_audit_report.html)
#   --quiet                 Suppress stderr

set -e

TAG_RESULTS=""
DUP_RESULTS=""
OUTPUT="$HOME/Desktop/anki_audit_report_$(date +%Y%m%d).html"
QUIET=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tag-results)  TAG_RESULTS="$2"; shift 2 ;;
        --dup-results)  DUP_RESULTS="$2"; shift 2 ;;
        --output)       OUTPUT="$2"; shift 2 ;;
        --quiet)        QUIET=true; shift ;;
        -*)             echo "Unknown option: $1" >&2; shift ;;
        *)              shift ;;
    esac
done

log() { $QUIET || echo "$1" >&2; }

log "Generating HTML audit report..."

TAG_RESULTS="$TAG_RESULTS" DUP_RESULTS="$DUP_RESULTS" OUTPUT="$OUTPUT" \
python3 << 'PYEOF'
import json, os, sys
from datetime import datetime

tag_file = os.environ.get('TAG_RESULTS', '')
dup_file = os.environ.get('DUP_RESULTS', '')
output_file = os.environ.get('OUTPUT', os.path.expanduser('~/Desktop/anki_audit_report.html'))

# Load data
tag_data = {}
dup_data = {}

if tag_file and os.path.exists(tag_file):
    with open(tag_file) as f:
        tag_data = json.load(f)

if dup_file and os.path.exists(dup_file):
    with open(dup_file) as f:
        dup_data = json.load(f)

# Build report items
items = []
item_id = 0

# Tag duplicate items (non-intentional only)
duplicates = tag_data.get('duplicate_detection', {}).get('duplicates', [])
for d in duplicates:
    if d.get('likely_intentional', False):
        continue
    item_id += 1
    items.append({
        'id': f'tag_dup_{item_id}',
        'type': 'tag_duplicate',
        'severity': 'medium',
        'title': f'重复标签: "{d["leaf"]}"',
        'description': f'标签 "{d["leaf"]}" 出现在 {d["occurrences"]} 个不同路径下',
        'detail': '\n'.join(f'  {p}' for p in d['paths']),
        'suggestion': f'建议合并到其中一个路径，或确认各路径下的含义确实不同',
        'data': d
    })

# Deep path items (sample)
deep_samples = tag_data.get('deep_paths', {}).get('samples', [])[:10]
for i, path in enumerate(deep_samples):
    item_id += 1
    depth = path.count('::') + 1
    items.append({
        'id': f'tag_deep_{item_id}',
        'type': 'tag_deep_path',
        'severity': 'low',
        'title': f'深层标签 (深度={depth})',
        'description': path,
        'detail': f'层级深度: {depth}，可能存在标签错位或过度细分',
        'suggestion': '审查该标签路径是否合理，考虑简化层级',
        'data': {'path': path, 'depth': depth}
    })

# Card duplicate items
pairs = dup_data.get('pairs', [])
for p in pairs:
    item_id += 1
    sim = p.get('similarity', 0)
    severity = 'high' if sim >= 0.6 else 'medium' if sim >= 0.4 else 'low'
    items.append({
        'id': f'card_dup_{item_id}',
        'type': 'card_duplicate',
        'severity': severity,
        'title': f'疑似重复卡片 (相似度={sim})',
        'description': f'Note {p["noteA"]} ↔ Note {p["noteB"]}',
        'detail': f'A: {p.get("previewA", "")[:200]}\n\nB: {p.get("previewB", "")[:200]}',
        'suggestion': '请审查两张卡片内容，确认是否重复。如重复可选择合并或删除其中一张',
        'data': p
    })

today = datetime.now().strftime('%Y-%m-%d %H:%M')
total = len(items)
high_count = sum(1 for i in items if i['severity'] == 'high')
medium_count = sum(1 for i in items if i['severity'] == 'medium')
low_count = sum(1 for i in items if i['severity'] == 'low')
tag_items = sum(1 for i in items if i['type'].startswith('tag_'))
card_items = sum(1 for i in items if i['type'].startswith('card_'))

html = f'''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Anki 知识库审计报告 - {today}</title>
<style>
:root {{
  --bg: #1a1a2e; --card-bg: #16213e; --border: #0f3460;
  --text: #e0e0e0; --text-dim: #888; --accent: #4fc3f7;
  --high: #ff5252; --medium: #ffab40; --low: #69f0ae;
  --approved: #69f0ae; --rejected: #ff5252; --skip: #888;
}}
* {{ margin: 0; padding: 0; box-sizing: border-box; }}
body {{ font-family: -apple-system, "PingFang SC", "Microsoft YaHei", sans-serif; background: var(--bg); color: var(--text); line-height: 1.6; padding: 20px; }}
h1 {{ text-align: center; margin-bottom: 8px; font-size: 1.5em; }}
.meta {{ text-align: center; color: var(--text-dim); margin-bottom: 20px; }}
.stats {{ display: flex; gap: 12px; justify-content: center; flex-wrap: wrap; margin-bottom: 20px; }}
.stat {{ background: var(--card-bg); border: 1px solid var(--border); border-radius: 8px; padding: 12px 20px; text-align: center; min-width: 120px; }}
.stat .num {{ font-size: 1.8em; font-weight: bold; }}
.stat .label {{ font-size: 0.85em; color: var(--text-dim); }}
.controls {{ display: flex; gap: 10px; justify-content: center; margin-bottom: 20px; flex-wrap: wrap; }}
.btn {{ padding: 8px 16px; border: none; border-radius: 6px; cursor: pointer; font-size: 0.9em; transition: opacity 0.2s; }}
.btn:hover {{ opacity: 0.8; }}
.btn-approve-all {{ background: var(--approved); color: #000; }}
.btn-reject-all {{ background: var(--rejected); color: #fff; }}
.btn-export {{ background: var(--accent); color: #000; }}
.btn-filter {{ background: var(--border); color: var(--text); }}
.btn-filter.active {{ background: var(--accent); color: #000; }}
.filters {{ display: flex; gap: 8px; justify-content: center; margin-bottom: 16px; flex-wrap: wrap; }}
.item {{ background: var(--card-bg); border: 1px solid var(--border); border-radius: 8px; padding: 16px; margin-bottom: 12px; transition: border-color 0.2s; }}
.item[data-severity="high"] {{ border-left: 4px solid var(--high); }}
.item[data-severity="medium"] {{ border-left: 4px solid var(--medium); }}
.item[data-severity="low"] {{ border-left: 4px solid var(--low); }}
.item[data-decision="approved"] {{ border-left-color: var(--approved); opacity: 0.7; }}
.item[data-decision="rejected"] {{ border-left-color: var(--rejected); opacity: 0.5; }}
.item-header {{ display: flex; justify-content: space-between; align-items: flex-start; margin-bottom: 8px; }}
.item-title {{ font-weight: bold; font-size: 1.05em; }}
.item-type {{ font-size: 0.8em; padding: 2px 8px; border-radius: 4px; background: var(--border); }}
.item-desc {{ color: var(--text-dim); margin-bottom: 6px; }}
.item-detail {{ background: rgba(0,0,0,0.2); border-radius: 4px; padding: 10px; font-family: monospace; font-size: 0.9em; white-space: pre-wrap; margin-bottom: 8px; max-height: 200px; overflow-y: auto; }}
.item-suggestion {{ color: var(--accent); font-size: 0.9em; margin-bottom: 10px; }}
.item-actions {{ display: flex; gap: 8px; }}
.item-actions label {{ display: flex; align-items: center; gap: 4px; cursor: pointer; padding: 4px 10px; border-radius: 4px; border: 1px solid var(--border); font-size: 0.9em; }}
.item-actions input[type="radio"] {{ accent-color: var(--accent); }}
.footer {{ text-align: center; color: var(--text-dim); margin-top: 30px; padding: 20px; border-top: 1px solid var(--border); }}
</style>
</head>
<body>
<h1>Anki 知识库审计报告</h1>
<p class="meta">生成时间: {today} | 总计 {total} 项待审</p>

<div class="stats">
  <div class="stat"><div class="num" style="color:var(--high)">{high_count}</div><div class="label">高优先级</div></div>
  <div class="stat"><div class="num" style="color:var(--medium)">{medium_count}</div><div class="label">中优先级</div></div>
  <div class="stat"><div class="num" style="color:var(--low)">{low_count}</div><div class="label">低优先级</div></div>
  <div class="stat"><div class="num">{tag_items}</div><div class="label">标签问题</div></div>
  <div class="stat"><div class="num">{card_items}</div><div class="label">卡片问题</div></div>
</div>

<div class="filters">
  <button class="btn btn-filter active" onclick="filterItems('all')">全部</button>
  <button class="btn btn-filter" onclick="filterItems('high')">高优先级</button>
  <button class="btn btn-filter" onclick="filterItems('medium')">中优先级</button>
  <button class="btn btn-filter" onclick="filterItems('low')">低优先级</button>
  <button class="btn btn-filter" onclick="filterItems('tag')">标签问题</button>
  <button class="btn btn-filter" onclick="filterItems('card')">卡片问题</button>
  <button class="btn btn-filter" onclick="filterItems('undecided')">待审批</button>
</div>

<div class="controls">
  <button class="btn btn-approve-all" onclick="setAll('approved')">全部批准</button>
  <button class="btn btn-reject-all" onclick="setAll('rejected')">全部拒绝</button>
  <button class="btn btn-export" onclick="exportDecisions()">导出审批结果</button>
</div>

<div id="items">
'''

for item in items:
    type_label = {'tag_duplicate': '标签重复', 'tag_deep_path': '深层路径', 'card_duplicate': '卡片重复'}.get(item['type'], item['type'])
    html += f'''
<div class="item" data-id="{item['id']}" data-severity="{item['severity']}" data-type="{item['type']}" data-decision="">
  <div class="item-header">
    <span class="item-title">{item['title']}</span>
    <span class="item-type">{type_label}</span>
  </div>
  <div class="item-desc">{item['description']}</div>
  <div class="item-detail">{item['detail']}</div>
  <div class="item-suggestion">{item['suggestion']}</div>
  <div class="item-actions">
    <label><input type="radio" name="{item['id']}" value="approved" onchange="setDecision('{item['id']}','approved',this)"> 批准</label>
    <label><input type="radio" name="{item['id']}" value="rejected" onchange="setDecision('{item['id']}','rejected',this)"> 拒绝</label>
    <label><input type="radio" name="{item['id']}" value="skip" onchange="setDecision('{item['id']}','skip',this)" checked> 跳过</label>
  </div>
</div>
'''

html += '''</div>

<div class="footer">
  <p>审批完成后请点击"导出审批结果"下载 JSON 文件，然后将文件交给 Agent 执行</p>
  <p id="counter">已审批: 0 / ''' + str(total) + '''</p>
</div>

<script>
const items = document.querySelectorAll('.item');
function updateCounter() {
  const decided = document.querySelectorAll('.item[data-decision="approved"], .item[data-decision="rejected"]').length;
  document.getElementById('counter').textContent = `已审批: ${decided} / ''' + str(total) + '''`;
}
function setDecision(id, decision, el) {
  const item = document.querySelector(`.item[data-id="${id}"]`);
  item.setAttribute('data-decision', decision);
  updateCounter();
}
function setAll(decision) {
  document.querySelectorAll(`.item input[value="${decision}"]`).forEach(r => { r.checked = true; r.dispatchEvent(new Event('change')); });
}
function filterItems(filter) {
  document.querySelectorAll('.btn-filter').forEach(b => b.classList.remove('active'));
  event.target.classList.add('active');
  items.forEach(item => {
    let show = true;
    if (filter === 'high' || filter === 'medium' || filter === 'low') show = item.dataset.severity === filter;
    if (filter === 'tag') show = item.dataset.type.startsWith('tag_');
    if (filter === 'card') show = item.dataset.type.startsWith('card_');
    if (filter === 'undecided') show = !item.dataset.decision || item.dataset.decision === '';
    item.style.display = show ? '' : 'none';
  });
}
function exportDecisions() {
  const decisions = [];
  items.forEach(item => {
    const decision = item.dataset.decision;
    if (decision === 'approved' || decision === 'rejected') {
      decisions.push({
        id: item.dataset.id,
        type: item.dataset.type,
        action: decision,
        severity: item.dataset.severity
      });
    }
  });
  const output = {
    audit_date: "''' + today + '''",
    total_items: ''' + str(total) + ''',
    decided_items: decisions.length,
    decisions: decisions
  };
  const blob = new Blob([JSON.stringify(output, null, 2)], {type: 'application/json'});
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = 'anki_audit_decisions_''' + datetime.now().strftime('%Y%m%d') + '''.json';
  a.click();
  URL.revokeObjectURL(url);
}
</script>
</body>
</html>'''

with open(output_file, 'w', encoding='utf-8') as f:
    f.write(html)

print(f"Report generated: {output_file}", file=sys.stderr)
print(json.dumps({"status": "ok", "file": output_file, "total_items": total, "high": high_count, "medium": medium_count, "low": low_count}))
PYEOF
