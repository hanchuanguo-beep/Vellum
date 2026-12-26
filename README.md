# Vellum

Vellum 是一个 macOS 划词助手。选中文字后，文字旁边会出现一条小工具，可以翻译、解释、听读音，并接着追问。

## 直接使用

桌面上的 `Vellum.app` 双击即可。它住在菜单栏，不占程序坞。

也可以在项目目录运行：

```zsh
./build_app.sh
open ./build/Vellum.app
```

首次读取其他应用里的选中文字时，macOS 会要求在「系统设置 → 隐私与安全性 → 辅助功能」里允许 Vellum。

快捷键 `⌘⇧L` 会再读一次当前选区。

第一次打开时，如果这台 Mac 上有 Antigravity（`agy`），就用它回答。没有的话，用保险库里的 DeepSeek。密钥不会写进项目。

## 本机命令

设置里可以在 DeepSeek 和本机命令之间切换。Vellum 会查找 `agy`、`codex`、`claude`、`copilot` 和 `opencode`，也包括 `~/.gemini/bin` 里的 Antigravity，以及 ChatGPT 自带的 Codex。每次只问当前这句，不接着终端里的上一轮。没有安装的命令不能选中，也不会拿别的程序的路径去顶替。

如果使用自定义程序，选择“自定义命令”并填写可执行文件完整路径。程序会从标准输入收到包含角色、选中文字和上下文的提示，标准输出会显示在结果卡片里。
