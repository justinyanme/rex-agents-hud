# Rex Agent List

A native Rex extension for discovering, prioritizing, and jumping to running coding agents across sessions.

## Language

**Agent**:
A coding agent active in a terminal pane's process tree (either in the foreground or as an ancestor of a running tool command), matched against a known coding-agent list.
_Avoid_: Session, pane, worker, process

**Agent State**:
The lifecycle status of an Agent—`blocked`, `error`, `done`, `working`, `idle`, or `unknown`—used to indicate whether it needs human attention.
_Avoid_: Status, phase, mode

**Attention Priority**:
The ordering of Agents from most urgent to least urgent (`blocked` > `error` > `done` > `working` > `idle`/`unknown`) so Agents waiting on the user appear first.
_Avoid_: Sort order, rank

**Host**:
A machine running a Rex server—either the local Mac or a configured remote host—whose sessions are aggregated into the Agent List.
_Avoid_: Machine, node, server, remote

**Popover Mode**:
The default transient presentation anchored beneath the macOS menu bar icon that dismisses automatically when focus leaves.
_Avoid_: Dropdown, menu, popup

**Pinned Mode**:
The persistent floating presentation that stays above windows across spaces and full-screen apps until unpinned or collapsed.
_Avoid_: Sticky mode, always-on-top mode, detached mode
