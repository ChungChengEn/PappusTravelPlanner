# Pappus 共編行程 · Shared trips

這個分支包含 Flutter 客戶端和一個需自行架設的 Python 服務。一般行程維持離線操作。共編是另一份由旅伴一起改的行程，只有開啟共編畫面時才會自動查詢更新。

## 第一次使用

1. 主揪在一趟一般旅行的「⋯」選單點 **建立共編行程**（Start a shared plan），輸入信任的伺服器網址、自己的暱稱與伺服器建立金鑰。逐項確認勾選的天次、站名、預計開始時間和地點文字，最後按下建立。此後請從首頁 **共編行程** 重新開啟，重複建立會產生不同的房間。
2. **將個人存取連結私下存進密碼管理器**。每位旅伴各有一條，持有人可以代表該成員。重啟 App 或切換資料庫後需靠它回來。主揪若遺失，服務沒有帳號找回機制。伺服器建立金鑰只能新建，無法代替個人連結。
3. 主揪在共編頁選 **邀請旅伴**，選「可檢視」或「可編輯」，再分享該張 QR Code 或複製邀請連結。每人一張，24 小時內限用一次。請勿分享個人存取連結或建立金鑰。
4. 旅伴在首頁選 **共編行程**（Shared trips），貼上完整邀請連結，確認伺服器網址後輸入暱稱加入。掃碼後可從系統瀏覽器複製完整網址，保留井字號和後面的內容。請使用此分支的 App。上游發行版尚未包含這個功能。
5. 點選景點可以改時間、地點和天次，右方選單可在同一天內排序或刪除。主揪在「成員」中能調整權限或移除旅伴。檢視者可另存本機副本，無法修改共享內容。編輯者和檢視者可退出，主揪可刪除整份共編行程。
6. 要帶著行程離線使用，選 **另存本機副本** 並指定第一天。原始旅行、共享版本和另存副本三者獨立。副本按順序建立一般地點，交通段保留為文字，票券群組、備案結構、行程費用與原始檔案不會跟著建立。

## 在 Mac 上先用兩個瀏覽器測試

若已下載這個分支的 GitHub Actions 建置產物 `pappus-shared-web`，解壓縮後在含 index.html 的目錄執行 `python3 -m http.server 7357 --bind 127.0.0.1` 即可取代第二個終端機的 Flutter 建置步驟。第一個終端機仍需啟動下方共編服務。網頁測試版使用獨立的瀏覽器資料庫。

需要 Python 3.11 以上和專案要求的 Flutter SDK。兩個終端機都從此分支根目錄開始。第一個終端機執行下列指令。建立金鑰只供主揪使用，請私下保存，正式環境應從伺服器的秘密管理工具載入。

```bash
export PAPPUS_CREATE_KEY="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
export PAPPUS_ORIGINS="http://127.0.0.1:7357"
printf '%s\n' "$PAPPUS_CREATE_KEY"
python3 server/collab.py
```

第二個終端機執行下列指令。

```bash
flutter pub get
flutter run -d web-server --web-hostname=127.0.0.1 --web-port=7357
```

在一般和無痕視窗各開啟 `http://127.0.0.1:7357`，主揪的伺服器填 `http://127.0.0.1:8787`。第一個視窗建立行程，第二個視窗貼邀請連結。可先用檢視者加入，再由主揪升為編輯者。修改集合時間後，另一視窗移到前景應在下一次輪詢看到變更。移除成員後，舊連結不得再取得行程。請用虛構行程測試。

### 跨裝置使用

- 兩台裝置都要能存取同一個受信任的 HTTPS 來源，例如 `https://trips.example.org`。手機上的 127.0.0.1 指向手機自己。每個裝置使用自己的個人連結。
- Python 服務只監聽伺服器本機 `127.0.0.1:8787`，用 `--port` 改埠。以獨立 HTTPS 網址反向代理到這個埠，轉送根路徑、`/v1/`、Authorization、Origin 和 OPTIONS，避免重新導向。限制請求速率、大小及連線數，避免記錄標頭、本文或私密連結。請勿直接對外暴露 Python 測試伺服器。
- Web 版將允許的 Pappus 前端來源完整列入 `PAPPUS_ORIGINS`，多個來源以逗號分隔，不加結尾斜線。例如 `https://planner.example.org`。沒有設定時不接受帶有 Origin 的跨站請求。App 不內建第三方共編伺服器。
- SQLite 預設在 `~/.pappus/collab.sqlite`，可用 `--db` 改位置。限服務帳號讀寫，使用磁碟加密並設定備份保留期限。可停止程序再備份資料庫。刪除線上行程不會刪除既有備份或旅伴另存的本機副本。

## 資料與同步規則

- **傳送範圍**　伺服器只收到旅程標題、成員暱稱、角色、相對天次、排序、勾選站名、預計開始時刻和地點文字，另有管理所需 ID、版本與憑證摘要。日程只展開已選方案。未勾選項目、私人備註、實際時間、經緯度欄位、GPS 路徑、相片、附檔及帳本不會由資料庫自動帶入。曾在站名或地點填入電話、地址、訂單編號者，請先取消勾選或修改文字。
- **信任範圍**　服務管理者看得到共享內容和網路位址。傳輸使用 HTTPS，沒有端對端加密。伺服器只保存憑證的摘要。用戶端將連線捷徑放在記憶體。複製連結會進入系統剪貼簿，掃碼可能留在瀏覽器歷史。移除成員會阻擋後續讀寫，無法遠端收回已下載的內容。
- **衝突**　前景共編頁每 4 秒查詢版本，亦可手動重新整理。沒有更新時回傳 204。伺服器在同一筆 SQLite 交易內檢查成員權限和整趟共編行程的版本。兩人基於同一版本送出修改時，只接受先成功的一筆。另一筆收到 409、更新畫面並提示重新確認，避免無聲覆蓋。即使兩人編輯不同站，也可能需要重試。未成功的站點表單文字留在當前畫面，可選取複製。連線中斷時先確認伺服器的最新狀態，沒有背景重播佇列。
- **限制**　每趟上限 100 位成員、1,000 站、天次 1 至 3650，請求上限 2 MiB。不含推播、公開旅程發佈、掃碼相機、共用帳本或即時游標。建立或加入的回應若在傳輸中遺失，可能已建立行程或消耗邀請。加入者可請主揪移除多餘帳號再重新邀請。

## Verification

```bash
python3 -B -m unittest discover -s server -v
dart run tool/check_collaboration.dart
flutter analyze
TZ=Europe/Berlin flutter test test/collaboration_api_test.dart test/plan_snapshot_test.dart test/collaboration_screen_test.dart test/trip_flow_test.dart
```

The HTTP tests use local socket pairs and temporary databases. They exercise the actual handler and concurrent transactions without opening a public port. The Dart tests cover the request format, a simulated UI, and conversion to and from the local itinerary. For a device check, run the two-window exercise above and verify that role downgrades and stale saves do not modify the plan.
