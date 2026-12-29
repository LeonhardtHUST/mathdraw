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

着色面积、裁剪和顶点遍历需要分别计量。MuPDF 的 `fz_draw_clip_path` 在一般的非矩形裁剪中建立掩模和目标缓冲，`fz_draw_pop_clip` 再将结果合回上一层。PDFium 在构建页对象时为网格读取顶点以确定边界，软件绘制时再顺序解码并按扫描线填色。PDF.js 根据真实顶点范围与缩放倍率准备网格画布，外部裁剪未必能缩小画布。PDF.js 结论来自源码阅读。有关函数见 [MuPDF 的 draw-device.c](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c)、[PDFium 的 GetShadingBBox](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/page/cpdf_streamcontentparser.cpp#85) 和 [PDF.js 的 _createMeshCanvas](https://github.com/mozilla/pdf.js/blob/master/src/display/pattern_helper.js#L389-L521)。

`shading_regions` 先约束真实交叠与邻面底色的先后关系，再按可见包围框的面积增量估计合批成本。外轮廓裁剪一次 Form，Form 内每个色区只处理各自的裁剪路径。相同 `s35` 单页的裁剪框面积之和从 10,074,648 降到 4,506,831 平方点。面积按每次绘制的轴对齐裁剪框累加，重叠照计。实际绘制时间另测。[分组实现](../crates/mathdraw-core/src/visibility/shading_regions.rs) · [性能基线](ARCHITECTURE.md#性能基线)

分组试算采用最小包围框面积增量，思路可参照 R-tree 的 `ChooseLeaf`。矩形用来估计阅读器的工作量。能否移动色区仍取决于局部画序和底色依赖。两个色区相近时也要核对它们的覆盖和深度关系。外部资料见 [Guttman 的 R-trees 论文](https://www.cs.jhu.edu/~misha/ReadingSeminar/Papers/Guttman84.pdf#page=4) 与 [WebRender 的透明合批](https://github.com/mozilla-firefox/firefox/blob/main/gfx/wr/webrender/src/batch.rs#L240-L376)。

### 裁剪分组的控制实验

同一渐变裁成 64 个分离的菱形。每四个菱形一组，共 16 次 `sh`，每个着色流含两个三角形。两份 PDF 均为 7,458 字节。唯一变动是把相隔较远或彼此相邻的四个菱形放进同一个裁剪。页面为 988 × 748 pt，分散组与相邻组的裁剪框面积之和分别为 `16 × 536 × 406` 和 `16 × 176 × 136` 平方点。

| 阅读器，1,976 像素宽 | 分散分组 | 相邻分组 | 测量轮数 |
| --- | ---: | ---: | ---: |
| MuPDF 1.28.7 | 84.81 ms | 11.70 ms | 9 |
| PDFium 153.0.7999.0 | 50.19 ms | 9.76 ms | 5 |

同一阅读器内比较两份 PDF，倍率覆盖 0.125 至 4 px/pt。最大单通道差为 MuPDF 1、PDFium 1、Ghostscript 0、Poppler 3。菱形之间留有空隙，提速幅度只适用于这个受控样本。实页中的共边、相切和透明交叠另用相应回归检查。

从仓库根目录运行以下命令。实验需要 MuPDF 开发库、qpdf，以及装有 NumPy、Pillow、pypdfium2 的 Python。像素对照还需要 `pdftoppm` 和 `gs`。

```sh
audit_dir=target/type4-grouping
mkdir -p "$audit_dir"
cc -std=c11 -O2 scripts/audits/render_pdf_crop.c -lmupdf -o "$audit_dir/render"
cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o "$audit_dir/benchmark_pdf"
python3 -B scripts/audits/type4_grouping_fixture.py "$audit_dir"
qpdf --check "$audit_dir/spread.pdf"
qpdf --check "$audit_dir/local.pdf"
"$audit_dir/benchmark_pdf" "$audit_dir/spread.pdf" 1 -988 -1976
"$audit_dir/benchmark_pdf" "$audit_dir/local.pdf" 1 -988 -1976
python3 -B scripts/audits/compare_type4_readers.py \
  --render "$audit_dir/render" --pair "$audit_dir" --out "$audit_dir/readers"
```

计时比较应交替两份文件的顺序并取中位数。阅读器脚本输出 `pdfium.tsv` 与 `pixels.tsv`。可附加 `label=file.pdf` 复测独立实页。用 `qpdf --empty --pages "$release_book" 116 -- "$audit_dir/release-s35.pdf"` 从发布版 119 页合册抽取同帧，可避免把整册页树与资源混入测量。

## 共边完全重合，为什么会漏出背景

两块不透明区域在一个像素中各覆盖一半。若阅读器先把两块各自降为 0.5 的像素覆盖率，再用普通的源覆盖合成，得到 $0.5 + (1-0.5)\times0.5 = 0.75$。真实覆盖率应为 1。差出的四分之一就会透出底色。在透明曲面上，独立合成的分组会让这个误差更复杂。缩放或重绘后像素采样位置变化，裂纹也可能跟着变化。

- [Li 等，Differentiable Vector Graphics Rasterization for Editing and Learning，图 8](https://cseweb.ucsd.edu/~tzli/diffvg/diffvg.pdf#page=8) 对照了共享边界处的解析预过滤和多采样。关键词为 `conflation artifacts`。
- [Vello #49](https://github.com/linebender/vello/issues/49) 区分单条路径内的覆盖率和多条路径之间的合成。[Vello #270](https://github.com/linebender/vello/issues/270) 说明单路径多采样的适用范围。MathDraw 可控制 PDF 的裁剪区与绘制顺序，阅读器决定采样方式。
- [Zhou 等，Vectorization for Fast, Analytic, and Differentiable Visibility，第 4 节](https://cseweb.ucsd.edu/~ravir/lifan_vectorizer.pdf#page=6) 按投影交集切分凸区，用可见性标签判断何时可以把临时片段合回原三角形。[作者项目页](https://research.nvidia.com/labs/rtr/publication/zhou2021vectorization/) 提供论文和补充资料。透明表面还需区分每个位置的前景覆盖次数。
- [Eisemann、Paris、Durand，A Visibility Algorithm for Converting 3D Meshes into Editable 2D Vector Graphics](https://graphics.tudelft.nl/~eisemann/publications/Eisemann2009VectorVisibility/vector_rendering_author_version.pdf#page=1) 用邻接与遮挡关系组织可绘层。该方法假设输入是无自交的流形。球面外翻包含自交，需要在相交区内判断深度换序。[GL2PS](https://www.geuz.org/gl2ps/) 可用于对读三维画序和矢量导出之间的职责划分。

本项目用两类对照区分原因。保留每个透明组的外层裁剪和分组透明度，将组内内容换成统一的纯色填充。若仍有三角形细线，先查分层和覆盖。若纯色图干净，再查边色支撑、共享顶点的量化坐标和颜色。遇到真正的多层重叠，需要逐层应用透明度。只在共边相接的连续面，应共享该处的覆盖。

连续表面的着色可以合批。管道遮挡、孔缘和锥底与侧壁之间的色差也可能落在整体外轮廓内部，需对照共边重合区间的两端颜色来确定裁剪边界。单个 `/BBox` 只能表示矩形，过小会裁掉边缘。`/Background` 只服务于着色图案，`/AntiAlias` 允许阅读器忽略。相关约定见 [PDF 规范的着色字典](https://opensource.adobe.com/dc-acrobat-sdk-docs/standards/pdfstandards/pdf/PDF32000_2008.pdf#page=190)。

## 怎样区分轮廓错误与着色缺口

1. 在同一坐标、相同倍率下，分别绘制轮廓填充和原始着色。Core `Type4ClipStressDemo` 第四图以 8 px/pt 取左上角为 `(284,245)`、大小为 `145 × 110 pt` 的区域。试验中像素 `(903,452)` 在轮廓内，单独绘制着色仍为白色。将顶点复用标志全部展开成独立三角形或调换绕向都无效。
2. 检查着色三角形的实际分段。上述像素旁的面用两条短边，边色支撑只用一条长边。把支撑沿同一个顶点切开后，像素恢复成 `RGB(118,37,80)`。取色三角形与真实轮廓共享每个连接点。对应测试见 [gouraud_outline.rs](../crates/mathdraw-core/tests/gouraud_outline.rs)。
3. 检查进入多边形求并时的整数网格。在球面外翻的无网格线对照中，仅将长边按邻接短边端点分段，整层轮廓环总数从 17,382 降到约 4,900。两侧分段相同，端点取整后才仍然相同。不能按环面积判断一个孔是真实开口还是取整误差。
4. 区分可见轮廓和底色范围。可见轮廓必须约束整段折线的误差，逐个判定近共线会让密集采样的圆消失。纯色底色可以把同色区域的外扩轮廓先求并，减少阅读器处理的连接角。最终填充仍保留每个真实色块和孔洞。

简化共享边时应保护端点、孔洞、窄缝和颜色转折，同时约束整段弦误差。CGAL 的折线简化可参考共享子链和邻线间距。GEOS 的覆盖简化适用于无重叠的共边面，扩展底色后的裁剪区域可能有意相叠，适用条件不同。[CGAL 2D Polyline Simplification](https://doc.cgal.org/6.2/Polyline_simplification_2/index.html) · [GEOS CoverageSimplifier](https://libgeos.org/doxygen/classgeos_1_1coverage_1_1CoverageSimplifier.html)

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

同一优化中，`19-borromean-seifert` 的路径与着色流均占显著份额，`23-halvorsen-attractor` 需要同时减少重复路径和取色记录。早期三个偏大样本用 qpdf 加对象流只节省了 1,219、3,187、1,301 字节，重做九级 Flate 后文件均变大。对象流不能封装着色等流对象，线性化主要影响传输与逐步打开。分别评估重绘耗时和压缩字节。[qpdf 对象流](https://qpdf.readthedocs.io/en/stable/object-streams.html#object-streams) · [qpdf 线性化](https://qpdf.readthedocs.io/en/stable/linearization.html)

## 如何复验

从项目根目录运行下列命令。渲染计时将打开文档、加载页面、生成显示列表和绘制像素分开。用同一份显示列表多次绘制，避免把 PDF 解析时间计入缩放。页码从 1 开始，0 遍历整本，负参数指定目标像素宽度。

```sh
python3 -B scripts/assemble_review.py --run --strict --full --animations sample
cargo test --locked -p mathdraw-core a_partial_translucent_fold
cargo test --locked -p mathdraw-core --test gouraud_outline
cargo test --locked -p mathdraw-export --test pdf_shading_b
cargo test --locked -p mathdraw-export --test export_regression
python3 -B scripts/audits/check_type4.py
python3 -B scripts/audits/check_stage_b.py
cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o target/benchmark_pdf
target/benchmark_pdf review/animations/sample/sphere-eversion/sphere_eversion_sample_s35.pdf 1 -988 -1976 -988
target/benchmark_pdf review/mathdraw_demos.pdf 0 -988
```

选择同一画面、同一尺寸比较。合册的页码可能随示例增减，先核对目录。性能测试与构建串行运行，保留每轮原始计时。压缩率、流数、调用次数、解码量、实际绘制时间和局部图像差异都应单独报告。

[`check_type4.py`](../scripts/audits/check_type4.py) 针对 MathDraw 自己生成的单页文件，解析页内容和嵌套 Form 的资源名，沿 `Do` 进入实际调用的内容流。它同时检查单流最大调用次数、相同构图的顶点读取总量和亮点。带 `--eversion FILE` 可以复测指定的球面外翻原始单页。运行 `--book-baseline FILE` 时另查合册页数和体积。最新数字与实测范围见[架构手册](ARCHITECTURE.md#性能基线)。

| 样例 | 审阅文件 | 重点 |
| --- | --- | --- |
| [CylinderGeodesicsDemo](../examples/plain/stress/CylinderGeodesicsDemo.hs) | `review/stress/full/18-cylinder-geodesics.pdf` | 浅斜管道、竖管接头、高光、顶部紫球 |
| [ChmutovSurfaceDemo](../examples/plain/haskell/ChmutovSurfaceDemo.hs) | `review/chmutov_surface_demo.pdf` | 中图孔缘、右图右孔顶部及侧缘 |
| [Plain Type4ClipStressDemo](../examples/plain/haskell/Type4ClipStressDemo.hs) | `review/type4_clip_stress_demo.pdf` | 圆形轮廓、锥底和邻锥接触处 |
| [Core Type4ClipStressDemo](../examples/core/haskell/Type4ClipStressDemo.hs) | `review/visibility/type4/core_type4_clip_stress_demo.pdf` | 第四图的锥底与侧壁色差 |
| [BlenderUvSphereDemo](../examples/plain/haskell/BlenderUvSphereDemo.hs) | `review/blender_uv_sphere.pdf` | UV 线和格点小球轮廓 |
| [HalvorsenAttractorDemo](../examples/plain/stress/HalvorsenAttractorDemo.hs) | `review/stress/full/23-halvorsen-attractor.pdf` | 交叉遮挡、弯折前后壁颜色、局部亮点 |

[`assets/type4/`](../assets/type4/) 的三个 `*-before.pdf` 提供边缘误差的参考输入和文件大小基线。审计将参考边缘在同一位置做 6×6 子采样并取均值。`stress-accepted.pdf` 提供锥体覆盖的审阅对照。历次标注、对照 PDF 和原始计时保留在 Git 提交 `14e59df` 的研究目录中。
