import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import WebKit
import SQLite3

// MARK: - Rex CLI JSON Models

private struct RexHostsResponse: Decodable, Sendable {
    let hosts: [RexHostWrapper]?
}

private struct RexHostWrapper: Decodable, Sendable {
    let host: RexHostRecord?
}

private struct RexHostRecord: Decodable, Sendable {
    let id: String?
    let label: String?
}

private struct RexSessionList: Decodable, Sendable {
    let sessions: [RexSessionSummary]?
}

private struct RexSessionSummary: Decodable, Sendable {
    let session_id: String
    let label: String?
}

private struct RexSessionView: Decodable, Sendable {
    let session_id: String?
    let label: String?
    let active_window_id: String?
    let windows: [RexWindow]?
}

private struct RexWindow: Decodable, Sendable {
    let window_id: String
    let label: String?
    let focused_block_id: String?
    let layers: [RexLayer]?
}

private struct RexLayer: Decodable, Sendable {
    let blocks: [RexBlock]?
}

private struct RexBlock: Decodable, Sendable {
    let block_id: String
    let label: String?
    let creator_name: String?
}

private struct RexProcessInfo: Decodable, Sendable {
    let foreground: RexProcessEntry?
    let ancestors: [RexProcessEntry]?
}

private struct RexProcessEntry: Decodable, Sendable {
    let pid: Int?
    let argv0: String?
    let name: String?
    let script: String?
    let invoked_path: String?
    let path: String?
    let cwd: String?
}

private struct RexTerminalTitle: Decodable, Sendable {
    let title: String?
}

private struct RexProgramStatusInfo: Decodable, Sendable {
    let records: [RexProgramStatusRecord]?
}

private struct RexProgramStatusRecord: Decodable, Sendable {
    let state: String?
    let kind: String?
    let progress: Double?
    let app: String?
    let effective_app: String?
    let title: String?
    let msg: String?
    let updated_at: String?
}

private struct RexClientList: Decodable, Sendable {
    let clients: [RexClient]?
}

private struct RexClient: Decodable, Sendable {
    let client_id: String
    let info: RexClientInfo?
    let principal: RexClientPrincipal?
    let connection_state: String?
}

private struct RexClientPrincipal: Decodable, Sendable {
    let transport: String?
}

private struct RexClientInfo: Decodable, Sendable {
    let kind: String?
    let platform: String?
    let name: String?
    let label: String?
}

// MARK: - HUD Bridge Payload Models

private struct HudHostItem: Encodable, Sendable {
    let id: String
    let label: String
    let isLocal: Bool
    /// "online", "connecting" (no answer yet) or "offline".
    let status: String
    /// Why the last poll of an offline host failed, as reported by rex.
    var error: String? = nil
}

private struct HudAgentItem: Encodable, Sendable {
    let id: String
    let hostId: String
    let hostLabel: String
    let isLocal: Bool
    let sessionId: String
    let sessionLabel: String
    let windowId: String
    let blockId: String
    let project: String
    let context: String
    let agent: String
    let title: String
    let state: String
    let kind: String?
    let progress: Int?
    let msg: String
    let isCurrent: Bool
}

private struct HudSnapshot: Sendable {
    let generation: UInt64
    let hosts: [HudHostItem]
    let agents: [HudAgentItem]
}

private struct HudPayload: Encodable, Sendable {
    let hosts: [HudHostItem]
    let agents: [HudAgentItem]
    let pinned: Bool
    let collapsed: Bool
}

private struct FocusResult: Sendable {
    let activatedRex: Bool
    let notice: String?
    let isWarning: Bool
}

// MARK: - Rex CLI Runner

/// Holds pipe output read on another queue.
private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()
    func set(_ data: Data) { lock.lock(); value = data; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return value }
}

private struct RexCLIError: Error, Sendable {
    let message: String

    init(message: String) {
        self.message = message
    }

    /// Rex prints one line per failed probe; the first line names the underlying cause.
    init(stderr: String, exitCode: Int32) {
        let firstLine = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        var text = firstLine ?? "rex exited with status \(exitCode)"
        if text.hasPrefix("Error: ") {
            text.removeFirst("Error: ".count)
        }
        if text.count > 240 {
            text = String(text.prefix(239)) + "…"
        }
        self.message = text
    }
}

private final class RexCLI: Sendable {
    let binaryPath: String

    init() {
        self.binaryPath = RexCLI.locateRexBinary()
    }

    static func locateRexBinary() -> String {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment

        if let explicit = env["REX_BIN"], !explicit.isEmpty, fm.isExecutableFile(atPath: explicit) {
            return explicit
        }

        if let pathEnv = env["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/rex"
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }

        let home = fm.homeDirectoryForCurrentUser.path
        let fallbacks = [
            "/opt/homebrew/bin/rex",
            "/usr/local/bin/rex",
            "\(home)/.local/bin/rex",
            "\(home)/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
        ]

        for candidate in fallbacks where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }

        return "/opt/homebrew/bin/rex"
    }

    private func prefixed(_ arguments: [String], remoteHost: String?, timeout: String = "4s") -> [String] {
        guard let remoteHost, !remoteHost.isEmpty else {
            return arguments
        }
        return ["--timeout", timeout, "-S", remoteHost] + arguments
    }

    func run(_ arguments: [String], remoteHost: String? = nil, timeout: String = "4s") -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = prefixed(arguments, remoteHost: remoteHost, timeout: timeout)

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            return nil
        }
        return data
    }

    /// Like `runJSON`, but on failure reports why: rex's own stderr, or a launch/decode error.
    func runJSONReportingError<T: Decodable>(
        _ arguments: [String],
        as type: T.Type,
        remoteHost: String? = nil,
        timeout: String = "4s"
    ) -> Result<T, RexCLIError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = prefixed(arguments, remoteHost: remoteHost, timeout: timeout)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return .failure(RexCLIError(message: "Could not run rex at \(binaryPath): \(error.localizedDescription)"))
        }

        // Drain stderr concurrently so a chatty failure cannot block on a full pipe.
        let errBox = LockedData()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            errGroup.leave()
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        errGroup.wait()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let stderrText = String(data: errBox.get(), encoding: .utf8) ?? ""
            return .failure(RexCLIError(stderr: stderrText, exitCode: process.terminationStatus))
        }
        do {
            return .success(try JSONDecoder().decode(T.self, from: data))
        } catch {
            return .failure(RexCLIError(message: "Unexpected response from rex: \(error.localizedDescription)"))
        }
    }

    func runCapturingError(
        _ arguments: [String],
        remoteHost: String? = nil,
        timeout: String = "4s"
    ) -> (ok: Bool, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = prefixed(arguments, remoteHost: remoteHost, timeout: timeout)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return (false, error.localizedDescription)
        }

        let errBox = LockedData()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            errGroup.leave()
        }

        _ = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        errGroup.wait()
        process.waitUntilExit()

        let stderrText = String(data: errBox.get(), encoding: .utf8) ?? ""
        return (process.terminationStatus == 0, stderrText)
    }

    func runJSON<T: Decodable>(
        _ arguments: [String],
        as type: T.Type,
        remoteHost: String? = nil,
        timeout: String = "4s"
    ) -> T? {
        guard let data = run(arguments, remoteHost: remoteHost, timeout: timeout), !data.isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func apiCall<T: Decodable>(
        _ method: String,
        params: [String: Any],
        as type: T.Type,
        remoteHost: String? = nil,
        timeout: String = "4s"
    ) -> T? {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: params, options: []),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return nil
        }
        return runJSON(["api", "call", method, jsonString], as: type, remoteHost: remoteHost, timeout: timeout)
    }

    @discardableResult
    func apiCallVoid(
        _ method: String,
        params: [String: Any],
        remoteHost: String? = nil,
        timeout: String = "4s"
    ) -> Bool {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: params, options: []),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return false
        }
        return run(["api", "call", method, jsonString], remoteHost: remoteHost, timeout: timeout) != nil
    }

    func apiCallCapturingError(
        _ method: String,
        params: [String: Any],
        remoteHost: String? = nil,
        timeout: String = "8s"
    ) -> (ok: Bool, stderr: String) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: params, options: []),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return (false, "invalid params")
        }
        return runCapturingError(["api", "call", method, jsonString], remoteHost: remoteHost, timeout: timeout)
    }
}

// MARK: - Live Rex Data Engine

private final class RexDataEngine: @unchecked Sendable {
    private static let terminalCreator = "com.superlogical.terminal"
    private static let agentWhitelist: [String: String] = [
        "pi": "pi",
        "agy": "agy",
        "antigravity": "agy",
        "antigravity-cli": "agy",
        "claude": "claude",
        "codex": "codex",
        "opencode": "opencode",
        "amp": "amp",
        "aider": "aider",
        "gemini": "gemini",
        "crush": "crush",
    ]
    private static let statePriority: [String: Int] = [
        "blocked": 1,
        "error": 2,
        "done": 3,
        "working": 4,
        "idle": 5,
        "unknown": 6,
    ]
    private static let ignoredBlockEventNames: Set<String> = [
        "size_changed",
        "selection_copied",
        "clipboard_written",
        "ports_changed",
        "url_clicked",
        "bell",
        "title_changed",
        "modes_changed",
    ]

    private struct SortableEntry: Sendable {
        let item: HudAgentItem
        let prio: Int
        let updatedAt: String
        let isLocal: Bool
        let sIdx: Int
        let wIdx: Int
        let bIdx: Int
    }

    private let cli = RexCLI()
    private let workQueue = DispatchQueue(label: "me.justinyan.rex-agents-hud.data", qos: .userInitiated)
    private let remoteQueue = DispatchQueue(label: "me.justinyan.rex-agents-hud.remote", qos: .utility, attributes: .concurrent)
    private let focusQueue = DispatchQueue(label: "me.justinyan.rex-agents-hud.focus", qos: .userInteractive)
    private let streamQueue = DispatchQueue(label: "me.justinyan.rex-agents-hud.events", qos: .utility)
    private let stateLock = NSLock()
    private let cacheLock = NSLock()
    private let fallbackHostLabel: String
    private let localComputerName: String?

    private let onUpdate: @Sendable (HudSnapshot) -> Void

    private var isStopped = false
    private var eventsProcess: Process?
    private var debounceWorkItem: DispatchWorkItem?
    private var fallbackTimer: DispatchSourceTimer?
    private var remoteTimer: DispatchSourceTimer?

    // Per-host cached state (protected by cacheLock)
    private var snapshotGeneration: UInt64 = 0
    private var localHost: HudHostItem
    private var localAgents: [SortableEntry] = []
    private var remoteHostOrder: [String] = []
    private var remoteHostStates: [String: RemoteHostState] = [:]
    private var remoteAgentsByHost: [String: [SortableEntry]] = [:]
    private var remotePollsInFlight: Set<String> = []
    private var remoteRetriesPending: Set<String> = []

    /// Rex brings an SSH tunnel up on demand (its ssh ConnectTimeout is 10s), so a host that has not
    /// answered yet gets a cold-start budget; a host that is up gets the normal one.
    private static let remoteColdTimeout = "15s"
    private static let remoteWarmTimeout = "6s"
    /// An online host must fail this many polls in a row before it is shown offline.
    private static let remoteFailuresBeforeOffline = 2

    private struct RemoteHostState {
        var status = "connecting"
        var consecutiveFailures = 0
        var lastError: String?
    }

    init(onUpdate: @escaping @Sendable (HudSnapshot) -> Void) {
        let rawHost = ProcessInfo.processInfo.hostName
        let stripped = rawHost.hasSuffix(".local")
            ? String(rawHost.dropLast(".local".count))
            : rawHost
        let fallback = stripped.isEmpty ? rawHost : stripped
        self.fallbackHostLabel = fallback
        self.localComputerName = Host.current().localizedName
        self.localHost = HudHostItem(id: "local", label: fallback, isLocal: true, status: "online")
        self.onUpdate = onUpdate
    }

    func start() {
        refreshNow(includeRemote: true)
        startEventStream()
        startFallbackTimer()
        startRemoteTimer()
    }

    func stop() {
        stateLock.lock()
        isStopped = true
        let proc = eventsProcess
        eventsProcess = nil
        stateLock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
        }

        workQueue.async { [weak self] in
            self?.debounceWorkItem?.cancel()
            self?.debounceWorkItem = nil
            self?.fallbackTimer?.cancel()
            self?.fallbackTimer = nil
            self?.remoteTimer?.cancel()
            self?.remoteTimer = nil
        }
    }

    func refreshNow(includeRemote: Bool = true) {
        refreshLocal()
        if includeRemote {
            refreshRemoteHosts()
        }
    }

    func focusAgent(
        hostId: String,
        hostLabel: String,
        isLocal: Bool,
        sessionId: String,
        sessionLabel: String,
        windowId: String,
        blockId: String,
        onDone: @escaping @Sendable (FocusResult) -> Void
    ) {
        focusQueue.async { [weak self] in
            guard let self else { return }

            let knownHostSessionLabels = self.knownSessionLabels(forHostId: hostId, fallbackSessionLabel: sessionLabel, hostLabel: hostLabel)
            let treatAsLocal = isLocal || hostId == "local" || hostLabel.isEmpty
            if treatAsLocal {
                _ = self.cli.apiCallVoid("session.focus_block", params: [
                    "session_id": sessionId,
                    "block_id": blockId,
                ])

                let targetHost = hostLabel.isEmpty ? self.localHost.label : hostLabel
                Self.raiseMatchingRexWindowIfMultiple(
                    targetSessionLabel: sessionLabel,
                    hostLabel: targetHost,
                    hostSessionLabels: knownHostSessionLabels
                )

                var notice: String? = nil
                var isWarning = false
                if let clientId = self.resolveMacAppClientId(remoteHost: nil) {
                    let res = self.cli.runCapturingError([
                        "-C", clientId,
                        "do", "session.select",
                        "session_id=\(sessionId)",
                        "window_id=\(windowId)",
                    ])
                    if !res.ok {
                        isWarning = true
                        if Self.isRemoteControlDisabledError(res.stderr) {
                            notice = "Enable Remote Control in Rex Settings → General"
                        } else {
                            let trimmed = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                            notice = trimmed.isEmpty ? "Could not switch Rex tab" : trimmed
                        }
                    }
                }

                onDone(FocusResult(activatedRex: !isWarning, notice: notice, isWarning: isWarning))
                self.scheduleDebouncedLocalRefresh(delay: 0.12)
                return
            }

            // Remote host jump
            let focusRes = self.cli.apiCallCapturingError(
                "session.focus_block",
                params: [
                    "session_id": sessionId,
                    "block_id": blockId,
                ],
                remoteHost: hostLabel,
                timeout: "8s"
            )

            guard focusRes.ok else {
                let lowerErr = focusRes.stderr.lowercased()
                let notice: String
                if lowerErr.contains("not_found") || lowerErr.contains("not found") {
                    notice = "Pane closed on \(hostLabel)"
                } else if lowerErr.contains("timeout") || lowerErr.contains("deadline") {
                    notice = "Timed out reaching \(hostLabel)"
                } else {
                    let trimmed = focusRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    notice = trimmed.isEmpty ? "Could not reach \(hostLabel)" : String(trimmed.prefix(80))
                }
                onDone(FocusResult(activatedRex: false, notice: notice, isWarning: true))
                self.pollRemoteHost(label: hostLabel)
                return
            }

            Self.raiseMatchingRexWindowIfMultiple(
                targetSessionLabel: sessionLabel,
                hostLabel: hostLabel,
                hostSessionLabels: knownHostSessionLabels
            )

            var selectSucceeded = false
            var remoteControlBlocked = false
            if let clientId = self.resolveMacAppClientId(remoteHost: hostLabel, timeout: "8s") {
                let res = self.cli.runCapturingError(
                    [
                        "-C", clientId,
                        "do", "session.select",
                        "session_id=\(sessionId)",
                        "window_id=\(windowId)",
                    ],
                    remoteHost: hostLabel,
                    timeout: "8s"
                )
                selectSucceeded = res.ok
                if !res.ok && Self.isRemoteControlDisabledError(res.stderr) {
                    remoteControlBlocked = true
                }
            }

            let notice: String?
            let isWarning: Bool
            if selectSucceeded {
                notice = nil
                isWarning = false
            } else if remoteControlBlocked {
                notice = "Enable Remote Control in Rex Settings → General"
                isWarning = true
            } else {
                notice = "Focused on \(hostLabel)"
                isWarning = false
            }
            onDone(FocusResult(activatedRex: !isWarning, notice: notice, isWarning: isWarning))
            self.pollRemoteHost(label: hostLabel)
        }
    }

    private func knownSessionLabels(
        forHostId hostId: String,
        fallbackSessionLabel: String,
        hostLabel: String
    ) -> Set<String> {
        cacheLock.lock()
        let entries: [SortableEntry] = (hostId == "local")
            ? localAgents
            : (remoteAgentsByHost[hostId] ?? [])
        let localLbl = localHost.label
        cacheLock.unlock()

        var labels = Set<String>()
        for entry in entries where !entry.item.sessionLabel.isEmpty {
            labels.insert(entry.item.sessionLabel)
        }
        if !fallbackSessionLabel.isEmpty {
            labels.insert(fallbackSessionLabel)
        }
        if !hostLabel.isEmpty {
            labels.insert(hostLabel)
        } else if hostId == "local", !localLbl.isEmpty {
            labels.insert(localLbl)
        }
        return labels
    }

    private static func raiseMatchingRexWindowIfMultiple(
        targetSessionLabel: String,
        hostLabel: String,
        hostSessionLabels: Set<String>
    ) {
        guard AXIsProcessTrusted() else { return }
        guard let rexApp = NSWorkspace.shared.runningApplications.first(where: { app in
            if app.localizedName == "Rex" { return true }
            if let bid = app.bundleIdentifier?.lowercased() {
                return bid.contains("rex") && !bid.contains("server") && !bid.contains("hud")
            }
            return false
        }) else {
            return
        }

        let appElem = AXUIElementCreateApplication(rexApp.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let allWindows = windowsRef as? [AXUIElement]
        else {
            return
        }

        var sessionWindows: [(element: AXUIElement, title: String)] = []
        for win in allWindows {
            var subroleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef)
            guard (subroleRef as? String) == "AXStandardWindow" else { continue }

            var titleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef)
            let title = (titleRef as? String) ?? ""
            if title.isEmpty || title == "Settings" || title.hasPrefix("Settings - ") {
                continue
            }
            sessionWindows.append((win, title))
        }

        // Only disambiguate when multiple Rex session windows are open.
        guard sessionWindows.count >= 2 else { return }

        var matched: AXUIElement? = nil
        if !targetSessionLabel.isEmpty {
            let suffix = " - \(targetSessionLabel)"
            matched = sessionWindows.first(where: { $0.title.hasSuffix(suffix) || $0.title == targetSessionLabel })?.element
        }
        if matched == nil {
            for candidate in hostSessionLabels where !candidate.isEmpty {
                let suffix = " - \(candidate)"
                if let found = sessionWindows.first(where: { $0.title.hasSuffix(suffix) || $0.title == candidate }) {
                    matched = found.element
                    break
                }
            }
        }
        if matched == nil, !hostLabel.isEmpty {
            let suffix = " - \(hostLabel)"
            matched = sessionWindows.first(where: { $0.title.hasSuffix(suffix) || $0.title == hostLabel })?.element
        }

        guard let targetWindow = matched else { return }
        AXUIElementSetAttributeValue(targetWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(targetWindow, kAXRaiseAction as CFString)
        // Brief pause so Rex.app makes the raised window key/main before session.select runs.
        Thread.sleep(forTimeInterval: 0.06)
    }

    private static func isRemoteControlDisabledError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("remote control") || lower.contains("not accepting actions")
    }

    // MARK: - Local & Remote Refresh

    private func checkStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isStopped
    }

    private func refreshLocal() {
        workQueue.async { [weak self] in
            guard let self, !self.checkStopped() else { return }
            let (resolvedLabel, entries) = self.collectLocalAgents()

            self.cacheLock.lock()
            self.localHost = HudHostItem(id: "local", label: resolvedLabel, isLocal: true, status: "online")
            self.localAgents = entries
            self.cacheLock.unlock()

            self.emitMergedSnapshot()
        }
    }

    private func refreshRemoteHosts() {
        remoteQueue.async { [weak self] in
            guard let self, !self.checkStopped() else { return }
            let discovered = self.discoverRemoteHostLabels()

            self.cacheLock.lock()
            self.remoteHostOrder = discovered
            let validSet = Set(discovered)
            self.remoteHostStates = self.remoteHostStates.filter { validSet.contains($0.key) }
            self.remoteAgentsByHost = self.remoteAgentsByHost.filter { validSet.contains($0.key) }
            for label in discovered where self.remoteHostStates[label] == nil {
                self.remoteHostStates[label] = RemoteHostState()
            }
            self.cacheLock.unlock()

            if discovered.isEmpty {
                self.emitMergedSnapshot()
                return
            }

            for label in discovered {
                self.pollRemoteHost(label: label)
            }
        }
    }

    private func pollRemoteHost(label: String) {
        remoteQueue.async { [weak self] in
            guard let self, !self.checkStopped() else { return }

            self.cacheLock.lock()
            if self.remotePollsInFlight.contains(label) {
                self.cacheLock.unlock()
                return
            }
            self.remotePollsInFlight.insert(label)
            let isWarm = self.remoteHostStates[label]?.status == "online"
            self.cacheLock.unlock()

            var retryDelay: TimeInterval?
            defer {
                self.cacheLock.lock()
                self.remotePollsInFlight.remove(label)
                // One pending retry per host, however many polls fail meanwhile.
                let shouldSchedule = retryDelay != nil && self.remoteRetriesPending.insert(label).inserted
                self.cacheLock.unlock()
                if shouldSchedule, let retryDelay, !self.checkStopped() {
                    self.remoteQueue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
                        guard let self else { return }
                        self.cacheLock.lock()
                        self.remoteRetriesPending.remove(label)
                        self.cacheLock.unlock()
                        self.pollRemoteHost(label: label)
                    }
                }
            }

            let timeout = isWarm ? Self.remoteWarmTimeout : Self.remoteColdTimeout
            let result = self.collectRemoteAgents(hostLabel: label, timeout: timeout)

            self.cacheLock.lock()
            if self.remoteHostOrder.contains(label) {
                var state = self.remoteHostStates[label] ?? RemoteHostState()
                switch result {
                case .success(let entries):
                    state = RemoteHostState(status: "online")
                    self.remoteAgentsByHost[label] = entries
                case .failure(let error):
                    state.consecutiveFailures += 1
                    state.lastError = error.message
                    let transient = state.status == "online"
                        && state.consecutiveFailures < Self.remoteFailuresBeforeOffline
                    if !transient {
                        // Keep the last agents through a single hiccup; clear them once offline.
                        state.status = "offline"
                        self.remoteAgentsByHost[label] = []
                    }
                    // Retry sooner than the 12s sweep so a host that is still connecting recovers fast.
                    retryDelay = min(3.0 * pow(2.0, Double(state.consecutiveFailures - 1)), 12.0)
                }
                self.remoteHostStates[label] = state
            }
            self.cacheLock.unlock()

            if !self.checkStopped() {
                self.emitMergedSnapshot()
            }
        }
    }

    private func discoverRemoteHostLabels() -> [String] {
        guard let response = cli.runJSON(["hosts", "--json"], as: RexHostsResponse.self),
              let records = response.hosts
        else {
            return []
        }

        var seen = Set<String>()
        var labels: [String] = []
        for entry in records {
            let rawLabel = entry.host?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawId = entry.host?.id?.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = (rawLabel?.isEmpty == false ? rawLabel : nil) ?? (rawId?.isEmpty == false ? rawId : nil)
            if let chosen, !chosen.isEmpty, seen.insert(chosen).inserted {
                labels.append(chosen)
            }
        }
        return labels
    }

    private func emitMergedSnapshot() {
        cacheLock.lock()
        snapshotGeneration &+= 1
        let generation = snapshotGeneration
        var hosts: [HudHostItem] = [localHost]
        var allEntries: [SortableEntry] = localAgents

        for label in remoteHostOrder {
            let state = remoteHostStates[label] ?? RemoteHostState()
            hosts.append(HudHostItem(
                id: label,
                label: label,
                isLocal: false,
                status: state.status,
                error: state.status == "offline" ? state.lastError : nil
            ))
            if let remoteEntries = remoteAgentsByHost[label] {
                allEntries.append(contentsOf: remoteEntries)
            }
        }
        cacheLock.unlock()

        allEntries.sort { a, b in
            if a.prio != b.prio { return a.prio < b.prio }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            if a.isLocal != b.isLocal { return a.isLocal }
            if a.sIdx != b.sIdx { return a.sIdx < b.sIdx }
            if a.wIdx != b.wIdx { return a.wIdx < b.wIdx }
            return a.bIdx < b.bIdx
        }

        let snapshot = HudSnapshot(generation: generation, hosts: hosts, agents: allEntries.map(\.item))
        onUpdate(snapshot)
    }

    private func scheduleDebouncedLocalRefresh(delay: TimeInterval = 0.15) {
        workQueue.async { [weak self] in
            guard let self, !self.checkStopped() else { return }
            self.debounceWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.checkStopped() else { return }
                let (resolvedLabel, entries) = self.collectLocalAgents()
                self.cacheLock.lock()
                self.localHost = HudHostItem(id: "local", label: resolvedLabel, isLocal: true, status: "online")
                self.localAgents = entries
                self.cacheLock.unlock()
                self.emitMergedSnapshot()
            }
            self.debounceWorkItem = item
            self.workQueue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func startFallbackTimer() {
        workQueue.async { [weak self] in
            guard let self, !self.checkStopped() else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.workQueue)
            timer.schedule(deadline: .now() + 15.0, repeating: 15.0, leeway: .seconds(1))
            timer.setEventHandler { [weak self] in
                self?.refreshLocal()
            }
            self.fallbackTimer = timer
            timer.resume()
        }
    }

    private func startRemoteTimer() {
        workQueue.async { [weak self] in
            guard let self, !self.checkStopped() else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.workQueue)
            timer.schedule(deadline: .now() + 12.0, repeating: 12.0, leeway: .seconds(1))
            timer.setEventHandler { [weak self] in
                self?.refreshRemoteHosts()
            }
            self.remoteTimer = timer
            timer.resume()
        }
    }

    private func startEventStream() {
        streamQueue.async { [weak self] in
            self?.runEventStreamLoop()
        }
    }

    private static func shouldTriggerRefresh(forEventLine lineData: Data) -> Bool {
        guard !lineData.isEmpty else { return false }
        guard let obj = try? JSONSerialization.jsonObject(with: lineData, options: []) as? [String: Any] else {
            return false
        }
        let rawType = (obj["type"] as? String) ?? (obj["event"] as? String) ?? ""
        let eventType = rawType.lowercased()
        if eventType.isEmpty || eventType.hasPrefix("client_") {
            return false
        }
        if eventType == "session_event" {
            let innerEvent = (obj["payload"] as? [String: Any])?["event"] as? [String: Any]
            let innerType = (innerEvent?["type"] as? String ?? "").lowercased()
            if innerType.isEmpty || innerType.hasPrefix("client_") {
                return false
            }
            if innerType == "block_event" {
                let eventName = ((innerEvent?["payload"] as? [String: Any])?["name"] as? String ?? "").lowercased()
                if ignoredBlockEventNames.contains(eventName) {
                    return false
                }
            }
        }
        return true
    }

    private func runEventStreamLoop() {
        while !checkStopped() {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli.binaryPath)
            process.arguments = ["events", "--all", "--json"]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice

            stateLock.lock()
            if isStopped {
                stateLock.unlock()
                return
            }
            eventsProcess = process
            stateLock.unlock()

            do {
                try process.run()
            } catch {
                stateLock.lock()
                eventsProcess = nil
                stateLock.unlock()
                if checkStopped() { return }
                Thread.sleep(forTimeInterval: 2.0)
                continue
            }

            let handle = pipe.fileHandleForReading
            var buffer = Data()
            while !checkStopped() {
                let chunk = handle.availableData
                if chunk.isEmpty {
                    break
                }
                buffer.append(chunk)

                var shouldRefresh = false
                while let nlIndex = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<nlIndex)
                    buffer.removeSubrange(buffer.startIndex...nlIndex)
                    if Self.shouldTriggerRefresh(forEventLine: lineData) {
                        shouldRefresh = true
                    }
                }

                if shouldRefresh {
                    scheduleDebouncedLocalRefresh(delay: 0.15)
                }
            }

            if process.isRunning {
                process.terminate()
            }
            process.waitUntilExit()

            stateLock.lock()
            if eventsProcess === process {
                eventsProcess = nil
            }
            stateLock.unlock()

            if checkStopped() { return }
            Thread.sleep(forTimeInterval: 2.0)
        }
    }

    private func resolveMacAppClientId(remoteHost: String?, timeout: String = "4s") -> String? {
        guard let list = cli.runJSON(["client", "ls", "--json"], as: RexClientList.self, remoteHost: remoteHost, timeout: timeout),
              let clients = list.clients
        else {
            return nil
        }

        let macApps = clients.filter { client in
            client.info?.kind == "app" && client.info?.platform == "macos"
        }

        let candidates: [RexClient]
        if remoteHost != nil {
            candidates = macApps.filter { client in
                if let localName = localComputerName, !localName.isEmpty, client.info?.label == localName {
                    return true
                }
                if let transport = client.principal?.transport, !transport.isEmpty, transport != "unix" {
                    return true
                }
                return false
            }
        } else {
            candidates = macApps
        }

        // Prefer this Mac's own Rex.app client when multiple Macs are attached to a remote host.
        if let localName = localComputerName, !localName.isEmpty,
           let matchedThisMac = candidates.first(where: {
               $0.connection_state == "connected" && $0.info?.name == "Rex" && $0.info?.label == localName
           })
        {
            return matchedThisMac.client_id
        }

        if let connectedRex = candidates.first(where: { $0.connection_state == "connected" && $0.info?.name == "Rex" }) {
            return connectedRex.client_id
        }
        if let connected = candidates.first(where: { $0.connection_state == "connected" }) {
            return connected.client_id
        }
        return candidates.first?.client_id
    }

    private func collectLocalAgents() -> (String, [SortableEntry]) {
        guard let sessionList = cli.runJSON(["ls", "--json"], as: RexSessionList.self),
              let sessions = sessionList.sessions,
              !sessions.isEmpty
        else {
            return (fallbackHostLabel, [])
        }

        let hostLabel: String = {
            if let firstLabel = sessions.first?.label, !firstLabel.isEmpty {
                return firstLabel
            }
            return fallbackHostLabel
        }()

        let entries = collectAgents(
            from: sessions,
            hostId: "local",
            hostLabel: hostLabel,
            isLocal: true,
            remoteHost: nil
        )
        return (hostLabel, entries)
    }

    private func collectRemoteAgents(hostLabel: String, timeout: String) -> Result<[SortableEntry], RexCLIError> {
        let sessionList: RexSessionList
        switch cli.runJSONReportingError(["ls", "--json"], as: RexSessionList.self, remoteHost: hostLabel, timeout: timeout) {
        case .success(let list): sessionList = list
        case .failure(let error): return .failure(error)
        }
        guard let sessions = sessionList.sessions, !sessions.isEmpty else {
            return .success([])
        }

        return .success(collectAgents(
            from: sessions,
            hostId: hostLabel,
            hostLabel: hostLabel,
            isLocal: false,
            remoteHost: hostLabel
        ))
    }

    private func collectAgents(
        from sessions: [RexSessionSummary],
        hostId: String,
        hostLabel: String,
        isLocal: Bool,
        remoteHost: String?
    ) -> [SortableEntry] {
        var collected: [SortableEntry] = []

        for (sIdx, sess) in sessions.enumerated() {
            guard let view = cli.apiCall(
                "session.view",
                params: ["session_id": sess.session_id],
                as: RexSessionView.self,
                remoteHost: remoteHost
            ),
                let windows = view.windows
            else {
                continue
            }

            let sessionLabel = (view.label?.isEmpty == false ? view.label! : nil)
                ?? (sess.label?.isEmpty == false ? sess.label! : nil)
                ?? sess.session_id
            let activeWindowId = view.active_window_id

            for (wIdx, win) in windows.enumerated() {
                let rawWindowLabel = win.label ?? ""
                let windowContext: String = {
                    if !rawWindowLabel.isEmpty && !isDefaultWindowLabel(rawWindowLabel) {
                        return rawWindowLabel
                    }
                    return sessionLabel == hostLabel ? "" : sessionLabel
                }()

                let isActiveWindow = (activeWindowId == nil) || (win.window_id == activeWindowId)
                let focusedBlockId = win.focused_block_id

                guard let layers = win.layers else { continue }
                for layer in layers {
                    guard let blocks = layer.blocks else { continue }
                    for (bIdx, blk) in blocks.enumerated() {
                        guard blk.creator_name == Self.terminalCreator else { continue }

                        let procInfo = cli.apiCall(
                            "block.method",
                            params: [
                                "session_id": sess.session_id,
                                "block_id": blk.block_id,
                                "method": "process",
                                "args": [String: Any](),
                            ],
                            as: RexProcessInfo.self,
                            remoteHost: remoteHost
                        )

                        let statusInfo = cli.apiCall(
                            "block.method",
                            params: [
                                "session_id": sess.session_id,
                                "block_id": blk.block_id,
                                "method": "program_status",
                                "args": [String: Any](),
                            ],
                            as: RexProgramStatusInfo.self,
                            remoteHost: remoteHost
                        )

                        let bestStatus = pickBestStatus(statusInfo)
                        var detected = detectAgentFromProcess(procInfo)

                        if detected.agent == nil, let statusApp = bestStatus.app {
                            if let token = normalizeProcToken(statusApp), let matched = Self.agentWhitelist[token] {
                                detected = (matched, procInfo?.foreground?.cwd, nil)
                            }
                        }

                        guard let agentName = detected.agent else { continue }

                        let project = basename(detected.cwd) ?? sessionLabel
                        let title: String = {
                            if let lbl = blk.label, !lbl.isEmpty, lbl != "shell" {
                                return lbl
                            }
                            guard ["codex", "pi", "agy"].contains(agentName) else { return agentName }
                            if agentName == "agy", isLocal, let pid = detected.pid,
                               let title = sanitizeInline(localAgyTitle(pid: pid)) {
                                return title
                            }
                            let terminal = cli.apiCall(
                                "block.method",
                                params: [
                                    "session_id": sess.session_id,
                                    "block_id": blk.block_id,
                                    "method": "title",
                                    "args": [String: Any](),
                                ],
                                as: RexTerminalTitle.self,
                                remoteHost: remoteHost
                            )
                            if let title = taskTitle(terminal?.title, agent: agentName, project: project) {
                                return title
                            }
                            if normalizeProcToken(bestStatus.app).flatMap({ Self.agentWhitelist[$0] }) == agentName {
                                return taskTitle(bestStatus.title, agent: agentName, project: project) ?? agentName
                            }
                            return agentName
                        }()

                        let state = bestStatus.state
                        let prio = Self.statePriority[state] ?? Self.statePriority["unknown"]!
                        let msg = sanitizeInline(bestStatus.msg) ?? ""
                        let isCurrent = isLocal && isActiveWindow && (focusedBlockId == blk.block_id)

                        let item = HudAgentItem(
                            id: "\(hostId)|\(sess.session_id)|\(blk.block_id)",
                            hostId: hostId,
                            hostLabel: hostLabel,
                            isLocal: isLocal,
                            sessionId: sess.session_id,
                            sessionLabel: sessionLabel,
                            windowId: win.window_id,
                            blockId: blk.block_id,
                            project: project,
                            context: windowContext,
                            agent: agentName,
                            title: title,
                            state: state,
                            kind: bestStatus.kind,
                            progress: bestStatus.progress,
                            msg: msg,
                            isCurrent: isCurrent
                        )

                        collected.append(SortableEntry(
                            item: item,
                            prio: prio,
                            updatedAt: bestStatus.updatedAt,
                            isLocal: isLocal,
                            sIdx: sIdx,
                            wIdx: wIdx,
                            bIdx: bIdx
                        ))
                    }
                }
            }
        }

        return collected
    }

    private func basename(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed == "/" { return "/" }
        return (trimmed as NSString).lastPathComponent
    }

    private func taskTitle(_ raw: String?, agent: String, project: String) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        text = text.replacingOccurrences(of: #"^[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\s+"#, with: "", options: .regularExpression)
        if agent == "codex" { return sanitizeInline(text) }

        // Pi emits “π - [session name - ]cwd”. Keep separators inside the name.
        let names = agent == "pi" ? ["π", "pi"] : ["antigravity cli", "antigravity", "agy"]
        prefixes: for name in names {
            for separator in [" - ", ": "] where text.lowercased().hasPrefix(name + separator) {
                text.removeFirst(name.count + separator.count)
                break prefixes
            }
        }
        let suffix = " - " + project
        if text.hasSuffix(suffix) { text.removeLast(suffix.count) }
        guard let title = sanitizeInline(text), !names.contains(title.lowercased()),
              title != project, !title.hasPrefix("/"), !title.hasPrefix("~/") else { return nil }
        return title
    }

    // Match the CLI's open presence lock, never the latest conversation in a shared cwd.
    private func localAgyTitle(
        pid: Int,
        root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli")
    ) -> String? {
        let database = root.appendingPathComponent("conversation_summaries.db").path
        guard pid > 0, FileManager.default.fileExists(atPath: database) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-p", String(pid), "-Fn"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let files = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard let directory = realpath(root.appendingPathComponent("presence").path, nil) else { return nil }
        defer { free(directory) }
        let prefix = "n" + String(cString: directory) + "/"
        let ids = Set(files.split(separator: "\n").compactMap { line -> UUID? in
            guard line.hasPrefix(prefix), line.hasSuffix(".lock") else { return nil }
            return UUID(uuidString: String(line.dropFirst(prefix.count).dropLast(5)))
        })
        guard ids.count == 1, let id = ids.first else { return nil }

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        let sql = "SELECT title FROM conversation_summaries WHERE conversation_id = ?"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        return id.uuidString.lowercased().withCString { key in
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 1, key, -1, nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW,
                  let title = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: title)
        }
    }

    private func normalizeProcToken(_ raw: String?) -> String? {
        guard var base = basename(raw), !base.isEmpty else { return nil }
        while base.hasPrefix("-") {
            base.removeFirst()
        }
        guard !base.isEmpty else { return nil }
        return base.lowercased()
    }

    private func matchProcess(_ entry: RexProcessEntry?) -> String? {
        guard let entry else { return nil }
        let candidates = [entry.argv0, entry.name, entry.script, entry.invoked_path, entry.path]
        for raw in candidates {
            if let token = normalizeProcToken(raw), let matched = Self.agentWhitelist[token] {
                return matched
            }
        }
        return nil
    }

    private func detectAgentFromProcess(_ info: RexProcessInfo?) -> (agent: String?, cwd: String?, pid: Int?) {
        guard let info else { return (nil, nil, nil) }
        if let fg = matchProcess(info.foreground) {
            return (fg, info.foreground?.cwd, info.foreground?.pid)
        }
        if let ancestors = info.ancestors {
            for anc in ancestors {
                if let matched = matchProcess(anc) {
                    return (matched, anc.cwd ?? info.foreground?.cwd, anc.pid)
                }
            }
        }
        return (nil, nil, nil)
    }

    private struct ResolvedStatus {
        let state: String
        let kind: String?
        let progress: Int?
        let app: String?
        let title: String?
        let msg: String?
        let updatedAt: String
    }

    private func pickBestStatus(_ statusInfo: RexProgramStatusInfo?) -> ResolvedStatus {
        guard let records = statusInfo?.records, !records.isEmpty else {
            return ResolvedStatus(state: "unknown", kind: nil, progress: nil, app: nil, title: nil, msg: nil, updatedAt: "")
        }

        var best: RexProgramStatusRecord = records[0]
        var bestPrio = Int.max
        var bestTime = ""

        for rec in records {
            let state = (rec.state?.isEmpty == false ? rec.state! : "idle").lowercased()
            let prio = Self.statePriority[state] ?? Self.statePriority["idle"]!
            let updated = rec.updated_at ?? ""
            if prio < bestPrio || (prio == bestPrio && updated > bestTime) {
                best = rec
                bestPrio = prio
                bestTime = updated
            }
        }

        let resolvedState = (best.state?.isEmpty == false ? best.state! : "idle").lowercased()
        let resolvedProgress: Int? = best.progress.map { Int($0.rounded()) }
        let resolvedApp = (best.effective_app?.isEmpty == false ? best.effective_app : best.app)

        return ResolvedStatus(
            state: resolvedState,
            kind: best.kind,
            progress: resolvedProgress,
            app: resolvedApp,
            title: best.title,
            msg: best.msg,
            updatedAt: best.updated_at ?? ""
        )
    }

    private func isDefaultWindowLabel(_ label: String) -> Bool {
        guard label.hasPrefix("Window ") else { return false }
        let suffix = label.dropFirst("Window ".count)
        guard suffix.count >= 6 else { return false }
        return suffix.allSatisfy { ch in
            ("0"..."9").contains(ch) || ("a"..."f").contains(ch) || ("A"..."F").contains(ch)
        }
    }

    private func sanitizeInline(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let collapsed = text
            .replacingOccurrences(of: "[\r\n]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count > 96 {
            return String(collapsed.prefix(93)) + "..."
        }
        return collapsed
    }
}

// MARK: - Floating NSPanel, Rounded Container & WebView

private final class HudPanel: NSPanel {
    private(set) var lastLeftMouseDownEvent: NSEvent?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            lastLeftMouseDownEvent = event
        }
        super.sendEvent(event)
    }
}

private final class HudContainerView: NSView {
    var maskCornerRadius: CGFloat = 18 {
        didSet {
            applyCornerMask()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyCornerMask()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        applyCornerMask()
    }

    private func applyCornerMask() {
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = maskCornerRadius
    }
}

private final class HudWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

// MARK: - Global Shortcut Persistence & Carbon HotKey Manager

private struct GlobalShortcut: Codable, Equatable, Sendable {
    let code: String
    let keyCode: UInt32
    let ctrl: Bool
    let alt: Bool
    let shift: Bool
    let meta: Bool
    let modifiers: [String]
    let key: String

    static let defaultShortcut = GlobalShortcut(
        code: "KeyA",
        keyCode: UInt32(kVK_ANSI_A),
        ctrl: false,
        alt: true,
        shift: true,
        meta: false,
        modifiers: ["⌥", "⇧"],
        key: "A"
    )

    var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if ctrl  { mask |= UInt32(controlKey) }
        if alt   { mask |= UInt32(optionKey) }
        if shift { mask |= UInt32(shiftKey) }
        if meta  { mask |= UInt32(cmdKey) }
        return mask
    }

    var displayText: String {
        (modifiers + [key]).joined()
    }

    private static let defaultsKey = "RexAgentsHUD.GlobalShortcut.v1"
    private static let clearedSentinel = "__NONE__"

    static func loadFromDefaults() -> GlobalShortcut? {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: defaultsKey), raw == clearedSentinel {
            return nil
        }
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(GlobalShortcut.self, from: data)
        else {
            return .defaultShortcut
        }
        return decoded
    }

    static func saveToDefaults(_ shortcut: GlobalShortcut?) {
        let defaults = UserDefaults.standard
        guard let shortcut else {
            defaults.set(clearedSentinel, forKey: defaultsKey)
            return
        }
        if let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    static func carbonKeyCode(forDOMCode code: String) -> UInt32? {
        let map: [String: Int] = [
            "KeyA": kVK_ANSI_A, "KeyB": kVK_ANSI_B, "KeyC": kVK_ANSI_C, "KeyD": kVK_ANSI_D,
            "KeyE": kVK_ANSI_E, "KeyF": kVK_ANSI_F, "KeyG": kVK_ANSI_G, "KeyH": kVK_ANSI_H,
            "KeyI": kVK_ANSI_I, "KeyJ": kVK_ANSI_J, "KeyK": kVK_ANSI_K, "KeyL": kVK_ANSI_L,
            "KeyM": kVK_ANSI_M, "KeyN": kVK_ANSI_N, "KeyO": kVK_ANSI_O, "KeyP": kVK_ANSI_P,
            "KeyQ": kVK_ANSI_Q, "KeyR": kVK_ANSI_R, "KeyS": kVK_ANSI_S, "KeyT": kVK_ANSI_T,
            "KeyU": kVK_ANSI_U, "KeyV": kVK_ANSI_V, "KeyW": kVK_ANSI_W, "KeyX": kVK_ANSI_X,
            "KeyY": kVK_ANSI_Y, "KeyZ": kVK_ANSI_Z,
            "Digit0": kVK_ANSI_0, "Digit1": kVK_ANSI_1, "Digit2": kVK_ANSI_2, "Digit3": kVK_ANSI_3,
            "Digit4": kVK_ANSI_4, "Digit5": kVK_ANSI_5, "Digit6": kVK_ANSI_6, "Digit7": kVK_ANSI_7,
            "Digit8": kVK_ANSI_8, "Digit9": kVK_ANSI_9,
            "Space": kVK_Space, "Tab": kVK_Tab,
            "Minus": kVK_ANSI_Minus, "Equal": kVK_ANSI_Equal,
            "BracketLeft": kVK_ANSI_LeftBracket, "BracketRight": kVK_ANSI_RightBracket,
            "Backslash": kVK_ANSI_Backslash, "Semicolon": kVK_ANSI_Semicolon,
            "Quote": kVK_ANSI_Quote, "Comma": kVK_ANSI_Comma, "Period": kVK_ANSI_Period,
            "Slash": kVK_ANSI_Slash, "Backquote": kVK_ANSI_Grave,
            "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4,
            "F5": kVK_F5, "F6": kVK_F6, "F7": kVK_F7, "F8": kVK_F8,
            "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12,
        ]
        return map[code].map { UInt32($0) }
    }
}

private struct HudShortcutPayload: Encodable, Sendable {
    let shortcut: GlobalShortcut?
    let conflict: String?
}

@MainActor
private final class GlobalHotKeyManager {
    private static let hotKeySignature: OSType = 0x52455848 // 'REXH'
    private static let hotKeyIDValue: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var activeShortcut: GlobalShortcut?
    private var isSuspended = false
    private let onTrigger: @MainActor () -> Void

    init(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
        installHandler()
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == GlobalHotKeyManager.hotKeySignature,
                  hotKeyID.id == GlobalHotKeyManager.hotKeyIDValue
            else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in
                manager.handlePressed()
            }
            return noErr
        }
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }

    private func handlePressed() {
        guard !isSuspended else { return }
        onTrigger()
    }

    @discardableResult
    func register(_ shortcut: GlobalShortcut?) -> Bool {
        unregisterCurrentHotKey()
        activeShortcut = shortcut
        guard let shortcut else { return true }
        guard !isSuspended else { return true }
        return registerWithCarbon(shortcut)
    }

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        unregisterCurrentHotKey()
    }

    @discardableResult
    func resume() -> Bool {
        guard isSuspended else { return true }
        isSuspended = false
        guard let shortcut = activeShortcut else { return true }
        return registerWithCarbon(shortcut)
    }

    func teardown() {
        unregisterCurrentHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func registerWithCarbon(_ shortcut: GlobalShortcut) -> Bool {
        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyIDValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRef = ref
            return true
        }
        hotKeyRef = nil
        return false
    }

    private func unregisterCurrentHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }
}

// MARK: - Application Delegate

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private let screenInset: CGFloat = 12
    private let menuBarGap: CGFloat = 6
    private let defaultWidth: CGFloat = 312
    private let defaultHeight: CGFloat = 260
    private let minExpandedHeight: CGFloat = 180
    private let expandedCornerRadius: CGFloat = 18
    private let collapsedCornerRadius: CGFloat = 16

    private var panel: HudPanel!
    private var containerView: HudContainerView!
    private var webView: HudWebView!
    private var statusItem: NSStatusItem!
    private let idleStatusIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let face = NSBezierPath()
            face.move(to: NSPoint(x: 1, y: 1))
            face.line(to: NSPoint(x: 9, y: 7.5))
            face.line(to: NSPoint(x: 17, y: 1))
            face.line(to: NSPoint(x: 15.5, y: 12.5))
            face.line(to: NSPoint(x: 9, y: 17))
            face.line(to: NSPoint(x: 2.5, y: 12.5))
            face.close()
            NSColor.black.setFill()
            face.fill()

            // Cut the prompt eyes out of the template so the menu bar shows through.
            let eyes = NSBezierPath()
            eyes.move(to: NSPoint(x: 4.5, y: 8))
            eyes.line(to: NSPoint(x: 7, y: 10))
            eyes.line(to: NSPoint(x: 4.5, y: 12))
            eyes.move(to: NSPoint(x: 10.5, y: 11.5))
            eyes.line(to: NSPoint(x: 14, y: 11.5))
            eyes.lineWidth = 1.5
            eyes.lineCapStyle = .round
            eyes.lineJoinStyle = .round
            NSGraphicsContext.current?.compositingOperation = .clear
            eyes.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Rex Agents HUD"
        return image
    }()

    private var engine: RexDataEngine!
    private var latestSnapshot: HudSnapshot?
    private var lastAppliedGeneration: UInt64 = 0
    private var isWebLoaded = false
    private var isPinned = false
    private var isCollapsed = false
    private var isInSettingsView = false
    private var dragStartOrigin: NSPoint?
    private var userCustomHeight: CGFloat?

    private var hotKeyManager: GlobalHotKeyManager!
    private var globalShortcut: GlobalShortcut?
    private var globalShortcutConflict: String?
    private var previousFrontmostApp: NSRunningApplication?

    private var resizeLocalMonitor: Any?
    private var resizeGlobalMonitor: Any?
    private var statusBarCounts: (urgent: Int, done: Int, working: Int) = (0, 0, 0)
    private var braillePhase: Int = 0
    private var brailleTimer: DispatchSourceTimer?

    private var outsideClickMonitor: Any?
    private var noticeHideWorkItem: DispatchWorkItem?
    private var sigusr1Source: DispatchSourceSignal?
    private var sigtermSource: DispatchSourceSignal?
    private var sigintSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        setupPanelAndWebView()
        setupGlobalHotKey()
        setupSignalHandlers()

        // Launch visible in Popover Mode anchored cleanly beneath the menu bar icon.
        showPanel(anchorIfPopover: true, refresh: false)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isPinned, self.panel.isVisible else { return }
            self.anchorPanelUnderStatusItem(width: self.panel.frame.width, height: self.panel.frame.height)
        }

        engine = RexDataEngine { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.handleSnapshot(snapshot)
            }
        }
        engine.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel(anchorIfPopover: !isPinned, refresh: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopBrailleAnimation()
        stopInteractiveHeightResize()
        removeOutsideClickMonitor()
        hotKeyManager?.teardown()
        noticeHideWorkItem?.cancel()
        noticeHideWorkItem = nil
        sigusr1Source?.cancel()
        sigusr1Source = nil
        sigtermSource?.cancel()
        sigtermSource = nil
        sigintSource?.cancel()
        sigintSource = nil
        engine?.stop()
    }

    // MARK: - UI Setup

    private func setupPanelAndWebView() {
        let initialRect = NSRect(x: 0, y: 0, width: defaultWidth, height: defaultHeight)

        let hudPanel = HudPanel(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        hudPanel.level = .floating
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = true
        hudPanel.hidesOnDeactivate = false
        hudPanel.isMovableByWindowBackground = false
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hudPanel.delegate = self

        let container = HudContainerView(frame: NSRect(origin: .zero, size: initialRect.size))
        container.autoresizingMask = [.width, .height]
        container.maskCornerRadius = expandedCornerRadius

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "rex")

        let wv = HudWebView(frame: container.bounds, configuration: config)
        wv.autoresizingMask = [.width, .height]
        wv.navigationDelegate = self
        wv.setValue(false, forKey: "drawsBackground")

        container.addSubview(wv)
        hudPanel.contentView = container

        self.panel = hudPanel
        self.containerView = container
        self.webView = wv

        anchorPanelUnderStatusItem(width: defaultWidth, height: defaultHeight)

        if let htmlURL = resolveHTMLURL() {
            wv.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        } else {
            let fallbackHTML = """
            <html><body style="background:rgba(16,22,24,0.85);color:#eaf2f1;font-family:-apple-system;padding:16px;border-radius:18px;">
            RexAgentsHUD: could not locate hud/index.html
            </body></html>
            """
            wv.loadHTMLString(fallbackHTML, baseURL: nil)
        }
    }

    private func resolveHTMLURL() -> URL? {
        let fm = FileManager.default
        if let envPath = ProcessInfo.processInfo.environment["REX_HUD_HTML"], !envPath.isEmpty {
            let url = URL(fileURLWithPath: envPath)
            if fm.fileExists(atPath: url.path) { return url }
        }

        if let bundled = Bundle.main.url(forResource: "index", withExtension: "html"),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }

        let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let besideBinary = execURL.deletingLastPathComponent().appendingPathComponent("index.html")
        if fm.fileExists(atPath: besideBinary.path) {
            return besideBinary
        }

        let cwdFallback = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("hud/index.html")
        if fm.fileExists(atPath: cwdFallback.path) {
            return cwdFallback
        }

        return nil
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = idleStatusIcon
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
    }

    private func setupGlobalHotKey() {
        hotKeyManager = GlobalHotKeyManager { [weak self] in
            self?.handleGlobalHotKeyTriggered()
        }
        applyGlobalShortcut(GlobalShortcut.loadFromDefaults(), persist: false)
    }

    private func applyGlobalShortcut(_ next: GlobalShortcut?, persist: Bool) {
        globalShortcut = next
        if persist {
            GlobalShortcut.saveToDefaults(next)
        }
        let ok = hotKeyManager.register(next)
        if !ok, let next {
            globalShortcutConflict = "\(next.displayText) is used by another app — try another combination."
        } else {
            globalShortcutConflict = nil
        }
        pushShortcutStateToWebView()
    }

    private func handleGlobalHotKeyTriggered() {
        if isPinned {
            if !panel.isVisible {
                showPanel(anchorIfPopover: false, refresh: true, makeKey: true)
            } else if isCollapsed {
                isCollapsed = false
                updateCornerRadiusAndShadow()
                webView.evaluateJavaScript("window.__rexHudSetCollapsed && window.__rexHudSetCollapsed(false)")
                activateAndFocusPanel()
            } else {
                hidePanel(restorePreviousApp: true)
            }
            return
        }

        if panel.isVisible {
            hidePanel(restorePreviousApp: true)
        } else {
            showPanel(anchorIfPopover: true, refresh: true, makeKey: true)
        }
    }

    private func activateAndFocusPanel() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontmostApp = front
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)
    }

    private func setupSignalHandlers() {
        signal(SIGUSR1, SIG_IGN)
        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr1.setEventHandler { [weak self] in
            self?.toggleHUDVisibility()
        }
        usr1.resume()
        self.sigusr1Source = usr1

        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler {
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
        term.resume()
        self.sigtermSource = term

        signal(SIGINT, SIG_IGN)
        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler {
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
        intr.resume()
        self.sigintSource = intr
    }

    // MARK: - Status Item Click & Context Menu

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isContextClick = event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) == true)

        if isContextClick {
            showContextMenu(from: sender)
            return
        }

        toggleHUDVisibility()
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let shortcutSuffix = globalShortcut.map { " (\($0.displayText))" } ?? ""
        let visItem = NSMenuItem(
            title: (panel.isVisible ? "Hide HUD" : "Show HUD") + shortcutSuffix,
            action: #selector(toggleHUDVisibility),
            keyEquivalent: ""
        )
        visItem.target = self
        menu.addItem(visItem)

        let pinItem = NSMenuItem(
            title: isPinned ? "Unpin to Menu Bar" : "Pin Floating Mode",
            action: #selector(togglePinnedModeAction),
            keyEquivalent: ""
        )
        pinItem.target = self
        menu.addItem(pinItem)

        if isPinned {
            let collapseItem = NSMenuItem(
                title: isCollapsed ? "Expand HUD" : "Collapse to Pill",
                action: #selector(toggleCollapsePill),
                keyEquivalent: ""
            )
            collapseItem.target = self
            menu.addItem(collapseItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshNowAction), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Rex Agents HUD", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    // MARK: - Panel Visibility, Mode & Outside-Click Dismiss

    private func showPanel(anchorIfPopover: Bool, refresh: Bool, makeKey: Bool = false) {
        noticeHideWorkItem?.cancel()
        noticeHideWorkItem = nil

        if anchorIfPopover && !isPinned {
            anchorPanelUnderStatusItem(width: panel.frame.width, height: panel.frame.height)
        }

        updateCornerRadiusAndShadow()
        if makeKey {
            activateAndFocusPanel()
        } else {
            panel.orderFrontRegardless()
        }

        if !isPinned {
            installOutsideClickMonitor()
        } else {
            removeOutsideClickMonitor()
        }

        if refresh {
            engine?.refreshNow(includeRemote: true)
        }
    }

    private func hidePanel(restorePreviousApp: Bool = false) {
        dragStartOrigin = nil
        noticeHideWorkItem?.cancel()
        noticeHideWorkItem = nil
        removeOutsideClickMonitor()
        _ = hotKeyManager?.resume()

        if !isPinned && isInSettingsView {
            isInSettingsView = false
            if isWebLoaded {
                webView.evaluateJavaScript("window.__rexHudResetView && window.__rexHudResetView()")
            }
        }

        panel.orderOut(nil)

        if restorePreviousApp, let prev = previousFrontmostApp, !prev.isTerminated {
            previousFrontmostApp = nil
            prev.activate()
        } else {
            previousFrontmostApp = nil
        }
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseDown()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func handleGlobalMouseDown() {
        guard !isPinned, panel.isVisible else { return }
        let mouseLocation = NSEvent.mouseLocation
        if panel.frame.contains(mouseLocation) {
            return
        }
        if let btnFrame = statusItemScreenFrame(), btnFrame.insetBy(dx: -4, dy: -4).contains(mouseLocation) {
            return
        }
        hidePanel()
    }

    private func applyPinnedState(_ nextPinned: Bool, notifyWebView: Bool) {
        dragStartOrigin = nil
        isPinned = nextPinned
        if isPinned {
            removeOutsideClickMonitor()
            if !panel.isVisible {
                showPanel(anchorIfPopover: false, refresh: false)
            }
        } else {
            isCollapsed = false
            updateCornerRadiusAndShadow()
            anchorPanelUnderStatusItem(width: defaultWidth, height: max(panel.frame.height, 140))
            if panel.isVisible {
                installOutsideClickMonitor()
            }
        }

        if notifyWebView && isWebLoaded {
            webView.evaluateJavaScript("window.__rexHudSetPinned && window.__rexHudSetPinned(\(isPinned ? "true" : "false"))")
        }
    }

    private func updateCornerRadiusAndShadow() {
        let targetRadius = isCollapsed ? collapsedCornerRadius : expandedCornerRadius
        if containerView.maskCornerRadius != targetRadius {
            containerView.maskCornerRadius = targetRadius
        }
        panel.invalidateShadow()
    }

    // MARK: - Actions

    @objc private func toggleHUDVisibility() {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel(anchorIfPopover: !isPinned, refresh: true)
        }
    }

    @objc private func togglePinnedModeAction() {
        applyPinnedState(!isPinned, notifyWebView: true)
    }

    @objc private func toggleCollapsePill() {
        guard isPinned else { return }
        isCollapsed.toggle()
        updateCornerRadiusAndShadow()
        if !panel.isVisible {
            showPanel(anchorIfPopover: false, refresh: false)
        }
        webView.evaluateJavaScript("window.__rexHudSetCollapsed && window.__rexHudSetCollapsed(\(isCollapsed ? "true" : "false"))")
    }

    @objc private func openSettingsAction() {
        if isCollapsed {
            isCollapsed = false
            updateCornerRadiusAndShadow()
            webView.evaluateJavaScript("window.__rexHudSetCollapsed && window.__rexHudSetCollapsed(false)")
        }
        isInSettingsView = true
        showPanel(anchorIfPopover: !isPinned, refresh: false, makeKey: true)
        if isWebLoaded {
            webView.evaluateJavaScript("window.__rexHudOpenSettings && window.__rexHudOpenSettings()")
        }
    }

    @objc private func refreshNowAction() {
        engine.refreshNow(includeRemote: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard !isPinned, let start = dragStartOrigin else { return }
        let moved = hypot(panel.frame.origin.x - start.x, panel.frame.origin.y - start.y)
        if moved > 6 {
            dragStartOrigin = nil
            applyPinnedState(true, notifyWebView: true)
        }
    }

    // MARK: - Snapshot & Status Bar Updates

    private func handleSnapshot(_ snapshot: HudSnapshot) {
        guard snapshot.generation >= lastAppliedGeneration else { return }
        lastAppliedGeneration = snapshot.generation
        latestSnapshot = snapshot
        updateStatusBarTitle(snapshot.agents)
        if isWebLoaded {
            pushSnapshotToWebView(snapshot)
        }
    }

    private func updateStatusBarTitle(_ agents: [HudAgentItem]) {
        guard let button = statusItem.button else { return }
        let urgent = agents.filter { $0.state == "blocked" || $0.state == "error" }.count
        let done = agents.filter { $0.state == "done" }.count
        let working = agents.filter { $0.state == "working" }.count

        statusBarCounts = (urgent, done, working)

        var summaryParts: [String] = []
        if urgent > 0 { summaryParts.append("\(urgent) blocked") }
        if done > 0 { summaryParts.append("\(done) done") }
        if working > 0 { summaryParts.append("\(working) working") }
        button.toolTip = summaryParts.isEmpty
            ? "Rex Agents — Idle"
            : "Rex Agents — " + summaryParts.joined(separator: ", ")

        if urgent == 0 && done == 0 && working == 0 {
            stopBrailleAnimation()
            button.image = idleStatusIcon
            return
        }

        if working > 0 {
            startBrailleAnimationIfNeeded()
        } else {
            stopBrailleAnimation()
        }

        redrawStatusBarCapsule()
    }

    private func redrawStatusBarCapsule() {
        guard let button = statusItem?.button else { return }
        let (urgent, done, working) = statusBarCounts
        guard urgent > 0 || done > 0 || working > 0 else { return }
        let capsule = makeStatusBarCapsuleImage(
            urgent: urgent,
            done: done,
            working: working,
            braillePhase: braillePhase
        )
        button.title = ""
        button.image = capsule
        button.imagePosition = .imageOnly
    }

    private func startBrailleAnimationIfNeeded() {
        guard brailleTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(180), repeating: .milliseconds(180))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.braillePhase = (self.braillePhase + 1) % 6
            self.redrawStatusBarCapsule()
        }
        timer.resume()
        brailleTimer = timer
    }

    private func stopBrailleAnimation() {
        brailleTimer?.cancel()
        brailleTimer = nil
        braillePhase = 0
    }

    private func makeStatusBarCapsuleImage(urgent: Int, done: Int, working: Int, braillePhase: Int) -> NSImage {
        let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let measureAttrs: [NSAttributedString.Key: Any] = [.font: countFont]

        let urgentStr = "\(urgent)"
        let doneStr = "\(done)"
        let workingStr = "\(working)"

        let urgentTextW = urgent > 0 ? ceil((urgentStr as NSString).size(withAttributes: measureAttrs).width) : 0
        let doneTextW = done > 0 ? ceil((doneStr as NSString).size(withAttributes: measureAttrs).width) : 0
        let workingTextW = working > 0 ? ceil((workingStr as NSString).size(withAttributes: measureAttrs).width) : 0

        let urgentPillW: CGFloat = urgent > 0 ? (5 + 8.5 + 2.5 + urgentTextW + 5.5) : 0
        let doneSegW: CGFloat = done > 0 ? (8.5 + 2.5 + doneTextW) : 0
        let workingSegW: CGFloat = working > 0 ? (6.5 + 3 + workingTextW) : 0

        let segGap: CGFloat = 6.5
        let segWidths = [urgentPillW, doneSegW, workingSegW].filter { $0 > 0 }
        let contentW = segWidths.reduce(0, +) + CGFloat(max(0, segWidths.count - 1)) * segGap

        let leftPad: CGFloat = urgent > 0 ? 2.5 : 7.0
        let rightPad: CGFloat = (urgent > 0 && done == 0 && working == 0) ? 2.5 : 7.5
        let capsuleW = ceil(leftPad + contentW + rightPad)
        let totalW = capsuleW + 2
        let totalH: CGFloat = 22

        let image = NSImage(size: NSSize(width: totalW, height: totalH), flipped: true) { _ in
            let appearance = NSAppearance.currentDrawing()
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .darkAqua
                || appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .vibrantDark

            let capsuleFill = isDark
                ? NSColor(srgbRed: 0.06, green: 0.09, blue: 0.10, alpha: 0.56)
                : NSColor(srgbRed: 0.06, green: 0.14, blue: 0.12, alpha: 0.09)
            let capsuleStroke = isDark
                ? NSColor(srgbRed: 0.92, green: 0.95, blue: 0.95, alpha: 0.24)
                : NSColor(srgbRed: 0.06, green: 0.14, blue: 0.12, alpha: 0.18)

            let amberColor = isDark
                ? NSColor(srgbRed: 0.945, green: 0.757, blue: 0.467, alpha: 1.0) // #f1c177
                : NSColor(srgbRed: 0.769, green: 0.467, blue: 0.071, alpha: 1.0) // #c47712
            let onAmberColor = isDark
                ? NSColor(srgbRed: 0.055, green: 0.075, blue: 0.118, alpha: 1.0) // #0e131e
                : NSColor.white
            let greenColor = isDark
                ? NSColor(srgbRed: 0.702, green: 0.808, blue: 0.620, alpha: 1.0) // #b3ce9e
                : NSColor(srgbRed: 0.231, green: 0.431, blue: 0.188, alpha: 1.0) // #3b6e30
            let blueColor = isDark
                ? NSColor(srgbRed: 0.651, green: 0.753, blue: 1.0, alpha: 1.0)   // #a6c0ff
                : NSColor(srgbRed: 0.200, green: 0.345, blue: 0.659, alpha: 1.0) // #3358a8

            // Outer translucent capsule
            let capsuleRect = NSRect(x: 1, y: 1.5, width: capsuleW, height: 19)
            let capsulePath = NSBezierPath(roundedRect: capsuleRect, xRadius: 9.5, yRadius: 9.5)
            capsuleFill.setFill()
            capsulePath.fill()
            capsuleStroke.setStroke()
            capsulePath.lineWidth = 0.75
            capsulePath.stroke()

            var cursorX: CGFloat = 1 + leftPad
            let centerY: CGFloat = totalH / 2

            func drawCount(_ text: String, color: NSColor, at x: CGFloat) {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: countFont,
                    .foregroundColor: color,
                ]
                let size = (text as NSString).size(withAttributes: attrs)
                (text as NSString).draw(at: NSPoint(x: x, y: centerY - size.height / 2 - 0.5), withAttributes: attrs)
            }

            // 1. Blocked / Error solid amber pill
            if urgent > 0 {
                let pillRect = NSRect(x: cursorX, y: 3.5, width: urgentPillW, height: 15)
                let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 7.5, yRadius: 7.5)
                amberColor.setFill()
                pillPath.fill()

                // Warning triangle
                let triX = cursorX + 5.0
                let triY = centerY - 4.0
                let tri = NSBezierPath()
                tri.move(to: NSPoint(x: triX + 4.25, y: triY))
                tri.line(to: NSPoint(x: triX + 8.5, y: triY + 7.6))
                tri.line(to: NSPoint(x: triX, y: triY + 7.6))
                tri.close()
                tri.lineJoinStyle = .round
                onAmberColor.setFill()
                tri.fill()

                // Exclamation cutout
                amberColor.setStroke()
                let exStem = NSBezierPath()
                exStem.move(to: NSPoint(x: triX + 4.25, y: triY + 2.5))
                exStem.line(to: NSPoint(x: triX + 4.25, y: triY + 4.7))
                exStem.lineWidth = 1.15
                exStem.lineCapStyle = .round
                exStem.stroke()

                let exDot = NSBezierPath(ovalIn: NSRect(x: triX + 3.65, y: triY + 5.6, width: 1.2, height: 1.2))
                amberColor.setFill()
                exDot.fill()

                drawCount(urgentStr, color: onAmberColor, at: triX + 8.5 + 2.5)
                cursorX += urgentPillW + segGap
            }

            // 2. Done green checkmark + count
            if done > 0 {
                let chkX = cursorX
                let chkY = centerY - 3.5
                let chk = NSBezierPath()
                chk.move(to: NSPoint(x: chkX + 0.8, y: chkY + 3.8))
                chk.line(to: NSPoint(x: chkX + 3.2, y: chkY + 6.3))
                chk.line(to: NSPoint(x: chkX + 7.8, y: chkY + 1.1))
                chk.lineWidth = 1.65
                chk.lineCapStyle = .round
                chk.lineJoinStyle = .round
                greenColor.setStroke()
                chk.stroke()

                drawCount(doneStr, color: greenColor, at: chkX + 8.5 + 2.5)
                cursorX += doneSegW + segGap
            }

            // 3. Working blue animated 6-dot braille chase + count
            if working > 0 {
                let brX = cursorX + 0.5
                let brTop = centerY - 4.2
                let dotR: CGFloat = 1.05
                let dotPositions: [(CGFloat, CGFloat)] = [
                    (0.0, 0.0),
                    (3.4, 0.0),
                    (3.4, 3.2),
                    (3.4, 6.4),
                    (0.0, 6.4),
                    (0.0, 3.2),
                ]
                let trailAlphas: [CGFloat] = [1.0, 0.72, 0.45, 0.25, 0.25, 0.35]
                for (idx, pos) in dotPositions.enumerated() {
                    let dist = (braillePhase - idx + 6) % 6
                    let alpha = trailAlphas[dist]
                    blueColor.withAlphaComponent(alpha).setFill()
                    let dotRect = NSRect(x: brX + pos.0, y: brTop + pos.1, width: dotR * 2, height: dotR * 2)
                    NSBezierPath(ovalIn: dotRect).fill()
                }

                drawCount(workingStr, color: blueColor, at: cursorX + 6.5 + 3.0)
            }

            return true
        }
        image.isTemplate = false
        return image
    }

    private func pushSnapshotToWebView(_ snapshot: HudSnapshot) {
        let payload = HudPayload(
            hosts: snapshot.hosts,
            agents: snapshot.agents,
            pinned: isPinned,
            collapsed: isCollapsed
        )
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8)
        else {
            return
        }
        webView.evaluateJavaScript("window.__rexHudUpdate && window.__rexHudUpdate(\(json))")
    }

    private func showNoticeInWebView(_ message: String, isWarning: Bool = false) {
        guard isWebLoaded,
              let data = try? JSONEncoder().encode(message),
              let jsonString = String(data: data, encoding: .utf8)
        else {
            return
        }
        let kind = isWarning ? "\"warning\"" : "\"info\""
        webView.evaluateJavaScript("window.__rexHudShowNotice && window.__rexHudShowNotice(\(jsonString), \(kind))")
    }

    private func pushShortcutStateToWebView() {
        guard isWebLoaded else { return }
        let payload = HudShortcutPayload(shortcut: globalShortcut, conflict: globalShortcutConflict)
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8)
        else {
            return
        }
        webView.evaluateJavaScript("window.__rexHudSetShortcut && window.__rexHudSetShortcut(\(json))")
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isWebLoaded = true
        if let snapshot = latestSnapshot {
            pushSnapshotToWebView(snapshot)
        }
        pushShortcutStateToWebView()
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "rex",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else {
            return
        }

        switch type {
        case "setPinned":
            let nextPinned = (body["pinned"] as? Bool) ?? false
            applyPinnedState(nextPinned, notifyWebView: false)

        case "startDrag":
            if let event = panel.lastLeftMouseDownEvent {
                if !isPinned {
                    dragStartOrigin = panel.frame.origin
                } else {
                    dragStartOrigin = nil
                }
                panel.performDrag(with: event)
            }

        case "startResizeHeight":
            startInteractiveHeightResize()

        case "resetHeight":
            userCustomHeight = nil

        case "resize":
            let collapsed = (body["collapsed"] as? Bool) ?? isCollapsed
            isCollapsed = isPinned ? collapsed : false

            let requestedW = (body["width"] as? Double).map { CGFloat($0) }
            let requestedH = (body["height"] as? Double).map { CGFloat($0) }
            resizePanel(collapsed: isCollapsed, width: requestedW, height: requestedH)

        case "focus":
            guard let sessionId = body["sessionId"] as? String,
                  let windowId = body["windowId"] as? String,
                  let blockId = body["blockId"] as? String
            else {
                return
            }
            let hostId = (body["hostId"] as? String) ?? "local"
            let hostLabel = (body["hostLabel"] as? String) ?? ""
            let isLocal = (body["isLocal"] as? Bool) ?? (hostId == "local")
            let sessionLabel = (body["sessionLabel"] as? String) ?? ""

            engine.focusAgent(
                hostId: hostId,
                hostLabel: hostLabel,
                isLocal: isLocal,
                sessionId: sessionId,
                sessionLabel: sessionLabel,
                windowId: windowId,
                blockId: blockId
            ) { [weak self] result in
                Task { @MainActor [weak self] in
                    if result.activatedRex {
                        AppDelegate.activateRexApp()
                    }
                    guard let self else { return }
                    if let notice = result.notice {
                        self.showNoticeInWebView(notice, isWarning: result.isWarning)
                        if !self.isPinned && !result.isWarning {
                            self.noticeHideWorkItem?.cancel()
                            let hideItem = DispatchWorkItem { [weak self] in
                                guard let self, !self.isPinned else { return }
                                self.hidePanel()
                            }
                            self.noticeHideWorkItem = hideItem
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: hideItem)
                        }
                    } else if !self.isPinned {
                        self.hidePanel()
                    }
                }
            }

        case "setView":
            let view = (body["view"] as? String) ?? "main"
            isInSettingsView = (view == "settings")
            if isInSettingsView {
                activateAndFocusPanel()
            } else {
                _ = hotKeyManager?.resume()
            }

        case "setRecording":
            let recording = (body["recording"] as? Bool) ?? false
            if recording {
                activateAndFocusPanel()
                hotKeyManager?.suspend()
            } else {
                _ = hotKeyManager?.resume()
            }

        case "setShortcut":
            guard let code = body["code"] as? String,
                  let keyCode = GlobalShortcut.carbonKeyCode(forDOMCode: code),
                  let displayKey = body["key"] as? String,
                  let displayModifiers = body["modifiers"] as? [String]
            else {
                return
            }
            let ctrl = (body["ctrl"] as? Bool) ?? false
            let alt = (body["alt"] as? Bool) ?? false
            let shift = (body["shift"] as? Bool) ?? false
            let meta = (body["meta"] as? Bool) ?? false
            guard ctrl || alt || meta else { return }

            let next = GlobalShortcut(
                code: code,
                keyCode: keyCode,
                ctrl: ctrl,
                alt: alt,
                shift: shift,
                meta: meta,
                modifiers: displayModifiers,
                key: displayKey
            )
            _ = hotKeyManager?.resume()
            applyGlobalShortcut(next, persist: true)

        case "clearShortcut":
            _ = hotKeyManager?.resume()
            applyGlobalShortcut(nil, persist: true)

        case "resetShortcut":
            _ = hotKeyManager?.resume()
            applyGlobalShortcut(.defaultShortcut, persist: true)

        case "dismiss":
            if !isPinned {
                hidePanel(restorePreviousApp: true)
            }

        default:
            break
        }
    }

    // MARK: - Sizing & Positioning

    private func statusItemScreenFrame() -> NSRect? {
        guard let button = statusItem?.button,
              let buttonWindow = button.window
        else {
            return nil
        }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(rectInWindow)
        guard screenRect.width > 0 && screenRect.height > 0 else { return nil }
        return screenRect
    }

    private func anchorPanelUnderStatusItem(width: CGFloat, height: CGFloat) {
        dragStartOrigin = nil
        let targetScreen = statusItem?.button?.window?.screen
            ?? panel.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let maxAllowedHeight = max(140, visible.height - 24)
        let clampedW = min(max(width, 260), 380)
        let clampedH = min(max(height, 90), maxAllowedHeight)

        var newX: CGFloat
        var newY: CGFloat

        if let btnFrame = statusItemScreenFrame() {
            newX = btnFrame.midX - clampedW / 2
            let topEdge = min(btnFrame.minY, visible.maxY) - menuBarGap
            newY = topEdge - clampedH
        } else {
            newX = visible.maxX - clampedW - screenInset
            newY = visible.maxY - clampedH - menuBarGap
        }

        if newX < visible.minX + 8 {
            newX = visible.minX + 8
        }
        if newX + clampedW > visible.maxX - 8 {
            newX = visible.maxX - 8 - clampedW
        }
        if newY < visible.minY + 12 {
            newY = visible.minY + 12
        }
        if newY + clampedH > visible.maxY - menuBarGap {
            newY = visible.maxY - menuBarGap - clampedH
        }

        let newFrame = NSRect(
            x: newX.rounded(),
            y: newY.rounded(),
            width: clampedW.rounded(),
            height: clampedH.rounded()
        )
        applyPanelFrameIfNeeded(newFrame)
    }

    private func startInteractiveHeightResize() {
        guard !isCollapsed else { return }
        stopInteractiveHeightResize()

        let startFrame = panel.frame
        let startMouseY = NSEvent.mouseLocation.y
        let topEdge = startFrame.maxY
        let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxAllowedHeight = max(minExpandedHeight, min(visible.height - 24, topEdge - visible.minY - 8))

        if isWebLoaded {
            webView.evaluateJavaScript("window.__rexHudSetCustomHeight && window.__rexHudSetCustomHeight(true)")
        }

        let applyDrag: () -> Void = { [weak self] in
            guard let self else { return }
            let currentY = NSEvent.mouseLocation.y
            let deltaY = startMouseY - currentY
            let nextHeight = min(max(startFrame.height + deltaY, self.minExpandedHeight), maxAllowedHeight)
            self.userCustomHeight = nextHeight
            let nextFrame = NSRect(
                x: startFrame.origin.x,
                y: (topEdge - nextHeight).rounded(),
                width: startFrame.width,
                height: nextHeight.rounded()
            )
            self.applyPanelFrameIfNeeded(nextFrame)
        }

        resizeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            if event.type == .leftMouseDragged {
                applyDrag()
                return nil
            } else if event.type == .leftMouseUp {
                self?.stopInteractiveHeightResize()
                return nil
            }
            return event
        }

        resizeGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            Task { @MainActor [weak self] in
                if event.type == .leftMouseDragged {
                    applyDrag()
                } else if event.type == .leftMouseUp {
                    self?.stopInteractiveHeightResize()
                }
            }
        }
    }

    private func stopInteractiveHeightResize() {
        if let local = resizeLocalMonitor {
            NSEvent.removeMonitor(local)
            resizeLocalMonitor = nil
        }
        if let global = resizeGlobalMonitor {
            NSEvent.removeMonitor(global)
            resizeGlobalMonitor = nil
        }
    }

    private func resizePanel(collapsed: Bool, width: CGFloat?, height: CGFloat?) {
        let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let maxAllowedHeight = max(minExpandedHeight, visible.height - 24)
        let targetWidth: CGFloat
        let targetHeight: CGFloat

        if collapsed {
            targetWidth = min(max(width ?? 110, 36), 320)
            targetHeight = min(max(height ?? 32, 28), 48)
        } else {
            targetWidth = min(max(width ?? defaultWidth, 260), 380)
            let effectiveCustomHeight = isInSettingsView ? nil : userCustomHeight
            let desiredH = effectiveCustomHeight ?? height ?? defaultHeight
            targetHeight = min(max(desiredH, effectiveCustomHeight != nil ? minExpandedHeight : 90), maxAllowedHeight)
        }

        containerView.maskCornerRadius = collapsed ? collapsedCornerRadius : expandedCornerRadius

        if !isPinned {
            anchorPanelUnderStatusItem(width: targetWidth, height: targetHeight)
            return
        }

        let oldFrame = panel.frame
        var newX = oldFrame.maxX - targetWidth
        var newY = oldFrame.maxY - targetHeight

        if newX < visible.minX + 8 {
            newX = visible.minX + 8
        }
        if newX + targetWidth > visible.maxX - 8 {
            newX = visible.maxX - 8 - targetWidth
        }
        if newY < visible.minY + 8 {
            newY = visible.minY + 8
        }
        if newY + targetHeight > visible.maxY - 8 {
            newY = visible.maxY - 8 - targetHeight
        }

        let newFrame = NSRect(
            x: newX.rounded(),
            y: newY.rounded(),
            width: targetWidth.rounded(),
            height: targetHeight.rounded()
        )
        applyPanelFrameIfNeeded(newFrame)
    }

    private func applyPanelFrameIfNeeded(_ newFrame: NSRect) {
        let oldFrame = panel.frame
        if abs(newFrame.origin.x - oldFrame.origin.x) > 0.5
            || abs(newFrame.origin.y - oldFrame.origin.y) > 0.5
            || abs(newFrame.size.width - oldFrame.size.width) > 0.5
            || abs(newFrame.size.height - oldFrame.size.height) > 0.5
        {
            panel.setFrame(newFrame, display: true, animate: false)
        }
        panel.invalidateShadow()
    }

    private static func activateRexApp() {
        let apps = NSWorkspace.shared.runningApplications
        if let rexApp = apps.first(where: { app in
            if app.localizedName == "Rex" { return true }
            if let bid = app.bundleIdentifier?.lowercased() {
                return bid.contains("rex") && !bid.contains("server") && !bid.contains("hud")
            }
            return false
        }) {
            rexApp.activate()
        }
    }
}

// MARK: - Entry Point

private let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
