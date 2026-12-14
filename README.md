# <a href="https://www.superlogical.com/rex"><img src="./docs/images/rex.png" width="36" alt="Rex" align="absmiddle"></a> Rex Agents HUD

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

Requires macOS 13 or later and the `rex` CLI. Enable **Remote Control** in **Rex Settings → General** for instant tab and window switching.

Download the ZIP and matching `.sha256` file from [Releases](https://github.com/justinyanme/rex-agents-hud/releases/latest). From the download directory, verify the archive before opening it. For example, for v0.1.1 run

```bash
shasum -a 256 -c RexAgentsHUD-v0.1.1-macos.zip.sha256
```

Continue only if the result is `OK`. Unzip the archive, drag `RexAgentsHUD.app` to `/Applications`, then open it.

Releases after v0.1.1 are signed with a Developer ID certificate and notarized by Apple, so they open without a Gatekeeper warning. v0.1.1 and earlier are ad-hoc signed only; to open those, use **System Settings → Privacy & Security → Open Anyway** after the first launch attempt (see [Apple’s guidance](https://support.apple.com/en-us/102445)).

### Build from Source

```bash
# Build for current architecture and install to /Applications
./hud/build.sh --install

# Or build a Universal Binary (arm64 + x86_64)
./hud/build.sh --universal --version 0.1.1
```

### Optional: Rex Native Extension (`init.lua`)

The menu bar app works on its own. To add the `agent_list` and `agent_hud` commands, download the source as well. Keep `init.lua` and `agent_list.lua` together. If you already have a `~/.config/rex/init.lua`, add this line with your checkout’s absolute path and reload Rex.

```lua
dofile("/absolute/path/to/rex-agents-hud/init.lua")
```

With no existing configuration, copy both Lua files into `~/.config/rex/`. The HUD command toggles a running instance, otherwise it opens `/Applications/RexAgentsHUD.app`. If the app is absent, it launches `hud/RexAgentsHUD` alongside the original Lua files in a built checkout.

## Privacy

The HUD queries the Rex CLI for local sessions and configured remote hosts. It displays project names, task titles and status messages that may contain private information. Check the panel before sharing your screen. For local Antigravity sessions, it can read the matching title from the CLI’s conversation summaries database in read-only mode.

The app saves your keyboard shortcut in macOS preferences and sends no analytics. If you grant Accessibility access, it can also raise the matching Rex window.

## Contributing and security

See [Contributing](CONTRIBUTING.md) for local checks and [Security](SECURITY.md) for private vulnerability reports.

## License and attribution

[MIT](LICENSE). The app includes [third-party notices](hud/ThirdPartyNOTICES.txt).

Rex Agents HUD is an independent community project unaffiliated with Superlogical. The [Rex logo](https://www.superlogical.com/rex-apple-touch-icon.png) belongs to Superlogical and is used here to identify Rex. Brand marks remain the property of their respective owners.
