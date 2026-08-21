---
id: PUNCH-EVENT-ISOLATION-20260821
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

# 打卡誤報事件解耦

## Root question

如何讓 `punch_outcome_unknown` 只停止當次上班或下班事件，不再寫成全日共用阻擋，並保留真正環境故障的全域 fail-closed 行為？

## 已知事實

- 2026-08-18 至 2026-08-20 的上班紀錄已實際入帳，但本機因確認框未被觀察到而回報 `punch_outcome_unknown`。
- `punch_outcome_unknown` 目前會進入共用 `automationBlockedReason`。
- `ensure_workday_monitor.sh` 看到共用阻擋後會跳過整天後續事件，造成上班誤報連帶阻止下班監控。

## 目標與成功準則

- SC-1：上班的 `punch_outcome_unknown` 不得阻止同日下班監控啟動。
- SC-2：下班的 `punch_outcome_unknown` 不得回寫成全域自動化阻擋。
- SC-3：同一事件進入結果不明後不得自動重複送出打卡。
- SC-4：登入失效、Chrome JavaScript 停用、頁面契約失效等硬故障仍維持全域阻擋。
- SC-5：全程只跑 synthetic fixture／測試，不觸發 104 正式打卡。

## 實作切片

### SLICE-EVENT-STATE

- traces_to: SC-1, SC-2, SC-3, SC-4
- dependencies: none
- frontier: true
- 作法：先新增能重現「上班結果不明導致下班被跳過」的 RED 測試，再以最小修改拆分事件狀態與全域阻擋。
- likely_files：`scripts/punch_104_chrome.sh`、`scripts/ensure_workday_monitor.sh`、`Sources/PresenceNative/main.swift`、`tests/` 內相關測試。
- verification：目標回歸測試由 RED 轉 GREEN；既有 failure-control 與 operational tests 全過。

### SLICE-ACCEPTANCE

- traces_to: SC-1, SC-2, SC-3, SC-4, SC-5
- dependencies: SLICE-EVENT-STATE
- frontier: false
- 作法：跑 shell syntax、受影響測試、`git diff --check`、debug marker 檢查；確認沒有正式打卡副作用。
- verification：所有命令 exit 0，差異只落在本卡 allowlist。

## Allowlist

- `scripts/punch_104_chrome.sh`
- `scripts/ensure_workday_monitor.sh`
- `Sources/PresenceNative/main.swift`
- `tests/test_punch_failure_control.sh`
- `tests/test_session_failure_control.sh`
- `tests/test_operational_scripts.sh`
- `tasks/PUNCH-EVENT-ISOLATION-20260821.md`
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
