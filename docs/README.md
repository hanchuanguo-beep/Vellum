# Vellum

Vellum 是原生 macOS 划词阅读助手。选中文字后可翻译、解释、朗读，并在同一张卡片中继续追问。

## 当前版本

- 版本：`0.5.0`
- 系统：macOS 13+
- 架构：当前构建脚本产出 Apple Silicon `arm64`，Intel 支持待确认
- 回答源：本机 CLI，默认优先当前 CLI 的最快模型
- 已实测 CLI：Antigravity `agy`、ChatGPT 内置 Codex

## 使用

1. 打开 `/Applications/Vellum.app`。
2. 在“系统设置 → 隐私与安全性 → 辅助功能”允许 Vellum。
3. 在任意支持选区读取的应用中拖选文字，或按 `⌘⇧L`。
4. 点击翻译、解释、发音或继续追问。

## 设置

工作台只保留实际需要的配置。

- 翻译语言和暂停
- 已安装的命令，以及一个“其他”路径
- 模型
- 速度：最快、均衡、更深
- 试一次

没有手动选过模型时，用该命令的最快模型。Antigravity 是 Hydrogen 的最快档，Codex 是 GPT-6 Luna。应用不要求 DeepSeek。没安装的命令不显示。

## 从源码构建

```zsh
git clone https://github.com/hanchuanguo-beep/Vellum.git
cd Vellum
./build_app.sh
open build/Vellum.app
```

`build_app.sh` 会编译、生成应用包、加入图标并优先使用本机 `Vellum Local` 证书签名。没有该证书时会回退到 ad-hoc 签名。

## 开发检查

```zsh
swift build -c release
codesign --verify --deep --strict build/Vellum.app
```

纯逻辑测试位于 `Tests/VellumTests/`。当前环境的 `swift test` 可能因 SwiftPM 无法解析 `XCTest` 而失败，生产构建不受影响。
