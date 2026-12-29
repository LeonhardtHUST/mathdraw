# transformBox 的设计与验收

`transformBox :: BoxTransform -> Box2D -> Draw Box2D` 在投影完成后改写绘制内容，保留布局、原图和现有遮挡关系。[原语签名与单位](PRIMITIVES.zh-CN.md) · [架构与性能](ARCHITECTURE.md#性能基线) · [Sketch 评审](mathdraw-sketch-next-steps-review.md)

## 一次投影如何定位一笔

[有序绘制数据](../crates/mathdraw-core/src/scene/paint.rs)在消隐前记录节点序号。空曲线和重复实例都占位置。`atPanel` 和 `atStack` 区分排版与叠放路径，`fromNode` 和 `atChild` 定位输入及其子项。索引从 0 开始。`roles` 表示原始用途，`formIs` 匹配当前几何形式。显隐笔与合成位置分别保留。同一源面的色带仍可按原来的节点选择。

`mempty` 保持原图。`p <> q` 先执行 `p`，再让 `q` 查看当前结果。每步只处理进入该步时命中的内容。以下例子选取第二个排版位置中，输入序号为 0 的曲线的可见笔迹。

```haskell
import qualified MathDraw.Core as C

firstCurve :: C.BoxTransform
firstCurve = C.keepOnly (C.allOf
  [ C.atPanel [1], C.fromNode (C.CurveAt 0), C.visiblePen
  , C.roles [C.CurveRole], C.formIs C.StrokeForm ])
```

## 几何和笔法

- [选择和变换](../crates/mathdraw-export/src/transform/program.rs)按原画序操作。`keepOnly` 可分别选取填充和描边。`makeBands` 与 `makeContours` 只处理原生网格。标量主方向的解释方差不足时显式报错。路径简化在量化后检查拟合误差。
- [Haskell 回调](../haskell/src/MathDraw/Core/Transform.hs)只收到选中的路径或色带。`Keep` 保持原项，`Replace []` 删除该项，`Replace paths` 在原位置依次画回。裁剪、透明分组和笔的显隐语义由父级保留。端点类型、弧长与虚线相位使接续笔画保持一致。局部裁剪约束加粗、端帽及扰动后的墨迹。
- [Lab](../lab/src/MathDraw/Lab/Sketch.hs) 定义 `sketchPen` 和 `hatchShadow`。明暗色带按实际区域分区，外环和孔共同参与排线。线稿按用途选择，纯描边集合排除三维 `MarkerRole`。二维 `mapArrow` 的箭头尖是实心标注，`sketchEuclid` 保留其几何和颜色。

## 执行与失败

Core RPC v14 的 [TransformBox](../crates/mathdraw-daemon/src/dispatch/transform.rs) 使用 `Start` 提交布局与操作。选中的回调批次由 `Items` 给出，`Resume` 核对令牌、步骤和项编号。`Done` 发布完整结果。裸三角形、字形素材和位图留在守护进程中。源盒和未改动的资源可复用。

`withTransformBudget` 以字节为单位，与守护进程 `--max-transform-mb` 的上限取最小值，默认 512 MiB。超限报告 `TRANSFORM_BUDGET_EXCEEDED`。回调失败、非法改写或超限均不发布部分结果。投影视图和资源缓存各有独立预算。

## 六组示例

[六页示例源码](../lab/demos/BoxTransformShowcase.hs) 与 [动画入口](../lab/demos/BoxTransformAnimation.hs) 共用场景。PDF 和 SVG 位于 `review/lab/`。维护者已审阅 `review/transform_box_six.pdf`。合订本各页由 `review/mathdraw_demos.index.tsv` 定位。

| 页 | 文件主名 | 检查内容 |
| ---: | --- | --- |
| 118 | `29a_box_transform_lines` | 按来源提取空间曲线、轮廓和网格。隐藏笔保留相位，省略的区间保持空白。 |
| 119 | `29b_box_transform_rdo` | 简化笔迹，对照量化后 0.25 pt 几何误差及端点。 |
| 120 | `29c_box_transform_wash` | 只替换可见轮廓和空间曲线。核对原色、玻璃前后的画序与未选中的笔。 |
| 121 | `29d_box_transform_sketch` | 对照先手绘与先简化。检查固定种子、接续、遮挡和虚线。 |
| 122 | `29e_box_transform_hatch` | 暗两级分别交叉排线和单向排线，亮两级留白。检查环孔及岛间空白。 |
| 123 | `29f_box_transform_animation` | 逐帧比较同一投影的原图与分带简化结果。静帧取第 0、5、15 帧。 |

同一视角序列 20 帧、10 fps、402 × 250 pt。MDVA 由 182,859 降到 47,450 字节，含播放器的 HTML 由 261,793 降到 107,040 字节。样片在 `review/animations/sample/box-transform/`。单次运行对照与变换用时分别为 1.21、1.53 秒，客户端峰值常驻内存分别为 30,960、32,884 KiB，不含守护进程。

## 如何复验

```sh
python3 -B scripts/verify_all.py
python3 -B lab/scripts/check_lab.py --all
python3 -B scripts/check_hygiene.py
```

- [Rust 回归](../crates/mathdraw-export/tests/box_program.rs) 检查原画序、共享资源、透明度、改写次序和遮挡边界。[Haskell 回归](../haskell/test/TransformSpec.hs) 检查位置、协议、错误退出及源盒复用。
- [Lab 回归](../lab/test/Regressions.hs) 核对裁剪、孔洞、长区域和箭头标记。[跨格式取样](../scripts/audits/check_transform_ink.py) 读取 Lab 测试保存在 `MATHDRAW_LAB_ARTIFACTS` 中的四帧 PDF、SVG 和 HTML。
- [SVG 测量](SVG.md#球面外翻) 分别列出静态精度和动画误差。全尺寸压力图 09 的缓存占用及马克杯 20 帧样片的体积余量见[回归与性能记录](ARCHITECTURE.md#回归与性能记录)。[区域与连写文字](mathdraw-sketch-next-steps-plan.md) 是独立的 Lab 工作。
