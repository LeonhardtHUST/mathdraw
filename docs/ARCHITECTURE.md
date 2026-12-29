# MathDraw 架构与开发手册

MathDraw 面向数学与工程出版。Haskell2010 EDSL 负责采样、组合与物理排版，Rust 守护进程负责即时求值、几何缓存和渲染，独立 CAS 进程为数值求解提供符号辅助。支持矢量 PDF、SVG、二进制 glTF（GLB）及 MDVA 矢量动画和离线 HTML 播放器。PDF 和 SVG 将已导入的位图按图像保留。

微核原语签名见[中文原语手册](PRIMITIVES.zh-CN.md)或[英文原语手册](PRIMITIVES.md)。通用格式库见 [Plain 中文手册](PLAIN.zh-CN.md)或 [Plain 英文手册](PLAIN.md)。外部 CAS 实现的线协议见 [CAS_ADAPTER.md](CAS_ADAPTER.md)。开发约束与架构改动规则见 [AGENTS.md](../AGENTS.md)。

## 系统边界

```mermaid
flowchart LR
    H["Haskell EDSL · 严格采样与排版"] <-->|"Unix Socket · MessagePack (Protocol v14)"| D["mathdraw-daemon · 会话与缓存"]
    D <-->|"受管子进程"| G["mathdraw-cas-worker · Giac"]
    D <-->|"JSON Lines v2"| C["可选外部 CAS"]
    D --> F["按需调用的 LaTeX 或 Typst"]
    D --> R["mathdraw-core · 几何与可见性"]
    R --> E["mathdraw-export · PDF / SVG / GLB"]
```

| 组件 | 职责 |
| --- | --- |
| [haskell/](../haskell) | 维持纯 Haskell2010（零 `LANGUAGE` 扩展）。使用具体的 `Double` 坐标类型与 `Dual` 一阶前向自动微分严格采样。公开微核门面 `MathDraw.Core`、`MathDraw.Core.Tuning`、`MathDraw.Core.Dual` 以及单文件通用格式库 `MathDraw.Plain`；类型、布局、编码、会话、算子、场景留在内部模块。 |
| [mathdraw-core](../crates/mathdraw-core) | 按 geometry、primitives、operations、visibility、mapping 和 scene 划分。维护几何、映射、容差和画序，网格投影与着色集中在 `scene/mesh.rs`。 |
| [mathdraw-daemon](../crates/mathdraw-daemon) | 管理 Unix Socket、内容缓存、会话与句柄，分派运算、布局与导出。统一 CLI `mathdraw` 也由该 crate 提供。 |
| [mathdraw-export](../crates/mathdraw-export) | PDF 和 SVG 消费相同的有序二维绘制内容，分别写原生路径、裁剪、图像和透明组。GLB 从三维场景导出网格，采用独立路径。 |
| [mathdraw-cas-worker](../crates/mathdraw-cas-worker) | 托管 Giac，处理受限的符号请求。进程隔离规避把 Giac 或其他 C/C++ 求解器及其 GMP 全局状态引入 GHCi 或 Rust 渲染进程。 |

核心维持少量正交原语（详见[原语与协议清单](PRIMITIVES.zh-CN.md)），上层领域组合与语法糖留给纯 Haskell 扩展库。成熟库承担通用工作，包括 Parry 空间查询、Manifold 实体布尔、`i_overlay` 二维裁剪、`earcutr` 三角化、`usvg` 和 `hayro-svg` 导入、`ttf-parser` 字形轮廓与 `pdf-writer` 编码。微核规模以职责边界和源码规范约束。

> **位图与视频导出边界声明**：MathDraw 的核心定位是矢量出版图形（PDF/SVG）与矢量动画（MDVA v1.1）。**MathDraw 不会专门改进或增加位图（视频）导出接口与性能**；仓库中涉及逐帧位图或外部视频编码的压力示例仅作为 MathDraw 能力边界的探索产物保留。

### 即时 RPC 与会话

数值闭包在 Haskell 中严格采样，所有重算子在 `Draw` 中立即发送请求并返回不可变句柄（`Mesh3D`、`Asset2D`、`Wrapped3D`、`Box2D`）、数值或结构化错误。派生缓存键由操作类型、输入内容哈希和参数哈希组成。

`runMathDraw` 管理 Unix 套接字，连接开始时校验 Core RPC v14。`withScope` 成功退出后可以把明确选取的资源交给直接父作用域，未交接的局部引用失效。面板、网格和素材共用规则，daemon 区分对外资源引用与缓存数据身份。默认 512 MiB 的 LRU 由 `--max-cache-mb` 配置。缓存命中可生成新的有效引用，同一数据留在缓存也不会恢复已过期的引用。协议及 Haskell 签名见[原语参考](PRIMITIVES.zh-CN.md)。

[网格](../crates/mathdraw-core/src/geometry/mesh.rs) 将顶点、三角索引、来源、拓扑与边信息放入 `Arc<MeshGeometry>`。每个 `TriMesh3D` 独立持有可选顶点色。直接赋色与标量色图共享几何，写几何时由 `Arc::make_mut` 分离仍有其他持有者的缓冲区。

[资源缓存](../crates/mathdraw-daemon/src/cache.rs) 按向量容量计算已保留的缓冲区。几何、曲面实例、曲面定义和采样网格分别以各自的 `Arc` 分配地址去重，最后一个缓存条目释放时扣除。格点逆映射会把索引留在 `GridSurface` 内，因此提前预留。求交时临时构造的 BVH 随调用释放，不计入常驻缓存。着色面板按新增占用检查额度，逐出可回收条目后仍不足则返回 `CACHE_BUDGET_EXCEEDED`。缓存记账、每次面排序的工作区预算、进程驻留内存分别衡量不同资源。

每个 Core RPC 请求帧最多 256 MiB，读取端先检查长度再分配。协议、发行清单、CLI 和 Haskell 库配套更新。外部 CAS 独立使用 JSON Lines v2（详见 [CAS_ADAPTER.md](CAS_ADAPTER.md)）。

### 原生文字与独立 PDF

`mapping/text` 固定字体快照，按字节摘要、集合 face 和规范化设计轴标识实例。rustybuzz 处理单段塑形，外部定位入口直接验证最终字形。二者共享字形段、精确曲线、资产、租约和导出。度量用 Bézier 极值，按需提取轮廓，布尔或挤出时才离散化。文字资源和面板复用现有预算。文字颜色属于资产，同一段可以重复使用。

PDF 按实际面板收集文字，按字体实例预检权限并构建子集。重复面板共享 Form，字符映射冲突在编码资源层隔离。SVG 以字体实例和字形编号为键保存原生轮廓，按排版位置引用。通用 PDF 导入按页面尺寸保留留白，沿 SVG 节点树合成局部矩阵，避免重复应用引用变换。导入的图形无法恢复原文。详见[接口与策略](PRIMITIVES.zh-CN.md#单段文字与-pdf-策略)和[公式实验](../lab/evidence/formula-backends.md)。

### CAS 和公式

统一数学计算层在 `mathdraw-core::primitives::expr` 中建立通用有限规范 `Expr` AST（区分精确整数/浮点近似与数学常数 `pi`/`e`，支持科学记数法与统一字节/词法/节点/深度预算）、`ScalarFunction` 与编译态槽索引 `NumericFunction` 求值器，以及域安全的一阶自动微分（禁止对负底数非常数幂做 `ln(|a|)` 越界求导）。`mathdraw-cas-worker` 抽象后端无关的 `SymbolicBackend`（当前支持 `ssi.singularities` 与 `expr.differentiate`），通过 JSON Lines Protocol v2（`v: 2`、`expression_schema: 1`、`Completeness` 完备性契约与结构化 `SymbolicError`）托管 Giac 或外部受信任适配器；`GiacCliBackend` 在后端边界统一将 Giac 2.x 的 `**` 幂方言归一化为规范 `^`，保持核心 `Expr` 与线协议严格单一语法。

守护进程采用按需懒启动策略：启动监听套接字时不因 Giac 或外部 CAS 自检阻塞纯数值/几何会话，首次符号请求时再惰性拉起并握手；显式健康验收由 `mathdraw --check [--cas-adapter /PATH]` 完成。运行中 `CasWorkerClient` 按握手声明的 `ops` 做能力路由，并在自定义适配器与 Giac 回退之间共享单一总超时预算（默认 `1500 ms`）；`UNSUPPORTED`/`INPUT` 业务错误保留健康子进程，`TIMEOUT`/`TRANSPORT` 或协议失步才回收进程组。所有符号奇点候选一律回到 `mathdraw-core::validate_ssi_singularity_candidates` 复核残差与梯度条件，SSI 缓存键同时区分 `require_symbolic` 与求解器版本标识。协议、错误码和合法表达式详见 [CAS_ADAPTER.md](CAS_ADAPTER.md)。

`FormulaProvider` 在收到公式时生成布局和矢量资产。LaTeX 调用 `latex` 与 `dvisvgm --no-fonts`，Typst 编译单页透明 SVG。两套工具独立可选，解析错误报告所选后端的诊断。缓存区分后端、模板、工具和字体环境、源文本等输入。同一编译结果供布局和资产复用。普通文字使用前述独立的塑形与字体管线。公式输入按受信任本地内容处理，选装工具及其字体、包和环境仍会影响结果。

### Lab 几何假设与代数证明

[场景模型](../lab/src/MathDraw/Lab/Internal/GeoModel.hs) 用 `Constraint` 表示构造、假设、数值检验和证明目标。`assuming` 把局部前提追加到派生场景。数值求解、抽样与证明读取同一组构造和前提。固定量直接代入，LM 只迭代自由量。采样区间、初值和求解容差不参与符号证明。

1. [代数表示](../lab/src/MathDraw/Lab/Internal/GeoAlgebra.hs) 将关系和定义域转为多项式等式、非零、严格及非严格不等式。有限输入按实际二进制值转成有理数。除法保留分母非零条件，距离平方比较保留符号约束。只有前提和目标都允许刚体变换时才平移、旋转坐标系。
2. [符号推导](../lab/src/MathDraw/Lab/Internal/Signs.hs) 用正整数倍组合消去不等式中的单项式，结合偶次幂、已知界的乘积和非零因子推导符号。单项式间的部分非线性联系可能丢失，推导不足时保留待证条件。检测到前提矛盾时返回 `ProofUnproved`。
3. [吴方法消元](../lab/src/MathDraw/Lab/Internal/WuProver.hs) 优先代入首项系数为非零常数的线性方程。伪除得到零余式时，[证明器](../lab/src/MathDraw/Lab/Internal/GeoProof.hs) 检查所用的首项系数。对每个无法确证非零的因子，向原始前提加入该因子等于零的方程，重新消元并检查同一目标。所有零值分支都已证明或导出矛盾后，才能给出 QED。
4. `prAssumptions` 保留显式假设，`prNonDegeneracy` 仅列仍需另加的非零条件，`prCaseSplits` 记录分类次数。只覆盖一般情形时返回 `ProofConditional`。超出支持范围或计算预算时，不能把未检查的分支当作已证明。证明只断言前提蕴含结论，构型存在性须另行判断。

## 几何、可见性与渲染

### 统一几何内核与连续交线重建架构

几何内核从数学曲面定义出发，计算三维交线并检查切分两半的共享边界。随后沿拓扑连接交线、判断可见性，再在屏幕空间做误差有界的贝塞尔拟合。

```text
SurfaceGeometry (不可变数学定义: Plane / Sphere / Frustum / Implicit / SampledGrid / Discrete)
  └── SurfaceInstance (id, support_id, AffinePlacement, Option<ChartDomain>)
        └── FaceSource (面级紧凑引用与定向) + TriMesh3D (共享拓扑、角点属性与原边掩码)
              │
        统一几何运算 (operations/{boolean,split,lightcut,ssi}.rs)
              │
        统一局部交线求解 (operations/intersection.rs) + 成对零裂隙边界事务 (operations/boundary.rs)
              │
        3D 轮廓/语义折痕链化与 HLR 切分 (visibility/silhouette.rs)
              │
        2D 填充零白缝约束贝塞尔拟合 (visibility/crease_fit.rs) → PDF / SVG / GLB
```

#### 1. 唯一数学曲面与仿射不变隐式求值（`geometry/surface.rs`、`geometry/mesh.rs`）

- **正交数据职责**：
  - `SurfaceGeometry` 承载唯一的不可变数学定义（`Plane`、`Sphere`、`Frustum`、`Implicit(ImplicitSurface)`、`SampledGrid(Arc<GridSurface>)`、`Discrete`）；`SurfaceKind`（`Discrete` / `Planar` / `SmoothCurved`）严格由 `SurfaceGeometry::kind()` 派生，不再手动并行维护。
  - `SurfaceInstance` 记录单次空间放置的唯一运行标识 `id: SurfaceId`、跨切分片共享的底层支撑曲面标识 `support_id: SurfaceId`、可逆仿射变换 `placement: AffinePlacement`（校验底行 `[0,0,0,1]` 拒绝透视矩阵，并以尺度无关线性行列式判别奇异性）以及可选参数映射域 `chart: Option<ChartDomain>`（含周期范围、旋转轴、世界空间裁切半空间 `clip_planes` 与非平面切分标记 `has_nonplanar_cut`）。贴花（`Decal`）同时记录宿主曲面的 `support_id`，自遮挡豁免与布尔/切分后的宿主存活面片裁剪（`Cover::partition`）均按 `support_id`、朝向与视图射线深度邻近度判定（显式悬浮贴花走独立路径，宿主贴花要求有效的保留域），`primary_chart` 仅扫描 `face_sources` 实际引用的活跃曲面。
  - `MeshGeometry::surfaces`（`Vec<Arc<SurfaceInstance>>`）、可选的每面来源 `face_sources: Option<Vec<FaceSource>>`（含连通片的 `flipped` 定向）以及 `topology: TopologyMap`（避免布尔重建后反复按坐标重新焊接）绑定每个三角面的真实数学来源。水密性校验 `is_watertight_mesh` 严格要求有向孪生半边 `(u,v)`/`(v,u)` 唯一成对且顶点邻域单连通。缓存字节估算按 `Arc::as_ptr` 去重统计共享曲面与隐式表达式内存。
- **世界空间一阶归一化隐式求值（`ImplicitEval`）**：
  对于局部到世界的可逆仿射变换 $\mathbf{p} = A\mathbf{q} + \mathbf{b}$（$\det A \ne 0$），局部逆坐标为 $\mathbf{q} = A^{-1}(\mathbf{p} - \mathbf{b})$，世界空间梯度按协变律变换：
  $$\nabla_{\text{world}} F(\mathbf{p}) = A^{-\top} \nabla_{\text{local}} F(\mathbf{q})$$
  为消除隐式方程整体乘以常数因子带来的数值尺度依赖，统一输出世界空间一阶有符号距离估计与单位法向：
  $$f_{\text{world}}(\mathbf{p}) = \frac{F(\mathbf{p}) - \ell}{\|\nabla_{\text{world}} F(\mathbf{p})\|}, \qquad \hat{\mathbf{n}}(\mathbf{p}) = \frac{\nabla_{\text{world}} F(\mathbf{p})}{\|\nabla_{\text{world}} F(\mathbf{p})\|}$$
  球面、柱/锥台侧面与隐式曲面统一实现 `eval_implicit_world`（梯度退化下界采用 `IMPLICIT_GRAD_MIN_ABS = 1e-300`，保证极小尺度缩放方程仍可正确归一化），并按 `has_implicit_eval()` 严格区分真解析光滑曲面与仅具双线性离散插值的 `SampledGrid`。

#### 2. 统一布尔/切分调度与解析法向定向（`operations/{split,boolean,lightcut}.rs`）

- **三层契约统一**：Rust `split_mesh`、RPC `Split` 与 Haskell `meshSplit` 统一支持 `PlaneCutter`、`MeshCutter`、`ImplicitCutter`。Rust 使用 `SplitResult { negative, positive }`，Haskell 使用 `SplitResult { splitNegative, splitPositive }`；`boolean_meshes` / `meshBool` 保留二元实体集合运算。`LightCut` 专注平面切分与开放网格耳切封盖，`Manifold` 专注封闭实体布尔、非平面切分与 `level_set_with_tolerance` 隐式切分（其 AABB 人工闭合面不标记为真实隐式等值面）；协议层显式拒绝不可用的后端组合。
- **解析光滑曲面全局面积加权定向（`boolean.rs::finalize_raw_manifold`）**：
  Manifold 布尔在交线附近偶发生成面积极小（如 $10^{-5}$ 量级）的狭长或折叠三角形（sliver），且空腔差集可能使同一支撑曲面的不同连通片具有相反朝向。内核在 `compute_patch_flips` 中按共享边将同 `SurfaceId` 的面划分为拓扑连通片，对每个满足 `has_implicit_eval() && SurfaceKind::SmoothCurved` 的连通片独立执行面积加权投票确定其朝向 `flipped`：
  $$s_P = \operatorname{sgn}\!\left(\sum_{T \in P} \mathbf{A}_T \cdot \hat{\mathbf{n}}_{\text{impl}}(\mathbf{c}_T)\right) \in \{-1, +1\}$$
  其中 $\mathbf{A}_T = \tfrac{1}{2}(\mathbf{p}_1 - \mathbf{p}_0) \times (\mathbf{p}_2 - \mathbf{p}_0)$ 为三角面有向面积向量，$\mathbf{c}_T$ 为重心。投票结果写入每面的 `FaceSource { surface, flipped }`，顶点解析法向直接由 `flipped` 定向为 $s_P \hat{\mathbf{n}}_{\text{impl}}(\mathbf{p})$，并在 `SmoothCluster` 中按 `(SurfaceId, flipped)` 隔离平滑组，彻底消除窄条法向污染、内腔反向平滑与轮廓假零交叉。

#### 3. 3D 精确交线求解与成对零裂隙边界事务（`operations/{intersection,boundary,ssi}.rs`）

布尔边界重建与独立曲面求交（SSI）共享同一套局部双曲面求解器 `operations/intersection.rs`：

- **解析快路径（球面 $\cap$ 平面交圆）**：
  对于单位仿射变换下的球面 $(\mathbf{c}_s, R)$ 与单位法向平面 $\hat{\mathbf{n}}\cdot\mathbf{x} + d = 0$，球心有向距 $h = \hat{\mathbf{n}}\cdot\mathbf{c}_s + d$，在 $r^2 = R^2 - h^2 > \epsilon_{\text{ratio}} R^2$ 时，交圆圆心 $\mathbf{c}_c = \mathbf{c}_s - h\hat{\mathbf{n}}$，最近点解析投影为：
  $$\mathbf{v}_{\parallel} = (\mathbf{p}_0 - \mathbf{c}_c) - [(\mathbf{p}_0 - \mathbf{c}_c)\cdot\hat{\mathbf{n}}]\hat{\mathbf{n}}, \qquad \mathbf{p}^* = \mathbf{c}_c + \sqrt{R^2 - h^2}\,\frac{\mathbf{v}_{\parallel}}{\|\mathbf{v}_{\parallel}\|}$$
- **通用归一化阻尼高斯-牛顿求交（`solve_normalized_pair`）**：
  给定两曲面在迭代点 $\mathbf{p}$ 的归一化求值 $(f_1, \hat{\mathbf{n}}_1)$ 与 $(f_2, \hat{\mathbf{n}}_2)$，令 $c = \hat{\mathbf{n}}_1 \cdot \hat{\mathbf{n}}_2$，格拉姆行列式（两法向夹角正弦平方）为：
  $$\Delta = 1 - c^2 = \|\hat{\mathbf{n}}_1 \times \hat{\mathbf{n}}_2\|^2$$
  在条件数守卫 $\Delta \ge \sin^2\theta_{\min} = 0.0064$（约 $4.6^\circ$，防止近相切病态漂移）下，约束线性化方程 $\hat{\mathbf{n}}_i \cdot \Delta\mathbf{p} = -f_i$（$i=1,2$）的最小范数解为：
  $$\Delta\mathbf{p} = \alpha\,\hat{\mathbf{n}}_1 + \beta\,\hat{\mathbf{n}}_2, \qquad \alpha = \frac{-f_1 + c f_2}{1 - c^2}, \qquad \beta = \frac{-f_2 + c f_1}{1 - c^2}$$
  每步执行位移预算截断与最多 5 次折半回溯线搜索，要求残差 $R(\mathbf{p}) = \max(|f_1(\mathbf{p})|, |f_2(\mathbf{p})|)$ 严格下降；迭代结束强制重算终态残差、总位移 $\|\mathbf{p} - \mathbf{p}_0\| \le 0.08\,s_{\min}$ 与终态 $\Delta \ge 0.25\sin^2\theta_{\min}$，任一不满足即回退原离散顶点。
- **语义边界提取、1-ring 翻转检验与成对零裂隙事务（`boundary.rs`）**：
  1. 在法向拆点之前，直接从焊接拓扑 `RawManifoldMesh` 以确定性 `BTreeMap` 顺序提取恰邻接两个不同可求值曲面且至少一侧为 `SmoothCurved` 的交线顶点；邻接 $\ge 3$ 张曲面的多面交汇角点自动锁定不动。位移上限同时受局部 1-ring 最大边长约束（$\le 0.5 \cdot L_{\max,\text{local}}$）。
  2. 候选位移写入暂存表后，检验所有 1-ring 邻接三角形。窄条也必须有有限非零面积与可靠正向证据。稳定面还要求
     $$\|\mathbf{n}'_T\|^2 \ge \gamma_{\text{area}}\|\mathbf{n}_T\|^2, \qquad \frac{\mathbf{n}_T \cdot \mathbf{n}'_T}{\|\mathbf{n}_T\|\|\mathbf{n}'_T\|} > 0$$
     任意回滚会触发重检直至不动点收敛，杜绝多顶点同时移动引发的级联翻转。
  3. 对 `split_mesh` 产出的 `(negative, positive)` 成对半体，按局部原点去中心化的 `(quantized_pos, ordered_support_id_pair)` 执行**成对原子事务（`reproject_split_pair`）**：两侧共享同一回投坐标，且仅当两半体的不动点 1-ring 检验全部通过时才共同提交，否则双侧同步回滚，保证切口交线按位重合、零裂隙。

#### 4. 3D 轮廓径向曲率判别与语义折痕链化（`visibility/silhouette.rs`）

- **沿视线径向曲率判别轮廓凹凸性**：
  对三角面 $T = (\mathbf{p}_0, \mathbf{p}_1, \mathbf{p}_2)$ 上的视线点积标量场 $g_i = \hat{\mathbf{n}}_i \cdot \mathbf{v}_i$ 提取零等值线 $g(\mathbf{x}) = 0$（附微小 `SIL_VIEW_BIAS` 避免正交赤道退化）。为避免各向同性平均曲率 $\sum(\mathbf{p}_i - \mathbf{c})\cdot\hat{\mathbf{n}}_i$ 在马鞍面上被垂直负曲率误导，内核直接计算三角形面内线性梯度 $\nabla_T g$ 与视线方向 $\mathbf{v}$ 的点积（径向曲率符号，与三角形绕向无关）：
  $$\mathbf{f} = (\mathbf{p}_1 - \mathbf{p}_0) \times (\mathbf{p}_2 - \mathbf{p}_0), \qquad \nabla_T g = \frac{(\mathbf{p}_2 - \mathbf{p}_0) \times \mathbf{f}\,(g_1 - g_0) + \mathbf{f} \times (\mathbf{p}_1 - \mathbf{p}_0)\,(g_2 - g_0)}{\|\mathbf{f}\|^2}, \qquad \kappa_r = \nabla_T g \cdot \mathbf{v}$$
  - $\kappa_r \ge 0$（`SampleKind::Smooth`，沿视线外凸，包括马鞍面外凸方向）：主射线从外凸侧 $\mathbf{p} + \epsilon_n\hat{\mathbf{n}} + \epsilon_d\mathbf{v}$ 发射；
  - $\kappa_r < 0$（`SampleKind::ConcaveSmooth`，封闭体凹孔壁或背面观察的开放薄壳）：主射线采用零法向偏移 $\mathbf{p} + \epsilon_d\mathbf{v}$（防止跳过封闭圆孔前唇造成隐藏轮廓泄漏）；若被自身遮挡，先沿 $-\hat{\mathbf{n}}$ 发射长度 $\epsilon_n$ 的短射线守卫确认不穿透薄壁，未穿壁时再回退至外凸空气侧 $\mathbf{p} - \epsilon_n\hat{\mathbf{n}} + \epsilon_d\mathbf{v}$（完整保留开放曲面背面实线轮廓）。
- **语义折痕分类与单壁内腔回退**：
  - 同源真解析光滑曲面（`id0 == id1 && has_implicit_eval() && SmoothCurved`）且无法向跳变的内边不判为折痕，消除布尔窄条伪折痕；同时保留 `SampledGrid` 多边形扫掠杆（如 8 边杆）的真实棱线。
  - 按拓扑边的显式约束与角色保留切口。无记录时只允许普通离散描边，禁止从曲面 ID 差异推断可拟合性。
  - 折痕在 3D 空间链化时严格锁定分支/T 型节点（$\deg \ne 2$）与 `smooth_pair` 跳变点。对单壁镂空盒内腔的背面折痕，若主射线被自身盒壁遮挡且法向背向相机（$\mathbf{n}_{\text{pick}}\cdot\mathbf{v} < 0$），通过 `is_back_crease_visible` 沿内腔侧 $-\mathbf{n}_{\text{pick}}$ 做二次探测。

#### 5. 截口的投影与误差有界拟合（`visibility/crease_fit.rs`）

只有带有匹配曲面对约束、且状态为 `Verified` 的光滑截口才能拟合。平面交线、离散边与锁定边保持线段。截口和光滑轮廓统一使用同一个带偏置的法向点积判据。截口按支撑 ID 对齐两侧的法向，防止邻接三角形的遍历顺序改变轮廓交点。可见性判定独立于是否允许拟合。

拟合优先采用两支撑面法向叉积的投影切向。透视视图对透视除法求导。拟合保留遮挡切换点和硬尖点，使用共线简化和最小二乘拟合。在递归分段处，相邻曲段共享切向。内部分段点可沿屏幕法线微调，位移最多使用一半误差预算。逐弦检查限制在原弦两侧的 0.10 pt 范围内，短段利用细分后的凸包约束控制柄。真实尖角和无法可靠拟合的段保留折线语义。

#### 6. 拓扑、变换与数学计算契约

- **共享拓扑与曲面定向**：布尔重建输出在 `MeshGeometry::topology` 中持久化共享拓扑顶点索引，减少后续按坐标二次焊接的误差；水密性校验升级为严格有向孪生半边 + 顶点邻域单连通；同源曲面的不同连通片各自独立计算 `FaceSource.flipped`，平滑组按 `(SurfaceId, flipped)` 隔离，杜绝空腔差集的法向反转与窄条污染。
- **仿射变换与切分域的验证**：`AffinePlacement::from_mat4` 显式拒绝透视矩阵并以归一化列向量行列式做尺度无关可逆性检验，`SurfaceInstance::with_transform` 改为可失败传播；`RetainedDomain::UnresolvedTrim` 显式标记无法可靠恢复的切分域，`primary_chart` 仅扫描活跃面；隐式求值梯度下界降至 `1e-300` 以保持极端缩放方程的归一化稳定性。
- **确定性的边界验证与回滚**：`operations/boundary.rs` 采用 `BTreeMap` 确定性遍历、局部 1-ring 边长位移上限与不动点回滚循环（避免多点同时移动引发的级联翻转），成对切分结合支撑对、空间邻桶与双向唯一性查找匹配，整片通过覆盖与接触检查后原子提交。
- **数值求值与符号计算**：`mathdraw-core::primitives::expr` 独立于几何与 CAS，提供通用有限规范 `Expr` AST（区分精确整数、浮点近似与命名常数 `pi`/`e`）、编译态槽索引 `NumericFunction` 热循环与域安全一阶 AD（拒绝负底数非常数幂的非法求导）；外部符号计算经 `mathdraw-cas-worker` Protocol v2（`expression_schema: 1`、`Completeness`、`SymbolicError`）与 `CasWorkerClient`（能力路由、共享总超时预算、业务错误保活、核心层奇点残差复核、守护进程按需懒启动）彻底与几何求交逻辑解耦。

### 构造、求交与容差补充

- 旋转曲面共用环带三角化、绕序、极点扇和端盖策略。默认锥尖汇聚为一个拓扑极点，法向和 UV 仍可按扇区保留属性。Rust 用 `build_cone(ConeSpec)`，微截顶通过显式比例配置。光滑环带和周期缝不应产生自动折痕。保留真实开边、折角、端盖边和显式网格线。
- 闭合扫掠通过 RMF 的扭转回摊让首尾相接，闭合脊线忽略端盖。开放截面可生成带参数域的薄片。独立 SSI 用体素变号播种、梯度叉积追踪与 `operations/intersection.rs` 共享的归一化 Gauss-Newton 校正，由 CAS 提供孤立奇点候选。候选需要通过方程残差和梯度关系检查，结果遵循求解包围盒。
- [容差定义](../crates/mathdraw-core/src/geometry/tolerance.rs) 区分尺度相关的世界空间、方向与角度、参数和 UV、素材坐标、标量残差、屏幕物理 pt。几何距离、平方距离和深度比各自命名。位置量化先取局部原点，避免大平移压缩有效精度。

`Region2`（不透明正则化二维点集句柄，内部规范化存储数学 Y-up 的 `Vec<ProfileRegion>`，支持空集、多孤岛与孔中岛）统一平面、带孔封盖、三维拉伸、标量场子水平集、光栅遮罩与矢量字形。每个轮廓先检查有限坐标、自交和包含关系，再规范化绕序并三角化。参数网格的每个源三角形使用一个字节记录三个原边标志。镜像和实例化重排位，视锥裁剪通过重心坐标继承原边，临时对角线和封盖辐条不画。布尔或切面重建不推测新参数网格。

### 曲线可见性与局部画序

1. 相机先统一近平面和远平面裁剪。曲线、折痕、开边及光滑轮廓共享屏幕投影边与三维穿透事件。有限线段只遍历一次候选 BVH，过滤共面与相切命中，再按参数排序去重。[轮廓](../crates/mathdraw-core/src/visibility/silhouette.rs)只对自身使用支撑面偏置，依次区分自身遮挡、外物遮挡和可见。仅在轮廓已通过自身测深、又被外物遮住时，[画序查询](../crates/mathdraw-core/src/scene/order.rs)跳过该轮廓的宿主网格，保留其前方的其他遮挡物。段中点向相机微移后用 BVH 判定遮挡，可避免误裁前景线与贴面抖动。透视投影需将屏幕参数换回三维参数。曲线和屏幕标记可共用 `VisibilityContext` 的相机、视口与遮挡数据。对于仍保留采样点和原三角形对的参数网格，若命中所在格的双线性插值面包含待测点，再检查视线是否在格内有第二个前向交点。只有能排除真实遮挡时才跳过该格的三角化自交，继续检查其他命中。
2. 所有网格的可绘面进入同一[投影面池](../crates/mathdraw-core/src/scene/face_pool.rs)。BVH 筛选相交包围盒，在两个三角形的实际投影交集顶点上比较仿射深度键。正交用负视深，透视用倒视深。关系从远指向近，穿插时双向连边，真正共面时由输入次序打破平局。单一网格、跨网格与自交面共用这组关系。
3. 在空间关系上判断填充 alpha。零 alpha 的填充不遮挡，半透明透射，不透明完全遮挡。曲线默认 `HiddenLine`，外部轮廓默认 `OpaqueOnly`，同宿主仍做自身遮挡。可见性策略只判断区段是否隐藏。[曲线](../crates/mathdraw-core/src/scene/stroke.rs)和[轮廓](../crates/mathdraw-core/src/scene/outline.rs)共用 `HiddenStroke`。每支隐藏笔分别选择合成位置，`InScene` 位于实际遮挡面下方，`AboveFills` 位于所有三维填充上方，`Nothing` 省略隐藏段。两种位置均保留笔自身的透明度。屏幕标记可按锚点测深，悬浮标签置顶。曲线笔画评估其宽度、端帽及前景轮廓。实体锥形标记单独比较遮挡深度，避免消隐偏置使线段穿过小锥体。屏幕箭头按矢量轮廓计算端点退让距离，沿投影弧长定位后换回原曲线参数，保留深度和顶点色插值。
4. [迭代 Tarjan](../crates/mathdraw-core/src/scene/face_order.rs) 按同类填充的遮挡关系从近到远列出强连通分量。透明面与不透明面的交点只决定透明面在哪一侧可见。[局部画序](../crates/mathdraw-core/src/scene/face_resolve.rs) 在同一个面池中先排出完整的不透明底面，再叠放位于底面前方的透明区域。透明覆盖的变化不切开不透明底面。同一网格的逐面透明面共同求解画序，每个面独立贡献透明度。按片集或整个物体合成时，同一作用域只取局部最前表面。前方每多一个实际覆盖的透明作用域，当前片段就向后排一层。被折叠面遮住一角时，未被遮住的部分与相邻面保持在同一层。
5. [局部切分](../crates/mathdraw-core/src/scene/face_partition.rs) 在源面重心坐标中处理真实遮挡。完全遮挡的部分由凸掩模扣除。对改变层数的遮挡面，先沿等深线保留前方区域，统一投影绕向，在相同计数规则下抵消反向共边。剩余有限边段穿过凸单元时才切分。用单元内部点的绕数计算前方逐面覆盖次数，片集或物体内的非零覆盖只计一次。透明面在不透明面之后的部分统一由遮挡掩模扣除。切点继承源面深度、颜色与原边信息。[组装](../crates/mathdraw-core/src/scene/face_batches.rs)只输出仍有片段的网格。显式网格边保留两端的仿射深度键，对投影相交的每个不透明三角形求实际遮挡区间，包括同一批次中的折叠面。合并一维区间后仅绘制原边的可见段，临时切边不画。
6. 每个视图的面可见性工作区由 `TuningSpec.max_visibility_memory_bytes`（Haskell `tunMaxVisibilityMemoryBytes :: Word64`）控制，默认 `536870912` 字节（512 MiB）。[Workspace](../crates/mathdraw-core/src/scene/workspace.rs) 按向量容量增量计费，检查加法、乘法与剩余额度后调用 `try_reserve_exact`，临时向量释放后归还额度。越界、容量溢出或分配失败均中止本次渲染，返回 `VISIBILITY_BUDGET_EXCEEDED`，附阶段、已用与申请字节数、预算、面数和片段数。该预算用于投影面排序、切分、组装及导出时的可见覆盖工作区，分别约束每次计算的预留量。场景原始几何、曲线 HLR、导出缓冲区、守护进程缓存及进程总内存分别计量。客户端、CLI 和 daemon 共用 Core RPC v14，握手时校验版本。

### 贴面与 UV 展开

`wrapOnto` 统一单环、公式、多色矢量与位图，分开控制宿主几何和样式。宿主以未抬升位置裁剪，再逐局部面选择正反侧并沿该侧法向抬升。只有相符的局部支撑面可豁免自遮挡。宿主其他部分、切分后产生的相邻实体和移位副本仍能参与比较。背面选样式之后仍遵守正常画序。

构建遮挡掩模时，按 `ScreenTolerancePt::CONTOUR_SNAP_PT` 对齐相邻交点，再一次合并覆盖区，避免对零抬升贴带的每个碎片重复求并。

同一贴花先保留源内容顺序，再施加整组不透明度。两个不透明色块重叠且设置整组 alpha 0.4 时，重叠处仍为 0.4。前景透射由合成步骤负责，每个实际分组合成一次。位图保留像素 alpha，矢量保留外环、孔洞与裁剪路径。

`unwrapUV` 按宿主的有效域展开完整内容，周期 U/V 的跨缝线段断开并插值；切分或布尔只在能追溯到一致宿主时保留对应参数域。传入 `Just UVVisibilitySpec` 时，额外按观察场景与视口回映正面局部并对目标图案乘前景透射率。前景颜色只参与三维成图。缺少法向或逆映射存在多解时，按原语手册处理。导入网格无自动低畸变 UV 图集。

### PDF 和 SVG 合成

[投影场景](../crates/mathdraw-core/src/scene/mod.rs) 将曲线和轮廓按区段放入同一份画序。`Paint.before` 指定在哪个正面或背面填充之前绘制，末位表示在全部填充之后绘制。PDF、SVG 和动画显示列表按该画序消费 `Ink::Curve` 与 `Ink::Outline`，不根据网格批次数量猜测轮廓的深度。

面片着色和材质独立于几何关系。光照按面片的几何朝向确定受光侧，顶点法线决定光强，避免同一面内法线穿过视平面时翻转明暗。光滑轮廓可提取视向与法向点积的零等值线，拟合时在尖角断开。PDF Gouraud 在每个可见层内按共边两侧的颜色连续性划分矢量裁剪区，每个渐变资源只包含一起绘制的面。外轮廓、孔洞、内部遮挡边和颜色突变的共边均由多边形裁剪控制。SVG 与 PDF 共用投影画序和不透明面的覆盖计算。SVG 维持每个源面三个顶点的 RGB 均值，PDF 对顶点色做线性插值。GLB 导出三维网格，出版用的透明分层和物理 pt 样式属于二维输出。

MDVA v1.1 的三角形批次按颜色选择编码。逐面常量色使用 `0x10`，每面一个 RGBA8。存在不同顶点色时使用 `0x11`，在文件头 `req_caps` 置位 `CAP_GOURAUD`（位 0），每个索引顶点对应一个 RGBA8。两者均按 R、G、B、A 分平面存储。后者以编码后的坐标和颜色共同去重，允许同一位置保留不同颜色。Rust 和 JS 读取器拒绝未知能力位及缺少能力声明的逐顶点批次。

MDVA 写入器只为实际使用的扩展设置 `req_caps`。`mathdraw wrap-html` 将原文件流式编码为 Base122，连同播放器写入单个 HTML。

- 位 1（`CAP_FRAME_DELTA`）启用参考帧差分。使用逐帧 DEFLATE 且总帧数不超过 2³¹ 时，每 15 帧一组，组首独立编码。组内等长帧把原始指令流与组首逐字节相减，按 256 取模。只有差分压缩后更短才使用它，帧块头的帧号最高位置 1。索引和块长布局沿用原格式。读取器最多读取两个块，先校验组首，再按模加回并校验目标帧 CRC。组首禁止引用其他帧。写入器保留一份组首字节，播放器缓存一个组首，随机跳转无需顺序回放。
- 位 2（`CAP_INDEXED_LINES`）允许 `0x23` 线段批次紧跟 `0x10` 或 `0x11`。当一批均为两点线段且每个端点都能按当前坐标编码精确匹配前一批顶点时，写入样式编号、虚线偏移、线段数和每段两个 u16 索引。索引沿用三角形的差分、ZigZag 和字节平面编码，从 0 起算。遇到未匹配的裁剪端点、跨批次引用或多点折线时，整批使用原 `0x22`。读取器验证索引范围并恢复原始折线，保留线序、样式和裁剪。

- 位 3（`CAP_PATH_PREDICTIVE`）允许路径使用预测编码。位 4（`CAP_GOP_DEFLATE`）允许多帧共享 DEFLATE 块。分组大小大于 1 且总帧数大于 1 时，开启压缩的写入器使用分组路径。跳帧解码会读取该组。组大小影响写入和解码的临时内存，不能用 LRU 限额估算总进程内存。

HTML 播放器按当前缩放和设备像素比重新采样矢量三角形。连续批次共用 2×2 子像素采样，扫描线采用上、左闭合和下、右开放规则。逐顶点色在屏幕空间线性插值，按画序进行预乘透明度合成，最后一次性解析到当前画层。裁剪、分组及路径指令构成批次边界。临时采样缓冲区按条带复用，不写入帧流。


`Faceted` 下显式网格线去重。PDF 在不透明内容或透明组内部保留零外扩的 Type 4 平铺底衬（避免 `ParameterGrid` 对角线与局部遮挡切分边透出背景），外扩防白缝描边则仅在无网格线时启用。`PerFacet` 逐片混合，`PerSheetGroup` 默认按片集隔离再施加透明度，`WholeObjectGroup` 将同一物体整组合成后再施加透明度。贴花透明组独立于材质分组。可见性计算只使用真实面片。着色时补全的颜色和抗锯齿描边均不参与测深。

PDF 直接导出、`transformBox` 保留的原生面 和 `stackBoxes` 的原始网格共用 [`OpaqueRun`](../crates/mathdraw-export/src/pdf/mod.rs)。相邻且合成等价的不透明 Gouraud 面跨网格批次合并。普通路径、贴印、裁剪域、透明度与分组边界会结束当前批次。纯色背景仍为填充路径。投影场景只保存真实几何，导出按既定画序处理二维覆盖，不再判定三维深度。

[`visit_coverage`](../crates/mathdraw-core/src/scene/order.rs) 按既定画序从近到远查询投影包围盒树，用三角形内部重叠和前方覆盖的并集判断可见性。不同绕向、多个前面共同遮住后面、只露出一个角都走这次计算。覆盖工作区按场景的 `max_visibility_memory_bytes` 对面、索引、候选项和画序预留空间。预算不足或分配失败时返回 `VisibilityBudgetExceeded`。Rust 的 `write_vector_svg` 返回 `Result<String, RenderError>`，守护进程只在整页生成成功后写文件。投影、PDF、SVG 和 `transformBox` 使用同一预算设置。

PDF 通过 `coverage_layers` 取得可见片段及其批内源三角形。对不透明内容，同一仿射渐变即使分成多处可见岛，也只存一次源面。半透明 `PerFacet` 按前方覆盖次数分层并按重心坐标插值。每层在隔离 Form 内从远到近完成着色，再施加一次透明度。

[`shading_regions`](../crates/mathdraw-core/src/visibility/shading_regions.rs) 在源面的共边重合区间两端比较线性 RGB。任一分量相差达到一个 8 位色阶，或源面的投影内部重叠时，两面必须分区。遮住共边的一部分不会改变源面的连续性。用 BVH 和分离轴检查相邻色区的底色范围。连通区内所有顶点量化为同一 RGB8 时，同色的可见岛共用一次纯色填充。

渐变合批先固定覆盖整层的底色及冲突色区之间的先后关系。按相反画序安排其余色区，先放可选位置少的区。每个色区只用实际可见片段计算包围框，比较各合法位置新增的包围框面积与单独着色的代价。后者为色区本身的面积加上 [`SHADING_SETUP_PT2`](../crates/mathdraw-core/src/geometry/tolerance.rs)，按启动一次裁剪着色约相当于多画 `12,000 pt²` 估算。一个源渐变不会因为露出几块相距很远的片段就被复制。

[`clip_contour`](../crates/mathdraw-core/src/visibility/clip_contour.rs) 在求并前把短边端点插到相接的长边上，使两侧按相同的分段进入整数网格。求并后将原有端点恢复到源坐标，保留新交点、孔洞和共线的颜色转折。每段从同一条源边插值得到两端的颜色。同一点上相切的两个面可以有不同的边色。

[`shading_domain`](../crates/mathdraw-core/src/visibility/shading_domain.rs) 把像素覆盖和颜色取样分开。轮廓可能只覆盖像素的一角，而像素中心落在面片外。每个渐变区用原轮廓各段和面板四角做约束 Delaunay 三角剖分，保证整个取样范围都有颜色。面板角点取最近的轮廓顶点色。

补色三角形只接触一条轮廓边时，固定这条边两端的颜色。将对顶点正交投影到边所在的直线，把对顶点颜色与沿该直线插值得到的颜色逐通道相减。最大绝对差除以三角形的高，就是沿法向每点的最大色阶变化。该值不超过 `96 RGB8/pt` 时，离边 `0.01 pt` 的变化小于一个色阶，直接用三个顶点插值。变化更陡或有多条边同时约束这个三角形时，按内角平分线划分，在内心向相应轮廓边投影取色。细分只增加取色点，真实轮廓、孔洞和面片保持原状。

[`paint_coverage`](../crates/mathdraw-core/src/visibility/paint_coverage.rs) 按实际可见片段安排相邻颜色。共边只在后画的一侧裁剪。先画的一侧向尚未填色的邻面延伸，给部分覆盖的像素提供本地底色。一条长边接触多个色区时，先按已绘色区的端点分段。用 BVH 找出相邻的已绘区域，按间距确定掩模的重叠宽度，最大为 `0.5 pt`。只对延伸出的轮廓使用 `0.125 pt` 弦高限，随后与原始可见区求并并扣除已绘区域。这个宽度只约束相邻颜色的覆盖关系，取色范围由面板决定。

[PDF 投影路径](../crates/mathdraw-export/src/pdf/drawing.rs) 用同一个 `PathGrid` 将面板偏移、描边、面域、矢量贴印及裁剪坐标量化到 `1/2048 pt`，通过 PDF 矩阵还原页面单位。笔宽、虚线长度和相位同步换算。裁剪路径在量化前用 [Douglas-Peucker 算法](../crates/mathdraw-core/src/geometry/polyline.rs) 检查整段折线到弦的最大距离，误差限为半个网格。若简化只剩一条弦，则用原环顶点判定网格上的覆盖。连续重复点合并后，完全共线的环没有面积。空裁剪区不注册着色资源。轮廓拟合以 [`CubicBezier2D::line`](../crates/mathdraw-core/src/visibility/silhouette.rs) 表达直线，只有控制点与直线升阶结果完全一致时才写 `l`，其余曲线写 `c`。

[Type 4 编码](../crates/mathdraw-export/src/pdf/mesh_shading.rs) 用 `f64` 计算与 PDF 实际写入值一致的 `/Decode`，默认坐标 24 位。补色面与真实面共用量化坐标。两者的三个量化位置逐一相同时只写真实面，比较时忽略顶点顺序和颜色。先写其余补色面，再写全部真实面。只在同一连续区内重排投影内部互不重叠的三角形，沿共边优先接续剩余邻面少的面。两个端点的量化坐标与 RGB 都相同，标志 1、2 才能分别复用前一三角形的 BC、AC 边。顶点记录直接使用 Flate。整份 PDF 的字体、图像、路径、透明组和着色流共用一个 [libdeflate 压缩器和输出缓冲区](../crates/mathdraw-export/src/pdf/resources.rs)。

[绘制时](../crates/mathdraw-export/src/pdf/drawing.rs) 用一次 `W* n` 约束整层外形和孔洞。多色层将绘制指令放入一个 Form，外轮廓只裁剪一次 `Do`。第一种颜色覆盖整层，其余颜色在 Form 内按可见片段及相邻色区的掩模绘制。每个渐变资源在一次面板绘制中只执行一次 `sh`。单个不透明渐变直接着色，单一纯色直接填充外轮廓。

[页面与 Form](../crates/mathdraw-export/src/pdf/resources.rs) 按各自实际引用的名称写入资源表。普通 Form 保留调用处的合成状态，透明层使用隔离 Form，在层外施加一次透明度。边界框取局部绘制范围，计入掩模重叠或描边宽度后向外取整并与视口相交。复验同时检查唯一顶点量、按调用展开的读取量、着色面积和阅读器耗时。参见[阅读器源码与测量方法](PDF_TYPE4.md)及[轮廓样本](../smooth_Type4_outline/README.md)。

[SVG 面片](../crates/mathdraw-export/src/svg/mesh.rs) 将直接投影和二维 `TriBatch` 中能连续绘制的不透明面放在一起。遇到独立描边、贴印、裁剪、透明绘制或分组边界时结束当前批次。`paint_ranks` 只返回每个源面能否看见及绘制次序。完全被遮住的面不写出，局部可见的面保留原顶点和原色。投影内部有重叠时，后方的面先画。在同一次序内按颜色首次出现的顺序合批。

同色面沿相反方向的共边相消。沿剩下的有向边闭合路径，使用非零绕数保留外环和孔洞。多色面用同一规则计算整批轮廓。已有片集裁剪时沿用该裁剪，其他多色批次用 `isolation:isolate` 将整批绘制限定在一次轮廓裁剪里。先用 `crispEdges` 提供像素中心的底色，再用 `use` 引用同一组几何，按正常抗锯齿和指定的补边宽度填色。每个位置的底色来自该处可见的面。逐片透明按实际覆盖分层。同层同色且内部互不重叠的面合成路径，相交面仍依次透射。切片继承源三角形的 RGB 均色。整片和整物体透明度在组外施加一次。

`shipoutSvg path defaultSvgSpec box` 保持静态精度。动画可用 `animationSvgSpec` 将网格附加位移限制在 0.075 pt、RGB8 单通道变化限制在 2 级。若量化可能使三角形翻向或塌缩，共用顶点都保持原坐标。该选项不改变描边、字形与裁剪。[SVG 路径](../crates/mathdraw-export/src/svg/path.rs) 在页面偏移和纵轴变换之后量化端点，网格为 `0.01 pt`，细节路径为 `0.0001 pt`。相对坐标用整数端点相减，闭合后回到当前子路径起点。成批面片和矩形只约去每个坐标都能整除的十进制因子。笔宽随局部坐标同步换算。相同样式可在父组声明，独立路径保留自己的端帽、虚线相位和叠加次数。发丝线的 `vector-effect` 写在路径自身。

[二维叠放](../crates/mathdraw-export/src/svg/overlay.rs) 只将相接或重叠、同色、等宽或等高且对齐的连续实心矩形合成一个矩形。相同颜色的独立矩形可保留为同一路径的多个子路径。每页按字体摘要、字体集合索引、可变轴和字形编号登记字形。引用位置保留尺寸、基线、颜色和局部矩阵。单文件 SMIL 组装只安排显示时间和帧内引用名。[SVG 阅读器、开源实现、论文与测量方法](SVG.md)

Core RPC v14 的 `meshRegion :: Region2 -> Draw Mesh3D` 与 `meshExtrude :: ExtrudeSpec -> Region2 -> Draw Mesh3D` 分别对应 `RegisterRegion` 和 `RegisterExtrude`。`RevolveSpec` 的 `cap_ends` / `revolveCapEnds` 默认为 `False`，支持非整圆闭截面封口，封口设置计入缓存键。CAS 协议为 v2。协议一致性由 `scripts/check_hygiene.py` 检查。

### 自动取景分层决策（`measureScene` 与 `Plain.fitView`）

自动取景容易让人纠结是否应直接放进微核，因为 `Mesh3D` 是守护进程侧的不透明句柄，Haskell 侧无法直接遍历其内部顶点。按 TeX 的分层原则，取景可以拆成**零策略的几何测量**（类比 TeX 的 `\wd`/`\ht`/`\dp`）与**可定制的排版取景策略**两部分。我们在立项前对两种实现路线做了同场景实测对照（目标四边留白 `12.0 pt`，视口 `90 × 65 mm`，200 DPI PNG 像素扫描）：

- **方案 A（纯 Haskell + `meshBounds` AABB）**：不新增任何 Core 原语，仅用 `meshBounds` 取世界空间轴对齐包围盒，在 Haskell 侧将 8 个角点乘以 `nodeTransform` 投影并迭代求取相机参数。
- **方案 B（Core `+1` 测量原语 `measureScene` + `Plain` 层 `fitView` / `fitViewFrames`）**：Core 仅新增无策略的 `MeasureScene` 查询（单次零克隆遍历网格投影顶点、曲线与 `Label3D` 固定 `pt` 盒，返回未裁剪屏幕墨迹包围盒 `ink_min`/`ink_max`、相机空间深度范围 `z_min`/`z_max` 与 `behind_camera` 标志）；所有留白、居中、相机退避、焦距/正交半高缩放与近远平面计算全部留在 `MathDraw.Plain`。

| 测试场景 | 方案 A（`meshBounds` AABB） | 方案 B（Core `measureScene` + `Plain`） | 关键差异 |
| --- | --- | --- | --- |
| **Case 1**：经 `meshTransform` 烘焙的斜向细长柱（正交） | `0.12 ms` / 2 次迭代 / 1 RPC；实测留白 `L=46.8 R=46.8 T=42.5 B=42.5 pt`（最小 `42.5 pt`，多浪费 `+30.5 pt`），墨迹 `161.3 × 99.0 pt` | `0.35 ms` / 2 次迭代 / 2 RPC；实测留白 `L=11.9 R=12.3 T=21.3 B=21.3 pt`（误差 `0.1 pt`），墨迹 `230.8 × 141.5 pt` | 方案 B 画面线性放大 **+43%**，彻底消除斜向 AABB 虚胖留白 |
| **Case 2**：透视相机初始位于几何体后方 + 球 + 斜杆 + LaTeX `Label3D` | `0.32 ms` / 7 次迭代 / 2 RPC；实测留白 `L=51.2 R=32.4 T=12.3 B=35.7 pt`（水平偏心 `18.8 pt`、垂直偏心 `23.4 pt`），墨迹 `171.4 × 136.1 pt` | `1.23 ms` / 8 次迭代 / 8 RPC；实测留白 `L=25.2 R=25.2 T=12.6 B=11.9 pt`（水平完全居中，垂直误差 `0.1–0.6 pt`），墨迹 `204.5 × 159.5 pt` | 方案 B 消除透视偏心，有效面积提升 **+19.3% 宽 × +17.2% 高** |
| **Case 3**：`80×80`（6,561 顶点）密集参数曲面 + `\rotatebox{35}` 旋转 LaTeX 标注（正交） | `0.22 ms` / 3 次迭代 / 1 RPC；实测留白 `L=11.9 R=11.9 T=22.4 B=19.5 pt`（垂直偏心 `2.9 pt`） | `0.84 ms` / 3 次迭代 / 3 RPC；实测留白 `L=11.9 R=11.9 T=20.9 B=20.9 pt`（`0.0 pt` 绝对对称） | 密集网格仅增加 `0.62 ms`，消除曲面外接盒非对称偏移 |
| **Case 4**：70 帧旋转细长实体统一取景（`fitViewFrames`） | `2.23 ms` / 2 次迭代 / 1 RPC（`hh = 2.1330`） | `7.40 ms` / 2 次迭代 / 140 RPC（`hh = 2.1330`） | 70 帧总耗时仅 `7.40 ms`，单帧摊销 `0.11 ms` |

### 二维区域与标量场等值区决策（`Region2` 与 `regionFromField`）

为支持空集、多孤岛、孔中岛与集合布尔运算，同时避免在核心中引入采样策略或外部 Haskell 依赖，二维区域能力按以下边界分层：

- **不透明正则化句柄 `Region2`（纳入 `DaemonCache` 与 `withScope`）**：Core 新增 7 个正交原语（`regionFromPath`、`regionFromAsset`、`regionFromField`、`regionBool`、`regionComponents`、`regionSign`、`regionSignedDistance`），与平面原语 `meshRegion :: Region2 -> Draw Mesh3D`、三维拉伸原语 `meshExtrude :: ExtrudeSpec -> Region2 -> Draw Mesh3D` 保持正交（`regionFromAsset` 可直接与二者组合）。
- **路径单一入口与局部原点去中心化**：Core 仅保留 `regionFromPath`（支持 `MoveTo`/`LineTo`/`CubicTo`/`QuadTo`/`ArcTo`/`ClosePath`，未闭合子路径按 PDF/SVG 规则隐式闭合，曲线按自适应弦高展平为折线）；`regionFromRings` 退为 `MathDraw.Plain` 的纯函数包装。`region_bool` 与 `region_from_path` 在调用 `i_overlay` 前先平移到包围盒中心、输出后再加回，消除大坐标平移（如 `(1e6, -1e6)`）造成的定点量化精度损失。
- **标量场等值区方案 B 实测对比（纯 Haskell Marching Squares vs. Haskell `doubleLE` 打包 + Rust Core Marching Squares）**：针对测试场 `f(x, y) = (x^2 + y^2 - 1.1)^2 + 0.18 cos(5x) sin(5y) - 0.55 <= 0`（窗口 `[-2, 2]^2`，GHC `-O1 -XHaskell2010` 仅依赖 `base` + `bytestring` 对比 Rust `--release`），在四档分辨率下的真实端到端对比如下：

| 网格分辨率（总点数） | 方案 A：纯 Haskell Marching Squares | 方案 B：Haskell `doubleLE` 打包 + Rust MS | 对比结论 |
| --- | --- | --- | --- |
| **100×100**（10,201） | 求值 `0.93 ms` + MS `2.69 ms` = **`3.62 ms`**；IPC `7.2 KB`；RSS `4.7 MB` | 求值打包 `1.04 ms` + Rust `0.12 ms` = **`1.16 ms`**；IPC `81.6 KB`；RSS `4.9 / 4.9 MB` | 方案 B 快 **3.1×** |
| **300×300**（90,601） | 求值 `9.73 ms` + MS `18.04 ms` = **`27.77 ms`**；IPC `21.5 KB`；RSS `9.3 MB` | 求值打包 `5.06 ms` + Rust `0.64 ms` = **`5.70 ms`**；IPC `724.8 KB`；RSS `4.9 / 4.9 MB` | 方案 B 快 **4.9×**，HS 内存省 **47%** |
| **600×600**（361,201） | 求值 `38.48 ms` + MS `83.12 ms` = **`121.60 ms`**；IPC `42.9 KB`；RSS `31.8 MB` | 求值打包 `18.61 ms` + Rust `3.66 ms` = **`22.27 ms`**；IPC `2.89 MB`；RSS `8.0 / 6.3 MB` | 方案 B 快 **5.5×**，HS 内存省 **75%** |
| **1000×1000**（1,002,001） | 求值 `129.98 ms` + MS `222.06 ms` = **`352.04 ms`**；IPC `71.6 KB`；RSS `70.7 MB` | 求值打包 `51.10 ms` + Rust `11.37 ms` = **`62.47 ms`**；IPC `8.02 MB`；RSS `18.3 / 16.5 MB` | 方案 B 快 **5.6×**，HS 内存省 **74%** |

因此标量场子水平集最终定案为 **方案 B（`regionFromField` 二进制小端 `f64` 协议 + Rust Core Marching Squares，含双线性中心值鞍点消歧、窗口边界封口与 `NaN` 节点跳过）**，`MathDraw.Plain.regionFromScalarFn` 仅用流式 `Data.ByteString.Builder.doubleLE` 打包即可获得 5× 速度优势与 74% Haskell 内存节省，且保持零新增外部依赖。

- **引入 `regionSignedDistance` 与 `regionSign`（原 `regionClassify`）的架构理由与 2D BVH 实测**：
  - **为何需要精确带符号距离而非仅靠 `regionSign`**：`regionSign` 仅返回离散三态符号（`PtInside` / `PtBoundary` / `PtOutside`），用于黑盒非线性拉回并送入 `regionFromField` 时会将连续边界量化为阶跃场，使 Marching Squares 退化为一阶 $O(h)$ 锯齿误差；而 `regionSignedDistance :: Region2 -> [Pt2] -> Draw [Double]` 将任意多孔/字形 `Region2` 升级为 1-Lipschitz 连续标量场（内部为负、边界为零、外部为正，返回小端 `f64` 二进制流 `distances_le`），直接恢复 `regionFromField` 的 $O(h^2)$ 亚网格精度（同一 `'B'` 布尔场景漩涡波纹变换实测：`regionSign 224×224` 对称差误差 `1.76%`，而 `regionSignedDistance 160×160` 仅用一半采样点即降至 **`0.10%`**，精度提升 **17.4×**）。
  - **极高组合杠杆，不污染内核边界**：相比引入特化的“非线性变形/膨胀/圆角/形变”重原语，单一纯只读查询 `regionSignedDistance` 与 `regionSign` 对称正交，配合现有 `regionFromField` 即可在纯 Haskell / `MathDraw.Lab` 层组合出精确等距膨胀与腐蚀（无尖角自交）、光滑布尔融合（`smin`）、等距地形轮廓线、最大内切圆中心（Pole of Inaccessibility）以及跨亏格拓扑形变动画。
  - **为何下沉至 Rust Core（2D AABB-Tree BVH 实测）**：Haskell 侧若基于 `regionComponents` 暴力遍历线段，复杂度为 $O(Q \cdot |E|)$，在密集文字/公式场景下耗时数秒；Rust Core 直接对 `Region2` 边界线段构建轻量中位数切分 2D BVH（叶节点上限 8、零堆分配栈式遍历、零新增外部 crate），复杂度降至 $O(|E|\log|E| + Q\log|E|)$。在 `rustc -O` 下的实测加速比如下（与暴力真值误差均为 `0.00e0`）：

| 场景规模（边界线段数 $|E|$） | 查询网格 $Q$ | 2D BVH 构建 + 查询总耗时 | 暴力遍历耗时 | 实测加速比 | 数值误差 |
| --- | --- | --- | --- | --- | --- |
| **单字形 `'B'`**（`E = 360`） | `160×160`（25,600） | `0.032 + 3.61 = 3.65 ms` | `30.62 ms` | **8.4×** | `0.00e0` |
| **短语 / 公式**（`E = 3,600`） | `256×256`（65,536） | `0.377 + 13.03 = 13.41 ms` | `782.76 ms` | **58.4×** | `0.00e0` |
| **密集文本轮廓**（`E = 14,400`） | `256×256`（65,536） | `1.603 + 16.21 = 17.82 ms` | `3,112.15 ms` | **174.7×** | `0.00e0` |


![方案 A（AABB）与方案 B（measureScene）自动取景效果对比](assets/fitview_A_vs_B_comparison.png)

实测表明，AABB 的 8 角点近似在经过 `meshTransform` 烘焙的斜向实体与透视组合场景中会造成 18–30 pt 的构图偏心与留白浪费；而方案 B 以 1 个零策略测量原语和亚毫秒级开销（单帧 `< 1.3 ms`，70 帧动画 `7.4 ms`）即可得到像素级贴边与严格居中的成图，同时保持 `MathDraw.Core` 零策略、零默认预设的边界不变。因此最终采用**方案 B**。

### 微核扩展原语的设计决策（`Overlay2DLayer`、`transformBox`、`GlyphRun`、`Field3D`）

- **统一二维叠层节点树（`Overlay2DLayer` / `OverlayNode`）**：采用单一递归节点树（`OverlayPath | OverlayStamp | OverlayGroup`）统一表达路径、贴印与带局部裁剪/透明度的子组的任意交错画序；每层保有独立的 `overlayClip` 与 `overlayOpacity`，且刻意不为 `Overlay2DLayer` 实现 `Monoid`（避免静默丢弃或误合并裁剪域；多层通过 `mconcat (map overlayNode layers)` 显式顺序组合），使 PDF、SVG 与 MDVA 共享唯一画序契约。
- **Lab 区域、连写和公式**。[Sketch](../lab/src/MathDraw/Lab/Sketch.hs) 通过公开的 Core 接口取得区域、定位字形和裁剪图层。各分量的外环和孔共用一条奇偶填充路径与同一排线起点。扫描线只确定笔迹的中心线，弯曲、笔宽和端帽会扩大覆盖范围，因此 `OverlayGroup` 按原区域裁剪整笔排线。可选的居中轮廓单独画在填充上方。连写字形与公式部件分别在各自的局部坐标系中统一变形。见 [Lab 接口](../lab/API_REFERENCE.md#区域和文字)与[手绘验收](../lab/API_REFERENCE.md#手绘验收)。
- **投影后的选择与改写**。`transformBox :: BoxTransform -> Box2D -> Draw Box2D` 按书写顺序执行组合，`mempty` 保持内容和布局。`stackBoxes` 只给等尺寸单面板增加叠放位置。两者与 PDF、SVG、MDVA 都读取 [PanelLayer 和 Paint](../crates/mathdraw-core/src/scene/paint.rs)。每层先画背景和边框，再在视口内按原顺序画内容。组只施加一次裁剪和透明度。未改动的原生资源由 `Arc` 共享，缓存按实际分配去重。
  - **来源与位置**。[选择器](../crates/mathdraw-export/src/transform/selection.rs) 用 `atPanel` 和 `atStack` 区分排版与叠放路径，用 `fromNode` 和 `atChild` 定位节点与子项。输入序号从 0 开始，在消隐前确定，空曲线和重复实例都占位置。`roles` 匹配原始用途，`formIs` 匹配当前绘制形式，所以面片变为色带后仍可按原节点选择。`keepOnly` 可分别保留填充和描边。曲线箭头和线身共用 `CurveAt`，锥面与锥边均属 `MarkerRole`。筛选只处理投影结果，删除标记不会恢复它遮住的线段。
  - **可见区域**。[色带与等值线](../crates/mathdraw-export/src/transform/iso_bands.rs) 只处理选中的原生面。`visible_sheet` 求不透明可见区，`facet_layers` 保留透明透射层。`makeBands` 按标量阈值生成叠放填色。回调取每一级覆盖减去所有更高级覆盖的并集，得到不重叠的实际区域，保留孔洞和孤岛。`makeContours` 在共享交点处接续，遇分支停止。主成分解释的方差不足时返回 `SCALAR_VARIANCE_TOO_LOW`。
  - **误差与端点**。色带量化步长与误差均为正时，仅合并同角点且极差不超过最小阈值间距一半的采样。闭合细缝的半径为 `min(rdoQpPt, rdoMaxErrPt) / 8` pt。[路径拟合](../crates/mathdraw-export/src/transform/rdo_fit.rs) 用量化后的弦和受限三次曲线验证偏差。`simplifyPaths` 只改描边。源笔链、弧长、虚线相位和端点成因随路径传递。接续端固定位置，遇真遮挡时按实际遮挡边界约束墨迹。
  - **批量改写**。[Core/Transform.hs](../haskell/src/MathDraw/Core/Transform.hs) 的 `rewrite` 对每步输入快照中的路径或色带调用纯函数。`Keep` 保留，`Replace` 按回写顺序原位替换，空列表删除。新笔从下一步起才参与匹配。[Lab](../lab/src/MathDraw/Lab/Sketch.hs) 负责确定性手绘和明暗排线。
  - **协议和资源**。[TransformBox](../crates/mathdraw-daemon/src/dispatch/transform.rs) 的 `Start` 提交布局和操作，非空回调批次返回 `Items`，`Resume` 按令牌、步骤和项编号回写。`Done` 才公布完整结果。源网格、字形与位图留在 daemon。单条消息上限 256 MiB。`withTransformBudget` 以字节计，与 `--max-transform-mb`（默认 512 MiB）取最小值。超限报 `TRANSFORM_BUDGET_EXCEEDED`。预算不足、回写非法、退出作用域或断线均不发布部分结果。可见性工作区和缓存分别计量。见[原语与预算](PRIMITIVES.zh-CN.md#选择和改写投影内容)和[投影变换六例](#投影变换六例)。
- **语义文字与定位字形（`GlyphRun` / `shapeText` / `glyphRunFromPositioned`）**：若仅将文字展平为路径（outlines），会丢失字体身份与 Unicode 语义，导致 PDF 不可选中检索且多页体积膨胀；但微核又必须保持零 TeX 依赖。因此在 Core 引入带字体指纹、字形 ID 与可选 UTF-8 源码映射的 `GlyphRun` 句柄：`shapeText` 负责单段原生塑形，`glyphRunFromPositioned` 承接外部排版器（如 Lab 的 `realtime-tex`）产出的精确定位字形，并将语义一路穿透至 `shipoutPdf` 的字体子集嵌入（`PdfPreferEmbedded` / `PdfRequireEmbedded`），兼顾出版级可检索文字与外部公式后端解耦。
- **三维体场与带符号距离（`Field3D` / `SDF3D`）**：`meshFromField3D` 与 `meshFromImplicit` 先按体素数与封盖面积估算三角形上界，仅在可能超过 400 万面预算时先行无分配计数（80³ 极端交替场实测峰值 RSS 由 `358.9 MiB` 降至 `11.0 MiB`，降幅 `96.9%`）；等值面残差采用先按公共尺度规约再相减，避免极端 `f64` 动态范围下减法溢出；`meshFromImplicit` 在开放边界模式采用盒约束牛顿投影（0–4 步）配合一环翻面回退，保证投影顶点不越出采样盒。三维 SDF 中，`SdfWindingNumber` 基于分层广义绕数（阈值 `0.5`），不强制水密并在开放网格上平滑退化；`SdfPseudonormal` 强制局部拓扑水密（否则 `OPEN_MESH_SDF`）；查询与构建模式不一致直接返回 `SDF_MODE_MISMATCH`。

#### 透明画序的取样对照

`rewrite` 在原位置替换笔画，保留所在组的透明度和裁剪。[隐藏笔的合成位置](#曲线可见性与局部画序)决定了黑线能否透过红色平面显色。把所有笔迹提到顶层，会使 `InScene` 与 `AboveFills` 得到同样的黑色。

用[可见性测试](../crates/mathdraw-core/tests/visibility.rs)中的 `sheet`、`scene` 和 `line` 构造 240 × 200 pt 正交视图。在 `z = 1` 放置不透明度 0.5 的红色平面，在 `z = 0`、`y = 0` 从 `x = −0.5` 到 `x = 0.5` 画宽 8 pt 的不透明黑色实线。两组均关闭扰动、加粗与重复描线。用 Poppler `pdftoppm` 和 librsvg `rsvg-convert` 将 PDF 和 SVG 渲染为 960 × 800 像素，在 (480, 400) 取线心 RGB。

| 隐藏笔 | 原画序 | 原位改写 PDF | 原位改写 SVG | 描边统一置顶 PDF 与 SVG |
| --- | --- | --- | --- | --- |
| `InScene` | 黑线 → 红面 | (111, 0, 0) | (112, 0, 0) | (0, 0, 0) |
| `AboveFills` | 红面 → 黑线 | (0, 0, 0) | (0, 0, 0) | (0, 0, 0) |

两个格式原位改写后的线心颜色都与各自直接导出原场景时一致。

#### 连写文字的几何精度

`JoinedRun` 先合并墨迹，再对整段应用同一变形。若各字形围绕各自的最低点倾斜，下伸相差 4 pt、斜率为 0.065 时，同一接点会错开 0.26 pt。共享基线后，先按纵坐标水平移动，再按新的横坐标垂直移动。相同输入点始终映射到相同位置。公式中的定位字形、分数线与矢量印章也共用一套变形。

[塑形器](../crates/mathdraw-core/src/mapping/text/shape.rs)确定字序与偏移。`shapeText → assetGlyphRun → regionFromAsset → regionComponents` 在守护进程中按[各字形的非零绕数](../crates/mathdraw-core/src/mapping/text/asset.rs)解释孔洞，再[求墨迹并集](../crates/mathdraw-core/src/operations/region2.rs)。Lab 按自然墨迹高度提取区域，将 `inkBounds` 的左、下偏移加回基线位置。这样能保留下伸和附标，也只需传回合并后的轮廓。

取[手绘海报](../lab/demos/SketchShowcase.hs)中的 `الرياضيات والهندسة`，用 Noto Naskh Arabic Bold、20.5 pt 从右向左排版。重复时句间放一个空格。关闭手绘扰动，对齐墨迹框，比较整段拼成路径后按 `FillNonZero`、`AssetFlattenSpec 12` 展平，与按文字资产默认精度逐字形展平后求并的结果。

| 样句份数 | 整段展平的总顶点数 | 逐字形展平求并的总顶点数 | 每份样句的对称差面积 |
| ---: | ---: | ---: | ---: |
| 1 | 1,254 | 3,669 | 1.79 pt² |
| 8 | 4,372 | 29,348 | 12.89 pt² |

两组每份样句都有 19 个连通分量和 5 个孔。对称差只计入仅被一组覆盖的面积，不能据此推算相对原始曲线的绝对误差。整段展平的容差随路径尺度增大，重复文字会影响单字精度。逐字形展平使精度独立于句长，代价是更多顶点和布尔运算。

### 纯矢量二进制动画格式 `MDVA` 的设计理由与编码策略

- **为何单独封装 `MDVA`（而非仅依赖 SMIL SVG 或 MP4）**：
  - 相比 **MP4/WebM**：纯矢量渲染在任意缩放倍率与 HiDPI 屏上保持锐利，保留逐顶点 Gouraud 渐变与精确矢量描边，且导出链路零外部视频编码器依赖。
  - 相比 **单文件 SMIL SVG**：SMIL SVG 适合 20–70 帧的轻量展示（如 README 首页三联 Showcase），但在 600–1200 帧、60 fps、每帧数千至数万图元的数学动画中，XML 文本与 DOM 节点数会急剧膨胀导致浏览器卡顿。
  - **`MDVA` v1.1** 采用二进制流式写出、按帧独立/GOP 参考帧差分压缩、随机拖动（逐帧差分最多解码目标和参考两帧，共享压缩块按组解码）以及零外部依赖的自包含 HTML Canvas 2×2 子像素播放器，并通过 `beginAnim` / `pushAnimFrame` / `finishAnim` / `abortAnim` 支持多工作会话并发提交乱序帧（强制仅创建会话可结束或取消，断连或中途出错时原子清理临时文件并保留旧目标文件）。
- **色带精度与播放器解压**。Rust 与 Haskell 共用写入器和 HTML 播放器。损失由调用方选择的几何化简、色带和坐标精度决定。编码器对所选精度下的指令做预测、差分和压缩。[`player.js`](../crates/mathdraw-export/src/html_anim/player.js) 使用浏览器原生 `DecompressionStream("deflate-raw")`，在解压前核对声明长度和预算，按块检查写入范围，超长时立即取消读取，结束时校验长度与帧 CRC。
  - [Haskell 马克杯](../examples/plain/haskell/mug_to_torus/MugSurface.hs) 按两种 UV 笔色分别建立无向邻接，在度为 2 的顶点接续，分支处断开，每条边只访问一次。整条参数线参与两轮曲面细分。每个椭圆阴影使用两段圆弧。[绘制参数](../examples/plain/haskell/mug_to_torus/MugToTorus.hs) 为正反面各 16 级亮度带、`gamma = 0.88`、片集不透明度 `0.52`、`RdoProfile 0.9 1.0 0.045`，两端文件均以 `mdvaCoordScale = 2` 表示半点坐标。该取值限于示例。
- **已落地的无损编码优化与实测对比**：
  - 写入器、Rust 读取器与 HTML 播放器均支持**参考帧差分**与**网格线端点索引（`0x23`）**，按能力位显式声明，逐帧按实际压缩长度在基线与候选间择优，严格保持坐标、画序、透明分组与 CRC。
  - 600 帧（60 fps、960×720 pt）实测体积降幅：双球自包含 HTML 由 `9.85 MB` 降至 `2.22 MB`；形变曲面 + UV（28×14）由 `9.33 MB` 降至 `4.52 MB`；48×24 由 `24.81 MB` 降至 `9.65 MB`。
  - 通用压缩器对照表明，在复杂三维动态网格（如 600 帧原始 Gouraud 马克杯 `89.56 MB`）上仅将 DEFLATE 换为 Zstd 难以跨越量级差距；真正有效的途径是**无损结构压缩**（批内折线坐标字典、同色相邻不透明三角形区域合并、已有色带边界提取）或在上层显式通过 `transformBox`（`makeBands` + RDO）控制几何密度。

### 已知边界

- 密集循环和自交透明壳仍可能增加切分片段。不同透明模式会改变闭合体前后壁的合成效果。检查分层行为时应保留半透明和全不透明两类场景。
- 每条无向边恰与两面关联只是局部条件。水密性仍需关注朝向、顶点邻域和自交。布尔后的多来源网格没有统一参数域，焊接可能合并不连续的角点属性。
- 参数面折叠、重叠或极点会造成 UV 反查多解。贴面导入受 `Asset2D` 的表达范围约束，复杂滤镜、蒙版、嵌套透明组可能简化。屏幕标记的锚点测深不覆盖整个标记面积。
- **PDF Type 4 的轮廓精度**取决于输入三角网格、阅读器的矢量裁剪抗锯齿及缩放倍率。连续面可以合批，颜色突变处独立裁剪，只合并能安全同时绘制的区域。分区不会把低面数网格拟合成曲面，也不会恢复输入中缺失的几何。极细特征仍受几何容差、坐标量化和设备采样限制。遮挡密集或颜色跳变多的场景会增加片段、PDF 体积和导出耗时。
- PDF/SVG 以出版用矢量着色为目标。物理 PBR 和光追由使用 GLB 的下游处理。不同阅读器及缩放设置会影响边缘抗锯齿。SVG 发丝线以 `non-scaling-stroke` 处理视口变换，并按屏幕分辨率分档补偿 CSS 像素与设备像素之间的比例。打印和不支持媒体查询的查看器使用原始 SVG 笔宽。

## 回归与性能记录

| 现象与原因 | 修复和复现入口 |
| --- | --- |
| 排线端点在边界上，但弯曲、圆端帽和宽笔仍可能越界。 | [`regionProbe`](../lab/test/Regressions.hs) 用 5 pt 宽的笔画覆盖四种布尔结果、孔中岛和 2 pt 窄桥。[`check_region_ink`](../lab/scripts/check_lab.py) 在 PDF、SVG 上逐像素核对实际覆盖，排除一像素的抗锯齿边界。 |
| 逐字倾斜以各自最低点为原点，两个字形相差 4 pt 的下伸会将接点错开 0.26 pt。零抖动时仍改变轮廓。 | [`joinedArabic` 和 `shapedText`](../lab/test/Regressions.hs) 核对单句、八次重复、脚本推断、附标、纯空白和拉丁、中文、希伯来文。两种扰动均为零时核对原坐标。`formulaInk` 检查字形、描边和缩放印章。手绘公式见[第 28 号示例](../lab/demos/SketchShowcase.hs)的第 02 栏 E 行。 |
| `28_sketch_showcase` 的映射箭头只剩一小段斜线。`mapArrow` 将箭头尖当成普通填充区域，长 0.20 的三角形经间距 0.18 的排线处理后几乎消失。 | [Euclid](../lab/src/MathDraw/Lab/Euclid.hs) 用 `EuPolygonMark` 表示实心标记，与普通多边形共用绘制入口。`sketchEuclid` 保留标记，仍处理箭杆和普通填充。[Lab 回归](../lab/test/Regressions.hs) 在嵌套裁剪中对照四种填充和同尺寸普通三角形。单页 PDF、SVG 及合册第 117 页的第 04 栏保留实心箭头。 |
| 先消隐再编号会误选曲线，重复排版时可能改到另一个面板。 | 投影前标记输入序号，按布局路径定位。见 [visibility](../crates/mathdraw-core/tests/visibility.rs)、[TransformSpec](../haskell/test/TransformSpec.hs) 的空曲线、重复对象和右侧面板对照。 |
| 叠放改变原生面片的合批，改写移出了玻璃或裁剪组。 | [box_program](../crates/mathdraw-export/tests/box_program.rs) 对照原图、空变换、局部改写与两次回调，检查组透明度、虚线相位和未改动资源的共享。 |
| 裁掉表面后粗端帽、三次曲线和网格边越过挡板，接续点又截掉绕回的前景。 | [笔迹边界检查](../crates/mathdraw-export/src/transform/edit.rs) 依据实际笔宽、控制点和原始遮挡轮廓局部裁剪。[回归](../crates/mathdraw-export/tests/box_program.rs) 覆盖斜边、粗笔、回环、接续与网格。 |
| 量化后误差超过预算，圆弧产生阶梯。累计色带重复排线，小连通域剔除后留下孔。 | [拟合测试](../crates/mathdraw-export/src/transform/rdo_fit.rs) 验证零误差、量化端点和圆弧。按带取可见差集，按完整连通分量筛面积。[区域回归](../crates/mathdraw-export/tests/transform_compact.rs) 检查窄缝、孔、孤岛和强色差。 |
| 折返排线跨过方孔，500 pt 高的区域只画了前 400 行。 | [SketchMath](../lab/src/MathDraw/Lab/Internal/SketchMath.hs) 按半开区间求交，检查连接线的完整区间。[Lab 回归](../lab/test/Regressions.hs) 检查孔中岛、闭合和最后一行。[跨格式取样](../scripts/audits/check_transform_ink.py) 从 `MATHDRAW_LAB_ARTIFACTS` 指定的目录读取 LabSpec 输出，核对 PDF、四帧 SVG 和 HTML 播放器中的排线与留白。 |
| 单精度浮点与超过 65,535 项的消息不能完整回读，失败回写可能留下未完成的结果。 | [MessagePack](../haskell/src/MathDraw/Wire/MsgPack.hs) 处理浮点与长容器，发送前检查帧长。[事务测试](../haskell/test/TransformSpec.hs) 验证回调错误、微小预算与失败后的源盒复用。 |
| 球面外翻的同一源面在消隐切片后重新取均色，等色透射区写出大量独立路径。 | [SVG 测试](../crates/mathdraw-export/tests/svg_output.rs) 核对切分前的源面颜色、共边消去、重叠次数和原精度。21 帧展示由 4,613,034 降至 2,078,946 字节。 |
| Lab 证明器把微小常数近似成零，误证 `5e-7` 与 `9e-7` 等长、面积行列式为 5 的三点共线。 | 每个有限输入先按实际二进制值转成有理数，再做平方与清分母。多项式系数和指数使用 `Integer`。[`geometryChecks`、`proofChecks`](../lab/test/Regressions.hs) 覆盖相邻浮点数及平方会溢出或下溢的长度。 |
| 共圆行列式也会在共线或重合时消失。伪除的首项系数可能为零，部分表达式假设未参与证明。 | [`GeoProof`](../lab/src/MathDraw/Lab/Internal/GeoProof.hs) 检查假设和非零条件，区分已证明、附条件和未证明。[`proofChecks`](../lab/test/Regressions.hs) 对比正方形与共线点，[`runGeometricSceneTests`](../lab/test/LabSpec.hs) 核对 Varignon、Euler 和 Simson 的证明状态。 |
| 消元时直接要求首项系数非零，导致合法构型被排除。正面积和共线同时作为前提时也可能得到 QED。 | [标量回归](../lab/test/Regressions.hs) 对照 $xy=0$ 和再加入 $(x-1)y=0$ 后的结论，核对符号、矛盾与除法定义域。[`runConjectureTests`](../lab/test/LabSpec.hs) 要求 Euler、Simson 完整证明。另测三种直角、三心重合与圆周点落在顶点的构型。 |
| 固定值小于数值容差时，迭代可能在零初值处提前结束。坐标归一化也可能把原点选择误当成绝对位置。 | [`scalarChecks`、`domainChecks`](../lab/test/Regressions.hs) 验证固定值 $10^{-200}$ 的平方非零，并分别检查自由点和固定点的绝对坐标目标。 |
| 无未知数的矛盾等式、含 NaN 的残差及超出指定容差的近似解都可能被接受。编号相同的无关变量可能被混用。 | [`geometryChecks`](../lab/test/Regressions.hs) 检查常量等式、交换非法约束顺序、冲突固定值和跨声明引用。求解和读值先验证变量声明，求解后按原始约束重新计算有限残差，严格使用 `scTol`。 |
| 反向三角形的内点判定不同，退化多边形通过凸性检查。重合圆或零半径点通过相切检查，小尺度的非共圆点也可能通过检验。 | [`geometryChecks`](../lab/test/Regressions.hs) 检查两种绕向、自交、零面积、退化圆和同一构型的多种尺度。按多边形绕向逐边检查所有顶点，单独验证相切的定义域，共圆残差按相对坐标归一化。 |
| 平行线、圆外直线和退化三角形会得到虚构的交点或中心。短方向向量使投影和反演偏移。 | [`intersectionChecks`](../lab/test/Regressions.hs) 检查相切、双交、无交、反演极点及单位圆盘测地线。构造先用精确行列式、判别式和分母分类，根式按尺度求值，无法构造时返回 `ConstructionError`。 |
| 正交共轴圆系示例将分布在两组圆上的 32 个点描述成全在同一个圆上。 | [`checkPencils`](../lab/test/Regressions.hs) 直接读取[示例构型](../lab/demos/CoaxialPencilsShowcase.hs)，数值核对每圆 8 点、每点在每组中恰落在一个圆上，跨组的 16 对圆满足正交关系。 |
| 自动范围会截断陡直线，固定的断点留白会吃掉短区间，不同刻度显示同一数字。变号还会改变鞍点格的连线。 | [`plotChecks`](../lab/test/Regressions.hs) 检查 `3000x`、短区间、窄刻度、双线性鞍点和变号。先取有限样本估计尺度，按断点邻域留白，用有理步长生成刻度，用双线性判别式选取连线。 |
| 扩散曲线的小网格采样使用了另一组尺寸。非等距网格两侧的颜色互相覆盖，丝带末段丢失，超大维度会使分配尺寸溢出。 | [`Grid`](../lab/src/MathDraw/Lab/Internal/Grid.hs) 绑定形状、实际步长和连续数组。分配前用 `Integer` 检查字节预算，三类场共用加权迭代。[`diffusionChecks`、`ribbon`](../lab/test/Regressions.hs) 验证 8×8 取色、反转对称、调和场、64 KiB 预算拒绝及 40、64、220 列的终点。 |
| 三维场混合会截短缓冲区，等长但形状不同的场也能合并。正交取景只看宽高，偏心物体会移出画面。 | [`fieldChecks`、`framing`](../lab/test/Regressions.hs) 检查不完整样本、网格边界与维度、偏心球和相机背后的场景。`Field3D` 绑定规格和数据。相机按联合墨迹居中、退避并复测四边留白。 |
| 裁剪组中的自动标签被丢弃，奇偶填充静默忽略不支持的子项。 | 在所属裁剪组内递归排版并验证闭合边界。[`nestedLabel`、`invalidBoundary`](../lab/test/Regressions.hs) 比较实际 SVG 并检查 `LAB_EVEN_ODD` 诊断。 |
| 公式请求中途取消会把迟到的应答交给下一个请求。动画协调线程退出后工作线程可能仍在运行。 | 每次请求和应答共用会话锁，中断后关闭失去同步的会话。动画工作线程随导出作用域结束并等待清理。[`formulaSession`、`workerCancellation`](../lab/test/Regressions.hs) 使用延迟应答进程和阻塞线程复现。 |
| Lab CLI 的 `.SVG` 可能实际写成 PDF。双文件发布的第二次替换失败后，旧 PDF 已经丢失。 | 统一扩展名，发布前校验全部临时文件和目标，部分替换失败时恢复原有文件。[`check_cli_formats`、`check_publication`](../lab/scripts/check_lab.py) 解析 XML，模拟第二次替换失败并核对有无旧文件两种情况。 |
| 独立 GHC 注册的公开模块与 Cabal 不一致，监视模式漏掉子目录依赖。手册和验收摘要的固定计数掩盖了漏项。 | 两种构建都读取 Cabal 清单。`ghc -M` 提供本地导入关系。[`check_lab.py`](../lab/scripts/check_lab.py) 验证公开导入、内部模块隐藏、嵌套文件修改与编译错误恢复，按名称核对测试和手册，按 `review_jobs()` 统计样张。 |
| 三维 SVG 按原始画序逐面写入，背面和被几个前面联合遮住的区域仍占用大量路径。 | 直接导出和叠放网格共用覆盖计算。[`a_jointly_hidden_face_disappears_but_a_visible_corner_keeps_its_source`、`disjoint_paints_can_share_a_path_but_crossings_keep_their_order`](../crates/mathdraw-export/tests/svg_output.rs) 核对完整遮挡、露出一个网格的角和交叉画序。 |
| 密集网格的内部共边分别抗锯齿，低倍率时本该全黑的区域变灰。仅消掉共边还可能封住小孔。 | 同色面消去内部边，多色面按可见色铺底并整批裁剪。[`a_hole_survives_half_edge_cancellation`](../crates/mathdraw-export/tests/svg_output.rs) 检查内外环。[`benchmark_svg.py --check-grid`](../scripts/audits/benchmark_svg.py) 在三种密度和三档倍率下要求中心取样区每个像素均为不透明黑。 |
| 重复的文字轮廓和描边属性占用大量 XML。直接把路径连起来会改变端帽、虚线相位和半透明叠加。 | 字形复用原始轮廓，路径共享可继承的样式。[`repeated_letters_share_outlines_across_sizes_but_keep_each_placement_and_ink`、`sharing_pen_attributes_keeps_stroke_caps_dash_phases_and_independent_alpha`、`overlapping_glass_shares_ink_but_each_face_is_composited_in_order`](../crates/mathdraw-export/tests/svg_output.rs) 以及[网格边回读](../crates/mathdraw-export/tests/export_regression.rs)检查实际绘制次数和位置。 |
| 叠放网格在导出时也要建立覆盖索引。只在投影时检查预算会漏掉这次申请。 | [SVG 与 PDF 预算测试](../crates/mathdraw-export/tests/svg_output.rs) 用 1,024 个面和 64 KiB 场景上限检查导出失败及错误内容。 |
| SMIL 组装重新解释绝对和相对坐标，可能量化视口、改变子路径起点或让不同帧引用同一个资源。 | [逐帧测试](../scripts/tests/test_review_svg.py) 检查视口、原始路径、独立引用和动画元素。 |
| 渐变区能同时绘制但相距很远，合成一个大裁剪框后，阅读器要给中间的空白也着色。直接按距离重排又可能颠倒相邻色区的先后关系。 | 按可见范围选取满足画序的合批位置。[`distant_patches_use_local_clips_but_keep_the_complete_sampling_window`、`separated_fans_share_local_paints_without_reordering_their_seams`](../crates/mathdraw-core/tests/gouraud_outline.rs) 分别检查远离的色块、扇形接缝和完整取色范围。 |
| 同一复杂轮廓直接包住一串独立着色，阅读器可能为每个色区重复处理外轮廓。 | [`a_shared_silhouette_is_applied_to_one_call_per_layer`](../crates/mathdraw-export/tests/pdf_shading_b.rs) 回读不透明和半透明十二色扇形，确认一次外裁剪和一次 Form 调用。[`raster_keeps_alpha_in_both_exports`](../crates/mathdraw-export/tests/export_regression.rs) 核对同一图像在组内复用两次且只登记一次。 |
| 简化窄环可能丢失仍占一个网格的角点，真正没有覆盖的裁剪区仍携带整份渐变数据。 | [`a_ring_that_spans_one_grid_cell_keeps_its_four_corners`](../crates/mathdraw-export/src/pdf/drawing.rs) 核对四个角点，[`an_empty_quantized_clip_has_no_shading_resource`](../crates/mathdraw-export/tests/pdf_shading_b.rs) 对比量化后消失和保留的两个窄条。 |
| 边色平缓时仍逐边三分，而且一部分补色面会被同一位置的真实面完全覆盖。 | [`a_gentle_rim_uses_the_original_domain_vertices`](../crates/mathdraw-core/tests/gouraud_outline.rs) 检查取色域由 14 片减到 8 片，[`the_surface_replaces_the_domain_face_with_the_same_corners`](../crates/mathdraw-export/tests/pdf_shading_b.rs) 回读 16、24、32 位坐标，确认 7 片补色和 1 片真实渐变。窄缝与尖角另有反向用例。 |
| 轴承高光和右侧肩面有细缝。共边两侧分别裁剪后，半覆盖像素透出后方第三种颜色。关闭描边仍可复现，改变底色时细缝跟着变色。 | 从可见片段确定相邻颜色，只让共边的一侧裁剪。[`two_foreground_colours_share_one_antialiased_boundary`](../crates/mathdraw-core/tests/gouraud_outline.rs) 检查两侧的底色归属。[`check_bearing`](../scripts/audits/check_type4.py) 在 8、16 px/pt 检查高光和肩部，像素低于两侧的最大色阶差分别从 46、17 降至 4、1。 |
| 多语种拉伸文字的金色侧壁出现成排虚线。同一长边上有多个相邻色区，统一铺底会让背面的深色从分段之间漏出。 | 在相邻色区的端点处分段，按段确定可延伸方向。[`a_junction_changes_the_owner_along_a_single_edge`](../crates/mathdraw-core/tests/gouraud_outline.rs) 检查长边两段的不同归属。[`check_extruded_text`](../scripts/audits/check_type4.py) 在三个侧壁、两档缩放下测得异常暗差最大值由 40 降至 1 个色阶。 |
| Tuning 示例的环面虚线在圆锥后消失。轮廓已通过宿主测深，安排隐藏笔时又以未偏移的中点命中自身，线段被放到宿主背后。 | 保留自身和外物的测深结果。[`a_smooth_outline_behind_glass_is_not_obscured_by_its_own_support`](../crates/mathdraw-core/tests/visibility.rs) 分别检查半透明和不透明宿主。[`check_tuning_outline`](../scripts/audits/check_type4.py) 在 10 px/pt 下从 0 段恢复为 4 段，宽 25、29、29、27 像素，仍按圆锥的透射率合成。 |
| Boy 曲面的 UV 线断开、悬空。示例的曲面和线各自采样解析函数，直线弦会穿入或离开离散三角面。Costa 曲面还单独裁了参数线。 | [三联图](../examples/plain/haskell/DiffGeomTriptychDemo.hs) 让 Boy 经纬线直接引用三角网格顶点，对径重合的边界只绘一次。Costa 同时插值三角面上的参数和坐标，再从裁剪后的面取等参线。[`check_boy_grid`](../scripts/audits/check_type4.py) 在前景两段经线分别按 6、12 px/pt 扫描，缺线行数从 21、43、43、87 降到全 0。真正被另一层遮住的区段仍参与测深。 |
| Costa 曲面斜边和转角处有亮点。边界逐段外移时，斜边的法向覆盖不足，尖角处也可能留下空白。 | 将每段轮廓作为三角剖分的约束，角点与面片共用坐标。[`an_oblique_edge_covers_the_pixel_centre_near_a_sharp_turn`](../crates/mathdraw-core/tests/gouraud_outline.rs) 逐度旋转并检查两端，[`occluding_front_faces_have_a_separate_antialiased_clip`](../crates/mathdraw-export/tests/pdf_shading_b.rs) 回读尖端周围的取样覆盖。[`check_costa_fill`](../scripts/audits/check_type4.py) 在 2、3 px/pt 下测得局部异常亮差由 146、96 降至 14、22，另查 4、5、6、8、12 px/pt。 |
| Hopf 纤维交叠处和 Costa 下缘仍有白缝。窄通道两侧的边色按间距收窄，留出了没有颜色的取样点，局部裁图未覆盖这些位置。 | [完整取色区域](../crates/mathdraw-core/src/visibility/shading_domain.rs) 保留两侧的颜色和顶点。[`check_triptych_colours`](../scripts/audits/check_type4.py) 对三幅彩色曲面逐像素比较原倍率与 4×4 子采样均值。0.5 px/pt 下，Hopf、Costa、Boy 三通道同步偏亮的最大值分别从 127、164、108.69 降至 40.81、6.88、11.31 个色阶。 |
| 缩小后渐变表面密布白点，放大后消失。像素部分落入矢量裁剪区，但中心可越出固定宽度的着色带，露出背景。 | [低倍率取样和带孔小环测试](../crates/mathdraw-core/tests/gouraud_outline.rs) 检查整块面板有色且裁剪孔仍在。[`check_triptych_coverage`](../scripts/audits/check_type4.py) 将渐变顶点及纯色区统一改黑，与同一外轮廓直接填黑逐像素比较。0.5 px/pt 下 Costa、Hopf、Boy 分别有 3,014、2,312、401 个差异像素，修复后在 0.125 至 4 px/pt 的十档倍率下均为 0。 |
| Kepler 外壳底部透出内部经线。同一个不透明批次的前后面互相遮挡，整条边的平均深度无法确定折叠处的可见范围。 | 在投影线段与三角形的交集上比较两端深度，跨越等深点时只保留近侧。回归 [`a_folded_opaque_grid_hides_its_own_far_edges`](../crates/mathdraw-core/tests/visibility.rs) 检查两侧边保留、中央远边消失。 |
| GridOccluders 的小球和方块明明在环面背后，却又出现在前景。参与遮挡循环的网格被完全裁空后，组装器仍写出了原始几何。 | 只用可绘片段生成填充和网格边，轮廓独立测深。回归 [`fully_clipped_mesh_does_not_reappear_in_front_of_an_opaque_cycle`](../crates/mathdraw-core/tests/visibility.rs) 检查被完全遮挡的网格没有输出。 |
| Lab 的 TorusKnot 红管被透明带的前后关系切成三块。三次独立裁剪让共边重复抗锯齿，纯黑填充也能复现白缝。 | 连续绘制不透明底面，只裁前方的透明覆盖。回归 [`crossing_glass_never_splits_the_opaque_base_into_separate_composites`](../crates/mathdraw-core/tests/visibility.rs) 检查底面完整性和交点两侧的覆盖。[`check_knot_fill`](../scripts/audits/check_type4.py) 在每点 6 和 12 像素下测得红管内部绿色通道相对四邻的最大正偏差从 49.75 和 47.00 降到 7.75 和 8.75。 |
| SurfaceSplit 中图的橙色件左下缘与底部背弧没有虚线。示例只把不透明外物当作遮挡物，橙色件也未指定隐藏笔。 | [示例](../examples/core/haskell/SurfaceSplitDemo.hs) 用 `outlineVisibility = HiddenLine` 判断遮挡，橙色件选 `AboveFills`，蓝色件保留 `InScene`。[`check_split_outlines`](../scripts/audits/check_type4.py) 在两处各检出 18、15 段虚线，原页均为 0 段。 |
| SectionIntersection 中图的金色虚线随网格分批改变明暗。发布版与 `a71982a` 使用相同示例源码，发布版在橙色件之后绘制隐藏线，后者在橙色件正面之前绘制。 | 内核按实际遮挡与每支隐藏笔安放线段。回归 [`curves_and_outlines_place_each_hidden_pen_at_the_same_depth`](../crates/mathdraw-core/tests/visibility.rs) 交换曲线和轮廓的合成位置，核对画序、笔透明度和虚线长度。[`testHiddenPens`](../haskell/test/DualSpec.hs) 核对两类节点的协议字段。[`hidden_outlines_use_the_same_paint_order_in_pdf_svg_and_animation` 和 `hidden_dash_phase_survives_glass_layer_changes_and_color_samples`](../crates/mathdraw-export/tests/export_regression.rs) 核对 PDF、SVG、动画显示列表的画序及带顶点色的虚线相位。 |
| 球面外翻 `s35` 约 2.64 MB，MuPDF 重绘却要 16 秒。同层渐变平移到一个大流，每次局部裁剪都重新读取整流，单流最多执行 173 次。大面积透明缓冲还放大了缩放开销。 | 按绘制区写入原位着色流，透明组取局部边界，直接压缩顶点记录。[`a_colour_fan_never_replays_the_other_sectors` 和 `a_small_transparent_patch_does_not_allocate_a_full_page_group`](../crates/mathdraw-export/tests/pdf_shading_b.rs) 检查实际顶点访问次数和透明组边界。[实页审计](../scripts/audits/check_type4.py) 沿页面及 Form 资源表统计调用。 |
| 球面外翻的蓝色和橙色曲面内出现亮色三角边。局部遮挡把整片面移进不同透明组，共边像素被分开混合。相邻切点的微小误差还会使后续穿越漏判。 | 按前方实际覆盖分层，用原始切割平面和有限线段判断弦的相交。回归 [`a_partial_translucent_fold_keeps_the_uncovered_neighbours_in_one_layer`](../crates/mathdraw-core/src/scene/order.rs)、[`a_shared_cut_vertex_does_not_hide_the_next_crossing`](../crates/mathdraw-core/src/scene/face_partition.rs) 和 [`check_eversion`](../scripts/audits/check_type4.py) 的两档缩放、三块内部区域。 |
| 裁剪后的长边与对面多条短边各自取整，连续面内产生细孔。遮挡还会把原本连续的面误分到不同色区，重复写入边色。 | 在求并前统一分段，按原始渐变判断连续性。[`split_edges_do_not_cut_holes_into_a_continuous_surface` 和 `a_hidden_diagonal_needs_no_new_rim_on_either_side`](../crates/mathdraw-core/tests/gouraud_outline.rs) 分别检查一条长边对六条短边、遮挡物跨过共边。 |
| 锥体尖端被裁掉，斜边偶见单个白点。逐顶点判断近共线会累积误差，边色单独合并内侧边又会令扫描线漏一个像素。 | 检查整段弦高，内边和真实面共享分段点及源坐标。回归 [`a_densely_sampled_circle_keeps_its_silhouette`](../crates/mathdraw-export/src/pdf/drawing.rs)、[`a_constant_rim_keeps_every_edge_it_shares_with_the_surface` 和 `rim_and_mesh_use_identical_positions_after_the_outline_union`](../crates/mathdraw-core/tests/gouraud_outline.rs)。[`check_cones`](../scripts/audits/check_type4.py) 用 8 px/pt 对照已验收的第四图。 |
| Kepler 的镂空框架和半球被裁成大量小色区。为纯色底层的外扩路径保留可见轮廓的全部小数精度，使 `07` 和 `07-single` 分别增大 9.71% 和 9.77%。 | [只简化外扩部分](../crates/mathdraw-core/src/visibility/paint_coverage.rs)，再与真实色区求并。用[压力集](../scripts/audits/check_type4.py) 逐份验证 6% 上限。 |
| 同色小岛逐一描边，着色器重复编码能直接填充的区域。交错排列的连续三角形也重复写入同一条边。 | 同色岛共用一条填充路径，按量化后的共边接续面片。[`closely_spaced_solid_islands_keep_their_gaps_in_one_fill`](../crates/mathdraw-export/tests/pdf_shading_b.rs) 检查一次填充保留 32 个环，[`interleaved_faces_on_one_sheet_use_their_shared_edges`](../crates/mathdraw-export/src/pdf/mesh_shading.rs) 检查 10 个三角形只用 12 条顶点记录。 |
| 七份压力 PDF 的着色流数未变，体积增幅却超过 6%。直线用三次曲线写出，投影路径重复长小数，同色弧段逐段写入边色梯形。 | 统一路径网格和直线表达，纯色连通区共享一次填充。[`export_regression.rs`](../crates/mathdraw-export/tests/export_regression.rs) 对照直线、球面三次曲线和跨透明层的虚线相位。[`a_uniform_disc_needs_one_fill_and_preserves_every_boundary_knot`](../crates/mathdraw-core/tests/gouraud_outline.rs) 检查原轮廓及外侧覆盖。[逐文件预算](../scripts/audits/check_type4.py) 覆盖 48 份 PDF。 |
| 等值带的可见三角形在公共顶点附近有微小明暗差，等值线在同一边上出现两个交点。投影细缝把一个带孔色块拆成四个外环。 | 共用可见单元，按色带间隔统一近似采样，按几何精度闭合细缝。[`transform_compact.rs`](../crates/mathdraw-export/tests/transform_compact.rs) 核对单一交点、强分界、真实孔洞的方向与面积、显式裁剪、零量化和闭合边。 |
| 透明片集在首层填充外重复整条边界，UV 曲线按短边反复起笔，帧内重复坐标多。 | [`transparent_sheet_has_one_domain_and_keeps_clipped_edge_ink`](../crates/mathdraw-export/src/transform/mod.rs) 同时检查无边线和有边线的片集。参数线按拓扑接续，[样片体积检查](../scripts/lib/animations.py) 分别限制 MDVA 与 HTML，[逐帧检查](../scripts/audits/check_animation.js) 验证透明组、色带、阴影和三种描边。 |
| HTML 播放器检测原生解压能力时递归调用自身。实际解码未进入平台解压器，HTML 还内嵌一整套重复实现。 | 直接使用有长度限制的原生流式解压。[`mdva_compact.js`](../crates/mathdraw-export/tests/mdva_compact.js) 记录真实调用，验证声明长度偏大、偏小及 CRC 错误。[`wrap_html_cli.rs`](../crates/mathdraw-daemon/tests/wrap_html_cli.rs) 验证打包的脚本和内嵌字节。 |
| 单网格双管在 38,126 个三角形时按单一深度近似，13,838 个内部采样中有 355 处远面盖住近面。 | 只在真实交集上比较深度，按需切分。回归 [visibility_red_green.rs](../crates/mathdraw-export/tests/visibility_red_green.rs) 的 `single_mesh_parallel_tubes` 误差点归零，`separated_tubes_preserve_depth_across_mesh_boundaries` 另验严格分离的双管及输入顺序。 |
| 40 片穿插面与三面循环共存，按平面数截断后有 246 / 8,193 个内部采样错误。 | 在局部凸单元上依次处理遮挡约束，回归 `dense_penetration_and_three_cycle` 的两个采样边距均无翻转或漏画。`deep_visibility_cycle_uses_a_heap_stack` 覆盖 50,000 面循环。 |
| 密集交叉管道的工作量超出请求预算，调用方仍拿到成功结果。 | `crossing_lattice_enforces_the_requested_byte_budget` 验证默认预算渲染正确、64 KiB 明确失败并校验用量字段。[DualSpec.hs](../haskell/test/DualSpec.hs) 复用已渲染几何验证预算随视图传递，历史缓存不能绕过限制。 |
| `HalvorsenAttractorDemo` 管道弯折处交替出现前后壁色块。用原网格在 1760 × 1760 采样，549,985 个内部点中原有 10,717 个深度翻转。 | 按面建立遮挡关系，保留正确顺序的整片，仅切开局部倒置部分。相同深度对照误差点归零。[check_type4.py](../scripts/audits/check_type4.py) 在 10 个弯折处读取 RGB，旧图最大偏差 108 色阶，验收上限为 16 色阶。 |
| MuPDF 中交叉管出现细白锯齿。可见片段虽不接触，亮色边的延伸仍可能跨过中间窄面进入暗色区。 | 将源面的真实交叠和相邻色区的掩模范围纳入分区约束。回归 `a_thin_intervening_facet_cannot_bring_the_light_rim_into_the_dark_field`。Halvorsen 交叉处 12 px/pt 对照 4×4 子采样，偏亮超过 64 色阶的像素由 43 降至 0。 |
| `stackBoxes` 叠放纯色背景后，每个原始网格批次单独结束合批，圆柱样例产生 486 个 Type 4 流。 | `stacking_a_background_preserves_opaque_runs_and_paint_barriers` 对照直接导出与原始三角形叠放，并验证中间路径仍会断开合批。圆柱样例保留圆角灰底，背景用普通路径填充。 |
| 轮廓分区重复存储被遮挡切开的渐变和多层边色。即使流数很少，Halvorsen 仍达 28,663,360 字节。 | 每个可见源渐变存储一次，同一色区共用取色范围，复用量化后颜色与坐标完全一致的共边。见 `occlusion_fragments_share_one_original_affine_field`、`b1_production_pdf_readback_quantization_and_negative_control` 及五份矢量样例审计。 |
| `09-gouraud-800-2048` 含 128 万个投影面。顶点着色复制了整份几何，缓存还把网格数组乘二估算临时 BVH。加上面板共需 581,646,584 字节，超过默认的 512 MiB。 | [网格缓存回归](../crates/mathdraw-daemon/src/cache.rs) 检查共享、写入隔离、缓冲容量、最后一次释放和差一字节时拒绝面板。原始网格占 145,017,232 字节，着色增加 8,388,608 字节，面板增加 194,561,032 字节，合计 347,966,872 字节。`python3 -B scripts/render_stress.py --full --figure 9 --format pdf --warm 1` 复验冷、热会话。PDF 为 2,885,008 字节，和修复前放宽缓存生成的文件逐字节相同。 |
| 压力图报告把每次 RPC 后的缓存快照相加，同一块内存随请求次数重复计入。 | [统计回归](../scripts/tests/test_review_assembly.py) 构造独占字节和共享字节分别在不同时刻达到最大值的序列。`cache_peak_bytes` 取同一快照内两项之和的最大值，条目和引用数取自该快照，请求字节和耗时仍按调用累计。 |
| 圆管浅斜交界和 Chmutov 中图孔缘在同一流内呈台阶。同为正面的近缘与远壁被合成了一个外轮廓。 | `coverage_layers` 先解析可见片段，`shading_regions` 分开颜色跳变的共边。回归 `occluding_front_faces_have_a_separate_antialiased_clip` 覆盖单网格和跨网格。维护者另确认 `BlenderUvSphereDemo` 的 UV 格点黑球轮廓平滑。 |
| 圆管穿过玻璃时，交界两侧同时切开导致竖管出现缝隙，横管与竖管交接处出现台阶和裂口。 | 先画完整不透明底面，再合成位于它前方的透明区域。回归 [`crossing_glass_blends_once_over_an_unbroken_opaque_base`](../crates/mathdraw-export/tests/export_regression.rs) 核对合成次数，另检查 [joints](../smooth_Type4_outline/evidence/joints.png) 与 [tubes](../smooth_Type4_outline/evidence/tubes.png)。 |
| Chmutov 孔缘有短灰线，右图右孔顶部及侧缘也会出现细线。相邻轮廓的延伸颜色可能覆盖对侧。 | 相对边在同一个取色域内沿角平分线分界，各区内部由真实面片覆盖。回归 `narrow_opening_preserves_both_nearby_rim_colours` 和[孔缘的 6×6 子采样对照](PDF_TYPE4.md#如何复验)。 |
| 圆管高光内部出现两个暗点。简化共线顶点会丢失渐变转折，补色也可能盖住真实高光。 | `outline` 保留共线分段，各分区先铺边色再绘真实渐变。回归 `straight_rim_keeps_a_highlight_between_two_dark_ends` 和[两处高光的审阅截图](../smooth_Type4_outline/evidence/tubes.png)。 |
| Core `Type4ClipStressDemo` 第四图的锥底与侧壁只共边，没有投影面积重叠，按重叠拆分仍有锯齿。 | 检查共线边的重合区间及两端色差。回归 `creases_split_even_without_area_overlap_in_meshes_and_raw_overlays` 覆盖网格和原始三角形叠层，并保留锥底与邻锥接触处的像素检查。 |
| 球体轮廓外侧出现间断的深色弧线。仅共享一个顶点的不同曲面会互相借色。 | `edge_colors` 对整条轮廓段选择同一源边。回归 `grazing_contact_does_not_transfer_colour_across_a_vertex` 与 [sphere](../smooth_Type4_outline/evidence/sphere.png)。[实页检查及三种阅读器的接缝对照](../smooth_Type4_outline/README.md#复验)覆盖当前导出。 |
| 半透明环面（`PerSheetGroup`）环绕圆锥时正面出现多边形白缝（透明度与消隐示例第一图）。原画序将同一正面的侧翼与中心拆成多个独立透明组。 | `face_pool::link_scope` 连接同一透明片集，`face_resolve` 按作用域统一调度。回归 `near_flank_stays_with_the_front_center_across_an_intervening_sheet`。 |
| Type 4 渐变极掠射圆锥底缘出现深色锯齿，底缘共顶点处曾误取暗色背盖。 | `edge_colors` 按前景优先匹配整条源边，回归 `bleed_skirt_samples_frontmost_triangle_at_shared_rim_vertex` 及 `Type4ClipStressDemo` 第四图。 |
| 3D 圆锥箭头侧面轮廓在锥尖附近出现约 `2 pt` 断口（`SignpostDemo` / `04-default` 的 `F_{z1}`、`w_z`、`b_2`），以及示例内 `x_1`/`z_1`/`F_{z1}`/`b_2` 箭头三维穿模埋入招牌或钢柱导致轮廓遮挡与底缘咬口。 | `visibility/silhouette.rs::extend_crease_chain` 在连接点法线反向（$\mathbf{n}_1\cdot\mathbf{n}_2 \le 0$）处立即断链，避免跨锥尖插值翻转法线触发自遮挡；同步修正 `examples/{plain,core}/stress/SignpostDemo.hs` 中 `yf = -0.305`、`fz1Arrow`（`y = -0.30`）与 `dimB2`（`y = -0.255`）的三维净空。单测见 `cone_marker_horizon_has_no_near_apex_gap`；MuPDF 1600 dpi 全箭头验收清零。 |
| 近相切双球 SSI 交线绕两圈或纯数值后备误判小环。 | `ssi.rs` 预测-校正联合限制投影改变量与切向转角，按起始切向法平面判闭；48 组复测中 24 组正则交圆全部单支闭合无折返，假环清零。 |
| 半透明 `PerFacet` 重叠区出现细碎黑弧或背面混色丢失。 | `scene::order::coverage_layers` 改为从相机侧统计覆盖次数并按原画序从远到近合成，层内按真实着色区组织资源并裁剪抗锯齿边色；144 dpi 下直接 PDF 与恒等变换 像素差归零。 |
| 网格面与大量 3D 穿插遮挡体交错分批时，同网格共边 UV 线（`ParameterGrid`）消失或被后序同网格面覆盖一半变细，且不透明流被网格边/轮廓线反复打断导致 MuPDF/Chrome 出现白缝、杂色与秒级耗时。 | `face_batches.rs` 修正同网格严格内部裁剪、将连续不透明段内已裁剪网格边推迟至段末（`defer_opaque_run_edges`），并以 统一 BVH 与一维遮挡区间消除热点；`pdf/mod.rs` 将不透明 HLR 轮廓线推迟至 `OpaqueRun` 末绘制（`svg/mod.rs` 兼容纯边批次）。回归测试 `shared_mesh_edge_survives_same_mesh_batch_split` 与 `pdf_shading_b` 全绿：`BlenderUvSphereDemo` `order_us` `4,635.6 ms` → `962.1 ms`、`pdf_export_us` `1,197.7 ms` → `215.3 ms`、Type 4 流 `17 → 1`；`17-grid-occluders`（512 表面遮挡体）Type 4 流 `32 → 1`；`16-pantheon-cutaway` Type 4 流 `128 → 5`，MuPDF 下白缝、杂色与半宽细线全部归零。 |
| 跨会话动画误取消、乱序冲刷状态污染与 `transformBox` 描边失真。 | 限制 `finishAnim`/`abortAnim` 仅由创建会话执行，乱序冲刷失败原子回滚；`transformBox` 默认完整保真路径方向、虚线相位与透明层序，非法色带参数报 `INVALID_TRANSFORM_INPUT`。 |
| 跨 Mesh 穿插/循环 SCC 遇首对穿插即整簇回退 `split_component` 布尔差集，导致万神殿未拆分鼓壁 `order_ms` 达 70 s、外景达 31.9 s；以及 `i_overlay` 固定点量化导致选择性 FAS 验证误报薄条。 | 现由 `scene/face_pool.rs` 和 `scene/face_resolve.rs` 在同一关系图上求解，回归 `bvh_matches_bruteforce_exactly` 和 `dense_penetration_and_three_cycle`。历史 5× 冷 / 2× 热 Release 实测：`15-pantheon-exterior` 冷态中位 `1.293 s` / 热态 `0.083 s`（`sum_order = 263.0 ms`, `peak_rss = 61.5 MiB`）；`16-pantheon-cutaway` 冷态中位 `1.048 s` / 热态 `0.067 s`（`sum_order = 123.8 ms`, `peak_rss = 48.8 MiB`）；`16-pantheon-unsplit` 冷态中位 `0.849 s` / 热态 `0.062 s`（`sum_order = 102.1 ms`, `peak_rss = 42.7 MiB`，较 74.08 s 提速 87×）。 |
| 连续不透明批次分开裁剪时，内部共边漏底。坐标编码和阅读器使用的 `/Decode` 不一致还会放大偏差。 | [面片编码](../crates/mathdraw-export/src/pdf/mesh_shading.rs) 按 PDF 实际写入的解码范围以 `f64` 量化，默认 24 位。连续且合成等价的面共用可见域。[着色资源回读](../crates/mathdraw-export/tests/pdf_shading_b.rs) 检查共享顶点、坐标精度与裁剪。 |
| 光滑锥面出现黑顶或假折痕。零半径环退化或常规共享法向导致尖点法向失真。 | 使用单点三角扇和单侧极限法向，边分类区分周期缝与真实折边。锥尖、倒锥、微截顶、方锥及点接触见 [boundaries.rs](../crates/mathdraw-core/tests/boundaries.rs) 和 `revolution-edges-demo`。 |
| 开边或圆柱底缘产生自遮挡虚线。单一偏置可能将硬折边推入物体。 | 光滑边、折边和开边分开偏置。见 `cylinder_bottom_rim_closes_with_smooth_silhouette`。 |
| 箱壁撕裂或内部曲线画序翻转。单一深度值无法表达局部覆盖。 | 平面对比和循环局部切分，回归含透明平板和不透明立方体。运行 `boundary_demo` 和 `luadraw-sugar-box-demo`。 |
| PDF 局部切分后出现异色细线。近共线三角形面积极小，防缝描边仍有固定宽度。 | 以屏幕空间的最长边对应高度滤除退化片段。裁剪补边方案用精确环和孔洞，保留立方体硬棱。运行 `boundary_demo` 和 `type4-clip-stress-demo`。 |
| 隐藏虚线跨透明层反复重置，逐顶点颜色的短划互相叠黑。 | 深度查询与 HLR 共用射线起点，虚线沿整条投影弧长保留相位。同曲线同绘制层先合成逐段 RGB，再施加一次透明度。回归见 [export_regression.rs](../crates/mathdraw-export/tests/export_regression.rs)。 |
| 贴花跨玻璃深度边界穿帮、色彩过暗或孔洞丢失；不透明墙面裁剪地板文字时在重合边残留零宽度尖刺或细线空洞。 | 使用局部覆盖分割、矢量偶奇裁剪、共享位图资源及整组透明度；不透明遮挡改为逐面精确三角形差集，并在 `decal::contours` 以 `SPIKE_PRUNE_PT` 滤除退化尖刺与细条。运行 `decal-visibility-demo` 与压测 `05` / `05-reverse`。 |
| 宿主几何体经布尔差/交或切分移除部分表面后，贴花仍悬空显示在切口或新切面上。 | `Decal` 保留宿主 `support_id`，渲染时若场景存在该 `support_id` 的活跃面片，`Cover::partition` 先按同侧存活宿主面片与视图射线深度邻近度对贴花求交裁剪，再执行前方遮挡体差集。运行 `visibility` 测试 `decal_clips_to_surviving_host_surface_after_boolean_cut` 与压测 `12`（`ChainedBoolDemo`）。 |
| 环面经线抬升后误报多解，跨缝出现长线。场景只有展开曲线时还曾漏掉遮挡边切分。 | 反查在局部候选经插值法向回投收敛时消除伪歧义，周期域显式断链。仅有 UV 曲线也构建必要的可见性索引。见 [visibility.rs](../crates/mathdraw-core/tests/visibility.rs) 和 `unwrap-visibility-demo`。 |
| 锥体箭头的轴线穿入锥身，或弯曲末端的底面和线段错位。 | 消隐前按弧长让出箭头长度，按场景需要选择弦对齐或底面切向对齐。用 `--filter path-arrow-demo` 复验曲线箭头，并运行 `luadraw-villarceau-demo`。 |
| 平面切分时共面环或相切点导致错误封盖，布尔后折边变软。 | 切分统一归一平面与分类，封盖由开边环生成。按来源传递颜色及宿主，按边分类恢复折角。见 [audit_regression.rs](../crates/mathdraw-core/tests/audit_regression.rs) 与实体布尔运算示例（`--filter csg-demo`）。 |
| GHC 直编报找不到 `Network.Socket`，已安装依赖实际位于 Cabal store。 | 示例默认使用 Cabal。直编模式需让 GHC 看到兼容的包数据库。两种构建从仓库根运行，以统一素材与产物路径。 |
| 马鞍面（波浪脊、螺旋管/三叶结内弯、花瓶颈部）与开放碗底轮廓断成虚线。原实现用平均曲率 $\sum(\mathbf{p}_i-\mathbf{c})\cdot\hat{\mathbf{n}}_i$ 误判凹凸且 `ConcaveSmooth` 偏移为 0。 | 改用面内梯度径向曲率 $\kappa_r = \nabla_T g \cdot \mathbf{v}$；`ConcaveSmooth` 主射线零法向偏移（防孔唇泄漏）+ 带短射线穿壁守卫的 $-\hat{\mathbf{n}}$ 回退（保开放曲面背面实线）。回归见 `open_bowl_backside_and_saddle_neck_silhouettes_stay_visible` 与 `sphere_cylinder_borehole_has_no_concave_leak_and_closes_smooth_seam`。 |
| `BoolUnion(sph, cyl)` 圆柱壁多出竖直虚线、`BoolIntersect` 左缘残留黄色虚线、`SectionIntersectionDemo` 圆锥-圆柱右缘轮廓缺口（`tri=1207` 折叠窄条翻转法向 $180^\circ$）。 | `boolean.rs::finalize_raw_manifold` 对真解析光滑曲面（`has_implicit_eval() && SmoothCurved`）按整个 `SurfaceId` 面积加权投票确定定向并直接赋精确解析法向；同源解析光滑内边不判折痕（排除无解析隐式求值的 `SampledGrid`，从而保留 `RuledRodsDemo` 的 8 边扫掠杆棱线）。 |
| 单壁镂空盒（`PerforatedCubeDemo` 左图）洞内背面棱线消失。原 `SampleKind::Crease` 仅沿外法向偏移，将背面棱线光线推入盒壁外侧。 | 在 `is_back_crease_visible` 中对背面折痕（$\mathbf{n}_{\text{pick}}\cdot\mathbf{v} < 0$）增加内腔侧 $-\mathbf{n}_{\text{pick}}$ 二次探测，单壁内腔恢复可见，封闭实心盒背面仍严格隐藏。 |
| 斜切圆环顶部浅掠射角截口断线，透视转弯处出现折痕。 | Manifold 接入参数网格与平面的交线验证，重建时恢复可唯一求得的来源法向。视图轮廓和截口使用同一转接判据。原 72×40 网格的 174 对截口点全部通过校验，未发生位移。 |
| 半透明球壳（`LuadrawSphericalRegionsShellDemo`）手画 `horizCurve` 顶部弦高自遮挡断口，以及改用统一轮廓后背面 S 形接缝变成不透明黑线；`SectionIntersectionDemo` 中图半透明橙色插塞后的圆锥交线未变虚线。 | 删除手画外圆改用统一模型轮廓，并将上述两例的 `outlineVisibility` 设为 `HiddenLine`（`OpaqueOnly` 下半透明前壁不遮挡后侧轮廓），使后侧接缝正确被前壁遮挡并走半透明衰减或虚线样式。 |

### 投影变换六例

[六页示例](../lab/demos/BoxTransformShowcase.hs)与[动画](../lab/demos/BoxTransformAnimation.hs)共用场景。`review/lab/` 提供单页 PDF 和 SVG，合订本页码见 `review/mathdraw_demos.index.tsv`。六页专册 `review/transform_box_six.pdf` 已由维护者审阅通过。

**第 118 页 B 图右栏的箭头缺口是预期结果。** 左栏的三维锥形箭头在投影时已经遮住一段红线。右栏 `All projected strokes` 使用 `onlyLines = C.keepOnly lineInk`，只选择 `OutlineRole`、`CurveRole`、`EdgeRole` 中的 `StrokeForm`。箭头的锥面和锥边属于 `MarkerRole`，因此一并被筛掉。`transformBox` 不重新计算三维可见性，原先被遮住的区间仍为空白。要连同箭头一起保留，可用 `C.keepOnly (C.anyOf [lineInk, C.roles [C.MarkerRole]])`。第 117 页第 04 栏的二维 `mapArrow` 使用 `EuPolygonMark`，手绘后应保留实心箭头。

| 合订本页码 | 单页文件主名 | 核对要点 |
| ---: | --- | --- |
| 118 | `29a_box_transform_lines` | 提取空间曲线、轮廓与网格边。检查 B 图的标记筛选、C 图隐藏笔的虚线相位与省略区间。 |
| 119 | `29b_box_transform_rdo` | 在量化后核对 0.25 pt 的几何误差预算和端点位置。 |
| 120 | `29c_box_transform_wash` | 只改写可见轮廓与空间曲线。核对原色、玻璃前后的画序及未选中的笔。 |
| 121 | `29d_box_transform_sketch` | 对照先手绘与先简化，检查固定种子、笔迹接续、遮挡和虚线。 |
| 122 | `29e_box_transform_hatch` | 最暗一级交叉排线，次暗一级单向排线，亮两级留白。检查孔和孤岛之间的空白。 |
| 123 | `29f_box_transform_animation` | 第 0、5、15 帧分别比较同一投影的原始渐变与 16 级色带、拟合描边。 |

[生成命令](../lab/README.md#drawing-on-a-projected-scene)可单独复验六页及短片。[Rust 回归](../crates/mathdraw-export/tests/box_program.rs)检查画序、资源共享和遮挡边界，[Haskell 回归](../haskell/test/TransformSpec.hs)检查选择位置、协议和失败后的源盒复用。[Lab 接口手册](../lab/API_REFERENCE.md#投影笔迹)给出选择与改写示例。

### 性能基线

- **网格缓存**。全尺寸 `09-gouraud-800-2048` 使用 800 × 800 个单元，输入 641,601 个带色顶点，输出 1 个 Type 4 流。缓存计费由 554.70 MiB 降至 331.85 MiB，节省 40.18%，默认限额还余 180.15 MiB。面排序工作区峰值 522,240,584 字节，单独受可见性预算约束。`runs.jsonl` 的 `metrics.cache_peak_bytes` 记录各请求结束时 `own_bytes + shared_bytes` 的最大值。守护进程日志中 `temp_mem_bytes` 记录面排序工作区峰值。
- **合订本**。`review/mathdraw_demos.pdf` 共 146 页，42,641,273 字节。按相同来源、相同次序比较 137 页，43,860,324 → 41,830,183 字节（−4.63%）。新增 [29a 至 29f](../lab/demos/BoxTransformShowcase.hs) 六页和三张动画关键帧。`review/mathdraw_demos.index.tsv` 给出每页来源。第 63 页为全尺寸 Gouraud 压力图，第 117 页为 Lab 手绘示例。

- **SVG 体积、加载和重绘**。按[同名文件清单](../scripts/audits/svg_sizes.tsv)对照 `14e59df`。116 份单页共 250,302,126 → 64,521,732 字节（−74.22%），与 PDF 的总字节比为 7.24 → 1.87。46 份全尺寸压力样例共 175,835,912 → 31,575,855 字节。七页在 librsvg 的含解析首次绘制中位数之和为 14,404 → 2,672 毫秒，双倍重绘为 9,535 → 2,862 毫秒。Chrome 的 15 页首次截图合计为 21,299 → 8,002 毫秒，放大截图为 5,616 → 4,899 毫秒，其中七页放大耗时增加。单文件 SMIL 另测，21 帧球面外翻重建文件为 2,078,946 字节。[逐页计时、画面验证与测量条件](SVG.md#实测范围与结果)

- **Type 4 轮廓、体积和阅读器重绘**。用 Release 构建运行 `python3 -B scripts/assemble_review.py --run --strict --full --animations sample`，按实际文件字节计。维护者逐页审阅通过，共 132 页，101 个书签的名称、层级和目标页与 `1fb2e76` 相同。另按原目录重建 119 页和 125 页子集，分别核对 88 和 94 个书签。交互页 `10-anim` 在合册中使用静态外观，单份文件保留交互内容。

  | 比较范围 | 对照字节 | `1fb2e76` 字节 | 本次字节 | 相对对照的字节差 | 相对对照的变化 |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | 完整 132 页，与同目录上次合册比较 | 48,486,309 | 48,486,309 | 41,812,395 | −6,673,914 | −13.76% |
  | 发布版同目录 119 页 | 49,834,432 | 32,758,637 | 30,101,108 | −19,733,324 | −39.60% |
  | `a71982a` 同目录 125 页 | 37,408,685 | 40,481,059 | 35,517,057 | −1,891,628 | −5.06% |
  | 全尺寸压力 PDF 共 48 份 | 38,201,360 | 23,956,941 | 21,350,316 | −16,851,044 | −44.11% |
  | `19-borromean-seifert` | 1,415,735 | 1,802,523 | 1,156,751 | −258,984 | −18.29% |
  | `21-six-hundred-cell` | 742,711 | 1,040,746 | 782,750 | +40,039 | +5.39% |
  | `23-halvorsen-attractor` | 1,329,445 | 1,688,690 | 1,102,999 | −226,446 | −17.03% |

  - **压力图**。[`01` 至 `17` 以发布时的文件为基准，`18` 至 `23` 以平滑前的文件为基准](../scripts/audits/type4_sizes.tsv)。47 份缩小，仅六百胞体增大。整组 Type 4 流数由基准的 138 增到 613。按实际可见范围合批后，单独的 `21` 有 134 个流，各读取一次。[分别核算网格、路径和文件结构](PDF_TYPE4.md#哪些内容占用了文件空间)。
  - **轮廓与共边**。圆管、Chmutov 孔缘、锥底与原始网格的 6×6 子采样均值比较，边缘 RGB 平均绝对误差从 `16.248 / 33.796 / 9.003` 降到 `6.527 / 6.271 / 4.586`。三联图十档缩放的纯黑覆盖差异均为零，原色检查中三通道同时偏亮的最大值为 40.8125，低于 50。Halvorsen 十个弯折处最大通道差为 3，交叉处超限亮点为零。MuPDF、Poppler、Ghostscript 的 36 项接缝和 6 项遮挡检查通过。
  - **球面外翻**。132 页对照册第 129 页 `s35`（146 页册第 143 页） 对应发布版第 116 页。与 `1fb2e76` 比较，独立单页从 2,399,366 缩到 2,036,440 字节，裁剪框面积合计从 10,074,648 降到 4,506,831 平方点。透明组保持 28 个，着色流从 582 增到 848 个，每个仅执行一次。读到的顶点数据从 4,139,050 降到 3,102,640 字节。两档缩放分别检查蓝色、橙色和下方折叠区，最大局部偏亮为 7.5 个色阶。

  [MuPDF](../scripts/audits/benchmark_pdf.c) 和 [PDFium](../smooth_Type4_outline/research/readers.py) 在同一台机器上对独立的 `s35` 交替测量五轮。每轮重新打开文件，先绘制 988 像素宽，再用同一页放大到 1,976 像素宽。下表为各项中位数，单位为毫秒。MuPDF 使用已建好的显示列表，PDFium 调用页面渲染接口。各自的绘制时间不含打开文档和阅读器界面调度。

  | 输入 | MuPDF 建显示列表 | MuPDF 988 px | MuPDF 1,976 px | PDFium 988 px | PDFium 1,976 px |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | 发布版 | 10.36 | 229.06 | 392.94 | 100.36 | 154.44 |
  | `1fb2e76` | 38.47 | 244.72 | 559.26 | 316.77 | 678.23 |
  | 按可见范围合批 | 39.35 | 175.78 | 358.95 | 151.36 | 291.86 |

  - **范围**。这张单页在 MuPDF 的两档绘制时间均短于发布版，建立显示列表仍较慢。PDFium 的两档绘制时间均短于 `1fb2e76`，仍长于发布版。测量不代表整册或其他平台的交互帧率。
  - **复验**。运行 `python3 -B scripts/audits/check_type4.py` 读取正式单页，查看 `target/visibility-audit/type4/report.json` 和 `size-report.tsv`。带 `--book-baseline FILE` 复核发布版合册。运行 `python3 -B scripts/audits/check_stage_b.py` 复核三阅读器接缝和画序。[几何与着色回归](../smooth_Type4_outline/README.md#复验) 检查完整取色、窄缝及量化前后的覆盖。用 `cargo test --locked -p mathdraw-export --test visibility_red_green` 验证交叉遮挡和内存预算。

- **投影变换与矢量动画**。[第 123 页的动画](../lab/demos/BoxTransformAnimation.hs)使用相同视角序列、20 帧、10 fps、402 × 250 pt。原始投影与变换后的 MDVA 分别为 182,859 和 47,450 字节，含播放器的 HTML 分别为 261,793 和 107,040 字节。单次运行分别耗时 1.21 和 1.53 秒，客户端峰值常驻内存分别为 30,960 和 32,884 KiB，均不含守护进程内存。样片位于 `review/animations/sample/box-transform/`。见[投影变换六例](#投影变换六例)。
- **马克杯变圆环的矢量动画**。比较 [Haskell](../examples/plain/haskell/mug_to_torus/MugToTorus.hs) 和 [Rust](../examples/rust/examples/mug_to_torus/main.rs) 的 20 帧、1 fps 短片。绘图区均为 960 × 720 pt。Haskell 四周各留 14 pt，保留玻璃前后面、双色网格、高光和两道阴影。参考线为 Rust 文件大小加允许的 80% 增量。短片单项另有 11 KiB 余量，脚本打印超过参考线的字节数。

  | 文件 | Haskell 字节 | Rust 字节 | 相对 Rust | 结论 |
  | --- | ---: | ---: | ---: | --- |
  | MDVA | 145,983 | 77,677 | +87.94% | 比参考线多 6,165 字节，维护者接受 |
  | HTML | 219,637 | 141,573 | +55.14% | 在参考线内 |

  运行 `python3 -B scripts/render_animations.py --profile sample --filter mug --verify-player` 逐帧解码并核对内嵌数据、透明组、色带、阴影与网格。本次未跑 1,200 帧。

- **统一内核重构后实测基线（Release `mathdraw-daemon` + `ghc -O1`，含 PDF + SVG 双导出）**：
  - `LuadrawSphericalRegionsShellDemo`（厚度球壳，5 次布尔共 `131.4 ms`）：冷执行 **`465.0 ms`** / 热执行 **`114.3 ms`**（热态 `render_us = 0.05 ms`），`projected = 37,908`（`order_us = 124.7 ms`、`finish_us = 48.5 ms`），PDF + SVG 导出 `20.6 + 41.6 ms`；
  - `LuadrawSphericalRegionsZeroThickDemo`（零厚贴布）：冷执行 **`565.2 ms`** / 热执行 **`565.1 ms`**（daemon 侧仅 `~33 ms`，其余 `~530 ms` 为 Haskell 端四片球面三角网纯 CPU 构造）。
- **30 fps × 10 s（300 帧）曼德博罗深度放大动画边界压测（2 核 CPU，实测对比）**：
  - **MathDraw 原生管线**（`mandelbrot-mdva-stress`，`examples/core/stress/MandelbrotMdvaStressAnim.hs`，`assetPixels` + `exportAnimHtmlParWith` + `PolicyPreserveAssets` + 预缓存 LaTeX HUD，480×300 × 300 帧）：总耗时 **`176.93 s`**（`589.75 ms/帧`，`1.70 fps`），产出 `.mdva` **`88.60 MB`** / 单文件离线 `.html` **`97 MB`**。其中 300 帧矢量 HUD 与公式流压缩后仅 **`1.68 MB`**，而 300 张高熵分形位图在 MDVA 中逐帧无损 PNG 编码占掉 **`98.1%`** 体积与主要耗时。
  - **纯 Haskell `-O2 -threaded` 直出 RGB24 管道给 `ffmpeg`**（`mandelbrot-ffmpeg-stress`，`examples/core/stress/MandelbrotFfmpegStressAnim.hs`，640×400 × 300 帧，H.264 CRF 18）：像素数提升 **1.78×** 的前提下总耗时降至 **`83.62 s`**（`278.73 ms/帧`，`3.59 fps`），输出 `.mp4` **`15 MB`**。
  - **结论与边界定位**：MDVA v1.1 的优势在纯矢量帧（数千条路径与公式帧可压缩至数 MB 级离线播放）；高熵全帧像素流与视频编码天然属于外部编码器（如 `ffmpeg`）的职责范畴。两例均已接入 `scripts/render_animations.py`（可通过 `--profile sample --filter mandelbrot` 快速验证）。**MathDraw 不会专门改进/增加位图（视频）接口或性能，它们只是 MathDraw 探索边界的产物。**

## 开发与发布

以下命令从仓库根目录运行。源码开发需要 Rust/Cargo、GHC/Cabal、Python 3 和 Giac。全量示例与严格发布验收另需 `latex`、amsmath、amssymb、`dvisvgm`、Typst 和 `pdfinfo`。离线运行前准备好 Cargo 和 Cabal 所需依赖。

### 日常开发

```sh
cargo build --release --workspace --locked
target/release/mathdraw daemon
```

在另一终端运行示例。Rust 边界示例直接使用内核，Haskell 示例连接守护进程。若使用自定义套接字，两端设置同一个路径。

```sh
cabal run exe:viviani-m0b
cargo run --release -p mathdraw-examples --bin boundary_demo
```

热重载也从仓库根启动。守护进程保持运行，PDF 阅读器打开对应的 `review/` 文件。这里通过 `cabal exec` 从仓库根启动 GHCi，使示例继续以根目录解析素材和产物路径。修改库代码时，`ghcid` 会重启命令并重新构建库。

```sh
ghcid --command='cabal build lib:mathdraw && cabal exec -- ghci -package mathdraw examples/plain/haskell/LuadrawVillarceauDemo.hs' \
  --restart=haskell/src --test=renderPreview
```

### 全量示例与测试

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
cabal test mathdraw-test
python3 scripts/check_hygiene.py
python3 -B scripts/verify_all.py
python3 -B scripts/render_demos.py
```

Lab 使用独立的 [Cabal 项目](../lab/cabal.project)，只依赖公开的 `MathDraw.Core` 绘图接口。改动 Lab 时从仓库根目录另行运行以下命令。第一条在临时目录验收。文字检查用 `fc-match` 选择字体，区域检查用 Pillow、Poppler 和 librsvg 核对实际墨迹。第二条刷新 `review/lab/` 供人工审阅。

```sh
python3 -B lab/scripts/check_lab.py --all
python3 -B scripts/render_lab.py --skip-rust-build
```

Lab 的数值求解、样本检验和符号证明共享场景声明及约束定义。只有 `ProofProved` 可以标为已证明。条件未消解或无法证明时，`prSummary` 以 `MathDraw Lab Prover can not prove it now.` 开头并给出原因。证明针对满足假设的构型，不推断构型存在，也无法恢复进入 `Double` 前丢失的精度。详见 [Lab 接口使用手册](../lab/API_REFERENCE.md#数值解候选命题和证明)。

改动字形、二维贴印或 PDF 时再运行 `python3 -B scripts/audits/check_text_exports.py --out target/text-audit/after`。通用导入回归使用 `python3 -B scripts/text_audit/atlas.py`，需先构建 release daemon。Lab 的复验步骤和依赖见[文字排版与字形几何](../lab/evidence/text-studies.md#独立复验)。

示例脚本还会运行 Rust 测试与 Haskell `DualSpec`（含实时 daemon 集成测试），由脚本启动临时 daemon。通过独立套接字避免干扰正在运行的服务，必要时用 `--socket` 指定空闲路径。默认使用 Cabal 构建全部匹配的 Haskell 目标，也支持 `--use-ghc`。后者要求 `ghc-pkg` 或 `GHC_PACKAGE_PATH` 能找到 `network` 等依赖。

Rust 示例涵盖矢量导出、曲面求交与边界处理，构建目标与 [Rust 示例源码](../examples/rust/src/bin/)的文件名对应。Haskell 目标由脚本从 [mathdraw-examples.cabal](../examples/plain/haskell/mathdraw-examples.cabal)与 [mathdraw-core-examples.cabal](../examples/core/haskell/mathdraw-core-examples.cabal)（自动并入纯 Core 示例，如 `SurfaceSplitDemo.hs`、`SectionIntersectionDemo.hs`）动态发现。脚本支持 `--filter`、`--skip-rust-build`、`--skip-rust` 和 `--skip-haskell`。例如只重跑贴花示例：

```sh
python3 -B scripts/render_demos.py --skip-rust-build --filter decal-visibility
```

各示例的输出路径由示例源码声明。脚本检查是否刷新且非空，并在测试模式下解析 PDF、SVG 根节点和 GLB 头及数据块。缺少 `pdfinfo` 会提示跳过 PDF 解析。[review/](../review) 汇集用于检查画序、透明度和排版的输出。

### MDVA 动画示例

`scripts/render_animations.py` 默认生成下表的短样片（`--profile sample`），完整导出使用 `--profile full`。两档分别写入 `review/animations/sample/` 和 `review/animations/full/` 下的样例目录。同一目录中有自包含 HTML、配套 MDVA 及示例实际导出的关键帧。HTML 可直接在浏览器打开。

| 目录与源码 | 短样片 | 完整版 |
| --- | --- | --- |
| [rust-mug](../examples/rust/examples/mug_to_torus/main.rs) | 20 帧 | 1200 帧，60 fps |
| [haskell-mug](../examples/plain/haskell/mug_to_torus/MugToTorus.hs) | 20 帧 | 1200 帧，60 fps |
| [box-transform](../lab/demos/BoxTransformAnimation.hs) | 20 帧，10 fps | 20 帧，10 fps |
| [genus-morph](../examples/plain/haskell/GenusMorphAnim.hs) | 12 帧 | 600 帧，30 fps |
| [sphere-eversion](../examples/plain/haskell/SphereEversionAnim.hs) | 12 帧 | 288 帧，24 fps |

```sh
python3 -B scripts/render_demos.py
python3 -B scripts/render_animations.py
python3 -B scripts/render_animations.py --profile sample --filter mug --verify-player
python3 -B scripts/render_animations.py --profile full
python3 -B scripts/render_animations.py --filter sphere-eversion
python3 -B scripts/render_stress.py --figure 10 --format svg
```

Haskell 矢量动画通过 Lab 的 Runner 封装 HTML，构建器在独立的 `lab/cabal.project` 环境编译，根项目保持隔离。Rust 示例需要 Cargo 的 example 目标，若使用 `--skip-rust-build` 请先运行 `cargo build --release --locked -p mathdraw-examples --example mug_to_torus`。动画导出检查文件头、帧率、索引、帧数和 HTML 封装。同时生成两端的马克杯短样片时，脚本检查两种文件各自的体积上限。`--verify-player` 使用支持 `DecompressionStream("deflate-raw")` 的 Node.js 逐帧解码，比对内嵌字节与实际播放器源码。浏览器播放、跳帧和缩放另行验证。

### 准备场景与逐帧输出

`prepareScene` 验证场景和依赖并生成场景内稳定的网格节点 ID。`measurePreparedFrame` 与 `renderPreparedFrame` 接收相机、刚体姿态和材质，按准备时的基准状态独立求值。每帧仍走现有几何放置、裁剪、投影、消隐与画序。帧面板最后一个引用释放后回收。准备场景和帧面板在预算不足时以 `CACHE_BUDGET_EXCEEDED` 拒绝提交，单帧渲染的临时分配另计。接口边界见[原语接口](PRIMITIVES.zh-CN.md#29-准备场景与帧)。

同一帧可在一个作用域内输出到多个后端。十二面体示例将 70 张矢量帧封装为单文件 SVG，通过离散的 SVG `<animate>` 切换帧组，帧 ID 与相应引用各自隔离，首帧默认可见。播放帧率由上层封装决定。[README 动画](../assets/animations/dodecahedron-unfolding.svg) · [源码](../examples/plain/stress/DodecaNetDemo.hs)

轨道观测台示例展示准备场景、姿态与材质更新、逐帧资源回收及 FFmpeg 视频编码。[示例与复现命令](OBSERVATORY.md)

[平面绘图示例](../examples/plain/haskell/DrawOnPlane.hs) 使用同一平行投影绘制四个平面的网格、曲线和字形轮廓。启动 daemon 后运行 `cabal run exe:draw-on-plane`，输出 `review/draw-on-plane.pdf` 和同名 SVG。默认通过 TeX 查找 Latin Modern Math，也可用 `MATHDRAW_MATH_FONT` 指定支持数学字符的字体文件。

### 原语压测与合册审阅

独立 Cabal 目标 `mathdraw-stress` 使用公开 API。压测样例位于 `examples/plain/stress`（纯微核对照版位于 `examples/core/stress`）。以下命令分别跑轻量集、全尺寸 PDF 和单图重复测量。

```sh
python3 -B scripts/render_stress.py
python3 -B scripts/render_stress.py --full
python3 -B scripts/render_stress.py --figure 3 --format svg --cold 5 --warm 2
python3 -B scripts/render_stress.py --full --figure 9 --format pdf --warm 1
python3 -B scripts/render_stress.py --figure 14
python3 -B scripts/render_stress.py --figure 14 --format svg
python3 -B scripts/audits/check_stroke_exports.py
python3 -B scripts/assemble_review.py --run
```

合册需要支持 JSON v2 的 qpdf。默认从已生成的样张合并到 `review/mathdraw_demos.pdf`，同时写出 `mathdraw_demos.index.tsv`，列出源文件、起始页和页数。同一分组内来自同一源码的连续样张共用一个跳往首张的书签。顶层按 Plain 与 Core、Rust、压力测试、Lab、文字与公式、描边、动画关键帧分组。脚本按每页可见裁剪框等比缩放，默认宽 600 PDF 点（72 点为一英寸），高度随原比例变化。书签和等宽处理使用 qpdf，页面仍保留原来的矢量和文字。原始单页及播放器单独保留。

```sh
python3 -B scripts/assemble_review.py --run --strict
python3 -B scripts/assemble_review.py -o review/my-review.pdf --width 720
python3 -B scripts/assemble_review.py --only lab --only text --original-width -o review/type.pdf
python3 -B scripts/assemble_review.py --only stress --figure 14 --only stroke -o review/pens.pdf
python3 -B scripts/tests/test_review_assembly.py
```

`--run` 重新生成所选类别，只收录此次刷新的文件。`--strict` 要求所选类别有输出且压测未报错。无 `--run` 时只合并已有文件。`-o` 相对仓库根解析，`--filter` 按最终 PDF 路径筛选。可重复指定 `--only demo|rust|stress|lab|text|stroke|animation`。`--full` 切换压力测试档位，动画档位独立使用 `--animations sample|full|off`。合册只纳入动画自带的 PDF 关键帧。默认 smoke 不含交互式 PDF 动画。选中带表单控件的交互式 PDF 时，合册保留静态屏幕外观，原文件仍供单独播放。带不支持的批注的外部文件可用 `--original-width` 保留页面尺寸。

文字组运行[原生文字检查](../scripts/audits/check_text_exports.py)、[三份 Lab 文字作品及定位字形](../lab/scripts/TextStudies.hs)和[公式对照](../lab/scripts/FormulaProof.hs)，使用 Poppler、Python 的 msgpack、fontTools、Pillow、所需字体和 TeX 工具。实时对照需要[已核对的 rtex、STIX、LuaLaTeX 和 Typst](../lab/evidence/formula-backends.md)，也可指定 `--formula replay` 使用录制的布局或 `--formula off` 跳过公式对照。自动模式在 rtex 或 Typst 缺席时选择回放，实时运行失败会明确报错。描边组三份独立样张由 [check_stroke_exports.py](../scripts/audits/check_stroke_exports.py) 生成。第 14 号压测的六张极限页和 Lab 几何标记分别保留在原分组，合订时保持各自的分组。
Lab 样张统一由 [review_jobs](../lab/scripts/check_lab.py) 登记，[render_lab.py](../scripts/render_lab.py) 生成两种格式。第 18 至 20 号展示出版主题、三角形中心与圆形裁剪、反演及双曲几何。第 21 号标注 Varignon 中点关系的证明、面积比近似值和 Simson 线证明。Simson 的证明覆盖非退化三角形外接圆上的任意点，绘图时单独选择适合排版的实例。第 22、23 号展示自动标签排版，第 24、25 号展示扩散曲线、丝带与流场。

运行器从 `mathdraw-stress --list-cases` 取得图号、变体、档位和产物清单。新增用例在 Haskell 侧登记。2400 帧装配动画通过 `python3 -B scripts/render_stress.py --figure 13 --format mp4 --timeout 900` 显式运行。样例逐帧导出 SVG，再用带 librsvg 和 libx264 的 FFmpeg 编成 120 fps 的 MP4。FFprobe 校验帧数、帧率和时长。

每个冷态样本使用独立 daemon，热态重新连接同一服务。输出路径在启动时打印。环境、日志和 JSONL 记录位于 `target/stress/`，首次成功输出复制到 `review/stress/`。客户端采样与编码合并计时，往返包含服务端工作，禁止与内层计时相加。RSS 为 Linux 进程高水位，热态服务端沿用该进程累计高水位。图 4 同时输出默认与工程图模式。图 5 的 `05-relief` 从法语墙取一段文字做平面浮雕特写，PDF 组同时导出实体 GLB。图 7 使用 PSTricks 源文件的几何和配色。图 12（`ChainedBoolDemo`）以三联图依次展示同一球体经 `BoolUnion` → `BoolDifference` → `BoolIntersect` 三步链式布尔及多层表面贴花裁剪。

同一页中重复引用同一份不可变的已渲染面板时，PDF 以 Form XObject、SVG 以 `<use>` 复用绘制内容。每个位置仍独立平移，保留视口裁剪与边框。导出器只比较面板引用，不能由三维模板相同推断投影、光照和遮挡相同。

像素场使用 MessagePack bin，单图原始载荷最多 128 MiB。显示尺寸、像素排列、插值和内容共同决定面板缓存键。PDF 与 SVG 分别写图像及 PNG。双文件出版由同一布局结果生成页面和文字坐标，`TexLabel` 在所属面板内裁剪。图 4 的出版校样依赖 `pdflatex`、`graphicx` 和 `trimclip`。

独立实验按输入隔离。运行 `cargo run --release --locked --example data_cost -- instances 1000` 测实例展开。把末两个参数改为 `obj 1000000`、`uv 1000000`、`ascii 1000000` 或 `stl 1000000` 测导入。运行 `cargo test --release --locked -p mathdraw-examples --tests -- --nocapture` 检查折线与隐式网格实验。`python3 -B scripts/audits/probe_pdf_shader.py` 仅生成离线兼容性样本到 `target/stress/pdf-shader/`，阅读器返回成功也需检查诊断与数值。大网格测试与计时测试分开运行。

### 发布与安装验收

```sh
python3 scripts/package_release.py
python3 scripts/tests/test_release.py
```

发布验收脚本需要 Python 的 `msgpack` 包，用于连接临时安装的 daemon，执行 Core RPC 14 握手、建球、区域平面/拉伸、旋转封口缓存隔离、作用域与 SSI 请求。首发打包目标为 Linux x86-64。输出位于 `target/dist/`，包含运行时归档、Haskell 库源码归档和 SHA-256 清单。运行时包只分发生产程序、文档、最小 Cabal 模板、CAS 适配器示范及许可和清单。Giac、GHC、Cabal 和所选排版工具由目标环境提供。

安装器校验清单并写入版本化目录。`<prefix>/libexec/mathdraw/<version>/` 存放配套程序，`<prefix>/share/mathdraw/<version>/` 存放模板、库、文档和适配器。通过离线自检后切换 `bin/mathdraw`。升级用同一前缀，`python3 install.py --activate <version>` 可重新校验并切换版本，`--uninstall <version>` 校验后删除所属文件，改动过的文件会阻止卸载。切换后重启服务。

`mathdraw --check` 用私有套接字验证真实 Giac、两次绘图会话、几何与消隐、公式和离线模板输出。指定 `--cas-adapter` 时会额外验证适配器。`--strict` 将缺失可选排版工具等警告提升为失败，完整发布要求两套公式都能出图。退出码 0 表示必需项通过，1 表示检查失败，2 表示参数错误。发布测试还验证安装、版本切换、拒绝破损或被篡改的文件和卸载流程。

后续规划（CMYK、弹性胶水、四阅读器验证矩阵、SSI 降级可见性与 `MathDraw.Std` 路线）见 [ROADMAP.md](ROADMAP.md)。

### 内核实现约定

**描边接口契约**：`StrokeStyle` 显式携带 `LineJoin`、`LineCap` 与 `miter_limit`，`AssetFlattenSpec` 仅控制曲线离散步数。直接描边保留数学路径，PDF 与 SVG 共用几何语义，填充与描边透明度分开。矢量资产在局部坐标按虚线、轮廓展开、变换、填充规则合并、归一化的次序处理。投影视轮廓保留链边界，独立网格边按独立子路径绘制；物理端点和描边对齐由 Plain 负责。[描边复验入口](../scripts/audits/check_stroke_exports.py)

**原生文字与 PDF 接口契约**：核心层提供字体与单段塑形、字形度量和轮廓、语义文字资产及其资源引用，以及统一的 `shipoutPdf` 策略与报告接口；普通文字的便捷构造和默认预设由 Plain 提供。[文字导出复验入口](../scripts/audits/check_text_exports.py)

`glyphRunFromPositioned` 接收外部定位结果，与单段塑形共用字形段、字体快照及租约。realtime-tex 的协议和进程只属于 Lab。二维叠层按输入次序绘制，每层按 `overlayNodes` 依次绘制路径、贴印与子组。普通场景与准备场景共用此规则。[定位字形与公式验收](../lab/evidence/formula-backends.md)

Haskell 的 `MathDraw.Core` 原语已冻结。实体切分在提交结果前执行数值精度和拓扑一致性检查。离线动画的性能以具体场景为准。[轨道观测台示例与测量数据](OBSERVATORY.md)

- **显式拓扑与边语义**：`TriMesh3D` 携带 `TopologyMap`（`Identity | Indexed`）与稀疏确定性 `EdgeTable`（`EdgeRole`、`EdgeConstraint`、`EdgeReconstruction`、`ViewEdgeOrigin`）。Manifold、LightCut 与视锥裁剪统一写入边语义与视图裁剪标记（`ViewEdgeOrigin::ViewClip`）；`visibility/silhouette.rs`、`scene/mesh.rs` 与 `geometry/rotation.rs` 直接消费拓扑和边表，仅对 `EdgeReconstruction::Verified` 的光滑交线子链执行 Bézier 拟合，`Locked` / `Discrete` 边严格保直。
- **切分两半的共享界面与边界验证**：平面切分（Manifold 与 LightCut）只创建一份数学平面支撑（`support_id`），正负两半通过 `FaceSource.flipped` 记录相反定向；`boundary.rs` 对 Manifold 使用 27 邻桶双向唯一配对与反向片边界核对，对 LightCut 使用源边事件与有向截边检查。两条路径均检查双侧位移预算、一环法向、局部接触并原子回滚。Manifold 原始界面回滚后逐面检查双向覆盖，LightCut 在回投后共用一次封盖三角化；隐式切刀显式分类人工 AABB 闭合面并拒绝 `ARTIFICIAL_CLOSURE_INTERSECTION`。
- **仿射变换、保留域与编译后的数值求值**：`AffinePlacement` 全链路可失败原子校验；`RetainedDomain` 取代布尔标记并显式拒绝 `UnresolvedTrim`；生产热路径统一使用编译态 `NumericFunction` + 可复用 `NumericWorkspace` 与尺度鲁棒 `normalize_implicit_eval`；`GridSurface` 明确双线性偏导契约。参数网格与平面求交只在参数可唯一恢复且局部横截成立时提交，移动限制在唯一来源单元内。已满足残差门槛的网格边界点逐个复核相邻单元及周期接缝，可原位提交。
- **共享资源记账、作用域清理与协议版本**：`DaemonCache` 按 `Arc` 分配身份去重网格几何和曲面数据，预留惰性格点索引，计入编译程序容量。Haskell `withScope` 以 `mask` + `onException` 保证异常安全与正常清理失败可见；CLI `--version`、安装 `manifest.json`、守护进程握手与 Haskell 客户端统一对齐 `Core RPC 14, CAS 2`（由 `scripts/check_hygiene.py` 同时校验 Core RPC 与 CAS 协议版本一致性）。
