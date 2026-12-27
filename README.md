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

**Vellum** 驻留在 macOS 菜单栏，也能从程序坞和“应用程序”打开。你在任意应用中选中一段文字，它会在光标附近浮现一条小工具栏，把翻译、解释、发音和追问直接带到阅读现场。

## 核心特性

- **跨应用划词即用**：在浏览器、PDF、编辑器或笔记软件中选中文字，自动弹出轻量工具栏；也支持随时用快捷键 `⌘⇧L` 重新读取当前选区。
- **秒出轻量翻译，与大模型解耦**：点击「翻译」不再启动大模型读上下文，优先走内存缓存与已安装的 Apple 离线翻译，其次走预热 HTTP/2 轻量快译（支持自动备选与离线系统词典兜底），中英日自动互译，通常 0.25 秒左右出结果。
- **AI 解释与原地追问**：点击「解释」或在结果卡片底部继续追问时，才调用你选择的本机 CLI 模型；卡片顶部支持「翻译 / 解释」一键切换，Antigravity ACP 会预热待命会话并在追问中复用原会话缓存。
- **自己选模型和速度**：只显示这台电脑上已经装好的命令。Antigravity 默认用测过的最快档 Hydrogen，Codex 默认用目录里标明适合简单任务的 GPT-6 Luna。速度可以改成最快、均衡或更深。
- **不绑定某一家接口**：没有 DeepSeek 也能用。没装的命令不会出现，也不会拿别的程序去冒充。
- **隐私与克制**：选区未变化时不改写系统剪贴板。回答走本机命令，不把密钥写进仓库。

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

打开 Vellum 后，设置页只有这几项：

| 项目 | 说明 |
| --- | --- |
| **翻译** | 轻量快译目标语言（中文、English、日本語，同语言自动互译），以及暂停划词。 |
| **AI 解释** | 在已安装的 Antigravity、Codex 之间切换，用于语境解释与追问；需要别的程序时选“其他”并填路径。 |
| **模型** | 当前 CLI 下的模型，未手动选择时默认该命令的最快模型。 |
| **速度** | 最快、均衡、更深。 |
| **试一次** | 用当前 AI 命令问一句，确认能连通。 |

## 项目结构

```text
Vellum/
├── assets/               # 应用图标资源（PNG / AppIcon.icns）
├── Sources/Vellum/       # 原生 Swift / AppKit 核心源码
│   ├── VellumMain.swift
│   ├── Overlay.swift
│   ├── SelectionReader.swift
│   ├── SelectionService.swift
│   ├── FastTranslator.swift
│   ├── AntigravityACP.swift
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
