# ARCHITECTURE — Vellum 系统架构

## 目录

```text
Vellum/
├── Package.swift
├── build_app.sh
├── assets/AppIcon.icns
├── Sources/Vellum/
├── Tests/VellumTests/
└── docs/
```

## 数据流

```mermaid
flowchart TD
  A[用户拖选或按 ⌘⇧L] --> B[SelectionService]
  B --> C[SelectionReader]
  C -->|读取成功| D[TextPolicy]
  C -->|读取失败且安全| E[复制兜底并恢复剪贴板]
  E --> D
  D --> F[SessionModel]
  F --> G[OverlayController]
  G -->|翻译/解释/追问| H[ChatClient]
  H --> I[当前 CLI 或 Antigravity ACP]
  G -->|发音| J[macOS 系统朗读]
  I --> F
```

## 运行边界

- UI 和会话状态运行在主线程模型中。
- CLI 通过 `Process` 调用，Antigravity 优先复用常驻 ACP 会话。
- 选区、上下文和会话只在当前运行内存中使用，当前代码没有数据库或自建后端。
- `OverlayController` 使用独立浮动窗口，结果卡片由关闭按钮或 `Esc` 关闭。

## 配置流

`SessionModel` 保存当前命令、模型、速度、翻译语言和暂停状态。没有手动选过模型时，启动后使用该命令的最快模型。切换命令时，如果当前模型不属于新命令，就改用新命令的最快模型。旧的 DeepSeek 模型名会被清掉。
