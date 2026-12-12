# Single Run範本來源

- 更新日期：20261212；David指定iPhone16 Pro內Success-1作Single Run預設地圖及回歸範本，取代舊範本。
- 唯讀取得本App目前的`Library/Application Support/GravityRunforge/maps.json`，以精確名稱唯一選取；Preferences保留的是舊地圖，不作本次來源。沒有改手機存檔或安裝App。原始副本只留本機暫存，不提交或傳外部模型。
- 正式資源：`ios/GravityRunforge/GravityRunforge/SampleLevel.json`。高度402、S／8000；190件：94平台、39危險物、24加速、22checkpoint、11終點。依來源順序保留全部種類、位置與尺寸，沒有另加終點或改幾何。
- 地圖與物件UUID匿名化、updatedAt固定為0；名稱依David要求保留Success-1。範本SHA256：5ff434f4e7b9f1faf8e2382fefcc97734fb23f21ff816a7ce411f048cdfa8fc8。
- 多個終點代表同一終點區集合，接觸任一即通關，與模擬器既有接觸規則一致。
- 依David確認的固定左端規則，起點是(14,348)、初始向下重力，編輯器綠色起跑框與正式模擬共用`startPosition()`。
- 回歸確認來源幾何逐值相同、核心可安全起跑；此項不代表已證明全圖有兩條通關路線。可玩性判定由分析模組另行驗收。
- 範本缺失或資料不合法會顯示錯誤，不靜默替換；編輯器試玩仍使用當前草稿。

## 20261213 起跑緩衝

目前 App 隨附的範本包含額外一段起跑平台，共 191 件。上方的 190 件及雜湊對應從手機取得的原始範本。現行資源的 SHA256 為 `ba6a727067405c75f017b6398c82a279b07daf24bbae252e620004b48154ba10`。
