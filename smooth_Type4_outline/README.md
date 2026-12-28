# PDF Type 4 渐变轮廓、体积与重绘

本目录收录[问题截图](reference/)、[研究资料](research/README.md)、[相关开源项目和论文](research/SOURCES.md)及[可重复的测量方法](research/MEASUREMENTS.md)。正式导出规则见[架构手册](../docs/ARCHITECTURE.md#pdf-和-svg-合成)。以下路径相对于仓库根目录。同名示例在合订本中收录 Plain 版，Core 四图单独导出留作对照。

## 当前样本

维护者已逐页验收 `review/mathdraw_demos.pdf`。全册 132 页，101 个书签，文件大小 41,812,395 字节。三联图在第 8 页，圆柱在第 82 页，Halvorsen 在第 87 页，球面外翻 `s35` 在第 129 页。

| 示例 | PDF 路径 | 字节 | Type 4 流 |
| --- | --- | ---: | ---: |
| [CylinderGeodesicsDemo](../examples/plain/stress/CylinderGeodesicsDemo.hs) | `review/stress/full/18-cylinder-geodesics.pdf` | 493,286 | 10 |
| [ChmutovSurfaceDemo](../examples/plain/haskell/ChmutovSurfaceDemo.hs) | `review/chmutov_surface_demo.pdf` | 515,705 | 34 |
| [Plain Type4ClipStressDemo](../examples/plain/haskell/Type4ClipStressDemo.hs) | `review/type4_clip_stress_demo.pdf` | 119,713 | 18 |
| [Core Type4ClipStressDemo](../examples/core/haskell/Type4ClipStressDemo.hs) | `review/visibility/type4/core_type4_clip_stress_demo.pdf` | 181,266 | 18 |
| [BlenderUvSphereDemo](../examples/plain/haskell/BlenderUvSphereDemo.hs) | `review/blender_uv_sphere.pdf` | 223,363 | 11 |
| [HalvorsenAttractorDemo](../examples/plain/stress/HalvorsenAttractorDemo.hs) | `review/stress/full/23-halvorsen-attractor.pdf` | 1,102,999 | 54 |
| 球面外翻 `s35` | `review/animations/sample/sphere-eversion/sphere_eversion_sample_s35.pdf` | 2,036,440 | 848 |

这些单页中每个渐变流执行一次，均无图像对象。原始回归输入见 [before](before/)，人工验收时的对照页见 [t64all](t64all/) 和 [after](after/)。

## 为什么单流会有锯齿

MuPDF 在这些样例中会对矢量裁剪路径做覆盖率抗锯齿。多个面共用一个 Type 4 流时，流内部的颜色跳变没有对应的裁剪边。圆管挡住后方圆管、孔前缘遮住远壁时，这些边都位于整体外轮廓内。近缘和远壁还可能同属于正面。锥底与侧壁则可能只有共边，投影重叠面积为零。只看对象、正反面或投影重叠面积，都会漏掉其中一类。

把每个三角形独立裁剪又会让相邻面在同一像素分别混入背景。即使两侧覆盖率都为一半，依次合成后仍有四分之一背景透出。狭缝、尖角处若仅按顶点找最近颜色，其他表面的深色也会沿着边插值进高光。

## 统一实现

1. [求出可见范围](../crates/mathdraw-core/src/scene/order.rs)。不透明表面先构成连续底面，透明面只在它前方合成。按可见片段记录源面，遮挡把一块渐变切成几块也只需要存一份源面。
2. [确定色区和画序](../crates/mathdraw-core/src/visibility/shading_regions.rs)。比较共边重合区间两端的 RGB，分开会互相覆盖或沿共边跳色的区域。先固定底色和相邻色区的顺序，再用可见片段的包围框决定哪些区域一起画。远离的色块可以分开着色，避免阅读器处理大片空白。
3. [确定覆盖](../crates/mathdraw-core/src/visibility/paint_coverage.rs)。相接的长边与短边共享分段点。先画的颜色延伸到后画的一侧，后画的颜色决定共边的抗锯齿。整层外轮廓和孔洞只裁剪一次。
4. [补全取色区域](../crates/mathdraw-core/src/visibility/shading_domain.rs)。每个色区用轮廓边和面板四角做约束三角剖分。单边接触且颜色沿法向变化平缓时沿用三个顶点。窄缝、陡变和多条轮廓边相接处按角平分线分区，让每一侧保留自己的颜色。
5. [写出网格](../crates/mathdraw-export/src/pdf/mesh_shading.rs)。补色面和真实面共用坐标量化。若三个量化位置都相同，真实面能完整替代补色面。先写余下的补色面，再写真实面。多色层的外轮廓约束一次 Form 调用，透明度在组外统一施加。[直接导出](../crates/mathdraw-export/src/pdf/mod.rs) 与[叠放原始网格](../crates/mathdraw-export/src/pdf/overlay.rs) 共用这些规则。

## 缺陷对照

[原始标注截图](reference/) 保留了维护者指出的位置。下列局部图由同一版 MuPDF 直接渲染，点击查看原尺寸。

| 部位 | 问题样本 | 人工验收对照 |
| --- | --- | --- |
| 圆管浅斜交界 | [原版](evidence/tubes-before.png) · [v21](evidence/negative/v21-tubes.png) | [圆管](evidence/tubes.png) |
| 竖管接头裂口 | [v25](evidence/negative/v25-joints.png) | [接头](evidence/joints.png) |
| 两处高光暗点 | [v26](evidence/negative/v26-tubes.png) | [高光](evidence/tubes.png) |
| 紫球外侧虚线 | [t54](evidence/negative/t54-sphere.png) | [球面](evidence/sphere.png) |
| Chmutov 中图孔缘和短线 | [原版](evidence/middle-before.png) · [早期修复](evidence/negative/provisional_after-middle_rim.png) | [中图](evidence/middle.png) · [孔缘](evidence/middle_rim.png) |
| Chmutov 最右图右孔 | [中间版本](evidence/negative/t56-right.png) | [右图](evidence/right.png) · [顶部](evidence/right_top.png) · [侧缘](evidence/right_edge.png) |
| Core 右下锥底及邻锥交界 | [v26](evidence/negative/v26-cap.png) | [锥底](evidence/cap.png) · [接触处](evidence/contact.png) · [全组](evidence/cones.png) |

## 复验

```sh
python3 -B scripts/assemble_review.py --run --strict --full --animations sample
python3 -B scripts/audits/check_type4.py
python3 -B scripts/audits/check_stage_b.py
cargo test --locked -p mathdraw-core -p mathdraw-export --test gouraud_outline --test export_regression --test pdf_shading_b
```

合订本位于 `review/mathdraw_demos.pdf`。逐页索引为 `review/mathdraw_demos.index.tsv`。[实页检查](../scripts/audits/check_type4.py) 生成 `target/visibility-audit/type4/report.json` 与 `size-report.tsv`。表中同时列出字节差和百分比，便于判断小文件的实际增量。

- 圆管、Chmutov 孔缘和锥底用原始网格的 6×6 子采样均值作参照，边缘 RGB 平均绝对误差分别从 16.248、33.796、9.003 降到 6.527、6.271、4.586。
- Costa、Hopf、Boy 在 0.125 到 4 px/pt 的十档倍率下，将全部颜色置黑后与直接填黑外轮廓逐像素比较。另用原色检查局部异常亮点。
- [接缝与遮挡检查](../scripts/audits/check_stage_b.py) 覆盖 MuPDF、Poppler 和 Ghostscript。[阅读器工作量与体积拆分](../docs/PDF_TYPE4.md) 说明裁剪框、流数和重绘速度分别怎样测量。
