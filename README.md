# Lexora

Lexora 是一个 macOS 划词理解助手。选中文字后，可以翻译、解释、发音和继续追问。

## 直接使用

桌面上已经生成 `Lexora.app`，双击即可打开。

也可以在项目目录运行：

```zsh
./build_app.sh
open ./build/Lexora.app
```

## 当前能力

- `⌘⇧L` 尝试读取当前应用的真实选区
- 翻译、通俗解释和连续追问
- 使用 macOS 系统声音朗读
- 默认连接 DeepSeek，密钥从 OpenBot 保险库读取，不写入项目
- 设置页支持本地演示模式和其他 OpenAI Chat Completions 兼容服务

首次使用全局读取时，macOS 可能要求给 Lexora 开启“辅助功能”权限。

## 开发

```zsh
swift build -c release
./build_app.sh
```
