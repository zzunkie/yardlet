# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#系統需求)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | 繁體中文 | [Español](README.es.md) | [Deutsch](README.de.md) | [Français](README.fr.md) | [Português](README.pt-BR.md)

*若本譯文與最新內容有所落差，請以[英文 README](../../README.md)為準。*

**最輕量的程式代理桌面應用。**
Yardlet 是一款原生 macOS 代理式開發環境（ADE）與編碼代理多工工具，在同一個專案與任務視窗中並行執行你原本就在用的真實代理 CLI（Codex、Claude Code、OpenCode、Antigravity CLI 等）。每個代理都保留原有的迴圈、登入狀態與工作階段紀錄，預設不裝 hooks、不包 wrapper，也不會改動任何代理的設定檔（請見[預設關閉的選項](#預設關閉的選項)）。

```sh
brew install --cask zzunkie/tap/yardlet
```

[下載 Mac 版（Apple 晶片）](https://dl.yardlet.app/readme/arm64) · [Intel（.dmg）](https://dl.yardlet.app/readme/x86_64) · [官網（yardlet.app）](https://yardlet.app/zh-Hant/) · [發行版本](https://github.com/zzunkie/yardlet/releases/latest)

[![觀看 36 秒 Yardlet 展示（含音訊）](../images/demo-cover.jpg)](https://yardlet.app/zh-Hant/?demo=1)

Yardlet 以 Swift 與 SwiftUI 編寫，並非 Web View 套殼。首次啟動後的閒置記憶體為 53 MiB，十個任務同時串流輸出時為 214 MiB，不含各代理 CLI 本身的用量（於 2026 年 11 月在搭載 macOS 15.6 的 M1 Pro MacBook Pro 上以 Yardlet 0.11.10 量測）。它不會取代原有代理，也不會代理轉發你的帳號：它直接啟動你原本使用的 CLI，沿用你既有的登入狀態。

多數人最終都會需要一套自己的代理工作台。Yardlet 最初就是這樣寫出來的，為了每天同時操作多個代理與多個帳號，現在分享給還沒有順手工具的人。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Yardlet 中的 Codex 任務：左側為對話視窗，右側並列變更內容、pull request 檢查狀態、進度與設定" src="../images/main-light.png">
</picture>

## 功能介紹

- **一個視窗管理所有代理。** Codex、Claude Code、OpenCode、Cursor Agent、Antigravity CLI、Kimi Code、Grok Build、Kiro CLI、Pi 等共用相同的側邊欄、對話檢視、輸入列與核准卡片。控制項位置固定不變，選項與數值直接來自各代理本身。
- **工作階段留在代理原本的位置。** Codex 直接使用你平時的 `CODEX_HOME`，Claude Code 沿用自己的儲存目錄。在 Yardlet 開始的工作階段可在原應用程式或 CLI 中接續，反之亦然。Yardlet 只保留自己的索引、草稿與已讀狀態。
- **隨時可以停用。** 預設情況下，Yardlet 不會改動任何代理的設定檔，只在啟動時附上自己的工具。結束或移除 Yardlet 後，每個代理、登入狀態與工作階段都維持原樣，隨時可在原應用程式或 CLI 中繼續使用（請見[解除安裝](#解除安裝)）。
- **多帳號支援。** 同一供應商可加入多組帳號，啟動新任務時優先挑選尚有額度的帳號。Yardlet 會顯示各帳號的工作階段與每週額度，並依各代理在你 Mac 上留下的對話紀錄統計 token 用量，支援依日期、模型、專案與任務分類檢視（請見[Token 用量](../TOKEN_USAGE.md)）。
- **審查變更。** 對話旁直接提供上一輪的差異比對（diff）、檔案還原與分支對話（fork）、透過本機 `gh` 追蹤檢查狀態的 pull request 分頁、終端機與檔案面板。本機檔案預覽支援圖片（含動畫）、PDF 以及 macOS 支援的影片與音訊；影片與音訊預設為暫停狀態，離開預覽時自動停止，影片會配合面板大小縮放，不會強制放大。
- **所有代理共用的連結器。** Gmail、Google Calendar 與 Google Drive 透過 Yardlet 內建於你 Mac 上的 MCP 伺服器運作，GitHub、Slack 與數十種遠端 MCP 服務只需登入一次即可連結。連結器設定一次就能給所有代理使用，也可依個別任務關閉。
- **內建瀏覽器。** 內建 Chromium 面板，讓代理透過瀏覽器工具操作頁面，同時你也能即時觀看過程。
- **iOS 模擬器、Android 模擬器與 Android 實體裝置。** 側邊面板的模擬器分頁會即時顯示本機 Xcode 模擬器、Android SDK 模擬器或透過 adb 連線的實體手機畫面，並直接接收滑鼠點選、觸控板與鍵盤輸入，無須另開 Simulator.app 或模擬器視窗（請見[模擬器](../SIMULATOR.md)）。
- **個人代理。** 可在編碼任務旁直接與你既有的 ChatGPT dots 對話，支援草稿儲存與原生檔案預覽。帳號留在對應的 Codex 執行環境中，不需保持瀏覽器開啟（目前限制請見[個人代理](../PERSONAL_AGENTS.md)）。
- **排程任務與工作階段工具。** 支援在 Yardlet 開啟期間執行的排程任務；工作階段工具可讓一個任務讀取其他任務、傳送訊息或啟動新任務。
- **操作另一台 Mac 上的任務。** 在**設定 › 遠端**（Settings › Remote）透過連結與另一台 Mac 完成一次配對後，即可在獨立視窗中（**檔案 › 連線至 Mac…**／File › Connect to Mac…）透過區域網路、Tailscale 或端對端加密中繼伺服器追蹤並操作那台 Mac 上的任務。登入狀態與工作階段都留在實際執行任務的 Mac 上。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="審查任務變更：檔案的差異比對會在對話旁的面板中開啟" src="../images/review-light.png">
</picture>

## 預設關閉的選項

以下選項會超出 Yardlet 平時不介入的邊界，因此預設全部關閉，直到你主動開啟；關閉後即會還原對應變更。

- **在 Antigravity 任務中立即傳送（實驗性）**（**設定 › 一般**／Settings › General）：在 Antigravity 任務執行期間送出的訊息，會在它的下一個步驟送達。開啟期間，Yardlet 會在 `~/.gemini/config/plugins/` 下加入一個外掛資料夾，`agy` 在所有對話（包含 Yardlet 外部）都會讀取該資料夾；關閉此選項即移除該資料夾，單純刪除 Yardlet 不會自動清除它。
- **闔上螢幕蓋時維持任務運作**（**設定 › 一般**／Settings › General）：註冊一個以 root 權限執行的輔助程式，在任務執行期間即使闔上螢幕蓋也讓 Mac 保持喚醒（請見[權限](#權限)）。由於 macOS 在刪除應用程式後仍會保留其背景項目，移除 Yardlet 前請先關閉此選項。

## 系統需求

- macOS 15 或以上版本，支援 Apple 晶片或 Intel 處理器。Intel 版本剛推出，有其專屬限制（請見[已知限制](#已知限制)）。
- 至少已安裝並登入一個代理 CLI，例如 `codex` 或 `claude`。Yardlet 直接使用 CLI 自身的登入狀態，絕不會從其他應用程式複製憑證。
- Windows（Preview）：x64 PC 上的 Windows 11。
- Linux 主機（Preview）：x86_64 或 aarch64 的 Linux，需要 glibc 2.35 或更新版本、libcurl 與 SQLite。目前還沒有桌面 App，任務在 Mac App、Windows App 或手機 App 中操作。

## 安裝

下載經 Apple 公證的磁碟映像檔，適用 [Apple 晶片（M1 或以上）](https://dl.yardlet.app/readme/arm64) 或 [Intel Mac](https://dl.yardlet.app/readme/x86_64)（舊版與校驗碼請見 [Releases](https://github.com/zzunkie/yardlet/releases)）。開啟後將 Yardlet 拖曳至「應用程式」資料夾即可。也可以透過 [Homebrew](https://github.com/zzunkie/homebrew-tap) 安裝，它會自動挑選適合你 Mac 的版本：

```sh
brew install --cask zzunkie/tap/yardlet
```

無論採哪種方式安裝，Yardlet 之後都會自動更新（請見[更新](#更新)）。

`main` 分支可能領先最新正式版本，因此本儲存庫說明的部分功能可能尚未進入你安裝的版本。可從 **Yardlet › 關於 Yardlet**（Yardlet › About Yardlet）查看目前版本，並在 [Releases](https://github.com/zzunkie/yardlet/releases) 檢視各版本包含的項目。

若要從原始碼建置，請參閱[開發](#開發)。

### Windows（Preview）

從 [Releases](https://github.com/zzunkie/yardlet/releases/latest) 下載 `YardletApp-win-Setup.exe`。它不需要系統管理員權限，為目前的 Windows 使用者安裝 Yardlet，之後會自動更新。同一頁面上的 `YardletApp-win-Portable.zip` 無需安裝：請將其全部解壓縮到自己的資料夾，再開啟其中的 `Yardlet.exe`。它同樣會自動更新。Windows App 的功能以及與 Mac 的差異請見 [docs/WINDOWS_APP.md](../WINDOWS_APP.md)。

### Linux 主機（Preview）

在 Linux 上，Yardlet 以無畫面方式執行，目前還沒有桌面 App：`yardlet host` 會執行安裝在伺服器、虛擬機器或常開電腦上的代理 CLI，你在 Mac App、Windows App 或手機 App 中處理它的任務。它不需要 root，安裝在你自己的帳號下：

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` 讓主機以 systemd 使用者服務持續執行，`yardlet host pair` 會顯示用來配對裝置的 QR 碼與連結。更新、移除與其他指令請見 [docs/LINUX_HOST.md](../LINUX_HOST.md)。

### 更新

Yardlet 透過 [Sparkle](https://sparkle-project.org) 自動更新。它每天讀取一次 `https://yardlet.app/appcast.xml`（Intel 版本為 `appcast-x86_64.xml`，會更新至 Intel 版本）；若有新版本，會在背景下載並於結束 Yardlet 時安裝。選擇 **Yardlet › 檢查更新…**（Yardlet › Check for Updates…）可立即檢查並提供**安裝並重新啟動**（Install and Relaunch）。若當下有任務執行中，Yardlet 會詢問要等任務完成後再重新啟動（Restart When Tasks Finish）、立即安裝並重新啟動（Install and Restart，可接續的任務會在重新啟動後接續），或取消；等候期間 Yardlet 選單會顯示**等待更新**（Waiting to Update），點選**取消更新**（Cancel Update）則留待下次結束時安裝。關閉**設定 › 一般 › 自動檢查更新**（Settings › General › Automatically check for updates）後，除非你手動觸發，否則 Yardlet 不會發送任何更新檢查請求。

更新檔唯有同時以內建於 Yardlet 的發行金鑰與相同 Developer ID 簽署時才會安裝，且在開啟下載檔前便會先以發行金鑰驗證。Sparkle 將設定儲存在 Yardlet 自身的偏好設定中（鍵名以 `SU` 開頭），下載檔存放於 `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`。它不會安裝任何登入項目、啟動代理程式或系統輔助程式，安裝程式僅於實際套用更新時執行。

### 解除安裝

結束 Yardlet 並移至「垃圾桶」，或執行 `brew uninstall --cask zzunkie/tap/yardlet`。你的代理、登入狀態與工作階段皆不受影響。

若已開啟**設定 › 一般 › 闔上螢幕蓋時維持任務運作**（Settings › General › Keep tasks working with the lid closed），移除應用程式前請先關閉，因為 macOS 在刪除應用程式後仍會保留其背景項目。關閉後就不會留下任何背景元件，你也可以在**系統設定 › 一般 › 登入項目與延伸功能**中停用 Yardlet。若已開啟**在 Antigravity 任務中立即傳送（實驗性）**，也請一併關閉，以移除 `~/.gemini/config/plugins/` 中的外掛資料夾。若你在 Yardlet 中儲存了密碼，可先在**設定 › 密碼**（Settings › Passwords）點選**匯出**（Export）備份：可匯出為可供 Yardlet 重新匯入的加密備份，或供其他密碼管理器使用的 CSV 檔案（通行密鑰不會一併匯出）。

若要一併清除 Yardlet 自身的資料，請移除以下項目：

- `~/.yardlet`（任務清單、草稿、已讀狀態）與 `~/Library/Application Support/Yardlet`（瀏覽器設定檔、暫存更新檔）。執行 `brew uninstall --zap --cask zzunkie/tap/yardlet` 會連同 Yardlet 的快取與偏好設定一起移除這兩個資料夾。
- `~/Library/Logs/Yardlet`，內含「隱私權」一節所述的卡頓紀錄。
- 使用者快取資料夾中的 `Yardlet Agents`（`open "$(getconf DARWIN_USER_CACHE_DIR)"`），即執行代理時使用的輔助程式複本。
- 在「鑰匙圈存取」中，名稱以 `Yardlet` 開頭的項目（連結器登入憑證、手機遠端配對、密碼保險庫），以及若你本身未使用 Chromium 時的 `Chromium Safe Storage`。
- **系統設定 › 隱私權與安全性**中的 Yardlet 相關授權項目。

## 隱私權

Yardlet 不含任何追蹤分析功能：應用程式不收集也不傳送使用資料，沒有任何伺服器會收到你的工作內容。任務中繼資料、草稿與閱讀快取存放於 `~/.yardlet`；代理工作階段保留在各代理原本的儲存空間。

若你透過遠端功能配對了手機或另一台 Mac 且不在同一區域網路內，端對端加密訊息會經由位於 `relay.yardlet.app` 的 Yardlet 中繼伺服器轉送，中繼伺服器無法讀取內容，也不會儲存任何訊息（[relay/README.md](../../relay/README.md)）。Mac 同時也會嘗試連線至位於 `yardlet-relay-pages.pages.dev` 的同一中繼服務（通常距離較近），並採用先回應的那一條連線。連結器登入憑證儲存在 macOS 鑰匙圈中，連結器請求由你的 Mac 直接發送至對應服務。代理透過連結器讀到的資料，會以你的帳號傳送給該代理的供應商。

每日更新檢查會向 `yardlet.app` 請求 appcast，只在 user agent 中附上 Yardlet 與 Sparkle 的版本號，不傳送系統資訊；更新檔直接從 GitHub Releases 下載。Yardlet 伺服器僅匿名統計本來就會抵達伺服器的請求：中繼連線與推播次數、遠端登入與已註冊的 Mac 數量、依 Yardlet 版本與架構分類的更新檢查次數，以及透過 `dl.yardlet.app` 依連結與架構分類的下載次數。這些統計不含 IP 位址、裝置、帳號、房間或訊息內容（[relay/README.md](../../relay/README.md#what-is-counted)）。你在應用程式內填寫並送出的意見回饋，會以電子郵件私下傳送給 Yardlet 團隊，內容包含視窗中明確列出的資訊（應用程式版本與畫面；問題回報另含 macOS 版本、代理與錯誤碼）以及你選填的回覆信箱；中繼伺服器只負責轉寄，不保留複本也不記錄 IP 位址（[relay/README.md](../../relay/README.md#feedback)）。

當 Yardlet 主執行緒忙碌超過 250 ms 時，會將時間與堆疊（僅含函式名稱）寫入 `~/Library/Logs/Yardlet/hangs.log`，較早的紀錄輪替存放於 `hangs.1.log` 至 `hangs.4.log`，總容量限制在約 20 MB 內，絕不傳送至任何地方；執行 `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` 可於下次啟動起停用此紀錄。詳細內容請見[隱私權政策](https://yardlet.app/privacy.html)。

## 權限

Yardlet 未啟用應用程式沙盒（sandbox）。它啟動的代理以你的使用者身分執行，與在終端機中直接執行相同，並遵循各代理原有的核准與沙盒設定。Yardlet 只在對應功能需要時請求下列權限，首次使用時由 macOS 跳出視窗詢問：

- **相機與麥克風**：你在內建瀏覽器中允許的網站，或終端機內執行的程式。
- **藍牙與 USB**：內建瀏覽器中來自手機或平板的通行密鑰，以及實體安全金鑰。
- **自動化（Apple Events）**：終端機中請求控制其他應用程式的程式。
- **行事曆、提醒事項與聯絡人**：當你主動啟用 Apple 行事曆、提醒事項與聯絡人連結器時使用。
- **區域網路**：開啟手機遠端功能時，讓手機在同一 Wi-Fi 下找到這台 Mac。

代理會以 **Yardlet Agents** 身分請求權限。Yardlet 啟動的代理（包括 Claude Code 等）以及為它們啟動的本機 MCP 伺服器，不會沿用你授予 Yardlet 的權限，而是以 Yardlet Agents 身分提出請求，並具備與上述指令相同的存取權限類型。當代理首次需要某項權限（例如存取桌面上的專案資料夾）時，macOS 會向你詢問，並在**系統設定 › 隱私權與安全性**中將 Yardlet Agents 與 Yardlet 分開列出；即使代理的 CLI 自行更新，你先前允許的權限仍會保留。你在內建終端機中執行的程式則以 Yardlet 身分請求權限，如同在「終端機」應用程式中一樣。

應用程式套件中包含四個於主行程之外工作的輔助程式：

- **瀏覽器宿主程式（browser host）**在獨立行程中執行內建 Chromium（CEF）瀏覽器，設定檔存放於 `~/Library/Application Support/Yardlet`。
- **`yardlet-mcp`** 是小型 stdio MCP 伺服器，Yardlet 只在啟動各代理工作階段時，透過該代理的單次工作階段參數將其加入，絕不改動設定檔。它透過本機 socket 將代理對瀏覽器工具、連結器與工作階段工具的呼叫轉交給執行中的 Yardlet。
- **Yardlet Agents** 負責啟動各個代理（見上文）。它從使用者快取資料夾中的複本執行，啟動前會驗證自身簽章，且只執行啟動它的 Yardlet 所指派的程式。
- **螢幕闔蓋輔助程式（lid helper）**僅在開啟**設定 › 一般 › 闔上螢幕蓋時維持任務運作**時執行，預設為關閉。這是一個以 root 權限執行的 launch daemon，因為讓 Mac 闔蓋仍保持喚醒的系統設定需要 root 權限。它只在任務執行期間開啟該設定，在任務結束、Yardlet 關閉或當機，以及每次 Mac 開機時還原。關閉此選項即解除註冊該輔助程式。

## 已知限制

- Intel 版本剛推出，目前僅在一台 Intel Mac 上實測過（搭載 macOS 15.8 與 Intel UHD Graphics 630 的 2018 Mac mini），在該機器上可正常啟動、串流任務並繪製內建瀏覽器；其他 Intel 顯示晶片（Iris、AMD Radeon）以及在 Intel 機型上執行 macOS 26 尚未實測。CI 每晚以及每當變更影響套件建置方式時，都會在 Intel macOS 15 與 26 上啟動測試，但這些機器只有虛擬 GPU，內建瀏覽器經常在繪製畫面之前即停止。如果你在 Intel Mac 上使用 Yardlet，歡迎回報使用情形，尤其是內建瀏覽器關閉或維持空白的狀況：可填寫[錯誤回報](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml)並選擇「Intel」，或在 [Discussions](https://github.com/zzunkie/yardlet/discussions) 留言。
- 在 Intel Mac 上，內建瀏覽器無法播放 H.264 影片或 AAC 音訊（例如許多網站上的 MP4 影片），但可正常播放 WebM 影片（VP9、AV1）。這是因為 Intel 版本採用 CEF 官方建置的 Chromium，未包含這些編解碼器；Apple 晶片版本則有包含。
- 連結器、瀏覽器工具與工作階段工具可供 Codex、Claude Code 以及使用 ACP 的代理（OpenCode、Antigravity CLI、Kimi Code、Grok Build、Hermes、Kiro CLI）使用。Cursor Agent、Pi 與 Muse Code 目前無法對單一工作階段加入 MCP 伺服器，因此其任務執行時不會具備這些工具。
- 排程任務僅在 Yardlet 開啟時執行。若於關閉期間錯過排程，7 天內重新開啟 Yardlet 會補執行一次。單次續行任務（one-time continuation）遇上目標任務忙碌時，最多在排定時間後等待 24 小時直到空閒；重複排程與手動觸發則直接略過忙碌中的任務。
- 內建瀏覽器無法使用儲存於「iCloud 鑰匙圈」中的通行密鑰（[docs/BROWSER_HOST.md](../BROWSER_HOST.md)）。
- 個人代理有其自身的限制（[docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)）。
- Yardlet 由單一維護者維護，僅最新版本會獲得修復更新（[SECURITY.md](../../SECURITY.md)）。

## 開發藍圖與意見回饋

目前進行中與後續規劃的工作列於[開發藍圖](https://github.com/users/zzunkie/projects/1)，每個版本的項目彙整在對應的[里程碑](https://github.com/zzunkie/yardlet/milestones)。提交問題回報或建議請至 [issues](https://github.com/zzunkie/yardlet/issues/new/choose)，發問討論請至 [Discussions](https://github.com/zzunkie/yardlet/discussions)，提交 pull request 請參閱 [CONTRIBUTING.md](../../CONTRIBUTING.md)。點選**輔助說明 › 回報問題…**（Help › Report a Problem…）或錯誤詳情裡的同名按鈕，會在瀏覽器開啟錯誤回報表單，自動填入 Yardlet、macOS 與代理 CLI 的版本號，並附上已移除你家目錄路徑、使用者名稱與電子郵件地址的錯誤訊息。在你於 GitHub 提交表單前，不會傳送任何資料。**輔助說明 › 顯示診斷紀錄**（Help › Show Diagnostic Logs）會開啟 Yardlet 的紀錄資料夾，方便你自行挑選要附加的檔案。

## 授權條款

[MIT](../../LICENSE)。隨附的第三方軟體與商標列於 [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)。各支援代理的產品名稱與標誌歸其各自所有者所有；Yardlet 與這些團隊並無從屬或背書關係。

## 開發

建置需要 Xcode 27.1 或以上版本（Swift 6.4）；Xcode 26 無法編譯 Yardlet。

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

預設建置系統同時會編譯 SwiftTerm 的 Metal 著色器，若未安裝 Metal 工具鏈便會中止；加上 `--build-system native` 即可繞過該依賴。`scripts/test-fast.sh` 會執行除畫面算繪、QA 測試夾具與效能測試以外的所有測試，與 CI 在每個非純文件變更的 pull request 上執行的項目相同；`scripts/test-fast.sh --excluded` 只執行前述被排除的測試（與 CI 每晚在 `main` 上執行的相同），`swift test --build-system native` 則執行全部測試。被排除的測試中有一項拖放測試會讀取 Yardlet 的任務類型，只要這台 Mac 曾開啟過一次 Yardlet 應用程式，Launch Services 就會註冊該類型。

若要在開發期間建置一般的已註冊 macOS 應用程式套件：

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

若要從 Yardlet 內部更新已安裝的應用程式（例如在負責開發 Yardlet 本身的 Yardlet 任務中），請建置發布套件並暫存，接著選擇 **Yardlet › 安裝更新…**（Yardlet › Install Update…）。未設定 Sparkle 更新來源與金鑰的建置版本（請見[發布](#發布)）會以這個項目取代「檢查更新…」，且不會對外發出任何更新請求：

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

暫存腳本會驗證套件並複製至 `~/Library/Application Support/Yardlet/Updates/Pending`，絕不直接動到已安裝的應用程式。「安裝更新…」會先請求確認，經由正常結束流程關閉 Yardlet（若有執行中任務會先警告），待應用程式完全結束後，由獨立執行的安裝程式替換套件、將舊版保留於 `Updates/Previous`，並重新開啟 Yardlet。任務、草稿與紀錄皆存放於套件之外，安裝程式紀錄位於 `Updates/install.log`。

「安裝更新…」僅允許升級至較新版本，或切換至相同建置編號（`CFBundleVersion`）的另一個建置：若暫存建置的編號低於已安裝版本，在暫存、準備提示以及安裝程式執行時都會被拒絕。若要降回舊版，請手動替換應用程式，先前版本留在 `Updates/Previous`。當有任務正在執行時，「安裝更新…」也提供**任務完成後重新啟動**（Restart When Tasks Finish）：Yardlet 會等所有任務與子代理靜止數秒，確認暫存建置仍為所選版本後，再透過相同的結束流程完成安裝；等候期間 Yardlet 選單會顯示等待狀態，點選**取消更新**（Cancel Update）即可中止。

Yardlet 會主動提示已暫存的建置，就像 Claude 應用程式提示已下載的更新一樣：側邊欄底部帳號按鈕上方會出現**重新啟動以更新**（Restart to update），選單列選單中「結束」上方也會顯示同一項目，兩者都會開啟「安裝更新…」。它會在開啟視窗、切換 Yardlet 至前景以及每分鐘檢查一次，檢查時只確認該暫存建置屬於 Yardlet、不同於目前已安裝版本且不早於目前版本；簽章留待實際安裝時驗證。使用 Sparkle 更新的版本不會做這項檢查。

套件建置腳本採用 SwiftPM 原生建置引擎以維持既有資源配置。在預設採用 Swift Build 的工具鏈上，請使用 `swift test --build-system native` 以走相同流程。可設定 `YARDLET_BUILD_SYSTEM` 覆寫套件腳本使用的建置引擎。

針對小幅修改，`./scripts/test-fast.sh` 會執行除了無視窗算繪、QA 測試夾具與效能執行以外的所有測試（建置後約需 3 分鐘；完整測試套件循序執行約需 15 分鐘）。它會將 XCTest 測試分成每批最多 64 個，每批在單一 xctest 行程中執行，並同時執行四個行程（`scripts/xctest-batches.py`），避免像 `swift test --parallel` 那樣為每個測試單獨啟動行程。若某個測試導致行程當機，該測試會標記為失敗，同批次其餘測試會在新行程中重跑。發布前請務必執行完整測試套件。

`scripts/test-fast.sh`、`scripts/build-app.sh`、`scripts/build-cef.sh` 與效能基準測試在開始前，都會先等待同一台 Mac 上所有檢出目錄共用的鎖定檔 `~/Library/Caches/yardlet-heavy-build.lock`，讓同時啟動的建置與測試輪流執行，不彼此搶佔資源；除效能基準測試外，取得鎖定期間皆以低優先權執行（`scripts/heavy-lock.sh`）。CI 不會等待此鎖定。若要讓你自行執行的建置也一起排隊，請使用相同方式執行：
`nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`。

`./scripts/perf-bench/run.sh --build` 會執行效能基準測試：在螢幕外的 QA 複本中測試整套應用程式的固定場景（啟動、閒置、串流、長篇 Codex 紀錄、長側邊欄、瀏覽器分頁），並連同測試套件中的基準測試一起與同一台 Mac 上前一次的結果比較。詳情請見 [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md)。

`./scripts/simulator-qa/run-check.sh` 會驗證模擬器宿主程式（負責顯示並操控 iOS 模擬器的輔助程式）：它會為這次執行建立一個專屬模擬器、以無視窗模式啟動並在結束後刪除，即使檢查失敗也會清理。此腳本需要具備 iOS 模擬器執行環境的 Xcode，不會影響其他模擬器。`./scripts/simulator-qa/run-panel-check.sh` 以同樣方式在背景啟動的應用程式 QA 複本中檢查模擬器分頁，並透過該複本的 `yardlet-mcp` 呼叫代理的模擬器工具（請見 [docs/SIMULATOR.md](../SIMULATOR.md) 的「Checking it」一節）。`./scripts/simulator-qa/run-android-check.sh` 與 `./scripts/simulator-qa/run-android-panel-check.sh` 會透過 Android 模擬器檢查 Android 畫面與模擬器分頁，在獨立資料夾建立臨時 AVD、結束後刪除（面板檢查亦會透過 `adb connect` 連線，模擬網路上的裝置）；這兩者需要已安裝系統映像檔的 Android SDK，不會影響其他模擬器、裝置與 adb 伺服器。`./scripts/simulator-qa/run-android-install-check.sh` 會實際透過分頁將 Android SDK 安裝至臨時家目錄後再移除（約 2.3 GB）；`./scripts/simulator-qa/run-android-device-check.sh <serial>` 會以 USB 連接且已喚醒解鎖的實體手機檢查分頁，過程只在手機上開啟「設定」。

應用程式套件內含視窗內建瀏覽器（在獨立的瀏覽器宿主行程中執行 Chromium Embedded Framework）。建置腳本會使用 `~/Library/Caches/Yardlet/CEF/` 中對應架構的釘選 CEF 發行版並驗證雜湊值，若缺少則印出下載指令並停止；設定 `YARDLET_DOWNLOAD_CEF=1` 則改為自動下載。除錯套件可透過 `YARDLET_WITHOUT_CEF=1` 略過 CEF 建置；`swift build`、`swift run` 與 `swift test` 從不需要 CEF，會自動退回使用 WebKit 預覽。詳情請見 [docs/BROWSER_HOST.md](../BROWSER_HOST.md)。

套件亦隨附用於顯示 Android 模擬器畫面的 scrcpy 伺服器：腳本會在首次建置時將釘選版本下載至 `~/Library/Caches/Yardlet/scrcpy/`，並在每次建置時驗證其 SHA-256（請見 [docs/SIMULATOR.md](../SIMULATOR.md) 的「The screen」一節）。

套件預設依執行建置的 Mac 架構編譯。設定 `YARDLET_ARCHS=x86_64` 可搭配 Intel 版 CEF 建置 Intel Mac 版本。設定 `YARDLET_ARCHS="arm64 x86_64"` 則會以 `lipo` 合併每個可執行檔，產生通用（universal）套件；由於每份 CEF 建置僅支援單一架構，此模式會搭配 `YARDLET_WITHOUT_CEF=1` 建置為除錯套件。CI 會在每晚於 `main`、手動觸發，以及變更影響套件建置方式的推送與 pull request 時，將兩種架構的發布套件各自打包成磁碟映像檔，在 Apple 晶片 macOS 15、Intel macOS 15 及 Intel macOS 26 上啟動驗證，並以同架構除錯套件開啟瀏覽器面板（`.github/workflows/launch.yml`）。在 Intel 機型上瀏覽器檢查只回報結果：GitHub 的 Intel Mac 僅有虛擬 GPU，Chromium 經常無法開始繪製畫面。

若較新 SDK 新增了某項 API 卻未將其標記為高於 macOS 15，編譯時會產生強連結（strong link），導致應用程式在缺少該符號的 macOS 15 版本上於進入 `main` 前即中止。`./scripts/check-macos-symbols.sh <app> <SDK>` 會對照較舊的 SDK 檢查套件向 macOS 匯入的符號；由於 CI 的 macOS 15 映像執行的是最新的 15.x，CI 會對照 Xcode 16.0 的 macOS 15.0 SDK 檢查。

### 手機應用程式

iPhone 應用程式位於 `Apps/iOS`，是一個與 Mac 遠端功能共用同一個 `YardletRemote` 套件目標的 Xcode 專案。無論手邊有沒有 Mac，建置與執行方式均記載於 [Apps/iOS/README.md](../../Apps/iOS/README.md)。

### 螢幕截圖與示範影片

除錯建置內含一套用於公開截圖與影片的展示場景（`--ui-fixture=showcase`）：內容皆為虛構的英文專案、人物與帳號，包含 Codex、Claude Code 與 OpenCode 任務，以及一個檢查全數通過的 pull request。加上 `--ui-fixture-playback` 後會反覆播放同一段情境以供錄製：在一個執行中的 Claude Code 任務旁，於尚有餘額的帳號上啟動一個 Codex 任務。`scripts/showcase/capture.sh <folder>` 會以獨立的 bundle identifier 與臨時家目錄，從 `.build/Yardlet.app` 的 QA 複本擷取淺色與深色模式的靜態截圖與循環影片，結束後將該複本移至垃圾桶。執行時需要螢幕保持解鎖並授予「螢幕錄製」權限；場景與檔名清單請參閱該腳本開頭註解。

### 簽署與公證

macOS 建置會透過 SDK 解析 SQLite 並連結 `/usr/lib/libsqlite3.dylib`，讓 Developer ID 程式庫驗證不致依賴本機的 Homebrew 套件。

`build-app.sh` 預設維持臨時簽署（ad-hoc）。若要以鑰匙圈中的身分簽署（啟用 Hardened Runtime，並透過 `scripts/sign-app.sh` 由內而外套用 `Packaging/Entitlements` 中各元件的權限設定），再送交公證：

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # local checks only; nothing is sent
./scripts/notarize.sh             # submit, wait, staple: the app, then .build/Yardlet-<version>.dmg
```

- 每台 Mac 只需在終端機儲存一次公證憑證；notarytool 會要求輸入 App 專用密碼（appleid.apple.com › 登入與安全性）並儲存於登入鑰匙圈中。腳本本身絕不會接觸密碼：
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`。
  若要使用其他設定檔名稱，請透過 `--keychain-profile <name>` 或 `YARDLET_NOTARY_PROFILE` 指定。
- `notarize.sh` 會先檢查每個 Mach-O 檔案是否具備 Developer ID 簽章、安全時間戳記、Hardened Runtime 且不含 `get-task-allow`，並確認公證設定檔存在。接著將應用程式壓縮為 zip 提交公證並裝訂票證，把已裝訂的應用程式與指向 /Applications 的連結放進磁碟映像檔（`--output <file.dmg>`），以應用程式憑證簽署映像檔、提交公證並裝訂，最後對兩者執行 `spctl` 驗證。
- 權限設定（Entitlements）：Renderer 與 GPU 輔助程式具備 `cs.allow-jit`（同 Chrome）；瀏覽器宿主程式具備藍牙與 USB 權限以支援通行密鑰；主應用程式具備藍牙權限供其啟動的宿主程式使用，並具備 Apple Events、麥克風、相機、行事曆與聯絡人權限供終端機中的程式使用（macOS 會將這些程式歸屬到 Yardlet）；Yardlet Agents 則具備相同的隱私權限供其啟動的代理使用。每項權限在各自的 `Info.plist` 中皆附有用途說明字串。
- Yardlet Agents（`Contents/Helpers/Yardlet Agents.app`）使用 `<app identifier>.agents` 作為其識別碼簽署。它會透過本機 socket，從啟動它的 Yardlet 接收每個要執行的程式及其參數、環境變數與工作資料夾。Yardlet 只會將這些資訊交給符合該輔助程式指定需求（designated requirement）的行程；若由團隊簽署，該輔助程式也只會接受由同一團隊簽署且具對應識別碼的應用程式請求。不論代理本身的簽章為何，所有代理均透過此途徑啟動，且該輔助程式不會執行任何寫在自身命令列上的程式。不含此輔助程式的建置版本則會將代理直接作為 Yardlet 的子行程啟動。
- **設定 › 一般 ›「闔上螢幕蓋時維持任務運作」**背後的螢幕闔蓋輔助程式（`Contents/Helpers/yardlet-lid-helper`，其 launchd 屬性清單位於 `Contents/Library/LaunchDaemons`）以其標籤 `<app identifier>.lid-helper` 作為識別碼簽署。應用程式與輔助程式僅在雙方由同一團隊簽署時才彼此接受，且屬性清單中的啟動限制（`SpawnConstraint`，由 `sign-app.sh` 填入團隊 ID）確保 launchd 不會以 root 權限啟動其他任何可執行檔。臨時簽署的建置沒有團隊 ID，因此不會攜帶該屬性清單，也不會提供此輔助程式。
- 模擬器宿主程式（`Contents/Helpers/Yardlet Simulator Host.app`）不含任何權限設定，主應用程式亦不含 `disable-library-validation`：它在執行時期載入經 Apple 簽署的 Xcode SimulatorKit 與 CoreSimulator。Yardlet 在啟動時會讓它在 macOS 隱私權系統中自行負責，因此不會繼承使用者授予 Yardlet 的任何權限；若輔助程式位於「桌面」、「文件」或「下載項目」內（例如位於該處的開發建置），它會改從暫存資料夾中的複本啟動，避免 macOS 詢問資料夾存取權。該輔助程式絕不呼叫 `AXIsProcessTrusted`，以免出現在「隱私權與安全性」的「輔助使用」清單中。它啟動時會在 `sandbox-exec` 套用的沙盒（`SimulatorHostSandbox`）中執行：僅能讀取自身套件、Xcode、CoreSimulator 與模擬器執行環境，僅能寫入 Metal 著色器快取，除 Apple 基礎設定檔外僅能連線至 Yardlet 的畫面連接埠，且沒有網路存取能力。
- 使用 Developer ID 身分簽署時會附上安全時間戳記（透過 Apple 時間戳記伺服器）；其他身分（例如供本機測試用的 Apple Development）預設不附時間戳記，除非設定 `YARDLET_SIGNING_TIMESTAMP=1`。只有 Developer ID 建置才能送交公證。
- `YARDLET_PROVISIONING_PROFILE=<path>` 會將 Developer ID 描述檔及其授予的權限嵌入瀏覽器宿主程式（`Yardlet Browser Host.app/Contents/embedded.provisionprofile`）。該描述檔必須對應 App ID `<team>.com.zzunkie.yardlet.browser-host`；主應用程式本身不需描述檔。使用原廠 CEF 建置時，因其鑰匙圈群組不含團隊 ID，Touch ID 通行密鑰會維持關閉；設定 `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` 即可為其補上簽署團隊的群組（見 docs/BROWSER_HOST.md §7）。正式發布版本會同時啟用兩者：`release.sh` 會強制要求提供描述檔。
- Developer ID 建置會將瀏覽器的 cookie 金鑰存放於登入鑰匙圈而非模擬鑰匙圈，因此在切換後，內建瀏覽器中的網站需重新登入一次。
- 一旦已安裝的應用程式為 Developer ID 簽署版本，`stage-update.sh` 與「安裝更新…」便只接受符合其指定需求（相同識別碼、相同團隊）的建置。建置更新時請使用相同的簽署身分。
- `sign-app.sh` 會依照 Sparkle 官方針對 Developer ID 發布的文件規範，以相同的簽署身分、Hardened Runtime 與時間戳記，由內而外簽署 Sparkle 框架（其 XPC 服務、`Autoupdate`、`Updater.app`，最後才是框架本體）；公證檢查也會像對待其他所有 Mach-O 檔案一樣涵蓋這些元件。

### 發布

`scripts/release.sh` 會準備發布所需的一切，但不會自動對外發布：

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

腳本會分別為 Apple 晶片與 Intel Mac 執行兩次發布流程。每次都會以對應架構的 CEF 建置該單一架構的發布套件，寫入該架構的 Sparkle 更新來源（`YARDLET_SPARKLE_FEED_URL`，預設為 `https://yardlet.app/appcast.xml`，Intel 版則在 `.xml` 前加上 `-x86_64`）與公鑰，透過 `notarize.sh` 公證應用程式與磁碟映像檔（`Yardlet-<version>.dmg`，Intel 版為 `Yardlet-<version>-x86_64.dmg`），再執行 Sparkle 的 `generate_appcast`，以 EdDSA 金鑰簽署映像檔並產生指向 GitHub release `v<version>` 下載位址的該架構 appcast。

腳本接著會檢查每個映像檔中的所有可執行檔是否均為目標架構、瀏覽器宿主程式是否包含描述檔與 Touch ID 鑰匙圈群組，以及內建於應用程式的公鑰是否接受該簽章，最後印出後續發布步驟：建立附上兩個映像檔的 GitHub release 草稿；執行「Check a release's disk images」工作流程（`.github/workflows/release-check.yml`），在 macOS 15 與 26 上開啟草稿映像檔並啟動應用程式與瀏覽器宿主程式；驗證通過後正式發布草稿；將兩份 appcast 更新至網站；以及更新 Homebrew cask 的兩個雜湊值。所有產出都會放在 `.build/release-<version>/arm64/` 與 `.build/release-<version>/x86_64/`。

- 請先調高 `Packaging/Info.plist` 中的 `CFBundleShortVersionString` 與 `CFBundleVersion` 並提交 commit：Sparkle 是依據 `CFBundleVersion` 排序更新版本。
- 請先在該 commit 上執行效能基準測試；不得有任何預算項目失敗（請見 [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md) 的「Before a release」一節）。
- 每位維護者只需建立一次 EdDSA 金鑰：執行 `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` 會在登入鑰匙圈建立私鑰並印出公鑰，`release.sh` 會以 `generate_keys --account yardlet -p` 讀回公鑰（或設定 `YARDLET_SPARKLE_PUBLIC_KEY`；若使用其他帳號名稱，請設定 `YARDLET_SPARKLE_ACCOUNT`）。請以 `generate_keys --account yardlet -x <file>` 匯出一份備份並離線妥善保管，切勿放入儲存庫。若遺失此金鑰，已安裝的副本只能透過 Sparkle 的金鑰輪替機制（新金鑰搭配相同 Developer ID）來接收更新。
- 唯有同時設定 `YARDLET_SPARKLE_FEED_URL` 與 `YARDLET_SPARKLE_PUBLIC_KEY` 時，`build-app.sh` 才會寫入 `SUFeedURL` 與 `SUPublicEDKey`；由 `prepare-qa.sh` 產生的 QA 複本會將這兩者移除。
- `--skip-notarize` 可在本機試跑流程（產出的映像檔不可公開發布），`--ed-key-file <file>` 則改用金鑰檔案而非鑰匙圈簽署。

做 Touch ID QA 時，請在簽署團隊下註冊明確的 App ID `com.zzunkie.yardlet.browser-host`，並使用現有的 Developer ID Application 憑證為其建立 **Developer ID** 描述檔。將下載的描述檔存放在檢出目錄之外（例如 `~/Library/Developer/Yardlet/`），切勿提交至版本控制。該描述檔的團隊與 `com.apple.application-identifier` 必須與簽署身分及宿主程式一致，有效期限須在未來，且 `ProvisionsAllDevices` 必須為 true。描述檔還必須授予修補版 CEF 建置所使用的鑰匙圈群組（`<team>.com.zzunkie.webauthn` 與 `…webauthn-uvk`，通常透過 `<team>.*` 授予）。目前的 Developer 入口網站沒有單獨的 Keychain Sharing 核取方塊；請直接檢查產生的描述檔內容，切勿勾選無關的權限功能。詳情請參閱 Apple 的[鑰匙圈共享文件](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing)。

請在獨立的工作樹（worktree）中建置，接著以相同的簽署環境變數準備 QA 複本：

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

當提供描述檔時，`prepare-qa.sh` 會保留瀏覽器宿主程式原本的 App ID 以維持描述檔有效，而外層應用程式與其他輔助程式仍會使用 QA 識別碼。透過 `qa-launch.sh` 搭配獨立的 QA 家目錄與對話測試夾具啟動應用程式。cookie 鑰匙圈仍維持模擬模式，但 Touch ID QA 會使用真實的鑰匙圈存取群組，並要求使用者親自通過驗證。請在公開測試網站（例如 `webauthn.io`）上使用平台驗證器確認註冊與驗證兩項流程皆成功。僅具備有效簽章或可用的驗證器，並不足以證明任一驗證流程實際成功。這並不會啟用「iCloud 鑰匙圈」通行密鑰（見 docs/BROWSER_HOST.md §7）。

執行時期路徑會依工作階段個別選取，而本機索引會在不提前啟動任何代理執行環境的情況下還原。

由 Yardlet 維護的任務中繼資料、草稿與閱讀快取均存放於 `~/.yardlet`。新任務會使用各代理原本的工作階段儲存空間。Codex 以原生 `CODEX_HOME`（通常為 `~/.codex`）執行，因此同一個供應商工作階段 ID 可以從 Yardlet 或原本的 Codex 用戶端接續執行。帳號中心（Account Center）也使用同一個家目錄；Yardlet 不會將憑證、設定或工作階段紀錄複製到其他家目錄。

先前建立的隔離型 Codex 任務會保留其已儲存的作用範圍，並繼續在 `~/.yardlet/harnesses/codex/home` 下接續與分支。這些任務不會被搬移，也不會私下重新繫結至不同的工作階段。匯入的原生紀錄保留其原始 ID；Yardlet 的側邊欄索引與本機 UI 狀態與供應商儲存空間保持分離。各任務儲存的內容與 Yardlet 讀取的範圍，請參閱[原生工作階段儲存機制](../NATIVE_SESSION_STORAGE.md)。

可在**設定 › Harness Accounts**（Settings › Harness Accounts）中加入額外的供應商帳號。建立新任務時可依可用額度挑選帳號；已儲存的任務則保留其原選定的 CLI 環境。支援的邊界詳見[供應商連線說明](../PROVIDER_CONNECTIONS.md)。

Claude 使用所選官方 CLI 自身的驗證狀態。若 `claude auth status` 回報 `loggedIn: false`，請執行 `claude auth login`；本用戶端不會匯入 Claude Desktop 的憑證或供應商 token。當尚未儲存明確的 Claude 執行環境路徑時，用戶端會優先選用隨附於 Claude Desktop 的最新版可執行 CLI，再其次才是較舊的 PATH 執行檔；實際路徑會在新增工作階段表單中清楚顯示，並可供自由切換。
