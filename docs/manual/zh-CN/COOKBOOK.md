# MathDraw 示意图实战指南

> English version: [`COOKBOOK.md`](../en/COOKBOOK.md)

面向使用 `MathDraw.Plain` 绘制数学示意图、教材插图与带标注三维图形的常用范式与避坑技巧。

## 1. 示意图与教材插图（正交布局相机）

正交投影保持平行关系，物体不会随距离变远而缩小。倾斜的线段仍可能缩短。下例用 `withOrtho 4.2` 将视口半高设为 4.2 个世界单位。

```haskell
let cam = defaultCamera
      { camEye    = (8.0, -10.0, 5.5)
      , camTarget = (0.0, 0.0, 0.0)
      } |> withOrtho 4.2
    view = defaultView |> withCamera cam
```

- `CameraSpec` 为右手坐标系（默认 `+Z` 朝上；视线与 Z 轴近似共线时自动回退至 `+Y`）。
- 绘制“透视投影原理图”这类画中画场景时，让**外层布局相机**保持正交，而用 Haskell 向量代数（`vAdd`、`vSub`、`vDot`、`vScale`）解析计算射线与投影平面的交点。
- `projectPoint cam viewport pt3` 返回 `Draw (Maybe Pt2)`。锚点超出远近裁剪范围时会得到 `Nothing`。投影成功的点仍可能超出画布边界或被其他物体遮挡。

## 2. 标注对齐（`Label3D` 左下角锚点与 LaTeX `graphicx`）

`Label3D` 将资源左下角对齐到 `project(labelAnchor) + labelOffsetPt`。单位为 PostScript 点（bp），+X 向右、+Y 向上。对宽高均为正的资源，下面的辅助函数把资源中心放在投影锚点加 `(dx, dy)` 处。

```haskell
labelCentered :: Pt3 -> Pt2 -> Double -> Color -> Asset2D -> Scene3D
labelCentered anchor (dx, dy) heightPt col asset =
  let (aw, ah) = assetSizePt asset
      w = heightPt * aw / ah
  in labelNode (Label3D anchor (dx - 0.5 * w, dy - 0.5 * heightPt) asset w heightPt (Just col))
```

- `assetFormula FormulaLaTeX` 直接编译原始 LaTeX 正文，已预加载 `amsmath`、`amssymb`、`graphicx`，**不会**自动包裹 `$...$`：
  - 纯数学：`assetFormula FormulaLaTeX "$\\varphi$"`
  - 旋转混排标注：`assetFormula FormulaLaTeX "\\rotatebox{32}{$d$ = distance}"`
- `assetFormula FormulaTypst` 同理直接接受原始 Typst 标记（`"$alpha + beta$"`、`"#rotate(32deg)[$d$ = distance]"`）。

## 3. 箭头与双向尺寸线

- `CurveMarker.markerPos` 为沿折线的**归一化弧长比例**，范围 `[0.0, 1.0]`。
- `ArrowMarker` 默认二维 `Asset2D` 在数学 Y-up 坐标系下朝向 **`+X`**（例如 `assetPath` 尖端在 `(1, 0)`、尾翼在 `(0, ±0.4)`）。
- `ConeMarker3D radius len color align` 的半径和长度用世界单位表示。底心沿折线从标记点回退指定弧长，最远退到起点。在 `markerPos = 0` 处方向反转。端点圆锥会裁短箭杆。`ConeAlignChord` 让尖端落在采样点上，转弯时圆锥可能变短。`ConeAlignBaseTangent` 沿底心处切线保持指定长度，尖端可能偏离曲线。
- 绘制双向尺寸箭头时，直接使用 `doubleArrowCurve`：

```haskell
dimensionLine :: Pt3 -> Pt3 -> Scene3D
dimensionLine pA pB =
  let arrowMk = ConeMarker3D 0.04 0.14 ink ConeAlignChord
  in doubleArrowCurve (strokeSolid ink 0.7) Nothing arrowMk [pA, pB]
```

### 锐角三角形与尺寸线

闭合多边形用 `ClosePath`。对开放尺寸线，平帽能让墨迹在切向上止于指定端点。下例的 20 用于约 6° 的锐角。完整尖端距数学顶点为半线宽乘以斜接比例，若担心相邻标注被遮住，降低上限或用 `JoinBevel`。见[极限压测源码](../../../examples/plain/stress/StrokeExtremesDemo.hs)。

```haskell
geometryPen :: StrokeStyle
geometryPen = (strokeSolid black 1.35)
  { strokeLineJoin = JoinMiter
  , strokeLineCap = CapButt
  , strokeMiterLimit = 20
  }
```

## 4. 任意斜平面与多面体绕序排查

- 用 `planeFromPointNormal p n` 表示斜平面，要求 `vNorm n > 1e-12`。选择平面内两个正交单位向量张成矩形，向 `meshPolyhedron` 传入顶点与面索引，或用 `sampleSurfaceNum` 采样。
- **CCW 朝外绕序**：`meshPolyhedron vertices faces` 使用 0 起始索引并要求右手定则下逆时针（CCW）朝外。调试时若怀疑某个面法向反了，可临时给材质加上 `withBackColor (Just (rgb 0.90 0.25 0.25))`——背面会立刻高亮成红色，一眼即可定位。

## 5. 自动取景与多帧统一相机（`fitView` / `fitViewFrames`）

无需反复试凑 `camEye`、`camTarget` 或 `camOrthoHalfHeight`，只需先选定观察方向与投影模式（正交或透视），再调用 `fitView` 按物理留白自动贴边居中：

```haskell
let vp = Viewport (mm 90) (mm 65)
view <- fitView (pt 12) vp (defaultView |> withCamera myCam) scene
panel <- renderScene view vp scene
```

- 绘制旋转序列或多帧动画时，将所有帧列表传给 `fitViewFrames (pt 12) vp baseView frames`，即可计算全局统一的固定相机，避免帧间缩放抖动。

- 多帧共用网格和素材时，先调用一次 `prepareScene`。用 `fitViewPreparedFrames` 求统一相机，再对每一帧在 `withScope ReleaseAll` 内调用 `renderPreparedFrame` 和 `shipoutSvg path defaultSvgSpec frame`。

十二面体样例把 70 帧矢量图封进同一个 SVG，以 20 fps 循环播放。静态查看时首帧可见。运行 `python3 -B scripts/render_stress.py --figure 10 --format svg` 可复现。[打开 SVG](../../../assets/animations/dodecahedron-unfolding.svg) · [样例源码](../../../examples/plain/stress/DodecaNetDemo.hs)

将独立帧组装成一个 SMIL 文件时，保留各帧的 `viewBox` 与路径坐标，为 `id` 和相应引用加上相同的帧前缀。可参考[组装脚本](../../../scripts/lib/showcase_svg.py)和[单页与动画实测](../../dev/SVG.md#frames-and-animations)。

## 6. 标量场、居中字形镂空与拉伸

标量场选出一个圆环和一个中心圆盘。`regionFromAsset` 按世界单位指定字形高度，资源左下角位于原点。做差集前要平移所有轮廓，包括孔环。沿 Z 轴的拉伸高度另设。

```haskell
fieldStencil :: Draw ([ProfileRegion], Mesh3D)
fieldStencil = do
  let spec = Field2Spec 160 160 (-2.2, -2.2) (2.2, 2.2)
      field x y =
        let r = sqrt (x*x + y*y)
        in min (abs (r - 1.35) - 0.42) (r - 0.52)
  regField <- regionFromScalarFn spec 0 field
  glyph <- assetText (defaultTextSpec { textSizePt = 32 }) black "M"
  let h = 0.48
      (aw, ah) = assetSizePt glyph
      center (x, y) = (x - h * aw / (2 * ah), y - h / 2)
      rings c = profileOuter c : profileHoles c
  parts <- regionFromAsset h glyph >>= regionComponents
  cutout <- regionFromRings FillNonZero (map (map center) (concatMap rings parts))
  result <- regionBool RegionDifference regField cutout
  comps <- regionComponents result
  solid <- meshExtrude (defaultExtrude { extrudeHeight = 0.65 }) result
  pure (comps, solid)
```

绘制带遮罩的热图时，先把返回的轮廓映射到热图所用的页面坐标，再用 `clipByRegion` 裁剪、`paintRegion` 描边。参见 [Region2Demo.hs](../../../examples/plain/stress/Region2Demo.hs)。

### 文字和出版

`MathDraw.Plain` 中的 `assetText (defaultTextSpec { textSizePt = 12 }) black "AV"` 只向外层交接资产。相同文字需要度量、轮廓或多种颜色时，直接复用 `shapeText` 的结果。按自然尺寸贴印时，将墨迹框左下角偏移加到基线。默认字号 10 bp，采用标准字偶距和连字，缺字会报错。空格会改变前进量。多行按基线分开排版，见[多行布局测试](../../../haskell/test/TextSpec.hs)。

`pdf "plot.pdf" panel` 采用首选嵌入模式，丢弃成功报告。需要核对嵌入和映射时，用 `report <- shipoutPdf "plot.pdf" (PdfSpec PdfRequireEmbedded Nothing) panel`。详见[原语手册](PRIMITIVES.md#单段文字与-pdf-策略)。

## 7. 三维光滑曲面、等高线分带与图例球体调优

使用 `meshParamSurface` 配合水平面 `meshSplit` 绘制分带三维函数曲面时，有三个细节能直接避开常见视觉瑕疵（参见 [SurfacePlot3DDemo.hs](../../../examples/plain/haskell/SurfacePlot3DDemo.hs)）：

- `defaultMaterial` 的 `matCreaseAngleDeg` 为 32°。为避免把光滑曲面的采样边画成折痕，样例将 `splitCreaseAngleDeg` 和 `matCreaseAngleDeg` 都设为 180°。`withBackColor (Just col)` 设置背面基色，光照仍会影响最终颜色。
- 检查峰谷附近的小色带是否遮住自身轮廓。样例使用 `withTuning (Just (defaultTuning { tunSilSmoothNormBias = 0.012, tunSilSmoothViewBias = 0.004 }))`。应按场景尺度调节偏置，并检查相邻曲面有无意外露出的线段。
- 半径为 $R$ 的球体位于竖直棱上，球心高度为 $z_c$。正交投影下，视线俯角为 $0 \leq \theta < \pi/2$ 时，棱与球体下轮廓的投影交点对应高度为 $z_c - R\sec\theta$。样例使用透视投影，按每个球心的俯角代入此式估算，再多留 0.008 个世界单位的间距。

### 科研图中的数值分辨率

在 [0,1] 上默认均分 240 段，`cos(480*pi*x)` 的 241 个节点全是波峰。
Lab 的 `withSampleIntervals` 同时调整曲线、填色和自动纵轴取值的采样密度；
`probeCurveSampling` 独立检查每段中点与弦线的偏差。即使中点全部吻合，也不能
证明不存在更细的振荡。固定步长 `integrateStreamline` 不承诺物理轨迹的精度；
可用 `probeRK4Step` 比较一步与两个半步，再在相同时间范围内和适合该动力系统
的求解器独立核对，而非凭外形或局部步差判断收敛。
