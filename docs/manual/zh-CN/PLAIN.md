# MathDraw Plain 格式库参考（`MathDraw.Plain`）

> English version: [`PLAIN.md`](../en/PLAIN.md)

`MathDraw.Plain` 是建立在 `MathDraw.Core` 上的 Haskell2010 模块，提供预设、纯函数管道、向量与矩阵运算、解析采样和二维排版。

## 1. 架构与模块接口

该模块借鉴 `plain.tex` 的方式。可以先选用预设，再按图形需要修改对应的记录字段。

> **两份手册怎么配合使用？** 日常绘图优先直接使用 `MathDraw.Plain`（本手册）；仅在需要底层不可约原语或查阅完整记录字段列表时再查 [`PRIMITIVES.md`](PRIMITIVES.md)。绘制教科书/论文示意图的常见范式与避坑技巧（正交布局相机、居中标注、任意斜平面与绕序排查）见 [`COOKBOOK.md`](COOKBOOK.md)。

- **单行导入入口**：`import MathDraw.Plain` 完整重导出 `MathDraw.Core`、`MathDraw.Core.Tuning` 与 `MathDraw.Core.Dual`，并提供本手册列出的辅助符号。
- **原生 Core 载体**：所有 `Plain` 辅助函数构造或变换的都是标准 `MathDraw.Core` 值（`Mesh3D`、`Curve3D`、`Scene3D`、`ViewSpec`、`Box2D`、`Draw a`）。可随时与底层 `Core` 原语及记录构造子自由混用，无需任何转换。
- 按名称可找到常用操作。`default*` 提供预设，`with*` 更新记录，`*Node` 构造场景，`sample*` 执行采样。

### 设计约定

- **场景与视图分离**：`Scene3D` 仅承载三维几何、贴图、标注、标记与二维叠层（`Monoid` 即列表拼接）；`ViewSpec` 承载相机、光照、渲染可见性/雾效与可选 `TuningSpec`。`(|>)` 仅用于纯记录链式变换，不会向 `Scene3D` 引入隐式可变状态。
- `defaultCylinder` 和 `defaultSphere` 的中心在原点。`defaultCone` 的底面中心在原点，并沿 `+Z` 方向延伸。
- **仅不透明轮廓默认**：`defaultRender` 对曲线采用 `HiddenLine`，对网格轮廓采用 `OpaqueOnly`，与标准出版级消隐配置一致。
- **参数顺序**：纯修改器（`with*`、`withAlpha`、`mixColor`、`vScale`、`vLerp`、`hcatSep`、`vcatSep`、`padBox`）均以配置参数在前、目标值在后，便于配合 `(|>)` 链式书写与部分应用。

### 快速上手：从零到第一张图

下例绘制一条线段、一个倾斜三角形和一个以原点为球心的球体，输出 `first.pdf`。

```haskell
module Main (main) where

import MathDraw.Plain

main :: IO ()
main = runMathDrawDefault work >>= either (error . show) pure
  where
    work = do
      tri <- meshPolyhedron [(0, 0, 0), (1.4, 0, 0), (0.5, 1.2, 0.8)] [[0, 1, 2]]
      ball <- meshSphere defaultSphere { sphRadius = 0.35 }
      let scene = seg3d (strokeSolid ink 1.0) Nothing (-1, 0, 0) (1.6, 0, 0)
               <> meshNode tri defaultMaterial (silSolid (strokeSolid ink 0.8))
               <> meshNode ball defaultMaterial noSilhouette
      panel <- renderScene defaultView (Viewport (mm 80) (mm 60)) scene
      pdf "first.pdf" panel
```

### 完整示例：平面剖切与管道组合

在 Cabal 可执行目标中添加 `directory` 依赖，以使用 `createDirectoryIfMissing`。

```haskell
module Main (main) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)

build :: FilePath -> Draw ()
build outPdf = do
  cyl <- meshCylinder defaultCylinder { cylCenter = (1.0, 0.0, 0.0) }
  cut <- meshSplit defaultSplit { splitSolver = SolverLightCut } (PlaneCutter (planeXY 0.65) defaultPlaneCut) cyl

  let mat = defaultMaterial
        |> withBaseColor (rgba 0.70 0.78 0.87 0.56)
        |> withTransparency PerSheetGroup
      sil = silSolid (strokeSolid (rgba 0.14 0.18 0.24 0.90) 0.75)
      scene = meshNode (splitNegative cut) mat sil
           <> meshNodeAt (matTranslate (0.0, 0.0, 0.65)) (splitPositive cut) mat sil
      view = defaultView
        |> withCamera defaultCamera
        |> withTuning (Just defaultTuning { tunPanelBorderWidthPt = 0.0 })

  panel <- renderScene view (Viewport (mm 80) (mm 90)) scene
  pdf outPdf panel

main :: IO ()
main = do
  createDirectoryIfMissing True "review"
  runMathDrawDefault (build "review/demo.pdf") >>= either (error . show) pure
```

## 2. 导出符号清单

### 2.1 重导出模块与管道运算符

```haskell
infixl 8 |>
(|>) :: a -> (a -> b) -> b
```

- `(|>)` 为左结合反向函数应用（`x |> f = f x`），优先级为 8，高于 `(<>)`（`infixr 6`）而低于函数应用，可在 `Scene3D` 组合表达式中直接内联链式记录修改而无需额外括号。

### 2.2 物理单位与颜色

```haskell
pt   :: Double -> Double
mm   :: Double -> Double
cm   :: Double -> Double
inch :: Double -> Double

rgb       :: Double -> Double -> Double -> Color
rgba      :: Double -> Double -> Double -> Double -> Color
gray      :: Double -> Color
withAlpha :: Double -> Color -> Color
mixColor  :: Double -> Color -> Color -> Color
black     :: Color
white     :: Color
ink       :: Color
```

- 单位换算函数将物理长度转换为 PostScript 点（`1 inch = 72 pt`，`1 mm = 72 / 25.4 pt`，`1 cm = 72 / 2.54 pt`）。
- `rgb` 与 `gray` 生成不透明 sRGB 颜色（`alpha = 1.0`）；`rgba` 是 `Color` 的同义词。
- `withAlpha a c` 替换透明度通道。`mixColor t c1 c2` 对 RGBA 四个通道分别计算 `(1 - t) * c1 + t * c2`。插值时取 `t` 在 `[0,1]` 内，两个函数都不截断输入。
- `ink` 为出版级深墨色（`Color 0.11 0.14 0.19 1.0`）。

MathDraw 接口的 `pt` 为 PostScript 点（bp）。在 TeX 中同尺寸对应 `bp`。1 in = 72 bp = 72.27 TeX pt。

### 2.3 三维向量、平面与 4×4 变换

```haskell
-- 3D vector algebra
vAdd    :: Vec3 -> Vec3 -> Vec3
vSub    :: Vec3 -> Vec3 -> Vec3
vScale  :: Double -> Vec3 -> Vec3
vDot    :: Vec3 -> Vec3 -> Double
vCross  :: Vec3 -> Vec3 -> Vec3
vNormSq :: Vec3 -> Double
vNorm   :: Vec3 -> Double
vUnit   :: Vec3 -> Vec3
vLerp   :: Double -> Vec3 -> Vec3 -> Vec3

-- Planes ax + by + cz + d = 0
planeXY              :: Double -> Plane3D
planeXZ              :: Double -> Plane3D
planeYZ              :: Double -> Plane3D
planeFromPointNormal :: Pt3 -> Vec3 -> Plane3D

-- Column-major 4x4 affine matrices
matIdentity   :: Mat4
matTranslate  :: Vec3 -> Mat4
matScale      :: Double -> Mat4
matScaleXYZ   :: Vec3 -> Mat4
matRotateX    :: Double -> Mat4
matRotateY    :: Double -> Mat4
matRotateZ    :: Double -> Mat4
matRotateAxis :: Vec3 -> Double -> Mat4
matMul        :: Mat4 -> Mat4 -> Mat4
matApplyPt    :: Mat4 -> Pt3 -> Pt3
matApplyVec   :: Mat4 -> Vec3 -> Vec3
```

- 当输入向量模长 `<= 1.0e-12` 时，`vUnit` 返回 `(0.0, 0.0, 0.0)` 以避免产生 `NaN`。
- `planeXY z0`、`planeXZ y0` 与 `planeYZ x0` 分别表示法向沿正坐标轴的平面 `z = z0`、`y = y0`、`x = x0`；`planeFromPointNormal p n` 会通过 `vUnit` 归一化 `n`。要得到有效平面，法向量长度须大于 `1.0e-12`。
- 矩阵构造器返回 16 元列主序矩阵。旋转角以弧度计。`matRotateAxis` 采用罗德里格斯公式，轴向量长度大于 `1.0e-12` 为调用前置条件（零向量或近似零向量不会报错也不会返回单位阵，而会退化为对角 `cos a`；轴可能退化时请自行改用 `matIdentity`）。变换用于场景时，通过 `meshNodeAt` 或 `nodeTransform` 设置。
- `matMul a b` 计算标准矩阵乘积 `a * b`（先施加 `b`，再施加 `a`）。`matApplyPt` 施加完整仿射变换（含平移），`matApplyVec` 仅施加左上角 3×3 线性部分。

### 2.4 规范默认记录

```haskell
defaultCamera      :: CameraSpec
defaultLighting    :: LightingSpec
defaultRender      :: RenderSpec
defaultTuning      :: TuningSpec
defaultView        :: ViewSpec
defaultMaterial    :: MaterialSpec
defaultSilhouette  :: SilhouetteSpec
defaultCylinder    :: CylinderSpec
defaultSphere      :: SphereSpec
defaultCone        :: ConeSpec
defaultLoft        :: LoftSpec
defaultExtrude     :: ExtrudeSpec
defaultSweep       :: SweepSpec
defaultRevolve     :: RevolveSpec
defaultSplit       :: SplitSpec
defaultPlaneCut    :: PlaneCutSpec
defaultImplicitCut :: ImplicitCutSpec
defaultBool        :: BoolSpec
defaultMeshImport  :: MeshImportSpec
preserveMeshCoordinates :: MeshImportSpec
defaultFlatten     :: AssetFlattenSpec
defaultTextSpec    :: TextSpec
defaultParagraph   :: Double -> ParagraphSpec
assetText          :: TextSpec -> Color -> String -> Draw Asset2D
stampWrappedLine   :: Color -> Pt2 -> WrappedLine -> Draw (Maybe StampedAsset2D)
overlayWrappedText :: Color -> Pt2 -> WrappedText -> Draw Overlay2DLayer
wrappedTextStamps  :: TextSpec -> ParagraphSpec -> Color -> Pt2 -> String -> Draw (ParagraphMetrics, [StampedAsset2D])
defaultPdfSpec     :: PdfSpec
defaultSvgSpec     :: SvgSpec
pdf                :: FilePath -> Box2D -> Draw ()
defaultWrap        :: WrapSpec
defaultWrapStyle   :: WrapStyle
defaultSsi         :: SsiSpec
```

| 符号 | 类型 | 默认字段值 |
| --- | --- | --- |
| `defaultCamera` | `CameraSpec` | `camEye = (7.4, 5.4, 3.6)`、`camTarget = (0.95, 0.0, 0.32)`、`camFovDeg = 35.0`、`camOrthoHalfHeight = Nothing`、`camNear = Nothing`、`camFar = Nothing` |
| `defaultLighting` | `LightingSpec` | `lightDir = (1.2, 1.0, 2.0)`、`lightAmbient = 0.34`、`lightDiffuse = 0.66` |
| `defaultRender` | `RenderSpec` | `curveVisibility = HiddenLine`、`outlineVisibility = OpaqueOnly`、`bgColor = Nothing`、`renderFog = Nothing` |
| `defaultTuning` | `TuningSpec` | `tunHlrRayBias = 0.0025`、`tunHlrRayBiasMin = 0.012`、`tunHlrPierceEps = 1.0e-4`、`tunSilOpenRayBias = 0.004`、`tunSilSmoothNormBias = 0.0015`、`tunSilSmoothViewBias = 0.0004`、`tunSilCornerSplitDeg = 41.4`、`tunSilSimplifyPt = 0.35`、`tunRasterMaxPx = 420`、`tunAntiSeamBevelPt = 0.18`、`tunPanelBorderWidthPt = 0.5`、`tunVisibilityBudget = 536870912`（每视图投影面可见性工作区，字节） |
| `defaultView` | `ViewSpec` | `viewCamera = defaultCamera`、`viewLighting = defaultLighting`、`viewRender = defaultRender`、`viewTuning = Nothing` |
| `defaultMaterial` | `MaterialSpec` | `matBaseColor = Color 0.70 0.78 0.87 0.56`、`matBackColor = Nothing`、`matSpecular = 0.18`、`matShininess = 24.0`、`matCreaseAngleDeg = 32.0`、`matCelBands = Nothing`、`matMeshEdge = Nothing`、`matTransparency = PerSheetGroup`、`matShading = Faceted` |
| `defaultSilhouette` | `SilhouetteSpec` | `visibleOutline = Nothing`、`hiddenOutline = Nothing` |
| `defaultCylinder` | `CylinderSpec` | `cylCenter = (0.0, 0.0, 0.0)`、`cylRadius = 1.0`、`cylZMin = -2.0`、`cylZMax = 2.0`、`cylUSegs = 48`、`cylVSegs = 12`、`cylCapped = True` |
| `defaultSphere` | `SphereSpec` | `sphCenter = (0.0, 0.0, 0.0)`、`sphRadius = 2.0`、`sphUSegs = 48`、`sphVSegs = 24` |
| `defaultCone` | `ConeSpec` | `coneCenter = (0.0, 0.0, 0.0)`、`coneBottomRadius = 1.0`、`coneTopRadius = 0.0`、`coneHeight = 2.0`、`coneUSegs = 48`、`coneVSegs = 12`、`coneCapped = True`、`coneApexEpsRatio = 0.0` |
| `defaultLoft` | `LoftSpec` | `loftUSegs = 32`、`loftVSubdivs = 1`、`loftClosedU = True`、`loftSmoothV = True` |
| `defaultExtrude` | `ExtrudeSpec` | `extrudeHeight = 1.0`、`extrudeVSegs = 1`、`extrudeCapped = True` |
| `defaultSweep` | `SweepSpec` | `sweepCap = True`、`sweepClosed = Nothing`、`sweepClosureEps = 1.0e-4` |
| `defaultRevolve` | `RevolveSpec` | `revolveClampFull = True`、`revolveClosedV = False`、`revolveCapEnds = False` |
| `defaultSplit` | `SplitSpec` | `splitSolver = SolverAuto`、`splitCreaseAngleDeg = 32.0` |
| `defaultPlaneCut` | `PlaneCutSpec` | `planeCutCap = True`、`planeCutEps = 1.0e-8` |
| `defaultImplicitCut` | `ImplicitCutSpec` | `implicitCutEdgeLength = Nothing`、`implicitCutLevel = 0.0`、`implicitCutTolerance = Nothing` |
| `defaultBool` | `BoolSpec` | `boolSolver = SolverAuto`、`boolCreaseAngleDeg = 35.0` |
| `defaultMeshImport` | `MeshImportSpec` | `importCreaseAngleDeg = 35.0`、`importRecomputeNormals = False`、`importNormalizeUnit = True` |
| `preserveMeshCoordinates` | `MeshImportSpec` | 其余导入选项不变；`importNormalizeUnit = False`。 |
| `defaultFlatten` | `AssetFlattenSpec` | `flattenCurveSteps = 10` |
| `defaultTextSpec` | `TextSpec` | `TextSpec (FontSpec BundledFont 0 []) (ShapingSpec [] Nothing Nothing Nothing) 10` |
| `defaultParagraph` | `Double -> ParagraphSpec` | `ParagraphSpec maxW AlignLeft 1.0 6.0 WrapOptimalFit True` |
| `defaultPdfSpec` | `PdfSpec` | `PdfSpec PdfPreferEmbedded Nothing` |
| `defaultSvgSpec` | `SvgSpec` | `SvgSpec 0 0`（从 `MathDraw.Core` 重新导出） |
| `defaultWrap` | `WrapSpec` | `wrapLift = 0.015`、`wrapSubdivMax = 0.04` |
| `defaultWrapStyle` | `WrapStyle` | `wrapOpacity = 1.0`、`wrapTint = Nothing`、`wrapBack = HideBack` |
| `defaultSsi` | `SsiSpec` | `ssiBbox = ((-2.5, -2.5, -2.5), (2.5, 2.5, 2.5))`、`ssiGridRes = 24`、`ssiTimeoutMs = Nothing`、`ssiMaxNewtonIters = 12`、`ssiTol = 1.0e-10`、`ssiMaxTraceSteps = 4000`、`ssiRequireSymbolic = False` |

导入装配体或实测模型时，可用 `meshImport preserveMeshCoordinates "board.obj"`。
默认展示预设会对普通模型逐件居中，并把各自最长边缩放到 2；分别导入宽 100 和 10 个单位的两件模型，它们原有的 10:1 尺寸比和相对位置都会丢失。保留坐标预设只是不执行这一步，**不推断文件单位，也不把毫米换算成米**。混合单位的数据须显式换算到同一坐标系，并另存各自的来源单位和位姿。版面坐标使用的 bp（72 bp/英寸）不等于世界坐标单位。

- `viewTuning = Nothing` 使用守护进程的默认调优参数。需要覆盖个别字段时，可传入 `Just (defaultTuning { ... })`。普通渲染的缓存键使用收到的视图配置，显式默认值与 `Nothing` 可能产生不同缓存键。
- 每次投影面排序或覆盖计算都受 `tunVisibilityBudget` 限制。PDF、SVG 和 `transformBox` 读取同一视图设置。守护进程缓存与输出文件另计。

`defaultSsi` 的 `ssiTimeoutMs = Nothing` 表示采用守护进程的 CAS 超时配置，`ssiRequireSymbolic = False` 允许在符号求解失败时使用数值回退。

### 2.5 画笔、轮廓与场景节点构造器

`strokeSolid`、`strokeDashed`、`strokeDotted` 默认圆角、圆帽和斜接上限 4。点线使用线宽作为短划长度。可以更新 Core 记录来选择其他样式。

```haskell
geometryPen :: StrokeStyle
geometryPen = (strokeSolid black 1.35)
  { strokeLineJoin = JoinMiter
  , strokeLineCap = CapButt
  , strokeMiterLimit = 20
  }
```

```haskell
strokeSolid  :: Color -> Double -> StrokeStyle
strokeDashed :: Color -> Double -> Double -> Double -> StrokeStyle
strokeDotted :: Color -> Double -> Double -> StrokeStyle

silSolid     :: StrokeStyle -> SilhouetteSpec
silBoth      :: StrokeStyle -> HiddenStroke -> SilhouetteSpec
noSilhouette :: SilhouetteSpec

meshNode            :: Mesh3D -> MaterialSpec -> SilhouetteSpec -> Scene3D
meshNodeAt          :: Mat4 -> Mesh3D -> MaterialSpec -> SilhouetteSpec -> Scene3D
curveNode           :: Curve3D -> StrokeStyle -> Maybe HiddenStroke -> Scene3D
poly3d              :: StrokeStyle -> Maybe HiddenStroke -> [Pt3] -> Scene3D
seg3d               :: StrokeStyle -> Maybe HiddenStroke -> Pt3 -> Pt3 -> Scene3D
doubleArrowCurve    :: StrokeStyle -> Maybe HiddenStroke -> MarkerKind -> [Pt3] -> Scene3D
wrappedNode         :: Wrapped3D -> Scene3D
labelNode           :: Label3D -> Scene3D
marker3dNode        :: Marker3D -> Scene3D
defaultOverlayLayer :: Overlay2DLayer
overlayFromNodes    :: [OverlayNode] -> Overlay2DLayer
overlayFromPaths    :: [Path2DItem] -> Overlay2DLayer
pathItem            :: [PathCmd] -> Maybe Color -> Maybe StrokeStyle -> Path2DItem
overlayFromStamps   :: [StampedAsset2D] -> Overlay2DLayer
overlayNode         :: Overlay2DLayer -> Scene3D
```

- `strokeDotted c w gap` 将虚线模式设为 `[w, gap]`（点长等于线宽）。
- `meshNode` 以 `matIdentity` 放置网格；`meshNodeAt xf` 设置 `nodeTransform = xf` 而不烘焙顶点。
- `silBoth vis (AboveFills hid)` 让被遮挡的网格轮廓在三维填充之后绘制。`seg3d vis (Just (InScene hid)) p q` 让线段的隐藏笔随场景合成。同一场景可以逐笔选择。`curveNode`、`poly3d`、`seg3d` 和 `doubleArrowCurve` 的隐藏笔均可填 `Nothing` 以省略隐藏段。
- `HiddenLine` 和 `OpaqueOnly` 决定何时使用隐藏笔。要让外部半透明面也触发隐藏轮廓，设置 `outlineVisibility = HiddenLine`。线宽与虚线长度用 bp，笔的不透明度取 `strokeColor` 的 alpha 分量，范围 `[0,1]`。
- `doubleArrowCurve vis hid mk pts` 在 `pts` 两端放置朝外箭头：`ConeMarker3D` 直接复用引擎原生双端箭杆裁剪，二维 `ArrowMarker` 则附加一条零透明度反向伴随曲线以保证主线只绘制一次。

**注意：`meshNode` 与 `meshNodeAt` 返回 `Scene3D`，不是 `MeshNode` 记录。需要记录时使用 `MeshNode` 构造器。**

`defaultOverlayLayer` 不设裁剪，采用 `FillNonZero`，不透明度为 1，节点列表为空。`overlayFromNodes`、`overlayFromPaths` 和 `overlayFromStamps` 使用相同设置。`pathItem` 的填充规则为 `FillNonZero`。

`Overlay2DLayer` 没有 `Monoid` 实例。用 `mconcat (map overlayNode layers)` 合成场景，场景保留列表顺序和每层独立的裁剪域。PDF 和 SVG 在层内按 `overlayNodes` 的顺序绘制路径、贴印和子组。[符号速查](SYMBOLS.md)

SVG 将相邻且同色的不透明矩形合并为完整矩形时保留图层顺序。透明叠加、描边和裁剪均有独立边界。[SVG 输出与复验](../../dev/SVG.md)

### 2.6 记录修改器

```haskell
-- MaterialSpec modifiers
withBaseColor    :: Color -> MaterialSpec -> MaterialSpec
withBackColor    :: Maybe Color -> MaterialSpec -> MaterialSpec
withShading      :: ShadingMode -> MaterialSpec -> MaterialSpec
withTransparency :: TransparencyMode -> MaterialSpec -> MaterialSpec
withMeshEdge     :: Maybe MeshEdge -> MaterialSpec -> MaterialSpec
withSpecular     :: Double -> MaterialSpec -> MaterialSpec

-- ViewSpec modifiers
withCamera   :: CameraSpec -> ViewSpec -> ViewSpec
withLighting :: LightingSpec -> ViewSpec -> ViewSpec
withRender   :: RenderSpec -> ViewSpec -> ViewSpec
withTuning   :: Maybe TuningSpec -> ViewSpec -> ViewSpec

-- RenderSpec modifiers
withBgColor :: Maybe Color -> RenderSpec -> RenderSpec
withFog     :: Maybe FogSpec -> RenderSpec -> RenderSpec

-- CameraSpec modifiers
withOrtho :: Double -> CameraSpec -> CameraSpec
withClip  :: Double -> Double -> CameraSpec -> CameraSpec
```

- 每个修改器更新目标记录的一到两个字段，专为 `(|>)` 管道链式调用设计（例如 `defaultMaterial |> withBaseColor c |> withShading Gouraud`）。
- `withOrtho hh` 设置 `camOrthoHalfHeight = Just hh`；`withClip near far` 同时设置 `camNear = Just near` 与 `camFar = Just far`。

### 2.7 解析与数值参数采样

```haskell
sampleSurface    :: (Dual -> Dual -> (Dual, Dual, Dual)) -> (Double, Double) -> (Double, Double) -> (Int, Int) -> (Bool, Bool) -> Draw Mesh3D
sampleSurfaceNum :: (Double -> Double -> Pt3) -> (Double, Double) -> (Double, Double) -> (Int, Int) -> (Bool, Bool) -> Draw Mesh3D
sampleCurve      :: (Dual -> (Dual, Dual, Dual)) -> (Double, Double) -> Int -> Curve3D
sampleCurveNum   :: (Double -> Pt3) -> (Double, Double) -> Int -> Curve3D
```

- 四个采样函数都将每个方向的分段数取为 `max 1 segs`，并包含两个端点。`sampleSurface` 按 U 变化最快的顺序求值，将位置和 U、V 偏导向量的叉积传给 `meshParamSurface`。周期方向的两个边界样本应重合。
- `sampleSurfaceNum` 将 `paramNormals` 留空（`[]`），交由 `mathdraw-daemon` 根据几何自动估计平滑顶点法向；适用于分段或非可微曲面。
- `sampleCurve` 通过 `evalWithDeriv` 同时填充 `curvePoints` 与解析 `curveTangents`；`sampleCurveNum` 保留 `curveTangents = []`。

### 2.8 相机自动取景

```haskell
fitView               :: Double -> Viewport -> ViewSpec -> Scene3D -> Draw ViewSpec
fitViewFrames         :: Double -> Viewport -> ViewSpec -> [Scene3D] -> Draw ViewSpec
fitViewPreparedFrames :: Double -> Viewport -> ViewSpec -> PreparedScene -> [[NodeUpdate]] -> Draw ViewSpec
```

- `fitView marginPt viewport view scene` 最多执行 8 次 `Core.measureScene`，尝试在视口中居中投影内容并留出 `marginPt` 指定的等距边距。提前收敛门槛为缩放误差小于 0.4%、中心在各轴偏差小于 0.5 bp。达到迭代上限时返回当前视图。
- **取景策略**：严格保留调用方的视线方向（`camTarget - camEye`）与投影模式（正交调整 `camOrthoHalfHeight`，透视保持 `camFovDeg` 并沿视线拉推 `camEye`）；若透视几何体初始位于相机后方（`smBehindCamera == True`）则先自动退回相机，同时精确计入固定 `pt` 尺寸的 `Label3D` 标注盒，并设置安全的 `camNear`/`camFar` 裁剪面。空场景原样返回 `view`。
- `fitViewFrames marginPt viewport view frames` 在每轮迭代中对多帧 `SceneMeasure` 取并集，保证多帧动画共享同一固定相机、无缩放抖动。

- `fitViewPreparedFrames marginPt viewport view prepared updates` 通过同一个准备场景测量所有帧。每帧提供一组节点更新。求出的统一相机可交给 `renderPreparedFrame` 使用。[十二面体样例](../../../examples/plain/stress/DodecaNetDemo.hs)

### 2.9 二维盒排版与默认运行入口

```haskell
hcatSep :: Double -> [Box2D] -> Box2D
vcatSep :: Double -> [Box2D] -> Box2D
grid2D  :: Double -> Double -> [[Box2D]] -> Box2D
padBox  :: Double -> Double -> Box2D -> Box2D

runMathDrawDefault :: Draw a -> IO (Either DrawError a)
```

- `hcatSep` 从左到右排列，纵向居中。`vcatSep` 从上到下排列，横向居中。间距单位为 bp。
- `grid2D gapX gapY rows` 先用 `hcatSep gapX` 独立排列每一行，再用 `vcatSep gapY` 居中叠放各行。需要列对齐时，让各行相应单元格等宽。
- `padBox px py b` 在 `b` 的左右添加 `strutX px`、上下添加 `strutY py`。
- `runMathDrawDefault` 读取环境变量 `MATHDRAW_SOCKET` 中的套接字路径，未设置时默认连接 `/tmp/mathdraw-daemon.sock`。

### 2.10 二维区域与标量场组合子

```haskell
regionFromRings    :: FillRule -> [[Pt2]] -> Draw Region2
regionRect         :: Pt2 -> Pt2 -> Draw Region2
regionDisk         :: Pt2 -> Double -> Int -> Draw Region2
regionHalfPlane    :: Pt2 -> Vec2 -> (Pt2, Pt2) -> Draw Region2
regionFromScalarFn :: Field2Spec -> Double -> (Double -> Double -> Double) -> Draw Region2
regionToPathCmds   :: [ProfileRegion] -> [PathCmd]
paintRegion        :: Maybe Color -> Maybe StrokeStyle -> [ProfileRegion] -> Overlay2DLayer
clipByRegion       :: [ProfileRegion] -> Overlay2DLayer -> Overlay2DLayer
extrudeAsset       :: ExtrudeSpec -> Double -> Asset2D -> Draw Mesh3D
```

- `regionFromRings` 闭合多边形环，在 `Draw` 中以 `defaultFlatten` 调用 `regionFromPath`。`regionRect` 接受两个对角点。`regionDisk center radius n` 采用 `max 3 n` 条边。
- `regionHalfPlane p n bounds` 保留矩形内满足 `(q - p) · n >= 0` 的部分。法向量长度小于 `1e-12` 或矩形面积为零时得到空区域。
- `regionFromScalarFn spec level f` 在包含边界的矩形网格上采样，X 变化最快。每个样本按小端 `Double` 编码，全部装入一份 `ByteString` 后交给 `regionFromField`。
- `paintRegion` 以 `FillNonZero` 填充或描边。`clipByRegion comps layer` 以奇偶路径**替换**该层原有的裁剪。需要两次裁剪取交集时，用 `OverlayGroup` 嵌套图层。
- `extrudeAsset spec h asset` 的 `h` 是二维轮廓在世界坐标中的高度，`extrudeHeight spec` 是沿 Z 轴的拉伸深度。参见[居中字形镂空示例](COOKBOOK.md)。

### 2.11 显示列表变换与动画预设

```haskell
rdoWash           :: RdoProfile
rdoGrid           :: RdoProfile
rdoRim            :: RdoProfile
transformLines    :: RdoProfile -> RdoProfile -> BoxTransform
transformCompact  :: BoxTransform
transformBalanced :: BoxTransform
transformContours :: Int -> StrokeStyle -> BoxTransform
animationSvgSpec  :: SvgSpec
animSpecCompact   :: Int -> MdvaSpec
```

- [MathDraw.Plain](../../../haskell/src/MathDraw/Plain.hs) 的 `rdoWash`、`rdoGrid`、`rdoRim` 分别取 `RdoProfile 0.65 0.5 0.035`、`RdoProfile 0.45 0.5 0.025`、`RdoProfile 0.25 0.25 0.01`。前两项是几何误差上限和坐标量化步长，单位为 pt。第三项是编码代价权重。
- `transformLines grid rim` 分别用 `grid` 化简曲线与网格边、用 `rim` 化简轮廓。`transformContours levels st` 生成亮度等值线并化简线条。用 `<>` 从左到右组合步骤，通过 `transformBox program panel` 执行。
- `transformCompact` 和 `transformBalanced` 先将曲面网格转成 16 或 24 级色带，再化简线条。指数分别为 0.86 和 0.90，除底层色带外的最小连通区域面积分别为 2 和 1 bp²。颜色近似恒定时使用亮度。其余情况下，若 RGB 第一主成分解释的方差不足 96%，两种预设均报 `SCALAR_VARIANCE_TOO_LOW`。
- `shipoutSvg "page.svg" defaultSvgSpec panel` 保持原精度。`animationSvgSpec = SvgSpec 0.075 2` 允许动画网格附加位移不超过 0.075 pt，每个 RGB8 分量最多变化 2 级。静态导出和动画参数均由调用者显式传入。
- `animSpecCompact fps` 接受正整数帧率，使用 `CoordI32PlanarDelta`、`mdvaCoordScale = 16`（量化步长 1/16 bp）、`mdvaGopSize = 60`，启用路径预测、循环播放、纯矢量导出和白色背景。守护进程在 RPC 省略比例时才采用每 bp 128 个刻度，Haskell 预设会显式传入 16。

## 3. 示例集对照

两个目录有部分同题样例，也各有独立的示例。

- `examples/core/{haskell,stress}`：纯 `MathDraw.Core` 实现，不依赖 `MathDraw.Plain`。
- [Plain 示例](../../../examples/plain/)的 `haskell/` 和 `stress/` 使用 `MathDraw.Plain` 的预设和辅助函数。

### 文字和出版

`MathDraw.Plain` 中的 `assetText (defaultTextSpec { textSizePt = 12 }) black "AV"` 只向外层交接资产。相同文字需要度量、轮廓或多种颜色时，直接复用 `shapeText` 的结果。按自然尺寸贴印时，将墨迹框左下角偏移加到基线。默认字号 10 bp，采用标准字偶距和连字，缺字会报错。空格会改变前进量。多行按基线分开排版，见[多行布局测试](../../../haskell/test/TextSpec.hs)；自动换行段落可配合 `wrapText`、`defaultParagraph`、`overlayWrappedText` 和 `wrappedTextStamps`（自动完成基线与墨迹原点补偿）。

`pdf "plot.pdf" panel` 采用首选嵌入模式，丢弃成功报告。需要核对嵌入和映射时，用 `report <- shipoutPdf "plot.pdf" (PdfSpec PdfRequireEmbedded Nothing) panel`。详见[原语手册](PRIMITIVES.md#单段文字与-pdf-策略)。
