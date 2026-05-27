# 104 打卡輔助原型

目前階段只做「附近裝置偵測」，不會登入 104、不會打卡。

## 目標

- 主目標：偵測 `ExampleBeacon` 是否在 Mac mini 附近或同網路。
- 輔助目標：可選擇把 `範例使用者的 MacBook Air` 當成第二訊號。
- 每次偵測都寫入 `logs/presence.jsonl`，用來判斷訊號穩定度。

## 執行

```bash
cd <repo-root>/timecard-agent
python3 scripts/probe_presence.py
```

連續觀察：

```bash
cd <repo-root>/timecard-agent
python3 scripts/probe_presence.py --watch 30
```

## 原生 BLE 掃描

```bash
cd <repo-root>/timecard-agent
swift run presence-native --seconds 30 --all
```

只看可能包含目標名稱的廣播：

```bash
cd <repo-root>/timecard-agent
swift run presence-native --seconds 30 --target ExampleBeacon
```

第一次執行時，macOS 可能會要求允許終端機或執行檔使用 Bluetooth。

如果從 Codex/終端機啟動被 macOS TCC 擋下，改用 app bundle：

```bash
cd <repo-root>/timecard-agent
bash scripts/build_presence_app.sh
open PresenceNative.app --args --seconds 60 --all --log logs/native_ble.jsonl
```

## 常駐判斷規則

簡化版規則：

- 工作日看到 `ExampleBeacon`，且 RSSI 強於門檻：當天上班事件觸發一次。
- 工作日 `18:00` 後，曾看過強訊號 `ExampleBeacon`，且連續 10 分鐘沒有強訊號：當天下班事件觸發一次。
- 本地狀態寫入 `logs/presence_state.json`，每日自動重置。

先用 mock 打卡腳本驗證事件：

```bash
cd <repo-root>/timecard-agent
bash scripts/build_presence_app.sh
chmod +x scripts/mock_timecard.sh
open PresenceNative.app --args \
  --monitor \
  --target ExampleBeacon \
  --log <repo-root>/timecard-agent/logs/native_ble.jsonl \
  --state <repo-root>/timecard-agent/logs/presence_state.json \
  --arrive-command <repo-root>/timecard-agent/scripts/mock_timecard.sh \
  --leave-command <repo-root>/timecard-agent/scripts/mock_timecard.sh \
  --absence-minutes 10 \
  --checkout-start 18:00 \
  --present-rssi-threshold -60
```

## 104 打卡腳本

此腳本使用目前 Chrome 的登入狀態，不保存帳密。Chrome 需先開啟：

`檢視 > 開發人員 > 允許 Apple 事件的 JavaScript`

手動測試：

```bash
cd <repo-root>/timecard-agent
TIMECARD_EVENT=manual bash scripts/punch_104_chrome.sh
```

打卡腳本會在成功或失敗後上報事件給 new clawd，由 new clawd 負責頻道映射、傳送、queue、retry 與 receipt。104check 不維護 Discord、Gateway 或 channel target 細節。

```bash
TIMECARD_EVENT=manual \
bash scripts/punch_104_chrome.sh
```

104check 端固定呼叫：

```bash
NEWCLAWD_DIR="${NEWCLAWD_DIR:-$HOME/new clawd}"
TIMECARD_REPORT_BIN="${TIMECARD_REPORT_BIN:-$NEWCLAWD_DIR/scripts/send_timecard_report.sh}"

"$TIMECARD_REPORT_BIN" \
  --source 104check \
  --event "$EVENT" \
  --status "$STATUS" \
  --time "$ISO_TIME" \
  --reason "$REASON" \
  --detail "$DETAIL"
```

如果 `TIMECARD_REPORT_BIN` 不存在或執行失敗，104check 只寫本地 fallback log：`logs/timecard_notify.jsonl`。通知失敗不會改寫打卡結果。

## 正式流程

上班：

1. 用 `PresenceNative.app` 偵測 `ExampleBeacon`。
2. 當 `ExampleBeacon` RSSI 強於 `-60`，視為到場。
3. 執行 `TIMECARD_EVENT=arrive bash scripts/punch_104_chrome.sh`。
4. 打卡結果交給 new clawd 回報。
5. 上班打卡完成後，不持續掃描。

下班：

```bash
bash scripts/start_leave_monitor.sh
```

下班偵測會：

- 標記今天已完成上班，避免重複觸發 arrive。
- 從 `18:00` 起監控 `ExampleBeacon`。
- 若連續 `10` 分鐘沒有強訊號，觸發 `leave` 打卡。
- 打卡結果仍交給 new clawd 回報。

目前 18:00 下班偵測由 Codex app automation 啟動，任務名稱：`104check 18:00 下班偵測`。

若要改成不依賴 Codex、由 macOS 自己在平日 18:00 啟動：

```bash
cd <repo-root>
bash scripts/install_leave_monitor_launch_agent.sh
```

這會安裝使用者層級的 `LaunchAgent`，在「你已登入 macOS 桌面」的前提下，平日 18:00 自動執行下班偵測。它不需要開著 Codex。

注意限制：

- 這不是 system daemon；如果電腦重開後你還沒登入桌面，agent 不會先跑。
- `punch_104_chrome.sh` 依賴 Chrome、Apple Events 與使用者 session，所以「未登入桌面就自動打卡」不適合用目前這條路。
- 若你需要「重開機後完全不用開 Codex，但登入後自動接手」，這套方式可以。

移除：

```bash
cd <repo-root>
bash scripts/uninstall_leave_monitor_launch_agent.sh
```

## 判斷原則

- `ExampleBeacon` 是主要依據。
- MacBook Air 只能當輔助訊號，避免 MacBook 留在公司時誤判本人也在。
- 偵測穩定前，不接自動打卡。

## Log 清掃

raw RSSI / 測試 log 只用於短期驗證，不作長期保存。清掃腳本預設只列出會刪除的檔案：

```bash
cd <repo-root>/timecard-agent
bash scripts/cleanup_logs.sh
```

確認後再刪除超過 7 天的 log：

```bash
cd <repo-root>/timecard-agent
bash scripts/cleanup_logs.sh --delete
```

調整保留天數：

```bash
cd <repo-root>/timecard-agent
RETENTION_DAYS=3 bash scripts/cleanup_logs.sh --delete
```
