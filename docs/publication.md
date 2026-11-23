# 公開來源與使用限制

本專案會使用Chrome既有登入狀態送出真實104打卡。使用者須自行設定裝置、固定簽章身分、macOS權限及工作時段。

公開來源以ExampleBeacon及合成UUID、manufacturer payload作為範例。所有公開祖先皆排除內部審查卡、原始操作輸出、私人休假日期及App產物，作者及提交者使用GitHub noreply。本機原始歷史及正式環境另外保留。

## 驗證

在macOS安裝Swift、Node及Python後執行 `bash tests/test_operational_scripts.sh`。測試使用隔離fixture及mock。正式App須用 `scripts/build_presence_app.sh` 自行建置並設定固定簽章。

容量保護依賴本機ai-core的 `scripts/host_capacity_sensor.py`，可透過AI_CORE_DIR指定位置。缺少感測器或量測失敗會停止，公開來源目前並非可獨立安裝的套件。

## 已知行為與限制

出勤首頁須先存在於Chrome。首頁缺失會有限重試三次，目前尚未實作自動開啟分頁。首頁缺失時，即使排程及手機偵測有觸發，打卡仍會停止。

當日已有手動紀錄時，首次自動到場／離場仍可追加一筆。對帳使用完整秒級歷程，保留所有原有紀錄與重複次數，再核對新增時間；既有紀錄替換不視為新增。登入、權限、結果不明與容量保護仍會停止流程。

來源測試與歷史審查結果只適用其固定版本。公開來源不附真實帳號、BLE實機紀錄或預簽章App，也不以測試成功宣稱日後每次正式打卡必定成功。
