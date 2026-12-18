---
name: ios-gravityrunner-commit-log
description: 驗證、提交、推送並回報 iOS Gravity Runner 的開發成果。開始新待辦前查優先級，完成後更新 Notion，並條列 David 需要在實機驗證的操作與預期結果。
---

# iOS Gravity Runforge Commit Log

## 固定目標

- Git repository：`https://github.com/Davisanity-TW/iOS-GravityRunner.git`
- David 自行部署的 Xcode 專案：`/Users/davidlin/Desktop/codex_project/Projects/260822-iOS-GravityGuy/ios/GravityRunforge/GravityRunforge.xcodeproj`，使用 `GravityRunforge` scheme。
- Notion project page：`https://app.notion.com/p/Gravity-Runforge-iOS-3be4461aa44e80a395f9c1b7f48698ff`
- Notion project page ID：`3be4461aa44e80a395f9c1b7f48698ff`
- Notion subpages／databases：`Repo & commit 紀錄` (`3c34461aa44e80dca41fea79f30add40`)、`Gravity Runforge｜Task Board` (`67a20824a9034fc38e72b3704a5cfe3f`)、`UI/UX` (`3c84461aa44e80feb17fe59a9e62142e`)、`03｜Gravity Switch Runner－Issue & Expectation Tracker` (`3c34461aa44e8013bf55ffc28c6d93b2`)
- Issue／Exception Tracker：`https://app.notion.com/p/3c34461aa44e8013bf55ffc28c6d93b2?v=5344461aa44e83cfa15908f476a9700a`
- 使用 Conventional Commits；Notion「說明」50 字內，優先描述玩家能感受到的功能、操作、畫面或遊戲體驗，避免只寫技術實作名詞；對話的成果摘要用 100 字內繁體中文，驗收清單另列。

## 開始新 backlog 前置檢查

開工先讀 [Notion 優先處理工作](https://app.notion.com/p/4344461aa44e80408557fe24e860173b) 的「優先待辦」與「地圖編輯模組」兩個資料庫，依狀態優先處理未完成的 H，待驗收由 David 確認。M 與 L 或本輪指定範圍依 David 指示，回報工單附表格名稱及編號。開始新 backlog 前，再查上方 Issue／Exception Tracker 中尚未完成項目的優先級與阻塞狀態。

1. 若存在比目前 backlog 更優先、會阻擋開發或影響玩家體驗的 Issue／Exception，立即暫停原 backlog，優先處理該 Issue／Exception。
2. 若沒有更高優先級項目，才依 Task Board 的順序開始原定 backlog。
3. 將本次檢查結果簡短記在進度說明；若優先級無法判定，先回報判斷依據，不要自行跳過。

## 完成一段開發工作

1. 確認 Xcode 正常入口、Git 根目錄、目標分支與 `origin`。比較工作樹、暫存區及遠端，列出屬於本次工作的原始碼、共用工程設定和必要資產。若 David 要求將現有 Xcode 變更入庫，也逐項確認其依賴、範圍與驗證方式。
2. 依驗收條件跑相關測試及 Xcode 建置，檢查暫存差異。每個可獨立驗證的工作建立一筆 Conventional Commit。共用程式與不可拆的專案依賴一起提交。遇測試失敗先修正並重跑。
3. 全部必要驗證通過後，將該 commit 正常推送到核准的 `origin` 分支，核對遠端包含該 SHA。遠端前進或憑證失效時保留本地 commit，依公司授權處理後重試，禁止強制推送及重複提交。
4. 推送成功後同步 David 平常開啟的 Xcode 工作目錄，先確認分支、提交歷史與本機修改，再用可快轉的方式同步到已驗證的提交。保留可還原的本機修改及未追蹤檔案，禁止直接覆蓋或刪除。比對 Xcode 工作目錄的提交及建置輸入，從固定專案路徑以既有 scheme 建置驗證。若遇到分歧或重疊修改，保留兩邊成果並回報具體阻塞。
5. 更新既有 Notion Repo & commit 表格，登記日期、SHA 與 50 字內的繁體中文摘要，讀回確認每個 SHA 只出現一次。若有關聯的 Notion 待辦，同步記錄進度、SHA 與實際驗收狀態。

## 回覆 David

先回報各項結果、commit SHA、推送、Xcode 同步及 Notion 狀態，再區分已通過的測試及仍待實機驗收的項目。Notion 已確認寫入時沿用同一摘要。

每次交付都附「請你驗證」清單。每一條列出裝置或環境、操作入口、動作和預期結果。例：「iPhone 16 Pro → Single Run → 起跑及翻轉重力。預期看到角色跑姿，翻轉後貼住上方平台。」若沒有需要 David 驗證的項目，明確寫「本次無需你驗證」。必要驗收仍在等待時，保留待驗收狀態。
