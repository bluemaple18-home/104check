---
id: PUNCH-EVENT-ISOLATION-20260821-RETRY-1
status: ready
type: implementation
role: implementation
cycle: 0
chain_id: PUNCH-EVENT-ISOLATION-20260821
thickness: standard
risk: medium
model: gpt-5.6-terra
reasoning: medium
model_reason: 規格已固定，跨 shell 與 Swift 狀態控制但可由回歸測試完整約束。
---

# 打卡入帳核對與事件解耦（派工重試 1）

## 派工沿革

- 原卡在建立 task 前因簡介長度驗證終止；沒有形成 thread、worktree、程式修改或未保存成果。
- 本卡維持相同 chain、role、cycle 與工作範圍，只更換為下一個 `-RETRY-1` card ID。

## Root question

如何改用 104 月曆的實際入帳結果判定成功，避免確認框缺失造成誤報與重複點擊，同時讓 `punch_outcome_unknown` 只停止當次上班或下班事件，並保留真正環境故障的全域 fail-closed 行為？

## 已知事實

- 目前流程把確認框當成成功依據，沒有以 104 月曆的新增時間紀錄做最終核對。
- 2026-08-25 上班流程曾執行 DOM 與原生點擊，最後回報 `punch_outcome_unknown`；月曆重載後當日沒有上午入帳，屬真失敗。
- 2026-08-26 上班流程同樣回報 `punch_outcome_unknown`，但月曆重載後可見 09:25，屬確認框造成的假失敗。
- DOM 點擊後目前未先核對月曆，就會進入原生點擊備援，存在同一事件重複送出的風險。
- `punch_outcome_unknown` 目前會進入共用 `automationBlockedReason`。
- `ensure_workday_monitor.sh` 看到共用阻擋後會跳過整天後續事件，造成上班誤報連帶阻止下班監控。
- 目前 104 頁面可重現 `PSC2.js` 的 `ReferenceError: IM is not defined`；這是外部頁面異常證據，但不足以單獨證明 2026-08-25 未入帳的歷史根因。

## 目標與成功準則

- SC-1：成功判定以重載後的 104 月曆新增時間紀錄為準；確認框只能當輔助訊號，不能單獨決定成功或失敗。
- SC-2：DOM 點擊後必須先重載並核對月曆；只有入帳沒有變化時才能執行一次原生點擊備援。
- SC-3：原生點擊後再次重載並核對月曆；仍無新增才回報該事件 `punch_outcome_unknown`。
- SC-4：同一事件已入帳或進入結果不明後，不得再自動送出打卡。
- SC-5：上班的 `punch_outcome_unknown` 不得阻止同日下班監控啟動。
- SC-6：下班的 `punch_outcome_unknown` 不得回寫成全域自動化阻擋。
- SC-7：登入失效、Chrome JavaScript 停用、頁面契約失效等硬故障仍維持全域阻擋。
- SC-8：全程只跑 synthetic fixture／測試，不觸發 104 正式打卡。

## 實作切片

### SLICE-AUTHORITATIVE-RECONCILIATION

- traces_to: SC-1, SC-2, SC-3, SC-4
- dependencies: none
- frontier: true
- 作法：先新增 synthetic RED 測試，覆蓋「沒有確認框但月曆已新增仍算成功」、「DOM 後月曆已新增不得再做原生點擊」、「兩次核對均無新增才回報結果不明」，再以最小修改加入重載與入帳核對。
- likely_files：`scripts/punch_104_chrome.sh`、`scripts/ensure_workday_monitor.sh`、`Sources/PresenceNative/main.swift`、`tests/` 內相關測試。
- verification：目標回歸測試由 RED 轉 GREEN；既有 failure-control 與 operational tests 全過。

### SLICE-EVENT-STATE

- traces_to: SC-4, SC-5, SC-6, SC-7
- dependencies: SLICE-AUTHORITATIVE-RECONCILIATION
- frontier: false
- 作法：先新增能重現「上班結果不明導致下班被跳過」的 RED 測試，再以最小修改拆分事件狀態與全域阻擋；硬故障仍維持全域 fail-closed。
- likely_files：`scripts/punch_104_chrome.sh`、`scripts/ensure_workday_monitor.sh`、`Sources/PresenceNative/main.swift`、`tests/` 內相關測試。
- verification：目標回歸測試由 RED 轉 GREEN；上班事件結果不明不影響下班事件，且同事件不重送。

### SLICE-ACCEPTANCE

- traces_to: SC-1, SC-2, SC-3, SC-4, SC-5, SC-6, SC-7, SC-8
- dependencies: SLICE-EVENT-STATE
- frontier: false
- 作法：跑 shell syntax、受影響測試、`git diff --check`、debug marker 檢查；以 synthetic fixture 證明月曆入帳、備援順序與事件隔離，確認沒有正式打卡副作用。
- verification：所有命令 exit 0，差異只落在本卡 allowlist。

## Allowlist

- `scripts/punch_104_chrome.sh`
- `scripts/ensure_workday_monitor.sh`
- `Sources/PresenceNative/main.swift`
- `tests/test_punch_failure_control.sh`
- `tests/test_session_failure_control.sh`
- `tests/test_operational_scripts.sh`
- `tasks/PUNCH-EVENT-ISOLATION-20260821-RETRY-1.md`
- `.work/PUNCH-EVENT-ISOLATION-20260821/**`

## Forbidden scope

- 不執行正式上班或下班打卡。
- 不改 launchd 排程、登入資訊、macOS 權限或外部服務設定。
- 不整理或提交主工作區既有的 `PresenceNative.app`、`README.md`、`Sources/PresenceNative/main.swift` 未提交變更；若需要修改重疊檔案，先保留並區分既有差異。
- 可提交單一候選 commit 供主線驗收；不 push、不 merge。

## Evidence

- `.work/PUNCH-EVENT-ISOLATION-20260821/evidence/`

## 驗收命令

- `bash tests/test_punch_failure_control.sh`
- `bash tests/test_session_failure_control.sh`
- `bash tests/test_operational_scripts.sh`
- `bash -n scripts/punch_104_chrome.sh scripts/ensure_workday_monitor.sh`
- `git diff --check`
- `rg -n '\\[DBG-' scripts Sources tests`
