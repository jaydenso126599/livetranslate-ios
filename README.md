# 直播翻譯 iPad 版

iPad 原生版：戴藍牙耳機、後台捉 YouTube 聲翻譯、唔使開電腦。
用 ReplayKit 廣播 extension 捉 app 聲音，AssemblyAI 辨識日文，
DeepL 譯繁體中文，字幕用子母畫面（PiP）浮喺 YouTube 上面，
或者分割畫面同 YouTube 並排睇。

同 Android 版共用同一個 Supabase 專案：電郵登入加備份密碼，
兩條 API key 會自動同步過嚟（加密格式同 Android 版一樣，
伺服器只有密文）。

## 點拎 IPA（GitHub Actions 免費編譯）

呢部機冇 Mac/Xcode，IPA 要用 GitHub 免費 macOS runner 編譯：

1. 開一個 GitHub 帳戶（免費，唔使信用卡）：github.com
2. 開新 repository（private 都得），將呢個資料夾
   `vtuber-live-translate-ios` 入面所有檔案上傳，包括
   `.github/workflows/build-ipa.yml`
   （網頁版上傳記得連隱藏嘅 `.github` 資料夾一齊，
   或者用 GitHub Desktop / git push）
3. 去 repo 嘅 **Actions** 分頁，揀
   「Build unsigned IPA for SideStore」，撳 **Run workflow**
4. 等幾分鐘，入返嗰次 run，喺下面 **Artifacts** 下載
   `LiveTranslate-unsigned-ipa`，解壓得到
   `LiveTranslate-unsigned.ipa`
5. 將 IPA 傳去 iPad（AirDrop／檔案 app／iCloud 都得）

之後每次改完 code，push 上去就會自動再 build，
或者喺 Actions 手動 Run workflow。

## 用 SideStore 安裝

前提：SideStore + LocalDevVPN 已設定好，開發者模式已開，
已信任開發者描述檔（Jayden 已完成）。

1. iPad 開 LocalDevVPN，撳 Connect（裝 app 同續簽都要開住）
2. 開 SideStore，登入 Apple ID
3. My Apps → 右上角 + → 揀 `LiveTranslate-unsigned.ipa`
4. 等安裝完成，主畫面會出現「直播翻譯」
5. 免費 Apple ID 簽名七日到期：到期前開 LocalDevVPN，
   入 SideStore My Apps 撳日數續簽，唔使電腦。
   同時間最多三個自簽 app（SideStore 本身計一個）

## 使用方法

1. 開「直播翻譯」，電郵登入同步（同 Android 版同一個帳戶），
   入備份密碼，兩條 key 自動還原；或者手動貼 key
2. 戴好藍牙耳機，開 YouTube 直播
3. 返去「直播翻譯」，撳「子母畫面字幕」開 PiP 字幕窗
4. 撳開始廣播個掣，揀「直播翻譯」開始廣播
   （或者：控制中心長撳錄影掣 → 揀「直播翻譯」→ 開始直播）
5. 返去 YouTube 睇直播，字幕浮喺上面，可以拖位、放大縮細；
   亦可以分割畫面，左邊 YouTube 右邊翻譯 app 大字幕
6. 睇完停止廣播（控制中心撳紅色錄影圖示，或者 app 入面
   再撳廣播掣停止），唔係 AssemblyAI 會繼續計時間

費用同 Android 版一樣：AssemblyAI 約 US$0.30/小時
（免費額度用完先計），DeepL 用免費字數額度。

## 已知風險（老實講）

- **未喺真機試過**：呢度冇 Mac，IPA 未編譯過，第一次
  GitHub Actions build 可能要修 compile error；裝到之後
  ReplayKit 捉 YouTube 聲亦未驗證。
- **YouTube 可能擋聲**：受保護內容經廣播捉聲可能係靜音。
  App 有靜音偵測，10 秒收唔到聲會出警告；真係擋住嘅話，
  後備係手機版，或者 iPad 分割畫面用咪高峰收喇叭聲。
- **App Groups 同免費簽名**：主 app 同 extension 靠
  App Group（`group.com.jaydenso.livetranslate`）分享 key
  同字幕。免費 Apple ID 經 SideStore 簽名一般支援 App Groups，
  但如果簽名嗰陣 entitlement 被剝走，extension 會讀唔到 key、
  字幕傳唔返主 app，廣播會出「未有 API key」警告。
  嗰陣要檢查 SideStore 簽名設定，或者改用付費開發者帳戶。
- **Extension 記憶體上限約 50MB**：程式已盡量串流處理、
  唔儲隊列，塞車嗰陣會丟棄舊音訊；長時間直播如果
  extension 被系統殺掉，重新開始廣播就得。
- **子母畫面**：PiP 字幕窗要主 app 先開一次先浮到出嚟；
  如果 PiP 唔得，用分割畫面一樣睇到大字幕。
- 備份密碼唔記得就解唔開雲端備份（設計如此），
  要喺 Android 版或者手動重新填 key 再備份。

## 本機 build（有 Mac 先）

```sh
brew install xcodegen
xcodegen generate
open LiveTranslate.xcodeproj
```

喺 Xcode 揀自己嘅 Personal Team 簽名，駁 iPad 直接 Run；
或者跟 GitHub Actions 咁出 unsigned IPA 再用 SideStore 簽。

## 專案結構

- `App/` — SwiftUI 主 app（深色介面、電郵登入同步、PiP 字幕、
  廣播選擇掣）
- `BroadcastExtension/` — ReplayKit 廣播 extension
  （捉聲、AssemblyAI 串流、DeepL 翻譯、靜音偵測）
- `Shared/` — 主 app 同 extension 共用（App Group 狀態、
  同 Android 兼容嘅加密備份格式）
- `project.yml` — XcodeGen 專案定義
- `.github/workflows/build-ipa.yml` — 免費 macOS CI 出 IPA
