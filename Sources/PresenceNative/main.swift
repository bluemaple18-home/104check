import CoreBluetooth
import CoreGraphics
import Darwin
import Foundation

func runNativeClickIfRequested(arguments: [String]) -> Never? {
    if arguments.count == 2, arguments[1] == "--request-click-access" {
        if CGRequestPostEventAccess() {
            print("native_click_access=granted")
            exit(0)
        }
        fputs("native_click_access=denied\n", stderr)
        exit(4)
    }

    if arguments.count == 2, arguments[1] == "--check-click-access" {
        if CGPreflightPostEventAccess() {
            print("native_click_access=granted")
            exit(0)
        }
        fputs("native_click_access=denied\n", stderr)
        exit(4)
    }

    guard arguments.count == 4, arguments[1] == "--click-screen-point" else {
        return nil
    }

    guard let x = Double(arguments[2]), let y = Double(arguments[3]), x >= 0, y >= 0 else {
        fputs("invalid_screen_point\n", stderr)
        exit(2)
    }

    guard CGPreflightPostEventAccess() else {
        fputs("native_click_access=denied\n", stderr)
        exit(4)
    }

    let point = CGPoint(x: x, y: y)
    guard
        let source = CGEventSource(stateID: .hidSystemState),
        let mouseDown = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        ),
        let mouseUp = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        )
    else {
        fputs("native_click_event_creation_failed\n", stderr)
        exit(3)
    }

    mouseDown.post(tap: .cghidEventTap)
    usleep(80_000)
    mouseUp.post(tap: .cghidEventTap)
    print("native_click_posted x=\(Int(x)) y=\(Int(y))")
    exit(0)
}

#if !BLE_FLOW_TEST
_ = runNativeClickIfRequested(arguments: CommandLine.arguments)
#endif

struct ScanEvent: Codable {
    let timestamp: String
    let identifier: String
    let name: String?
    let localName: String?
    let rssi: Int
    let manufacturerDataHex: String?
    let serviceUUIDs: [String]
}

struct AgentState: Codable {
    // 新增計數欄位即使損壞也只耗盡重試，不得使整份舊state解碼失敗而遺失unknown。
    struct RetryCount: Codable {
        let value: Int
        init(_ value: Int) { self.value = value }
        init(from decoder: Decoder) throws {
            value = (try? decoder.singleValueContainer().decode(Int.self)) ?? 3
        }
        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }
    var date: String
    var didArrive: Bool
    var didLeave: Bool
    var lastSeenAt: String?
    var lastArriveAttemptAt: String?
    var lastLeaveAttemptAt: String?
    var automationBlockedReason: String?
    var automationBlockedAt: String?
    var automationBlockedArriveReason: String?
    var automationBlockedLeaveReason: String?
    var punchOutcomeUnknownArrive: Bool?
    var punchOutcomeUnknownArriveAt: String?
    var punchOutcomeUnknownLeave: Bool?
    var punchOutcomeUnknownLeaveAt: String?
    var preClickFailureCountArrive: RetryCount?
    var preClickFailureCountLeave: RetryCount?

    func scopedBlockReason(event: String) -> String? {
        event == "arrive" ? automationBlockedArriveReason : automationBlockedLeaveReason
    }

    private func scopedBlockStops(event: String) -> Bool {
        guard let reason = scopedBlockReason(event: event), !reason.isEmpty else { return false }
        let count = event == "arrive" ? preClickFailureCountArrive : preClickFailureCountLeave
        if ["home_tab_unavailable", "calendar_baseline_not_ready", "calendar_probe_error"].contains(reason),
           let count, count.value > 0, count.value < 3 { return false }
        return true
    }

    func blocksAutomation(event: String) -> Bool {
        if let reason = automationBlockedReason, !reason.isEmpty {
            // 舊版 baseline/probe 只在非空時戳唯一相等時縮小 scope；不改寫磁碟欄位。
            if ["calendar_baseline_not_ready", "calendar_probe_error"].contains(reason),
               let at = automationBlockedAt, !at.isEmpty {
                let arrive = at == lastArriveAttemptAt
                let leave = at == lastLeaveAttemptAt
                if arrive != leave {
                    if arrive == (event == "arrive") { return true }
                    return scopedBlockStops(event: event)
                }
            }
            return true
        }
        return scopedBlockStops(event: event)
    }

    mutating func recordPunchOutcomeUnknown(event: String, at timestamp: String) {
        switch event {
        case "arrive":
            punchOutcomeUnknownArrive = true
            punchOutcomeUnknownArriveAt = timestamp
        case "leave", "leave_after_absent":
            punchOutcomeUnknownLeave = true
            punchOutcomeUnknownLeaveAt = timestamp
        default:
            break
        }
    }
}

struct CommandResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool {
        exitCode == 0
    }

    var terminalBlockReason: String? {
        switch exitCode {
        case 20:
            return "chrome_javascript_disabled"
        case 21:
            return "login_required"
        case 25:
            return "page_contract_broken"
        default:
            return nil
        }
    }

    var terminalStopReason: String? {
        switch exitCode {
        case 22:
            return "paused"
        case 24:
            return "punch_outcome_unknown"
        case 26:
            return "automation_blocked"
        default:
            return nil
        }
    }
}

final class BluetoothScanner: NSObject, CBCentralManagerDelegate {
    private var manager: CBCentralManager!
    private let clock: () -> Date
    private let formatter = ISO8601DateFormatter()
    private let runId = UUID().uuidString
    private let endAt: Date
    private let targetNameFragments: [String]
    private let logPath: String?
    private let monitorMode: Bool
    private let statePath: String?
    private let arriveCommand: String?
    private let leaveCommand: String?
    private let absenceSeconds: TimeInterval
    private let checkoutStartMinutes: Int
    private let presentRSSIThreshold: Int
    private let stopAfterArrive: Bool
    private let stopAfterLeave: Bool
    private let monitorTimeoutAt: Date?
    private let commandRetrySeconds: TimeInterval = 60
    private var commandAttemptSequence = 0
    private var lastSeenAt: Date?
    private var state: AgentState

    init(
        seconds: TimeInterval,
        targetNameFragments: [String],
        logPath: String?,
        monitorMode: Bool,
        statePath: String?,
        arriveCommand: String?,
        leaveCommand: String?,
        absenceMinutes: TimeInterval,
        checkoutStart: String,
        presentRSSIThreshold: Int,
        stopAfterArrive: Bool,
        stopAfterLeave: Bool,
        monitorTimeoutMinutes: TimeInterval?,
        clock: @escaping () -> Date = Date.init,
        startBluetooth: Bool = true
    ) {
        self.clock = clock
        self.endAt = clock().addingTimeInterval(seconds)
        self.targetNameFragments = targetNameFragments.map { $0.lowercased() }
        self.logPath = logPath
        self.monitorMode = monitorMode
        self.statePath = statePath
        self.arriveCommand = arriveCommand
        self.leaveCommand = leaveCommand
        self.absenceSeconds = absenceMinutes * 60
        self.checkoutStartMinutes = Self.parseClockMinutes(checkoutStart) ?? (17 * 60)
        self.presentRSSIThreshold = presentRSSIThreshold
        self.stopAfterArrive = stopAfterArrive
        self.stopAfterLeave = stopAfterLeave
        if let monitorTimeoutMinutes {
            self.monitorTimeoutAt = clock().addingTimeInterval(monitorTimeoutMinutes * 60)
        } else {
            self.monitorTimeoutAt = nil
        }
        self.state = Self.loadState(path: statePath, today: Self.todayString(clock()))
        if let lastSeenAt = state.lastSeenAt {
            self.lastSeenAt = formatter.date(from: lastSeenAt)
        }
        super.init()
        emitLifecycleEvent(
            status: "startup",
            message: "PresenceNative 初始化",
            extra: ["monitorMode": monitorMode]
        )
        if startBluetooth {
            self.manager = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            emitLifecycleEvent(status: "bluetooth_powered_on", message: "開始掃描 BLE advertisement")
            resetStateIfNeeded()
            central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
            if monitorMode {
                scheduleMonitorTick()
            } else {
                scheduleStop()
            }
        case .unauthorized:
            emitLifecycleEvent(status: "unauthorized", message: "macOS 尚未允許此程式使用 Bluetooth")
            CFRunLoopStop(CFRunLoopGetMain())
        case .poweredOff:
            emitLifecycleEvent(status: "powered_off", message: "Bluetooth 已關閉")
            CFRunLoopStop(CFRunLoopGetMain())
        default:
            emitLifecycleEvent(
                status: "waiting",
                message: "等待 Bluetooth 狀態",
                extra: ["state": central.state.rawValue]
            )
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let serviceUUIDs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []

        let event = ScanEvent(
            timestamp: formatter.string(from: clock()),
            identifier: peripheral.identifier.uuidString,
            name: peripheral.name,
            localName: localName,
            rssi: RSSI.intValue,
            manufacturerDataHex: manufacturerData?.map { String(format: "%02x", $0) }.joined(),
            serviceUUIDs: serviceUUIDs.map { $0.uuidString }
        )

        receive(event)
    }

    // 與 BLE callback 共用的事件入口，隔離測試直接送入 advertisement。
    func receive(_ event: ScanEvent) {
        guard shouldPrint(event) else {
            return
        }

        if monitorMode {
            recordTargetSeen(event)
        }

        if let data = try? JSONEncoder().encode(event),
           let line = String(data: data, encoding: .utf8) {
            writeLine(line)
        }
    }

    private func shouldPrint(_ event: ScanEvent) -> Bool {
        if targetNameFragments.isEmpty {
            return true
        }

        let joined = [event.name, event.localName]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return targetNameFragments.contains { joined.contains($0) }
    }

    private func recordTargetSeen(_ event: ScanEvent) {
        guard event.rssi != 127 else {
            emitAgentEvent("weak_or_invalid_seen", detail: "rssi=\(event.rssi)", rssi: event.rssi)
            return
        }
        guard event.rssi >= presentRSSIThreshold else {
            emitAgentEvent("weak_seen", detail: "rssi=\(event.rssi) threshold=\(presentRSSIThreshold)", rssi: event.rssi)
            return
        }

        let now = clock()
        lastSeenAt = now
        let nowString = formatter.string(from: now)
        state.lastSeenAt = nowString

        if isWorkday(now), !state.didArrive {
            guard shouldAttemptCommand(event: "arrive", lastAttemptAt: state.lastArriveAttemptAt, outcomeUnknown: state.punchOutcomeUnknownArrive, now: now) else {
                saveState()
                return
            }
            state.lastArriveAttemptAt = nowString
            saveState()
            emitAgentEvent("arrive", detail: "target_seen", rssi: event.rssi)
            let result = runCommand(arriveCommand, event: "arrive")
            if result.succeeded {
                state.didArrive = true
                saveState()
                if stopAfterArrive {
                    stopMonitor(reason: "arrive_completed")
                }
            } else if let reason = result.terminalBlockReason {
                // exit25 已落盤同事件點擊前保護時，不升級成全域阻擋。
                if result.exitCode != 25 || !hasScopedPreClickBlockOnDisk(event: "arrive") {
                    state.automationBlockedReason = reason
                    state.automationBlockedAt = formatter.string(from: now)
                }
                saveState()
                stopMonitor(reason: "arrive_blocked_\(reason)")
            } else if let reason = result.terminalStopReason {
                if reason == "punch_outcome_unknown" {
                    state.recordPunchOutcomeUnknown(event: "arrive", at: nowString)
                }
                saveState()
                stopMonitor(reason: "arrive_\(reason)")
            } else {
                saveState()
            }
            return
        }

        saveState()
    }

    private func scheduleMonitorTick() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            self.resetStateIfNeeded()
            if self.shouldStopForMonitorTimeout() {
                return
            }
            self.evaluateDeparture()
            self.scheduleMonitorTick()
        }
    }

    func evaluateDeparture() {
        let now = clock()
        guard isWorkday(now), state.didArrive, !state.didLeave else {
            return
        }
        guard clockMinutes(now) >= checkoutStartMinutes else {
            return
        }
        guard let lastSeenAt else {
            return
        }

        let absentFor = now.timeIntervalSince(lastSeenAt)
        guard absentFor >= absenceSeconds else {
            return
        }

        guard shouldAttemptCommand(event: "leave", lastAttemptAt: state.lastLeaveAttemptAt, outcomeUnknown: state.punchOutcomeUnknownLeave, now: now) else {
            return
        }
        state.lastLeaveAttemptAt = formatter.string(from: now)
        saveState()
        emitAgentEvent("leave_after_absent", detail: "absent_seconds=\(Int(absentFor))", rssi: nil)
        let result = runCommand(leaveCommand, event: "leave_after_absent")
        if result.succeeded {
            state.didLeave = true
            saveState()
            if stopAfterLeave {
                stopMonitor(reason: "leave_completed")
            }
        } else if let reason = result.terminalBlockReason {
            // exit25 已落盤同事件點擊前保護時，不升級成全域阻擋。
            if result.exitCode != 25 || !hasScopedPreClickBlockOnDisk(event: "leave") {
                state.automationBlockedReason = reason
                state.automationBlockedAt = formatter.string(from: now)
            }
            saveState()
            stopMonitor(reason: "leave_blocked_\(reason)")
        } else if let reason = result.terminalStopReason {
            if reason == "punch_outcome_unknown" {
                state.recordPunchOutcomeUnknown(event: "leave_after_absent", at: formatter.string(from: now))
            }
            saveState()
            stopMonitor(reason: "leave_\(reason)")
        } else {
            saveState()
        }
    }

    private func emitAgentEvent(
        _ event: String,
        detail: String,
        rssi: Int?,
        attemptId: String? = nil
    ) {
        var payload: [String: Any] = [
            "timestamp": formatter.string(from: clock()),
            "runId": runId,
            "agentEvent": event,
            "detail": detail
        ]
        if let rssi {
            payload["rssi"] = rssi
        }
        if let attemptId {
            payload["attemptId"] = attemptId
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let line = String(data: data, encoding: .utf8) {
            writeLine(line)
        }
    }

    private func shouldAttemptCommand(event: String, lastAttemptAt: String?, outcomeUnknown: Bool?, now: Date) -> Bool {
        // 同事件結果不明與 scoped 阻擋跨重啟不重送；其他全域保護照常生效。
        guard !state.blocksAutomation(event: event),
              outcomeUnknown != true else {
            return false
        }
        guard let lastAttemptAt,
              let lastAttemptDate = formatter.date(from: lastAttemptAt) else {
            return true
        }
        return now.timeIntervalSince(lastAttemptDate) >= commandRetrySeconds
    }

    private func hasScopedPreClickBlockOnDisk(event: String) -> Bool {
        guard let statePath,
              let data = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
              let disk = try? JSONDecoder().decode(AgentState.self, from: data),
              disk.date == state.date,
              let reason = disk.scopedBlockReason(event: event) else { return false }
        return ["home_tab_unavailable", "calendar_baseline_not_ready", "calendar_probe_error"].contains(reason)
    }

    private func runCommand(_ command: String?, event: String) -> CommandResult {
        commandAttemptSequence += 1
        let attemptId = "\(runId):\(commandAttemptSequence)"
        guard let command, !command.isEmpty else {
            emitAgentEvent(
                "command_skipped",
                detail: "missing_command event=\(event)",
                rssi: nil,
                attemptId: attemptId
            )
            return CommandResult(exitCode: 127, stdout: "", stderr: "missing command")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        var environment = ProcessInfo.processInfo.environment
        environment.merge([
            "TIMECARD_AUTOMATIC": "true",
            "TIMECARD_EVENT": event,
            "TIMECARD_TIMESTAMP": formatter.string(from: clock())
        ]) { _, new in new }
        if let statePath {
            environment["TIMECARD_STATE_PATH"] = statePath
        }
        process.environment = environment

        do {
            try process.run()
            emitAgentEvent("command_started", detail: command, rssi: nil, attemptId: attemptId)
            process.waitUntilExit()
            let stdout = Self.readPipe(stdoutPipe)
            let stderr = Self.readPipe(stderrPipe)
            let detail = Self.commandDetail(
                command: command,
                exitCode: process.terminationStatus,
                stdout: stdout,
                stderr: stderr
            )
            let agentEvent = process.terminationStatus == 0 ? "command_finished" : "command_failed"
            emitAgentEvent(agentEvent, detail: detail, rssi: nil, attemptId: attemptId)
            return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
        } catch {
            emitAgentEvent(
                "command_failed",
                detail: "\(command): \(error)",
                rssi: nil,
                attemptId: attemptId
            )
            return CommandResult(exitCode: 126, stdout: "", stderr: "\(error)")
        }
    }

    private static func readPipe(_ pipe: Pipe) -> String {
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func commandDetail(
        command: String,
        exitCode: Int32,
        stdout: String,
        stderr: String
    ) -> String {
        let trimmedStdout = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdoutSample = String(trimmedStdout.prefix(500))
        let stderrSample = String(trimmedStderr.prefix(500))
        return "command=\(command) exit=\(exitCode) stdout=\(stdoutSample) stderr=\(stderrSample)"
    }

    private func scheduleStop() {
        let delay = max(0, endAt.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            self.stopMonitor(reason: "scan_window_done")
        }
    }

    private func shouldStopForMonitorTimeout() -> Bool {
        guard let monitorTimeoutAt, clock() >= monitorTimeoutAt else {
            return false
        }
        stopMonitor(reason: "monitor_timeout")
        return true
    }

    private func stopMonitor(reason: String) {
        manager?.stopScan()
        emitLifecycleEvent(
            status: "done",
            message: "掃描結束",
            extra: ["reason": reason]
        )
        CFRunLoopStop(CFRunLoopGetMain())
    }

    private func emitLifecycleEvent(
        status: String,
        message: String,
        extra: [String: Any] = [:]
    ) {
        var payload: [String: Any] = [
            "timestamp": formatter.string(from: clock()),
            "runId": runId,
            "status": status,
            "message": message
        ]
        extra.forEach { payload[$0.key] = $0.value }
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let line = String(data: data, encoding: .utf8) {
            writeLine(line)
        }
    }

    private func writeLine(_ line: String) {
        print(line)
        guard let logPath else {
            return
        }
        let url = URL(fileURLWithPath: logPath)
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = (line + "\n").data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logPath),
               let handle = try? FileHandle(forWritingTo: url) {
                try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    func resetStateIfNeeded() {
        let today = Self.todayString(clock())
        guard state.date != today else {
            return
        }
        state = AgentState(
            date: today,
            didArrive: false,
            didLeave: false,
            lastSeenAt: nil,
            lastArriveAttemptAt: nil,
            lastLeaveAttemptAt: nil,
            automationBlockedReason: nil,
            automationBlockedAt: nil,
            punchOutcomeUnknownArrive: nil,
            punchOutcomeUnknownArriveAt: nil,
            punchOutcomeUnknownLeave: nil,
            punchOutcomeUnknownLeaveAt: nil
        )
        saveState()
        emitAgentEvent("new_day", detail: today, rssi: nil)
    }

    private func saveState() {
        guard let statePath else {
            return
        }
        let url = URL(fileURLWithPath: statePath)
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // 子命令可能先落盤保護再遭 SIGKILL；不得以 scanner 舊快取清除同日保護。
        if let data = try? Data(contentsOf: url),
           let disk = try? JSONDecoder().decode(AgentState.self, from: data), disk.date == state.date {
            if let count = disk.preClickFailureCountArrive {
                state.preClickFailureCountArrive = AgentState.RetryCount(max(state.preClickFailureCountArrive?.value ?? 0, count.value))
            }
            if let count = disk.preClickFailureCountLeave {
                state.preClickFailureCountLeave = AgentState.RetryCount(max(state.preClickFailureCountLeave?.value ?? 0, count.value))
            }
            // 已由子命令完成對帳的同日旗標不可被舊快取清除，即使子命令隨後中止。
            state.didArrive = state.didArrive || disk.didArrive
            state.didLeave = state.didLeave || disk.didLeave
            if disk.punchOutcomeUnknownArrive == true {
                state.recordPunchOutcomeUnknown(event: "arrive", at: disk.punchOutcomeUnknownArriveAt ?? formatter.string(from: clock()))
            }
            if disk.punchOutcomeUnknownLeave == true {
                state.recordPunchOutcomeUnknown(event: "leave", at: disk.punchOutcomeUnknownLeaveAt ?? formatter.string(from: clock()))
            }
            if let reason = disk.automationBlockedArriveReason, !reason.isEmpty {
                state.automationBlockedArriveReason = reason
            }
            if let reason = disk.automationBlockedLeaveReason, !reason.isEmpty {
                state.automationBlockedLeaveReason = reason
            }
            if let reason = disk.automationBlockedReason, !reason.isEmpty {
                state.automationBlockedReason = reason
                state.automationBlockedAt = disk.automationBlockedAt
            }
        }
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: url)
        }
    }

    private func isWorkday(_ date: Date) -> Bool {
        let weekday = Calendar.current.component(.weekday, from: date)
        return weekday != 1 && weekday != 7
    }

    private func clockMinutes(_ date: Date) -> Int {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    private static func todayString(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: now)
    }

    private static func loadState(path: String?, today: String) -> AgentState {
        guard let path,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let state = try? JSONDecoder().decode(AgentState.self, from: data) else {
            return AgentState(
                date: today,
                didArrive: false,
                didLeave: false,
                lastSeenAt: nil,
                lastArriveAttemptAt: nil,
                lastLeaveAttemptAt: nil,
                automationBlockedReason: nil,
                automationBlockedAt: nil,
                punchOutcomeUnknownArrive: nil,
                punchOutcomeUnknownArriveAt: nil,
                punchOutcomeUnknownLeave: nil,
                punchOutcomeUnknownLeaveAt: nil
            )
        }
        if state.date == today {
            return state
        }
        return AgentState(
            date: today,
            didArrive: false,
            didLeave: false,
            lastSeenAt: nil,
            lastArriveAttemptAt: nil,
            lastLeaveAttemptAt: nil,
            automationBlockedReason: nil,
            automationBlockedAt: nil,
            punchOutcomeUnknownArrive: nil,
            punchOutcomeUnknownArriveAt: nil,
            punchOutcomeUnknownLeave: nil,
            punchOutcomeUnknownLeaveAt: nil
        )
    }

    private static func parseClockMinutes(_ value: String) -> Int? {
        let parts = value.split(separator: ":")
        guard parts.count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute) else {
            return nil
        }
        return hour * 60 + minute
    }
}

struct Arguments {
    var seconds: TimeInterval = 30
    var targetNameFragments: [String] = []
    var logPath: String?
    var monitorMode = false
    var statePath: String?
    var arriveCommand: String?
    var leaveCommand: String?
    var absenceMinutes: TimeInterval = 20
    var checkoutStart = "17:00"
    var presentRSSIThreshold = -60
    var stopAfterArrive = false
    var stopAfterLeave = false
    var monitorTimeoutMinutes: TimeInterval?
}

func parseArguments() -> Arguments {
    var result = Arguments()
    var iterator = CommandLine.arguments.dropFirst().makeIterator()

    while let arg = iterator.next() {
        switch arg {
        case "--seconds":
            if let value = iterator.next(), let seconds = TimeInterval(value) {
                result.seconds = seconds
            }
        case "--target":
            if let value = iterator.next() {
                result.targetNameFragments.append(value)
            }
        case "--all":
            result.targetNameFragments.removeAll()
        case "--log":
            if let value = iterator.next() {
                result.logPath = value
            }
        case "--monitor":
            result.monitorMode = true
        case "--state":
            if let value = iterator.next() {
                result.statePath = value
            }
        case "--arrive-command":
            if let value = iterator.next() {
                result.arriveCommand = value
            }
        case "--leave-command":
            if let value = iterator.next() {
                result.leaveCommand = value
            }
        case "--absence-minutes":
            if let value = iterator.next(), let minutes = TimeInterval(value) {
                result.absenceMinutes = minutes
            }
        case "--checkout-start":
            if let value = iterator.next() {
                result.checkoutStart = value
            }
        case "--present-rssi-threshold":
            if let value = iterator.next(), let threshold = Int(value) {
                result.presentRSSIThreshold = threshold
            }
        case "--stop-after-arrive":
            result.stopAfterArrive = true
        case "--stop-after-leave":
            result.stopAfterLeave = true
        case "--monitor-timeout-minutes":
            if let value = iterator.next(), let minutes = TimeInterval(value) {
                result.monitorTimeoutMinutes = minutes
            }
        default:
            continue
        }
    }

    return result
}

#if !BLE_FLOW_TEST
let arguments = parseArguments()
let scanner = BluetoothScanner(
    seconds: arguments.seconds,
    targetNameFragments: arguments.targetNameFragments,
    logPath: arguments.logPath,
    monitorMode: arguments.monitorMode,
    statePath: arguments.statePath,
    arriveCommand: arguments.arriveCommand,
    leaveCommand: arguments.leaveCommand,
    absenceMinutes: arguments.absenceMinutes,
    checkoutStart: arguments.checkoutStart,
    presentRSSIThreshold: arguments.presentRSSIThreshold,
    stopAfterArrive: arguments.stopAfterArrive,
    stopAfterLeave: arguments.stopAfterLeave,
    monitorTimeoutMinutes: arguments.monitorTimeoutMinutes
)
withExtendedLifetime(scanner) {
    CFRunLoopRun()
}

#endif
