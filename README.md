# 104 打卡輔助原型

本專案包含附近裝置偵測與 104 打卡流程，正式打卡使用目前 Chrome 的登入狀態與 AppleScript。

## 目標

- 主目標：偵測 `ExampleBeacon` 是否在 Mac mini 附近或同網路。
- 輔助目標：可選擇把 `範例使用者的 MacBook Air` 當成第二訊號。
- 每次偵測都寫入 `logs/presence.jsonl`，用來判斷訊號穩定度。

## 執行

```bash
cd <repo-root>
python3 scripts/probe_presence.py
```

連續觀察：

```bash
cd <repo-root>
python3 scripts/probe_presence.py --watch 30
```

## 原生 BLE 掃描

正式 App 使用固定程式簽章憑證，建置前以 `git config --local presence.signingIdentity <憑證的40位SHA-1>` 設定，或傳入 `PRESENCE_SIGNING_IDENTITY`。缺少可用身分即停止，不退回臨時簽章，避免每版內容雜湊改變造成重新授權。憑證及私鑰由本機鑰匙圈管理，不放進儲存庫；首次切換身分仍須完成 macOS 授權，之後須以不同版本驗證授權能否保留。

```bash
cd <repo-root>
swift run presence-native --seconds 30 --all
```

只看可能包含目標名稱的廣播：

```bash
cd <repo-root>
swift run presence-native --seconds 30 --target ExampleBeacon
```

第一次執行時，macOS 可能會要求允許終端機或執行檔使用 Bluetooth。

如果從 Codex/終端機啟動被 macOS TCC 擋下，改用 app bundle：

```bash
cd <repo-root>
bash scripts/build_presence_app.sh
open PresenceNative.app --args --seconds 60 --all --log logs/native_ble.jsonl
```

## 本機設定約定

兩個 `start_*_monitor.sh` 的目標依序採用非空的 `TARGET_BEACON_NAME`、`git config --local presence.targetName`，最後為 `ExampleBeacon`。`is_skip_date.sh` 依序採用非空的 `SKIP_DATES_PATH`、`presence.skipDatesPath`，最後為專案內的 `config/skip_dates.txt`。路徑含空白時請加引號；自訂相對路徑以呼叫時的工作目錄為準，建議設定絕對路徑。

八個 launch agent 安裝／移除入口的 label 前綴依序採用非空的 `PRESENCE_LAUNCH_LABEL_PREFIX`、`presence.launchLabelPrefix`，最後為 `com.example.104check`；label 與 plist 檔名使用同一前綴，安裝與移除時應使用相同設定。上述 Git 設定均從腳本所屬專案的本機設定讀取；無 repo、無設定或空值皆回退預設。

`probe_presence.py` 預設優先讀取專案內存在的 `config/devices.local.json`，否則讀取 `config/devices.example.json`；明確傳入 `--config` 可覆寫。`config/devices.local.json` 與 `config/skip_dates.local.txt` 均已忽略，不應放入 Git；後者須透過上述路徑設定指定才會使用。本機值請以 `git config --local presence.<名稱> <值>` 設定，不修改公開範例。

## 常駐判斷規則

簡化版規則：

- 工作日看到 `ExampleBeacon`，且 RSSI 強於門檻：當天上班事件觸發一次。
- 工作日 `19:10` 後，曾看過強訊號 `ExampleBeacon`，且連續 5 分鐘沒有強訊號：當天下班事件觸發一次。
- 本地狀態寫入 `logs/presence_state.json`，每日自動重置。

先用 mock 打卡腳本驗證事件：

```bash
cd <repo-root>
bash scripts/build_presence_app.sh
chmod +x scripts/mock_timecard.sh
open PresenceNative.app --args \
  --monitor \
  --target ExampleBeacon \
  --log <repo-root>/logs/native_ble.jsonl \
  --state <repo-root>/logs/presence_state.json \
  --arrive-command <repo-root>/scripts/mock_timecard.sh \
  --leave-command <repo-root>/scripts/mock_timecard.sh \
  --absence-minutes 5 \
  --checkout-start 19:10 \
  --present-rssi-threshold -60
```

## 104 打卡腳本

此腳本使用目前 Chrome 的登入狀態，不保存帳密。Chrome 需先開啟：

`檢視 > 開發人員 > 允許 Apple 事件的 JavaScript`

隔離回歸測試：`bash tests/test_operational_scripts.sh`。測試使用 mock 與暫存狀態，不會實際打卡；需 Node.js（內建測試工具，無套件依賴）及 Swift 工具鏈。

正式流程使用 Chrome AppleScript。打卡請求顯示「打卡中」時會等待；逾時或探針錯誤即停止，不重新整理或再次點擊。成功須由當日完整秒級歷程證明：所有舊紀錄保留、恰新增一筆不同時間，且落在點擊至觀測的時間窗；月曆摘要變動不算新增。

自動上班／下班每天各成功一次，以本機同日 `didArrive`／`didLeave` 完成旗標去重；使用者手動打過不會跳過本系統第一次自動事件。成功對帳後，完成旗標與解除結果不明保護同次原子寫入；重複偵測或重啟不再打，隔日重新計算。既有手動紀錄時，104 可保留首筆上班、只更新末筆下班，本次事件由 BLE 流程決定，仍須證明完整歷程真正新增一筆。

`TIMECARD_EXISTING_ONLY=true` 僅供禁止新增的唯讀驗證，不用於正式自動流程；此模式才會核對既有網站紀錄後跳過，讀不到即停止。

今日尚無時間時，必須有可見且日期吻合的今日明細明示「本日無打卡資料」才放行；明細關閉或資料未載入會停止。只有明確「打卡成功」回應才允許重載月曆；其他情況採唯讀回查，無法確認就保留結果不明狀態。

既有紀錄日同樣需要可見的完整今日明細。重載後明細消失、跨台北午夜、時鐘偏差或事件欄位無法對應時保留結果不明，不重送；手動入口只接受可唯一對應到上班或下班欄位的新增。秒級 DOM 證據無法區分另一來源恰在同一時間窗新增同類打卡，本流程沒有伺服器請求識別碼可作更強的歸因。

手動測試：

```bash
cd <repo-root>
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

如果 `TIMECARD_REPORT_BIN` 不存在、執行失敗或逾時，104check 會寫入 `logs/timecard_notify.jsonl` 並嘗試有界的本機通知。報告預設等候30秒，TERM寬限與最後讀取共3秒，本機通知最多再等5秒；整段子程序等待至多為設定秒數加8秒，另加啟動、檔案記錄與排程成本。通知失敗不會改寫打卡結果。

逾時會回收原通知程序群組；脫離群組的子程序不保證已終止，會留下 `escaped_descendants_unverified` 診斷，但不再無限等待其 pipe。

## 正式流程

上班：

1. 用 `PresenceNative.app` 偵測 `ExampleBeacon`。
2. 當 `ExampleBeacon` RSSI 強於 `-60`，視為到場。
3. 執行 `TIMECARD_EVENT=arrive bash scripts/punch_104_chrome.sh`。
4. 打卡結果交給 new clawd 回報。
5. 上班打卡完成後，不持續掃描。

完成判定：

- 只看到 `command_started` 不算完成。
- `PresenceNative` 會等待打卡腳本結束；腳本 exit code 為 `0` 才會把當天狀態標記為完成。
- `scripts/punch_104_chrome.sh` 無論成功或失敗都必須寫入 `logs/104_punch.jsonl`，並呼叫通知腳本。
- 成功必須在打卡後 20 秒內，從今天的 104 出勤列核對到正式時間相對穩定基準已有變化。若確認框或正式時間未能完成核對，一律標記為 `punch_outcome_unknown` 並停止自動重試；流程不會再執行第二次或實體滑鼠點擊。
- `logs/104_punch.jsonl` 的 `verification=ui_confirmation_only` 只代表 UI 層確認；在 authoritative verification 卡完成前，不宣稱已由伺服器端重查。

104 登入狀態預檢：

```bash
cd <repo-root>
bash scripts/install_session_check_launch_agent.sh
```

這會在平日 `09:05` 與 `17:50` 檢查 Chrome 內的 104 session 是否還活著、打卡按鈕是否可見。預檢不會按打卡；若 session 過期或頁面異常，會提前回報並寫入 `logs/104_session_check.jsonl`。

手動啟動上班偵測：

```bash
bash scripts/start_arrive_monitor.sh
```

`start_arrive_monitor.sh` 只啟動上班偵測：偵測到到場並完成上班打卡後會停止，不會一路監控到下班。

上班偵測預設只在 `09:00` 到 `10:00` 之間有效。`09:00` 後只要看到 `ExampleBeacon` 就會嘗試上班打卡，不再要求 RSSI 強於門檻；若到 `10:00` 仍未偵測到，當天上班偵測會停止，直到下班時段才再由 guard 補開下班偵測。

若 Chrome 關閉「允許 Apple 事件的 JavaScript」，通知會直接顯示「Chrome 壞掉」；若 104 session 失效，通知會顯示「104 登入失效」。這兩種錯誤都會立即停止 monitor 並寫入當日 blocked state，guard 不會重複拉起或洗通知。人工修復後執行：

若搬移專案或重新簽署 `PresenceNative.app` 後出現 `native_click_access=denied`，先重新請求 macOS 原生點擊權限：

```bash
PresenceNative.app/Contents/MacOS/presence-native --request-click-access
```

系統授權後再清除當日 blocked state。

若確認框或今天的正式打卡時間未能在 20 秒內完成核對，流程會回報 `punch_outcome_unknown` 並停止，不會再次點擊。若頁面已登入但找不到打卡控制項，會回報「104 頁面異常」並停止。

```bash
bash scripts/clear_timecard_block.sh
```

guard 會在下一次巡檢恢復符合時段的 monitor。

下班：

```bash
bash scripts/start_leave_monitor.sh
```

下班偵測會：

- 標記今天已完成上班，避免重複觸發 arrive。
- 從 `19:10` 起監控 `ExampleBeacon`。
- 若連續 `5` 分鐘沒有強訊號，觸發 `leave` 打卡。
- 打卡結果仍交給 new clawd 回報。

下班也使用同一套完成判定：打卡腳本成功結束後，才會標記 `didLeave=true` 並停止監測。

啟動入口只清理本專案執行檔、argv模式及出生身份可確認的相反模式 monitor；同模式、未知與其他 checkout 的程序會保留。送出TERM後須確認退出才算清理成功，查詢或終止失敗會阻擋後續啟動。macOS 裸PID的身份檢查與signal不是原子操作，仍有最後一刻重用的競態限制。

19:10 下班偵測由 macOS LaunchAgent 在平日自動啟動：

```bash
cd <repo-root>
bash scripts/install_leave_monitor_launch_agent.sh
```

這會安裝使用者層級的 `LaunchAgent`，在「你已登入 macOS 桌面」的前提下，平日 19:10 自動執行下班偵測。它不需要開著 Codex。

注意限制：

- 這不是 system daemon；如果電腦重開後你還沒登入桌面，agent 不會先跑。
- `punch_104_chrome.sh` 依賴 Chrome、Apple Events 與使用者 session；若 Chrome 沒有 104 分頁，會自動開 `https://pro.104.com.tw/psc2` 再嘗試打卡，但若被導到登入頁，只會回報需要登入。
- 若你需要「重開機後完全不用開 Codex，但登入後自動接手」，這套方式可以。
- 如果 Discord/new clawd 通知失敗，104check 會寫本地 `logs/timecard_notify.jsonl`，並嘗試顯示 macOS 本機通知；不會因通知失敗重打 104，避免重複點卡。

移除：

```bash
cd <repo-root>
bash scripts/uninstall_leave_monitor_launch_agent.sh
```

若要把早上的上班偵測也交給 macOS 排程，預設平日 `09:00` 啟動：

```bash
cd <repo-root>
bash scripts/install_arrive_monitor_launch_agent.sh
```

可在安裝時改時間：

```bash
cd <repo-root>
CHECKIN_HOUR=8 CHECKIN_MINUTE=45 bash scripts/install_arrive_monitor_launch_agent.sh
```

上班偵測會在偵測到到場後自動停止；若當天一直沒到場，會在 `10:00` 停止。可用 `ARRIVE_START` / `ARRIVE_CUTOFF` 調整有效窗口；可用 `RSSI_THRESHOLD` 覆蓋「只要看得到就算」的預設門檻。

如果你要防呆，不想只靠 `09:15` 與 `19:10` 那兩個單點觸發，請再安裝工作日守門員：

```bash
cd <repo-root>
bash scripts/install_workday_guard_launch_agent.sh
```

這個 guard 會在已登入的 macOS session 中每 5 分鐘巡檢一次。`09:00` 到 `10:00` 之間若尚未完成上班，會補拉上班偵測；`10:00` 後到下班前不再補打上班。19:10 後若尚未完成下班，會補拉下班偵測。每次巡檢也會執行 log 容量閘門；超過門檻時不啟動 monitor，若 monitor 已執行則立即停止並把原因寫入 `logs/workday_guard.log`。

### 選用原生 Chrome 首頁恢復

既有本機 `git config --local presence.chromeProfileName` 有設定時，guard 每輪會先執行 `scripts/ensure_chrome_home.py --report`。未設定時完全停用、不新增 log。這個接點獨立於週末、停打日期與當日打卡狀態；只恢復首頁，不登入、不執行網頁 JavaScript、不按打卡、不改 presence state，也不另裝 extension 或排程。補頁失敗仍繼續原本 guard。

Chrome 必須已執行。helper 只對 System Events 原生 AX 完整標題以精確 ` - Google Chrome - 設定檔名稱` 後綴挑出的目標視窗，與 Chrome 一般視窗的網站標題關聯；允許網站標題後的原生 ` - 屬於「群組名」群組` 裝飾。每個目標 AX 視窗必須唯一對上 Chrome 視窗，且 active tab title 與 window name 相同（僅允許已觀測的 window name ` 🔊`，以及 AX 標題的 ` - 高記憶體用量 - 整數 MB` 裝飾；未知裝飾、其他語言／單位與 canonical title 跨設定檔碰撞仍停止）；目標標題跨視窗重名或關聯不明即停止；active/window title 真不一致時，window name 仍參與碰撞檢查，不能被排除後讓其他設定檔的同名窗獲選。其他設定檔的群組、重名新分頁或無痕視窗不會阻擋已可辨識的目標。指定設定檔沒有視窗時，只能精確選取原生「設定檔」或 `Profiles` 選單的同名項目，並重新驗證。這條路徑可能短暫把 Chrome 切到前景，完成或一般錯誤時恢復原前景 app。

指定設定檔任何分頁已有 HTTPS `pro.104.com.tw/psc2`（可有尾斜線、查詢參數只含一個或重複同值 `m=b`）或 `bsignin.104.com.tw` 就不新增；其他設定檔的分頁不算。建立前重新檢查，最多新增一頁。建立後再核對；若同時出現另一個符合條件的首頁，只以本輪 created reference 與字串相容的 tab ID，回收自己新建、ID 未曾出現在原頁且 URL 仍精確為本輪 `https://pro.104.com.tw/psc2` 的頁面。保留手動頁、原有頁及其他頁；新頁導航目的地改變（含導向登入頁）、URL／identity 讀取不明時也保留，不以 loading 狀態猜測。只還原本輪操作的 target active index，不重設 foreign 視窗的 active index；原前景為 Chrome 時，切 profile 後按原 window ID 還原該視窗到前方。

helper 只取既有 `logs/.punch_104.lock` 的 mkdir 鎖並以獨占建立的 PID 檔寫入自身 PID；鎖已存在一律略過，不清 stale／foreign 鎖。若 PID 寫入因 ENOSPC 等錯誤中斷，只有原自建目錄 identity 仍相同時才清理無 PID 的空目錄；寫入未完成的空／部分 PID 還須符合自建檔案 inode 與預期 PID 前綴才清理；已完成寫入則必須仍為完整自身 PID。目錄／PID inode 被換掉或內容為 foreign 時保留。建立前呼叫既有 `cleanup_logs.sh` dry-run 容量閘門，不帶 `--delete`。所有子命令各有 20 秒上限，每輪最多 inspect／ensure 兩個 native 子命令；timeout／TERM 會先終止並回收自己的 native 子程序，再只釋放自己仍持有的鎖。強制終止 native 時無法保證 JXA 的 UI 還原 finally 已執行；下一輪會重新檢查分頁，避免盲目重建。

現場只讀檢查（不取鎖、不開頁、不切 profile）：

```bash
cd <repo-root>
python3 -B scripts/ensure_chrome_home.py --inspect
python3 -B scripts/ensure_chrome_home.py --profile 測試工作 --inspect
```

`--profile` 只覆寫該次呼叫，不讀寫 git config；可在本機 opt-in 尚未啟用前先做指定 profile 的檢查與手動 no-op 驗證。不帶此參數才採用 git local 設定。部分安裝缺 helper 時，guard 略過此接點，保留原行為。

一般執行時 existing／closed／busy 保持安靜，建立成功及具體錯誤才有短輸出。guard 使用 `--report`，在既有 `workday_guard.log` 留一筆 `chrome_home existing`、`created`、`busy`、`chrome_closed`、`profile_unavailable` 或具體錯誤；此接點沿用既有 log 容量上限，不另存 state／log。

離線測試已接入 `tests/test_operational_scripts.sh`；亦可單獨執行：

```bash
python3 -B -m unittest discover -s tests -p 'test_ensure_chrome_home.py' -v
node tests/test_ensure_chrome_home.cjs
```

測試以真正 helper 入口攔截外部命令，並用 mock `Application` 執行原始 JXA；timeout／TERM 另以自建子程序驗證先回收後解鎖。這些結果不代表實機 TCC／AX／選單已驗收；正式啟用前仍需在既有 launchd guard 的實際環境驗證已頁 no-op、受控缺頁恢復、防重複與自然週期紀錄。

單日請假 / 停打：

```bash
config/skip_dates.txt
```

此檔每行一個 `YYYY-MM-DD reason`。列在裡面的日期，session check、上班偵測、下班偵測與工作日 guard 都會跳過，不會啟動 PresenceNative，也不會打 104。

移除：

```bash
cd <repo-root>
bash scripts/uninstall_workday_guard_launch_agent.sh
```

移除：

```bash
cd <repo-root>
bash scripts/uninstall_arrive_monitor_launch_agent.sh
```

## 判斷原則

- `ExampleBeacon` 是主要依據。
- MacBook Air 只能當輔助訊號，避免 MacBook 留在公司時誤判本人也在。
- 偵測穩定前，不接自動打卡。

## Log 清掃

raw RSSI / 測試 log 只用於短期驗證，不作長期保存。清掃腳本預設只列出會刪除的檔案：

```bash
cd <repo-root>
bash scripts/cleanup_logs.sh
```

確認後再刪除超過 7 天的 log：

```bash
cd <repo-root>
bash scripts/cleanup_logs.sh --delete
```

調整保留天數：

```bash
cd <repo-root>
RETENTION_DAYS=3 bash scripts/cleanup_logs.sh --delete
```

active log 預設超過 20 MiB 時會先列為 rotation candidate；`--delete` 模式會先移到 `logs/archive/`，再依 retention 清除舊 archive。可調整大小門檻：

```bash
MAX_LOG_BYTES=10485760 bash scripts/cleanup_logs.sh --delete
```

容量閘門預設同時限制 `logs/` 總量 100 MiB、檔案數 100。內建卷使用 ai-core 既有原生容量感測，保留量為 `max(20 GiB, 10%)`；量測失敗也會拒絕。dry-run 偵測到任一超限時回傳 exit 2；工作日 guard 每 5 分鐘使用同一判定。`MIN_FREE_PERCENT` 只能提高，不可低於 10。

## Log Freshness 匯出

ai-core / Office Hub 接 104check 狀態時，只讀既有 log freshness，不觸發打卡、通知或 launchd 變更：

```bash
cd <repo-root>
scripts/export_log_freshness.py
```

輸出會寫到 `.work/log-freshness-exporter/summary.json`。若任何必要 log 缺失或過期，summary 會列出 `blockers` 並回傳非 0。

公開資料處理、環境依賴與目前缺頁限制見 [公開來源說明](docs/publication.md)。
