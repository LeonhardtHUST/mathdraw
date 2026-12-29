# SVG 体积、首次显示与缩放

MathDraw 直接生成可独立打开的 SVG。页面中的曲面、轮廓、描边和字形都保留为向量。输入包含位图时保留位图。查看文件无需脚本、外部字体或专用解码器。

## 同一幅图为什么比 PDF 大

PDF 的 Type 4 着色流可以在三角形之间复用顶点，以二进制记录坐标和颜色，最后压缩整个流。浏览器能通用读取的 SVG 暂无对应的网格渐变元素。[SVG 2 变更记录](https://www.w3.org/TR/SVG2/changes.html)将网格渐变推迟到后续版本。MathDraw 的 SVG 用源三角形三个顶点的 RGB 均值填充它的各个可见片段，PDF 在面内插值。对照时要分别检查轮廓、遮挡、透明叠加和明暗变化。

文件偏大的主要原因是写进页面的图元过多。Chmutov 的三个面板在投影后有大量遮住的折叠。直接写出它们，既要传输坐标，还要让阅读器创建节点、解释样式并绘制随后被覆盖的区域。给同一页的 XML 文件做 gzip 能减少传输量，解压后的绘制工作完全保留。

## 开源实现和论文给出的取舍

| 资料 | 在项目里怎样用 |
| --- | --- |
| [W3C 的 SVG 文件缩减建议](https://www.w3.org/TR/SVG11/minimize.html)、[SVG 路径语法](https://www.w3.org/TR/SVG2/paths.html)、[SVGO 的 convertPathData](https://svgo.dev/docs/plugins/convertPathData/) | 端点在原精度下先量化，再用整数相减。水平和垂直段用 `h`、`v`，连续同类命令省略重复的命令字母。`z` 后按刚闭合的子路径起点计算下一次移动。 |
| [SVGO 的 mergePaths](https://svgo.dev/docs/plugins/mergePaths/)、[Qt Quick 渲染器的合批](https://doc.qt.io/qt-6/qtquick-visualcanvas-scenegraph-renderer.html) | 将能否换序和能否共用样式分开判断。SVG 没有可供导出端使用的深度缓冲，先在已有画序上证明面片内部不相交，再按颜色合批。相交的半透明笔画各自混色。 |
| [Matplotlib 的 SVG 后端](https://github.com/matplotlib/matplotlib/blob/main/lib/matplotlib/backends/backend_svg.py)、[SVGO 的 reusePaths](https://svgo.dev/docs/plugins/reusePaths/)、[SVG 的 use 元素](https://www.w3.org/TR/SVG2/struct.html#UseElement) | 同一字体实例的字形可跨字号复用。引用节省路径数据，仍要绘制每个实例。Matplotlib 还用三个线性渐变模拟一个 Gouraud 三角形，百万面场景会引入过多渐变资源。 |
| [W3C 关于相邻形状抗锯齿的讨论](https://lists.w3.org/Archives/Public/www-svg/2015Jun/0025.html)、[shape-rendering](https://www.w3.org/TR/SVG2/painting.html#ShapeRenderingProperty)、[隔离组](https://www.w3.org/TR/compositing-1/#isolation)、[裁剪](https://www.w3.org/TR/css-masking-1/#clipping-paths) | 独立抗锯齿的两块面各覆盖半个像素时，逐次合成会留下四分之一背景。多色面先按像素中心给出局部底色，再复用同一份几何做抗锯齿。外轮廓裁剪约束整组。`crispEdges` 属于渲染提示，需要实测阅读器。 |
| Battiato、Greco、Nicotra 的 [Compressed SVG Representation of Raster Images Vectorized by DDT Triangulation](https://diglib.eg.org/server/api/core/bitstreams/0d03d27c-a970-4414-a99e-0f397f7aaacc/content) | 利用相邻三角形共享的几何降低重复量。MathDraw 直接消去同色面方向相反的内部边，保留标准路径和孔洞，省去文中的脚本解码步骤。 |
| Battiato、Puglisi 的 [Rendering Order Optimization for SVGStat Improvement](https://diglib.eg.org/items/68410019-b4bd-4858-9c1c-5193f9818b23) | 画序会改变需要编码的边界。本项目保留真实交叉关系和每个源面的原色，完全遮挡时才省略该面。 |
| Horak 等的 [Comparing Rendering Performance of Common Web Technologies for Large Graphs](https://imld.de/cnt/uploads/Horak-2018-Graph-Performance.pdf)、[On the Compression of SVG Images](https://sander.ginn.it/assets/files/master.pdf) | 分开衡量数据量、交互耗时和输出图像。这里实测本项目的样例和缩放，辅以本应纯黑的局部采样，避免整页相似度掩盖细缝。 |

用 [Scour](https://github.com/scour-project/scour) 0.38.2 对 `14e59df` 输出做过独立试验。参数为 `--set-precision=8 --no-line-breaks --strip-xml-prolog`。下表以字节计。压缩后的文件只用于判断 XML 层的潜力。

| 样例 | 原 SVG | Scour |
| --- | ---: | ---: |
| Chmutov | 8,605,715 | 8,461,107 |
| Blender UV 球 | 4,395,774 | 4,329,705 |
| 球面外翻 s35 | 7,687,135 | 7,432,950 |
| Type 4 轮廓压力图 | 1,188,872 | 1,004,840 |
| Lab 变换对照 | 3,588,722 | 2,059,536 |
| 区域排版 | 770,113 | 348,253 |

Scour 在文字和普通路径上收益明显，在前三个密集网格上只减少约 1.5% 至 3.3%。项目在仍能取得面片画序、字体实例和画笔信息的导出环节完成压缩。

## 实现

1. [共同的覆盖计算](../crates/mathdraw-core/src/scene/order.rs)从前往后查询可能遮挡的源面。一个面被几个前景面合起来盖住时同样可以省去。SVG 保留部分可见面的完整几何和原色。前后关系存在时后方先绘制，互不重叠的同级面按首次出现的颜色组织。
2. [面片导出](../crates/mathdraw-export/src/svg/mesh.rs)将不透明面绕向统一，配对反向共边，沿剩余边闭合。非零绕数保留孔洞。只消去严格共线且位于相邻两点之间的点。多色面用同一套边计算整批裁剪，已提供片集裁剪时直接使用。透明度属于片集或物体时只在对应组上施加一次。
3. [路径编码](../crates/mathdraw-export/src/svg/path.rs)保留网格的百分之一点和细节路径的万分之一点。若整批坐标都有相同的十进制因子，则用局部整数和统一缩放表示。同层同色、内部互不重叠的透明面可共用路径。重叠区逐层绘制，保留实际透射次数。画笔相同的线可以继承同一组属性，虚线相位不同则结束当前组。发丝线的 `vector-effect` 保留在每个元素上。
4. [叠放与文字](../crates/mathdraw-export/src/svg/overlay.rs)沿用同一面片导出入口。连续同色矩形的并集仍是完整矩形时可以消去内部边界。字形以字体摘要、集合索引、可变轴和字形编号为键登记，用原生设计单位保存轮廓。引用各自保留尺寸、位置、颜色和变换。
5. [SMIL 组装](../scripts/lib/showcase_svg.py)为每帧的标识符和引用添加同一前缀，保留原视口和所有路径。已经包含时间轴的十二面体直接使用示例生成的文件。

### 输出精度

`shipoutSvg path defaultSvgSpec box` 保持静态图的网格精度 0.01 pt、细节精度 0.0001 pt 和 RGB8。网格均色在源面上求一次，遮挡切片沿用该值。面片合并会改变共边的抗锯齿结果。路径、字形、画序与透明度仍使用同一导出流程。

需要压缩动画时，Plain 的 `animationSvgSpec` 给出面片坐标误差上限 0.075 pt 和每通道 2 色阶。共用的顶点使用一致坐标，可能改变绕向或使面退化的量化受到约束。阈值约束的是几何和源色，轮廓移动后的像素差可能更大。见[坐标与颜色处理](../crates/mathdraw-export/src/svg/precision.rs)及[原语手册](PRIMITIVES.zh-CN.md)。

## 实测范围与结果

### 单页文件

下表记录不透明面覆盖优化的 116 份固定样本，对照为 `14e59df`。两次均在同一台机器、相同场景和导出配置下生成。球面外翻的透明面与动画另列于下文。下表单位为字节，倍数按总字节相除。分组列出其中三类，完整范围见[逐份清单](../scripts/audits/svg_sizes.tsv)。该清单同时记录路径、引用和图像元素数。

| 范围 | 份数 | 对照 SVG | 当前 SVG | 同名 PDF | SVG 缩减 | 当前 SVG / PDF |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 全部 | 116 | 250,302,126 | 64,521,732 | 34,551,149 | 74.22% | 1.87 |
| 全尺寸压力样例 | 46 | 175,835,912 | 31,575,855 | 21,070,939 | 82.04% | 1.50 |
| 动画单帧 | 10 | 25,048,053 | 15,010,869 | 6,714,114 | 40.07% | 2.24 |
| Lab | 27 | 15,584,981 | 5,867,578 | 2,317,282 | 62.35% | 2.53 |

116 对样本中，113 份 SVG 缩小，三份直接嵌入光栅图像的样本大小不变。SVG 与 PDF 的总字节比由 7.24 降至 1.87。`path` 从 2,717,743 个减至 793,037 个，`use` 从 19 个增至 7,229 个，`image` 仍为 12 个。按文件单独做 gzip 后合计从 45,767,049 降至 18,321,157 字节。对应 PDF 逐份比对内容相同。球面外翻的透明单帧仍需分别绘制面片，`s0` 和 `s7` 的 SVG 约为同页 PDF 的 7.15 和 7.12 倍。

### 本地绘制

机器使用 Intel Core i3-10110U。librsvg 2.63.5 与 Cairo 1.18.6 从内存加载。下表时间单位为毫秒，各项是三次运行的中位数，箭头左侧为对照，右侧为当前结果。

| 文件 | SVG 字节 | 解析 | 首次绘制含解析 | 重绘 |
| --- | ---: | ---: | ---: | ---: |
| `blender_uv_sphere` | 4,395,774 → 349,660 | 211 → 7 | 927 → 97 | 724 → 115 |
| `chmutov_surface_demo` | 8,605,715 → 1,858,492 | 768 → 108 | 2,324 → 674 | 1,530 → 637 |
| `18-cylinder-geodesics` | 4,377,889 → 1,669,172 | 275 → 78 | 678 → 342 | 332 → 235 |
| `20-gyroid-heat-exchanger` | 26,183,150 → 1,831,149 | 3,408 → 44 | 8,167 → 550 | 4,934 → 661 |
| `21-six-hundred-cell` | 2,359,526 → 785,089 | 132 → 30 | 698 → 362 | 703 → 518 |
| `23-halvorsen-attractor` | 5,927,156 → 1,716,924 | 396 → 70 | 1,415 → 538 | 1,135 → 557 |
| `type4_clip_stress_demo` | 1,188,872 → 351,209 | 38 → 11 | 195 → 109 | 178 → 138 |

按各页中位数相加，七页含解析的首次绘制从 14,404 毫秒降到 2,672 毫秒，重绘从 9,535 毫秒降到 2,862 毫秒。测试期间同机有其他构建任务，计时用于判断量级和趋势。

### 浏览器

Chrome 159.0.8154.112 以无头模式打开本地 SVG，使用独立配置目录，关闭 GPU 和网络缓存，禁止外部 HTTP 请求。通过 DevTools 协议交替打开两个版本，各测三次。每轮先打开空白页并回收垃圾。加载事件列从导航计至 `load`。首次截图列从导航计至每点一个像素的 PNG 返回。最后一列单独计量改为每点两个像素至新 PNG 返回。截图包含浏览器绘制、编码和传输开销。表中分别取中位数，单位为毫秒。

| 文件 | 加载事件 | 首次截图完成 | 放大截图 |
| --- | ---: | ---: | ---: |
| `sphere_eversion_sample_s2` | 2,045 → 1,406 | 2,609 → 1,867 | 597 → 527 |
| `sphere_eversion_sample_s35` | 1,315 → 862 | 1,700 → 1,327 | 440 → 469 |
| `blender_uv_sphere` | 593 → 28 | 991 → 120 | 197 → 150 |
| `chmutov_surface_demo` | 1,586 → 331 | 2,137 → 667 | 296 → 203 |
| `core_section_intersection_demo` | 111 → 67 | 257 → 148 | 135 → 135 |
| `core_surface_split_demo` | 89 → 61 | 216 → 144 | 165 → 128 |
| `11_gradient_contours` | 28 → 24 | 71 → 76 | 60 → 76 |
| `09-gouraud-300-2048` | 763 → 89 | 1,135 → 295 | 465 → 289 |
| `18-cylinder-geodesics` | 668 → 212 | 885 → 424 | 135 → 148 |
| `19-borromean-seifert` | 809 → 221 | 1,229 → 618 | 413 → 385 |
| `20-gyroid-heat-exchanger` | 5,556 → 140 | 7,567 → 599 | 1,634 → 758 |
| `21-six-hundred-cell` | 348 → 109 | 708 → 622 | 418 → 784 |
| `23-halvorsen-attractor` | 1,041 → 343 | 1,490 → 899 | 455 → 612 |
| `RegionTypesettingDemo` | 30 → 22 | 98 → 69 | 80 → 84 |
| `type4_clip_stress_demo` | 91 → 47 | 206 → 127 | 126 → 151 |

15 页全部更快触发加载事件，中位数之和从 15,073 降至 3,962 毫秒。14 页更快完成首次截图，合计从 21,299 降至 8,002 毫秒。放大截图合计从 5,616 降至 4,899 毫秒，其中 7 页更快、1 页持平、7 页更慢。六百胞体和 Halvorsen 的放大耗时分别增加 366 和 157 毫秒。浏览器仍要展开引用并对裁剪组绘制两次，缩放成本需要单独衡量。

### 画面与动画

- librsvg 与 resvg 分别以每点一个像素渲染 116 对 SVG，比较整页图像。Chrome 的 15 对样本均成功解析。另用 MuPDF 将 14 页 PDF 以每点六个像素绘制，再用 Lanczos 缩回每点一个像素，作为轮廓和整体颜色的参照。SVG 面内为常色，不能要求与 PDF 逐像素相同。
- Mandelbrot `09-gouraud` 的 300、500、800 三种密度，均以每点 0.5、1、3 个像素检查同一块黑色内域。300 档在最低分辨率下原有 144 个像素漏底，当前九组均为全黑且完全不透明。500 和 800 档与上述 PDF 参照的全页 RGB 通道平均绝对差分别从 12.51、7.35 降到 1.33、1.44，色阶范围为 0 到 255。
- 字形另查基线位置、字体实例、组合附标和右至左排版。[自动化回归](../crates/mathdraw-export/tests/svg_output.rs)覆盖遮挡、绕向、孔洞、源面颜色、透明组、重叠次数、描边、坐标、字形与预算。

#### 球面外翻

对照为相同输入、改用源面均色与同层透明面合并前的导出结果。六张静帧使用静态精度，21 帧展示另用 `animationSvgSpec`。librsvg 从内存解析，初次绘制每点一个像素，重绘每点两个像素。交替测量，预热一次后取三次中位数。单文件 SMIL 的首次绘制和重绘只测默认显示状态，播放另在浏览器中核对。

| 输出 | 字节 | 路径数 | 首次绘制（毫秒） | 重绘（毫秒） |
| --- | ---: | ---: | ---: | ---: |
| 六张静帧合计 | 14,977,385 → 6,352,651 | — | — | — |
| 其中 `s35` | 4,243,637 → 1,859,112 | 101,822 → 15,091 | 1,001.61 → 279.92 | 521.09 → 251.37 |
| [21 帧 SMIL](../assets/animations/sphere-eversion.svg) | 4,613,034 → 2,078,946 | 91,347 → 18,432 | 433.69 → 101.27 | 13.11 → 8.20 |

发布时首页展示为 2,176,301 字节，本次比它小 4.47%。对照同一批输入，21 帧在每点一个像素下的 RGB 通道平均绝对差为 0.592（0 至 255）。Chrome 检查两轮帧序与回绕。[组装测试](../scripts/tests/test_review_svg.py)检查本地引用、帧标识与时间轴。

## 复验

样本清单由 `review` 中同一路径、同一文件主名的 SVG 和 PDF 组成。用 [样例脚本](../scripts/README.md)生成静态样例、Lab 与文字研究、描边校样、全尺寸压力样例以及动画的 sample 关键帧。PDF 与单份 SVG 逐项配对，合订本不参与分母。比较两次构建时，分别保存两棵目录树，目录内的相对路径保持一致。

```sh
python3 -B scripts/audits/benchmark_svg.py --manifest scripts/audits/svg_sizes.tsv --check-grid >target/svg-sizes.tsv
python3 -B scripts/audits/benchmark_svg.py --baseline "$BASELINE" --filter 'chmutov_surface|blender_uv|type4_clip|18-cylinder|20-gyroid|21-six-hundred|23-halvorsen' --repeat 3 >target/svg-times.tsv
```

[测量脚本](../scripts/audits/benchmark_svg.py)只统计字节、节点和本地引用时使用 Python 标准库。像素和耗时检查还需 PyGObject、pycairo 及 librsvg。`--baseline` 读取对照目录，`--root` 默认为 `review`。逐项核对视口、重复 ID 和未定义引用。gzip 使用级别 6，原始 SVG 文件保持未压缩。

`parse_ms` 计时从内存中的字节创建文档。`first_ms` 包含解析和按每点一个像素首次绘制。`redraw_ms` 使用同一文档在每点两个像素的新画布重绘。计时排除文件读取、画布创建和 PNG 写出。两组交替运行，取各自中位数。节点数按 XML 中实际定义统计，阅读器展开 `use` 的开销反映在绘制时间中。
