# Plain / Core 符号速查

日常绘图直接 `import MathDraw.Plain`。它重导出了 `MathDraw.Core`、`MathDraw.Core.Tuning` 与 `MathDraw.Core.Dual`，并提供下表中的常用助手。**本表所有符号均定义于 `MathDraw.Plain`，而非 `MathDraw.Core`。** Core 层类型与原语见[核心原语参考](PRIMITIVES.md)（[English](../en/PRIMITIVES.md)）。

| 符号 | 签名 | 用途 |
| --- | --- | --- |
| `runMathDrawDefault` | `Draw a -> IO (Either DrawError a)` | 使用 `MATHDRAW_SOCKET` 或 `/tmp/mathdraw-daemon.sock` 运行绘图会话。 |
| `transformLines` | `RdoProfile -> RdoProfile -> BoxTransform` | 按各自误差预算分别简化网格/曲线路径与轮廓线。 |
| `transformCompact`、`transformBalanced` | `BoxTransform` | 组合颜色等值带（banding）与路径简化预设。 |
| `transformContours` | `Int -> StrokeStyle -> BoxTransform` | 提取亮度等值线并简化描边。 |
| `animationSvgSpec` | `SvgSpec` | 动画 SVG 容差预设：0.075 pt 网格误差、每通道 2 个 RGB8 量化级。 |
| `overlayNode` | `Overlay2DLayer -> Scene3D` | 将独立的二维叠加层包装为 `Scene3D`。 |
| `rgb` | `Double -> Double -> Double -> Color` | 构造不透明 sRGB 颜色。 |
| `withAlpha` | `Double -> Color -> Color` | 设置颜色透明度（范围 `[0, 1]`）。 |
| `strokeSolid` | `Color -> Double -> StrokeStyle` | 按给定颜色和线宽（单位 PostScript 磅 `pt`）构造实线画笔。 |
| `black`、`white` | `Color` | 不透明纯黑与纯白常量。 |
| `defaultView` | `ViewSpec` | 默认相机、光照与渲染设置。 |
| `defaultTuning` | `TuningSpec` | 默认调优记录（含 `tunVisibilityBudget = 536870912` 字节）。 |
| `defaultMaterial` | `MaterialSpec` | 默认网格材质。 |
| `defaultTextSpec` | `TextSpec` | `assetText` 的默认文字排版选项。 |
| `assetText` | `TextSpec -> Color -> String -> Draw Asset2D` | 塑形并构造单段文字资产。 |
| `defaultParagraph` | `Double -> ParagraphSpec` | `wrapText` 默认段落配置（左对齐、1.0 倍行高、6 pt 段距、`WrapOptimalFit`、默认英文断词）。 |
| `stampWrappedLine` | `Color -> Pt2 -> WrappedLine -> Draw (Maybe StampedAsset2D)` | 按段落原点与墨迹偏移贴印单行 `WrappedLine`。 |
| `overlayWrappedText` | `Color -> Pt2 -> WrappedText -> Draw Overlay2DLayer` | 将 `WrappedText` 全部行合成为 `Overlay2DLayer`。 |
| `wrappedTextStamps` | `TextSpec -> ParagraphSpec -> Color -> Pt2 -> String -> Draw (ParagraphMetrics, [StampedAsset2D])` | 在局部作用域内完成换行并返还段落度量与基线对齐贴图列表。 |
| `defaultPdfSpec` | `PdfSpec` | `PdfSpec PdfPreferEmbedded Nothing`。 |
| `pdf` | `FilePath -> Box2D -> Draw ()` | 导出 PDF 并丢弃 `PdfReport`。 |
| `hcatSep` | `Double -> [Box2D] -> Box2D` | 以指定 `pt` 间距横向排布多个二维盒。 |
| `meshNode` | `Mesh3D -> MaterialSpec -> SilhouetteSpec -> Scene3D` | 构造包含单个网格节点的 `Scene3D`。 |
| `noSilhouette` | `SilhouetteSpec` | 同时禁用可见轮廓线与隐藏轮廓线。 |
| `defaultRevolve` | `RevolveSpec` | 默认旋转体选项（`revolveClampFull = True`、`revolveClosedV = False`、`revolveCapEnds = False`）。 |
| `extrudeAsset` | `ExtrudeSpec -> Double -> Asset2D -> Draw Mesh3D` | 经由 `regionFromAsset` 与 `meshExtrude` 挤出矢量资产。 |

- `StrokeStyle`、`LineJoin` 与 `LineCap` 定义于 `MathDraw.Core`，由 `MathDraw.Plain` 重导出。`strokeSolid` 默认使用 `JoinRound`、`CapRound` 及斜接上限 `4`。详见[画笔、轮廓与场景节点构造器](PLAIN.md#25-画笔轮廓与场景节点构造器)。
- **`meshNode` 返回 `Scene3D`。** `MeshNode` 才是 Core 层记录构造子（`MeshNode mesh transform material silhouette`），手动组装场景时放入 `sceneMeshes`。
- **`Overlay2DLayer` 没有 `Monoid` 实例。** 可通过 `mconcat (map overlayNode layers)` 组合多层（保留列表顺序及各层独立裁剪域），或直接将有序列表赋给 `sceneOverlays2d`。

[Plain 手册](PLAIN.md)（[English](../en/PLAIN.md)） · [快速入门](QUICKSTART.md)（[English](../en/QUICKSTART.md)） · [English](../en/SYMBOLS.md)
