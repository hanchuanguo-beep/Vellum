# PROJECT_CONTEXT — Vellum 项目上下文

本文档记录当前代码真实存在的结构和约定，供后续 AI 与开发者使用。

## 项目定位

Vellum 是 macOS 原生划词阅读助手。核心流程是读取其他应用的选区，在光标附近显示工具栏，再通过用户选择的本机 CLI 完成翻译、解释和追问。

- Bundle ID：`com.vellum.mac`
- 当前版本：`0.6.0`
- 仓库：`https://github.com/hanchuanguo-beep/Vellum`
- 平台：macOS 13+

## 技术栈

- Swift 6.0、Swift Package Manager
- SwiftUI 与 AppKit
- ApplicationServices Accessibility API
- AppKit 全局鼠标/键盘监听、剪贴板保护、系统朗读
- Foundation `Process` 子进程、URLSession

## 模块

| 文件 | 作用 |
| --- | --- |
| `VellumMain.swift` | 应用入口、菜单栏、设置工作台 |
| `SelectionService.swift` | 全局事件监听、划词触发、快捷键与复制兜底 |
| `SelectionReader.swift` | Accessibility 选区和上下文读取 |
| `TextPolicy.swift` | 选区过滤、上下文窗口、剪贴板恢复、提示词 |
| `Overlay.swift` | 工具栏和结果卡片窗口 |
| `SessionModel.swift` | 会话、快译路由、CLI/模型选择、流式状态、追问和朗读 |
| `FastTranslator.swift` | 与大模型解耦的轻量快译（缓存、Apple 离线翻译、预热 HTTP/2 快译、本机词典兜底） |
| `ChatClient.swift` | 调用当前 CLI 或 ACP 常驻会话（仅用于 AI 解释与追问） |
| `AntigravityACP.swift` | Antigravity ACP 单进程常驻、待命会话预热与追问会话复用 |
| `CommandCatalog.swift` | CLI 发现、模型候选、命令参数和输出解析 |
| `Secrets.swift` | 本地安全配置读取 |

## CLI 与模型

当前默认回答源是 CLI。已核对并可发现的 CLI 是：

- Antigravity `agy`，默认 `gemini-4-hydrogen-low`。同一轮实测里，它的模型耗时低于 Neon、Helium、Carbon 的低思考档。
- ChatGPT 内置 Codex，默认 `gpt-6-luna`。目录说明它是面向简单任务的快速模型。这次没能计时，因为账号额度已满。`gpt-5.5` 在 ChatGPT 账号下会被拒绝，不放进列表。

Antigravity ACP 建立会话后，用 `session/set_config_option` 设置模型，并把思考档设成用户选的最快、均衡或更深。工作台只列出这台电脑上已安装的命令。回答不经过 DeepSeek。

## 开发约定

1. 选区读取优先使用 Accessibility，只有满足安全条件时才使用复制兜底。
2. 复制兜底必须备份并恢复用户剪贴板。
3. 选区变化会取消旧请求，旧回答不能写入新选区。
4. CLI 路径必须匹配自身命令名，不能用另一个程序冒充。
5. 不把 API Key、密码或完整选文写入仓库日志。
6. 重新签名后应检查辅助功能授权是否仍属于当前应用身份。

## 已知限制

- 跨应用实测依赖 macOS 辅助功能授权。若系统确认框尚未完成，应用无法读取其他应用的选区。
- 构建脚本当前直接复制 `arm64` 产物，Universal Binary 待确认。
