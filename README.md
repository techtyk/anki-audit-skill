# Anki Audit Skill

Anki 知识库离线审计 Claude Code Skill，用于检测知识库中的重复卡片、重复/错位标签，并生成交互式 HTML 审计报告。

## 功能

- **卡片选取**：按时间范围和复习状态智能筛选待审计卡片，优先审计冻结和低频卡片
- **标签审计**：检测重复标签和层级过深的标签路径
- **卡片重复检测**：基于 Jaccard 文本相似度预筛选候选重复对，支持 LLM 语义判断
- **HTML 审计报告**：生成交互式报告，支持筛选、审批、批量操作
- **审批执行**：读取审批结果 JSON，输出执行计划供 Agent 执行
- **审计历史**：本地 JSON 文件记录审计历史，支持冷却期过滤

## 依赖

- Anki 桌面端 + AnkiConnect 插件
- Claude Code (CLI / IDE 扩展)
- 配套的 [Anki Skill](https://github.com/techtyk/anki-skill)（提供 `anki-connect.sh` 等基础设施）

## 安装

```bash
# 克隆到 Claude skills 目录
git clone https://github.com/techtyk/anki-audit-skill.git ~/.claude/skills/Anki-audit
```

## 使用

在 Claude Code 中说"帮我审计一下知识库"即可触发 skill。首次使用会提示确认 API 套餐等级。

详细使用说明见 `skill.md`。

## 开发路线图

见 `ROADMAP.md`。
