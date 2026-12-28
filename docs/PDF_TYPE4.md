# PDF Type 4 网格的重绘与共边

本页按排查问题的顺序整理资料。章节名和函数名可用于查找不同版本的源码。本文的性能数字来自 MathDraw 样本，阅读器源码用来解释测量结果。

同一批投影面片也用于 SVG。两种格式的颜色表达、坐标编码和阅读器成本见 [SVG 体积、首次显示与缩放](SVG.md)。

## 文件只有几 MB，为什么缩放很慢

先看页面实际执行的 `sh`，再看磁盘大小。同一个着色流在不同裁剪路径下可以执行多次。设第 $i$ 个流解码后有 $B_i$ 字节，一页绘制时调用 $n_i$ 次。$\sum_i B_i$ 衡量唯一数据量，$\sum_i n_i B_i$ 衡量逐次遍历流的工作量。后者是页面结构指标。设备裁剪可以跳过整个对象，渲染时间还受像素面积、透明组、抗锯齿和阅读器缓存影响。

| 查什么 | 一手资料 | 与 MathDraw 的关系 |
| --- | --- | --- |
| Type 4 的记录边界与坐标 | [PDF 32000-1，第 8.7.4.5.5 节](https://opensource.adobe.com/dc-acrobat-sdk-docs/standards/pdfstandards/pdf/PDF32000_2008.pdf#page=197) | 标志 0 开始独立三角形，1、2 复用上一三角形的 BC、AC 边。必须同时匹配坐标和颜色。改变流的范围时要按实际写出的 `/Decode` 检查量化误差。 |
| MuPDF 如何判定着色范围 | [`fz_draw_fill_shade`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c#L1523) 和 [`fz_bound_mesh_type4567`、`fz_bound_shade`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/shade.c) | 先用坐标解码范围、着色边界和设备裁剪求交。空交集可以跳过。把相距很远的色区塞进同一范围会降低这一步的筛选效果。 |
| 着色时如何找三角形 | [MuPDF 的 `fz_process_shade_type4`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/shade.c#L348) 和 [PDFium 的 `DrawFreeGouraudShading`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/render/cpdf_rendershading.cpp#424) | 两者的这条绘制路径都顺序读顶点。局部 `W* n` 决定最终覆盖的像素，无法给流内的顶点建立随机访问索引。不同阅读器的其他绘制后端需要实测。 |
| 减少重复顶点 | Evans、Skiena、Varshney 的 [Stripe](https://www.cs.umd.edu/projects/gvil/papers/stripe.pdf) 和 [meshoptimizer 的 stripifier.cpp](https://raw.githubusercontent.com/zeux/meshoptimizer/master/src/stripifier.cpp) | 沿共边连续输出三角形，优先利用可选后继少的边。PDF 只能引用上一个三角形的两条指定边。重排前必须证明不改变遮挡、边色和透明合成顺序。 |
| 压缩与解码工作量 | [libdeflate](https://github.com/ebiggers/libdeflate) 和 [Rust 绑定](https://github.com/libdeflater/libdeflater) | PDF 写入时已经持有整个对象流，适合复用一个压缩器。每个对象保留独立的 zlib 数据，阅读器只需标准的 `FlateDecode`。给每条顶点记录单独设置一行 PNG 预测也会增加解码工作，需用同一批解码后顶点做计时对照。 |

复现样本为 `sphere_eversion_sample_s35.pdf`。首次排查时，MuPDF 1.28.7 按 988 × 748 像素重绘 `4642abb` 的单页需要 16.15 秒，重绘发布版合册第 116 页同一画面约需 0.24 秒。下表的单页大小按独立 PDF 统计，发布版用 qpdf 抽取对应页。

| 球面外翻同一帧 | 文件字节 | 透明组 | Type 4 流 | 着色次数 | 单流最多执行 | 唯一顶点字节 | 按调用展开的顶点字节 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 发布版第 116 页 | 2,932,063 | 28 | 28 | 28 | 1 | 8,957,250 | 8,957,250 |
| 反馈样本 `4642abb` | 2,641,726 | 154 | 154 | 1,804 | 173 | 6,497,160 | 476,744,620 |
| 完整取色域 `1fb2e76` | 2,399,366 | 28 | 582 | 582 | 1 | 4,139,050 | 4,139,050 |
| 按可见区域合批 | 2,036,440 | 28 | 848 | 848 | 1 | 3,102,640 | 3,102,640 |

反馈样本里的同一批数据平均要读 73.38 遍。即使每个流只读一次，把几个相距很远的色块放到同一个流里仍会产生开销。为了让边缘像素始终能取到颜色，补色三角形覆盖整个面板。阅读器可能先在裁剪框内的空白处也计算颜色，再套用不规则的轮廓。

[`shading_regions`](../crates/mathdraw-core/src/visibility/shading_regions.rs) 用可见片段估算加入一组着色时包围框增加的面积，保留整层底色和所有局部冲突的先后关系。外轮廓裁剪一次 Form，Form 中每个色区只处理自己的裁剪路径。对同一个 `s35` 单页，[逐个累加裁剪框面积](../smooth_Type4_outline/research/masks.py) 得到的结果由 10,074,648 降到 4,506,831 平方点。这个量包含重叠部分。阅读器实测和面积估计需要分别报告。参见[测量方法和原始对照](../smooth_Type4_outline/research/README.md)与[性能基线](ARCHITECTURE.md#性能基线)。

## 共边完全重合，为什么会漏出背景

两块不透明区域在一个像素中各覆盖一半。若阅读器先把两块各自降为 0.5 的像素覆盖率，再用普通的源覆盖合成，得到 $0.5 + (1-0.5)\times0.5 = 0.75$。真实覆盖率应为 1。差出的四分之一就会透出底色。在透明曲面上，独立合成的分组会让这个误差更复杂。缩放或重绘后像素采样位置变化，裂纹也可能跟着变化。

- [Li 等，Differentiable Vector Graphics Rasterization for Editing and Learning，图 8](https://cseweb.ucsd.edu/~tzli/diffvg/diffvg.pdf#page=8) 对照了共享边界处的解析预过滤和多采样。关键词为 `conflation artifacts`。
- [Vello #49](https://github.com/linebender/vello/issues/49) 区分单条路径内的覆盖率和多条路径之间的合成。[Vello #270](https://github.com/linebender/vello/issues/270) 说明单路径多采样的适用范围。MathDraw 可控制 PDF 的裁剪区与绘制顺序，阅读器决定采样方式。
- [Zhou 等，Vectorization for Fast, Analytic, and Differentiable Visibility，第 4 节](https://cseweb.ucsd.edu/~ravir/lifan_vectorizer.pdf#page=6) 按投影交集切分凸区，用可见性标签判断何时可以把临时片段合回原三角形。[作者项目页](https://research.nvidia.com/labs/rtr/publication/zhou2021vectorization/) 提供论文和补充资料。透明表面还需区分每个位置的前景覆盖次数。
- [Eisemann、Paris、Durand，A Visibility Algorithm for Converting 3D Meshes into Editable 2D Vector Graphics](https://graphics.tudelft.nl/~eisemann/publications/Eisemann2009VectorVisibility/vector_rendering_author_version.pdf#page=1) 用邻接与遮挡关系组织可绘层。该方法假设输入是无自交的流形。球面外翻包含自交，需要在相交区内判断深度换序。[GL2PS](https://www.geuz.org/gl2ps/) 可用于对读三维画序和矢量导出之间的职责划分。

本项目用两类对照区分原因。保留每个透明组的外层裁剪和分组透明度，将组内内容换成统一的纯色填充。若仍有三角形细线，先查分层和覆盖。若纯色图干净，再查边色支撑、共享顶点的量化坐标和颜色。遇到真正的多层重叠，需要逐层应用透明度。只在共边相接的连续面，应共享该处的覆盖。

## 怎样区分轮廓错误与着色缺口

1. 在同一坐标、相同倍率下，分别绘制轮廓填充和原始着色。Core `Type4ClipStressDemo` 第四图以 8 px/pt 取左上角为 `(284,245)`、大小为 `145 × 110 pt` 的区域。试验中像素 `(903,452)` 在轮廓内，单独绘制着色仍为白色。将顶点复用标志全部展开成独立三角形或调换绕向都无效。
2. 检查着色三角形的实际分段。上述像素旁的面用两条短边，边色支撑只用一条长边。把支撑沿同一个顶点切开后，像素恢复成 `RGB(118,37,80)`。取色三角形与真实轮廓共享每个连接点。对应测试见 [gouraud_outline.rs](../crates/mathdraw-core/tests/gouraud_outline.rs)。
3. 检查进入多边形求并时的整数网格。在球面外翻的无网格线对照中，仅将长边按邻接短边端点分段，整层轮廓环总数从 17,382 降到约 4,900。两侧分段相同，端点取整后才仍然相同。不能按环面积判断一个孔是真实开口还是取整误差。
4. 区分可见轮廓和底色范围。可见轮廓必须约束整段折线的误差，逐个判定近共线会让密集采样的圆消失。纯色底色可以把同色区域的外扩轮廓先求并，减少阅读器处理的连接角。最终填充仍保留每个真实色块和孔洞。

## 为什么缩小时有白点，放大后会消失

一条斜边只切到像素的一角时，裁剪仍会给该像素分配部分覆盖。阅读器对渐变取色的位置却可能落在边界以外。在 0.5 px/pt 下，半个像素相当于 1 pt。在 0.125 px/pt 下，这个距离增至 4 pt。固定宽度的边色无法保证所有缩放倍率都取得颜色。若两条边很近，分别把边色向外推还可能使一侧的颜色越过另一侧。

[`shading_domain.rs`](../crates/mathdraw-core/src/visibility/shading_domain.rs) 为一个色区构造覆盖面板的约束三角剖分。单边接触时根据法向色差决定能否直接沿用三个顶点。对陡变或多边接触的三角形，内角平分线确定边色在相接处的归属。补全的颜色和真实面片写进同一条流，真实面片后写。裁剪路径独立决定轮廓、孔洞和相邻颜色的分界。取色三角形不会作为新的遮挡物或透明层。

[三联图实页检查](../scripts/audits/check_type4.py) 直接读取渲染产物，保留每个渐变流的坐标、共享顶点标志、绘制顺序和裁剪指令。测试副本只去掉文字与参数线，原始 PDF 保持不变。

- `check_triptych_coverage` 把所有顶点和纯色面改成黑色。MuPDF 按 0.125、0.25、0.333、0.5、0.75、1、1.3、2、3、4 px/pt 渲染，与整层轮廓只填黑一次的结果逐像素比较。三幅图都应完全相同。
- `check_triptych_colours` 保留原色，按 0.5、1、2、3 px/pt 比较本次渲染和每轴四倍分辨率的像素均值。排除白底和跨越外轮廓的像素后，若一个像素的红、绿、蓝同时偏亮超过 50 个色阶就报错。这个检查可以发现总覆盖正确、取色错误的亮点。
- 原先只取 Costa 中央局部，低倍下的白点仍可能集中在下缘和相邻的 Hopf 纤维。局部检查与整幅比较分别保留，另用真实页面检查 Boy 曲面的参数线。

## 哪些内容占用了文件空间

按对象的压缩后长度拆开统计。下表的路径列含页面绘制指令，文件总数还包括字典、对象引用和交叉引用表。

| `21-six-hundred-cell` | 路径及其他流字节 | Type 4 流字节 | 文件总字节 | 单流最多执行 | 按调用展开的顶点字节 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 平滑前 | 27,785 | 714,005 | 742,711 | 1 | 1,500,330 |
| 完整取色域 `1fb2e76` | 342,335 | 680,274 | 1,040,746 | 1 | 1,297,480 |
| 按可见区域合批 | 346,229 | 400,600 | 782,750 | 1 | 810,400 |

这个样本里有大量相互穿插的细边，平滑内部遮挡边需要记录裁剪区域。与 `1fb2e76` 相比，路径及其他流增加 3,894 字节，网格减少 279,674 字节。计入字典和对象引用后，整份 PDF 减少 257,996 字节。与平滑前相比多 40,039 字节，增幅为 5.39%。每个渐变流都只读一次。

## 如何复验

从项目根目录运行下列命令。渲染计时将打开文档、加载页面、生成显示列表和绘制像素分开。用同一份显示列表多次绘制，避免把 PDF 解析时间计入缩放。页码从 1 开始，0 遍历整本，负参数指定目标像素宽度。

```sh
python3 -B scripts/assemble_review.py --run --strict --full --animations sample
cargo test --locked -p mathdraw-core a_partial_translucent_fold
cargo test --locked -p mathdraw-core --test gouraud_outline
cargo test --locked -p mathdraw-export --test pdf_shading_b
python3 -B scripts/audits/check_type4.py
python3 -B scripts/audits/check_stage_b.py
cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o target/benchmark_pdf
target/benchmark_pdf review/animations/sample/sphere-eversion/sphere_eversion_sample_s35.pdf 1 -988 -1976 -988
target/benchmark_pdf review/mathdraw_demos.pdf 0 -988
```

选择同一画面、同一尺寸比较。合册的页码可能随示例增减，先核对目录。性能测试与构建串行运行，保留每轮原始计时。压缩率、流数、调用次数、解码量、实际绘制时间和局部图像差异都应单独报告。

[`check_type4.py`](../scripts/audits/check_type4.py) 针对 MathDraw 自己生成的单页文件，解析页内容和嵌套 Form 的资源名，沿 `Do` 进入实际调用的内容流。它同时检查单流最大调用次数、相同构图的顶点读取总量和亮点。带 `--eversion FILE` 可以复测指定的球面外翻原始单页。运行 `--book-baseline FILE` 时另查合册页数和体积。最新数字与实测范围见[架构手册](ARCHITECTURE.md#性能基线)。
