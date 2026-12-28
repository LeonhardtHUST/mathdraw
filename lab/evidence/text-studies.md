# 文字排版与字形几何

从仓库根目录执行。以下命令使用独立的 Lab 工程，运行与当前客户端配套的 daemon 时，可以用 `MATHDRAW_SOCKET` 指定其套接字。

```sh
lab/scripts/mathdraw-lab lab/demos/TypographyDemo.hs --both -o lab/out/type.pdf
lab/scripts/mathdraw-lab lab/demos/RegionTypesettingDemo.hs --both -o lab/out/regions.pdf
```

- [TypographyDemo](../demos/TypographyDemo.hs) 的曲线基线按弧长放字，字重和宽度对照页左列为墨迹框与基线、中列为轮廓、右列为局部放大。末行比较挤出与柱面映射。输出为 `lab/out/type.pdf` 和 `lab/out/type.svg`。
- [RegionTypesettingDemo](../demos/RegionTypesettingDemo.hs) 在同一 B 上比较视觉裁剪、区域交集与完整小字排列。下方分别是含孔多岛分栏和固定种子的字形填充。输出为 `lab/out/regions.pdf` 和 `lab/out/regions.svg`。

## 独立复验

```sh
cargo build --release --locked -p mathdraw-daemon
python3 -B lab/scripts/check_text_studies.py
```

[复验脚本](../scripts/check_text_studies.py) 启动独立服务，通过 [TextStudies.hs](../scripts/TextStudies.hs) 生成三份作品、一份字形定位对照及其报告。完整输出位于 `target/text-audit/after/lab/`，配对的 PDF 和 SVG 复制到 `review/text/`。三份作品均可单独传给 Lab Runner。

| 入口 | 检查内容 |
| --- | --- |
| [TypographyDemo](../demos/TypographyDemo.hs) | 曲线排字检查零长段、短路径、反向切线和组合附标。字形几何检查两个内孔，另绘制变轴、挤出和柱面映射。 |
| [RegionTypesettingDemo](../demos/RegionTypesettingDemo.hs) | 比较视觉裁剪、真实交集和完整小字排列，检查含孔区域、多岛分栏与字形填充。 |
| [BidiParagraphDemo](../demos/BidiParagraphDemo.hs) | 以中、英、阿拉伯文混排检查书写方向、字体实例及字形定位。 |
| [PositionedProof](../scripts/PositionedProof.hs) | 原生文字、曲线与外部定位使用相同基线，第二行展示面板复用、剪切和透视公告牌。检查五个语义贴印共用一个字体子集，轮廓版 PDF 不含字体。 |

SVG 在同一页内复用字形定义。核对位置时按引用的局部矩阵还原字形起点。[输出结构与复验](../../docs/SVG.md)

[行带算法](../demos/TextBands.hs)按顶点高度划分带内区间，对每条线性边取两端的保守交集，按从上到下、从左到右的顺序消耗词。仅支持本例中以单个空格分隔的单向文本，确定断点后重塑最终片段。区间左右各留 1 bp，每片段最多尝试 32 个词。空行继续，行数有限。填充用包围盒初筛、区域差集检查越界、正面积交集检查冲突，允许边界接触。曲线检查按 12 步离散，间距独立设置。容器由 regionFromAsset 默认精度生成。布尔和曲面结果只保留几何。

[公式后端和回退对照](formula-backends.md) · [文字导出复验入口](../../scripts/audits/check_text_exports.py)
