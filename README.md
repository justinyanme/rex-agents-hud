# <a href="https://www.superlogical.com/rex"><img src="./docs/images/rex.png" width="36" alt="Rex" align="center"></a> Rex Agents HUD

See which coding agents need your attention and jump straight to their panes in [Rex by Superlogical](https://www.superlogical.com/rex). This macOS menu bar app and native Rex extension work across local and remote hosts.

<p align="center">
  <img src="./docs/images/agents-hud.png" width="312" alt="Rex Agents HUD showing Claude waiting for permission on a MacBook and Codex working on a remote host">
</p>

Supports `claude`, `codex`, `pi`, `agy`, `gemini`, `opencode`, `amp`, `aider`, and `crush`.

## Features

- **Menu Bar Live Summary**: Real-time counts for `blocked`/`error`, `done`, and `working` agents with an animated braille spinner.
- **Popover Mode & Pinned Mode**: Click the menu bar item (or press the global shortcut) to glance and jump; pin or drag the panel to keep it floating across spaces and full-screen apps, or collapse it to a compact pill.
- **Global Shortcut**: Default `⌥⇧A` (customizable or clearable in the in-panel **Settings** view, `⌘,`). Works across all apps and full-screen spaces without Accessibility permission via Carbon `RegisterEventHotKey`.
- **Keyboard-First Navigation**: Summon with shortcut, navigate with `↑`/`↓` or `j`/`k`, filter with `/` or `⌘F`, press `Enter` to focus the agent pane in Rex, or `Esc` to dismiss and return focus to your previous app.
- **Multi-Host Support**: Aggregates local and configured remote Rex SSH hosts, prioritized by Attention Priority (`blocked` > `error` > `done` > `working` > `idle`).

## Install

### Download from GitHub Releases

1. Download `RexAgentsHUD-vX.Y.Z-macos.zip` from [Releases](https://github.com/justinyanme/rex-agents-hud/releases).
2. Unzip and drag `RexAgentsHUD.app` into `/Applications`.
3. Because the release build is ad-hoc signed (not notarized with an Apple Developer ID), remove the quarantine flag once before first launch:

```bash
xattr -cr /Applications/RexAgentsHUD.app
open /Applications/RexAgentsHUD.app
```

> **Note**: Requires macOS 13.0+ and the `rex` CLI installed locally. Enable **Remote Control** in **Rex Settings → General** for instant tab/window switching.

### Build from Source

```bash
# Build for current architecture and install to /Applications
./hud/build.sh --install

# Or build a Universal Binary (arm64 + x86_64)
./hud/build.sh --universal --version 0.1.0
```

### Optional: Rex Native Extension (`init.lua`)

If you also want the native Rex command palette actions (`agent_list` and `agent_hud`), symlink or load `init.lua` and `agent_list.lua` from `~/.config/rex`.

## Release Process

Push a semver tag starting with `v` to trigger the GitHub Actions release workflow:

```bash
git tag v0.1.0
git push origin v0.1.0
```

GitHub Actions builds a Universal Binary `.app`, packages `RexAgentsHUD-v<version>-macos.zip` with a SHA-256 checksum, and publishes a GitHub Release automatically.

## License

MIT — see [LICENSE](./LICENSE) and [hud/ThirdPartyNOTICES.txt](./hud/ThirdPartyNOTICES.txt).
