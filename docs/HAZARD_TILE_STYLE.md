# 危險物素材與連接規則
日期：2026-12-12；需求來源：David本次對話及公司暫存的IMG_8754.PNG。

- 新素材：`ios/GravityRunforge/GravityRunforge/Assets.xcassets/HazardBlockV3.imageset/hazard-block-v3.png`；原始生成PNG直接保存，舊V2保留。
- 製作：內建image_gen，參考同專案GroundBlockV3、SpeedBlockV3及舊HazardBlockV2；單張新版，未使用API fallback。生成後已目視檢查，仍需David遊戲內驗收。
- 視覺：正面平面深色金屬、細銀邊與青色燈條，橘紅警示紋；無透視側面，方形外框可水平或垂直貼齊。
- 顯示：與平台共用透明留白裁切快取；危險物固定填滿方形占位，避免圖片比例／留白造成間隔。
- 放置：依物件實際寬度吸附格邊，建立、拖曳、縮放後與載入使用相同規則。既有危險物載入時可能調整水平位置以對齊格邊；不直接改磁碟存檔，按儲存後才持久化。
- 出生點：新增選單移除；保留舊種類的解碼相容，編輯載入時略過舊出生點，其餘關卡保留。玩家實際起跑位置另行設計。

實際生成提示詞（英文原文，供追溯）：
```text
Use case: style-transfer. Asset type: production transparent 2D side-scrolling game hazard tile sprite, SINGLE square module only. Input image 1 is ground platform style reference, input image 2 is speed platform reference, input image 3 is obsolete hazard to replace. Create a new hazard tile that visually belongs with images 1 and 2: dark charcoal graphite metal panels, fine silver edging, crisp cyan minor accents but main hazard markings orange-red warning rails and a restrained diagonal caution pattern. STRICT orthographic flat front view, no perspective, no visible side or top planes, no 3D cube, no cast shadow, no projecting spikes. Tile is a perfect square with STRAIGHT flush edges on all four sides, minimal corner rounding (prefer square corners). Can be repeated left-right OR stacked vertically with no visual gaps: outer straight vertical and horizontal edge strips occupy full square; all decorative seams and inset warning motif INSIDE square. Readable at 40px. Similar modest metallic surface detail to the references but significantly flatter and clean. No floating isolated symbol; a solid square structural module. Centered one tile, actual transparent background only outside the tile, minimal equal exterior padding. No text letters labels, no watermark, no UI, no mockup or sprite sheet. Keep references unchanged; output only the new square hazard sprite. Intended gameplay: continuous hazard walls that join platform/speed modules without disconnected floating-cube appearance.
```
