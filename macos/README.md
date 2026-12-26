# Lexora macOS shell

Build and run the native shell from the project root:

```zsh
./macos/build.sh
open ./macos/build/Lexora
```

The app provides a SwiftUI window, a menu-bar item, keyboard commands, local demo responses, settings storage via `AppStorage`, and system speech. `SelectionMonitor` is deliberately a small seam for the later Accessibility API text reader. The current monitor only observes mouse-up events and does not read text or touch the clipboard.
