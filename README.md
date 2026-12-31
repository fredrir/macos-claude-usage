# Claude Usage

A macOS menu bar app showing how much Claude Code, Codex, and Antigravity quota you have left.

Requires macOS 26 or later.

## Screenshots

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dropdown-dark.png">
  <img src="docs/screenshots/dropdown-light.png" width="292" alt="Status menu listing Claude, Codex, and Antigravity usage windows with usage bars and reset times, plus a 24-hour token usage chart">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-dark.png">
  <img src="docs/screenshots/menubar-light.png" width="49" alt="Menu bar: four vertical segmented gauges">
</picture>

## Install

```sh
./Scripts/build.sh
open ~/Applications/ClaudeUsage.app
./Scripts/build.sh --signing-identity "Developer ID Application: <YOUR-NAME> (<TEAM-ID>)"
```

> Pre-compiled binaries coming soon!