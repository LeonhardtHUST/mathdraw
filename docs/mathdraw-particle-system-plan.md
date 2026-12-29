# MathDraw 二维与三维粒子系统推进方案

**状态**　待审阅。调研与实测基于 `817aff1`，2026-12-30。本文提出的类型、指标和实现顺序均未写入正式接口。

**建议先做两件事。把采样点作为一批数据交给内核，只把对画面有贡献的几何交给阅读器。** 先用全遮挡、互遮挡、半透明和全部可见四组对照验收。再用同一份数据绘制轨迹、统计密度和等值面。体积光学放在最后，单独验收数值误差。

- **上层决定画什么。** Plain、[Lab.Picture](../lab/src/MathDraw/Lab/Picture.hs) 或应用选择样本、尺寸、笔、颜色、透明度、积分模型、时间窗、密度的物理含义和误差许可。换相机、增加点数、超出预算，都不能让内核自行把点云换成热图。
- **Core 提供正交运算。** 批量存储与引用、重复几何放置、折线连接、空间查询与可见性、数值累积。二维和三维共享数据与绘制结果。物理模型、样式预设和自动选画法都留在上层。
- **保持一个可见性内核。** 点、线、面服从同一画序、裁剪、透明组和来源约定。完全被挡住的标记不写入输出，局部被挡保留可见部分，仍有透射就保留贡献。密度统计是否包括背后的粒子由上层的数学定义决定。
- **结果全程为矢量。** 粒子及其派生图只生成路径、矢量裁剪、着色三角形和透明组。禁止生成图像对象、图像蒙版、逐像素矩形阵列、截图、外部图像引用或位图导出接口。测量阅读器时只在内存中比较渲染结果。

| 阅读入口 | 需要做的判断 |
| --- | --- |
| [实测](#1-当前成本在哪里) | 哪些工作能直接省掉，哪些只是换了发生位置 |
| [项目边界](#2-现有能力与需要裁定的边界) · [调研](#3-开源实现和论文提供的依据) | 复用哪些现有能力，借鉴哪些算法 |
| [最小接口](#4-数据和运算如何拆开) · [可见性](#5-先判可见再生成路径) | 如何让每个视图的成本接近实际可见量 |
| [数值场](#6-轨迹密度和体积的数值约定) · [十三类图](#7-十三类图怎样组合) | 物理量、绘制意图和可见性分别由谁决定 |
| [验收与推进](#8-实施顺序和验收) · [复测](#附录-复测方法) | 哪些条件通过后才扩大范围 |

## 1. 当前成本在哪里

### 1.1 看不见的粒子仍可能很贵

本机用现有 Haskell Core 调用当前提交以 release 模式编译的守护进程。固定正交相机，512 × 384 pt 视口。常规标记为同一实心 1 pt 菱形，`marker3dDepthTest = True`。每例新进程运行五次，取中位数。耗时从启动 Haskell 客户端算到同一 `Box2D` 依次写完 PDF 和 SVG，包含造数、编码、RPC 和退出，不含启动 daemon。请求量为 daemon 收到的全部请求体之和，不含四字节帧头。MB 按 10⁶ 字节，MiB 按 2²⁰ 字节。

| 场景 | 输入点 | 总耗时 ms | 请求 MB | PDF 字节 | SVG 字节 | SVG 中的标记路径数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 只有不透明墙 | 0 | 12 | <0.01 | 809 | 680 | 0 |
| 墙后 | 10,000 | 115 | 1.45 | 809 | 680 | 0 |
| 墙后 | 100,000 | 1,058 | 14.50 | 809 | 680 | 0 |
| 半透明墙后，墙的填充 alpha 为 0.4 | 10,000 | 454 | 1.45 | 227,416 | 994,350 | 10,000 |
| 只有前排 4 pt 菱形 | 100 | 12 | 0.016 | 3,247 | 9,557 | 100 |
| 相同前排，另加 9,900 个完全被挡住的 1 pt 菱形 | 10,000 | 294 | 1.45 | 15,440 | 964,214 | 10,000 |
| 没有墙，所有点分离 | 100,000 | 4,753 | 14.50 | 2,185,440 | 9,637,601 | 100,000 |

**三份不透明墙 PDF 逐字节相同，三份 SVG 也分别相同。** 现有标记能省掉被网格完全挡住的输出。10 万点仍耗费约 799 ms 做 Haskell 求值与编码、141 ms 解码、85 ms 场景渲染。全遮挡时优先减少输入构造、传输和临时几何。前排菱形实验另有 9,900 个本可省掉的绘制项。它们没有被现有标记之间的深度关系剔除。两件事需要分别计量。

**边缘反例。** 两个 4 pt 菱形分别位于半墙边界两侧，横向偏移为 −0.25 和 +0.25 pt，前者的中心被挡，后者的中心露出。SVG 只剩一个完整菱形。按面积可见性，两者应各保留一部分。当前 `Marker3D` 的锚点约定适合标注，不能直接作为有面积粒子的判据。

### 1.2 全部可见时，写出和阅读器占大头

| 现有表示 | 实例或采样量 | 总耗时 ms | PDF / SVG，kB | SVG path 数 | MuPDF 建表 / 2048 重绘 ms | librsvg 解析 / 2048 重绘 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `meshInstanced` 球 | 1,024 | 1,833 | 70.8 / 96.9 | 1 | 3.3 / 12.4 | 1.6 / 27.1 |
| `Marker3D` 菱形 | 1,024 | 53 | 24.6 / 99.2 | 1,024 | 3.3 / 8.4 | 2.9 / 7.0 |
| `Marker3D` 菱形 | 100,000 | 4,753 | 2,185 / 9,638 | 100,000 | 348 / 221 | 441 / 435 |
| 二维独立路径 | 10,000 | 406 | 237 / 485 | 10,000 | 33.6 / 28.8 | 21.8 / 43.8 |
| 二维每 256 个合为一条路径 | 10,000 | 234 | 221 / 315 | 40 | 13.9 / 37.3 | 4.9 / 41.4 |
| 二维全部合为一条路径 | 10,000 | 275 | 221 / 315 | 1 | 15.3 / 40.4 | 4.5 / 50.6 |
| 单色轨迹 | 128 × 128 段 | 73 | 67.6 / 198 | 128 | 3.6 / 28.1 | 2.3 / 25.2 |
| 同轨迹逐顶点变色 | 128 × 128 段 | 243 | 126.8 / 2,890 | 16,384 | 18.5 / 35.3 | 70.8 / 108.5 |
| 先累计到 65 × 49 个节点，再绘制标量场 | 1,000,000 | 273 | 11.9 / 6.5 | 13 | 0.16 / 47.5 | 0.4 / 14.2 |

- 小球请求分段 8 × 4，[球面构造](../crates/mathdraw-core/src/geometry/mesh.rs) 实取 12 × 8。实测 119,808 个顶点、172,032 个三角形、3,682,551 对候选。daemon 峰值驻留约 138 MiB，对应标记约 19 MiB。位置一致，球和菱形的深度及外形不同。
- 10 万个分离标记中，Haskell 客户端峰值约 265 MiB，daemon 约 135 MiB，缓存峰值约 50 MiB。场景渲染 98 ms，PDF 写出计时 3,721 ms。仅加速投影无法解决总体耗时。
- 最后一行在 Haskell 流式累积数值，再经现有网格接口输出。输入近乎均匀，量化后很多区域同色。换成高频地形或细丝时文件会变大。它测的是统计场，失去单点身份，不能拿来承诺百万个独立粒子的速度。固定网格也只用于对照。

### 1.3 同一组菱形下，哪些编码值得采用

从 10 万个分离标记的 PDF 中取出内容流，保留坐标、颜色、顺序、视口裁剪与缩放。单独重组操作符，沿用本项目 libdeflate 1.27 的最高压缩级别。压缩取三次中位数，阅读器取五次中位数。此为隔离试验，未改正式导出器。PDF 字节只计页面压缩流，未计资源字典和 Form 对象。

| PDF 操作 | 未压缩 MB | 压缩流 MB | 压缩 ms | 建表 ms | 1024 / 2048 重绘 ms | MuPDF 画面与原件一致的宽度 |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| 逐点设置状态 | 15.57 | 2.185 | 3,822 | 356 | 138 / 227 | 540、1024、2048、4096 |
| **共享状态，每点独立填充** | **6.87** | **2.049** | **1,127** | **131** | **134 / 229** | **540、1024、2048、4096** |
| 每 256 点合为一次填充 | 6.57 | 2.029 | 993 | 101 | 214 / 361 | 2048、4096 |
| 每点引用同一 Form | 3.49 | 0.568 | 786 | 678 | 189 / 273 | 540 |

同一个 SVG 做独立试验。把完全相同的填充属性提到父组，保持逐点绘制，9.64 MB 降至 4.44 MB。librsvg 解析从 433 降至 343 ms，2048 重绘从 486 降至 466 ms。改用 99,997 次 `<use>` 后只再省约 0.10 MB，重绘升至 775 ms。其余 3 个标记在原文件取整后形状有差异，保持原路径。共享属性在 1024 和 2048 宽均逐像素相同，引用方案两档均有差异。

**首选连续同状态共用绘制参数，保持原有填充次数和顺序。** 路径数量、文件大小与重绘耗时是三个独立指标。数学上不相交的图形，缩小时也可能落在同一像素内。多个子路径一次填充和多次独立填充可能得到不同的边缘覆盖。以上只支持这组标记的决策，不对所有几何作等价承诺。

## 2. 现有能力与需要裁定的边界

| 现状与证据 | 对设计的约束 |
| --- | --- |
| [系统边界与会话](ARCHITECTURE.md#系统边界)规定 Haskell2010 严格采样、Rust 重计算、即时 RPC 和不可变句柄。当前 v14 每帧最多 256 MiB，缓存默认 512 MiB。 | 首次上传只传使用的列。后续用句柄，不能按点 RPC。缓存、运算工作区、输出缓冲、进程峰值分别核算。 |
| [`build_instanced_mesh`](../crates/mathdraw-core/src/primitives/solids.rs) 展开几何。[`project_screen_marker`](../crates/mathdraw-core/src/primitives/markers.rs) 按锚点测试，遮挡时还把标记 alpha 乘以 0.45。[场景组装](../crates/mathdraw-core/src/scene/mod.rs) 随后查询画序和透射。 | 实体球继续使用实体几何。带面积的平面足迹复用放置和可见性运算，不能继承标注用的弱化效果。 |
| [投影面池](../crates/mathdraw-core/src/scene/face_pool.rs)、[画序与覆盖](../crates/mathdraw-core/src/scene/order.rs)、[局部切分](../crates/mathdraw-core/src/scene/face_partition.rs) 已有 BVH、仿射深度键、掩模和透明作用域。`Cover::at` 是点查询。`Cover::partition` 已处理贴面掩模及透明层。 | 从 `partition` 抽出独立于宿主 UV 的覆盖运算。不能对所有点循环调用一次 `Cover::at` 就宣称已处理面积，也不能建第二套遮挡器。 |
| [`Projection::assemble`](../crates/mathdraw-core/src/scene/paint.rs) 按绘制位置组装。`transformBox` 和各后端依赖来源与有序绘制项。 | 保持来源与批内索引，填充、裁剪和透明组边界不能跨过。复用 [MDVA 指令转换](../crates/mathdraw-export/src/display_list.rs)。 |
| [二维场与着色](ROADMAP.md#33-二维区域与渐变着色)中 `meshRegion` 只用边界三角化。`regionFromField` 提取子水平集。[三维场](../crates/mathdraw-core/src/primitives/field3.rs)已有网格等值面提取。 | 粒子派生图不使用 `assetPixels`。任意带孔区域内部的连续着色需要共形内部采样。三维先接现有提取器，避免复制等值面算法。 |
| [准备场景](ARCHITECTURE.md#准备场景与逐帧输出) 当前允许更新相机、网格刚体姿态和材质。[路线图 第 3.1 节](ROADMAP.md#31-准备场景与多帧导出)没有承诺任意几何替换或局部 BVH 复用。 | 静态批次先走普通不可变引用。动态列更新和跨帧索引复用需要独立审定，不能假设准备场景已经支持。 |

实施前按 [AGENTS.md](../AGENTS.md) 裁定三项范围。本轮只给方案，不改变冻结的 `MathDraw.Core`、协议、路线图或已有样例。

1. 是否允许引入**通用列式样本句柄**，把重复放置与折线连接接入现有二维节点和三维场景，支持范围可见性及来源选择。
2. 是否允许在同一数值场表示上增加**加权累积、分量运算和按误差生成矢量几何**，覆盖任意区域内部采样。保留既有位图素材导入边界，粒子链路零图像对象。
3. 是否允许后续按实测证据扩充**准备场景的数据绑定**与**有界的射线积分**。建议两项分别验收，先不扩充 MDVA 文件格式。

## 3. 开源实现和论文提供的依据

以下资料用于选择算法和设计反例。右列为 MathDraw 的建议，未假设其他系统的吞吐量可以直接复现。

| 资料 | 可借鉴的部分及适用边界 |
| --- | --- |
| [openPMD 数据组织](https://openpmd-api.readthedocs.io/en/latest/usage/concepts.html) · [REBOUND](https://github.com/hannorein/rebound) | 粒子属性可按独立的一维分量保存。按需绑定位置、质量、速度、时间或编号。N 体求解可在外部完成，绘图只需数值数据。 |
| [VTK 点密度](https://vtk.org/doc/nightly/html/classvtkPointDensityFilter.html) · [静态点定位](https://vtk.org/doc/nightly/html/classvtkStaticPointLocator.html) · [SPH 插值](https://vtk.org/doc/nightly/html/classvtkSPHInterpolator.html) | 邻域查询、计数、按体积归一和属性插值各有定义。用空间索引限制候选，明确边界截断和权重。测稀疏星系和致密核心，避免只测均匀分布。 |
| [VTK 点精灵](https://vtk.org/doc/nightly/html/classvtkPointGaussianMapper.html) · [GL2PS 导出](https://vtk.org/doc/nightly/html/classvtkGL2PSExporter.html) | 点可用小支撑域表达，无需为每点创建实体。着色器和 `Write3DPropsAsRasterImage` 的混合输出不能用于这里的出版链路。 |
| Greene 等的 [Hierarchical Z-Buffer Visibility](https://www.cs.cmu.edu/afs/cs/academic/class/15869-f11/www/readings/greene93_hierarchicalz.pdf) · [Hierarchical Polygon Tiling with Coverage Masks](https://doi.org/10.1145/237170.237207) | 借鉴分层拒绝和内外分类。把判据改成连续几何上的覆盖与深度界，不能用有限像素采样决定整块消失。 |
| [Matplotlib PDF](https://github.com/matplotlib/matplotlib/blob/main/lib/matplotlib/backends/backend_pdf.py) · [SVG](https://github.com/matplotlib/matplotlib/blob/main/lib/matplotlib/backends/backend_svg.py) · [SVG 2 实例语义](https://www.w3.org/TR/SVG2/struct.html#UseElement) | `draw_markers` 展示了复用形状资源的写法。引用仍有实例化和重放成本，第 1.3 节 的测量支持优先共享状态。 |
| [Datashader 计算流程](https://datashader.org/getting_started/Pipeline.html) · [OpenVDB 稀疏场](https://www.openvdb.org/documentation/doxygen/overview.html) | 把数据归约与颜色映射分离，按非空区访问。保留带坐标和单位的数值场，末端由矢量等值线或三角网输出。 |
| [VTK 稳态流线](https://vtk.org/doc/nightly/html/classvtkStreamTracer.html) · [非稳态粒子追踪](https://vtk.org/doc/nightly/html/classvtkParticleTracer.html) · Jobard 与 Lefer 的[等间距流线](https://web.cs.ucdavis.edu/~ma/SIGGRAPH02/course23/notes/papers/Jobard.pdf) | 弧长步进和物理时间积分要分清。二维稳态场可由上层依间距放种子。已有轨迹不做隐式抽样。 |
| [Packet-Oriented Streamline Tracing](https://doi.org/10.2312/pgv.20151154) · [VTK Flying Edges](https://vtk.org/doc/nightly/html/classvtkFlyingEdges3D.html) | 优先处理数据局部性、路径长短不齐和分配。先计数、前缀和、再并行写互不重叠的区间。只借鉴组织方法，不增加第二个等值面提取器。 |
| Borrow 与 Kelly 的 [Projecting SPH Particles in Adaptive Environments](https://arxiv.org/abs/2106.05281) · Zwicker 等的 [EWA Volume Splatting](https://doi.org/10.1109/VISUAL.2001.964490) | 小于格距的核会漏质量。验证核积分和各向异性投影。局部线性化有误差，椭圆投影不能直接等同于精确透视积分。 |
| Garland 与 Heckbert 的[高度场三角逼近](https://people.eecs.berkeley.edu/~jrs/meshpapers/GarlandHeckbert.pdf) · Shirley 与 Tuchman 的[投影四面体](https://cgl.ethz.ch/teaching/scivis_common/Literature/ShirleyTuchman90.pdf) | 按误差增加三角形。直接把每个体元变成透明多边形会把深度复杂度带给阅读器，先测射线积分后重建矢量面的代价。 |
| Max 的 [Optical Models for Direct Volume Rendering](https://doi.org/10.1109/2945.468400) · [VTK 体属性](https://vtk.org/doc/nightly/html/classvtkVolumeProperty.html) · [W3C 合成公式](https://www.w3.org/TR/compositing-1/#simplealphacompositing) | 从单位长度的消光和发射计算段贡献。透射随路径长度变化。物理积分与 PDF、SVG 的图层合成分别验证。 |

## 4. 数据和运算如何拆开

### 4.1 让同一份数据能有多种用途

下表是语义草案，名字只用于讨论。每行具有独立输入和输出，可被其他绘图任务单独使用。**不增加一个包含发射器、力、寿命、外观和导出选项的大型配置记录。**

| 原语职责 | 输入 → 输出 | 由上层提供 |
| --- | --- | --- |
| 批量登记 `registerSamples` | 二维或三维位置列及所需属性列 → 不可变 `Samples d` | 数据来源、坐标系、稳定 ID、数值列及单位 |
| 重复放置 `placeAt` | `Samples d`、行范围、一个 `Region2` 局部形状、变换与填充的常量或列绑定 → 现有场景中的批量几何节点 | 放哪些点、用什么轮廓、尺寸、颜色与 alpha |
| 连接 `connect` | 同一载体、分段偏移、行索引、画笔与可选逐顶点色 → 折线批 | 哪些点相连、正反向、时间窗、断点、色标、隐藏笔 |
| 加权累积 `accumulate` | 位置、有限支撑核、域、权重和数值列 → 带坐标的数值场 | 统计域、核参数、计数或物理权重、边界条件 |
| 数值场上的通用运算 | 标量分量、有效域及阈值或显式误差要求 → 已有区域、网格或投影几何 | 归一化、传递函数、等值级别、切面以及要展示的量 |

空间索引、遮挡判定和输出分组属于实现细节。批量投影使用现有相机约定。先不把 BVH、瓦片、GPU、文件压缩级别暴露给调用方。邻域查询先服务于累积。若上层需要，批量返回偏移、命中行号及距离，不暴露索引类型。场的逐点映射先用已有的[数值表达式编译与求值代码](../crates/mathdraw-core/src/primitives/expr.rs)评估。它目前服务于隐式场，通用列映射仍待裁定。避免引入跨进程闭包或任意程序解释器。

**一个组合例子。** 同一星团快照登记一次。左图把投影位置按质量累积，按上层给的色标生成等值区。右图用位置列放置小圆盘，另把历史样本按星体 ID 和时间分段连线。想突出一颗星，可在构造时选它的 ID 并给它不同的笔。内核无需知道“星体”“高亮”或“左图”的含义。Lab 的 [`dot2d`](../lab/src/MathDraw/Lab/Internal/PictureCanvas2D.hs) 仍可画一个点，大批数据从上层直接生成列，避免先展开为上万个单点绘图动作。若要统计被实体挡住以后可见的质量，必须另行定义点质量还是分布质量及遮挡域，不能把可见几何片数当成质量。

### 4.2 一次输入与多次使用

- `d` 在 Haskell2010 中可用二维、三维的类型标记约束。二维点在局部平面，进入 `OverlayNode`，服从已有逻辑坐标和图层画序。三维点在世界空间，进入 `Scene3D`。初版放置的是**平行于成像面的实心足迹**，大小由上层指定，按 pt 定义，深度为锚点视深，整个足迹有面积。真实立体、深度随表面变化的对象仍用网格。输入不支持的几何要明确拒绝。
- 位置按分量连续存储，小端 f64。固定颜色、半径、材料不逐行重复。可变列显式标明类型、长度和用途，保留项目颜色精度。偏移首项为 0，单调且末项等于索引数，索引须在界内。无外部 ID 时以批内原始行号定位。有外部 ID 时，快照内唯一，轨迹内允许不同时刻重复，不能用坐标相同推断身份相同。
- 上层可直接传紧凑二进制列，常用生成器用严格分块构造，避免先造 `[Marker3D]`、每点 4 × 4 矩阵或嵌套 MessagePack 数值树。协议用带布局声明的二进制块。检查计数乘法、偏移、总长、有限值和枚举。长度上限涵盖协议头。分块只改变运输，不能改变遮挡、颜色或排序。
- 大批次按作用域预留、写列块、校验后一次发布。块缺失、重叠、越界、超额或断连时撤销临时占用。缓存键包含数据、布局和坐标约定。派生结果再计入相机、列绑定、裁剪域和运算参数。几何、属性与索引按共享分配去重。批次上游释放后，仍被面板引用的数据保持有效。
- **先区分首次输入和复用。** 新的外部三维数据即使最后全部被挡，首次仍需提供坐标，除非已在内核生成。仅 XYZ 时 10 万点净载荷为 2,400,000 字节，显式 u64 ID 另加 800,000 字节。100 万点分别为 24 MB 和 8 MB。少传的依据是去掉重复记录。相机、色标或输出格式变化时，位置列重传应为 0 字节。
- 数值运算直接接收和返回句柄。投影位置可直接作为二维累积的输入，计算沿用同一相机约定。三维场直接交给等值面提取，避免把大数组传回 Haskell 再传入。用户函数仍由 Haskell 严格采样。不得对每个采样点回调客户端。

### 4.3 保持一个绘制结果

```text
上层选数据、连通关系、权重、笔和色标
   ↓
Samples d ── 放置、连接 ──────────────────┐
   └──────── 加权累积 → 数值场 → 区域或网格 ─┤
                                          ↓
             现有二维图层 / 三维场景 → 共享裁剪、消隐与画序
                                          ↓
                        PanelLayer / Paint → Box2D
                                          ↓
                  transformBox（可选）→ PDF / SVG / MDVA
```

1. 批次在组装前持有一份原型、紧凑位置和属性索引，一段连续可见记录共用一份状态。内部表示可扩展 `Ink`，避免逐点创建 `Vec<Vec<_>>`、为 `Source.child` 单独分配内存或新建一个 `Paint`。已有标记与放置使用同一套原型变换和输出遍历。标注的锚点约定与面积几何的覆盖约定分别由输入语义决定。`measureScene` 与 `Plain.fitView` 应使用同一组位置范围、锚点和纸面边距，空批次不改变取景。
2. [来源选择](ARCHITECTURE.md#微核扩展原语的设计决策overlay2dlayertransformboxglyphrunfield3d)在消隐前固定节点序号和原始行号。排序和切分不重编号。选择器对批内范围求交，仅在实际改写时拆出受影响的记录。`transformBox` 不重新计算被删除的遮挡面之后有什么。要换可见集合就改变输入并重新投影。输出合批发生在来源选择之后，不能提前覆盖掉源行和改写边界。密度和等值面的来源是归约结果，不能假称还能精确选择其中某颗粒子。
3. PDF 和 SVG 共用可见记录的迭代顺序，后端只处理各自格式。同一状态连续时，共用 PDF 的图形状态及坐标网格，保留逐次填充。SVG 只提升可继承且等值的属性，不能把各子项的不透明度变成组 `opacity`。裁剪、透明作用域、颜色、变换、填充规则、混合语义或来源改写如有冲突就结束当前段。静态导出不自行改变精度、色阶或点数。
4. MDVA 先用现有路径、折线、着色和组指令。核对 [写入器](../crates/mathdraw-export/src/mdva/writer.rs)、读取器和 [HTML 播放器](../crates/mathdraw-export/src/html_anim/player.js) 的能力与分配。缺失的操作显式报错。只有实测表明重复指令仍是主要成本时，才单独提请增加批指令，读写端、能力位、CRC、随机访问和预算一起验收。GLB 仍按三维网格契约处理，不能静默忽略不支持的屏幕图元。

## 5. 先判可见，再生成路径

### 5.1 只有能证明覆盖时才整批丢弃

设 `P` 为一个标记经变换、视口和祖先裁剪后的填充区域，保留孔洞。深度键 `k` 沿用[现有约定](ARCHITECTURE.md#曲线可见性与局部画序)，正交为 `−z`，透视为 `1/z`，越大越近。二维的“前方”由同一合成作用域内的书写顺序确定。三维使用实际深度，严格共面时保持输入顺序。源行号在分块、排序前确定。

令 `O` 为在各自交叠部分严格位于 `P` 前方、且在当前作用域完全不透明的区域之并，则可见支撑域为 `P可见 = P ∖ O`。能证明没有面积贡献时可以省掉该填充，有描边时还要独立检查描边支撑域。工程隐藏笔、上置标注和其他有意保留的墨迹不能随填充一起删。

| 能证明的事实 | 需要的工作 |
| --- | --- |
| 支撑域在视口或有效裁剪域外 | 整块跳过。中心在外而边缘可能在内时继续。 |
| 保守外包络被严格在前的不透明实心区域完整覆盖 | 在实例展开前剔除整个节点，不生成路径、资源、引用或空组。覆盖可来自一块面、多个相邻面或前方粒子。 |
| 全域没有遮挡且所在透明层不变 | 只记录原型、位置、样式和所在画序。 |
| 只挡一部分，存在孔洞、交叉、深度换序或无法证明 | 下钻到实际相交的叶节点，在交叠域求局部可见片。无法证明整块隐藏时不能按中心、四角或覆盖率猜测。 |
| 前方存在半透明物体 | 按透明作用域安排在正确位置。只有被真正不透明区域挡住的部分才可删除。 |

**整块判断的充分条件。** 对投影包围域 `B` 计算所有待测足迹深度键的可靠上界 `k_max`。对每个不透明候选，只取其实际覆盖且能证明 `k > k_max + ε` 的区域。`ε` 是既有深度容差和数值误差的保守上界。若这些区域的并覆盖 `B`，则每个足迹都在其后。可先做单个凸区域的包含判断，再用已有差集运算逐步扣除未覆盖域，剩余为空立即停止。边界容差采用 [tolerance.rs](../crates/mathdraw-core/src/geometry/tolerance.rs) 的物理单位，误差向保守方向取界。接近深度平局、精度不足或穿过近平面时继续细分或走同一运算的叶级判断。**不能用遮挡物包围盒的并代替实体覆盖。** 四角都被挡仍可能在中央有小孔。

### 5.2 把成本集中在真正的交叠处

1. 在输入空间为样本块保存位置范围，按当前放置参数另求最大足迹半径。投影时包围域向外扩到包含完整足迹，透视下须考虑近远面。空间索引只加速候选查找，分块和遍历顺序不改变最终画序。二维不能只因投影重叠就重排画笔。
2. 复用 `BvhIndex`、`Workspace`、深度键和掩模。给现有覆盖查询增加范围和批量入口。面池中的不透明面与粒子足迹都能提供保守覆盖。粒子按近到远检查，位于同一场景的不同批次也必须互相可见。查询排除自身。前景覆盖立即供后方使用，每次只收集命中当前包围域的候选。一个遮挡物已能证明全覆盖时立即停止，避免预先构造粒子两两关系表。全屏墙应能终止整棵子树的遍历。
3. 只在需要局部判定时展开原型。平行成像面的足迹为常深，投影三角形深度键为仿射函数。对交叠域按深度差的零线切分，在每片上复用已有区域布尔和前后层次。透明片按实际覆盖插入，网格、粒子和轨迹混排时共享同一组遮挡事件。不能把全部粒子固定放在场景开头或末尾。
4. 纯透明交叠仍要保留每次透射。按组透明的对象遵守已有组隔离规则，组外不能把内部实心子项当作全不透明遮挡物。禁止用透射连乘下溢到 0 或经验阈值剔除。两层 alpha 为 0.5 的同色点在透明底上的合成 alpha 应为 0.75，改成整组一次 0.5 会错。
5. 区分**可见性判定与边缘着色**。完全不可见的记录在编码前消失。局部相交时保留有效可见片及已有连续不透明底色所需的重叠，不能把相邻面各自抗锯齿切开后留下白缝。共边统一分段和取整。透明层不重复铺底。继续运行 [Type 4 验证](PDF_TYPE4.md) 和 [SVG 验证](SVG.md)。
6. 近到远仅用于排除无贡献项，输出仍按已有从后到前的合成顺序。轨迹跨过遮挡物时，先求穿透事件、裁剪和颜色参数，再按已有笔链生成片段。粒子作为遮挡物时也参与这一查询。若某种跨组关系还未能精确表达，明确返回不支持，禁止靠调低 alpha、缩小半径或覆盖一层轮廓掩饰。

这是同一覆盖算法在不同包围范围上的计算。上层不需要指定“快速消隐”或“精确消隐”。验收使用小规模穷举几何作为测试真值，不部署第二套渲染内核。

### 5.3 能省多少，不能省什么

记 `N` 为输入数，`V` 为有贡献的实例数，`C` 为实际访问的候选数，`F` 为切分结果的顶点数，`S` 为轨迹段数，`K` 为核支撑与数值单元的相交次数。

- 首次解码和校验至少要读 `N` 行。空间树构建以 `O(N log N)` 为设计参照。重用同一批次时按实际访问的节点和候选付费。已有完整遮挡证明时，分配的可见实例数应为零。
- 固定复杂度原型的独立放置，下游工作量目标随 `V + F` 增长。排序另计，一般可按 `O(V log V)` 规划。局部裁剪成本取决于轮廓复杂度和交点数，不能承诺只用 `O(C)`。聚集点与多层半透明最坏仍可能产生二次量级的交叠。
- 轨迹至少读取 `S` 段，保留跨域断点。累计场按 `K` 和活跃单元计费。每个点影响全域时，稀疏结构不能凭空消除卷积开销。任意位置且全部可见的独立矢量点，不能同时承诺逐点可恢复和与点数无关的文件大小。
- 资源不足要报告运算、已用与申请字节、预算、输入量、候选量及输出量。先做 `checked_add`、`checked_mul` 和容量检查，再用 `try_reserve` 或已有可失败工作区。计入排序、空间索引、布尔临时域、并行分片与合并峰值，不能每线程各领一份全局预算。第三方库无法纳入的分配需单独测峰值并明确边界。

## 6. 轨迹、密度和体积的数值约定

### 6.1 连接已知轨迹与求轨迹分开

- 给定轨迹直接按偏移和时间连线，死亡、重生、时间缺口、离开域和重入用显式断点。时间窗截在段内时插值出端点。不能把两个相同 ID 的不连续区间连接起来。
- 稳态场的流线可以按弧长解 `dx/ds = v(x)/‖v(x)‖`，到停滞点停止。实际示踪路径解 `dx/dt = v(x,t)`。磁力线沿场方向，带电粒子的运动还需要速度状态以及给定的电磁力模型。星体引力、SPH 求解、碰撞、噪声和采样分布由上层或外部求解器负责。
- 复用 [Lab 的二维向量场](../lab/src/MathDraw/Lab/VectorFields.hs) 和 [Halvorsen 样例](../examples/plain/stress/HalvorsenAttractorDemo.hs) 验收。先接数值轨迹。确有积分成本证据时再评估批量场求值，闭包不越过 RPC。上层明确步长、容差、终止原因和单位。长时间混沌轨迹不以逐点重合验收，先测短时收敛和已知不变量。
- 首版保留渐变段。[逐段着色](../crates/mathdraw-export/src/colored.rs) 的变色、虚线相位、端帽和透明交叠都要保留。希望降低线密度时，上层可调整种子间距、展示时间窗、给定色带或明确调用 `transformBox`。消隐断点、颜色突变和真实交点须锁定。

### 6.2 数值场必须说明累积了什么

对权重 `wᵢ`、属性 `aᵢ` 和单元分配系数 `bᵢⱼ`，复用同一次邻域遍历计算以下量。每个输出分量由调用方显式要求，未使用的列不分配。

| 量 | 定义 | 验证 |
| --- | --- | --- |
| 单元总量 | `Mⱼ = Σᵢ wᵢ bᵢⱼ` | 完整域内每个输入满足 `Σⱼ bᵢⱼ = 1`，输出总量与输入总权重相符 |
| 面密度或体密度 | `Mⱼ / Aⱼ` 或 `Mⱼ / Vⱼ` | 自适应单元面积或体积变化时总积分守恒 |
| 加权属性 | `Qⱼ = Σᵢ wᵢ aᵢ bᵢⱼ`，上层指定需要 `Qⱼ / Mⱼ` | 常量属性应重建为常量。分母为零显式标为空，不能编造零速度 |
| 概率密度 | 由上层选取非负权重、归一化域和测度 | 总概率、区间概率与解析分布对照。空间概率密度与径向概率密度分开 |

先支持明确的线性分配，例如二维四邻点、三维八邻点。节点值换算密度时要用相应对偶单元的测度。边界外的贡献按上层给定的域约定处理，截断时报告域外总量，不能一律重归一。精确投影一套给定 SPH 核时应积分其投影支撑，不能拿线性分配冒充原核。无穷支撑的高斯需要显式截断范围和尾部误差许可。若上层按局部核值做插值，分母和量纲按该模型定义。

**先确定域，再减少维度。** 只看页面上的点数分布时直接投影后二维累积，不建三维立方阵列。求正交柱密度时沿视线积分体密度，核归一和世界面积要一致。透视下每平方 pt 的点数不能当作每平方世界单位的物质量。需要物理柱密度时在世界空间按射线路程积分，或显式给出从世界测度到投影测度的变换。需要截面或等值壳时才建立三维场。

- 先按支撑范围分块，按活跃块、邻域和数值列估算内存。相邻块共享边界样本，每个贡献仅计一次。固定归约树和分块顺序，验证线程数和上传分块变化不造成颜色跳变。每帧使用同一上层给定的色标范围。
- `256³` 个 f64 标量就占 128 MiB，`512³` 是 1 GiB，尚无索引与网格。现有 `Field3Spec` 上限为 16,777,216 个样本和 4,000,000 个输出三角形。首期明确校验。要扩大规模时让[同一个提取器](../crates/mathdraw-core/src/primitives/field3.rs)按块取值、共享全局边键和边界所有权，预算约束实际工作集。内部块边界不能封盖或逐块独立着色。
- 纯矢量输出优先复用 `regionFromField` 的子水平集、`meshFromField3D` 的等值面和顶点着色。高于阈值的闭合壳要核对内外符号。任意区域用共享边的受约束三角化，孔洞不填。颜色、几何误差和拓扑分别检查，禁止为每个数值格点机械输出一块色砖。

### 6.3 烟雾与体积的可行边界

等值壳展示某个水平集，柱密度展示积分总量，吸收和发射决定沿视线可见的颜色。三者的观测量不同。上层选定物理模型、背景、单位长度和传递函数。体积任务可以从数值场直接开始，和离散粒子的存储解耦。

**建议先验收固定视角、已知不透明背景、独立视口中的发射与吸收。** 将通用的射线区间查询、数值积分和二维场三角化组合使用。禁止把体积的后墙与前景预先混入一张图片。

1. 以世界长度为单位，按从近到远的区间积分。可参考 [Amanatides 与 Woo 的网格穿越](https://www.eecs.yorku.ca/~amana/research/grid.pdf)。跳过能证明发射和消光均为零的区间，不能只看单元中心。非单调传递函数需检查整个标量范围。
2. 对常系数段长 `ℓ`、非负消光 `σ` 和每单位长度发射 `j`，段透射 `t = exp(−σℓ)`，不透明度 `α = −expm1(−σℓ)`。段辐射贡献 `E = j α / σ`，`σ = 0` 的极限为 `j ℓ`。初值 `C = 0, T = 1`，先做 `C ← C + T E`，再做 `T ← T t`。最后加 `T C背景`。只有余项上界满足显式误差许可时才可提前终止。切分同一均匀段不应改变结果。
3. 在连续纸面坐标上按场支撑的投影、边界和误差选取采样点。先投影非空域，再细分共享边，避免只看三角形三个角而错过内部细丝。每次细分同时控制积分误差、几何插值、颜色映射和编码量化。要区分实测误差与能证明的上界，缺少上界时不能宣称全域有保证。
4. 在线性光中积分，明确转换到目标颜色空间。PDF 用现有不额外打光的 RGB Type 4 表达，SVG 逐源面均色，分别验证最终颜色误差。顶点 RGB 不能代替连续变化的 alpha。初版不承诺可任意换底、与实体任意穿插或物理多重散射。
5. 有前后实体时，需要现有深度事件把视线拆成区间，不透明物体截断远侧贡献，半透明事件穿插合成。必须先解决跨区域深度不连续、背景与透明表达，再审定这类混排。条件不满足时明确拒绝。**透明筒中的离散点与轨迹**使用第 5 节即可，不依赖体积光学。

## 7. 十三类图怎样组合

验收项目沿用原文字编号，配图按图意对应。原图 4、5、3 分别对应等离子体、星团 N 体和三维 Lorenz 流。配图取自最初讨论中的 13 张参考图，点击可查看原始尺寸。这些配图用于对照预期效果。验收示例需注明可复现的数据来源或固定种子，并在图注区分示意场与真实模拟。

| 编号与验收图 | 参考图 | 上层的绘制意图 | Core 需要提供的运算与检查 |
| --- | --- | --- | --- |
| 1 高程地形 | <a href="assets/particle-references/01-terrain-height.webp"><img src="assets/particle-references/01-terrain-height.webp" width="200" alt="按高程着色的地形"></a><br>原图 1 · 按高程着色的地形 | 高程映射到色标，保留山脊和海岸 | 已有高度网格、顶点色与等值线。规则场直接输入，免造粒子 |
| 2 概率云与剖切壳 | <a href="assets/particle-references/02-probability-cloud-and-shells.webp"><img src="assets/particle-references/02-probability-cloud-and-shells.webp" width="200" alt="概率点云、剖切等值壳与径向概率曲线"></a><br>原图 2 · 概率点云、剖切等值壳与径向概率曲线 | 同一分布的随机点、阈值壳和径向曲线并列 | 批量放置、等值面、切分与折线。核对归一、节点与壳的孔 |
| 3 等离子体 | <a href="assets/particle-references/03-plasma-field-and-tracks.webp"><img src="assets/particle-references/03-plasma-field-and-tracks.webp" width="200" alt="月面上方的电场、磁力线与测试粒子轨迹"></a><br>原图 4 · 月面上方的电场、磁力线与测试粒子轨迹 | 带电粒子按时间连线，磁场线按弧长描画 | 同一连接运算接两组样本，核对积分参数与速度色标 |
| 4 星团 N 体 | <a href="assets/particle-references/04-star-cluster-tracks.webp"><img src="assets/particle-references/04-star-cluster-tracks.webp" width="200" alt="星团的密集点分布与轨道"></a><br>原图 5 · 星团的密集点分布与轨道 | 同一快照左侧质量密度，右侧选星体和历史轨迹 | 同一位置列复用。质量不因重叠丢失，轨迹不串 ID |
| 5 三维 Lorenz 流 | <a href="assets/particle-references/05-lorenz-flow.webp"><img src="assets/particle-references/05-lorenz-flow.webp" width="200" alt="沿轨迹着色的 Lorenz 吸引子"></a><br>原图 3 · 沿轨迹着色的 Lorenz 吸引子 | 多条初值轨迹按时间或速度着色 | 分段索引、颜色与透明交叠。测长轨迹段数和重绘 |
| 6 暗物质丝状点云 | <a href="assets/particle-references/06-dark-matter-filaments.webp"><img src="assets/particle-references/06-dark-matter-filaments.webp" width="200" alt="立方体内的丝状密度分布"></a><br>原图 6 · 立方体内的丝状密度分布 | 立方体剖窗中看点云，另画柱密度 | 稀疏范围查询、直接二维累积。测高密核心与孤立薄丝 |
| 7 SPH 绕柱 | <a href="assets/particle-references/07-sph-cylinder-flow.webp"><img src="assets/particle-references/07-sph-cylinder-flow.webp" width="200" alt="绕过柱体的彩色流线"></a><br>原图 7 · 绕过柱体的彩色流线 | 由给定核重建速度，选种子绘流线 | 支撑邻域、加权分量、连接和障碍物消隐。检查边界和零分母 |
| 8 螺旋混合器 | <a href="assets/particle-references/08-helical-mixer-tracers.webp"><img src="assets/particle-references/08-helical-mixer-tracers.webp" width="200" alt="螺旋混合器管道内的示踪点与尾迹"></a><br>原图 8 · 螺旋混合器管道内的示踪点与尾迹 | 叶片、筒壁、示踪点和有限尾迹 | 复用网格遮挡。完全藏在叶片后的点为零输出，露出的一角保留 |
| 9 半透明圆柱 | <a href="assets/particle-references/09-transparent-cylinder-paths.webp"><img src="assets/particle-references/09-transparent-cylinder-paths.webp" width="200" alt="半透明圆柱内的彩色轨迹"></a><br>原图 9 · 半透明圆柱内的彩色轨迹 | 显示内外不同深度的轨迹 | 复用透明作用域。核对前壁、后壁、圆柱外和穿壁事件 |
| 10 烟雾与云雾 | <a href="assets/particle-references/10-smoke-and-clouds.webp"><img src="assets/particle-references/10-smoke-and-clouds.webp" width="200" alt="发亮的烟雾细丝与云团"></a><br>原图 10 · 发亮的烟雾细丝与云团 | 先验收柱密度，再验收独立视口的发射吸收 | 稀疏累积、区间积分、自适应三角网。均匀体、细丝和空域分测 |
| 11 二维涡旋 | <a href="assets/particle-references/11-vortices-and-flow.webp"><img src="assets/particle-references/11-vortices-and-flow.webp" width="200" alt="带方向箭头的二维涡旋与流线"></a><br>原图 11 · 带方向箭头的二维涡旋与流线 | 按间距布流线，叠加方向箭头 | 二维路径、模板放置和局部裁剪。检查停滞点及环绕方向 |
| 12 星系 | <a href="assets/particle-references/12-spiral-galaxy.webp"><img src="assets/particle-references/12-spiral-galaxy.webp" width="200" alt="星系的明亮核心和螺旋臂"></a><br>原图 12 · 星系的明亮核心和螺旋臂 | 旋臂统计场与上层选定的明亮恒星叠放 | 复用同一批的权重和选集。明确亮星是否从统计场扣除，避免重复计光 |
| 13 混沌与动力系统 | <a href="assets/particle-references/13-chaotic-trajectories.webp"><img src="assets/particle-references/13-chaotic-trajectories.webp" width="200" alt="混沌轨迹及叠加的采样点"></a><br>原图 13 · 混沌轨迹及叠加的采样点 | 同一轨迹上叠加当前点、历史尾迹和截面点 | 时间窗、行索引和断点。检查跨帧身份及相机运动时的闪烁 |

## 8. 实施顺序和验收

### 8.1 先验证有贡献的几何数量

下列是建议的验收任务。新接口尚未实现，表中“目标”与第 1 节实测分开。先锁定当前行为、参考几何和失效断言，再动生产内核。已有正确行为作为保真对照，不能把本来就通过的检查写成修复证据。

| 顺序 | 交付内容 | 进入下一项前必须观察到的结果 |
| --- | --- | --- |
| 0　复现与计量 | 固化第 1 节对照。增加最小边界、孔洞、透明、互遮挡和预算样本。 | 能重现中心误判、后排冗余和重复绘图状态。全墙输出不变和透射保留作为正向对照。 |
| 1　批量登记与放置 | 在 [Core 类型与编码](../haskell/src/MathDraw/Core)、[协议](../crates/mathdraw-daemon/src/protocol.rs)、[缓存](../crates/mathdraw-daemon/src/cache.rs)、几何与场景中接入共享列。二维、三维同一批绘制记录。 | 位置只传一次。换视图、换填充、分块数量改变时数据身份稳定。越界和断连不留下半成品。 |
| 2　范围可见性和写出 | 扩展现有覆盖、画序、来源与导出。一起验证 PDF、SVG、MDVA。 | 通过下面全部遮挡断言和纯矢量审计。先交 2、8、9、11 的最小面板供审阅。**建议首次正式验收到此为止。** |
| 3　轨迹与帧 | 接入按索引连接、时间窗、现有笔链和帧作用域。上层复用已知场与外部数据。 | 3、5、7、8、9、11、13 的轨迹不会串接。静帧与对应动画帧画序一致，乱序提交可重复。 |
| 4　统计场及等值几何 | 位置列直接归约，支持数值场复用、守恒和有效域。 | 1、2、4、6、7、12 与 10 的柱密度通过数值验收。对照直接二维累积与建立三维场的内存差距。 |
| 5　体积积分可行性 | 对已知背景的独立视口试验第 6.3 节。 | 10 的解析误差、纯矢量、文件大小和重绘同时通过后再裁定跨物体混排。若只能用图像或无界细分达标，保留实验结论，不发布该能力。 |

**遮挡断言。**

- 同一面板只放墙、墙后 1 万、10 万、100 万点。要求可见记录、展开的粒子路径、额外资源与绘制操作均为 0。输出与空墙对照按内容比对。场景已经登记后，完整覆盖的块不能再生成逐点轮廓。半墙和小孔场景要对比支撑域和深度，防止把所有粒子一律跳过。
- 100 个前景大菱形完整罩住 9,900 个后景小菱形，要求只剩 100 个可见实例，颠倒上传块序并保持源序号后仍成立。移开一个前景点，原本藏在它后面的最前层必须重新出现。等坐标、不同颜色和不同深度均需验证。
- 4 pt 菱形的两个中心离边 ±0.25 pt，露出面积应分别为 3.0625 和 4.9375 pt²，两者之和为完整菱形的 8 pt²。用矢量面积验收，另测视口外中心、环孔、网格对角缝、深度交叉、近裁面和镜像。把相关颜色换为高反差色检查窄缝。
- 半透明墙、两层半透明点、透明组、组外不透明面、点挡线、线穿面和点线穿筒分别对照。检查实际颜色和 alpha，不仅检查数量。上层隐藏笔的 `InScene`、`AboveFills` 不受粒子剔除错误影响。

### 8.2 性能目标与停止条件

以下数字用于排实验优先级，**均非本轮已实现的性能，也不写入内核作为硬上限**。在同机相同负载下交错跑基线与新实现。先保证同一绘制意图、画面和精度，再比较成本。

| 工作负载 | 建议验收目标 |
| --- | --- |
| 10 万个 XYZ，统一样式，无显式 ID | 坐标净载荷 2.4 MB，整次请求体合计不超过 2.6 MB。后续 10 个相机只传视图和引用。冷启动和复用分列。 |
| 10 万点全遮挡 | 首次双导出耗时争取低于现有标记的 1/3。热视图逐点展开数为 0。另报可整批排除的节点比例。 |
| 10 万个全部可见的同色菱形 | 双导出中位耗时争取减半。PDF 体积不超本次 2.19 MB，MuPDF 建表争取低于 175 ms。SVG 争取低于 4.6 MB。两端 2048 宽重绘中位数不应明显回退，同轮超过基线 10% 就复查。 |
| 1 万个点只露出 100 个 | 内容流和标记数对照只画 100 个点的文件。新增文件开销不能与被遮挡点数线性增长。检查高密度聚堆时的候选数和临时内存。 |
| 100 万点做统计图 | 以现有 65 × 49 数值对照核对累计量。扩大输入但固定数值误差时，记录活跃单元和最终矢量片数。增加薄丝、双峰和孤立异常点，防止近均匀样本掩盖误差。 |
| 128 条 × 128 段与 100 万段 | 比较单色、连续变色、强制断点及透明穿插，记录实际笔链、色段、候选和导出操作数。同一连续可见的单色笔链不能退化成每段单独设置画笔。 |
| 大场景与动画 | 默认缓存 512 MiB、默认可见性工作区 512 MiB 分别计量。64 KiB 故障注入须使已知超额样本明确失败，既有文件、根作用域和下次请求正常。连续释放帧后驻留量收敛。 |

每次记录输入点、有效点、整块剔除数、逐点剔除数、局部切分数、可见源数、输出片数、绘制次数、压缩前后字节。点数按源行去重，不能拿片数充当可见点数。缓存命中、临时峰值、客户端及 daemon 峰值各列一栏。分开记录造数与编码、解码、建索引、候选、精裁、组装、写出、建表或解析、首绘和重绘。冷启动与复用各自报告。日常五次取中位数，比较尾延迟时至少 20 次并附原始样本。

### 8.3 工程验收

- **测试先行。** 小型参考几何验证透视与正交的面积、排序和拓扑。守恒用解析总量、裁剪域外量、常量属性及极小核。体积用空域、均匀平板、两种颜色层交换、步长减半和不透明截断。自动化数值测试之外保留阅读器画面供审阅。
- **格式审计。** 纯粒子样本递归检查 PDF 页面、Form、图案和蒙版，图像 XObject 与内联图像均为 0。SVG 无 `image`、`foreignObject`、栅格滤镜及外链资源，验证引用闭合。MDVA 解码后只有允许的矢量指令。不能用逐像素路径蒙混过关。至少测 MuPDF、另一种 PDF 阅读器、librsvg 和浏览器的小比例及放大图。
- **预算和并发。** 动画按字节限制在途帧和乱序缓存，预留下一必需帧的空间，避免乱序队列占满后死锁。超限返回可诊断的错误。固定输入下改变线程数、作用域、块大小和帧顺序，核对可见 ID、颜色、文件引用以及随机访问。测试逻辑与诊断留在现有审计入口。
- **全仓约定。** 审批后再变更 Core。协议升级同批覆盖 daemon、CLI、Haskell、发布清单、契约与审计脚本，验证新握手及旧版拒绝。更新 [原语参考](PRIMITIVES.md)、[中文参考](PRIMITIVES.zh-CN.md)、[符号索引](SYMBOLS.md)、架构、路线图及涉及的上层接口。正式错误修复附能在修复前失败的测试及[回归记录](ARCHITECTURE.md#回归与性能记录)。按 [项目验证入口](../AGENTS.md) 跑 Rust、Haskell、规范、示例和发行检查。
- **复核既有图。** 取 Halvorsen、CylinderGeodesics、Chmutov、球面外翻、透明筒、Type4ClipStress 和 `09-gouraud-800-2048`。报告现有压力集与同目录合订本的文件大小、建表和重绘。新增样例另列，不能靠换目录得到更好数字。审阅件建议放在 `review/particles/`。

## 附录 复测方法

本机为 Intel Core i3-10110U、约 7.5 GiB 内存、Linux x86-64，GHC 9.6.7、Rust 1.101.0、MuPDF 1.28.7、librsvg 2.63.5。实际页面含边距为 540 × 412 pt。表中阅读器宽度以像素计。[MuPDF 脚本](../scripts/audits/benchmark_pdf.c)先建显示列表，再按 1024、2048 宽重绘。[SVG 脚本](../scripts/audits/benchmark_svg.py)由同一文档对象按相同宽度绘制。两种阅读器的时间仅在各自内部比较。

共 25 组，每组五次导出和五次读取。所有样本通过 `qpdf --check`、`pdfimages -list` 和 SVG 结构检查。10 万可见标记双导出的五次耗时为 4.590、4.528、7.105、4.753、10.172 秒。全遮挡组为 0.886、0.925、1.058、1.169、1.606 秒。机器并未隔离后台负载，绝对时间有波动。分项中位数不能直接相加。五次结果只用于判断成本量级，不能估计稳定的 p95。

<details>
<summary>复现第 1.1 和 1.2 节的输入、导出与阅读器计时</summary>

从仓库根目录运行。附录中的程序已提取编译并另跑一遍 25 组，生成的 50 个 PDF 和 SVG 文件与主实验分别逐字节相同。需要 Linux、Cabal、Rust 工具链、MuPDF 开发库、GNU time、qpdf、Poppler、Python 的 PyGObject 和 Cairo，以及本机 Unix 套接字权限。下列代码只调用 `817aff1` 已有接口。首次可将最后一行的 `5` 换成 `1 wall:0 wall:10000 inner:100 inner:10000 rim:2`。每行 JSON 对应一次观测，按 `case` 和字段分别取中位数。

```sh
set -eu
d=target/particle-replay
mkdir -p "$d"
doc=docs/mathdraw-particle-system-plan.md
awk '/^```haskell$/{p=1;next} /^```$/{p=0} p' "$doc" > "$d/Probe.hs"
awk '/^```python$/{p=1;next} /^```$/{p=0} p' "$doc" > "$d/measure.py"
cargo build --release --locked -p mathdraw-daemon
cabal build lib:mathdraw
cabal exec -- ghc -O2 -package mathdraw -package array -outputdir "$d" -o "$d/probe" "$d/Probe.hs"
cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o "$d/benchmark_pdf"
python3 -B "$d/measure.py" 5 > "$d/results.ndjson"
```

```haskell
module Main where
import MathDraw.Core
import Control.Monad (void)
import Data.Array.Unboxed (UArray,accumArray,elems)
import System.Environment (getArgs,getEnv)

vp = Viewport 512 384
view = ViewSpec (CameraSpec (0,-800,0) (0,0,0) 35 (Just 192) (Just 1) (Just 1600))
       (LightingSpec (0,-1,0) 1 0) (RenderSpec HiddenLine OpaqueOnly Nothing Nothing) Nothing
ink = Color 0.1 0.4 0.75 1
mat (x,y,z) = [1,0,0,0,0,1,0,0,0,0,1,0,x,y,z,1]
point :: Int -> Int -> Pt3
point n i = let w = ceiling (sqrt (fromIntegral n*4/3 :: Double))
                h = (n+w-1) `div` w
                jitter k = 0.4 + 0.2*fromIntegral ((i*k) `mod` 997)/997
            in (512*(fromIntegral (i `mod` w)+jitter 673)/fromIntegral w-256,
                fromIntegral (i*439 `mod` 997)/5-100,
                384*(fromIntegral (i `div` w)+jitter 419)/fromIntegral h-192)
diamond (x,y) = [MoveTo(x+0.5,y),LineTo(x,y+0.5),LineTo(x-0.5,y),LineTo(x,y-0.5),ClosePath]
item cs = Path2DItem cs (Just ink) FillNonZero Nothing
groups k [] = []
groups k xs = let (a,b) = splitAt k xs in a:groups k b
mesh m c = renderScene view vp mempty {sceneMeshes=[MeshNode m (mat (0,0,0))
             (MaterialSpec c Nothing 0 24 35 Nothing Nothing PerFacet Gouraud) (SilhouetteSpec Nothing Nothing)]}
density :: Int -> Draw Box2D
density n = do
  let weights i = let (x,_,z) = point n i
                      u=(x+256)/8
                      v=(z+192)/8
                      a=floor u
                      b=floor v
                  in [(j+65*k,(1-abs(u-fromIntegral j))*(1-abs(v-fromIntegral k)))|j<-[a,a+1],k<-[b,b+1]]
      bins = accumArray (+) 0 (0,3184) (concatMap weights [0..n-1]) :: UArray Int Double
      colors = [(0.1,t,0.75) | d <- elems bins,let t = min 1 (d*1800/fromIntegral n)]
      grid = [(8*x-256,0,8*z-192) | z<-[0..48],x<-[0..64]]
  m <- meshParamSurface (ParamGridSpec 65 49 (0,1) (0,1) grid (replicate 3185 (0,-1,0)) False False)
  c <- meshSetVertexColors colors m
  mesh c (Color 1 1 1 1)
track grad j = let ts=[0..128] :: [Double]
                   ps=[(t*3.875-248,0,fromIntegral j*2.8-179+0.9*sin(t*0.12))|t<-ts]
                   cs=if grad then Just [Color (t/128) 0.4 0.75 1|t<-ts] else Nothing
               in CurveNode (Curve3D ps []) (StrokeStyle ink 0.45 [] JoinRound CapRound 4) Nothing cs []
marks mode ps = do
  asset <- assetPath [item (diamond (0.5,0.5))]
  let rhs = if mode `elem` ["half","rim"] then 0 else 256
      wallAlpha = if mode=="glass" then 0.4 else 1
      coords = [(-256,-200,-192),(rhs,-200,-192),(-256,-200,192),(rhs,-200,192)]
      model m = MeshNode m (mat (0,0,0))
                  (MaterialSpec (Color 0.4 0.5 0.6 wallAlpha) Nothing 0 24 35 Nothing Nothing PerFacet Gouraud)
                  (SilhouetteSpec Nothing Nothing)
      wall = mode `elem` ["wall","glass","half","rim"]
  ms <- if wall then do
          m <- meshParamSurface (ParamGridSpec 2 2 (0,1) (0,1) coords (replicate 4 (0,-1,0)) False False)
          return [model m]
        else return []
  let pos (x,y,z) i = if mode `elem` ["pile","inner"]
                      then let (u,_,v) = point 100 (i `mod` 100) in (u,if mode=="inner" && i<100 then -150 else y,v)
                      else if mode=="rim" then (if i==0 then -0.25 else 0.25,0,if i==0 then 40 else -40) else (x,y,z)
      size i = if mode=="rim" || (mode=="inner" && i<100) then 4 else 1
      mark p i = Marker3D (pos p i) asset (size i) (size i) (Just ink) True
  renderScene view vp mempty {sceneMarkers3d=zipWith mark ps [0..],
                              sceneMeshes=ms}
panel mode n = let ps=map (point n) [0..n-1] in case mode of
  k | k `elem` ["marker","wall","half","glass","pile","inner","rim"] -> marks mode ps
  "ball" -> do
    s <- meshSphere (SphereSpec (0,0,0) 0.5 8 4)
    m <- meshInstanced s [(mat p,Nothing)|p<-ps]
    mesh m ink
  "field" -> density n
  "trail" -> renderScene view vp mempty {sceneCurves=map (track False) [0..n-1]}
  "gradient" -> renderScene view vp mempty {sceneCurves=map (track True) [0..n-1]}
  k -> renderOverlay vp (Overlay2DLayer Nothing FillNonZero 1
    [OverlayPath (item (concatMap (\(x,_,z)->diamond (x+256,z+192)) g))|g<-groups (read k) ps])
main = do
  [mode,count,path] <- getArgs
  sock <- getEnv "MATHDRAW_SOCKET"
  result <- runMathDraw sock $ do
    box <- panel mode (read count)
    void (shipoutPdf (path++".pdf") (PdfSpec PdfOutlines Nothing) box)
    shipoutSvg (path++".svg") defaultSvgSpec box
  either (fail . show) return result
```

```python
import json
import os
import re
import subprocess as sp
import sys
import tempfile
from pathlib import Path
from time import perf_counter

sys.path[:0] = ["scripts/lib", "scripts/audits"]
from daemon import wait_for_socket, stop_daemon
import benchmark_svg as svg

root = Path(__file__).resolve().parent
release = Path("target/release")
cases = """1:1024 256:1024 marker:1024 ball:1024 1:10000
256:10000 10000:10000 marker:10000 256:100000 marker:100000
trail:128 gradient:128 field:10000 field:100000 field:1000000
wall:0 wall:10000 wall:100000 half:10000 glass:10000
pile:100 pile:10000 inner:100 inner:10000 rim:2""".split()

def export(case, n, base):
    with tempfile.TemporaryDirectory() as tmp:
        sock = Path(tmp) / "p.sock"
        env = dict(os.environ, MATHDRAW_PROFILE="1", MATHDRAW_SOCKET=str(sock))
        with (root / "daemon.log").open("w") as log:
            daemon = sp.Popen([release / "mathdraw-daemon", "--socket", sock],
                              env=env, stdout=log, stderr=sp.STDOUT)
        inode = None
        try:
            wait_for_socket(sock, daemon)
            inode = sock.stat().st_ino
            start = perf_counter()
            proc = sp.run(["/usr/bin/time", "-f", "peak_kib=%M", root / "probe", case, n, base],
                          check=True, env=env, stderr=sp.PIPE, text=True)
            result = {"wall_ms": 1000 * (perf_counter() - start)}
            mem = Path(f"/proc/{daemon.pid}/status").read_text()
            result["daemon_kib"] = int(re.search(r"VmHWM:\s*(\d+)", mem)[1])
        finally:
            stop_daemon(daemon, sock, inode)
    log = (root / "daemon.log").read_text() + "\n" + proc.stderr
    for key in ("request_bytes", "eval_encode_us", "decode_us", "render_us",
                "pdf_export_us", "peak_kib", "candidates", "faces"):
        result[key] = sum(map(int, re.findall(r"\b" + key + r"=(\d+)", log)))
    result["cache_bytes"] = max(int(a) + int(b) for a, b in
                                re.findall(r"own_bytes=(\d+) shared_bytes=(\d+)", log))
    for ext in ("pdf", "svg"):
        result[ext] = base.with_suffix("." + ext).stat().st_size
    return result

def read(base):
    pdf = base.with_suffix(".pdf")
    data = base.with_suffix(".svg").read_bytes()
    box = svg.inspect(data)
    assert box.counts["image"] == 0
    sp.run(["qpdf", "--check", pdf], check=True, stdout=sp.DEVNULL)
    assert len(sp.check_output(["pdfimages", "-list", pdf]).strip().splitlines()) == 2
    row = sp.check_output([root / "benchmark_pdf", pdf, "1", "-1024", "-2048"],
                          stderr=sp.DEVNULL).splitlines()[-1].split()
    renderer = svg.renderer()
    start = perf_counter()
    doc = renderer.Handle.new_from_data(data)
    parse = (perf_counter() - start) * 1000
    result = dict(box.counts, list_ms=float(row[2]), pdf1_ms=float(row[4]),
                  pdf2_ms=float(row[6]), parse_ms=parse)
    for factor in (1, 2):
        result[f"svg{factor}_ms"] = 1000 * svg.draw(doc, box.viewport, factor * 1024 / box.viewport[2])[1]
    return result

chosen = sys.argv[2:] or cases
rounds = int(sys.argv[1])
for i in range(rounds):
    for pair in chosen:
        case, n = pair.split(":")
        base = root / f"{case}-{n}"
        print(json.dumps(dict(export(case, n, base), case=pair, repeat=i)), flush=True)
for pair in chosen:
    for i in range(rounds):
        print(json.dumps(dict(read(root / pair.replace(":", "-")), case=pair, repeat=i)), flush=True)
```

</details>

<details>
<summary>复现第 1.3 节的内容流隔离实验</summary>

1. 用 `qpdf --show-pages` 确认 `marker-100000.pdf` 的页面内容流编号。本次为 4。用 `qpdf --show-object=4 --filtered-stream-data` 提取，原长 15,565,917 字节。保留页的前后内容及裁剪，抽出连续的 100,000 段 `q /GS… gs 0.1 0.4 0.75 rg … cm … h f* Q`。坐标单位为 1/2048 pt。
2. 共享状态时把相同的 `q`、`gs`、`rg`、`cm` 和 `Q` 提到整串两端，逐个保留原始 `m l l l h f*`。合并填充对照每 256 个 `h` 后写一次 `f*`，末尾不足一组仍填充。Form 对照以原型顶点 `(0,−1024)、(−1024,0)、(0,1024)、(1024,0)` 和 `BBox = [−1100,−1100,1100,1100]`，每点用独立的 `q 1 0 0 1 x y cm /M Do Q` 放置。每次重写先校验原点平移能精确还原四个顶点。
3. 对四份未压缩字节调用 [项目锁定的 libdeflater](../Cargo.lock) 对应的 `libdeflate_zlib_compress`，级别 12，预分配输出缓冲。基线重压字节与原 PDF 压缩流完全相同。各变体重建有效 PDF 后跑同一 MuPDF 计时，另按 540、1024、2048、4096 宽用 `fz_md5_pixmap` 比对渲染缓冲区。缓冲区一致只说明该版本和该宽度下通过。出现差异时需另查位置与幅度。
4. SVG 先把重复的 `fill`、`fill-opacity` 和 `fill-rule` 移到同一父组。引用试验只替换相对坐标序列与原型完全相同的路径，保留源序和剩余 3 条路径。用 `benchmark_svg.draw` 在两档宽度比较 Cairo 缓冲区。隔离实验不改变生产实现。

</details>
