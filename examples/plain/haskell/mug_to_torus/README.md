# 马克杯与圆环面 · Haskell 三维场景

默认输出 60 fps × 10 秒的完整往返动画，共 600 帧。画布为 960 × 720 pt（含边距 988 × 748 pt）。与 [Rust 路径版](../../../rust/examples/mug_to_torus/README.md)共用形变思路，着色与消隐交给 MathDraw 三维渲染器。

- [MugSurface.hs](MugSurface.hs) 用共享顶点连接杯把和杯壁，求解调和坐标，做两轮 Catmull–Clark 细分。杯底升起、杯腔收拢、曲面展开为圆环，UV 线随同一网格移动。
- [MugToTorus.hs](MugToTorus.hs) 用 `meshUpdateVertices` 复用拓扑。`stackBoxes` 先叠放两道阴影和投影结果，`transformBox` 依次去掉面板边框、用 `makeBands` 生成 16 级亮度带，再用 `transformLines rdoGrid rdoRim` 化简曲线和轮廓。

## 构建

从仓库根目录执行。此长动画单独构建，使用 Lab 自己的 Cabal 工程，不加入普通示例的全量渲染。

```sh
cargo build --release --locked --bin mathdraw --bin mathdraw-daemon
mkdir -p target/mug-haskell-example
(
  cd lab &&
  cabal build lib:mathdraw-lab &&
  cabal exec -- ghc -O2 -threaded -rtsopts -with-rtsopts=-N -Wall -Werror -XHaskell2010 \
    -package mathdraw -package mathdraw-lab -package array -package containers \
    -i../examples/plain/haskell/mug_to_torus -outputdir ../target/mug-haskell-example \
    ../examples/plain/haskell/mug_to_torus/MugToTorus.hs -o ../target/mug-haskell-example/mug
)
```

## 导出

在仓库根目录运行 `target/release/mathdraw daemon`。在另一个终端从同一目录执行以下命令。如果自定义了 `MATHDRAW_SOCKET`，两个终端使用相同的值。

```sh
export MATHDRAW_BIN="$PWD/target/release/mathdraw"
target/mug-haskell-example/mug
```

每次运行生成同名的 `.mdva` 和自包含 `.html` 文件，已有同名产物会被覆盖。`sample` 模式额外导出第 0 帧的 `sample_frame0.pdf` 与 `sample_frame0.svg` 用于三后端一致性核验。

| 命令参数 | 帧率 × 时长 | 帧数 | 管线模式 | 输出路径（省略扩展名） |
| --- | --- | ---: | --- | --- |
| 无参数 | 60 fps × 10 s | 600 | 分层 RDO（`stackBoxes` + `transformBox` + `GOP=60`） | `review/mdva-mug-60fps/mug` |
| `full` | 60 fps × 20 s | 1200 | 分层 RDO（`stackBoxes` + `transformBox` + `GOP=60`） | `review/mug-haskell/full` |
| `raw` | 60 fps × 20 s | 1200 | 原始 Gouraud 面片（半点坐标 + `GOP=60`） | `review/mug-haskell/raw` |
| `compact` | 30 fps × 10 s | 300 | 分层 RDO（`stackBoxes` + `transformBox` + `GOP=60`） | `review/mug-haskell/compact` |
| `sample` | 1 fps × 20 s | 20 | 分层 RDO + 第 0 帧 PDF/SVG 静态导出 | `review/mug-haskell/sample` |

各档都按 `t = k / 帧数` 取样，末尾不重复首帧。默认档直接计算 `full` 的第 0、2、…、1198 帧，保留 60 fps，同一个循环用时减半。

20 帧样片的 Haskell MDVA 为 145,983 字节，HTML 为 219,637 字节。同次 Rust 输出为 77,677 和 141,573 字节。MDVA 比 1.8 倍参考线多 6,165 字节，已接受。两端的绘图区、页边距与效果差异见[性能记录](../../../../docs/ARCHITECTURE.md#性能基线)。
