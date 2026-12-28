# 测量记录与复验方法

[调研结论](README.md) · [源码与论文](SOURCES.md) · [原始数据](data/)

## 测试环境

2026-12-28，Linux x86-64，Intel Core i3-10110U。MuPDF 1.28.7，PDFium 153.0.7999.0（pypdfium2 5.13.0），Poppler 26.12.0 的 `pdftoppm`，Ghostscript 10.08.1，qpdf 12.4.3。Python 3.12.14、NumPy 2.3.5、Pillow 12.3.0 用于四个引擎的图像比较。计时按样例串行执行，奇数轮正序、偶数轮逆序，结果取各列中位数。保留全部原始记录，包括耗时较长的轮次。

### 样本身份

- `release` 取自 119 页发布版合册，文件大小 49,834,432 字节，SHA-256 为 `9aa5d357a086437b7c0df6cc89df5a0b7d1d838a3cd4cb0903afbeb1871a3bf0`。`s2`、`s35`、`s375` 分别抽第 115、116、117 页。使用 qpdf 的空文档作为目标，避免在单页里保留整册目录。
- `parent` 是 `a71982a` 留存的球面外翻单页，`current` 是 `1fb2e76` 验收时的原始单页。当前合册的对应页是 128、129、130。这里直接读单页，避开合册字体、书签与页树的影响。
- `before` 为压力样例平滑前的归档。编号 18、19、21、23 的字节数与[项目基线](../../scripts/audits/type4_sizes.tsv)一致。`18` 圆柱示例后续还改过背景，前后比较包含示例差异。实际样例用于定位工作量，只有下面两份菱形 PDF 控制了单一变量。
- [`streams.tsv`](data/streams.tsv) 记录 15 份输入的 SHA-256。`mesh_bytes` 累加所有 Type 4 流在磁盘上的 `/Length`，`other_stream_bytes` 累加其他流长度。`remaining_bytes` 是文件长度扣除两者的余数。压缩后的文件结构不能直接代表阅读器处理量。

## 两个阅读器的实页数据

每个单元格按“基准 → `1fb2e76`”排列。时间单位为毫秒。前三行与发布版比较，后四行与压力样例平滑前比较。`tri_pages` 取自 MuPDF 的几何遍历。数据来源为 [MuPDF 五轮计时](data/timings.tsv) 和 [PDFium 五轮计时](data/pdfium.tsv)。

| 样例 | `tri_pages` | MuPDF 988 px | MuPDF 1,976 px | PDFium 988 px | PDFium 1,976 px |
| --- | ---: | ---: | ---: | ---: | ---: |
| `s2` | 0.30 → 13.31 | 234.30 → 292.40 | 379.96 → 616.45 | 107.79 → 509.92 | 136.05 → 962.77 |
| `s35` | 0.83 → 14.40 | 237.31 → 250.00 | 410.49 → 584.97 | 115.48 → 317.41 | 159.48 → 707.81 |
| `s375` | 0.72 → 6.71 | 107.64 → 136.47 | 221.69 → 310.87 | 50.54 → 164.86 | 89.24 → 383.20 |
| `18` | 0.30 → 0.89 | 68.81 → 61.32 | 120.10 → 112.88 | 35.45 → 55.05 | 63.15 → 111.97 |
| `19` | 1.16 → 7.70 | 137.53 → 228.61 | 193.67 → 469.53 | 138.08 → 248.07 | 433.79 → 728.05 |
| `21` | 1.40 → 20.00 | 72.67 → 305.76 | 136.61 → 822.82 | 62.08 → 400.92 | 125.43 → 1,072.31 |
| `23` | 0.78 → 8.94 | 111.75 → 233.68 | 158.79 → 519.87 | 58.78 → 231.44 | 103.46 → 535.69 |

`18` 说明两个阅读器可能给出相反的性能变化。`21` 在两者上都有明显开销，值得和 `s35` 一起作为实页对照。两种接口做的准备工作不同，只在同一列内比较。以上不包含 Zathura 或 Chrome 界面调度、滚动分块和显示缓存。

### MuPDF 计时和面积

[`profile.c`](profile.c) 对同一页建立一次显示列表。每个宽度先经过转发设备绘制，再在同一上下文中直接绘制。两份 RGB 缓冲按行逐字节核对，有差异直接退出。最后用只观察着色的设备再次遍历，独立统计三角形。真实文件五轮共 150 组宽度对照，菱形 PDF 九轮共 36 组，探针开关前后的 RGB 均相同。

| 列 | 定义 |
| --- | --- |
| `list_ms` | 从已加载的页建立显示列表。两个宽度共享一次测量，不能重复相加。 |
| `play_ms`、`plain_ms` | 前者为带探针的绘制，后者为正常绘制。均从执行显示列表开始，含关闭设备，不含清屏和分配输出位图。报告中整页重绘用后者。 |
| `shade_ms`、`clip_ms`、`pop_ms` | 向实际绘制设备转发着色、路径裁剪、退出裁剪的耗时。报告先逐轮加 `clip_ms + pop_ms` 再取中位数。 |
| `group_ms` | 进入和结束组的调用时间之和，组内实际着色单列。`groups` 包括阅读器建立的组，例如 `s35` 文件中有 28 个透明 Form，设备收到 29 次开始组调用。 |
| `shades`、`clips`、`triangles` | 实际收到的着色与路径裁剪调用，以及对非空矩形内的着色调用逐流解出的三角形个数。数量包含其后可能被矩形裁掉的三角形。 |
| `box_pages` | 对每次着色，取页面、`fz_device_current_scissor` 与 `fz_bound_shade` 的交矩形。各矩形面积之和除以页面面积。 |
| `tri_pages` | 调用 `fz_process_shade`，把每个三角形按该矩形的四边依次裁剪，取剩余多边形面积。各面积之和除以页面面积，重叠照计。 |

当前裁剪的公开矩形不包含逐像素掩模的形状。`tri_pages` 大于 `box_pages` 表示有多重覆盖，小于它表示框内存在未铺满的面积。相等也不能排除同时存在空白和重叠。计算使用变换后的连续坐标，取整、颜色转换、缓存和边界像素都影响最终开销。

[`readers.py`](readers.py) 单独用 PDFium 记录打开文档、加载第一页并取宽度的时间，再对同一页对象依次调用 `render`，目标宽度为 988、1,976、988。表中取第一次 988 和放大一列。MuPDF 和 PDFium 都复用已经加载的页，首屏端到端比较应另用[项目现有的计时工具](../../scripts/audits/benchmark_pdf.c)。

## 从仓库根目录复验

下列命令在同一个 Bash 会话里顺序执行，输出写到 `target/`。只验证菱形实验时不需要 `review/`、发布版合册或历史编译产物。C 工具需要 MuPDF 开发文件和动态链接库。`measure.py` 和 `masks.py` 仅用 Python 标准库及 qpdf。四引擎对照另需带 pypdfium2、NumPy、Pillow 的 Python 及 `pdftoppm`、`gs`。如这些包在单独环境中，可预先将 `PDFIUM_PYTHON` 设为该解释器的路径。

```bash
set -eu
R=smooth_Type4_outline/research
D=target/type4-research-check
P=${PDFIUM_PYTHON:-python3}
mkdir -p "$D"
cc -std=c11 -Wall -Wextra -Werror -O2 "$R/profile.c" -lmupdf -lm -o "$D/profile"
cc -std=c11 -O2 smooth_Type4_outline/render.c -lmupdf -o "$D/render"
"$D/render"

python3 -B "$R/islands.py" "$D/pair"
qpdf --check "$D/pair/local.pdf"
qpdf --check "$D/pair/spread.pdf"
python3 -B "$R/measure.py" --probe "$D/profile" --out "$D/control" --rounds 9 \
  local="$D/pair/local.pdf" spread="$D/pair/spread.pdf"
"$P" -B "$R/readers.py" --render "$D/render" --pair "$D/pair" --out "$D/readers"
```

[`islands.py`](islands.py) 用 qpdf 从 JSON 构造独立 PDF，关闭流压缩，避免路径顺序改变压缩率。页面为 988 × 748 pt。列、行间距分别为 120、90 pt，菱形宽 56 pt、高 46 pt。分散组跨四个间距，相邻组跨一个间距。16 组的包围框面积之和分别为 `16 × 536 × 406` 和 `16 × 176 × 136` 平方点。两份都只有一个页面，16 个独立的着色资源各用一次。

- [样本字节数与摘要](data/pair-streams.tsv) · [MuPDF 计时](data/pair-timings.tsv) · [PDFium 计时](data/pdfium.tsv)
- [像素差](data/pixels.tsv) 记录每个引擎在同一倍率下两张图之间的最大绝对通道差、非零差异像素数和差异大于 1 的像素数。没有跨引擎逐像素相减。各引擎取整后的宽高也在表内。

### 复测真实样例

以下命令复现 `1fb2e76` 的调查口径。先在独立检出中按该提交生成 `review/`。用本次验收版本生成同样的单页，也可测量可见范围合批后的数据。当前五轮 `s35` 和整册体积见[性能记录](../../docs/ARCHITECTURE.md#性能基线)。

以下路径对应本机保留的发布版及历史样本。`review/` 不入库。其他环境可以只传现有文件，删除缺失的样本参数即可。重新导出后请先核对文件摘要，避免拿不同版本的画面解释时间差。

```bash
book="$HOME/DISK_EXT/Downloads/mathdraw_demos.pdf"
qpdf --empty --deterministic-id --pages "$book" 115 -- "$D/s2.pdf"
qpdf --empty --deterministic-id --pages "$book" 116 -- "$D/s35.pdf"
qpdf --empty --deterministic-id --pages "$book" 117 -- "$D/s375.pdf"

ev=review/animations/sample/sphere-eversion/sphere_eversion_sample
pages=(
  "s35-release=$D/s35.pdf"
  "s35-parent=review/pdf-render/verified/sphere_eversion_sample_s35.pdf"
  "s35-current=${ev}_s35.pdf"
  "s2-release=$D/s2.pdf" "s2-current=${ev}_s2.pdf"
  "s375-release=$D/s375.pdf" "s375-current=${ev}_s375.pdf"
)
for file in review/stress/full/{18,19,21,23}-*.pdf; do
  name=$(basename "$file")
  id=${name%%-*}
  pages+=("$id-before=review/visibility/baseline-stress/$name" "$id-current=$file")
done
python3 -B "$R/measure.py" --probe "$D/profile" --out "$D/pages" "${pages[@]}"
"$P" -B "$R/readers.py" --render "$D/render" --pair "$D/pair" --out "$D/all-readers" "${pages[@]}"
python3 -B "$R/masks.py" "$ev"_{s2,s35,s375}.pdf review/stress/full/{18,19,21,23}-*.pdf > "$D/masks.tsv"
```

### 面积估算与文件大小

[`masks.py`](masks.py) 匹配示例单页中 `1/2048 pt` 网格上的 `W* n` 路径。裁剪后可以直接执行 `sh`，也可以通过 `Do` 调用含着色资源的 Form。后一种结构将外轮廓计入整层的第一条着色。对照流数不一致会报错。它只分析本次列出的原始单页，不能用于任意 PDF、重复调用的 Form 或未知的坐标变换。

- `base` 对应整层第一个渐变沿用的外轮廓，纳入面积分母并保持原状。`empty` 统计输出为零矩形的空裁剪。`local` 是其余非空局部掩模。
- 对每个掩模，沿两个轴分别按环包围框的最小坐标排序，求前缀与后缀包围框。如果两框之间有正间隙，计算原框面积减去两框面积的和。每个掩模最多计入一次，取最大的正节省量。整页总节省量除以 `box_pt2` 就得到 [`saved_pct`](data/masks.tsv)。
- `cuts_8pt` 与 `saved_pct_8pt` 仅保留间隙至少 8 pt 的候选。`best50_pct_8pt` 仅统计其中贡献最大的前 50 个，供观察收益集中程度。均未写入内核。真实拆分还要检验同一源面能否只写一次、颜色场重建、共享底色、透明顺序和 PDF 字节净增量。
- 直接读路径得到的 `box_pt2` 未扣掉外层裁剪。与 MuPDF 设备的 `box_pages` 定义不同。两个指标都无法直接换算成耗时。

[重打包对照](data/repack.tsv) 只比较字节，不把重写文件当成已通过视觉验收的输出。可用下列命令复查。

```bash
for file in "${ev}_s35.pdf" review/stress/full/{19,21,23}-*.pdf; do
  qpdf --object-streams=generate "$file" "$D/objects.pdf"
  qpdf --object-streams=generate --recompress-flate --compression-level=9 "$file" "$D/flate.pdf"
  qpdf --linearize "$file" "$D/linear.pdf"
  wc -c "$file" "$D/objects.pdf" "$D/flate.pdf" "$D/linear.pdf"
done
```
