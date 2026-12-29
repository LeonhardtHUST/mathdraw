# MathDraw Sketch 区域与连写文字计划

投影后改写的范围和验收见 [transformBox](mathdraw-transform-box-refactor-plan.md)。以下工作留在 Lab，尚未实现。Core 提供既有的文字塑形和区域运算，手绘扰动、排线和连写策略由 Lab 决定。[设计评审与几何对照](mathdraw-sketch-next-steps-review.md)

## 区域手绘

在 [Sketch](../lab/src/MathDraw/Lab/Sketch.hs) 中设计以下入口。

```haskell
sketchRegion
  :: SketchStyle -> Int -> Maybe C.Color -> Maybe C.StrokeStyle
  -> C.Region2 -> C.Draw [C.Path2DItem]
```

从 `regionComponents` 取得各分量的外环和孔，共用现有排线计算。外环与内环在同一坐标系中参与扫描，孔中岛独立着色。扰动、端帽和连接之后须检查整笔的覆盖区域。若返回裸路径无法表达所需裁剪，先明确返回值的裁剪语义再确定公开签名。

## 连写字形

`sketchText` 为逐字变化与整段连写提供明确的排版选择。整段模式复用 `shapeText → assetGlyphRun → regionFromAsset → regionComponents`。字形按各自绕向处理，再取墨迹并集。共用基线和连续变形，保留孔洞、空白前进量、附标与从右至左的字序。扰动强度和显式脚本标签均不足以决定是否连写。

## 验收

1. 对并、交、差、异或得到的区域检查外环、孔中岛、窄桥和多分量。用最终图像检测排线越界及截断。
2. 在 [SketchShowcase](../lab/demos/SketchShowcase.hs) 复验 `الرياضيات والهندسة` 的排线和轮廓，比较显式与自动脚本选择、单句与八次重复。重叠字形内部无接缝，附标和字腔完整。核对拉丁、中文、希伯来文和纯空白。
3. 在 [Lab 回归](../lab/test/Regressions.hs) 加入实际渲染检查，同步导出和 [API 手册](../lab/API_REFERENCE.md)。运行 `python3 -B lab/scripts/check_lab.py --all`。
