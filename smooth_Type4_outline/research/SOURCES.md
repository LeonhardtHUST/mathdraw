# 开源实现与论文阅读笔记

2026-12-28 · [调研结论与实测](README.md) · [复验方法](MEASUREMENTS.md) · [前次调研](../../docs/PDF_TYPE4.md)

以下按工程问题排序。源码链接指向调研时可读的上游分支，随版本可能移动，文中保留了检索用的函数名。实测版本见[测试环境](MEASUREMENTS.md#测试环境)。从源码理解阅读器做了哪些工作，从本机数据判断它们花了多少时间。其他图形系统和论文提供设计思路，文中没有把它们的性能数字当成 MathDraw 的预期收益。

## 一次着色究竟画了多大

### MuPDF 如何处理非矩形裁剪

1. [`fz_draw_clip_path`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c#L878-L933) 把路径和上层裁剪限制到设备矩形。空路径和可以直接处理成矩形的路径有简化处理。一般路径要在矩形内建掩模和目标缓冲，并复制已有颜色。
2. [`fz_draw_fill_shade`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c#L1523-L1658) 将渐变的界与当前矩形求交，空交集可跳过。看 [`fz_process_shade_type4`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/shade.c) 可以区分读取顶点和处理覆盖范围这两件事。
3. [`fz_draw_pop_clip`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c#L2151-L2209) 在有掩模时用它将结果合回上一层。只计 `sh` 的时间会漏掉进出裁剪区的成本。
4. [`fz_device` 与转发设备接口](https://github.com/ArtifexSoftware/mupdf/blob/master/include/mupdf/fitz/device.h) 允许在绘制前后采样。[本次探针](profile.c) 计时后另遍历一次三角形，矩形取自公开的设备裁剪状态。内部按像素取整、缓冲分配和最终非零像素数均不能从这个矩形精确推回。

多处离散的孔或色块即使外形很窄，画在一次非矩形裁剪中仍可能占用很大的矩形。只数路径条数或只数着色流都会遗漏这部分。`a71982a` 的包围框合计比 `1fb2e76` 大，三角形覆盖的面积反而小，两个量需要同时统计。

### PDFium 有两次不同目的的网格遍历

- [`Handle_ShadeFill`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/page/cpdf_streamcontentparser.cpp#1215) 在构建页对象时取裁剪范围。遇到网格，它调用 [`GetShadingBBox`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/page/cpdf_streamcontentparser.cpp#85)，后者逐条读坐标并跳过颜色位。首屏解析要付出读取网格的成本。
- [`CPDF_RenderShading::Draw` 所在文件](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/render/cpdf_rendershading.cpp#1021) 的绘制流程先检查 `/BBox`、设备能力，再视情况建立设备缓冲。所查 [Skia 设备的 `DrawShading`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fxge/skia/fx_skia_device.cpp#1257) 对轴向和径向之外的类型返回 `false`。不能假设 Chrome 选用 Skia 后 Type 4 就会直接交给 GPU。
- [`DrawFreeGouraudShading` 和 `DrawGouraud`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/render/cpdf_rendershading.cpp#368) 在软件绘制时顺序解码顶点，对三角形逐扫描线求交并写像素。细长三角形还要考虑跨度。相同面积下，跨越的行数可能不同。

因此值得记录坐标数、可见矩形、三角形覆盖面积，必要时再统计垂直跨度。重新打开一页和在同一页上反复缩放应分开测。本文的 PDFium 数据来自独立库，未测浏览器分块、缓存、进程通信或交互延迟。

### PDF.js 的离屏画布取决于真实顶点范围

[`meshUpdateBounds`](https://github.com/mozilla/pdf.js/blob/master/src/core/pattern.js#L316-L323) 根据坐标求界，字典中的 `bbox` 单独保存。[`MeshShadingPattern._createMeshCanvas`](https://github.com/mozilla/pdf.js/blob/master/src/display/pattern_helper.js#L389-L521) 按网格范围和倍率计算画布尺寸，并设尺寸上限。绘制时还会应用 `_bbox`。这两个矩形有不同职责。

如果每个渐变都带着面板四角，缩小一个外部裁剪框未必缩小这里的画布。下一轮应对 PDF.js 单独记录画布尺寸和峰值内存。这是源码提示，本轮没有实测 PDF.js。不能把 PDFium 的结果代入。

## 怎样把可以一起画的色区放得更近

### 先检查画序，再衡量合批收益

- [Firefox WebRender，`BatchRects`](https://github.com/mozilla-firefox/firefox/blob/main/gfx/wr/webrender/src/batch.rs#L240-L289) 先比较整体范围，在有明细时再测试成员矩形。[透明批次的选择](https://github.com/mozilla-firefox/firefox/blob/main/gfx/wr/webrender/src/batch.rs#L320-L376) 会检查绘制状态兼容性和中间批次的重叠。MathDraw 已有更具体的共边色差、渐变冲突和邻面底色约束，仍应沿用这些约束。矩形只负责快速排除和估价。
- [Skia，`SkRecordDraw`](https://github.com/google/skia/blob/main/src/core/SkRecordDraw.cpp#L53-L78) 有空间索引时用当前裁剪范围查询相关绘制操作。把远处的对象并入同一大范围，会削弱这类筛选的价值。此处说明绘制记录的空间组织，和 PDFium 的 Type 4 内层循环分属不同代码。
- Guttman，[R-Trees: A Dynamic Index Structure for Spatial Searching，ChooseLeaf 第 3 步](https://www.cs.jhu.edu/~misha/ReadingSeminar/Papers/Guttman84.pdf#page=4)（1984），对照 [SQLite 的 `ChooseLeaf`](https://github.com/sqlite/sqlite/blob/master/ext/rtree/rtree.c#L2178-L2245)。把对象放入多个可选矩形时，优先选新增面积最小的那个，增量相同再选原面积小的。这里可以只借用比较公式，沿用项目已有的空间索引。
- [PBRT 第四版，Bounding Volume Hierarchies](https://www.pbr-book.org/4ed/Primitives_and_Intersection_Acceleration/Bounding_Volume_Hierarchies) 的 SAH 方法比较保留一个集合和拆开集合的成本。可借用前缀、后缀包围框快速试算候选。光线追踪采用三维表面积和相交概率，这里应改为二维矩形面积、着色工作量、路径长度和独立对象成本。
- Gu、He、Fatahalian、Blelloch，[Efficient BVH Construction via Approximate Agglomerative Clustering](https://graphics.cs.cmu.edu/projects/aac/)（2013），参见[论文](https://people.csail.mit.edu/guyan/paper/HPG13/HPG13.pdf)。作者在空间邻域内寻找合并候选，减少全局两两比较。可用已有 BVH 生成候选，随后用同一套可见性约束验证。空间相近不代表可以合并。

### 在现有合批里怎样试算

[`Adjacency::fields`](../../crates/mathdraw-core/src/visibility/shading_regions.rs#L167-L183) 排除不相容的区域后，优先取首个可用编号。直接改为选最近的位置仍有两个风险。后续 [`Footprints::clip`](../../crates/mathdraw-core/src/visibility/paint_coverage.rs#L62-L94) 会按已绘颜色决定哪一边提供底色。[整层第一种颜色](../../crates/mathdraw-core/src/visibility/clip_contour.rs#L236-L260) 还有铺满整层的职责。

可以先做一次只统计收益的实验，保持流数和首组成员不变。

1. 以合并后的连续色区为单位。保留同一个源面拥有的所有可见片段。比较成本时取这些片段的可见包围框，判断冲突时仍看源面和邻面底色。两类范围在遮挡下可能相差很大。
2. 逐个考察色区 `X`。凡是和它存在冲突或底色依赖的邻区，原先在它之前的仍须在前，原先在它之后的仍须在后。只考察两者之间已有的组，不能清空原组。任何依赖无法确定时，保持该区原位。一次移动后更新两组范围，再考虑下一处。
3. 设 `A(S)` 表示集合中所有可见片段的最小轴对齐包围框面积。把 `X` 从组 `P` 移到组 `Q`，节省量为 `A(P) − A(P 去掉 X) − [A(Q 加入 X) − A(Q)]`。只看目标组增量会遗漏原组缩小的收益。若两边面积都没变，实验没有理由改组。
4. 上式只做初筛。邻面底色的伸展会改变真实路径，取色域的三角剖分和角点颜色也会随组员变化。需要重新核对裁剪后的范围、低倍率像素、流长度和两种引擎的计时。要分别统计有移动余地的色区占比和面积净降幅。如果两者都小，再考虑是否值得增加独立资源。

这是从论文和现有代码推导的候选步骤。此次 [`masks.py`](masks.py) 测的是按空隙拆分后增加分组的情形，不能用它的面积数据估计固定流数时的收益。

### 离散的可见区域如何表达

- [Vello 的 Sparse Strips](https://github.com/linebender/vello/blob/main/ARCHITECTURE.md#sparse-strips-renderers) 与 Laurenz Stampfl 的 [ETH Zürich 硕士论文](https://ethz.ch/content/dam/ethz/special-interest/infk/inst-pls/plf-dam/documents/StudentProjects/MasterTheses/2025-Laurenz-Thesis.pdf)（2025，尤其第 3.12 节）在边界附近保存覆盖信息，内部连续区域可紧凑表示。可借用“边界成本和内部成本分开计量”，用来识别大范围中稀疏分布的小岛。PDF 阅读器不能直接执行 Vello 的中间数据。
- Ganacim 等，[Massively-Parallel Vector Graphics](https://w3.impa.br/~diego/projects/GanEtAl14/)（2014），[论文与图示](https://w3.impa.br/~diego/publications/GanEtAl14.pdf)。该方法为局部查询保留影响采样结果的路径信息，包括裁剪和多层半透明填充。对 MathDraw 有价值的是在局部判断中保留完整的内部、外部和画序关系。沿网格切开所有填充再分别裁剪，恰好会制造新的共边。

## 轮廓和取色有哪些约束

- Crassin 等，[Correlation-Aware Semi-Analytic Visibility for Antialiased Rendering](https://research.nvidia.com/publication/2018-08_correlation-aware-semi-analytic-visibility-antialiased-rendering)（2018），[作者稿](https://cwyman.org/papers/hpg18_semiAnalyticVisibility.pdf)。两片面分别覆盖半个像素时，互补、完全重叠会产生不同的总覆盖。只有两个 0.5 的数无法区分它们。实际测试应同时有共享边、前后重叠与小于一像素的孔。适用于检查合批正确性。
- [Direct3D 的覆盖与重心取样说明](https://learn.microsoft.com/en-us/windows/win32/direct3d11/d3d10-graphics-programming-guide-rasterizer-stage-rules) 明确区分覆盖位置与属性插值位置。Purnomo 等的 [Seamless Texture Atlases](https://www.cs.jhu.edu/~graphics/papers/Purnomo04.pdf)（2004）讨论相邻边采样不一致时窄填边仍会出现缝。两项均属类比，PDF 里没有对应的可移植取样开关。保留整块可取色范围是本轮试验的前提。
- [CGAL 在约束三角网中标记区域](https://doc.cgal.org/latest/Triangulation_2/index.html) 可检索 `mark_domain_in_triangulation`，按约束边和嵌套层级区分区域与孔。可以先给已生成的取色三角形做**统计标记**，区分真实面下方、孔内和外部的开销。面内几何重合仍可能因量化及扫描规则而漏采，不能凭这个标记删除三角形。
- [Matplotlib 的 `writeGouraudTriangles`](https://github.com/matplotlib/matplotlib/blob/main/lib/matplotlib/backends/backend_pdf.py#L1453-L1494) 展示了直接写 Type 4 的做法。[`draw_gouraud_triangles`](https://github.com/matplotlib/matplotlib/blob/main/lib/matplotlib/backends/backend_pdf.py#L1960-L2001) 把统一透明度与逐顶点透明度分开处理。适合做最小 PDF 对照。逐顶点透明度用软掩模表达，不能代替自交曲面的覆盖次数与作用域。
- [W3C 合成规范第 8.1 节](https://www.w3.org/TR/compositing-1/#groupinvariance) 讨论默认属性下的分组不变性。带统一透明度或隔离属性的组需要验证合成等价。MathDraw 仍需在现有 Form 内先完成这一层着色，组透明度只施加一次。

## 怎样缩小路径，避免把孔、交界和高光一起压掉

| 来源 | 可用的方法 | 对当前数据的限制 |
| --- | --- | --- |
| Dyken、Dæhlen、Sevaldrud，[Simultaneous Curve Simplification](https://www.sintef.no/en/publications/publication/353571/)（2009），[作者学位论文第三篇](https://dyken.no/pdf/phd_thesis.pdf#page=61) | 把邻近折线放在同一三角网中判断是否能去点，考虑周围曲线的间距。 | 邻近曲线可能是另一颜色，也可能是同一曲面的窄孔。需要保留间距和方向。 |
| [CGAL 2D Polyline Simplification](https://doc.cgal.org/6.2/Polyline_simplification_2/index.html) | 共享子链一起简化，保护关键节点。每次回看整个原始子链的误差，密集处结合邻线间距。 | 当前 [`clip_vertices`](../../crates/mathdraw-export/src/pdf/drawing.rs#L285-L314) 已检查整段弦误差。增加的价值是共享拓扑、邻边约束和有向边的颜色校验。 |
| [GEOS CoverageValidator](https://libgeos.org/doxygen/classgeos_1_1coverage_1_1CoverageValidator.html) 与 [CoverageSimplifier](https://libgeos.org/doxygen/classgeos_1_1coverage_1_1CoverageSimplifier.html) | 检查无重叠且共边匹配的面集。只处理内部边可固定外轮廓。 | 仅适用于生成底色扩展前的可见片段。最终掩模有意重叠，不能直接当作这种面集。面积容差也不能直接换算成最大弦高。 |
| Hoppe，[New Quadric Metric for Simplifying Meshes with Appearance Attributes](https://www.hhoppe.com/proj/newqem/)（1999）与 [meshoptimizer 的属性与顶点锁定](https://github.com/zeux/meshoptimizer/blob/master/README.md#attribute-aware-simplification) | 同一几何点可携带多组属性。可以锁住颜色突变、真轮廓、接触点和狭缝，再评估内部冗余。 | 二次误差小不保证最大 RGB 误差小。只建议先统计完全等价的仿射色场。要改变原色或几何误差预算，需另行评估。 |

## 为什么几个常见的 PDF 开关不够

[Adobe PDF Reference 1.7，第 4.6.3 节表 4.28](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/pdfreference1.7old.pdf#page=305) 与[同节的 Type 4 记录格式](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/pdfreference1.7old.pdf#page=316) 有四个很实用的限制。

- `/BBox` 会增加一个临时裁剪边界，写小了可能直接丢掉边缘。单个矩形也无法描述远隔多处的小岛。
- `/Background` 适用于着色图案，直接使用 `sh` 时不生效。常量背景也无法给同一条轮廓上的不同高光提供正确颜色。
- `/AntiAlias` 允许被设备忽略，不能替代颜色跳变处的抗锯齿裁剪。
- 标志 1、2 只能接续上一个三角形的指定两条边。复用减少记录，三角形覆盖的区域没有因此缩小。

[qpdf 的对象流约束](https://qpdf.readthedocs.io/en/stable/object-streams.html#object-streams) 排除了流对象本身。[线性化](https://qpdf.readthedocs.io/en/stable/linearization.html) 着眼于逐步获取文档。已解析的一页反复重绘时，网格、裁剪和合成工作仍在。[本机重打包数据](data/repack.tsv) 可直接核对这几种选择的体积影响。
