# MathDraw 新手入门手册（`QUICKSTART`）

> English version: [`QUICKSTART.md`](../en/QUICKSTART.md)

手上已有一组采样数据，可从下面的 CSV 示例开始。要用程序构造几何场景，可直接看第 1 节的球体示例。

---

## 已经有数据：不写 Haskell 也能作图

仪器、计算脚本或求解器已经给出了坐标，可以直接把点连成折线。下面的 CSV 以 `x,y` 为表头，横坐标是时间（秒），纵坐标是无量纲的归一化振幅。程序按原行序连线，不替你排序、拟合或补点。

```sh
cargo build --release --locked -p mathdraw-daemon --bin mathdraw
python3 examples/figure-stream/render.py examples/figure-stream/decay.csv decay.svg \
  --mathdraw ./target/release/mathdraw --x-range 0 3 --x-unit s --y-range 0 1 --y-unit 1
```

在仓库根目录运行。如果 PATH 上的 `mathdraw` 已支持 figure-stream v1，可跳过编译，删去 `--mathdraw ./target/release/mathdraw`。把 `decay.svg` 改成 `decay.pdf` 即可导出 PDF。[示例数据](../../../examples/figure-stream/decay.csv)是按公式生成的，并非实测。1 秒处的振幅约为 0.368。[生成的图](../../assets/figure-stream-decay.svg)用六条线段连接七个采样点；放大图片不会增加采样点。

[Python 示例](../../../examples/figure-stream/render.py)成功写入文件后，会打印一份 JSON 回执。`inputSha256` 标识按协议编码后的浮点数据，**不是**原 CSV 的摘要；`sha256` 才是输出文件的摘要。若需追溯实验过程，请另存原始 CSV 和实验记录。支持的图元类型、数据范围和行数上限见[协议说明](../../dev/FIGURE_STREAM.md)。如果一条曲线超过 100,000 个采样点，在同一命令中加上 `--profile dense-polyline-v1`。此选项仅用于单条折线，将默认的 100,000 行、4 MiB 上限提高到 500,000 行、8 MiB（按二进制输入计算）。不做抽点；超过限额就报错，不会给出一条悄悄截短的曲线。

也可以通过[本地 MCP 服务](../../../scripts/mathdraw_mcp/README.md)作图。操作者将二进制数据放进私有工作目录；代理用 `mathdraw_capabilities` 查询支持的图元，向 `mathdraw_render` 提交图的参数和数据标识 `dataRef`，再用 `mathdraw_artifact_verify` 核对输出文件。接口在 POSIX 系统上通过标准输入、输出通信。代理不用传原始数组，也不能指定读写路径。

### 画一张带孔的平面标量场图

[场数据 CSV](../../../examples/figure-stream/window-field.csv) 描述一个 6 × 4 mm 的矩形，中心挖去 2 × 2 mm 的正方形。剩余区域由八个三角形覆盖。**一行是一个三角形**，按 `x0,y0,v0,x1,y1,v1,x2,y2,v2` 排列，每个顶点保留自己的标量。示例电压并非实测：坐标以毫米计，电压的伏特数取 `x + y/2`。

```sh
python3 examples/figure-stream/render.py examples/figure-stream/window-field.csv field.svg \
  --mathdraw ./target/release/mathdraw --kind triangles2d-vertex-scalar \
  --x-range 0 6 --x-unit mm --y-range 0 4 --y-unit mm --value-range 0 8 --value-unit V
```

![斜向电压色带沿矩形分布，中央 x 为 2 至 4 mm、y 为 1 至 3 mm 的方孔未着色。](../../assets/figure-stream-window.svg)

图顶色标从 0 到 8 V，均分 16 段，每段宽 0.5 V。电压在每个三角形内按顶点值做线性插值；同一色带表示一个区间，不代表其中各点等电位。调整色标范围只会改变分段，不会改动输入电压。中央方孔内能看到坐标网格，但那里没有三角形，也就没有场值。若求解器给的是每个三角形一个常量，应改用 `--kind triangles2d-scalar`，按[七列格式](../../dev/FIGURE_STREAM.md#figure-descriptor-and-row-layout)填写，不必凑出三个顶点值。

`figure-stream` 分块读取二进制数据，收齐并校验后才返回完整的 PDF 或 SVG，不随数据到达逐帧刷新。以 lceda-connect 为例，制图可交给独立的本地 MathDraw 进程，三维表面视图、求解记录和交互式探针仍留在原应用。

## 1. 编译与运行环境（假设已安装 `mathdraw` 命令行工具）

以下 Haskell 示例需要**后台几何守护进程和绘图客户端**：守护进程负责几何计算、消隐与矢量导出，Haskell 程序负责描述场景并向守护进程发送指令。

本手册使用 **Core RPC v15**。只导入 `MathDraw.Plain` 即可使用下文的画笔助手和 Core 记录。

### 第 1 步：检查安装环境

```bash
mathdraw --check                 # 基础检查：两个守护进程会话及 PDF/SVG/GLB，无需 Giac、GHC
mathdraw --check --profile haskell    # 另行编译并运行已安装的离线模板
mathdraw --check --profile symbolic   # 另行验证 Giac 求解
mathdraw --check --profile typeset    # 实际调用 LaTeX 和 Typst 排版
mathdraw --check --profile animation  # 编码、解码 MDVA 并生成离线 HTML
mathdraw --check --strict             # 全部功能，任何一项失败都不通过
```

### 第 2 步：在终端 1 启动守护进程

```bash
mathdraw daemon
```

默认监听 Unix 套接字 `/tmp/mathdraw-daemon.sock`（如需自定义路径，可用 `mathdraw daemon --socket /tmp/my.sock`，并在运行客户端前设置 `export MATHDRAW_SOCKET=/tmp/my.sock`）。

### 第 3 步：在终端 2 初始化并编译运行你的绘图项目

请用尚不存在的 `my-drawing` 目录。下例采用 v0.2.0 和默认用户安装前缀。自定义安装时请调整 `share`。离线构建要求本地已有 GHC、Cabal 及 `network` 等 Haskell 依赖。

```bash
share="$HOME/.local/share/mathdraw/0.2.0"
cp -R "$share/template" my-drawing
cp -R "$share/haskell" my-drawing/mathdraw
cd my-drawing
cabal run --offline exe:mathdraw-example
```

### 第 4 步：读一遍完整的 `Main.hs`

上面运行的就是模板里的这个文件。把它作为第一个绘图程序时，只需要 Cabal 的 `base` 和 `mathdraw` 两项依赖。

```haskell
module Main (main) where

import MathDraw.Plain
import System.Exit (die)

example :: Draw ()
example = do
  ball <- meshSphere defaultSphere { sphRadius = 1.0, sphUSegs = 24, sphVSegs = 12 }
  let mat   = defaultMaterial |> withShading Gouraud
      scene = meshNode ball mat defaultSilhouette
  page <- renderScene defaultView (Viewport 144.0 144.0) scene
  pdf "sphere.pdf" page
  shipoutSvg "sphere.svg" defaultSvgSpec page
  shipoutGlb "sphere.glb" scene

main :: IO ()
main = runMathDrawDefault example >>= either (die . show) pure
```

运行后，当前目录会出现 `sphere.pdf`、`sphere.svg` 和 `sphere.glb`。`meshSphere` 在绘图会话内创建网格，`meshNode` 把它放进 `Scene3D`，`renderScene` 返回用于二维导出的 `Box2D`，`shipoutGlb` 直接接收三维场景。

可直接在浏览器打开 SVG。使用 Gouraud 着色时，SVG 对每个源三角形取顶点均色，PDF 在三角形内插值。参见[文件体积和显示效果](../../dev/SVG.md)。

`runMathDrawDefault` 来自 `MathDraw.Plain`。它读取 `MATHDRAW_SOCKET`，未设置时连接 `/tmp/mathdraw-daemon.sock`。Core 的对应入口 `runMathDraw` 接受显式套接字路径。`main` 将 `Draw` 动作交给会话运行，遇到 `Left` 时打印错误并以非零状态退出。

---

## 2. 先学会查文档：该看哪份、怎么看

按任务选择 Haskell 接口。模板依赖的 `mathdraw` 包提供 Core 和 Plain。[Lab 模块](../../../lab/API_REFERENCE.md)属于独立的 `mathdraw-lab` 包。

若不使用源码仓库，可从同一份 SHA256SUMS 选择 `mathdraw-lab-<运行时版本>-source.tar.gz`，解压到可写目录。将已安装的 `mathdraw` 加入 PATH，并准备 GHC、Cabal 和 Haskell 的 `network` 包，在该目录运行 `lab/scripts/mathdraw-lab saddle_xy.hs -o saddle.svg`。使用 Lab 发布 PDF 还需要 qpdf。单独安装运行时不会安装 Lab。

| 层级 | 前端 | 定位 |
| --- | --- | --- |
| 1 | `MathDraw.Core` | 原语、记录与显式导出策略，包括 `defaultSvgSpec` |
| 2 | `MathDraw.Plain` | 函数式组合（`\|>`、`default*`、`with*`）与通用二维/三维绘图 |
| 3 | `MathDraw.Lab`（`Figure` + Libraries） | 多面板排版、出版主题、欧氏/双曲几何、声明式约束求解与吴方法证明、手绘排线 |
| 4 | `MathDraw.Lab.Picture`（`Picture` + Libraries） | TikZ 风格、类型安全的声明式绘图 EDSL（`picture3d`、`picture2d`、`canvas2d`）；用户代码无需任何 `LANGUAGE` pragma（语言扩展仅限库内部） |

文档按用途拆分，遇到不同问题直接查对应手册即可：

| 你的目标 | 打开哪份文档 |
| --- | --- |
| 第一次上手、照着例子跑通第一张 2D / 3D 图 | 本手册 `QUICKSTART.md` |
| 查找日常绘图函数、默认配置（`default*`）、管道修改器（`with*`）、向量/矩阵工具 | [`PLAIN.md`](PLAIN.md) |
| 查找教材/论文示意图常见写法与避坑技巧（正交相机、标注居中、斜平面绕序等） | [`COOKBOOK.md`](COOKBOOK.md) |
| 查询所有底层原语、记录类型的**完整字段列表**与枚举的**全部构造子** | [`PRIMITIVES.md`](PRIMITIVES.md) |
| 使用 Giac 符号计算（CAS）或排查协议问题 | [`CAS_ADAPTER.md`](../../dev/CAS_ADAPTER.md) |
| 了解 Rust 内核、消隐（HLR）与导出器架构 | [`ARCHITECTURE.md`](../../dev/ARCHITECTURE.md) |

[Plain/Core 符号速查](SYMBOLS.md)列出本教程常用助手的签名与导入位置。

### 同一条曲线，换一个参数再画一次

[RelaxationCurves.hs](../../../lab/demos/RelaxationCurves.hs) 比较两种时间常数下的衰减曲线，纵坐标是归一化振幅 $A/A_0 = \exp(-t/\tau)$。把公式和绘制区间写在函数里，调用时只需给出时间常数（秒）和图例文字：

```haskell
decay :: Double -> String -> Pic2D ()
decay tau name =
  plot [domain (0, 3), legendLabel name] (\t -> exp (-t / tau))
```

示例在同一个 `picture2d` 里依次调用 `decay 0.5 "0.5 s"` 和 `decay 1.0 "1.0 s"`，两条曲线共用坐标轴。不用新增底层原语，也不用改通信协议。[三维示例](../../../lab/demos/PictureShowcase.hs) 用的是相同思路：只定义一次场景，再分别用几种画法呈现。

在仓库根目录运行：

```sh
lab/scripts/mathdraw-lab lab/demos/RelaxationCurves.hs -o decay.svg --receipt
```

打开 SVG 核对：两条曲线从 1 出发；在 1 秒处，时间常数短的那条应降至约 0.135，另一条约为 0.368。这些值由公式算出，不是渲染器给出的保证。要检查传给同事的文件，可用回执里的 SHA-256 运行[文件核验工具](../../dev/AGENT_ARTIFACTS.md)。它能检查文件是否相同、结构是否有效，但不会替你判断模型、采样和标注是否正确。

### 2.1 怎么读函数的类型签名与参数说明

Haskell 函数签名用 `->` 分隔各个参数，**最后一个类型是返回值**。例如核心原语手册中的签名：

```haskell
renderScene :: ViewSpec -> Viewport -> Scene3D -> Draw Box2D
```

读法如下：
1. 第 1 个参数是 `ViewSpec`（相机、光照、渲染模式与微调参数）；
2. 第 2 个参数是 `Viewport`（画布宽高，单位为 PostScript 点 `pt`）；
3. 第 3 个参数是 `Scene3D`（要画的几何体、曲线、标注或 2D 叠层）；
4. 返回 `Draw Box2D`：表示这是一个在 `Draw` 绘图会话中执行的动作，结果是一个可以继续拼版（如 `hcatSep`、`vcatSep`）或导出（`shipoutPdf`、`shipoutSvg`）的二维盒子 `Box2D`。

再看纯修改器函数的惯例（配置参数在前、目标对象在后）：

```haskell
withShading :: ShadingMode -> MaterialSpec -> MaterialSpec
```

这种顺序专门为管道运算符 `|>`（把左边的值传给右边的函数）设计，让链式配置像自然语言一样从上到下阅读：

```haskell
let mat = defaultMaterial
      |> withBaseColor white
      |> withSpecular 0.26
      |> withShading Gouraud
```

`Maybe a` 可填 `Just 值` 或 `Nothing`。后者的含义取决于字段。例如 `viewTuning = Nothing` 使用守护进程的默认调优参数，`matMeshEdge = Nothing` 则省略网格边描边。

### 2.2 怎么知道一个参数有哪些可用选项（构造子与记录字段）

当你看到某个参数类型是 `ShadingMode`、`PathCmd` 或 `MaterialSpec`，想知道「它到底能填哪些值」时，直接在 [`PRIMITIVES.md`](PRIMITIVES.md)（或 `haskell/src/MathDraw/Core/Types.hs`）搜索该类型名，看它的 `data` 定义即可：

- **枚举/和类型（Sum Type）**：`|` 分隔的每一个大写名称都是一个**可用构造子**。例如：
  ```haskell
  data ShadingMode = Faceted | Gouraud
  data PathCmd
    = MoveTo Pt2
    | LineTo Pt2
    | CubicTo Pt2 Pt2 Pt2
    | QuadTo Pt2 Pt2
    | ArcTo Double Double Double Bool Bool Pt2
    | ClosePath
  ```
  看到定义就知道：`withShading` 可以填 `Faceted`（平面分面）或 `Gouraud`（平滑 Gouraud 着色）。分阶色带通过材质字段 `matCelBands` 配置。构造二维路径可以组合 `MoveTo`、`LineTo`、`CubicTo`、`ClosePath` 等。
- **记录类型（Record Type）**：大括号 `{ ... }` 里列出了全部字段与类型。日常无需手写全部字段，先用 `PLAIN` 提供的 `default*`（如 `defaultMaterial`、`defaultView`、`defaultTuning`），再用记录更新语法 `{ 字段 = 新值 }` 只改关心的那一项即可：
  ```haskell
  let noBorder = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      glossy   = defaultMaterial { matShininess = 32.0 }
  ```

---

## 3. 二维图形：从路径到 PDF 和 SVG

### 3.1 从完整的二维程序开始

在第 1 节复制的项目中，把下面的代码保存为 `FirstPlot.hs`。在 `mathdraw-example.cabal` 末尾加入一个新的可执行目标。`System.Directory` 来自 `directory`，`System.Exit` 来自 `base`，绘图符号来自 `mathdraw`。

```cabal
executable first-plot
  main-is: FirstPlot.hs
  default-language: Haskell2010
  build-depends: base >= 4.14 && < 5, directory, mathdraw
```

```haskell
module Main (main) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

drawPlot :: Draw ()
drawPlot = do
  let blue = rgb 0.12 0.22 0.92
      axisGray = rgb 0.82 0.82 0.82
      axis = Path2DItem [MoveTo (16, 24), LineTo (160, 24)]
               Nothing FillNonZero (Just (strokeSolid axisGray 1.0))
      line = Path2DItem [MoveTo (16, 24), LineTo (146, 76)]
               Nothing FillNonZero (Just (strokeSolid (withAlpha 0.50 blue) 2.0))
      baseLayer = overlayFromPaths [axis]

  label <- assetText (defaultTextSpec { textSizePt = 10 }) black "y = 0.4x"
  let (wPt, hPt) = assetSizePt label
      stamp = StampedAsset2D 115 82 wPt hPt label Nothing
      topLayer = overlayFromNodes [OverlayPath line, OverlayStamp stamp]
      scene = mconcat [overlayNode baseLayer, overlayNode topLayer]
      view = defaultView
        { viewTuning = Just (defaultTuning { tunPanelBorderWidthPt = 0.0 }) }
  panel <- renderScene view (Viewport 180 108) scene
  pdf "review/first_plot.pdf" panel
  shipoutSvg "review/first_plot.svg" defaultSvgSpec panel

main :: IO ()
main = do
  createDirectoryIfMissing True "review"
  result <- runMathDrawDefault drawPlot
  either (die . show) pure result
```

保持守护进程运行，执行 `cabal run --offline exe:first-plot`，打开 `review/first_plot.pdf` 或 `review/first_plot.svg`。

- `rgb` 构造 RGB 颜色，`withAlpha 0.50` 设为半透明，`black` 和 `white` 是 Plain 的颜色常量。`strokeSolid` 根据颜色和线宽生成描边。`defaultTextSpec` 让 `assetText` 使用默认文字排版。签名见[符号速查](SYMBOLS.md)。
- `StampedAsset2D x y width height asset color` 依次接收左下角坐标、显示宽高、资产和颜色覆盖。坐标与尺寸都用 PostScript 点（bp）。`Nothing` 保留原颜色，`Just col` 指定覆盖色。例子直接用 `assetSizePt` 保留文字的自然尺寸。
- `Overlay2DLayer clip clipRule opacity nodes` 按节点顺序绘制路径、贴印和子组。Plain 的 `overlayFromNodes` 默认无裁剪、非零绕数、整层不透明度 1。`overlayFromPaths` 只接收路径项。`Path2DItem cmds fill fillRule stroke` 的填充规则与图层裁剪规则独立。
- `Overlay2DLayer` 自身没有 `Monoid` 实例。`overlayNode` 把每层包装成 `Scene3D`，再用 `mconcat` 按给定顺序合成，保留各层裁剪。这里的矢量底层先画，文字和蓝线所在上层后画。
- `defaultView` 提供默认视图。在 `viewTuning` 中设置 `tunPanelBorderWidthPt = 0` 可隐藏面板边框。以 `(16, 24)` 为图中坐标原点，蓝线向右 130 bp、向上 52 bp。180 × 108 bp 的视口加上四边各 14 bp 的页边距，输出页面为 208 × 136 bp。
- `main` 先创建相对于当前目录的 `review/`，再调用 `runMathDrawDefault`。`True` 允许目录已经存在，也允许按需创建父目录。

#### 给第一张图加上一个尖角三角形

原图只有单独的线段，只有端帽会影响它们的端点。要看到折角，把下面两段定义放在同一份 `FirstPlot.hs` 的导入之后、`drawPlot` 之前。再把 `[axis]` 改为 `[axis, triangle]`，重新运行 `cabal run --offline exe:first-plot`。

```haskell
geometryPen :: StrokeStyle
geometryPen = (strokeSolid black 1.35)
  { strokeLineJoin = JoinMiter
  , strokeLineCap = CapButt
  , strokeMiterLimit = 20
  }

triangle :: Path2DItem
triangle = Path2DItem
  [MoveTo (20, 68), LineTo (20, 94), LineTo (92, 68), ClosePath]
  (Just (withAlpha 0.10 black))
  FillNonZero
  (Just geometryPen)
```

`geometryPen` 和 `triangle` 是本例自定义的名称。`strokeSolid` 来自 Plain，默认圆角、圆帽、上限 4。`StrokeStyle`、`LineJoin`、`LineCap` 来自 Core。把 `JoinMiter` 改成 `JoinRound` 或 `JoinBevel` 可比较三个角。`ClosePath` 使首尾也按 join 相接。用 `LineTo (20, 68)` 代替它时首尾仍为开放端点，这时试试 `CapButt`、`CapRound`、`CapSquare`。换画笔保持数学顶点不动，斜接上限是无量纲比例。

直接写 Core 构造器时，等价的画笔为 `StrokeStyle black 1.35 [] JoinMiter CapButt 20`，这里的 `black` 也来自 Plain。若要把三角形制成资产，在 `Draw` 中调用 `assetPath [triangle]`。若已有 SVG 路径字符串 `d`，则调用 `assetSvgPath defaultFlatten d Nothing (Just geometryPen)`，第一个参数为展平设置。Plain 的 `defaultFlatten` 等于 `AssetFlattenSpec 10`。详见[原语手册](PRIMITIVES.md#描边几何)。

### 3.2 运行综合二维示例

现在运行随模板提供的 `Quickstart2DDemo.hs`。这个示例加入网格、曲线求交、剖面填充和三种文字对齐。下面从源码提取主流程，完整文件已经包含所有几何 helper。

```sh
cabal run --offline exe:quickstart-2d-demo
```

![二维综合示例渲染效果](../../assets/quickstart_2d.png)

### 3.3 建立画布与数学坐标映射

`MathDraw` 的二维叠层（`Overlay2DLayer`）统一以 PostScript 点（`pt`）为单位，左下角为 `(0, 0)`，`+X` 向右、`+Y` 向上。我们把数学区域 $[-8, 8]^2$ 线性映射到 $360\,\text{pt} \times 360\,\text{pt}$ 的正方形画布上：

```haskell
canvasSize :: Double
canvasSize = 360.0

scalePt :: Double
scalePt = canvasSize / 16.0

toPt :: Pt2 -> Pt2
toPt (x, y) = ((x + 8.0) * scalePt, (y + 8.0) * scalePt)
```

视口边长为 360 bp，即 5 in。TeX 中 1 in 等于 72.27 pt。按自然尺寸对齐视口时使用 `360bp` 或 `5in`。含页边距的输出页面为 388 × 388 bp。

有了 `toPt` 之后，所有数学坐标都可以先用自然数学值计算，再在生成 `PathCmd` 时统一转为画布坐标：

```haskell
polylineCmds :: [Pt2] -> [PathCmd]
polylineCmds []       = []
polylineCmds (p : ps) = MoveTo (toPt p) : map (LineTo . toPt) ps

polygonCmds :: [Pt2] -> [PathCmd]
polygonCmds [] = []
polygonCmds ps = polylineCmds ps ++ [ClosePath]

strokePath :: Color -> Double -> [Pt2] -> Path2DItem
strokePath col w pts = Path2DItem (polylineCmds pts) Nothing FillNonZero (Just (strokeSolid col w))

fillPolygon :: Color -> [Pt2] -> Path2DItem
fillPolygon col pts = Path2DItem (polygonCmds pts) (Just col) FillNonZero Nothing
```

### 3.4 「点」：网格原点、样式标记与文字标注

点标记可以通过极小半径的正多边形或矩形填充来绘制，支持任意颜色、透明度（`withAlpha`）与尺寸：

```haskell
-- Filled circle marker with radius in pt
dotMarker :: Color -> Double -> Pt2 -> Path2DItem
dotMarker col radPt (mx, my) =
  let rMath = radPt / scalePt
      n = 24 :: Int
      pts = [ let a = 2.0 * pi * fromIntegral i / fromIntegral n
              in (mx + rMath * cos a, my + rMath * sin a)
            | i <- [0 .. n - 1] ]
  in fillPolygon col pts

-- Translucent square marker with half-size in pt
squareMarker :: Color -> Double -> Pt2 -> Path2DItem
squareMarker col halfPt (mx, my) =
  let h = halfPt / scalePt
  in fillPolygon col [(mx - h, my - h), (mx + h, my - h), (mx + h, my + h), (mx - h, my + h)]
```

文字标注使用随运行时分发的默认字体。使用 `assetText` 生成 `Asset2D`，再通过 `StampedAsset2D` 贴到指定的画布坐标上：

在 `buildDemo` 中用 `let` 定义配色，用 `<-` 取得文字资产。字符串中的 `cm` 和 `em` 只是标签文字。实际锚点采用绘图坐标 `pA1 = (-4, 1.65)` 与 `pA2 = (-4, 4)`。

```haskell
  let redCol  = rgb 0.92 0.10 0.10
      blueCol = rgb 0.12 0.22 0.92
      blueSoft = withAlpha 0.50 blueCol

  aO  <- assetText (defaultTextSpec { textSizePt = 9.5 }) black "O = (0, 0)"
  aA1 <- assetText (defaultTextSpec { textSizePt = 9.5 }) redCol "A1 = (-4cm, 4em)"
  aA2 <- assetText (defaultTextSpec { textSizePt = 9.5 }) blueCol "A2 = (-4cm, 4cm)"
```

> 如需排版公式，可用 `assetFormula FormulaLaTeX "$p_1$"`（需要 LaTeX 和 dvisvgm）或 `assetFormula FormulaTypst "$p_1$"`（需要 Typst）。返回的 `Asset2D` 可继续放入叠层。

### 3.5 「线」：直线、显式函数、参数曲线与数值求交

1. **直线**：直接给出两点坐标，如橙色直线 $y = 2x + 1$（$x \in [-3, 3]$）与青色直线 $y = -0.9x + 7$（$x \in [-1, 7.6]$）。
2. **显式函数与奇点处理**：
   - 绿色指数曲线 $y = x e^{-x}$ 在 $[-1.5, 7.5]$ 上均匀划分 320 段，含端点共 321 个采样点。
   - 黑色曲线 $y = 3\sin(1/x)$ 分为 $[-7, -0.018]$ 和 $[0.018, 7.8]$ 两支，每支 750 段（751 点）。分开绘制可避免跨零连线。均匀采样仍可能漏掉缺口附近的振荡。
3. 红色椭圆 $(7\sin t, 4\cos t)$ 在 $[0, 2\pi]$ 上划分为 240 段，首尾采样点重合。
4. 对每个交点，先选择残差函数连续且两端异号的区间，再用 `bisectRoot` 二分 50 次。青色直线分别与橙色直线交于 $p_1$、与椭圆交于 $p_2,p_3$、与振荡曲线交于 $p_4$。另外两个区间定位橙色直线与椭圆的两个交点。

```haskell
bisectRoot :: (Double -> Double) -> Double -> Double -> Double
bisectRoot f = go (50 :: Int)
  where
    go 0 a b = 0.5 * (a + b)
    go k a b =
      let m = 0.5 * (a + b)
      in if f a * f m <= 0.0 then go (k - 1) a m else go (k - 1) m b
```

### 3.6 区域裁剪与剖面线填充（`Overlay2DLayer`）

`Overlay2DLayer` 的第 1 个字段 `overlayClip :: Maybe [PathCmd]` 支持原生矢量裁剪路径：
- **右侧黑色 45° 斜线**：把 $y = xe^{-x}$ 在 $[2, 8]$ 与 $x$ 轴围成的闭合多边形作为 `overlayClip`，在层内画一组 $+45^\circ$ 平行线；
- **左侧橙色交叉网格（crosshatch）**：把 $y = 3\sin(1/x)$ 在 $[-6, -2]$ 与 $x$ 轴围成的闭合多边形作为 `overlayClip`，在层内同时画 $+45^\circ$ 与 $-45^\circ$ 两组橙色平行线。

### 3.7 把 helper 接到程序入口

`buildDemo :: Draw ()` 从纯 Haskell 的几何数据出发，调用 `assetText` 生成标签。`stampLeftOf` 让标签贴在锚点左侧，`stampAbove` 在锚点上方居中，`stampBelowRight` 贴在右下方。三者都用 `toPt` 映射锚点，再由 `assetSizePt` 的宽高比和指定高度计算占用宽度。

下面用 Plain 的辅助函数写出模板中 `buildDemo` 结尾的等价图层。`baseLayer` 先画网格和坐标轴，两个带裁剪的剖面层随后绘制，`topLayer` 最后画曲线、标记和文字。

```haskell
  let labelStamps =
        [ stampBelowRight aO  9.5 black   (0.0, 0.0) 10.0 6.0
        , stampLeftOf     aA1 9.5 redCol  pA1        5.0
        , stampLeftOf     aA2 9.5 blueCol pA2        5.0
        , stampAbove      aP1 9.0 black   p1         4.0
        , stampAbove      aP2 9.0 black   p2         4.0
        , stampAbove      aP3 9.0 black   p3         4.0
        , stampAbove      aP4 9.0 black   p4         4.0
        ]

      baseLayer = overlayFromPaths (gridItems ++ axesItems)
      topLayer  = overlayFromNodes
        (map OverlayPath ([orangeLine, cyanLine, sinNeg, sinPos, expCurve, ellipseCurve] ++ pointItems)
          ++ map OverlayStamp labelStamps)

      scene = mconcat
        [ overlayNode baseLayer
        , overlayNode expHatchLayer
        , overlayNode sinHatchLayer
        , overlayNode topLayer
        ]

      vp = Viewport canvasSize canvasSize
      viewSpec = defaultView { viewTuning = Just (defaultTuning { tunPanelBorderWidthPt = 0.0 }) }

  panel <- renderScene viewSpec vp scene
  pdf "review/quickstart_2d_demo.pdf" panel
  shipoutSvg "review/quickstart_2d_demo.svg" defaultSvgSpec panel
```

下面是模块头和入口。几何辅助函数与 `buildDemo` 放在两者之间，完整内容见模板。Cabal 调用 `main`。交互预览时，运行 `cabal repl exe:quickstart-2d-demo` 后调用 `renderPreview`。

```haskell
module Main (main, renderPreview) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (exitFailure)

-- Geometry helpers and buildDemo are defined here in the full source.

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  res <- runMathDrawDefault buildDemo
  case res of
    Right () -> putStrLn "Rendered review/quickstart_2d_demo.pdf and .svg"
    Left err -> do
      putStrLn ("Quickstart2DDemo failed: " ++ show err)
      exitFailure

main :: IO ()
main = renderPreview
```

模板已经在 `quickstart-2d-demo` 目标里声明 `directory`。仓库里的目标同名，从仓库根目录也可运行。完整源码见 [Quickstart2DDemo.hs](../../../examples/plain/haskell/Quickstart2DDemo.hs)。

---

## 4. 第二部分：三维图形（面 → 体：Chmutov 代数曲面）

`ChmutovSurfaceDemo.hs` 的三幅图分别取 $d = 4, 6, 8$。我们采样隐式曲面，计算解析法向，按高度配色并采用 Gouraud 着色。

运行模板中的 `ChmutovSurfaceDemo.hs`，输出 `review/chmutov_surface_demo.pdf` 和 `review/chmutov_surface_demo.svg`。模板的目标已经声明 `directory` 和 `filepath`。`Control.Exception` 与 `System.Exit` 来自 `base`。

```sh
cabal run --offline exe:chmutov-surface-demo
```

![Chmutov 代数曲面三联图](../../assets/quickstart_3d.png)

### 4.1 样例采用的曲面方程

样例使用 Banchoff 受 Chmutov 启发构造的偶数次光滑曲面族，见 [MathWorld 式（8）](https://mathworld.wolfram.com/ChmutovSurface.html)。该页式（1）给出 Chmutov 原本研究奇点的构造。记第一类切比雪夫多项式为 $T_d$，样例绘制以下零水平集。

$$f_d(x,y,z) = T_d(x) + T_d(y) + T_d(z) = 0$$

其中 $T_d(t)$ 满足简洁的三项递推关系，其导数 $T_d'(t)$ 也有解析递推式：

$$T_0(t) = 1,\quad T_1(t) = t,\quad T_{n+1}(t) = 2t\,T_n(t) - T_{n-1}(t)$$

$$T_0'(t) = 0,\quad T_1'(t) = 1,\quad T_{n+1}'(t) = 2T_n(t) + 2t\,T_n'(t) - T_{n-1}'(t)$$

偶数次多项式在实轴上满足 $T_d(t)\geq -1$。当 $f_d\leq0$ 时，每项至多为 2。在 $[-1,1]$ 以外，$T_d(t)=\cosh(d\,\operatorname{arcosh}|t|)$，所以每个坐标都满足

$$|t| \leq x_{\max} = \cosh(\operatorname{arcosh}(2)/d).$$

| $d$ | $T_d(t)$ | $x_{\max}$ 近似值 | 采样范围半宽 $b$ |
| --- | --- | --- | --- |
| 4 | $8t^4-8t^2+1$ | 1.055 | 1.16 |
| 6 | $32t^6-48t^4+18t^2-1$ | 1.024 | 1.10 |
| 8 | $128t^8-256t^6+160t^4-32t^2+1$ | 1.014 | 1.07 |

$T_d$ 在驻点处的值只能是 $+1$ 或 $-1$，三个这样的值之和不可能为零。因此曲面上的 $\nabla f_d$ 处处非零。取 $f_d\leq0$ 为实体，外单位法向量为

$$\mathbf{n}(x,y,z) = \frac{\nabla f_d}{\|\nabla f_d\|} = \frac{(T_d'(x),\,T_d'(y),\,T_d'(z))}{\sqrt{T_d'(x)^2 + T_d'(y)^2 + T_d'(z)^2}}.$$

### 4.2 「面」：从隐式方程到光滑法线与彩虹着色

在 `ChmutovSurfaceDemo.hs` 中，我们分三步把隐式曲面变成高质量三角网格：

1. Surface Nets 在 $[-b,b]^3$ 网格中找出符号变化的单元，取边交点的均值。样例最多执行五步牛顿迭代，每步将结果限制在略微放宽的单元范围内。限幅前的更新式为
   $$\mathbf{p} \leftarrow \mathbf{p} - \frac{f_d(\mathbf{p})}{\|\nabla f_d(\mathbf{p})\|^2}\nabla f_d(\mathbf{p})$$
   残差或梯度模平方足够小时提前结束迭代，再用所得顶点计算单位法向量。
2. **统一外法向绕序**：对每个跨零网格边生成的四边形按短对角线剖分为两个三角形，并检查 $(p_b - p_a) \times (p_c - p_a)$ 与顶点法线之和的点积符号，确保所有面片绕序一致朝外。
3. 将顶点高度 $z$ 归一化到 $[0,1]$。在紫、蓝、青、薄荷绿、暖黄、珊瑚橙和红这七个色标之间做六段线性插值。

### 4.3 「体」：导入实体、材质光照与三联排版

把带 `v` 与 `vn` 的网格写入临时 `.obj` 后，用 `MathDraw.Plain` 的几行高阶 API 即可完成三维实体渲染与拼版：

**注意：`meshNode` 返回 `Scene3D`，不是 `MeshNode` 记录。需要记录时使用 `MeshNode` 构造器。**

```haskell
renderChmutovPanel :: Pt3 -> FilePath -> [(Double, Double, Double)] -> Draw Box2D
renderChmutovPanel camPos objPath faceColors = do
  -- 1. Preserve OBJ normals and scale the longest bounding-box edge to 2
  rawMesh     <- meshImport defaultMeshImport objPath
  -- 2. Attach per-vertex rainbow RGB colors
  coloredMesh <- meshSetVertexColors faceColors rawMesh
  -- 3. Set the base color, specular strength, shininess and shading
  let mat = defaultMaterial
        |> withBaseColor white
        |> withSpecular 0.26
        |> withShading Gouraud
        |> (\m -> m { matShininess = 32.0 })
      vp = Viewport 180.0 165.0
      noBorder = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      -- 4. Symmetric 3/4 camera, bright front-top lighting, borderless panel
      viewSpec = (defaultView
        |> withCamera (CameraSpec camPos (0.0, 0.0, 0.0) 24.0 Nothing Nothing Nothing)
        |> withLighting (LightingSpec (2.2, 2.0, 2.2) 0.58 0.44))
        { viewTuning = Just noBorder }
  -- 5. Render to Box2D (noSilhouette omits dark outlines for a pure glossy look)
  renderScene viewSpec vp (meshNode coloredMesh mat noSilhouette)
```

### 4.4 从临时网格到整页输出

完整程序的 `renderPreview` 先创建 `review/`，再为三个阶数生成 OBJ。`writeChmutovObj` 写出顶点、解析法线和面，同时按三角形角点顺序返回颜色。`buildDemo` 在同一会话内导入并渲染三个网格，用 `hcatSep 36.0` 排列布局盒，再写出 PDF 和 SVG。`finally` 在绘图会话结束时删除临时 OBJ。

```haskell
buildDemo :: [(Pt3, FilePath, [(Double, Double, Double)])] -> Draw ()
buildDemo specs = do
  panels <- mapM (\(cam, p, cols) -> renderChmutovPanel cam p cols) specs
  let page = hcatSep 36.0 panels
  pdf "review/chmutov_surface_demo.pdf" page
  shipoutSvg "review/chmutov_surface_demo.svg" defaultSvgSpec page

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  tmpDir <- getTemporaryDirectory
  let objSpecs =
        [ (4, 34, 1.16, (5.2, 5.2, 2.95), tmpDir </> "mathdraw_chmutov_d4.obj")
        , (6, 44, 1.10, (5.2, 5.2, 3.10), tmpDir </> "mathdraw_chmutov_d6.obj")
        , (8, 54, 1.07, (5.2, 5.2, 3.25), tmpDir </> "mathdraw_chmutov_d8.obj")
        ]
      cleanup = mapM_ (\(_, _, _, _, p) -> removeFile p) objSpecs
  loaded <- mapM (\(d, n, b, cam, p) -> do
    cols <- writeChmutovObj p d n b
    return (cam, p, cols)) objSpecs
  res <- runMathDrawDefault (buildDemo loaded) `finally` cleanup
  case res of
    Right () -> putStrLn "Rendered review/chmutov_surface_demo.pdf and .svg"
    Left err -> do
      putStrLn ("ChmutovSurfaceDemo failed: " ++ show err)
      exitFailure

main :: IO ()
main = renderPreview
```

看完整源码请打开 [ChmutovSurfaceDemo.hs](../../../examples/plain/haskell/ChmutovSurfaceDemo.hs)。

---

## 5. 下一步探索

- 构造参数曲面（`meshParamSurface`）、旋转体（`meshRevolve`）、扫掠体（`meshSweep`），做布尔运算（`meshBool`）或贴图（`wrapOnto`），参见[原语手册](PRIMITIVES.md)。
- 采样辅助函数、网格轮廓的 `silBoth` 与空间曲线的隐藏笔配置，参见 [Plain 手册](PLAIN.md)。
- 正交投影示意图、尺寸线和标注，参见[实战指南](COOKBOOK.md)。

### 文字和出版

`MathDraw.Plain` 中的 `assetText (defaultTextSpec { textSizePt = 12 }) black "AV"` 只向外层交接资产。相同文字需要度量、轮廓或多种颜色时，直接复用 `shapeText` 的结果。按自然尺寸贴印时，将墨迹框左下角偏移加到基线。默认字号 10 bp，采用标准字偶距和连字，缺字会报错。空格会改变前进量。多行按基线分开排版，见[完整示例](../../../haskell/test/TextSpec.hs)。

`pdf "plot.pdf" panel` 采用首选嵌入模式，丢弃成功报告。需要核对嵌入和映射时，用 `report <- shipoutPdf "plot.pdf" (PdfSpec PdfRequireEmbedded Nothing) panel`。详见[原语手册](PRIMITIVES.md#单段文字与-pdf-策略)。
