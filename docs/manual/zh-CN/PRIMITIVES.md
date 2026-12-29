# MathDraw 核心原语参考（Core / Protocol v14）

> English version: [`PRIMITIVES.md`](../en/PRIMITIVES.md)

`MathDraw.Core` 是一个类 TeX 风格的不可约纯矢量三维数学绘图微核，通过 Unix Domain Socket 上的 MessagePack RPC（Protocol v14）与 `mathdraw-daemon` 通信。

## 1. 架构与模块接口

`mathdraw` 库仅暴露四个纯 Haskell2010 模块（零 `LANGUAGE` 扩展）：

- `MathDraw.Core`：完整的不可约原语集合（下方清单中的 `Draw` 操作 + 4 个纯二维盒排版原语，以及核心类型与访问器）。不含任何默认值（`default*`）、预设、语法糖或向上依赖。
- `MathDraw.Core.Tuning`：面向专家的数值容差与拟合控制（`TuningSpec`，通过 `ViewSpec.viewTuning` 可选挂载）。
- `MathDraw.Core.Dual`：独立的一阶前向自动微分对偶数模块（`Dual`、`constD`、`evalWithDeriv`、`evalSurfaceWithNormal`），用于计算精确解析导数与曲面法向。它有意不被 `MathDraw.Core` 重导出；用户可直接导入 `MathDraw.Core.Dual`，或通过 `MathDraw.Plain` 一并引入。
- `MathDraw.Plain`：直接构建在 `MathDraw.Core` 之上的单文件 `plain.tex` 风格格式库（见 [`PLAIN.md`](PLAIN.md)），独立于未来的 `MathDraw.Std` 格式。

`meshNode`、`rgb` 等常用助手见 [Plain/Core 符号速查](../../dev/SYMBOLS.md)。Haskell 清单的 `Draw` 动作包含 `drawError` 与 `withScope`。会话入口 `runMathDraw` 返回 `IO`，纯构造器、访问器与盒组合子也单独列出。RPC 清单包含线协议生命周期请求，三种基础实体共享 `RegisterPrimitive`。

### 求值模型

- `Draw` 动作即时执行对 `mathdraw-daemon` 的请求，并处理以下本地逻辑：
  - `drawError`：在本地直接短路返回错误，不发 RPC；
  - `withScope`：以 `BeginScope` / `EndScope` 包裹词法句柄固定作用域；
  - 本地参数合法性校验（分段数、`Mat4` 长度、`assetPixels` 缓冲区边界）：在发送 RPC 前即以 `DrawError` 失败返回。
- 纯场景构造子（`Scene3D`、`MeshNode`、`CurveNode`、`ViewSpec`）、不透明 `Box2D` 的排版组合子（`hcat`、`vcat`、`strutX`、`strutY`）以及缓存访问器（`assetSizePt`、`pdfDocPageCount`）均不发送 RPC。

### 参数顺序约定

`meshLoft`、`meshSweep` 和 `meshRevolve` 等网格构造器接受配置记录作为首个参数。其他原语的参数顺序见各自签名。

### 核心载体类型

| 类型 | 角色 |
| --- | --- |
| `Draw a` | 带词法 `withScope` 内存控制的守护进程会话计算 |
| `Mesh3D` | 指向远端有向三角网格（`TriMesh3D`）的不透明句柄 |
| `Curve3D` | 纯三维折线点列及可选的解析切向量列表 |
| `Asset2D` / `PdfDoc` | 矢量、位图或文字资产句柄（缓存物理尺寸）/ 多页 PDF 句柄 |
| `GlyphRun` | 带缓存度量的单段字形句柄，支持度量、轮廓查询和重复贴印 |
| `Wrapped3D` | 附着在带 `ChartDomain` 的 `SurfaceInstance` 曲面上的三维贴图句柄 |
| `Scene3D` | 纯结合性节点列表（`Monoid` 即列表拼接），与相机和光照完全解耦 |
| `ViewSpec` | 相机、光照、渲染可见性/雾效与可选的 `TuningSpec` |
| `Box2D` | 由已渲染面板与固定间距支柱组成的可组合 `pt` 物理排版树 |

### 基础值类型

```haskell
type Pt2     = (Double, Double)
type Vec2    = (Double, Double)
type Pt3     = (Double, Double, Double)
type Vec3    = (Double, Double, Double)
type Mat4    = [Double]                          -- 16-element column-major 4x4 affine matrix
type Plane3D = (Double, Double, Double, Double)  -- ax + by + cz + d = 0

data DrawError = DrawError String String
data Viewport  = Viewport { vpWidthPt :: Double, vpHeightPt :: Double }
data Color     = Color Double Double Double Double  -- sRGB RGBA in [0, 1]
```

- `Mat4` 是包含 16 个元素的列主序仿射矩阵。几何变换、场景节点和准备场景的帧更新均在 Haskell 校验矩阵长度。守护进程按操作验证仿射约束和可逆性，帧更新另要求旋转与平移组成的刚体姿态。

### 前向自动微分

以下类型和函数由 `MathDraw.Core.Dual` 导出，也可通过 `MathDraw.Plain` 导入。`Dual` 依次保存实部和一阶导数。`constD` 将普通数值提升为导数为零的常量。`evalSurfaceWithNormal` 返回曲面点与两个偏导向量的叉积。需要单位法向时须归一化。

```haskell
data Dual = Dual !Double !Double

constD                :: Double -> Dual
dualVal               :: Dual -> Double
dualDeriv             :: Dual -> Double
evalWithDeriv         :: (Dual -> (Dual, Dual, Dual)) -> Double -> ((Double, Double, Double), (Double, Double, Double))
evalSurfaceWithNormal :: (Dual -> Dual -> (Dual, Dual, Dual)) -> Double -> Double -> ((Double, Double, Double), (Double, Double, Double))
```

## 2. 不可约原语清单

### 2.1 运行时会话与作用域

```haskell
withSession :: FilePath -> (Session -> IO (Either DrawError a)) -> IO (Either DrawError a)
runInSession :: Session -> Draw a -> IO (Either DrawError a)
runMathDraw :: FilePath -> Draw a -> IO (Either DrawError a)
withScope   :: ScopeExit a -> Draw a -> Draw a
drawError   :: DrawError -> Draw a

data ScopeExit a = ReleaseAll | TransferToParent (a -> [ResourceRef])
boxResources     :: Box2D -> [ResourceRef]
meshResource     :: Mesh3D -> ResourceRef
regionResource   :: Region2 -> ResourceRef
assetResource    :: Asset2D -> ResourceRef
pdfDocResource   :: PdfDoc -> ResourceRef
glyphRunResource :: GlyphRun -> ResourceRef
wrappedResource  :: Wrapped3D -> ResourceRef
preparedResource :: PreparedScene -> ResourceRef
```

- `runMathDraw` 连接 Unix 套接字并执行 Protocol v14 握手。会话退出时尝试发送 `EndSession` 并关闭连接。连接失败等 I/O 异常可以由调用方捕获。
- `withScope` 创建词法资源作用域。`ReleaseAll` 释放本层引用。`TransferToParent` 从成功结果中选取资源引用，原子交接给直接父作用域。无效或过期引用返回 `INVALID_HANDLE`，对应数据即使仍在 LRU 中也一样。
- `boxResources` 从排版树提取面板引用。例如 `withScope (TransferToParent boxResources) buildFigure` 将排版盒交给外层导出。`meshResource`、`regionResource`、`assetResource`、`pdfDocResource`、`glyphRunResource`（见 2.5 节）、`wrappedResource` 和 `preparedResource` 是纯引用访问器。
- `drawError`：在本地以结构化 `DrawError` 短路终止 `Draw` 计算。

每个 `Session` 使用一条连接，在 `withSession` 回调内依次执行 `runInSession`。并行工作线程各用独立会话。

### 2.2 三维网格构造器

```haskell
meshCylinder     :: CylinderSpec -> Draw Mesh3D
meshSphere       :: SphereSpec -> Draw Mesh3D
meshCone         :: ConeSpec -> Draw Mesh3D
meshParamSurface :: ParamGridSpec -> Draw Mesh3D
meshPolyhedron   :: [Pt3] -> [[Int]] -> Draw Mesh3D
meshRevolve      :: RevolveSpec -> [(Double, Double)] -> (Double, Double) -> Int -> Draw Mesh3D
meshLoft         :: LoftSpec -> [[Pt3]] -> Draw Mesh3D
meshRegion       :: Region2 -> Draw Mesh3D
meshExtrude      :: ExtrudeSpec -> Region2 -> Draw Mesh3D
meshSweep        :: SweepSpec -> Profile2D -> Curve3D -> Draw Mesh3D
meshImport       :: MeshImportSpec -> FilePath -> Draw Mesh3D
```

- `meshPolyhedron vertices faces`：面顶点索引采用 **0 起始**（`0 .. length vertices - 1`），面绕序采用右手定则下的**逆时针（CCW）朝外**约定。
- `meshRegion region` 构建单层平面薄片（非水密，无 UV `ChartDomain`，空区域返回合法空网格）；`meshExtrude spec region` 沿 `+Z` 方向拉伸 `extrudeHeight`（世界单位，空区域亦校验非法拉伸参数，`extrudeCapped = True` 时水密）。
- `meshRevolve opts profileRz angleRange uSegs` 绕 Z 轴旋转 `(r, z)` 轮廓；`revolveCapEnds = True`（默认 `False`）对合法闭合简单正面积截面的非整圆旋转生成两端封口（整圆不加重复盖；开放、自交、零面积或未钳制多圈封口明确报错）。
- `meshParamSurface` 每次请求都传送点阵和法向数组。服务端可按内容复用已注册的网格。可以在同一会话中复用返回的网格句柄，省去反复传送数组。

#### 能力矩阵

| 构造器 | `SurfaceInstance` / `ChartDomain` | `ParameterGrid` 网格线 | 可用于 `meshBool` 的水密性 |
| --- | --- | --- | --- |
| `meshCylinder` / `meshCone` | 是（侧面） | 是 | 当相应的 `cylCapped` 或 `coneCapped` 为 `True` 时 |
| `meshSphere` | 是 | 是 | 是 |
| `meshParamSurface` | 是 | 是 | 当拓扑封闭且无自交时 |
| `meshRevolve` | 是 | 是 | 当整周封闭轮廓或沿轴封闭时 |
| `meshLoft` | 是 | 是 | 当 `loftClosedU = True` 且首末截面均收为极点时 |
| `meshSweep` | 是 | 是 | 当使用 `ClosedProfile` 且封盖或脊线封闭时 |
| `meshPolyhedron` | 否 | 否 | 当为封闭外法向流形时 |
| `meshRegion` | 否 | 否 | 否（平面薄片） |
| `meshExtrude` | 否 | 否 | 当 `extrudeCapped = True` 时 |
| `meshImport` | 否 | 否 | 当输入 OBJ/STL 为封闭水密网格时 |

### 2.3 网格变换、属性与空间算子

```haskell
meshTransform       :: Mat4 -> Mesh3D -> Draw Mesh3D
meshInstanced       :: Mesh3D -> [(Mat4, Maybe (Double, Double, Double))] -> Draw Mesh3D
meshSetVertexColors :: [(Double, Double, Double)] -> Mesh3D -> Draw Mesh3D
meshSplit           :: SplitSpec -> Cutter -> Mesh3D -> Draw SplitResult
meshBool            :: BoolSpec -> BoolOp -> Mesh3D -> Mesh3D -> Draw Mesh3D
meshProject         :: Plane3D -> Maybe Vec3 -> Mesh3D -> Draw Mesh3D
```

- `meshTransform` 将仿射矩阵应用于网格，生成可供后续布尔、切分和包围盒查询的新网格。仅需调整场景中的位置时，可设置 `MeshNode.nodeTransform`。该设置保留原网格句柄。
- 逐顶点颜色（`meshSetVertexColors`）与逐实例颜色（`meshInstanced`）采用不含透明通道的 sRGB `(r, g, b)` 三元组；表面透明度由 `MaterialSpec.matBaseColor` 控制。若颜色列表长度与网格顶点数不一致，`meshSetVertexColors` 返回 `VERTEX_COLOR_LENGTH_MISMATCH`。
- `meshSplit spec (PlaneCutter plane opts) target` 用 `(a,b,c,d)` 表示平面 `a*x + b*y + c*z + d = 0`，切分结果分别保留非正侧和非负侧。`planeCutEps` 是平面归一化后的世界空间距离，须有限且大于零。LightCut 按网格尺度限制实际使用的容差。开放目标或无盖切分可用 `SolverLightCut`，封盖要求截边形成闭环。`SolverManifold` 要求水密目标，封盖且只接受默认平面容差。`SolverAuto` 对平面切刀使用 LightCut，对网格和隐式切刀使用 Manifold。
- 截口回投通过双侧验证后才提交。覆盖、定向或接触检查失败时可保留原切分。轮廓拟合仅应用于已验证的光滑交线，锁定边与离散边保持线段。详见[架构契约](../../dev/ARCHITECTURE.md#kernel-conventions)。
- `meshSplit spec (MeshCutter cutter) target` 基于 `Manifold::split` 用闭流形实体 `cutter` 切分闭流形 `target`，返回 `SplitResult`（`splitPositive = target ∩ cutter` 刀体内部，`splitNegative = target \ cutter` 刀体外部），并经成对共享边界事务保证零裂隙。
- `meshSplit spec (ImplicitCutter eq opts) target` 基于 `Manifold::level_set_with_tolerance` 自动外扩构造闭流形曲面半空间 `{ f(x, y, z) >= level }` 并切分闭流形 `target`，返回 `splitPositive`（`f >= level`）与 `splitNegative`（`f <= level`），支持归一化残差截口精确投影与成对零裂隙边界提交。
- `meshProject plane Nothing m` 执行正交投影；`meshProject plane (Just dir) m` 执行斜投影。

### 三维标量场与顶点更新

```haskell
meshUpdateVertices   :: [Pt3] -> Maybe [(Double, Double, Double)] -> Mesh3D -> Draw Mesh3D
meshFromField3D      :: Field3Spec -> Double -> FieldBoundaryMode -> ByteString -> Draw Mesh3D
meshFromImplicit     :: Field3Spec -> Double -> FieldBoundaryMode -> Int -> ImplicitEq -> Draw Mesh3D
meshSignedDistance3D :: SdfSignMode -> Mesh3D -> [Pt3] -> Draw [Double]
meshSignedField3D    :: SdfSignMode -> Mesh3D -> Field3Spec -> Draw ByteString
```

定义见 [Core/Ops.hs](../../../haskell/src/MathDraw/Core/Ops.hs) 和 [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs)。

- `meshUpdateVertices` 按拓扑顶点顺序提供位置，返回新网格并重算法向，清除原曲面定义。颜色可按拓扑或属性顶点给出。需要已知顶点顺序。
- `Field3Spec` 的尺寸为含端点的采样点数，各轴至少 2，总计最多 16,777,216。小端 f64 按 X 最快、Z 最慢排列。`FieldOpen` 提取等值面，`FieldCapBox` 同时封闭盒面。总计最多 4,000,000 个三角形，超限返回 `MESH_BUDGET_EXCEEDED`。隐式投影步数限制在 0–4，仅用于开放模式（采用盒约束牛顿投影与一环翻面回退，保证顶点不越出采样盒）。
- 距离单位与网格一致，内部为负，表面容差内为正零。`SdfPseudonormal` 强制要求局部拓扑水密网格，开放网格返回 `OPEN_MESH_SDF`（不检查全局自交）；`SdfWindingNumber` 采用广义绕数阈值 0.5，不强制水密——闭合嵌入流形上精确，自交网格上有良好定义，开放网格上平滑退化（仅空网格返回 `EMPTY_MESH`）。例子见 [GenusMorphAnim.hs](../../../examples/plain/haskell/GenusMorphAnim.hs)。

### 2.4 空间求交与查询

```haskell
intersectSurfaces     :: SsiSpec -> ImplicitEq -> ImplicitEq -> Draw SsiResult
intersectCurveSurface :: Curve3D -> Mesh3D -> Draw [Pt3]
meshBounds            :: Mesh3D -> Draw (Pt3, Pt3)
projectPoint          :: CameraSpec -> Viewport -> Pt3 -> Draw (Maybe Pt2)
measureScene          :: CameraSpec -> Viewport -> Scene3D -> Draw (Maybe SceneMeasure)
```

- SSI 网格分辨率为 1–128，超时为正整数毫秒。符号成功须返回 exact 或 candidates_only，数值回退须返回 nil，缺字段或组合错误均拒绝。
- `intersectSurfaces` 返回结构化 `SsiResult { ssiBranches, ssiSingularities, ssiBackend, ssiCompleteness }`，调用 CAS 后端锚定奇点。`ssiBackend` 明确报告 `SsiSymbolic <后端标识>` 或降级时的 `SsiNumericalFallback <原因>`；将 `SsiSpec.ssiRequireSymbolic` 设为 `True` 时，若符号求解不可用或超时会直接返回 `SSI_SYMBOLIC_UNAVAILABLE` 而非静默降级。
- 数值后备追踪正则曲线，孤立相切时允许返回空结果。需要奇点时应要求符号支持，并核对返回的完备性。小于容差可分辨尺度的近切分支也可能遗漏。
- `measureScene cam viewport scene` 按相机投影测量网格顶点、曲线采样点、三维标注和标记的屏幕范围。它计入描边或标记的近似范围，跳过消隐、着色、视口裁剪、二维叠层和曲面贴花。没有有限的三维采样点时返回 `Nothing`。
  - `smInkMin` / `smInkMax` 为未裁剪的屏幕范围，单位为 PostScript 点。有三维采样点但均无法投影时，两者均为 `(0, 0)`。
  - `smDepthRange`：沿视线方向的相机空间深度范围 `(zMin, zMax)`（`camEye` 前方为正，`<= 0` 表示位于相机平面及后方）。
  - `smBehindCamera` 表示透视投影下存在深度不超过近零阈值的采样点。
- 自动取景由 `MathDraw.Plain` 根据 `measureScene` 的结果计算，包含边距、居中和裁剪面设置。[自动取景接口](PLAIN.md#28-相机自动取景)

### 2.5 二维资源构造、导入与访问器

```haskell
assetImport            :: AssetImportKind -> FilePath -> Draw Asset2D
pdfDocOpen             :: FilePath -> Draw PdfDoc
pdfDocPage             :: Int -> PdfDoc -> Draw Asset2D
assetFormula           :: FormulaBackend -> String -> Draw Asset2D
shapeText              :: TextSpec -> String -> Draw GlyphRun
glyphRunFromPositioned :: PositionedRunSpec -> [PositionedGlyph] -> Draw GlyphRun
glyphRunMetrics        :: GlyphRun -> TextMetrics
glyphRunResource       :: GlyphRun -> ResourceRef
glyphRunItems          :: GlyphRun -> Draw [PositionedGlyph]
assetGlyphRun          :: Color -> GlyphRun -> Draw Asset2D
glyphOutline           :: FontSpec -> GlyphId -> Draw [PathCmd]
glyphRunOutlines       :: GlyphRun -> Draw [[PathCmd]]
assetPath              :: [Path2DItem] -> Draw Asset2D
assetSvgPath           :: AssetFlattenSpec -> String -> Maybe Color -> Maybe StrokeStyle -> Draw Asset2D
assetPixels            :: PixelSpec -> ByteString -> Draw Asset2D

assetSizePt            :: Asset2D -> (Double, Double)
pdfDocPageCount        :: PdfDoc -> Int
```

- `AssetAuto` 按扩展名识别 SVG、PNG、JPEG 及 PDF，PDF 返回首页。指定页码时使用 `pdfDocOpen` 和 `pdfDocPage`，页码从 1 开始。`AssetSvg` 与 `AssetImage` 分别直接调用 SVG 和位图加载器。
- `assetFormula` 以自然 10pt 排版字号编译原始文档正文标记（在放置时通过 `Label3D` / `StampedAsset2D` / `UVRect` 缩放），**不会**自动包裹 `$...$` 数学模式：
  - `FormulaLaTeX`：在 `\documentclass[10pt]{article}` + `\usepackage{amsmath,amssymb,graphicx}` + `\pagestyle{empty}` 环境下编译（`latex -no-shell-escape` + `dvisvgm --no-fonts --exact-bbox`）。数学公式需显式写 `$...$`，同时可直接使用文本与 `graphicx` 宏（如 `\textit{...}`、`\rotatebox{角度}{...}`、`\scalebox{...}{...}`）。
  - `FormulaTypst`：在 `auto` 尺寸透明页面与 `10pt` 字号下直接编译原始 Typst 标记（`#set page(width:auto,height:auto,margin:0pt,fill:none)`）。数学公式需显式写 `$...$`，同时可直接使用 `#rotate(...)` 等 Typst 标记。
- `assetPath items` 使用数学坐标（Y 向上）。`assetSvgPath opts d fill stroke` 接受 SVG 的路径数据字符串（Y 向下）。读取完整 SVG 文件用 `assetImport AssetSvg path`。两种路径构造都会展开画笔，紧凑外框包含端帽和斜接尖端。按 `assetSizePt` 的自然尺寸贴印可保留线宽，原路径坐标原点不会作为贴印原点保存。
- `AssetFlattenSpec` 仅有 `flattenCurveSteps` 一个字段。Haskell 的 `encFlattenSpec` 将传入的步数下限设为 2。这个参数也用于 `regionFromPath`。画笔与描边规则见[描边几何](#描边几何)。
- `assetPixels` 接受行主序的 `RGB8` 或 `RGBA8` `ByteString`。宽高须为正，每像素分别占 3 或 4 字节，缓冲区长度须与宽高和格式匹配，最多 128 MiB。生成的素材可用于 `Overlay2DLayer` 或 `wrapOnto`。
- 每个叠放组按 `overlayClipRule` 对所有子项统一裁剪一次，包括图像印章。默认的 `FillNonZero` 会填满同向嵌套的环。需要按嵌套奇偶挖孔时，显式选择 `FillEvenOdd`。三维贴图还保留投影后自身的可见区域。
- `assetSizePt` 与 `pdfDocPageCount` 为纯 $O(1)$ 访问器，直接读取创建时缓存在 Haskell 句柄中的元数据（零 RPC）。

### 2.6 曲面 UV 贴图与展开

```haskell
wrapOnto :: Mesh3D -> UVRect -> WrapSpec -> WrapStyle -> WrapSource -> Draw Wrapped3D
unwrapUV :: Mesh3D -> Viewport -> Maybe UVView -> [UVItem] -> Draw Box2D
```

### 2.7 纯场景组装、视图配置与二维盒排版（4 个纯盒算子）

```haskell
hcat   :: [Box2D] -> Box2D
vcat   :: [Box2D] -> Box2D
strutX :: Double -> Box2D
strutY :: Double -> Box2D
```

- `Scene3D` 仅承载几何节点（`sceneMeshes`、`sceneCurves`、`sceneWrapped`、`sceneLabels`、`sceneMarkers3d`、`sceneOverlays2d`），其 `Semigroup` / `Monoid` 实例为满足结合律的列表拼接。
- `MeshNode` 包含 `nodeMesh`、`nodeTransform`、`nodeMaterial` 与 `nodeSilhouette`：
  - `MaterialSpec` 支持 `matBackColor :: Maybe Color`（独立背面着色）与 `matMeshEdge :: Maybe MeshEdge`（`TriangleEdges StrokeStyle | ParameterGrid StrokeStyle`）。
  - `SilhouetteSpec` 控制 `visibleOutline` 与 `hiddenOutline`。
- `CurveNode` 包含 `curveGeometry :: Curve3D`、`curveVisible`、`curveHidden`、`curveColors` 与 `curveMarkers`：
  - `CurveMarker.markerPos` 表示沿折线的**归一化弧长比例**，自动钳位在 `[0.0, 1.0]`。
  - `ArrowMarker asset w h col` 默认假设二维 `Asset2D` 朝向 **`+X`**，并在屏幕空间旋转以对齐 `markerPos` 处的二维投影切向；`ConeMarker3D` 将三维圆锥底面中心置于曲线上，其局部 `+Z` 轴对齐三维曲线切向（位于起点 `markerPos <= eps` 时反向并裁剪箭杆）。
- `curveHidden` 和 `hiddenOutline` 各自接受 `Maybe HiddenStroke`。`Nothing` 省略隐藏段。曲线默认按 `HiddenLine` 判断遮挡，外部网格轮廓默认按 `OpaqueOnly` 判断遮挡。前者计入半透明面，后者只计入不透明面。轮廓始终处理自身遮挡。
  - `Just (InScene pen)` 把隐藏笔放在实际挡住该段的填充之前绘制，前方的透明面各合成一次，不透明面完全挡住该段。
  - `Just (AboveFills pen)` 在所有三维填充之后绘制隐藏段。它不把可见段改成虚线，也不覆盖随后绘制的二维标注。
  - 两种位置均保留隐藏笔的透明度、线宽和虚线长度（pt）。指定 `curveColors` 时，插值后的顶点色替代笔的 RGB，虚线相位沿投影曲线连续。
  - 例如 `SilhouetteSpec (Just vis) (Just (AboveFills (StrokeStyle (Color 1 0.8 0.3 0.9) 0.32 [1.8, 1.3] JoinRound CapRound 4)))`。需要让半透明的外部零件触发隐藏笔时，设置 `outlineVisibility = HiddenLine`。
- `ViewSpec` 包含 `viewCamera`、`viewLighting`、`viewRender`（`curveVisibility`、`outlineVisibility`、`bgColor`、`renderFog`）与 `viewTuning :: Maybe TuningSpec`：
  - `CameraSpec` 采用**右手坐标系**（`look_at_rh`），默认上方向为 `(0, 0, 1)`（`+Z` 朝上）；当视线方向与 Z 轴近似共线时自动回退至 `(0, 1, 0)`。

### 2.8 渲染与输出

```haskell
renderScene   :: ViewSpec -> Viewport -> Scene3D -> Draw Box2D
renderOverlay :: Viewport -> Overlay2DLayer -> Draw Box2D
shipoutPdf    :: FilePath -> PdfSpec -> Box2D -> Draw PdfReport
shipoutSvg    :: FilePath -> SvgSpec -> Box2D -> Draw ()
shipoutGlb    :: FilePath -> Scene3D -> Draw ()
transformBox  :: BoxTransform -> Box2D -> Draw Box2D
stackBoxes    :: [Box2D] -> Draw Box2D
beginAnim     :: FilePath -> MdvaSpec -> Int -> Draw Word64
pushAnimFrame :: Word64 -> Int -> Box2D -> Draw ()
finishAnim    :: Word64 -> Draw AnimReport
abortAnim     :: Word64 -> Draw ()
shipoutMdva   :: FilePath -> MdvaSpec -> Int -> (Int -> Draw Box2D) -> Draw AnimReport
```

- `Label3D` 将 `Asset2D` 公告牌锚定在三维空间中：资源的**左下角 `(0, 0)`** 对齐至 `project(labelAnchor) + labelOffsetPt`，偏移采用 PostScript `pt` 坐标系（`+X` 向右、`+Y` 向上）。相比之下，`shipoutPdf` 中的 `TexLabel` 会输出配套的 `.pdf_tex` 叠层文件供外部 LaTeX 编译。
- `shipoutSvg path defaultSvgSpec panel` 使用 0.01 pt 网格、0.0001 pt 细节和源三角形的 RGB8 均色。`SvgSpec` 的 `svgMeshErrorPt` 是网格附加位移上限（有限、非负，pt），`svgColorError` 是 RGB8 单通道变化上限（整数 0 到 255）。默认均为 0。参数非法报 `INVALID_SVG_SPEC`。字形轮廓复用，位图保持为图像。见 [SVG 输出](../../dev/SVG.md)。
- `shipoutGlb` 仅导出 `sceneMeshes`，并将 `nodeTransform` 应用到导出的网格顶点和法向（二维叠层、曲线与标注不导出至 `.glb`）。
- `transformBox` 保持原盒的布局和画序。`stackBoxes` 按绘制顺序叠合非空的同尺寸单面板列表。
- 动画 ID 为 `Data.Word.Word64`。在创建会话中结束或取消，工作会话可按从 0 开始的帧号提交。乱序提交需限制在途帧数。`mdvaGopSize > 1` 对多帧使用分组压缩，`mdvaPredictivePaths` 控制路径预测编码。定义见 [Core/Scene.hs](../../../haskell/src/MathDraw/Core/Scene.hs)。
- `shipoutMdva path spec frameCount frameAt` 流式写出纯矢量 MDVA v1.1 二进制动画（要求 `frameCount >= 1` 且 `mdvaFpsNum` / `mdvaFpsDen` 为正）。每帧回调 `frameAt k`（`0 <= k < frameCount`）运行在独立的 `withScope ReleaseAll` 作用域内，推送完成后即时回收该帧临时面板；目标文件经临时文件原子发布，若流式生成中途出错或断连则自动触发 `AbortAnim` 并保留原有文件。生成的 `.mdva` 可配合 `mathdraw wrap-html <IN.mdva> <OUT.html> [--title TITLE]` 封装为自包含 HTML Canvas 播放器。
- 逐帧压缩时可自动选择参考帧差分，网格线也可复用顶点索引。两项优化都保留当前坐标精度和绘制顺序。独立 HTML 以 Base122 内嵌 MDVA 字节。压缩帧要求浏览器原生支持 `DecompressionStream("deflate-raw")`。播放器校验解压长度和帧 CRC。
- MDVA 以 sRGB RGBA8 保留 `Gouraud` 的逐顶点颜色，HTML 播放器在三角形内部插值。`meshPolyhedron` 按面生成法向，相邻面仍可能存在明暗差异。需要连续光照时，可用 `meshParamSurface` 提供平滑法向。


### 选择和改写投影内容

[Core/Transform.hs](../../../haskell/src/MathDraw/Core/Transform.hs) 定义 `transformBox`、`Selection`、`BoxTransform`、`PaintView`、`BandView`、`Edit` 及以下操作和访问器。[Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) 定义 `SvgSpec`、`defaultSvgSpec`、`RdoProfile`、`IsoBandSpec`、`ContourSpec` 和 `ScalarChannel`。[Core/Scene.hs](../../../haskell/src/MathDraw/Core/Scene.hs) 提供 `shipoutSvg` 和 `stackBoxes`。均从 `MathDraw.Core` 导入。

```haskell
allOf, anyOf :: [Selection] -> Selection
exceptFor :: Selection -> Selection
atPanel, atStack, atChild :: [Int] -> Selection
fromNode :: SourceNode -> Selection
roles :: [PaintRole] -> Selection
formIs :: PaintForm -> Selection
visiblePen, hiddenPen, hiddenInScene, hiddenAboveFills :: Selection

keepOnly :: Selection -> BoxTransform
makeBands :: Selection -> IsoBandSpec -> BoxTransform
makeContours :: Selection -> ContourSpec -> BoxTransform
simplifyPaths :: Selection -> RdoProfile -> BoxTransform
rewrite :: Selection -> (PaintView -> Either DrawError Edit) -> BoxTransform
withTransformBudget :: Word64 -> BoxTransform -> BoxTransform

viewSource :: PaintView -> SourceNode
viewRole :: PaintView -> PaintRole
viewForm :: PaintView -> PaintForm
viewPen :: PaintView -> PenClass
viewPanel, viewStack, viewChild, viewDerived :: PaintView -> [Int]
viewStrokeId :: PaintView -> Word64
viewArc :: PaintView -> (Double, Double)
viewPhase :: PaintView -> Double
viewStart, viewEnd :: PaintView -> Endpoint
viewPath :: PaintView -> Maybe Path2DItem
viewBand :: PaintView -> Maybe BandView
bandLevel, bandLevels :: BandView -> Int
bandRange :: BandView -> (Double, Double)
bandColor :: BandView -> Color
bandFillRule :: BandView -> FillRule
bandRegions :: BandView -> [ProfileRegion]
```

下例用 `ink` 保留线条和三维箭头，只简化第二条曲线的可见段。[合订本第 118 页 B 图右栏](../../dev/ARCHITECTURE.md#post-projection-transforms)只保留 `linesOnly` 选中的描边，所以箭头被筛掉，它遮住的线段仍留空。

```haskell
let linesOnly = allOf [roles [CurveRole, OutlineRole, EdgeRole], formIs StrokeForm]
    ink = anyOf [linesOnly, roles [MarkerRole]]
    detail = allOf [linesOnly, visiblePen, fromNode (CurveAt 1)]
    program = keepOnly ink <> simplifyPaths detail (RdoProfile 0.25 0.25 0.01)
result <- transformBox (withTransformBudget (64 * 1024 * 1024) program) panel
shipoutSvg "ink.svg" defaultSvgSpec result
```

- `mempty` 保留全部内容。`p <> q` 先执行 `p`，再让 `q` 匹配当前结果。一次操作只处理进入该步时的命中项。`keepOnly` 删除未命中的绘制内容，填色和描边可独立保留。
- `allOf []` 全选，`anyOf []` 不选，`exceptFor` 取补集。索引从 0 开始。`atPanel` 精确匹配横排和竖排子项路径，空白盒也占位置。`atStack` 匹配从外到内的叠放路径，`atChild` 匹配源对象内部路径。根路径为 `[]`。`fromNode` 匹配场景内相应类别的输入序号。两个共用网格的实例由 `MeshAt` 分开，曲线箭头保留 `CurveAt` 来源并使用 `MarkerRole`。
- `roles` 匹配来源用途，`formIs` 匹配当前形式。`hiddenPen` 选中两种隐藏笔。`viewDerived` 记录派生序号，`viewStrokeId` 标识源笔链，`viewArc` 和 `viewPhase` 分别给出投影弧长区间与起笔虚线相位，单位均为 pt。
- `makeBands` 和 `makeContours` 只接收 `MeshForm`。每片透明度应恒定。级数至少为 1，指数为正，最小面积为非负 pt²，浮点数须有限。`ChannelAutoPca r` 要求 `r` 在 [0,1]，主方向解释的方差比例不足时报 `SCALAR_VARIANCE_TOO_LOW`。常量场只产生一层色带。`bandLevel` 从 0 开始，`bandLevels` 为请求级数，`bandRange` 用标量原单位，`bandRegions` 给出同层互斥的外环及孔洞。
- `simplifyPaths` 只接受 `StrokeForm`。`RdoProfile` 依次为最大几何误差（pt）、坐标步长（pt，0 关闭量化）和编码代价权重，均为有限非负数。色带会改变着色，非零量化与误差预算还会合并相近采样、闭合细缝。几何误差只约束拟合路径，不约束颜色或后端量化。
- `rewrite` 只接收路径或色带。`Right Keep` 保留输入，`Right (Replace [])` 删除，`Replace paths` 按列表顺序原位放回，保留父级裁剪和透明度。裁剪、遮挡、箭头和接续端点受保护。不可证明安全的扩张会报 `UNSAFE_STROKE_EXPANSION`。`Left` 使整个操作失败，原盒仍可使用。
  - **多 `MoveTo` 子路径画笔约定**：当自定义 Brush 需要把一笔替换为多笔相互独立的笔画时，应在 `Replace [...]` 中返回**多个 `Path2DItem`**，而不是在单个 `Path2DItem` 内混入多个 `MoveTo` 子路径。在 `mathdraw-export` 中，`samples()` 与 `motion()` 会把单个 `Path2DItem` 内跨 `MoveTo` 子路径的抬笔跳跃距离也计入投影弧长估计——这只会让裁剪包络偏保守，并非穿帮或正确性缺陷；将独立笔画拆分为多个 `Path2DItem` 可使弧长估计与裁剪包络保持紧凑。
- `withTransformBudget` 以字节计。多处限制和 daemon 的 `--max-transform-mb`（默认 512 MiB）取最小值。0 表示不给工作区。超限报 `TRANSFORM_BUDGET_EXCEEDED`。投影视图另受可见性预算约束。`TransformBox` 用 `Start` 提交全部操作。仅命中回调时返回 `Items`，客户端用 `Resume` 整批回写，`Done` 才发布新布局。单条消息上限 256 MiB。

### 单段文字与 PDF 策略

公开入口在 `haskell/src/MathDraw/Core.hs`。字形操作、类型和写出分别见 `Core/Text.hs`、`Core/Types.hs`、`Core/Scene.hs`。完整程序见 [TextProof.hs](../../../scripts/text_audit/TextProof.hs)，[多行示例](../../../haskell/test/TextSpec.hs)保留空行与末尾换行。

- `shapeText` 使用内置 Liberation Sans 或指定文件。TTC face 从 0 开始，轴采用字体设计坐标。单一方向，特性留空沿用标准字偶距和连字。可显式给出语言、四字母脚本和方向。缺字、控制字符、换行、非法 face 或未知轴报错，无自动字体回退。每段至多 65,536 个字符和 65,536 个字形、256 KiB UTF-8，字体文件上限 64 MiB。
- 物理单位为 PostScript pt，右上为正。字号有限且大于零。基线原点为 (0,0)，下降量为非正数。`inkBounds` 是可选的 (左,下,右,上)。空白可有 advance，纯空白无墨迹，空资产尺寸为一 em 见方。常规资产按墨迹框定尺寸，按自然尺寸贴印时，将墨迹框左、下坐标加到基线。若贴印宽高与自然尺寸不同，先按各轴的缩放比例调整这两个偏移。`glyphRunMetrics` 与 `glyphRunResource` 为本地操作，退出作用域时按需逐层移交 run、资产或布局盒。
- `glyphOutline` 给出单个 GID 的一 em 曲线。`glyphRunOutlines` 返回已定位的物理 pt 曲线，按字形分组，保留二次、三次曲线和空列表。进入布尔或挤出后得到几何，展平精度由消费者决定。
- `glyphRunFromPositioned` 批量接收同一实例的最终原点和二维前进量，不再次塑形。对字号缩放后的局部点 (x,y) 应用 (a x+c y,b x+d y)，再加原点。矩阵有限可逆，offset 已计入原点，逻辑总 advance 单独给出。保留查询返回的实例指纹可检测字体变更。可选原文配合从 0 开始的 UTF-8 半开区间，重复区间表示同一 cluster，去重后必须完整覆盖原文。没有可靠映射时原文和所有区间都传 Nothing。`INVALID_CLUSTER`、`INVALID_GLYPH`、`FONT_MISMATCH`、`TEXT_LIMIT` 等通过 DrawError 返回。
- `PdfOutlines` 输出轮廓，`PdfPreferEmbedded` 首选子集，允许时降级并报告原因，`PdfRequireEmbedded` 要求参与导出预检的语义文字贴印和公告牌成功嵌入。缺少 Unicode 映射仍允许嵌入，报告将对应字形计入 `pdfUnmappedGlyphs`。裁剪相交的文字段按整段统计。权限冲突、限制嵌入、禁止子集或仅位图都保守拒绝。静态 TrueType、CFF、TTC、可变 TrueType 静态化已验证。公式路径、导入 PDF、UV 贴花、挤出和手绘路径保持几何。检查 `pdfEmbeddedGlyphs`、`pdfUnmappedGlyphs` 和实际提取结果，严格嵌入本身不保证可复制。
- `pdfTexLabels = Nothing` 只写 PDF，`Just []` 也写空标签叠层。TexLabel 依次指定从 0 开始的面板、面板内基线坐标与受信任的 LaTeX 文本。请求叠层时，PDF 文件名只允许 ASCII 字母、数字、点、连字符和下划线，且需以 `.pdf` 结尾。LaTeX 文档需加载 `graphicx` 和 `trimclip`，再从能解析底层 PDF 文件名的位置 `\input{plot.pdf_tex}`。报告记录本次输出的实例、子集字节、位置和降级情况。失败不会用空文件替换旧 PDF。
- PDF 导入按页框保留留白，`pdfDocPage` 从 1 开始。导入会重建矢量图形，不能保证保留字体、图片及任意效果。普通和准备场景均按图层顺序绘制，每层按 `overlayNodes` 的顺序绘制路径、贴印和子组。

### 2.9 准备场景与帧

```haskell
prepareScene         :: Scene3D -> Draw PreparedScene
preparedMeshNodes    :: PreparedScene -> [MeshNodeId]
renderPreparedFrame  :: PreparedScene -> ViewSpec -> Viewport -> [NodeUpdate] -> Draw Box2D
measurePreparedFrame :: PreparedScene -> CameraSpec -> Viewport -> [NodeUpdate] -> Draw (Maybe SceneMeasure)

data NodeUpdate = NodeUpdate
  { updateNode      :: MeshNodeId
  , updateTransform :: Maybe Mat4
  , updateMaterial  :: Maybe MaterialSpec
  }
```

`prepareScene` 验证并持有场景与依赖。`preparedMeshNodes` 按输入网格顺序返回不透明节点 ID。每帧每个节点最多更新一次。变换是与 `nodeTransform` 同为列主序的绝对刚体姿态，材质按整条记录替换。省略字段取准备时的值。可以独立测量、渲染和重试各帧。

在 `withScope ReleaseAll` 内渲染并导出，可在帧结束时回收临时面板。同一帧可共用面板输出 PDF 和 SVG。准备场景及帧面板沿用 daemon 缓存预算，回收后仍不足时返回 `CACHE_BUDGET_EXCEEDED`。默认 512 MiB，可用 `mathdraw daemon --max-cache-mb N` 调整。对于原始网格和素材，缓存大小是回收目标。活跃引用仍在使用这些数据时，占用可超过该目标。详见[架构手册](../../dev/ARCHITECTURE.md#prepared-scenes-and-frame-output)。

### 二维正则化区域

```haskell
regionFromPath       :: FillRule -> AssetFlattenSpec -> [PathCmd] -> Draw Region2
regionFromAsset      :: Double -> Asset2D -> Draw Region2
regionFromField      :: Field2Spec -> Double -> ByteString -> Draw Region2
regionBool           :: RegionOp -> Region2 -> Region2 -> Draw Region2
regionComponents     :: Region2 -> Draw [ProfileRegion]
regionSign           :: Region2 -> [Pt2] -> Draw [PointClass]
regionSignedDistance :: Region2 -> [Pt2] -> Draw [Double]
```

- `Region2` 为守护进程托管的不透明正则化二维点集句柄（数学 Y-up：外环 CCW、孔洞 CW，支持空集、多孤岛、孔中岛），自动纳入 `withScope` 词法释放与内容哈希缓存。
- `regionFromPath` 为 Core 唯一路径构造入口，支持曲线自适应展平、未闭合子路径隐式闭合与 `FillNonZero`/`FillEvenOdd` 正则化；`regionFromAsset` 将矢量资产提取为 `Region2`；`regionFromField` 从行主序小端 `f64` 标量场提取 `f(x, y) <= level` 子水平集；`regionBool` 执行并/交/差/异或；`regionComponents`、`regionSign` 与 `regionSignedDistance` 提供分量读取、批量点内外/边界符号分类与基于 2D BVH 的精确带符号欧氏距离查询。

## 3. 守护进程 Protocol v14（`RpcRequest`）

- **会话与作用域**：`RequireProtocol`（`version: 14`）、`BeginScope`、`EndScope`（`transfer`）、`EndSession`
- **三维网格构造**：`RegisterPrimitive`（`Cylinder` / `Sphere` / `Cone`）、`RegisterParamSurface`、`RegisterPolyhedron`、`RegisterRevolve`、`RegisterLoft`、`RegisterRegion`、`RegisterExtrude`、`Sweep`、`ImportMesh3D`、`BuildInstancedMesh`、`MeshFromField3D`、`MeshFromImplicit`
- **二维正则化区域**：`RegionFromPath`、`RegionFromAsset`、`RegionFromField`、`RegionBool`、`RegionComponents`、`RegionSign`、`RegionSignedDistance`
- **三维网格算子与查询**：`TransformMesh`、`UpdateMeshVertices`、`MeshSignedDistance3D`（`query.kind = Points` 对应 `meshSignedDistance3D`，`Grid` 对应 `meshSignedField3D`）、`SetVertexColors`、`Split`、`BoolOp`、`ProjectMesh`、`IntersectSurfaces`、`IntersectCurveSurface`、`BoundingBox`、`ProjectPoint`、`MeasureScene`
- **二维资源**：`ImportAsset`、`ImportPdfDoc`、`ExtractPdfPage`、`FormulaAsset`、`ShapeText`、`BuildPositionedGlyphRun`、`GetGlyphRunItems`、`BuildGlyphRunAsset`、`GetGlyphOutline`、`GetRunOutlines`、`BuildPath2D`、`ParseSvgPath`、`BuildPixelAsset`
- **UV 映射与渲染**：`WrapWith`、`UnwrapItems`、`Render2DOverlay`、`RenderWith`、`TransformBox`、`StackBoxes`
- **准备场景**：`PrepareScene`、`MeasurePreparedFrame`、`RenderPreparedFrame`
- **导出与动画**：`ExportPdf`、`ExportSvg`、`ExportGlb`、`BeginAnim`、`PushAnimFrame`、`FinishAnim`、`AbortAnim`

`ExportPdf` 请求含 `path`、`diagram` 和 `pdf_spec`。在 `pdf_spec` 中设置 `text_mode` 和可为 nil 的 `tex_labels`。成功响应为 `status: PdfReport`，结果位于 `report`。线协议字段见 [protocol.rs](../../../crates/mathdraw-daemon/src/protocol.rs)。

## 4. 核心数据类型与完整字段附录

下列数据声明展示 `MathDraw.Core` 导出的构造子与字段，`TuningSpec` 从 `MathDraw.Core.Tuning` 导入。`GlyphRun` 是不透明句柄。`Word8` 和 `ByteString` 分别来自 `Data.Word` 和 `Data.ByteString`。

### 4.1 几何与空间算子规格记录

```haskell
data CylinderSpec = CylinderSpec
  { cylCenter :: Pt3, cylRadius :: Double, cylZMin :: Double, cylZMax :: Double
  , cylUSegs :: Int, cylVSegs :: Int, cylCapped :: Bool }

data SphereSpec = SphereSpec
  { sphCenter :: Pt3, sphRadius :: Double, sphUSegs :: Int, sphVSegs :: Int }

data ConeSpec = ConeSpec
  { coneCenter :: Pt3, coneBottomRadius :: Double, coneTopRadius :: Double
  , coneHeight :: Double, coneUSegs :: Int, coneVSegs :: Int
  , coneCapped :: Bool, coneApexEpsRatio :: Double }

data ParamGridSpec = ParamGridSpec
  { paramUCount :: Int, paramVCount :: Int
  , paramURange :: (Double, Double), paramVRange :: (Double, Double)
  , paramPoints :: [Pt3], paramNormals :: [Vec3]
  , paramUPeriodic :: Bool, paramVPeriodic :: Bool }

data LoftSpec       = LoftSpec { loftUSegs :: Int, loftVSubdivs :: Int, loftClosedU :: Bool, loftSmoothV :: Bool }
data ExtrudeSpec    = ExtrudeSpec { extrudeHeight :: Double, extrudeVSegs :: Int, extrudeCapped :: Bool }
data ProfileRegion  = ProfileRegion { profileOuter :: [Pt2], profileHoles :: [[Pt2]] }
data FillRule       = FillNonZero | FillEvenOdd
data RegionOp       = RegionUnion | RegionIntersect | RegionDifference | RegionXor
data PointClass     = PtOutside | PtBoundary | PtInside
data Field2Spec     = Field2Spec { fieldCols :: Int, fieldRows :: Int, fieldMin :: Pt2, fieldMax :: Pt2 }
data Field3Spec     = Field3Spec
  { field3Nx  :: Int
  , field3Ny  :: Int
  , field3Nz  :: Int
  , field3Min :: Pt3
  , field3Max :: Pt3
  }
data FieldBoundaryMode = FieldOpen | FieldCapBox
data SdfSignMode       = SdfWindingNumber | SdfPseudonormal
data Profile2D      = ClosedProfile [Pt2] | OpenProfile [Pt2]
data SweepSpec      = SweepSpec { sweepCap :: Bool, sweepClosed :: Maybe Bool, sweepClosureEps :: Double }
data RevolveSpec    = RevolveSpec { revolveClampFull :: Bool, revolveClosedV :: Bool, revolveCapEnds :: Bool }
data GeometrySolver = SolverAuto | SolverLightCut | SolverManifold
data BoolOp         = BoolUnion | BoolIntersect | BoolDifference
data BoolSpec       = BoolSpec { boolSolver :: GeometrySolver, boolCreaseAngleDeg :: Double }
data PlaneCutSpec    = PlaneCutSpec { planeCutCap :: Bool, planeCutEps :: Double }
data ImplicitCutSpec = ImplicitCutSpec { implicitCutEdgeLength :: Maybe Double, implicitCutLevel :: Double, implicitCutTolerance :: Maybe Double }
data Cutter             = PlaneCutter Plane3D PlaneCutSpec | MeshCutter Mesh3D | ImplicitCutter ImplicitEq ImplicitCutSpec
data SplitSpec          = SplitSpec { splitSolver :: GeometrySolver, splitCreaseAngleDeg :: Double }
data SplitResult        = SplitResult { splitNegative :: Mesh3D, splitPositive :: Mesh3D }
data MeshImportSpec = MeshImportSpec { importCreaseAngleDeg :: Double, importRecomputeNormals :: Bool, importNormalizeUnit :: Bool }
newtype ImplicitEq  = ImplicitEq String
data SsiSpec        = SsiSpec
  { ssiBbox :: (Pt3, Pt3), ssiGridRes :: Int, ssiTimeoutMs :: Maybe Int
  , ssiMaxNewtonIters :: Int, ssiTol :: Double, ssiMaxTraceSteps :: Int
  , ssiRequireSymbolic :: Bool }
data SsiBackend = SsiSymbolic String | SsiNumericalFallback String
data SsiCompleteness = SsiExact | SsiCandidatesOnly
data SsiResult = SsiResult
  { ssiBranches :: [Curve3D], ssiSingularities :: [Pt3]
  , ssiBackend :: SsiBackend, ssiCompleteness :: Maybe SsiCompleteness }
data SceneMeasure   = SceneMeasure
  { smInkMin :: Pt2, smInkMax :: Pt2
  , smDepthRange :: (Double, Double), smBehindCamera :: Bool }
```
#### 字段契约与合法范围（4.1）

- **`CylinderSpec` / `SphereSpec` / `ConeSpec`**：世界坐标系（圆柱/圆锥沿 `+Z` 轴）。半径须有限且为正（`cylZMax > cylZMin`，`coneHeight > 0`；`coneBottomRadius` 与 `coneTopRadius` 非负且至少其一为正；`coneApexEpsRatio` 对近零尖端半径做夹紧以避免退化顶点三角形）。分段数要求：`cylUSegs >= 3`、`cylVSegs >= 1`、`sphUSegs >= 3`、`sphVSegs >= 2`、`coneUSegs >= 3`、`coneVSegs >= 1`。
- **`ParamGridSpec`**：`paramUCount >= 2`、`paramVCount >= 2`，`paramPoints` 与 `paramNormals` 长度均须等于 `paramUCount * paramVCount`（按 `u` 再 `v` 行主序排列，数值有限）。`paramUPeriodic` / `paramVPeriodic` 控制接缝焊接与周期图卡导数回绕。
- **`LoftSpec` / `ExtrudeSpec` / `RevolveSpec`**：`loftUSegs >= 3`、`loftVSubdivs >= 1`；`extrudeHeight > 0`、`extrudeVSegs >= 1`；`meshRevolve` 要求 `uSegs >= 3`、有限角度区间 `(a0, a1)`（弧度且 `a0 /= a1`）以及至少 2 个 `(r, z)` 轮廓点（`r >= 0`）。
- **`Profile2D` / `SweepSpec`**：局部二维 Frenet/RMF 截面坐标系下的 `ClosedProfile`（`>= 3` 点）或 `OpenProfile`（`>= 2` 点）；`sweepClosed = Nothing` 时按世界坐标容差 `sweepClosureEps` 自动检测脊线是否闭合。
- **`BoolSpec` / `SplitSpec` / `ImplicitCutSpec` / `MeshImportSpec`**：折痕角（`boolCreaseAngleDeg`、`splitCreaseAngleDeg`、`importCreaseAngleDeg`）单位为度 `[0, 180]`。`ImplicitCutSpec` 中 `implicitCutEdgeLength` 为可选世界空间目标边长、`implicitCutLevel` 为等值面阈值 `f = level`、`implicitCutTolerance` 为可选精化容差。`MeshImportSpec` 支持 `.obj` / `.stl`，`importNormalizeUnit = True` 时归一化到单位包围半径。
- **`SsiSpec`**：`ssiBbox = (minPt, maxPt)` 须有限且有序，`ssiGridRes` 取 `1..128`，`ssiTimeoutMs` 为可选正整数毫秒，`ssiMaxNewtonIters >= 1`，`ssiTol > 0`，`ssiMaxTraceSteps >= 1`。


### 4.2 外观、相机、渲染与调优记录

```haskell
data LineJoin = JoinMiter | JoinRound | JoinBevel
data LineCap = CapButt | CapRound | CapSquare
data StrokeStyle = StrokeStyle
  { strokeColor :: Color, strokeWidth :: Double, strokeDash :: [Double]
  , strokeLineJoin :: LineJoin, strokeLineCap :: LineCap, strokeMiterLimit :: Double
  }
data TransparencyMode = PerFacet | PerSheetGroup | WholeObjectGroup
data ShadingMode      = Faceted | Gouraud
data MeshEdge         = TriangleEdges StrokeStyle | ParameterGrid StrokeStyle
data HiddenStroke     = InScene StrokeStyle | AboveFills StrokeStyle
data SilhouetteSpec   = SilhouetteSpec { visibleOutline :: Maybe StrokeStyle, hiddenOutline :: Maybe HiddenStroke }
data LineVisibility   = HiddenLine | OpaqueOnly
data FogSpec          = LinearFog Color Double Double | ExponentialFog Color Double Double

data MaterialSpec = MaterialSpec
  { matBaseColor :: Color, matBackColor :: Maybe Color
  , matSpecular :: Double, matShininess :: Double, matCreaseAngleDeg :: Double
  , matCelBands :: Maybe Int, matMeshEdge :: Maybe MeshEdge
  , matTransparency :: TransparencyMode, matShading :: ShadingMode }

data LightingSpec = LightingSpec { lightDir :: Vec3, lightAmbient :: Double, lightDiffuse :: Double }
data CameraSpec   = CameraSpec
  { camEye :: Pt3, camTarget :: Pt3, camFovDeg :: Double
  , camOrthoHalfHeight :: Maybe Double, camNear :: Maybe Double, camFar :: Maybe Double }
data RenderSpec   = RenderSpec
  { curveVisibility :: LineVisibility, outlineVisibility :: LineVisibility
  , bgColor :: Maybe Color, renderFog :: Maybe FogSpec }
data ViewSpec     = ViewSpec
  { viewCamera :: CameraSpec, viewLighting :: LightingSpec
  , viewRender :: RenderSpec, viewTuning :: Maybe TuningSpec }

-- 由 MathDraw.Core.Tuning 导出
data TuningSpec = TuningSpec
  { tunHlrRayBias :: Double, tunHlrRayBiasMin :: Double, tunHlrPierceEps :: Double
  , tunSilOpenRayBias :: Double, tunSilSmoothNormBias :: Double, tunSilSmoothViewBias :: Double
  , tunSilCornerSplitDeg :: Double, tunSilSimplifyPt :: Double
  , tunRasterMaxPx :: Int, tunAntiSeamBevelPt :: Double, tunPanelBorderWidthPt :: Double
  , tunVisibilityBudget :: Word64 }
```

`TuningSpec` [Core/Tuning.hs](../../../haskell/src/MathDraw/Core/Tuning.hs) · `encTuning` [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs)

#### 字段契约、默认值与调优参考（4.2）

- **`CameraSpec`**：右手坐标系（`look_at_rh`，`+Z` 朝上），要求 `camEye /= camTarget`。`camFovDeg` 为**垂直**视场角（单位：度，合法范围 `(0, 180)`）。设置 `camOrthoHalfHeight = Just h`（`h > 0`，世界单位）切换为正交投影。`camNear` 与 `camFar` 为 `Nothing` 时分别默认 `0.05` 与 `500.0`（世界单位），且须满足 `0 < near < far`。
- **`LightingSpec`**：`lightDir` 为指向光源的非零世界方向向量；`lightAmbient` 与 `lightDiffuse` 为非负着色权重。
- **`FogSpec`**：`LinearFog color start end` 要求有限且 `0 <= start < end`（相机空间深度）；`ExponentialFog color density start` 要求有限且 `density > 0`、`start >= 0`。非法参数返回 `INVALID_FOG`。
- **`MaterialSpec` 与 `TransparencyMode`**：`matBaseColor` 控制正面 sRGB RGBA（alpha 决定表面不透明度）；`matBackColor` 可选覆盖背面颜色。`matSpecular >= 0`、`matShininess > 0`、`matCreaseAngleDeg` 取 `[0, 180]`，`matCelBands = Just n`（`n >= 2`）量化漫反射阶梯。`TransparencyMode`：`PerFacet` 逐三角形独立合成；`PerSheetGroup` 按共面/连通薄片分组后合成；`WholeObjectGroup` 将整个网格作为单一透明组合成。
- **`TuningSpec` 默认值与夹紧规则**：
  - `tunHlrRayBias = 0.0025`、`tunHlrRayBiasMin = 0.012`、`tunHlrPierceEps = 1e-6`：按场景尺度缩放的 HLR 射线偏移与穿透容差。
  - `tunSilOpenRayBias = 0.004`、`tunSilSmoothNormBias = 0.0015`、`tunSilSmoothViewBias = 0.0004`、`tunSilCornerSplitDeg = 41.4`、`tunSilSimplifyPt = 0.35`：轮廓提取与简化容差（角度单位为度，简化阈值单位为 `pt`）。
  - `tunRasterMaxPx = 420`：栅格化辅助缓冲最大像素边长；`encTuning` 会将小于 `16` 的值静默夹紧到 `16`。
  - `tunAntiSeamBevelPt = 0.18`、`tunPanelBorderWidthPt = 0.5`：防缝斜切与面板边框线宽（单位：`pt`）。
  - `tunVisibilityBudget = 536870912`（**单位：字节**，默认 512 MiB；线协议字段 `visibility_budget`）：单视图可见性工作区上限，`0` 表示不提供工作区。投影面排序和 PDF、SVG、`transformBox` 所需的覆盖计算分别使用该上限。覆盖计算计入相交区域的临时分区、输出片段及其来源索引。预算不足或预留失败将中止操作：投影和 SVG 报告 `VISIBILITY_BUDGET_EXCEEDED`，PDF 着色错误通过 `PDF_SHADING` 携带原因。在 `MathDraw.Plain` 中可按视图覆盖，例如 `defaultView { viewTuning = Just (defaultTuning { tunVisibilityBudget = 64 * 1024 * 1024 }) }`。



#### 描边几何

[Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) 的 `HiddenStroke` 由 [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs) 的 `encHiddenStroke` 编码。Core RPC v14 的 `hidden_stroke` 和 `hidden_silhouette_stroke` 使用相同的 MessagePack 结构。无笔时为 `nil`，有笔时为包含 `placement`（`InScene` 或 `AboveFills`）和 `stroke`（完整 `StrokeStyle`）的映射。

声明见 [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) 的 `StrokeStyle`、`LineJoin`、`LineCap`、`AssetFlattenSpec` 和 [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs) 的 `encStroke`。Core RPC v14 要求 `line_join`（Miter、Round、Bevel）、`line_cap`（Butt、Round、Square）和 `miter_limit`。CAS 使用 v2。

- `StrokeStyle (Color 0 0 0 1) 1.35 [] JoinMiter CapButt 20` 选择尖角和平帽。Core 构造器要求写齐所有字段。
- 线宽与虚线以 pt 计，须有限、非负且能用后端单精度表示。空列表为实线，非空周期必须为正且有限。奇数项按两遍循环。直接绘制时零宽为发丝线，路径资产的零宽描边不产生墨迹。
- `ClosePath` 的闭合处用 join。开放路径、独立网格边及每段虚线的端点用 cap。平帽沿切向外延为 0，圆帽与方帽各延伸半个线宽。数学顶点与控制点不移动。填充与描边各自使用自己的 alpha。
- 斜接上限为可表示的有限无量纲数，最小为 1，仅影响 `JoinMiter`。当内角 θ 所需的 `1 / sin(θ/2)` 超过上限，该处改为斜切。逐顶点变色曲线需要显式展开虚线时，每面板最多预算 2,000,000 个模式区间，超出时渲染报错。
- `AssetFlattenSpec 10` 的步数控制曲线离散，斜接限制由画笔提供。普通矢量资产以实际轮廓定尺寸，PDF 页面保留页面范围。直接路径与资产几何的离散误差不能混为一谈。

以下自定义函数 `strokeAssets` 仅需 `import MathDraw.Core`。两个入口使用同一支笔，把向上的数学折线和相应的 SVG 折线转成资产。

```haskell
strokeAssets :: Draw (Asset2D, Asset2D)
strokeAssets = do
  let pen = StrokeStyle (Color 0 0 0 1) 1.35 [] JoinMiter CapButt 20
      cmds = [MoveTo (0, 0), LineTo (30, 20), LineTo (60, 0)]
  a <- assetPath [Path2DItem cmds Nothing FillNonZero (Just pen)]
  b <- assetSvgPath (AssetFlattenSpec 10) "M 0 20 L 30 0 L 60 20" Nothing (Just pen)
  pure (a, b)
```

### 4.3 二维资源、UV 贴图、场景节点与标注

```haskell
data AssetImportKind  = AssetAuto | AssetSvg | AssetImage
data FormulaBackend   = FormulaLaTeX | FormulaTypst
data PixelFormat      = RGB8 | RGBA8
data PixelSpec        = PixelSpec { pixelWidth :: Int, pixelHeight :: Int, pixelFormat :: PixelFormat, pixelInterpolate :: Bool }
data AssetFlattenSpec = AssetFlattenSpec { flattenCurveSteps :: Int }
data FontSource = BundledFont | FontFile FilePath

data FontSpec = FontSpec
  { fontSource     :: FontSource
  , fontFaceIndex  :: Int
  , fontVariations :: [(String, Double)]
  }

data TextDirection = LeftToRight | RightToLeft

data ShapingSpec = ShapingSpec
  { shapeFeatures  :: [(String, Int)]
  , shapeLanguage  :: Maybe String
  , shapeScript    :: Maybe String
  , shapeDirection :: Maybe TextDirection
  }

data TextSpec = TextSpec
  { textFont    :: FontSpec
  , textShaping :: ShapingSpec
  , textSizePt  :: Double
  }

data TextMetrics = TextMetrics
  { textAdvancePt :: Pt2
  , inkBounds     :: Maybe (Double, Double, Double, Double)
  , ascentPt      :: Double
  , descentPt     :: Double
  , lineGapPt     :: Double
  , baselinePt    :: Pt2
  }

type GlyphId = Int
newtype TextMapping = TextMapping String
-- GlyphRun is opaque

data GlyphTransform = GlyphTransform Double Double Double Double

data PositionedGlyph = PositionedGlyph
  { glyphId        :: GlyphId
  , glyphOriginPt  :: Pt2
  , glyphAdvancePt :: Pt2
  , glyphTransform :: GlyphTransform
  , glyphOffsetPt  :: Pt2
  , glyphCluster   :: Maybe (Int, Int)
  , glyphFontId    :: Maybe [Word8]
  }

data PositionedRunSpec = PositionedRunSpec
  { runFont      :: FontSpec
  , runSizePt    :: Double
  , runAdvancePt :: Pt2
  , runTextMap   :: Maybe TextMapping
  }

data PdfTextMode = PdfOutlines | PdfPreferEmbedded | PdfRequireEmbedded

data PdfSpec = PdfSpec
  { pdfTextMode  :: PdfTextMode
  , pdfTexLabels :: Maybe [TexLabel]
  }

data PdfFont = PdfFont
  { pdfFontInstance   :: String
  , pdfSubsetName     :: String
  , pdfSubsetGlyphs   :: Int
  , pdfSubsetBytes    :: Int
  , pdfFontFormat     :: String
  , pdfFontPermission :: String
  }

data PdfOccurrence = PdfOccurrence
  { pdfPanelIndex :: Int
  , pdfLayerIndex :: Int
  , pdfStampIndex :: Int
  , pdfInstance   :: String
  , pdfGlyphCount :: Int
  , pdfHasMapping :: Bool
  , pdfIsEmbedded :: Bool
  , pdfFallback   :: Maybe String
  }

data PdfReport = PdfReport
  { pdfFonts          :: [PdfFont]
  , pdfOccurrences    :: [PdfOccurrence]
  , pdfEmbeddedGlyphs :: Int
  , pdfOutlinedGlyphs :: Int
  , pdfMappedGlyphs   :: Int
  , pdfUnmappedGlyphs :: Int
  , pdfTexWritten     :: Bool
  }

data CoordMode
  = CoordF32Planar
  | CoordI32PlanarDelta

data PlaybackMode
  = PlaybackOnce
  | PlaybackLoop
  | PlaybackPingPong

data ExportPolicy
  = PolicyVectorOnly
  | PolicyPreserveAssets

data MdvaSpec = MdvaSpec
  { mdvaFpsNum       :: Int
  , mdvaFpsDen       :: Int
  , mdvaCoordMode    :: CoordMode
  , mdvaCoordScale   :: Double
  , mdvaPlaybackMode :: PlaybackMode
  , mdvaExportPolicy :: ExportPolicy
  , mdvaBackground   :: Color
  , mdvaGopSize :: Int
  , mdvaPredictivePaths :: Bool
  }

data RdoProfile = RdoProfile
  { rdoMaxErrPt :: Double
  , rdoQpPt     :: Double
  , rdoLambda   :: Double
  }

data ScalarChannel
  = ChannelAutoPca Double
  | ChannelLuminance
  | ChannelHue

data IsoBandSpec = IsoBandSpec
  { isoBands      :: Int
  , isoGamma      :: Double
  , isoChannel    :: ScalarChannel
  , isoMinAreaPt2 :: Double
  , isoRdo        :: RdoProfile
  }

data ContourSpec = ContourSpec
  { clLevels   :: Int
  , clGamma    :: Double
  , clChannel  :: ScalarChannel
  , clStroke   :: StrokeStyle
  , clBaseFill :: Maybe Color
  , clRdo      :: Maybe RdoProfile
  }

data SvgSpec = SvgSpec { svgMeshErrorPt :: Double, svgColorError :: Int }
defaultSvgSpec :: SvgSpec
defaultSvgSpec = SvgSpec 0 0

data SourceNode = MeshAt Int | CurveAt Int | WrappedAt Int | LabelAt Int
                | MarkerAt Int | OverlayAt Int | PanelRoot
data PaintRole = SurfaceRole | OutlineRole | EdgeRole | CurveRole | MarkerRole
               | DecalRole | LabelRole | OverlayRole | BackgroundRole | FrameRole
data PaintForm = MeshForm | StrokeForm | FillForm | BandForm | StampForm | RasterForm
data PenClass = NoPen | VisiblePen | InScenePen | AboveFillsPen
data Endpoint = NaturalEnd | ClosedEnd | ClippedEnd | OccludedEnd | ArrowEnd | JoinEnd
data Edit = Keep | Replace [Path2DItem]

data AnimReport = AnimReport
  { animWidthPt                   :: Double
  , animHeightPt                  :: Double
  , animFrameCount                :: Int
  , animFpsNum                    :: Int
  , animFpsDen                    :: Int
  , animCoordMode                 :: CoordMode
  , animCoordScale                :: Double
  , animPlaybackMode              :: PlaybackMode
  , animExportPolicy              :: ExportPolicy
  , animTotalCompressedFrameBytes :: Word64
  , animTotalRawFrameBytes        :: Word64
  , animTotalFileBytes            :: Word64
  , animHeaviestFrameIdx          :: Int
  , animHeaviestFrameCompBytes    :: Int
  , animUniqueStyles              :: Int
  , animUniqueRasters             :: Int
  , animRasterSources             :: [String]
  , animWarnings                  :: [String]
  }

data PathCmd
  = MoveTo Pt2 | LineTo Pt2 | CubicTo Pt2 Pt2 Pt2 | QuadTo Pt2 Pt2
  | ArcTo Double Double Double Bool Bool Pt2 | ClosePath
data Path2DItem       = Path2DItem { pathCmds :: [PathCmd], pathFill :: Maybe Color, pathFillRule :: FillRule, pathStroke :: Maybe StrokeStyle }
data StampedAsset2D   = StampedAsset2D { stampXPt :: Double, stampYPt :: Double, stampWidthPt :: Double, stampHeightPt :: Double, stampAsset :: Asset2D, stampColor :: Maybe Color }
data OverlayNode
  = OverlayPath Path2DItem
  | OverlayStamp StampedAsset2D
  | OverlayGroup Overlay2DLayer

data Overlay2DLayer = Overlay2DLayer
  { overlayClip     :: Maybe [PathCmd]
  , overlayClipRule :: FillRule
  , overlayOpacity  :: Double
  , overlayNodes    :: [OverlayNode]
  }

data UVRect     = UVRect Double Double Double Double
data WrapSpec   = WrapSpec { wrapLift :: Double, wrapSubdivMax :: Double }
data WrapSource = WrapPolygon [Pt2] Color | WrapAsset Asset2D | WrapRegion Region2 Color
data WrapBack   = HideBack | ShowBack | FadeBack Double
data WrapStyle  = WrapStyle { wrapOpacity :: Double, wrapTint :: Maybe Color, wrapBack :: WrapBack }
data UVItem     = UVCurve CurveNode | UVDecal Wrapped3D
data UVView     = UVView { uvViewSpec :: ViewSpec, uvViewport :: Viewport, uvScene :: Scene3D }

data Curve3D     = Curve3D { curvePoints :: [Pt3], curveTangents :: [Vec3] }
data ConeAlign   = ConeAlignChord | ConeAlignBaseTangent
data MarkerKind  = ScreenMarker Asset2D Double Double (Maybe Color)
                 | ArrowMarker Asset2D Double Double Color
                 | ConeMarker3D Double Double Color ConeAlign
data CurveMarker = CurveMarker { markerPos :: Double, markerKind :: MarkerKind }
data Label3D     = Label3D { labelAnchor :: Pt3, labelOffsetPt :: Pt2, labelAsset :: Asset2D, labelWidthPt :: Double, labelHeightPt :: Double, labelColor :: Maybe Color }
data Marker3D    = Marker3D { marker3dPos :: Pt3, marker3dAsset :: Asset2D, marker3dWidthPt :: Double, marker3dHeightPt :: Double, marker3dColor :: Maybe Color, marker3dDepthTest :: Bool }
data TexLabel    = TexLabel Int Pt2 String

data MeshNode  = MeshNode { nodeMesh :: Mesh3D, nodeTransform :: Mat4, nodeMaterial :: MaterialSpec, nodeSilhouette :: SilhouetteSpec }
data CurveNode = CurveNode { curveGeometry :: Curve3D, curveVisible :: StrokeStyle, curveHidden :: Maybe HiddenStroke, curveColors :: Maybe [Color], curveMarkers :: [CurveMarker] }
data Scene3D   = Scene3D { sceneMeshes :: [MeshNode], sceneCurves :: [CurveNode], sceneWrapped :: [Wrapped3D], sceneLabels :: [Label3D], sceneMarkers3d :: [Marker3D], sceneOverlays2d :: [Overlay2DLayer] }
```
#### 字段契约与语义说明（4.3）

- **`PathCmd.ArcTo rx ry rotDeg largeArc sweep endPt`**：数学 Y-up 坐标系下的 SVG 风格椭圆弧（半径 `rx`/`ry` 单位为 `pt`，`rotDeg` 为 X 轴旋转角度（度），`largeArc`/`sweep` 为大弧与扫掠方向标志，`endPt` 为终点）。
- **`UVRect u0 v0 u1 v1` / `WrapSpec` / `WrapStyle`**：`UVRect` 将资源或多边形映射到曲面参数盒 `[u0, u1] × [v0, v1]`。`wrapLift` 沿法向抬升（世界单位）以避免深度冲突；`wrapSubdivMax` 限制参数空间细分步长。`wrapOpacity` 取 `[0, 1]`；`WrapBack` 可选 `HideBack`、`ShowBack` 或 `FadeBack alpha`（`alpha` 取 `[0, 1]`）控制背面贴花显示。
- **`ConeAlign`**：用于 `ConeMarker3D radius length color align`。`ConeAlignChord` 使圆锥轴对齐曲线上底面与尖端之间的弦向量；`ConeAlignBaseTangent` 使圆锥轴对齐底面锚点处的精确三维曲线切向。
- **`Label3D`、`Marker3D` 与 `StampedAsset2D`**：`Label3D` 将资源左下角 `(0, 0)` 锚定在 `project(labelAnchor) + labelOffsetPt`（始终绘制于三维填充之上）；`Marker3D` 将资源居中于 `project(marker3dPos)`，当 `marker3dDepthTest = True` 时参与三维深度测试；`StampedAsset2D` 按显式二维面板坐标 `(stampXPt, stampYPt)` 与宽高 `(stampWidthPt, stampHeightPt)`（单位：`pt`）贴印。
- **`MdvaSpec`**：要求 `mdvaFpsNum > 0`、`mdvaFpsDen > 0`、`mdvaCoordScale > 0`（`CoordI32PlanarDelta` 每 `pt` 量化刻度）、`mdvaGopSize >= 1`。
- **`MeshNodeId` 生命周期**：`preparedMeshNodes` 返回的不透明节点 ID 仅对生成它的 `PreparedScene` 有效；传入其他或已释放的 `PreparedScene` 将报错。



### `colorFunction` 标准组合模式（3D / 2D / 1D）

`MathDraw.Core` 不单独引入额外的 `ColorFunction` 原语；用户自定义的任意颜色函数均在 Haskell 侧求值后组合到现有原语上：

| 维度 | Type 4 Gouraud（纯矢量渐变） | Raster（`assetPixels` 平滑插值） | 是否有矢量边界裁切 |
| :--- | :--- | :--- | :--- |
| **3D 物体（曲面/实体）** | **支持**：`meshSetVertexColors` + `MaterialSpec.matShading = Gouraud`（PDF `/ShadingType 4`） | **支持**：`assetPixels` + `wrapOnto` 曲面贴图 | **二者都有**：Type 4 走 `clip_contour` + `W* n`；贴图走 `ProjectedRaster2D` 精确 `clip_rings`（含 3D 遮挡裁切） |
| **2D 区域** | **规则域支持**（$z = 0$ `meshParamSurface` + `meshSetVertexColors` + `Gouraud` + 正交顶视，如 `09-gouraud-300-512`）；**任意带孔 `Region2` 不直接支持**（`meshRegion` 仅做边界耳切，内部无加密顶点） | **全支持**：`assetPixels`（`pixelInterpolate = True`，PDF `/Subtype /Image` + `/Interpolate true`，SVG `<image>` + `<clipPath>`）配合 `Overlay2DLayer`（如 `Region2Demo` Panel 2） | **二者都有**：Type 4 走 `clip_contour`；Raster 走 `overlayClip`（`regionComponents` 精确矢量路径） |
| **1D 曲线（2D & 3D）** | 不需要（100% 纯矢量分段描边） | 不需要（3D 走 `CurveNode.curveColors`；2D 走分段 `Path2DItem` 描边） | **支持**：2D 曲线受 `overlayClip` 裁切；3D 曲线受 HLR 精确遮挡裁切 |

Gouraud 导出按可见几何组织着色，外轮廓和孔洞保留为矢量裁剪路径。多色层通过一次 Form XObject 调用应用整层外裁剪。[PDF Type 4 导出与复验](../../dev/PDF_TYPE4.md)

- **已知边界**：当前唯一未原生覆盖的组合是**“任意带孔 `Region2` 内部连续着色 + 强要求 PDF 内 100% 零 `/Subtype /Image` 光栅对象（必须使用 Type 4）”**。实际使用中，`Region2` 矢量裁切配合 `assetPixels`（`pixelInterpolate = True`）会以矢量保留外轮廓与孔洞边界。区域内部仍是光栅图像，渐变效果取决于采样分辨率和阅读器插值。
