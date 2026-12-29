# MathDraw Lab 接口使用手册

`mathdraw-lab` 基于 `MathDraw.Core` 构建。模块声明位于 [mathdraw-lab.cabal](mathdraw-lab.cabal)，源码位于 [src/MathDraw/Lab](src/MathDraw/Lab)。在仓库根目录运行 `python3 -B lab/scripts/check_lab.py --all` 可以核对公开模块、手册覆盖、数值反例、证明状态和出图结果。

## 导入约定

```haskell
import MathDraw.Lab
import qualified MathDraw.Core as C
import qualified MathDraw.Lab.Formula as F
import qualified MathDraw.Lab.Picture as Pic
```

包共公开 20 个模块。总入口 [MathDraw.Lab](src/MathDraw/Lab.hs) 重导出 16 个子模块，分别是 `Base`、`Layout`、`Style`、`Theme`、`Euclid`、`GeometricScene`、`Annotation`、`Calculus`、`Geometry`、`VectorFields`、`Surfaces`、`Topology`、`Animation`、`DiffusionCurves`、`Manifold` 和 `Sketch`。公式会话、批量导出和声明式作图分别显式导入 `MathDraw.Lab.Formula`、`MathDraw.Lab.Runner`、`MathDraw.Lab.Picture`。`MathDraw.Lab.Internal.*` 仅供包内实现使用。

---

## 1. `MathDraw.Lab.Base` — 核心类型、管道与配色

所有二维与三维成品图统一表示为 `type Figure = C.Draw C.Box2D`。

| 分类 | 接口 | 说明 |
| :--- | :--- | :--- |
| 核心类型与管道 | `Figure`、`(\|>)`、`((>>>))` | `Figure` 为 `C.Draw C.Box2D`；`\|>` 用于正向流式管道组合（如 `plot f (-3, 3) \|> withGrid \|> render2d`）。 |
| 资源作用域 | `panelScope :: Figure -> Figure` | 为单个子图隔离临时资源生命周期。 |
| 颜色与描边 | `rgb`、`rgba`、`strokeOf`、`dashedStroke` | 构造颜色（`[0, 1]` 分量）以及实线/虚线 `C.StrokeStyle`。 |
| 内置调色板 | `inkBlack`、`slateGray`、`gridGray`、`axisGray`、`steelBlue`、`crimsonRed`、`forestGreen`、`warmAmber`、`paperWhite` | 开箱即用的出版级基础色。 |
| 诊断辅助 | `callerLocation`、`labError`、`labResult` | `labResult :: (HasCallStack, Show e) => Either e a -> C.Draw a` 将纯计算错误连同调用位置交给绘图会话。 |

---

## 2. `MathDraw.Lab.Layout` — 多子图拼装排版

支持对已生成的 `C.Box2D`（纯函数版）或 `Figure`（单子版 `M` 后缀）进行水平、垂直与网格排版。

| 接口 | 签名 | 说明 |
| :--- | :--- | :--- |
| `hstack` / `vstack` | `[C.Box2D] -> C.Box2D` | 紧凑水平/垂直拼接。 |
| `hstackSep` / `vstackSep` | `Double -> [C.Box2D] -> C.Box2D` | 带间距（pt）的水平/垂直拼接。 |
| `hstackM` / `vstackM` | `[Figure] -> Figure` | `Figure` 版本的水平/垂直拼接。 |
| `hstackSepM` / `vstackSepM` | `Double -> [Figure] -> Figure` | 带间距（pt）的 `Figure` 水平/垂直拼接。 |
| `gridM` / `gridSepM` | `Int -> [Figure] -> Figure` / `Int -> Double -> Double -> [Figure] -> Figure` | 按指定列数排成多行网格（`gridSepM cols colGap rowGap`）。 |

---

## 3. `MathDraw.Lab.Style` — 局部样式覆盖

采用 `Setting a`（`Inherit | Set a`）单子/幺半群语义，支持用 `<>` 局部覆盖样式字段。

| 接口 | 说明 |
| :--- | :--- |
| `StyleSpec`、`emptyStyle`、`defaultTheme2D` | 二维样式规格与默认值。 |
| `fill`、`noFill`、`stroke`、`noStroke` | 控制填充色与描边色。 |
| `strokeWidth`、`opacity`、`dashed`、`solidLine` | 控制线宽（pt）、透明度与虚线样式。 |
| `validateStyle`、`resolveStyle`、`resolveMaterial3D` | 校验颜色合法性，并将 `StyleSpec` 解析为 `ResolvedStyle` 或三维材质。 |

---

## 4. `MathDraw.Lab.Theme` — 两层出版级视觉主题

`AxisLayout`、`ArrowPlacement`、`TickPlacement`、`GridStyle`、`TickBackground` 和 `LegendMode` 分别描述轴位置、箭头、刻度、网格、刻度底色和图例。

将**全局图形语法**（`FigureTheme`）与**二维坐标壳层**（`PlotChrome`）解耦，均支持 `<>` 组合覆盖。

### 全局图形语法（`FigureTheme`）
- **线宽阶梯**：`StrokeScale` 及三套预设 `tikzStrokeScale`、`monographStrokeScale`、`scientificStrokeScale`。
- **调色与排版**：`FigurePalette`、`TypographyMode`（`TypoTeXMath` / `TypoSans`）、`ArrowTip`、`figureAccent :: FigureTheme -> Int -> C.Color`、`figureMonographDash :: Int -> [Double]`。

### 可组合坐标壳层（`PlotChrome`）
使用 `emptyChrome` 为起点，用 `<>` 任意拼装：
- **坐标轴布局**：`axesOrigin`（原点十字轴）、`axesBoxed`（四边框）、`axesHalfOpen`（左/下开放轴）。
- **箭头与刻度**：`arrowsNone` / `arrowsPositive` / `arrowsBoth`、`ticksStraddle` / `ticksOutside`、`axisOvershoot`、`tickHalfLength`。
- **网格、刻度底纹与图例**：`gridOff` / `gridMajor`、`tickBgTransparent` / `tickBgHalo`、`legendOff` / `legendBox`。
- **解析**：`resolvePlotChrome :: PlotChrome -> PlotChrome -> ResolvedPlotChrome`。

### 开箱即用出版预设（`PlotTheme`）
- `themeTextbook`：教材风格（原点轴、stealth 箭头、透明刻度底纹、TeX 数学字体）。
- `themeMonograph`：黑白印刷专著风格（单色墨黑 + 自动虚线层级区分多曲线）。
- `themeScientific`：科研论文风格（四边框、无衬线、主网格、图例盒）。

---

## 5. `MathDraw.Lab.Calculus` — 二维微积分与函数绘图

`CurveSpec` 描述单条曲线。自动纵轴从有限样本估计，采样会在已声明的断点旁留出空间。仅靠离散取样无法判定函数连续性，已知奇点应通过 `withDiscontinuities` 标明。没有可用曲线或取值范围无效时，`render2d` 报错。

典型流水线：`plot f (a, b) |> addCurveAuto ... |> withPlotTheme themeTextbook |> render2d`。

| 分类 | 接口 | 说明 |
| :--- | :--- | :--- |
| 创建与加曲线 | `plot`、`plotWith`、`addCurve`、`addCurveAuto`、`addCurveStyled` | 创建 `Plot2D` 并叠加多条曲线；`addCurveAuto` 自动按当前主题分配颜色或虚线层级。 |
| 阴影与标点 | `addShadedIntegral`、`addPointMarker` | 绘制定积分填充区域与离散点标记。 |
| 数学标注 | `addMathLabel`、`labelAt`、`labelOnCurve` | `labelAt` 与 `labelOnCurve` 支持直接在曲线/坐标旁放置 LaTeX 公式标注。 |
| 主题与外观 | `withPlotTheme`、`withChrome`、`withTheme`、`withViewport` | 绑定出版主题、局部覆盖 `PlotChrome` 与画布尺寸（pt）。 |
| 坐标与结构 | `withXRange`、`withYRange`、`withXTicks`、`withYTicks`、`withAxes`、`withGrid`、`withTitle`、`withLabels`、`withLegend` | 配置坐标范围、刻度、标题、轴名与图例。 |
| 奇点处理 | `withAsymptotes`、`withDiscontinuities` | 绘制竖直渐近线并在间断点处自动断开曲线避免错误连线。 |
| 渲染 | `render2d :: Plot2D -> Figure` | 生成最终矢量 `Figure`。 |

---

## 6. `MathDraw.Lab.Euclid` — 二维尺规作图、反演、双曲几何与自动避让

### 纯几何构造
- **向量与变换**：`dist2`、`midpoint2`、`lerp2`、`unit2`、`perp2`、`projectOntoLine`、`reflectOverLine`、`parallelThrough`、`squareFromEdge`。
- `interLL a b p q` 返回 `Either ConstructionError C.Pt2`，区分退化、平行和重合。`unit2`、`projectOntoLine`、`reflectOverLine` 也会拒绝零长度方向。
- `interLC a b center radius` 返回 `Either ConstructionError CircleHit`。无交点返回 `Left NoIntersection`，相切为 `Right (Tangent p)`，双交为按直线方向排列的 `Right (Secant p q)`。`chordEnds` 和 `euLineInCircle` 要求两个不同交点。`interLCNextTo`、`interLCOther` 分别取离参考点较近、较远的交点，后者拒绝切线。
- `invertPoint` 在反演中心报 `InversionPole`。`invertCircle` 对过反演中心的圆报 `LineImage`。`poincareGeodesic` 接受单位开圆盘内的两个不同点，返回 `Either ConstructionError Geodesic`，结果为 `Diameter` 或 `OrthogonalCircle center radius`。
- `Triangle` 是三个二维点的元组。依赖非退化三角形的中心和圆构造返回 `Either ConstructionError a`。`centroid` 与 `medialTriangle` 只做仿射计算。判别式和行列式按传入浮点值的精确有理数计算。根式与输出点仍是浮点近似，双交点舍入后重合时返回 `UnrepresentableResult`。

```haskell
chord = interLC (-2,0) (2,0) (0,0) 1 >>= chordEnds
drawing = do
  (a,b) <- labResult chord
  let scene = euclidScene (ptFigure themeTextbook) (-2,2,-2,2)
                (C.Viewport 160 160) [euSegment inkBlack 1 a b]
  renderEuclid scene
```

- **三角形心与特殊三角形**：`centroid`、`circumcenter`、`orthocenter`、`eulerCenter`、`incenter`、`lemoinePoint`、`excenters`、`spiekerCenter`、`medialTriangle`、`incentralTriangle`、`symmedianTriangle`、`ninePointCircle`、`excircle`。

### 主题化作图原语与自动标签避让
- **场景构建与渲染**：`euclidScene th bounds viewport items` 将一组 `EuclidItem` 组成 `EuclidScene`，由 `renderEuclid` 输出。
- **实心标记**　`EuPolygonMark [Pt2] Color` 使用世界坐标表示具有固定实心填充的多边形标注。用于需要随图定位、又须在排线时保持实心的符号。普通区域使用 `euFillPolygon`。
- **图形原语**：`euSegment`、`euDashed`、`euPolygon`、`euFillPolygon`、`euFillEvenOdd`、`euCircle`、`euFillCircle`、`euSemicircle`、`euLineInCircle`、`euPoincarePoly`。
- **圆内外裁切**：`euClipCircleIn`、`euClipCircleOut`（基于 `OverlayGroup` 精确裁切子图元）。
- **记号与点**：`euPoint`、`euHollowPoint`、`euRightAngle`、`euSegmentMark`。
- **标签排版**：
  - 手动方位：`euLabel`（配合 `LabelPos` 8 方位）、`euCenterLabel`。
  - `euAutoLabel`、`euAutoLabels` 按实际文字包围盒排布，每个圆形裁剪组在自身作用域内排版，组内文字也受该组裁剪。避让属于有限次搜索，拥挤时仍可能重叠。
- `euFillEvenOdd` 接受至少三点的多边形、圆和半圆边界。传入线段、标签等不支持的子项会报 `LAB_EVEN_ODD`。

---

## 7. `MathDraw.Lab.GeometricScene` — 声明式几何约束求解与吴方法自动证明

受 Wolfram `GeometricScene` 启发的纯 Haskell 混合符号-数值引擎（前向对偶数 LM 求解器 + Ritt–Wu 特征列自动定理证明器）。

| 分类 | 接口 | 说明 |
| :--- | :--- | :--- |
| 场景与变量 | `emptyScene`、`GeometricScene` (`SceneSpec`)、`PtVar`、`CircVar`、`ScalarVar` | 声明点、圆、标量自由变量。 |
| 添加实体 | `addFreePoint` / `addFreePointNamed`、`addFixedPoint` / `addFixedPointNamed`、`addFreeCircle` / `addFreeCircleNamed`、`addFixedCircle`、`addFreeScalar` | 自由/固定几何实体注册，命名实体可参与自动猜想发现与证明。 |
| 未约束参数与步骤 | `addUnconstrainedPoint`、`addUnconstrainedScalar`、`addStep`、`sceneSteps`、`scenePointNames`、`sceneCircleNames` | 对应 `UnconstrainedParameters`（供 `RandomInstance` 随机采样）与 `GeometricStep`。 |
| 声明式约束（`Constraint`） | `CFixPoint`、`CFixCircle`、`CFixCircleCenter`、`CFixScalar`、`CDistEq`、`CEqualDist`、`CRatioEq`、`CMidpoint`、`CCollinear`、`CParallel`、`CPerpendicular`、`CConcyclic`、`CAngleEq`、`CAngleVal`、`CConvex`、`CCongruentTri`、`CSimilarTri`、`COnCircle`、`CTangentLineSigned`、`CTangentExt`、`CTangentInt`、`CInDisk`、`CInTriangle`、`COnSegment`、`CEqualExpr`、`CPositiveRadius`、`CPositiveArea`、`CDistMin` | 覆盖相切、共线、共圆、角度、全等、相似、凸性、区域内点与符号表达式相等。 |
| 数值求解与随机采样 | `defaultSolveConfig`、`solveScene`、`randomInstance`、`randomInstances`、`solvedPoint`、`solvedCircle`、`solvedScalar` | 多起点 LM 阻尼最小二乘求解与随机实例批量生成。 |
| 符号量求值与断言校验 | `GeoExpr`（`ExprDist`、`ExprAngle`、`ExprArea`、`ExprRadius` 及四则运算）、`geometricSolveValue`、`geometricSolveValues`、`geometricTest`、`TestOutcome` | 对应 `GeometricSolveValues` 与 `GeometricTest`。 |
| 自动发现 + 吴方法证明 | `findGeometricConjectures`、`formatConjecture`、`provePredicate`、`proveConjecture`、`findAndProveConjectures`、`ProofResult`、`ProofStatus`、`ProvedConjecture`、`isProved` | 数值样本只筛选 `Conjecture`，`ConjectureKind` 指明待证关系。证明器独立检查代数蕴含。 |
| 内置著名定理场景 | `sceneMalfatti`、`sceneVarignon`、`sceneEulerLine`、`sceneSimsonLine` | 开箱即用的经典定理声明式场景。 |

### 数值解、候选命题和证明

`Constraint` 统一表示构造条件、局部假设、数值检验和待证目标。`addConstraint`、`addConstraints`、`addStep` 记录构造，`assuming :: [Constraint] -> SceneSpec -> SceneSpec` 在派生场景中追加假设，多次调用取合取。变量句柄记录声明前缀，派生场景可以使用前缀中的变量。重名、越界、声明不匹配及非有限值均在计算前检查。

| 关系 | 数学语义 |
| --- | --- |
| `Distinct a b`、`NonCollinear a b c` | 两点不同、三点不共线。非共线允许两种绕向，蕴含三条边长度均为正。 |
| `NonZero e`、`Positive e`、`NonNegative e` | 表达式分别满足 $e \ne 0$、$e>0$、$e \ge 0$。用 `Positive (ExprSub x y)` 表示 $x>y$。 |
| `CPositiveArea a b c m`、`CPositiveRadius c m`、`CDistMin a b m` | 两倍有向面积、半径、距离分别至少为 $m$。前两项还要求严格为正。无向面积 `ExprArea` 取行列式绝对值的一半。 |
| `CParallel`、`CPerpendicular`、`CConcyclic` | 向量行列式为零、点积为零、四点不同且前三点不共线并满足共圆行列式。需要非零向量时可用 `Distinct` 约束两端点。 |

`solveScene :: SolveConfig -> SceneSpec -> Either String SolvedScene` 用对偶数计算雅可比矩阵，固定值直接代入，只迭代自由坐标。默认最多迭代 160 次、重启 8 次、扰动幅度 0.35、最大绝对残差容限 `1e-10`。求解结果公开 `srValues`、`srMaxResidual`、`srIterations`、`srRestartUsed`。`solvedPoint`、`solvedCircle`、`solvedScalar`、`geometricSolveValue`、`geometricSolveValues` 返回 `Either String a`。半径须非负。`CInTriangle` 和 `CConvex` 接受任一绕向。相切要求正半径，圆与圆的圆心必须不同。`CTangentInt outer inner` 的外圆半径大于内圆。`CTangentLineSigned` 的方向参数为 +1 或 −1。`geometricTest :: Double -> [SolvedScene] -> Constraint -> TestOutcome` 检查样本残差及定义域。严格符号和非退化条件独立于残差容差。

`provePredicate :: SceneSpec -> Constraint -> ProofResult` 与 `proveConjecture` 共用精确证明过程。有限 `Double` 先按实际二进制值转成有理数，之后才平方和通分。多项式系数和指数使用 `Integer`。例如 `0.1 :: Double` 代表 `3602879701896397/36028797018963968`。传入前已丢失的精度无法恢复。采样区间、初值和数值容差只用于寻找实例与猜想。

| `prStatus` | 含义 |
| --- | --- |
| `ProofProved` | 所有满足构造和显式假设的构型都满足目标。仅此状态令 `isProved` 返回 `True`。 |
| `ProofConditional` | 一般情形的精确伪余为零，仍需 `prNonDegeneracy` 中的非零条件。 |
| `ProofUnproved` | 发现矛盾、输入无效、关系不受支持、推导不足或预算耗尽等。无法据此断言目标为假。 |

`prAssumptions` 原样返回 `assuming` 的输入。`prNonDegeneracy` 只列消元所需且尚未消解的额外条件。`prCaseSplits` 记录检查的零值分支数，`prTriangularSize` 记录主分支的三角列长度。后两种状态的 `prSummary` 以 `MathDraw Lab Prover can not prove it now.` 开头。证明针对逻辑蕴含，构型是否存在须单独判断。

符号推导支持多项式、有理式、直接比较距离或无向面积等关系。分母必须非零，平方比较保留符号限制。角度、一般嵌套根式和部分负边距区域超出当前能力。符号推导以实数单项式的线性约束、偶次幂非负性和已知界的乘积为依据。三角化、伪除、符号消元和分类按 2,500 的工作预算限制规模。未能覆盖的零值分支保留原非零条件。

```haskell
demoProof :: IO ()
demoProof = do
  let (x, s1) = addFreeScalar 0 emptyScene
      (y, s2) = addFreeScalar 1 s1
      u = ExprScalar x
      v = ExprScalar y
      zero = ExprConst 0
      scene = addConstraint (CEqualExpr (ExprMul u v) zero) s2
      goal = CEqualExpr v zero
      conditional = provePredicate scene goal
      proved = provePredicate (assuming [NonZero u] scene) goal
  mapM_ (putStrLn . prSummary) [conditional, proved]
```

上例从 $xy=0$ 推出 $y=0$ 时，$x=0$ 的分支允许任意 $y$。声明 $x \ne 0$ 后才可消去 $x$。如果增加等式 $(x-1)y=0$，证明器也能在 $x=0$ 时推出 $y=0$，此时无需额外假设。

`sceneEulerLine` 与 `sceneSimsonLine` 都只显式假设 `NonCollinear a b c`。前者证明外心、重心、垂心的共线行列式为零，允许三心重合。后者对外接圆上的任意点证明三个垂足共线，包括直角三角形和圆周点恰为顶点的情形。[第 21 号示例](demos/GeometricSceneShowcase.hs) 另在取图时选择便于排版的实例，图注读取实际证明状态。

## 8. `MathDraw.Lab.Annotation` — 二维通用标注与避让

供 `Calculus`、`VectorFields` 等通用二维画布使用的轻量标签避让工具。

- **测量**：`measureFormula :: C.Color -> String -> C.Draw MeasuredLabel`、`measureText :: Double -> C.Color -> String -> C.Draw MeasuredLabel`。
- **排版与渲染**：`Rect2D`、`LabelSpec`、`PlacedLabel`、`rectsOverlapArea`、`placeLabels`、`renderPlacedLabels`。

---

## 9. `MathDraw.Lab.VectorFields` — 向量场、流线与等高线

`IntegrateSpec` 配置积分。`Streamline` 与 `StopReason` 描述轨迹和停止原因。`ArrowSample`、`ContourSegment` 分别保存箭头及等值线段。鞍点格使用四角相对等值的双线性判别式，恰好穿过鞍点时保留两条交线。

| 分类 | 接口 | 说明 |
| :--- | :--- | :--- |
| 数值计算 | `defaultIntegrateSpec`、`integrateRK4Dir`、`integrateStreamline`、`sampleVectorGrid`、`marchingSquares`、`finiteDiffGrad`、`colorRamp` | RK4 双向流线积分、规则网格向量采样、Marching Squares 等高线提取与有限差分梯度。 |
| 画布构建 | `fieldPlot2d`、`withFieldArrows`、`withStreamlines`、`withContours`、`withColorbar`、`withFieldTitle`、`withFieldLabels`、`withFieldViewport`、`withFieldPoints` | 流式配置向量箭头、流线、等高线、色带与奇点标记。 |
| 渲染 | `renderField2d :: FieldPlot2D -> Figure` | 输出二维场图 `Figure`。 |

---

## 10. `MathDraw.Lab.Geometry` — 三维建模、布尔运算与剖分渲染

`Shape3D` 表示形体计算，`Item3D` 用于组合场景，`SplitSection` 描述剖分及截面。

| 分类 | 接口 | 说明 |
| :--- | :--- | :--- |
| 三维变换 | `Axis`、`Transform3D`、`identity3d`、`translate3d`、`scale3d`、`rotate3d`、`rotateAxis3d`、`mirror3d`、`compose3d`、`transformMatrix`、`transformShape` | 刚体/仿射变换构造与组合。 |
| 基础几何体与扫掠 | `curve3d`、`curve3dWithTangents`、`circleProfile`、`sweep`、`sweepWith`、`cylinder`、`cylinderAt`、`sphere`、`sphereAt` | 参数曲线、圆截面扫掠与常见解析实体。 |
| 布尔与平面剖分 | `planeZ`、`planeFromNormalPoint`、`planeCutter`、`planeCutterWith`、`defaultSplitSpec`、`defaultBoolSpec`、`differenceWith`、`unionWith`、`intersectWith`、`cutBy`、`lowerHalf`、`upperHalf`、`negativeHalf`、`positiveHalf` | CSG 布尔运算与剖分前后半体提取。 |
| 作用域与贴花 | `withShape`、`withShapeIn`、`withSplit`、`withSplitIn`、`wrapFormula`、`wrapFormulaWith` | 共享网格句柄避免重复计算，支持曲面公式贴花。 |
| 场景项与渲染 | `solid`、`solidAt`、`line3d`、`line3dHidden`、`arrow3d`、`decal3d`、`label3d`、`titleOverlay2d`、`scene3d`、`matteMaterial`、`glossyMaterial`、`silhouetteOutline`、`cameraFrom`、`defaultLighting`、`defaultRender`、`defaultView`、`render3d` | 组装 3D 场景与 2D 叠加层并渲染成 `Figure`。 |
| 底层互操作 | `shapeFromDraw`、`itemFromDraw`、`transformFromMat4` | 与 `MathDraw.Core` 底层原语无缝桥接。 |

---

## 11. `MathDraw.Lab.Surfaces` — 参数曲面与隐式标量场

- **参数曲面与微分几何**：`paramSurfaceDual`（基于对偶数自动微分计算精确法向量）、`surfacePointNormal`、`tangentPlanePatch`。
- `implicitCutter` 创建隐式切割体，`smin` 计算平滑最小值。
- `Field3D` 绑定 `C.Field3Spec` 与按 x 最快、其次 y、最后 z 排列的双精度小端采样。`field3FromBytes` 或 `sampleField3D` 返回 `Either String Field3D`。每轴至少两点，坐标跨度必须有限且为正，总数据最多 128 MiB，样本必须有限。`blendField3D` 要求维度和空间边界相同。用 `field3Spec` 和 `field3Bytes` 传给 Core。
- `fitOrthoCamera margin viewport camera scenes` 在相机平面内平移眼点和目标，用所有场景的墨迹范围校正正交半高。边距以 pt 计。若有物体在相机背后则退后重测，无法满足边距时报告 `LAB_CAMERA`。

```haskell
sphereField spec = do
  field <- labResult (sampleField3D spec (\(x,y,z) -> x*x + y*y + z*z - 1))
  C.meshFromField3D (field3Spec field) 0 C.FieldOpen (field3Bytes field)
```

---

## 12. `MathDraw.Lab.Topology` — 环面、纽结与多面体展开

- **环面与环面纽结**：`torusSurface`、`torusKnotPoint`、`torusKnotCurve`、`closedSweep`。
- **多面体展开动画**：`Hinge`、`PolyNet`、`dodecahedronNet`、`unfoldTransforms`、`verifyNetEdges`、`polyNetItems`。

---

## 13. `MathDraw.Lab.Animation` — 时间线、3D Rig 与离线动画

- **时间与缓动**：`Easing`、`Timeline`、`defaultTimeline`、`applyEasing`、`frameProgress`、`frameTime`。
- **运动组合**：`Motion`、`stillMotion`、`translateMotion`、`spinMotion`。
- **3D 刚体 Rig 增量更新**：`NamedSolid`、`PreparedRig`、`FrameUpdate`、`prepareRig`、`resolveUpdates`、`renderRigFrame`、`measureRigFrame`、`renderTriptych`、`shipoutRigMdva`。

---

## 14. `MathDraw.Lab.DiffusionCurves` — 扩散画布、丝带与流场

| 用途 | 接口及单位 |
| --- | --- |
| 路径与颜色 | `sampleCubicBezier`、`sampleBezierSpline` 产生折线。`DiffusionCurve` 按累计弧长插值两侧的 `ColorStop` 和 `BlurStop`。参数在 [0,1] 且严格递增，`RGB` 各通道在 [0,1]，模糊标准差为非负域长度。`evalColorStops`、`evalBlurStops` 分别计算颜色和标准差。 |
| 画布 | `defaultDiffusionCanvasSpec :: DiffusionCanvasSpec` 默认 136×96，240 次迭代。`buildDiffusionCanvasScene` 生成场景，`renderDiffusionCanvas` 输出图形。 |
| 丝带 | `DiffusionRibbonSpec` 给定上下边界、颜色和高度函数。`buildDiffusionRibbonScene` 在参数方形内做 80 次调和插值迭代。`renderDiffusionRibbon` 绘制丝带，丝线延伸到末列。 |
| 涡流 | `VortexSpec` 定义高斯涡量。`defaultFlowVeilSpec :: FlowVeilSpec` 默认 128×96，300 次流函数迭代。`buildFlowVeilNodes (x,y,w,h) spec` 返回 `Either String [C.OverlayNode]`，目标矩形单位为 pt。`renderFlowVeil` 输出完整图形。 |

三种计算共用按两个方向实际步长加权的红黑超松弛迭代。迭代结果属于数值近似。网格每轴至少两点，范围、步长和输入必须有效。`dcsBudgetBytes`、`drsBudgetBytes`、`fvsBudgetBytes` 分别指定各自的网格工作预算。`defaultGridBudget` 为 256 MiB。分配前以 `Integer` 计算画布每格 512 字节、丝带 256 字节、流场 64 字节，并计入相应的丝线或轨迹坐标。嵌入流场的颜色画布使用自身预算和分辨率。预算不覆盖运行时堆开销、导出器或完整进程的驻留内存。

```haskell
figure :: Figure
figure = renderDiffusionCanvas (C.Viewport 280 200) defaultDiffusionCanvasSpec
  [DiffusionCurve [(-1,0),(1,0)] [ColorStop 0 (1,0,0)] [ColorStop 0 (0,0,1)] []]
```

---

## 15. `MathDraw.Lab.Formula` — 公式排版与会话

`SimpleRenderer` 封装 `latex`、`typst` 的同步绘图。`liftSimple` 将它们提升为 `FormulaRenderer`。`Formula`、`FormulaMetrics`、`FormulaItem` 保存布局和内容。`formulaToOverlay`、`formulaToBox`、`formulaToPaths` 转换输出。

`withTeXSession` 根据 `TeXConfig` 管理 `TeXSession`。`realtimeTeX` 每次交换一行输入和一个应答。已开始的交换被取消或遇到 I/O 错误时，会话关闭，后续请求返回 `FormulaError`。`fromRecording` 读取已记录的完整结果。

---

## 16. `MathDraw.Lab.Runner` — 导出与 CLI 驱动（需显式导入）

- **环境探测**：`daemonSocketFromEnv`、`mathdrawBinFromEnv`、`defaultMdvaSpec`。
- **单图导出**：`exportFigure`、`exportFigureBoth`、`runFigure`。
- **动画导出（串行 / 并行）**：`wrapMdvaHtml`、`exportAnimMdva`、`exportAnimMdvaPar`、`exportAnimMdvaParWith`、`exportAnimHtml`、`exportAnimHtmlPar`、`exportAnimHtmlParWith`、`runAnimHtml`、`runAnimHtmlPar`、`runAnimHtmlParWith`。

`exportFigure` 按扩展名选择格式，大小写均可。`exportFigureBoth` 共享一次绘图会话。CLI 的 `--both` 先校验两个临时文件和目标路径，再逐个改名，第二次改名失败时恢复首次改名之前的文件状态。两个独立路径无法保证同时可见或断电时跨文件原子性。

串行与并行动画共用帧分配、作用域释放和结束流程。取消或异常时先停止并等待工作线程退出，再中止动画。`--watch` 按 GHC 列出的本地模块依赖监视变动，语法错误时保留成功出版的文件。

---

## 17. `MathDraw.Lab.Manifold` — 流形与拓扑示意图原语

确定性、解析可微的流形与拓扑示意图构建原语，全部基于纯函数 PRNG 与 `MathDraw.Core.Dual`，相同 seed 输出逐比特一致：

| 用途 | 接口及说明 |
| --- | --- |
| 光滑流形轮廓 | `LocalDent`、`BlobSpec`、`defaultBlobSpec` 定义有限阶傅里叶径向基与局部高斯凹陷，半径做正下界钳位保证简单闭曲线不自交。`evalBlob`、`evalBlobDual`、`blobPoints`、`blobAnchor`、`blobContains`、`blobMaxCurvature` 提供求值、锚点、内外判定与最大曲率估计；`smoothBlob`、`blobOverlapItems` 与 `intersectConvexPolys` 直接生成填充/描边与凸交集图元。 |
| 映射箭头 | `MapArrowSpec`、`defaultMapArrow`、`mapArrow` 绘制带弯曲度、起止缩进、均匀弧长虚线与 TeX 公式标签的映射箭头。尖端用 `EuPolygonMark`，尺寸 `maHeadSize` 与端点使用相同的世界坐标单位。 |
| 道路同伦族 | `HomotopySpec`、`defaultHomotopySpec`、`evalHomotopy`、`homotopyFamily` 生成固定或自由端点的连续同伦曲线族 $H(t,s)$ 与见证点标注。 |
| 管状邻域 | `TubularSpec`、`TubularCheck`、`checkTubular`、`tubularNeighborhood` 基于 `Dual` 自动微分计算单位法向与最大曲率 $\kappa_{\max}$，同时校验局部无折叠（$\epsilon < 1/\kappa_{\max}$）与离散全局无自交；`tubularDomainStrip` 绘制对应平直矩形域 $(-\epsilon,\epsilon)\times[a,b]$。 |
| 纤维丛示意图 | `FiberShape`、`FiberBundleSpec`、`fiberBundleDiagram` 沿基空间曲线按弧长均匀挂载纤维，并用 Catmull-Rom 样条连接截面曲线与可选局部对称箭头。 |
| 3D 切空间 | `TangentSpaceSpec`、`evalTangentFrame`、`tangentSpaceScene` 基于 `paramSurfaceDual` 与 `Dual` 构造 3D 光滑曲面、半透明切平面 $T_x M$、曲面曲线 $\gamma(t)$ 与严格正交于法向的切向量 $v$。 |

---

## 18. `MathDraw.Lab.Sketch` — 正交手绘轮廓风格转换器

给定相同种子与几何，`Sketch` 在纸面坐标中生成可复现的描边、排线和字形。所有长度均以 pt 表示。

| 用途 | 接口及说明 |
| --- | --- |
| 风格配置与预设 | `SketchFillStyle`（`SketchFillSolid`、`SketchFillHachure`、`SketchFillCrossHatch`、`SketchFillZigZag`）、`GlyphSketchMode`（`GlyphWobble`、`GlyphHatch`、`GlyphOutlineOnly`）、`SketchStyle` 及预设 `defaultSketchStyle`、`sketchExcalidraw`、`sketchPencil`、`sketchGlyph`、`sketchTitleHatch`。 |
| 底层路径手绘化 | `sketchSegment`、`sketchPolyline`、`sketchPolygon`、`sketchCircle`、`sketchPath`、`sketchPathItem` 与通用带洞奇偶扫描线排线填充 `hachureFillRings`。 |
| 正交图层与场景转换 | `sketchOverlay` 递归手绘化 `Overlay2DLayer` 中的路径与分组；`sketchEuclid` 将现有 `EuclidItem`（含 `Manifold` 图元）直接转为手绘风格。映射箭头的箭杆参与手绘，实心标记和标签保留原形。 |
| 区域 | `sketchRegion` 对 `Region2` 的全部分量、孔与孔中岛使用同一个排线起点和矢量裁剪。 |
| 文字 | `GlyphLayout` 的 `PerGlyph` 与 `JoinedRun` 分别用于逐字形手绘和整段连写。`sketchText` 保留原始 `TextMetrics`。`sketchGlyphOutlines` 适合已经定位的独立字形。 |
| 数学公式 | `sketchFormula` 在公式的局部坐标中处理字形、横线和矢量素材，各部分共用一套变形。 |
| 投影描边 | `sketchPen` 读取源笔链、弧长和端点，按 `SketchStyle` 生成可复现的笔画。 |
| 投影排线 | `hatchShadow` 读取可见色带的外环与孔洞。暗部交叉排线，中间调单向排线，亮部留白。 |

### 区域和文字

[Sketch](src/MathDraw/Lab/Sketch.hs) 返回 `C.OverlayNode` 列表。把这些节点按顺序放入 `C.Overlay2DLayer`，即可保留排线的裁剪和填充之上的轮廓。这里的 `F` 指 [MathDraw.Lab.Formula](src/MathDraw/Lab/Formula.hs)。

```text
sketchRegion :: SketchStyle -> Int -> Maybe C.Color -> Maybe C.StrokeStyle
             -> C.Region2 -> C.Draw [C.OverlayNode]
sketchPathItem :: SketchStyle -> Int -> C.Path2DItem -> [C.OverlayNode]

data GlyphLayout = PerGlyph | JoinedRun
sketchText :: SketchStyle -> GlyphLayout -> C.TextSpec -> C.Pt2 -> C.Color
           -> String -> C.Draw (C.TextMetrics, [C.OverlayNode])
sketchFormula :: SketchStyle -> C.Pt2 -> Double -> F.Formula -> C.Draw [C.OverlayNode]
```

**区域。** `sketchRegion style tag fill outline region` 从 `C.Region2` 读取各分量的外环与孔。已有路径可直接交给纯函数 `sketchPathItem`。`tag` 区分同一种子下的笔迹。`fill` 与 `outline` 可分别传 `Nothing`。空区域或两者都关闭时返回空列表。

实色填充沿用原区域。排线共用纸面坐标和起点，按奇偶规则保留孔与孔中岛。裁剪对完成的笔画生效，包括弯曲、端帽和折返连接。轮廓另用居中画笔绘制，笔宽可以跨过边界。`skHachureAngle` 用度，`skHachureGap` 与 `skHachureWidth` 是以 pt 计的有限正数。

**文字。** `sketchText style layout spec origin ink text` 以 `origin` 为基线起点，按 `TextSpec` 的语言、脚本、特性和方向塑形一次。未指定脚本时由塑形器推断。两种布局都返回原始度量，纯空白仍有前进量且不生成墨迹。

- `PerGlyph` 分别调整每个已定位字形的姿态。若已持有独立字形的轮廓，可直接调用 `sketchGlyphOutlines`。
- `JoinedRun` 先合并整段墨迹，再沿同一条基线变形，适合连写字母和附标。参见[连写文字的几何精度](../docs/ARCHITECTURE.md#连写文字的几何精度)。

`skGlyphJitter` 控制姿态变化，`skRoughness` 控制轮廓扰动。两者都取零时保持原坐标。`skGlyphMode` 可选实心、空心轮廓或带轮廓的排线。

**公式。** `sketchFormula style origin em formula` 以 `origin` 为公式局部原点。`em` 为有限正数，控制变形和笔宽，公式的排版尺寸由 `formula` 决定。各部件共用同一变形，长边补入采样点，使分数线和根号横线跟随手写起伏。

| 公式部件 | 手绘结果 |
| --- | --- |
| `FormulaGlyphs` | 使用已排版的字形段，保留位置和颜色。 |
| `FormulaPath` | 保留原填充规则与描边。 |
| `FormulaStamp` | 将矢量资产的填充区域合并为单色轮廓，按印章宽高与偏移放回公式。优先使用 `stampColor`，缺省用深色墨水。位图无法提取矢量区域。 |

```haskell
shadeRegion :: C.Region2 -> C.Draw [C.OverlayNode]
shadeRegion = sketchRegion (sketchPencil 17) 1 (Just steelBlue) Nothing

joinedLabel :: C.TextSpec -> String -> C.Draw (C.TextMetrics, [C.OverlayNode])
joinedLabel spec = sketchText (sketchTitleHatch 64) JoinedRun spec (10,32) inkBlack

handwrittenIntegral :: C.Draw [C.OverlayNode]
handwrittenIntegral = do
  asset <- F.latex "$\\displaystyle\\int_0^\\infty e^{-x^2}\\,dx=\\frac{\\sqrt{\\pi}}{2}$"
  let (w,h) = C.assetSizePt asset
      stamp = C.StampedAsset2D 0 0 w h asset (Just inkBlack)
      formula = F.Formula (F.InkOnly w h) [F.FormulaStamp stamp]
  sketchFormula (sketchGlyph 29) (10,12) 12 formula
```

### 手绘验收

从仓库根目录运行。第一条命令检查接口示例、几何和导出结果，第二条保留[手绘海报](demos/SketchShowcase.hs)的 PDF 和同名 SVG。

```sh
python3 -B lab/scripts/check_lab.py --all
python3 -B lab/scripts/mathdraw-lab lab/demos/SketchShowcase.hs --target figure -o review/lab/28_sketch_showcase.pdf --both
```

| 对象 | [回归测试](test/Regressions.hs)与审阅要点 |
| --- | --- |
| 排线连接与覆盖 | 12 × 12 pt 正方形中挖去 `[4,8] × [4,8]` 方孔，间距 4 pt 的折返线不得穿孔。10 × 500 pt 矩形按 1 pt 间距排线，末行应到达 `y = 499.5`。 |
| 布尔区域 | `regionProbe` 核对并、交、差、异或、孔中岛和连接两块区域的 2 pt 窄桥。排线宽 5 pt、间距 4 pt。空区域和无画笔时均无墨迹。 |
| 导出像素 | [`check_region_ink`](scripts/check_lab.py) 用 Poppler 和 librsvg 按 8 像素/pt 渲染 PDF 和 SVG，与解析矩形集合比较。排除页面外框和轮廓上 1 像素的抗锯齿带，分别检查内侧漏画和外侧溢墨。 |
| 连写与定位 | `joinedArabic` 对 `الرياضيات والهندسة` 单句、八次重复及带附标和首尾空格的文字，比较显式脚本与自动推断的结果。零扰动时逐点核对墨迹坐标，排线裁剪与第一笔轮廓重合。`shapedText` 另查拉丁、中文、希伯来文和纯空白。 |
| 公式与标注 | `formulaInk` 核对字形、描边和缩放印章。`mapArrow` 的实心箭头在嵌套裁剪与四种填充下均须保留。 |

合订本第 117 页的第 01 栏展示四种布尔区域。第 02 栏 C 行对照连写阿拉伯文和逐字形希伯来文，E 行对照高斯积分的 LaTeX 原稿与手绘稿，重点核对上下限、指数、根号和分数线。第 04 栏的流形映射应有实心箭头。第 118 页 B 图使用另一种选择条件，见[投影变换六例](../docs/ARCHITECTURE.md#投影变换六例)。

### 投影笔迹

[Sketch.hs](src/MathDraw/Lab/Sketch.hs) 中两支笔均交给 `MathDraw.Core.rewrite`。`sketchPen` 选择 `StrokeForm`，`hatchShadow` 在 `makeBands` 之后选择 `BandForm`。色带按编号除以级数分档，阈值为 0.25、0.5。常量场取实际亮度。排线间距和笔宽按 pt 指定，须为有限正数。

两者的签名均为 `SketchStyle -> C.PaintView -> Either C.DrawError C.Edit`。

例如，`firstCurve` 只保留第二个面板中输入序号为 0 的曲线的可见描边。`drawRims` 在原位置改写可见轮廓，保留其余内容。

```haskell
firstCurve :: C.BoxTransform
firstCurve = C.keepOnly (C.allOf
  [ C.atPanel [1], C.fromNode (C.CurveAt 0), C.visiblePen
  , C.roles [C.CurveRole], C.formIs C.StrokeForm ])

drawRims :: C.Box2D -> C.Draw C.Box2D
drawRims panel =
  let rims = C.allOf [C.roles [C.OutlineRole], C.formIs C.StrokeForm, C.visiblePen]
  in C.transformBox (C.rewrite rims (sketchPen (sketchPencil 11))) panel
```

内核保持裁剪、父组透明度、虚线相位和原画序。完整案例见 [BoxTransformShowcase](demos/BoxTransformShowcase.hs) 和[六页验收表](../docs/ARCHITECTURE.md#投影变换六例)。

---

## 19. `MathDraw.Lab.Picture` — 声明式二维与三维作图 EDSL（需显式导入）

面向入门与快速构图的 TikZ 风格声明式作图模块，同时提供 `picture3d`（`Pic3D ()`）、`picture2d`（`Pic2D ()`）与无坐标轴自由画布 `canvas2d`（`Canvas2D ()`），不从 `MathDraw.Lab` 重导出，以避免与底层 `Style`/`Geometry`/`Calculus` 同名符号冲突。用户文件只需 `import MathDraw.Lab.Picture`，无需任何 `LANGUAGE` 扩展声明。

| 分类 | 接口 | 说明 |
| :--- | :--- | :--- |
| 入口与导出 | `Figure`、`Pic3D`、`picture3d`、`Pic2D`、`picture2d`、`Canvas2D`、`canvas2d`、`savePdf`、`saveSvg` | `picture3d :: [SceneOpt] -> Pic3D () -> Figure`；`picture2d :: [PlotOpt] -> Pic2D () -> Figure`；`canvas2d :: [CanvasOpt] -> Canvas2D () -> Figure`；`savePdf` / `saveSvg` 读取 `MATHDRAW_SOCKET` 导出成品。 |
| 共享与三维场景选项 | `SceneCanvasOpt`、`size`、`postProcess`、`SceneOpt`、`LightPreset`、`HiddenStyle`、`view`、`eyeAt`、`camRadius`、`autoFit`、`lighting`、`studio`、`soft`、`dramatic`、`flat`、`background`、`hiddenLine`、`autoHidden`、`dashedHidden`、`noHidden`、`penAndWash`、`engraving`、`sketchOnly`、`compactIso` | `size` 与 `postProcess` 同时适用于 `picture3d`、`picture2d` 与 `canvas2d`；其余选项控制三维视角、自动取景、预设光照、隐线策略及 `Core.transformBox` 风格预设。 |
| 二维绘图选项 | `PlotOpt`、`textbook`、`monograph`、`scientific`、`xrange`、`yrange`、`xticks`、`yticks`、`showGrid`、`plotTitle`、`axisLabels`、`asymptotes`、`showLegend` | 映射 `MathDraw.Lab.Theme` 出版主题与坐标范围、刻度、网格、标题、渐近线及图例开关。 |
| 三维原语与逃生口 | `SurfaceResult`、`surface`、`surfaceNum`、`plane`、`sphere`、`cylinder`、`draw`、`curve`、`node`、`nodeWith`、`mathNode`、`textNode`、`rawItem`、`rawShape` | `surface` 通过多态 `Dual` 自动微分求精确法向；`surfaceNum` 接受普通 `Double` 函数；`node` 自动识别 `$...$` 数学公式与普通文本；`rawItem`/`rawShape` 直接嵌入底层 `Item3D`/`Shape3D`。 |
| 二维原语与逃生口 | `plot`、`shade`、`point2d`、`node2d`、`node2dWith`、`rawPlot` | `plot []` 自动沿用主题线型/墨色层级（支持 `monograph` 实线/虚线/点线自动递增），也可显式传颜色、线宽、虚线和 `legendLabel`；`shade` 填充积分阴影，`point2d` 标点，`node2d`/`node2dWith` 放置内联 LaTeX 标签，`rawPlot` 透传底层 `Plot2D` 组合子。 |
| 自由二维画布选项 | `CanvasOpt`、`bounds`、`padding`、`canvasBg`、`handDrawn` | 无坐标轴自由二维矢量画布；默认按几何内容自动等比取景（保证圆不变形），`handDrawn` 一键切换为手绘排线风格同时保留清晰公式。 |
| 自由二维原语与逃生口 | `draw2d`、`circle`、`arc`、`polygon`、`dot2d`、`label2d`、`label2dWith`、`rawOverlay` | 支持折线/箭头、圆、圆弧/扇形、多边形、标点、自动识别 `$...$` 的 LaTeX/文本标签及底层 `OverlayNode` 逃生口。 |
| 路径拼接 | `Path3`、`ToPath3`、`(.--)`、`polyline`、`closed` | 用 `(0,0,0) .-- (1,0,0) .-- (1,1,0)` 链式构造三维折线或闭合多边形。 |
| 分域选项与类型约束 | `Target`、`OptKind`、`Allows`、`Opt`、`fill`、`stroke`、`thin`、`medium`、`thick`、`veryThick`、`width`、`dashed`、`dotted`、`dashPattern`、`arrow`、`bothArrows`、`matte`、`glossy`、`glass`、`opacity`、`grid`、`noOutline`、`outlineWidth`、`domain`、`domain2`、`samples`、`samples2`、`extent`、`hiddenDashed`、`noHiddenStroke`、`fontSize`、`offset2d`、`legendLabel` | 编译期按目标原语校验合法选项组合，误配选项会输出可读的 `TypeError` 提示。 |
| 调色板与颜色 | `ColorLike`、`rgb`、`rgba`、`red`、`blue`、`teal`、`skyBlue`、`orange`、`amber`、`green`、`navy`、`gray`、`ink`、`white` | 既可直接作为选项传入，也可作为 `fill`/`stroke` 的颜色参数。 |

```haskell
pictureDemo :: Figure
pictureDemo = Pic.picture3d [Pic.view 60 30, Pic.lighting Pic.studio, Pic.engraving] $ do
  Pic.surface [Pic.domain2 (-2, 2) (-2, 2), Pic.fill Pic.teal] (\x y -> 0.4 * x * y)
  Pic.plane   [Pic.glass 0.45, Pic.fill Pic.skyBlue] (0, 0, 0) (0, 0, 1)
  Pic.draw    [Pic.red, Pic.thick, Pic.arrow] $ (0, 0, 0) Pic..-- (1.5, 1.0, 1.2)
  Pic.sphere  [Pic.fill Pic.orange] (0, 0, 0.8) 0.35
  Pic.node    (0, 0, 1.45) "$z = 0.4xy$"

picture2dDemo :: Figure
picture2dDemo = Pic.picture2d [Pic.size 280 205, Pic.monograph, Pic.xrange (-3.5, 3.5), Pic.yrange (-1.15, 1.15)] $ do
  Pic.plot [] (\x -> exp (-0.35 * x * x) * sin (3 * x))
  Pic.plot [] (\x -> exp (-0.35 * x * x))
  Pic.plot [] (\x -> negate (exp (-0.35 * x * x)))
  Pic.node2d (-3.48, 0.90) "$f(x) = e^{-0.35x^2}\\sin 3x$"

canvas2dDemo :: Figure
canvas2dDemo = Pic.canvas2d [Pic.size 240 200, Pic.handDrawn] $ do
  Pic.circle [Pic.dashed, Pic.gray, Pic.thin] (0, 0) 1.0
  Pic.polygon [Pic.fill Pic.skyBlue, Pic.opacity 0.25, Pic.stroke Pic.blue] [(-0.8, -0.5), (0.8, -0.5), (0.0, 0.9)]
  Pic.arc [Pic.fill Pic.orange, Pic.opacity 0.3, Pic.stroke Pic.red] (0, 0) 0.35 0 60
  Pic.draw2d [Pic.red, Pic.thick, Pic.arrow] [(0, 0), (0.7, 0.6)]
  Pic.dot2d [Pic.ink] (0, 0)
  Pic.label2d (0.0, 1.05) "$O$"
```
