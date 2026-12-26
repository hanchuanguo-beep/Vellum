<p align="center">
  <img src="assets/icon.png" alt="Vellum Icon" width="128" height="128" />
</p>

<h1 align="center">Vellum</h1>

<p align="center">
  <strong>轻量、原生的 macOS 划词阅读助手</strong><br />
  选中任意应用中的文字，即时翻译、通俗解释、朗读发音，并围绕当前语境连续追问。
</p>

---

## 为什么做 Vellum

阅读英文文档、技术论文或陌生领域内容时，频繁在浏览器、词典和 AI 对话窗口之间来回切换会不断打断思路。

**Vellum** 驻留在 macOS 菜单栏，不占程序坞空间。你在任意应用中选中一段文字，它会在光标附近浮现一条克制的小工具栏，把「翻译 / 解释 / 发音 / 追问」直接带到阅读现场。

## 核心特性

- **跨应用划词即用**：在浏览器、PDF、编辑器或笔记软件中选中文字，自动弹出轻量工具栏；也支持随时用快捷键 `⌘⇧L` 重新读取当前选区。
- **翻译、解释与发音**：一键完成中英文互译、结合语境的通俗解释以及原生语音朗读。
- **原地连续追问**：结果卡片停留在当前位置，底部支持就同一段文字继续追问；切换新选区时自动开启新会话，不串台。
- **多引擎自由切换**：
  - **本机 AI CLI**：自动发现本机已安装的 `agy`（Antigravity）、`codex`、`claude`、`copilot`、`opencode`（包括 `~/.gemini/bin` 下的 Antigravity 与 ChatGPT 自带的 Codex），每次仅针对当前选区单次只读调用，不污染终端会话。
  - **API 接口**：支持 DeepSeek 及兼容 OpenAI 协议的自定义 API。
  - **自定义可执行程序**：支持填写任意本机可执行文件完整路径，通过标准输入接收上下文提示、标准输出直接渲染到结果卡片。
- **隐私与克制**：API 密钥不写入代码仓库；选区未变化时不改写系统剪贴板；没有安装的本机命令不会显示为可用，也不会用其他程序路径冒充。

## 系统要求

- macOS 13.0 (Ventura) 及以上
- Swift 6.0+（仅源码编译时需要）

## 快速开始

### 方式一：直接运行应用

如果你已构建好 `Vellum.app`，直接双击打开即可。应用会以引号图标常驻顶部菜单栏。

### 方式二：从源码构建

```zsh
git clone https://github.com/hanchuanguo-beep/Vellum.git
cd Vellum
./build_app.sh
open ./build/Vellum.app
```

## 权限与快捷键

- **辅助功能权限**：首次跨应用读取选区时，macOS 会提示授权。请前往「系统设置 → 隐私与安全性 → 辅助功能」开启 Vellum。
- **重新读取选区**：`⌘⇧L`

## 引擎配置说明

打开菜单栏中的 Vellum 设置工作台，可在以下模式间切换：

| 模式 | 说明 |
| --- | --- |
| **本机 CLI** | 优先自动检测并使用已安装的 `agy` / `codex` / `claude` / `copilot` / `opencode`，无需额外配置密钥。 |
| **API 模式** | 支持 DeepSeek 或自定义兼容接口，适合需要稳定云端响应的场景。 |
| **自定义命令** | 指定本地脚本或可执行文件路径，stdin 输入提示词，stdout 返回结果。 |

## 项目结构

```text
Vellum/
├── assets/               # 应用图标资源（PNG / AppIcon.icns）
├── Sources/Vellum/       # 原生 Swift / AppKit 核心源码
│   ├── VellumMain.swift
│   ├── Overlay.swift
│   ├── SelectionReader.swift
│   ├── SelectionService.swift
│   ├── ChatClient.swift
│   ├── CommandCatalog.swift
│   ├── SessionModel.swift
│   ├── TextPolicy.swift
│   └── Secrets.swift
├── Tests/VellumTests/    # 单元测试
├── docs/                 # 需求文档、技术方案与任务清单
├── Package.swift         # Swift Package 配置
└── build_app.sh          # 一键构建与签名脚本
```
