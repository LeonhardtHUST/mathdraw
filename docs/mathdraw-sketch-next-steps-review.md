# Sketch 设计评审

## 透明画序为何必须保留

[曲线可见性与局部画序](ARCHITECTURE.md#曲线可见性与局部画序)允许每支隐藏笔独立选择合成位置。用[可见性测试](../crates/mathdraw-core/tests/visibility.rs)中的 `sheet`、`scene` 和 `line` 构造一个 240 × 200 pt 的正交视图。在 z = 1 放一张不透明度为 0.5 的红色平面，在 z = 0 从 x = −0.5 到 0.5 画一条宽 8 pt 的不透明黑线，y = 0。用实线消除虚线间隔的影响。

比较两种画序下的线心颜色。对照组保留投影画序，实验组将所有描边统一移到填充上方。两组都没有扰动、加粗或重复描线。

| 隐藏笔选项 | 原来的画序 | 保序后线心 RGB | 把线统一叠在最上方后的 RGB |
| --- | --- | --- | --- |
| `InScene` | 黑线 → 红面 | PDF (111, 0, 0)，SVG (112, 0, 0) | 两者均为 (0, 0, 0) |
| `AboveFills` | 红面 → 黑线 | 两者均为 (0, 0, 0) | 两者均为 (0, 0, 0) |

PDF 用 Poppler `pdftoppm`，SVG 用 `rsvg-convert`，均渲染为 960 × 800，在 (480, 400) 取样。直接导出原场景的线心也与保序组相同。

`InScene` 线必须保留前方玻璃的颜色。`AboveFills` 线应位于填充之上。将手绘线条从盒子中抽出后统一叠到顶层，会抹掉这两个设置的区别。因此 [transformBox](mathdraw-transform-box-refactor-plan.md) 只在选中的位置替换笔迹，保留原有分组、透明度和裁剪。

## 手绘时怎样区分标注和区域

一个三角形可能是参与明暗排线的区域，也可能是需要保持实心的标注。`mapArrow` 明确将箭头尖标成 `EuPolygonMark`，普通区域仍由 `euFillPolygon` 表达。`sketchEuclid` 按用途处理它们。见 [Lab 回归](../lab/test/Regressions.hs) 与 [Sketch 示例](../lab/demos/SketchShowcase.hs)。

## 连写区域的几何依据

将「逐字变化」与「整段连写」设为明确的排版选择，把 `skGlyphJitter` 留给扰动强度。[塑形器](../crates/mathdraw-core/src/mapping/text/shape.rs)允许省略脚本后自动推断，检查 `shapeScript == Just "Arab"` 会漏掉相同的阿拉伯语输入。[当前实现](../lab/src/MathDraw/Lab/Sketch.hs)即使把抖动设为零，倾斜也仍以每个字形自己的最低点为基准。两个字形的最低点相差 4 pt，同一个接点就可能横向错开 0.26 pt。合并后的连写段应共用基线和变形函数。

建议复用现有的 `shapeText → assetGlyphRun → regionFromAsset → regionComponents`。[文字资产](../crates/mathdraw-core/src/mapping/text/asset.rs)逐字按非零绕数处理孔洞，[区域提取](../crates/mathdraw-core/src/operations/region2.rs)再求并。传入自然墨迹高度，按 `inkBounds` 的左、下偏移加回基线位置。纯空白保留排版前进量，不生成墨迹。这样无需先把所有字形曲线送到 Haskell 再传回。

用[海报第 2 幅的样句](../lab/demos/SketchShowcase.hs) `الرياضيات والهندسة`、Noto Naskh Arabic Bold、20.5 pt、从右向左排版，实测如下。重复样句之间用一个空格隔开，比较前已对齐墨迹框，全程未加手绘扰动。

| 输入 | 整段拼路径，`FillNonZero` 与 `AssetFlattenSpec 12` | 逐字展平再求并，使用资产默认精度 | 每份样句的对称差面积 |
| --- | ---: | ---: | ---: |
| 一份 | 1,254 个顶点 | 3,669 个顶点 | 1.79 pt² |
| 八份 | 4,372 个顶点 | 29,348 个顶点 | 12.89 pt² |

两种做法每份都是 19 个连通分量、5 个孔。对称差指仅被其中一个结果覆盖的区域，数值只衡量两种做法之间的差异。[展平容差](../crates/mathdraw-core/src/operations/region2.rs)随整条输入路径的尺度增长，所以把整段轮廓拼起来会让同一个字的精度受到句长影响。逐字求并的代价是更多顶点和布尔运算，长文本应计量耗时与回传字节。原计划的两次 RPC 只覆盖区域构造和读取，完整流程还要计入塑形和字形读取。

## 区域验收的反例

[排线器](../lab/src/MathDraw/Lab/Internal/SketchMath.hs) 的两条回归同样适用于[区域和连写文字计划](mathdraw-sketch-next-steps-plan.md)。在 12 × 12 的正方形中挖去 `[4,8] × [4,8]`，间距 4 的折返连接线不得穿过方孔。在 10 × 500 pt 的矩形上以 1 pt 间距排线，最后一行应到达 y = 499.5。带笔宽和扰动时还要核对裁剪后的最终墨迹。
