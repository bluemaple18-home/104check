# 104 月曆延遲核對與事件防重送修復

- 目標：修正月曆 reload 後資料非同步延遲導致 `calendarTimes: []` 的誤判；修正 Swift 儲存 `AgentState` 時刪除 shell 寫入的 `punchOutcomeUnknownArrive/Leave` 欄位。
- 已知證據：2026-08-27 三次 arrive 嘗試的本機 log 均曾回報月曆未新增；人工 reload 後等待 5 秒可見 `09:27 09:51`。`logs/presence_state.json` 最終未保留 unknown 欄位，且 `AgentState` 目前未宣告這些欄位。
- 假說：若非同步延遲是原因，讓 calendar reconciliation 在同一次 reload 後以有限次 polling 等待非空且相對 baseline 有變化，synthetic 延遲 fixture 應由 RED 轉 GREEN；若 Swift encode 覆蓋是原因，讓 `AgentState` 持有事件 unknown 欄位後，save/load round-trip 測試應保留它們並阻止同事件再次嘗試。
- 可改：`scripts/punch_104_chrome.sh`、`Sources/PresenceNative/main.swift`、`tests/test_punch_failure_control.sh`、`tests/test_session_failure_control.sh`、必要的既有 task history/evidence。禁止正式 104 打卡、launchd/排程變更、push/merge、無關重構；保留目前工作區既有未提交差異。
- 驗收：先建立並實跑一個能抓到延遲月曆資料的 RED；minimal fix 後跑 `bash tests/test_punch_failure_control.sh`、`bash tests/test_session_failure_control.sh`、`bash tests/test_operational_scripts.sh`、shell syntax、Swift build/相關測試、`git diff --check`，並確認無 `[DBG-` 殘留。回報根因、diff、測試證據，不操作正式 104。

## 執行紀錄

👉 [假設與目標確認] 目標：在同一次 reload 後等待有限次月曆資料輪詢，並保留同事件 unknown state；邊界：僅 synthetic fixture、shell 與 native state；驗收：延遲 fixture 先 RED 再 GREEN，且 state round-trip 不遺失欄位。

- RED：`bash tests/test_punch_failure_control.sh` 在 `calendar_delayed` fixture 以 exit 24 失敗；第一次 reload 回傳 `calendarTimes: []`，第 2 次讀取才有 `09:27`，證實單次核對會誤判。
- RED：`bash tests/test_session_failure_control.sh` 的 native state fixture 因 `AgentState` 沒有 `recordPunchOutcomeUnknown` 而失敗；這對應 shell 在 `runCommand` 期間寫檔後，Swift 仍以舊記憶體 state 存回磁碟的覆蓋風險。
- GREEN：延遲 fixture 在第一次空月曆後第 2 次 probe 取得新時間；native state fixture 會在 exit 24 對應分支標記 arrive/leave unknown，編碼後仍保留兩組欄位與時間戳。

👉 [假設與目標確認] 目標：將核對收斂為今天出勤列，且點擊前先取得穩定基準；邊界：只改 synthetic fixture 與核對流程；驗收：舊時間延遲出現時不點擊且 fail closed，點擊後新增今天列時間才成功。

- RED：`baseline_delayed_old` 在舊流程會先點擊，再把晚到的既有 `09:27` 當作新增；測試要求 exit 25、零 action，實際失敗並缺少 baseline block。
- GREEN：點擊前需要今天列連續兩次可解析且一致；延遲基準 fixture exit 25 且沒有 action，post-click 延遲新時間與「第一筆＋最新一筆」替換 fixture 都只在今天列變化後成功。

## 最終驗收

- 點擊後每秒核對一次、最多 20 次；只有今天的 104 正式時間相對點擊前穩定 baseline 發生變化，才判定成功。
- 20 秒逾時一律回報 `punch_outcome_unknown`、停止同事件自動重送，且不執行第二次或實體滑鼠點擊。
- `bash tests/test_punch_failure_control.sh`、`bash tests/test_session_failure_control.sh`、`bash tests/test_operational_scripts.sh` 全數通過；shell syntax、`git diff --check`、app codesign 驗證通過，且無 `[DBG-` 殘留。
- 獨立 P0／P1 re-review 通過。
- 2026-08-28 Owner 另行明確授權本次修復執行 commit 與 push。
