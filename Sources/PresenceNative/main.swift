import CoreBluetooth
import Foundation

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
    var date: String
    var didArrive: Bool
    var didLeave: Bool
    var lastSeenAt: String?
}

final class BluetoothScanner: NSObject, CBCentralManagerDelegate {
    private var manager: CBCentralManager!
    private let formatter = ISO8601DateFormatter()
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
        presentRSSIThreshold: Int
    ) {
        self.endAt = Date().addingTimeInterval(seconds)
        self.targetNameFragments = targetNameFragments.map { $0.lowercased() }
        self.logPath = logPath
        self.monitorMode = monitorMode
        self.statePath = statePath
        self.arriveCommand = arriveCommand
        self.leaveCommand = leaveCommand
        self.absenceSeconds = absenceMinutes * 60
        self.checkoutStartMinutes = Self.parseClockMinutes(checkoutStart) ?? (17 * 60)
        self.presentRSSIThreshold = presentRSSIThreshold
        self.state = Self.loadState(path: statePath, today: Self.todayString())
        if let lastSeenAt = state.lastSeenAt {
            self.lastSeenAt = formatter.date(from: lastSeenAt)
        }
        super.init()
        writeLine("{\"status\":\"startup\",\"message\":\"PresenceNative 初始化\",\"monitorMode\":\(monitorMode)}")
        self.manager = CBCentralManager(delegate: self, queue: .main)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            writeLine("{\"status\":\"bluetooth_powered_on\",\"message\":\"開始掃描 BLE advertisement\"}")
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
            writeLine("{\"status\":\"unauthorized\",\"message\":\"macOS 尚未允許此程式使用 Bluetooth\"}")
            CFRunLoopStop(CFRunLoopGetMain())
        case .poweredOff:
            writeLine("{\"status\":\"powered_off\",\"message\":\"Bluetooth 已關閉\"}")
            CFRunLoopStop(CFRunLoopGetMain())
        default:
            writeLine("{\"status\":\"waiting\",\"state\":\"\(central.state.rawValue)\"}")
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
            timestamp: formatter.string(from: Date()),
            identifier: peripheral.identifier.uuidString,
            name: peripheral.name,
            localName: localName,
            rssi: RSSI.intValue,
            manufacturerDataHex: manufacturerData?.map { String(format: "%02x", $0) }.joined(),
            serviceUUIDs: serviceUUIDs.map { $0.uuidString }
        )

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

        let now = Date()
        lastSeenAt = now
        state.lastSeenAt = formatter.string(from: now)

        if isWorkday(now), !state.didArrive {
            state.didArrive = true
            saveState()
            emitAgentEvent("arrive", detail: "target_seen", rssi: event.rssi)
            runCommand(arriveCommand, event: "arrive")
            return
        }

        saveState()
    }

    private func scheduleMonitorTick() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            self.resetStateIfNeeded()
            self.evaluateDeparture()
            self.scheduleMonitorTick()
        }
    }

    private func evaluateDeparture() {
        let now = Date()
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

        state.didLeave = true
        saveState()
        emitAgentEvent("leave_after_absent", detail: "absent_seconds=\(Int(absentFor))", rssi: nil)
        runCommand(leaveCommand, event: "leave_after_absent")
    }

    private func emitAgentEvent(_ event: String, detail: String, rssi: Int?) {
        var payload: [String: Any] = [
            "timestamp": formatter.string(from: Date()),
            "agentEvent": event,
            "detail": detail
        ]
        if let rssi {
            payload["rssi"] = rssi
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let line = String(data: data, encoding: .utf8) {
            writeLine(line)
        }
    }

    private func runCommand(_ command: String?, event: String) {
        guard let command, !command.isEmpty else {
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        var environment = ProcessInfo.processInfo.environment
        environment.merge([
            "TIMECARD_EVENT": event,
            "TIMECARD_TIMESTAMP": formatter.string(from: Date())
        ]) { _, new in new }
        process.environment = environment

        do {
            try process.run()
            emitAgentEvent("command_started", detail: command, rssi: nil)
        } catch {
            emitAgentEvent("command_failed", detail: "\(command): \(error)", rssi: nil)
        }
    }

    private func scheduleStop() {
        let delay = max(0, endAt.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            self.manager.stopScan()
            self.writeLine("{\"status\":\"done\",\"message\":\"掃描結束\"}")
            CFRunLoopStop(CFRunLoopGetMain())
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

    private func resetStateIfNeeded() {
        let today = Self.todayString()
        guard state.date != today else {
            return
        }
        state = AgentState(date: today, didArrive: false, didLeave: false, lastSeenAt: nil)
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

    private static func todayString() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private static func loadState(path: String?, today: String) -> AgentState {
        guard let path,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let state = try? JSONDecoder().decode(AgentState.self, from: data) else {
            return AgentState(date: today, didArrive: false, didLeave: false, lastSeenAt: nil)
        }
        if state.date == today {
            return state
        }
        return AgentState(date: today, didArrive: false, didLeave: false, lastSeenAt: nil)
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
        default:
            continue
        }
    }

    return result
}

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
    presentRSSIThreshold: arguments.presentRSSIThreshold
)
withExtendedLifetime(scanner) {
    CFRunLoopRun()
}
