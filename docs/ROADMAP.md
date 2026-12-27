# ROADMAP — Vellum 迭代路线

## 已完成

- [x] 原生 macOS 应用、菜单栏入口和 Dock 可见的工作台
- [x] Accessibility 选区读取、复制兜底和剪贴板恢复
- [x] 翻译、通俗解释、系统朗读、连续追问
- [x] Antigravity 与 Codex CLI 发现、模型选择和连接测试
- [x] Antigravity ACP 常驻会话，思考档跟随用户选择的速度
- [x] 极简 CLI/模型工作台，移除强制 DeepSeek/API 入口
- [x] 本地签名证书、应用图标、公开 GitHub 仓库
- [x] 清理旧 `macos/`、`prototype/`、`build/` 和桌面旧压缩包

## 当前验证

- [x] `swift build -c release`
- [x] `codesign --verify --deep --strict`
- [x] Antigravity 连接测试
- [x] Codex 连接测试
- [x] 在当前 macOS 会话中，用快捷键读到别的应用里的选区，并完成翻译、解释、追问、发音和关闭。拖选手势仍依赖目标应用是否把选区交给系统。

## 后续规划（待确认）

- [ ] Claude、Copilot、OpenCode 的本机真实调用与模型发现
- [ ] 自定义快捷键
- [ ] Universal Binary 与正式 Apple Developer 签名
- [ ] GitHub Release 自动打包
- [ ] 历史记录、生词本和导出
