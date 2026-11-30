// 與 production main.swift 一起編譯；不複製判斷方法、不啟動藍牙。
let testRoot = URL(fileURLWithPath: CommandLine.arguments[1])
let iso = ISO8601DateFormatter()
let syntheticEvent = try JSONDecoder().decode(ScanEvent.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL \(message)"); failures += 1 }
}
final class Fixture {
    var now = iso.date(from: "2026-10-13T09:32:15+08:00")!
    let dir: URL
    let stateURL: URL
    let commandURL: URL
    init(_ name: String, exitCode: Int = 0, arrived: Bool = false, lastSeen: String? = nil) throws {
        dir = testRoot.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stateURL = dir.appendingPathComponent("state.json")
        commandURL = dir.appendingPathComponent("mock-command")
        let initial = AgentState(date: "2026-10-13", didArrive: arrived, didLeave: false, lastSeenAt: lastSeen)
        try JSONEncoder().encode(initial).write(to: stateURL)
        // 命令僅寫測試 state 旁的計數檔，記錄實際 Process 傳入的事件。
        try "#!/bin/bash\n[[ \"$TIMECARD_AUTOMATIC\" == true ]] || exit 99\nprintf '%s\\n' \"$TIMECARD_EVENT\" >> \"${TIMECARD_STATE_PATH}.calls\"\nexit \(exitCode)\n".write(to: commandURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commandURL.path)
    }
    func scanner(threshold: Int = -127, checkoutStart: String = "18:00") -> BluetoothScanner {
        BluetoothScanner(seconds: 60, targetNameFragments: ["ExampleBeacon"], logPath: dir.appendingPathComponent("events.jsonl").path,
            monitorMode: true, statePath: stateURL.path, arriveCommand: commandURL.path, leaveCommand: commandURL.path,
            absenceMinutes: 5, checkoutStart: checkoutStart, presentRSSIThreshold: threshold,
            stopAfterArrive: true, stopAfterLeave: true, monitorTimeoutMinutes: nil,
            clock: { self.now }, startBluetooth: false)
    }
    func state() throws -> AgentState { try JSONDecoder().decode(AgentState.self, from: Data(contentsOf: stateURL)) }
    func calls() -> Int { ((try? String(contentsOfFile: stateURL.path + ".calls", encoding: .utf8)) ?? "").split(separator: "\n").count }
    func event(_ rssi: Int = -86, name: String = "ExampleBeacon") -> ScanEvent {
        ScanEvent(timestamp: iso.string(from: now), identifier: "fixture", name: name, localName: nil, rssi: rssi, manufacturerDataHex: nil, serviceUUIDs: [])
    }
    func at(_ time: String) { now = iso.date(from: "2026-10-13T\(time)+08:00")! }
}
do {
    // 子命令已落盤 unknown 後遭 SIGKILL，Native 不得用舊快取覆蓋保護。
    for completed in [false, true] {
    for event in ["arrive", "leave"] {
        let f = try Fixture("killed-child-\(event)-\(completed)", arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
        let field = completed ? (event == "arrive" ? "didArrive" : "didLeave") : (event == "arrive" ? "punchOutcomeUnknownArrive" : "punchOutcomeUnknownLeave")
        let script = """
        #!/bin/bash
        printf '%s\\n' "$TIMECARD_EVENT" >> "${TIMECARD_STATE_PATH}.calls"
        /usr/bin/python3 - "$TIMECARD_STATE_PATH" <<'PY'
        import json, sys
        p=sys.argv[1]
        s=json.load(open(p));s['\(field)']=True
        with open(p,'w') as h: json.dump(s,h)
        PY
        kill -KILL "$$"
        """
        try script.write(to: f.commandURL, atomically: true, encoding: .utf8)
        if event == "leave" { f.at("18:00:00") }
        let scanner = f.scanner()
        if event == "arrive" { scanner.receive(f.event()) } else { scanner.evaluateDeparture() }
        let persisted = try f.state()
        let protected = completed ? (event == "arrive" ? persisted.didArrive : persisted.didLeave) : (event == "arrive" ? persisted.punchOutcomeUnknownArrive == true : persisted.punchOutcomeUnknownLeave == true)
        check(protected, "SIGKILL 子命令的 \(event) \(field) 必須保留")
        f.now.addTimeInterval(300)
        if event == "arrive" { scanner.receive(f.event()); f.scanner().receive(f.event()) }
        else { scanner.evaluateDeparture(); f.scanner().evaluateDeparture() }
        check(f.calls() == 1, "SIGKILL 後同 scanner／重建都不得重送 \(event)")
    }
    }
    let f = try Fixture("arrive")
    let s = f.scanner()
    s.receive(f.event(name: "Other")); s.receive(f.event(127)); s.receive(f.event(-128))
    check(f.calls() == 0, "錯誤 target／無效或弱 RSSI 不觸發")
    check(try f.state().lastSeenAt == nil, "無效事件不更新 lastSeenAt")
    s.receive(syntheticEvent)
    check(f.calls() == 1, "09:32:15 RSSI=-86 到班")
    check(try f.state().didArrive, "成功才標記到班")
    f.now.addTimeInterval(300); s.receive(f.event()); f.scanner().receive(f.event())
    check(f.calls() == 1, "到班成功跨 callback／重建只一次")
    f.now.addTimeInterval(24 * 60 * 60)
    f.scanner().receive(f.event())
    check(f.calls() == 2, "隔日到班重新允許一次，不沿用昨天成功旗標")

    for event in ["arrive", "leave"] {
        let f = try Fixture("unknown-\(event)", exitCode: 24, arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
        if event == "leave" { f.at("18:00:00") }
        let s = f.scanner()
        if event == "arrive" { s.receive(syntheticEvent) } else { s.evaluateDeparture() }
        let recorded = try f.state()
        check(event == "arrive" ? recorded.punchOutcomeUnknownArrive == true : recorded.punchOutcomeUnknownLeave == true, "exit24 持久化 \(event) unknown")
        check(event == "arrive" ? !recorded.didArrive : !recorded.didLeave, "exit24 不標記成功")
        f.now.addTimeInterval(300)
        if event == "arrive" { s.receive(f.event()); f.scanner().receive(f.event()) }
        else { s.evaluateDeparture(); f.scanner().evaluateDeparture() }
        check(f.calls() == 1, "\(event) unknown 跨五分鐘／重建不重送")
        let roundTrip = try f.state()
        check(recorded.punchOutcomeUnknownArriveAt == roundTrip.punchOutcomeUnknownArriveAt && recorded.punchOutcomeUnknownLeaveAt == roundTrip.punchOutcomeUnknownLeaveAt, "unknown timestamp round trip")
    }
    let leave = try Fixture("leave", arrived: true)
    let l = leave.scanner(threshold: -60)
    leave.at("18:00:00"); l.evaluateDeparture()
    check(leave.calls() == 0, "native 無 lastSeen 不下班")
    leave.at("17:54:59"); l.receive(leave.event(-60))
    leave.at("17:59:59"); l.evaluateDeparture()
    check(leave.calls() == 0, "五分鐘已滿但未到18:00")
    leave.at("17:55:01"); l.receive(leave.event(-60))
    leave.at("18:00:00"); l.receive(leave.event(-86)); l.evaluateDeparture()
    check(leave.calls() == 0, "18:00 未滿300秒；弱訊號不刷新")
    leave.at("18:00:01"); l.evaluateDeparture()
    check(try leave.calls() == 1 && leave.state().didLeave, "剛滿300秒下班成功")
    leave.now.addTimeInterval(300); l.evaluateDeparture(); leave.scanner(threshold: -60).evaluateDeparture()
    check(leave.calls() == 1, "下班跨 tick／重建只一次")
    leave.now.addTimeInterval(24 * 60 * 60)
    let nextDay = leave.scanner(threshold: -60)
    nextDay.receive(leave.event(-60))
    leave.now.addTimeInterval(300)
    nextDay.evaluateDeparture(); nextDay.evaluateDeparture()
    leave.scanner(threshold: -60).evaluateDeparture()
    check(leave.calls() == 3, "隔日到班與下班各一次；下班重複 tick／重建不重打")
    // 正式19:10時段：收訊後滿五分鐘才打，重建也不重送。
    let late = try Fixture("leave-1910", arrived: true)
    let lateScanner = late.scanner(threshold: -60, checkoutStart: "19:10")
    late.at("19:04:00"); lateScanner.receive(late.event(-60))
    late.at("19:09:59"); lateScanner.evaluateDeparture()
    check(late.calls() == 0, "19:10前即使缺訊號滿五分鐘也不打")
    late.at("19:10:00"); lateScanner.receive(late.event(-60))
    late.at("19:14:59"); lateScanner.evaluateDeparture()
    check(late.calls() == 0, "19:10離場後299秒不打")
    late.at("19:15:00"); lateScanner.evaluateDeparture(); lateScanner.evaluateDeparture()
    late.scanner(threshold: -60, checkoutStart: "19:10").evaluateDeparture()
    check(late.calls() == 1, "19:10離場後300秒只打一次")
    let refresh = try Fixture("strong-refresh", arrived: true)
    let rs = refresh.scanner(threshold: -60)
    refresh.at("18:00:00"); rs.receive(refresh.event(-60))
    refresh.at("18:04:59"); rs.receive(refresh.event(-59))
    refresh.at("18:05:00"); rs.evaluateDeparture()
    check(refresh.calls() == 0, "強訊號重新起算無訊號區間")
    refresh.at("18:09:59"); rs.evaluateDeparture()
    check(refresh.calls() == 1, "最後強訊號滿300秒觸發")
    for field in ["automationBlockedReason", "punchOutcomeUnknownArrive", "punchOutcomeUnknownLeave"] {
        for event in ["arrive", "leave"] {
            let blocked = try Fixture("persisted-\(field)-\(event)", arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
            var data = try JSONSerialization.jsonObject(with: Data(contentsOf: blocked.stateURL)) as! [String: Any]
            data[field] = field == "automationBlockedReason" ? "login_required" : true
            try JSONSerialization.data(withJSONObject: data).write(to: blocked.stateURL)
            if event == "leave" { blocked.at("18:00:00"); blocked.scanner().evaluateDeparture() }
            else { blocked.scanner().receive(blocked.event()) }
            let sameEvent = field == (event == "arrive" ? "punchOutcomeUnknownArrive" : "punchOutcomeUnknownLeave")
            let expected = (field == "automationBlockedReason" || sameEvent) ? 0 : 1
            check(blocked.calls() == expected, "\(field) → \(event)：同事件／全域阻擋，跨事件放行")
            let result = try blocked.state()
            if expected == 1 {
                check(event == "arrive" ? result.didArrive : result.didLeave, "跨事件放行成功須持久化完成")
            }
            if field == "punchOutcomeUnknownArrive" { check(result.punchOutcomeUnknownArrive == true, "不清除 arrive unknown") }
            if field == "punchOutcomeUnknownLeave" { check(result.punchOutcomeUnknownLeave == true, "不清除 leave unknown") }
        }
    }
    // 只透過正式事件入口驗證 scope；legacy 時戳僅在唯一相等時可縮小範圍。
    for reason in ["calendar_baseline_not_ready", "calendar_probe_error"] {
        for scope in ["Arrive", "Leave"] {
            for legacy in ["scoped", "unique", "both", "neither", "missing", "empty"] {
                for event in ["arrive", "leave"] {
                    let f = try Fixture("scope-\(reason)-\(scope)-\(legacy)-\(event)", arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
                    var data = try JSONSerialization.jsonObject(with: Data(contentsOf: f.stateURL)) as! [String: Any]
                    let stamp = "2026-10-13T01:00:00Z"
                    let field = legacy == "scoped" ? "automationBlocked\(scope)Reason" : "automationBlockedReason"
                    data[field] = reason
                    if legacy != "scoped" && legacy != "missing" {
                        data["automationBlockedAt"] = legacy == "empty" ? "" : stamp
                        data["last\(scope)AttemptAt"] = legacy == "empty" ? "" : stamp
                        if legacy == "both" { data["last\(scope == "Arrive" ? "Leave" : "Arrive")AttemptAt"] = stamp }
                        if legacy == "neither" { data["last\(scope)AttemptAt"] = "2026-10-13T00:00:00Z" }
                    }
                    try JSONSerialization.data(withJSONObject: data).write(to: f.stateURL)
                    if event == "leave" { f.at("18:00:00") }
                    let scanner = f.scanner()
                    if event == "arrive" { scanner.receive(f.event()) } else { scanner.evaluateDeparture() }
                    f.now.addTimeInterval(300)
                    if event == "arrive" { f.scanner().receive(f.event()) } else { f.scanner().evaluateDeparture() }
                    let expected = ["scoped", "unique"].contains(legacy) && scope.lowercased() != event ? 1 : 0
                    check(f.calls() == expected, "\(reason) \(scope) \(legacy) → \(event) scope 與重建")
                    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: f.stateURL)) as! [String: Any]
                    check(saved[field] as? String == reason, "重建保留原 scope／legacy reason")
                }
            }
        }
    }
    // 子命令點擊前落盤後回傳 exit25／中止，必須合併保護並跨重建保留。
    for event in ["arrive", "leave"] {
        for reason in ["calendar_baseline_not_ready", "calendar_probe_error"] {
            for mode in ["matching", "opposite", "absent", "invalid", "stale", "killed", "login", "javascript", "global"] {
                let f = try Fixture("child-scope-\(event)-\(reason)-\(mode)", arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
                let scope = event == "arrive" ? "Arrive" : "Leave"
                let field = "automationBlocked\(mode == "opposite" ? (scope == "Arrive" ? "Leave" : "Arrive") : scope)Reason"
                let code = mode == "login" ? 21 : (mode == "javascript" ? 20 : 25)
                let script = """
                #!/bin/bash
                printf '%s\\n' "$TIMECARD_EVENT" >> "${TIMECARD_STATE_PATH}.calls"
                /usr/bin/python3 - "$TIMECARD_STATE_PATH" <<'PY_CHILD'
                import json, sys
                p = sys.argv[1]
                s = json.load(open(p))
                if "\(mode)" != "absent": s["\(field)"] = "\(mode == "invalid" ? "other_reason" : reason)"
                if "\(mode)" == "stale": s["date"] = "2026-10-12"
                if "\(mode)" == "global": s["automationBlockedReason"] = "login_required"
                with open(p, "w") as h: json.dump(s, h)
                PY_CHILD
                \(mode == "killed" ? "kill -KILL \"$$\"" : "exit \(code)")
                """
                try script.write(to: f.commandURL, atomically: true, encoding: .utf8)
                if event == "leave" { f.at("18:00:00") }
                let scanner = f.scanner()
                if event == "arrive" { scanner.receive(f.event()) } else { scanner.evaluateDeparture() }
                let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: f.stateURL)) as! [String: Any]
                let scopedOnly = ["matching", "killed"].contains(mode)
                let expectedGlobal: String? = scopedOnly ? nil : (mode == "login" || mode == "global" ? "login_required" : (mode == "javascript" ? "chrome_javascript_disabled" : "page_contract_broken"))
                check(saved["automationBlockedReason"] as? String == expectedGlobal, "子命令 \(event) \(reason) \(mode) 全域保護")
                if mode != "absent" && mode != "stale" {
                    check(saved[field] as? String == (mode == "invalid" ? "other_reason" : reason), "saveState 合併 scoped reason")
                }
                f.now.addTimeInterval(300)
                if event == "arrive" { scanner.receive(f.event()); f.scanner().receive(f.event()) }
                else { scanner.evaluateDeparture(); f.scanner().evaluateDeparture() }
                check(f.calls() == 1, "子命令 scoped／global 同事件重啟不得重送 \(event) \(mode)")
            }
        }
    }
    for reason in ["login_required", "chrome_javascript_disabled", "page_contract_broken", "other_reason"] {
        for event in ["arrive", "leave"] {
            let f = try Fixture("global-\(reason)-\(event)", arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
            var data = try JSONSerialization.jsonObject(with: Data(contentsOf: f.stateURL)) as! [String: Any]
            data["automationBlockedReason"] = reason
            data["automationBlockedAt"] = "2026-10-13T01:00:00Z"
            data["lastArriveAttemptAt"] = "2026-10-13T01:00:00Z"
            data["automationBlockedArriveReason"] = "calendar_probe_error"
            try JSONSerialization.data(withJSONObject: data).write(to: f.stateURL)
            if event == "leave" { f.at("18:00:00"); f.scanner().evaluateDeparture() }
            else { f.scanner().receive(f.event()) }
            check(f.calls() == 0, "一般 global 不因唯一時戳或 scoped 欄位降級 \(reason) \(event)")
        }
    }
    // 明確未提交的可恢復錯誤：計數跨重建保留，最多三次，不擴成全域鎖。
    for event in ["arrive", "leave"] {
        let f = try Fixture("preclick-budget-\(event)", arrived: event == "leave", lastSeen: "2026-10-13T09:55:00Z")
        let script = """
        #!/bin/bash
        printf '%s\\n' "$TIMECARD_EVENT" >> "${TIMECARD_STATE_PATH}.calls"
        /usr/bin/python3 - "$TIMECARD_STATE_PATH" <<'PY_RETRY'
        import json, sys
        p=sys.argv[1];s=json.load(open(p));scope="\(event.capitalized)"
        s["automationBlocked"+scope+"Reason"]="home_tab_unavailable"
        field="preClickFailureCount"+scope;s[field]=s.get(field,0)+1
        with open(p,"w") as h: json.dump(s,h)
        PY_RETRY
        exit 25
        """
        try script.write(to: f.commandURL, atomically: true, encoding: .utf8)
        if event == "leave" { f.at("18:00:00") }
        for _ in 0..<5 {
            let scanner=f.scanner()
            if event == "arrive" { scanner.receive(f.event()) } else { scanner.evaluateDeparture() }
            f.now.addTimeInterval(300)
        }
        check(f.calls() == 3, "\(event) 點擊前失敗跨重建最多三次")
        check(try f.state().automationBlockedReason == nil, "\(event) 點擊前錯誤不得升級全域")
    }
    let recovery = try Fixture("preclick-recovery")
    var recoveryData = try JSONSerialization.jsonObject(with: Data(contentsOf: recovery.stateURL)) as! [String: Any]
    recoveryData["automationBlockedArriveReason"]="home_tab_unavailable"
    recoveryData["preClickFailureCountArrive"]=1
    try JSONSerialization.data(withJSONObject: recoveryData).write(to: recovery.stateURL)
    recovery.scanner().receive(recovery.event())
    recovery.now.addTimeInterval(300)
    recovery.scanner().receive(recovery.event())
    check(try recovery.calls() == 1 && recovery.state().didArrive, "環境恢復後一次成功；重啟不重打")
    for malformed in ["bad", true, -1] as [Any] {
        let f = try Fixture("invalid-retry-\(malformed)")
        var data = try JSONSerialization.jsonObject(with: Data(contentsOf: f.stateURL)) as! [String: Any]
        data["automationBlockedArriveReason"]="home_tab_unavailable"
        data["preClickFailureCountArrive"]=malformed
        data["punchOutcomeUnknownArrive"]=true
        try JSONSerialization.data(withJSONObject: data).write(to: f.stateURL)
        f.scanner().receive(f.event())
        check(try f.calls() == 0 && f.state().punchOutcomeUnknownArrive == true, "無效重試計數不清除unknown")
    }
    print("native failures=\(failures)")
} catch { print("測試執行錯誤：\(error)"); exit(2) }
exit(failures == 0 ? 0 : 1)
