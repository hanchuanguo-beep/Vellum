# 旧的界面草稿

能直接用的是项目根目录里的 Vellum，不是这个草稿。运行 `./build_app.sh`，再打开 `build/Vellum.app`。

# Lexora macOS shell

Build and run the native shell from the project root:

```zsh
./macos/build.sh
open ./macos/build/Lexora
```

The app provides a SwiftUI window, a menu-bar item, keyboard commands, local demo responses, settings storage via `AppStorage`, and system speech. `SelectionMonitor` is deliberately a small seam for the later Accessibility API text reader. The current monitor only observes mouse-up events and does not read text or touch the clipboard.
