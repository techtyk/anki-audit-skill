---
name: anki-audit
description: Anki 知识库离线审计。当用户提到 审计、检查重复、批量检查、夜间任务、审计报告、卡片重复、标签重复、标签错位、知识库清理、离线审计 时触发。支持卡片选取、标签审计、卡片重复检测、HTML审计报告生成、审批执行。
usage:
  - "帮我审计一下知识库"
  - "检查有没有重复的卡片"
  - "检查标签体系有没有问题"
  - "运行夜间审计任务"
  - "生成审计报告"
  - "执行审批结果"
  - "审计我最近半年的卡片"
---

# Anki 知识库审计

## 前置条件

- Anki 必须运行且已启用 AnkiConnect 插件（端口 8765）
- 依赖 Anki skill 的基础设施（`$HOME/.claude/skills/Anki/anki-connect.sh` 等脚本）
- 运行夜间任务前，确保电脑不会进入休眠（macOS: `caffeinate -s`）

## 核心指令 / SOP

### 0. 主动展示能力

首次调用或用户意图不明确时，告知能力清单：

> 我可以帮你审计 Anki 知识库，目前支持以下功能：
> 1. **连通检查**：验证 AnkiConnect 连接状态
> 2. **卡片选取**：按时间范围和复习状态智能筛选待审计卡片
> 3. **标签审计**：检测重复标签和错位标签
> 4. **卡片重复检测**：检测内容高度相似的卡片对
> 5. **审计报告**：生成交互式 HTML 审计报告供你审批
> 6. **审批执行**：根据你在报告中的审批结果批量更新知识库
>
> 你想做什么？

用户意图明确时直接执行，不展示清单。

### 1. 连通检查

所有操作开始前，先验证 AnkiConnect 连接：

```bash
bash $HOME/.claude/skills/Anki/anki-connect.sh version
```

连接失败时，提示用户：
- 确保 Anki 正在运行
- 确保 AnkiConnect 插件已启用
- 如需运行夜间任务，使用 `caffeinate -s` 防止 Mac 休眠

### 2. 套餐确认

首次使用时，询问用户当前使用的智谱 API 套餐等级（Lite / Pro / Max）。不同套餐的并发限制不同：
- Lite：建议单项目开发
- Pro：建议 1-2 个项目
- Max：建议 2+ 个项目

夜间非高峰期执行有天然优势（限流更宽松）。如不确定，建议用户登录 [BigModel 控制台](https://bigmodel.cn) → 套餐概览 查看。

### 3. 卡片选取

**选取策略**（按优先级）：

1. 用户手动指定范围（标签/牌组） → 使用指定范围
2. 用户未指定 → 默认审计最近 6-12 个月添加的卡片

**一键选取**（使用 `select-cards.sh`）：

```bash
# 默认：最近365天，上限200张，冷却期30天
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet

# 指定参数
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --days 180 --limit 100 --cooldown 30

# 按标签筛选（使用完整标签路径，可用通配符 ::* 匹配子标签）
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --tag "掌握::科技::数学::*" --limit 50

# 按牌组筛选
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --deck "编程" --limit 50

# 不加 --quiet 时会输出诊断信息到 stderr（用于调试）
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --days 180 --limit 100
```

**重要**：`--quiet` 会抑制 stderr 诊断输出，确保 stdout 只输出纯 JSON，方便后续管道处理。不加 `--quiet` 时，stdout 输出的 JSON 前会混有 stderr 信息，导致 JSON 解析失败。

注意：标签筛选时，先用 `$HOME/.claude/skills/Anki/list-tags.sh <关键词>` 确认标签的完整路径，避免因路径不准确导致结果为空。

脚本自动完成：
- 按时间范围查询卡片
- 获取卡片元数据（interval, queue, type 等）
- 排除冷却期内已审计的卡片（读取 history.json）
- 按审计优先级排序：冻结(queue=-1,-2) > 埋葬(-3) > 新卡(0) > 学习(1) > 复习(2)，同级按 interval 降序
- 超过上限时截取前 N 张

**排序规则**（脚本内部实现，无需手动操作）：

| queue 值 | 状态 | 审计优先级 |
|----------|------|-----------|
| -1, -2 | 暂停/手动冻结 | 最高 |
| -3 | 埋葬（当天不显示） | 高 |
| 0 | 新卡片（未学习） | 中 |
| 3 | 在预览/重学中 | 中 |
| 1 | 学习中 | 低 |
| 2 | 复习中（正常） | 最低 |

### 3.1 审计历史管理（使用 `audit-history.sh`）

```bash
# 查看历史摘要
bash $HOME/.claude/skills/Anki-audit/audit-history.sh show

# 检查某张卡片是否在冷却期
bash $HOME/.claude/skills/Anki-audit/audit-history.sh check <note_id>

# 添加审计记录
bash $HOME/.claude/skills/Anki-audit/audit-history.sh add <note_id> pass "卡片去重"
bash $HOME/.claude/skills/Anki-audit/audit-history.sh add <note_id> flagged "内容错误" "与卡片 xxx 重复"

# 批量添加（从 JSON 文件）
bash $HOME/.claude/skills/Anki-audit/audit-history.sh batch-add <json_file>

# 清理90天前的旧记录
bash $HOME/.claude/skills/Anki-audit/audit-history.sh clean 90

# 导出历史为文本
bash $HOME/.claude/skills/Anki-audit/audit-history.sh export
```

审计完成后，必须将结果写入历史，避免短期内重复审计同一张卡片。

### 4. 标签审计

使用 `audit-tags.sh` 检测标签体系中的重复和结构问题。

#### 4.1 完整标签审计

```bash
# 一次性运行完整标签审计（推荐）
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh full --quiet
```

输出包含三部分：
- **duplicate_detection**：同名叶子标签出现在不同父路径下的情况，标注 `likely_intentional`（有深共同祖先的可能是合理的子分类）
- **tree_summary**：顶层分类的标签树摘要（用于 LLM 审查语义是否合理）
- **deep_paths**：层级过深（>9层）的标签路径样本（可能存在错位）

#### 4.2 仅检测重复标签

```bash
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh duplicates --quiet

# 调整阈值：只报告出现在3个及以上路径的同名标签
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh duplicates --quiet --min-count 3
```

#### 4.3 查看标签树结构

```bash
# 查看全部标签的扁平树结构
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh tree --quiet

# 按关键词过滤
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh tree --quiet 数学
```

#### 4.4 LLM 辅助判断标签错位

脚本自动检测重复标签和深层路径。对于**标签错位**（语义不匹配父路径），需要 Agent 阅读 `full` 输出中的 `tree_summary` 和 `deep_paths`，结合 LLM 语义理解判断：

- 审查 `deep_paths` 中的样本：某个叶子标签的语义是否与其祖先路径匹配？
- 审查 `tree_summary`：某个子分类是否合理地属于其父分类？
- 对于 `likely_intentional: false` 的重复标签，判断是否为真正的重复

**错位判断原则**：
- 关注语义不匹配而非字面不匹配
- 同名标签出现在不同领域下不一定是错误（如"数据类型"在 numpy 和 pytorch 下都是合理的）
- `likely_intentional: true`（有深共同祖先）的重复标签通常可以跳过

#### 4.5 记录审计结果

标签审计完成后，将发现的每个问题记录到审计历史。对于每个被审计的标签涉及的卡片，记录其 note ID：

```bash
# 查找带某个标签的所有 note
bash $HOME/.claude/skills/Anki/anki-connect.sh findNotes '{"query": "tag:掌握::科技::数学::对角化"}'

# 批量记录审计历史
bash $HOME/.claude/skills/Anki-audit/audit-history.sh batch-add <json_file>
```

### 5. 卡片重复检测

分两步：先脚本预筛选，再 LLM 语义判断。

#### 5.1 文本预筛选（不消耗 LLM token）

```bash
# 方式1：从 select-cards.sh 输出直接管道
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --days 180 --limit 50 | \
  bash $HOME/.claude/skills/Anki-audit/audit-duplicates.sh --cards-file /dev/stdin --quiet

# 方式2：先保存选卡结果，再检测重复
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --days 180 --limit 50 > /tmp/selected.json
bash $HOME/.claude/skills/Anki-audit/audit-duplicates.sh --cards-file /tmp/selected.json --quiet

# 调整相似度阈值（默认0.3，越高越严格）
bash $HOME/.claude/skills/Anki-audit/audit-duplicates.sh --cards-file /tmp/selected.json --quiet --threshold 0.5
```

脚本使用 Jaccard 相似度（基于词汇集合的交集/并集比）进行预筛选：
- 先获取所有候选卡片的字段内容（剥离 HTML 标签）
- 对 ≤500 张卡片做全量两两比较；>500 张时优先比较有共同标签的卡片对
- 输出相似度 ≥ 阈值的候选对，按相似度降序排列

#### 5.2 LLM 语义判断（消耗 LLM token）

预筛选输出的候选对需要 Agent 逐对审查，判断是否真正重复：

1. 对每个候选对，读取两张卡片的完整内容：
   ```bash
   bash $HOME/.claude/skills/Anki/anki-connect.sh notesInfo '{"notes": [<noteA>, <noteB>]}'
   ```
2. 基于 LLM 语义理解判断：
   - **内容重复**：两张卡片回答的是同一个问题，或答案高度重叠
   - **相关但不同**：主题相关但关注点不同（不是重复）
   - **需要合并**：两张卡片可以合并为一张更完整的卡片
3. 对每个判断输出：`duplicate`（重复）/ `related`（相关）/ `keep`（保留），附理由

**Token 节约策略**：
- 每次只传入一个候选对的完整内容，避免一次性传入过多
- 如果候选对很多（>20），分批处理，每批 5-10 对
- 高相似度（>0.6）的优先审查，低相似度（0.3-0.4）的可以快速跳过

**限速控制**：
- 如果使用智谱 API，注意并发限制
- 遇到 1302 错误时暂停等待 30 秒后重试
- 夜间非高峰期执行更稳定

#### 5.3 记录审计结果

```bash
# 对审查过的卡片对记录审计历史
bash $HOME/.claude/skills/Anki-audit/audit-history.sh add <noteA> pass "卡片去重"
bash $HOME/.claude/skills/Anki-audit/audit-history.sh add <noteB> flagged "内容重复" "与卡片 <noteA> 重复"
```

### 6. 审计报告生成

将审计结果生成为自包含的交互式 HTML 报告。

#### 6.1 生成报告

```bash
# 完整流程：选卡 → 标签审计 → 卡片去重 → 生成报告
# Step 1: 选卡
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --days 180 --limit 50 > /tmp/audit_cards.json

# Step 2: 标签审计
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh full --quiet > /tmp/audit_tags.json

# Step 3: 卡片去重预筛选
bash $HOME/.claude/skills/Anki-audit/audit-duplicates.sh --cards-file /tmp/audit_cards.json --quiet --threshold 0.3 > /tmp/audit_dups.json

# Step 4: 生成 HTML 报告
bash $HOME/.claude/skills/Anki-audit/generate-report.sh \
  --tag-results /tmp/audit_tags.json \
  --dup-results /tmp/audit_dups.json \
  --output $HOME/Desktop/anki_audit_report.html

# 清理临时文件
rm -f /tmp/audit_cards.json /tmp/audit_tags.json /tmp/audit_dups.json
```

报告默认保存到桌面。

#### 6.2 报告功能

- 自包含单文件 HTML（内嵌 CSS/JS），浏览器直接打开
- 按优先级展示：高（红）、中（橙）、低（绿）
- 支持按类型筛选（标签问题 / 卡片问题）
- 每条结果支持：批准 / 拒绝 / 跳过
- 批量操作：全部批准 / 全部拒绝
- 审批计数器实时更新
- 导出审批结果 JSON 文件（点击按钮即可下载）

#### 6.3 导出的审批结果格式

```json
{
  "audit_date": "2026-05-16 23:00",
  "total_items": 25,
  "decided_items": 10,
  "decisions": [
    {
      "id": "tag_dup_1",
      "type": "tag_duplicate",
      "action": "approved",
      "severity": "medium"
    }
  ]
}
```

### 7. 审批执行

根据用户在 HTML 报告中导出的审批结果 JSON 执行变更。

#### 7.1 预览执行计划

```bash
bash $HOME/.claude/skills/Anki-audit/execute-approval.sh <decisions.json>
```

#### 7.2 确认执行

```bash
bash $HOME/.claude/skills/Anki-audit/execute-approval.sh <decisions.json> --confirm
```

脚本会读取审批结果 JSON，按类型分组输出执行计划：
- **标签重复（tag_duplicate）**：需要 Agent 查看原始审计数据中的标签路径，用 `merge-tags.sh` 执行合并
- **卡片重复（card_duplicate）**：需要 Agent 读取两张卡片内容，决定保留哪张，用 `snapshot.sh` + `delete-notes.sh` 处理
- **深层路径（tag_deep_path）**：需要 Agent 评估是否需要简化标签路径

#### 7.3 Agent 执行流程

1. 读取 `execute-approval.sh` 的输出，获取每项操作的 instruction
2. 对于标签重复：
   ```bash
   # 预览合并
   bash $HOME/.claude/skills/Anki/merge-tags.sh --from "旧标签1,旧标签2" --to "目标标签"
   # 确认执行
   bash $HOME/.claude/skills/Anki/merge-tags.sh --confirm --from "旧标签1,旧标签2" --to "目标标签"
   ```
3. 对于卡片重复：
   ```bash
   # 先快照
   bash $HOME/.claude/skills/Anki/snapshot.sh --desc "重复卡片清理" <note_id>
   # 再删除
   bash $HOME/.claude/skills/Anki/delete-notes.sh --confirm <note_id>
   ```
4. 执行完成后，将所有操作的卡片记录到审计历史：
   ```bash
   bash $HOME/.claude/skills/Anki-audit/audit-history.sh batch-add <json_file>
   ```

## 知识库 / 参考资料

### AnkiConnect 卡片元数据字段

`cardsInfo` 返回的关键字段：

| 字段 | 说明 |
|------|------|
| `note` | 对应的 note ID |
| `interval` | 当前复习间隔（天），0 表示新卡片 |
| `queue` | 卡片状态（见上方状态表） |
| `due` | 下次到期时间（对复习卡为天数偏移，对新卡为序号） |
| `type` | 0=新, 1=学习, 2=复习, 3=重学 |
| `reps` | 已复习次数 |
| `lapses` | 遗忘（答错）次数 |
| `mod` | 最后修改时间戳（秒） |

### 搜索语法（与审计相关）

| 用途 | 搜索表达式 | 说明 |
|------|-----------|------|
| 最近 N 天添加 | `added:N` | 按添加时间筛选 |
| 暂停的卡片 | `is:suspended` | 手动暂停的卡片 |
| 指定标签 | `tag:数学` | 按标签筛选 |
| 指定牌组 | `deck:数学` | 按牌组筛选 |
| 组合搜索 | `added:365 is:suspended` | AND 关系 |

### 审计历史文件格式

路径：`$HOME/.claude/anki-audit/history.json`

```json
{
  "note_id_12345": {
    "last_audit_date": "2026-05-15",
    "result": "pass",
    "scope": "卡片去重"
  },
  "note_id_67890": {
    "last_audit_date": "2026-05-15",
    "result": "flagged",
    "scope": "内容错误",
    "issue": "与卡片 12345 内容重复"
  }
}
```

### 限速说明

智谱 API 速率限制基于**并发请求数**，不是固定次数/时间窗口：
- 限制与套餐等级相关：Max > Pro > Lite
- 高峰期（工作日白天，尤其 15:00-18:00）限流更严格
- 夜间执行有天然优势
- 具体数值不硬编码，由用户确认套餐等级
- 查看实时用量：[BigModel 控制台](https://bigmodel.cn) → 套餐概览
- 遇到 1302 错误时自动退避等待，不因限速导致任务失败
- 参考：[智谱AI速率限制文档](https://docs.bigmodel.cn/cn/api/rate-limit)

### 行为规则

- 操作前必须先执行连通检查
- 首次使用时询问套餐等级
- 卡片选取必须排除冷却期内的已审计卡片
- 不审计整个知识库，必须限定范围
- 所有审计操作记录到 history.json

### 8. 夜间完整审计流程

完整的夜间审计流程，适合在用户休息期间运行。

#### 8.1 启动前检查

```bash
# 1. 检查 AnkiConnect 连接
bash $HOME/.claude/skills/Anki/anki-connect.sh version
# 失败时提醒：确保 Anki 运行 + AnkiConnect 启用

# 2. macOS 防休眠（如果用户还没执行）
# caffeinate -s &
```

#### 8.2 套餐确认

首次使用时询问用户的智谱 API 套餐等级。限速参考：
- **Lite**：建议单项目，子 agent 最多 1 个
- **Pro**：建议 1-2 个项目，子 agent 最多 2 个
- **Max**：建议 2+ 个项目，子 agent 最多 3 个

查看实时用量：[BigModel 控制台](https://bigmodel.cn) → 套餐概览

#### 8.3 执行完整审计

```bash
# Step 1: 选卡（默认 180 天，上限 100 张）
bash $HOME/.claude/skills/Anki-audit/select-cards.sh --quiet --days 180 --limit 100 > /tmp/night_cards.json

# Step 2: 标签审计
bash $HOME/.claude/skills/Anki-audit/audit-tags.sh full --quiet > /tmp/night_tags.json

# Step 3: 卡片去重预筛选
bash $HOME/.claude/skills/Anki-audit/audit-duplicates.sh --cards-file /tmp/night_cards.json --quiet --threshold 0.3 > /tmp/night_dups.json

# Step 4: 生成报告
bash $HOME/.claude/skills/Anki-audit/generate-report.sh \
  --tag-results /tmp/night_tags.json \
  --dup-results /tmp/night_dups.json \
  --output $HOME/Desktop/anki_audit_report.html

# Step 5: 清理临时文件
rm -f /tmp/night_cards.json /tmp/night_tags.json /tmp/night_dups.json
```

#### 8.4 LLM 语义审查（卡片去重）

预筛选出的候选对需要 LLM 逐对审查。策略：
- 高相似度（>0.6）优先处理
- 每次只传入一个候选对，避免 token 浪费
- 分批处理，每批 5-10 对
- 审查结果记录到审计历史

#### 8.5 限速控制

- 遇到 1302 错误（触发并发限制）：暂停 30 秒后重试
- 遇到 1305 错误（平台过载）：暂停 60 秒后重试
- 子 agent 数量根据套餐等级控制（Lite=1, Pro=2, Max=3）
- 夜间非高峰期（22:00-08:00）限流更宽松

#### 8.6 执行审批结果（用户审批后）

用户在 HTML 报告中完成审批并导出 JSON 后：

```bash
# 预览执行计划
bash $HOME/.claude/skills/Anki-audit/execute-approval.sh <decisions.json>

# 确认执行
bash $HOME/.claude/skills/Anki-audit/execute-approval.sh <decisions.json> --confirm
# 然后根据输出中的 instruction 逐项执行
```
