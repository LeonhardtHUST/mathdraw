# Mathematical Analysis & Error Study of 2D Nonlinear Coordinate Transforms in MathDraw

This document accompanies `lab/demos/TransformComparison.hs` (baseline commit `21329a8829f34dd9c9e9be6b6b32bc56ba510833`) and derives three approaches for Mathematica `ImageTransformation`-style 2D $\to$ 2D nonlinear transforms **without adding or modifying any `MathDraw.Core` primitives**:

1. **Sub-demo 1 (Raster Pullback)**: Bilinear pullback resampling via `assetPixels`.
2. **Sub-demo 2 (Exact Analytic Vector Pullback)**: Piecewise analytic inverses and rank-1 level-set preimages via `regionComponents`.
3. **Sub-demo 3 (Black-Box Implicit Field Reconstruction)**: General preimages via `regionSign` + `regionFromField` (Marching Squares), measuring symmetric-difference area error via `regionBool RegionXor` for $O(h)$ binary indicators vs. $O(h^2)$ signed distance fields.

## 0. Unified Model: Pullback vs. 3D UV Wrapping

Let both source and target domains be the unit square $\Omega = [0, 1]^2$ with coordinate map $T : \Omega_{\text{out}} \to \mathbb{R}^2$, $(u, v) = T(x, y)$. Under pullback semantics:

- **Scalar/color field pullback**: $I_{\text{out}}(x, y) = (T^* I_{\text{in}})(x, y) := I_{\text{in}}(T(x, y))$
- **2D vector region pullback (preimage)**: $R_{\text{out}} = T^{-1}(R) := \{ (x, y) \in \Omega_{\text{out}} \mid T(x, y) \in R \}$

| Aspect | 3D Surface UV Wrapping (`wrapOnto`) | 2D $\to$ 2D Nonlinear Pullback (this study) |
| --- | --- | --- |
| Map type | Locally bijective 2D chart $\to$ 3D mesh pushforward | Arbitrary 2D $\to$ 2D pullback (allows folds, mirroring, rank-1 collapse) |
| Topology | Preserves region topology (up to UV seams) | Supports multi-copy mirroring, splitting, hole merging, dimension drop |
| Core primitives | 3D mesh triangle projection & clipping | Existing 2D primitives only: `assetPixels`, `regionComponents`, `regionSign`, `regionFromField`, `regionBool` |

## 1. Sub-demo 1: Bilinear Raster Pullback (`assetPixels`)

Forward splatting leaves holes where $|\det DT| < 1$ and unordered overwrites where $T$ is many-to-one. Pullback iterates over every target pixel center:

$$x_c = \frac{c + \tfrac{1}{2}}{N}, \qquad y_r = 1 - \frac{r + \tfrac{1}{2}}{N}, \qquad c, r \in \{0, \dots, N-1\}$$

with standard top-down raster order (`row = 0` at $y = 1$) matching `assetPixels`. On an $M \times M$ source grid ($h_s = \frac{1}{M-1}$), bilinear interpolation achieves $O(h_s^2)$ error on $C^2$ smooth fields:

$$|\tilde{I}(u, v) - I(u, v)| \le \frac{h_s^2}{8} \left( \|\partial_{uu} I\|_\infty + \|\partial_{vv} I\|_\infty \right) = O(h_s^2)$$

At step edges (glyph or shape boundaries), however, bilinear interpolation creates a 1–2 pixel transition band that blurs or aliases under zoom—motivating pure-vector pullback in Sub-demos 2 and 3.

## 2. Sub-demo 2: Exact Pure-Vector Pullback (`regionComponents`)

The source scene extracts glyph `'B'` (with 2 interior holes) via `shapeText` $\to$ `assetGlyphRun` $\to$ `regionFromAsset` and combines it with rectangles and disks via `regionBool` into 3 color layers containing 5 holes and 2 nested glyph islands. `regionComponents` returns the exact polygon rings $\{(\partial_{\text{out}}, \{\partial_{\text{hole}, k}\})\}$.

### 2.1 $T_1(x, y) = (\sin^2(2\pi x), \sin^2(2\pi y))$: Piecewise Bijective Inverse

The Jacobian determinant $\det DT_1(x, y) = 4\pi^2 \sin(4\pi x)\sin(4\pi y)$ vanishes on $x = k/4$ and $y = m/4$, partitioning $[0, 1]^2$ into $4 \times 4 = 16$ cells $C_{i, j} = [\tfrac{i}{4}, \tfrac{i+1}{4}] \times [\tfrac{j}{4}, \tfrac{j+1}{4}]$ on each of which $T_1$ is a homeomorphism onto $[0, 1]^2$. With $\phi(t) = \frac{\arcsin(\sqrt{t})}{2\pi} \in [0, \tfrac{1}{4}]$:

$$x_i(u) = \begin{cases} \frac{i}{4} + \phi(u), & i \in \{0, 2\} \\ \frac{i+1}{4} - \phi(u), & i \in \{1, 3\} \end{cases}, \qquad y_j(v) = \begin{cases} \frac{j}{4} + \phi(v), & j \in \{0, 2\} \\ \frac{j+1}{4} - \phi(v), & j \in \{1, 3\} \end{cases}$$

1. **Winding preservation**: $\operatorname{sgn}\det D(T_{1,i,j}^{-1}) = (-1)^{i+j}$; reverse all outer and hole rings when $i + j$ is odd so outer rings remain CCW and holes remain CW for PDF `NonZero` fills.
2. **Integrable boundary singularity**: Since $\phi'(t) \to +\infty$ as $t \to 0^+$ or $1^-$, target-space adaptive bisection (max depth 7, chord threshold $\delta_c = 0.004$, sagitta threshold $\delta_s = 2.5 \times 10^{-4}$) refines curved boundary segments automatically.

### 2.2 $T_2(x, y) = (\sin(\pi x)\sin(\pi y), \sin(\pi x)\sin(\pi y))$: Rank-1 Collapse & Exact Level Sets

Writing $s(x, y) = \sin(\pi x)\sin(\pi y) \in [0, 1]$, $\operatorname{rank}(DT_2) \le 1$ and the image collapses to the 1D diagonal $\Delta = \{(s, s)\}$. Intersecting all polygon rings against $d(u, v) = u - v$ using half-open crossing tests yields disjoint intervals $I_R = \bigsqcup_{k=1}^{m} [a_k, b_k]$. Each level curve $L_c = \{\sin(\pi x)\sin(\pi y) = c\}$ is parameterized with cosine clustering:

$$x_{\min} = \frac{\arcsin(c)}{\pi}, \qquad x(\theta) = \frac{1}{2} - \left(\frac{1}{2} - x_{\min}\right)\cos\theta, \qquad y_{\text{bot}}(x) = \frac{1}{\pi}\arcsin\!\left(\frac{c}{\sin(\pi x)}\right)$$

canceling the square-root endpoint singularity for near-uniform arc length. Each $[a_k, b_k]$ preimage emits a single `Path2DItem` (CCW outer ring $L_{a_k}$, CW hole $\overline{L_{b_k}}$).

### 2.3 $T_3 = S_{\text{ripple}} \circ S_{\text{swirl}}$: Area-Preserving Benchmark Diffeomorphism

Composed from a Gaussian-decay swirl ($\omega = 1.15\,\text{rad}$, $\sigma = 0.36$, $\det \equiv 1$) and a symplectic double-shear ripple ($u = x_1 + A\sin(2\pi k y_1)$, $v = y_1 + A\sin(2\pi k u)$, $A = 0.028$, $k = 2$, $\det \equiv 1$). Both have two-line closed-form inverses used solely to generate exact ground truth for `RegionXor` error measurements in Sub-demo 3, where $T_3$ itself is treated as a black box.

## 3. Sub-demo 3: Black-Box Implicit Field Reconstruction (`regionSign` + `regionFromField`)

Represent $T^{-1}(R) = \{(x, y) \in [0, 1]^2 \mid f_R(T(x, y)) \le 0\}$ on an $N \times N$ grid ($h = \frac{1}{N-1}$) and extract zero contours via `regionFromField`.

- **Binary indicator ($O(h)$)**: `regionSign` sets $f_R^{\text{bin}} \in \{-1, +1\}$, forcing every Marching Squares crossing to the edge midpoint ($t = 1/2$) and causing $45^\circ$ staircasing with $\operatorname{Area}(R_{\text{bin}} \triangle R_{\text{exact}}) = O(h)$.
- **Signed distance field ($O(h^2)$)**: $f_R^{\text{sdf}}(p) = f_R^{\text{bin}}(p)\,\min_{e \in \mathcal{E}(\partial R)} \operatorname{dist}(p, e)$ yields sub-grid linear-root error $O(h^2)$ along smooth boundaries.

| Method | Grid $N \times N$ | Step $h$ | Measured `RegionXor` Error $\varepsilon$ | Output Vertices | Theoretical Order |
| --- | ---: | ---: | ---: | ---: | --- |
| Exact vector ($T_3^{-1}$) | — | — | `0.0000%` | `5,009` | Exact |
| **Binary `regionSign`** | $96 \times 96$ | `0.01053` | **`4.1774%`** | `1,189` | $O(h)$ |
| **Binary `regionSign`** | $224 \times 224$ | `0.00448` | **`1.7579%`** | `2,357` | $O(h)$ |
| **SDF (`regionSign` + dist)** | $160 \times 160$ | `0.00629` | **`0.1008%`** | `3,240` | $O(h^2)$ |

Binary empirical order: $p = \ln(4.1774 / 1.7579) / \ln(223 / 95) \approx 1.01$. `SDF 160×160` uses 51% as many samples as `Binary 224×224` yet cuts error by **17.4×**.

## 4. Sub-demo 4: Vector Operations via `regionSignedDistance` & 2D BVH Benchmarks

A single $160 \times 160$ `regionSignedDistance` query on glyph `'B'` unlocks:
1. **Self-intersection-free dilation & erosion**: $R_{\pm r} = \{p \mid d_R(p) \le \pm r\}$.
2. **Polynomial smooth-min fillets**: $h = \operatorname{clamp}(\frac{1}{2} + \frac{b-a}{2k}, 0, 1)$, $\operatorname{smin}_k(a, b) = (1-h)b + ha - kh(1-h)$.
3. **Equidistant contours & pole of inaccessibility**: $p^* = \arg\min_{p \in \Omega} d_R(p)$ ($r_{\max} \approx 0.0639$ for `'B'`).
4. **Cross-genus topological morphing**: $R(t) = \{p \mid (1-t)d_C(p) + t\,d_B(p) \le 0\}$ (0 holes $\to$ 2 holes without vertex correspondence).

2D AABB-Tree BVH speedup (`rustc -O` vs. brute force):

| Scene Size ($|E|$) | Queries $Q$ | BVH Build | BVH Query | BVH Total | Brute Force | Speedup | Numerical Error |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Single glyph `'B'` (`E = 360`) | `25,600` ($160^2$) | `0.032 ms` | `3.61 ms` | **`3.65 ms`** | `30.62 ms` | **`8.4×`** | `0.00e0` |
| Phrase / formula (`E = 3,600`) | `65,536` ($256^2$) | `0.377 ms` | `13.03 ms` | **`13.41 ms`** | `782.76 ms` | **`58.4×`** | `0.00e0` |
| Dense text (`E = 14,400`) | `65,536` ($256^2$) | `1.603 ms` | `16.21 ms` | **`17.82 ms`** | `3,112.15 ms` | **`174.7×`** | `0.00e0` |

## 5. Selection Guide & Running

| Use Case | Recommended Method | Strengths | Limitations |
| --- | --- | --- | --- |
| Photos, continuous gradients, pixel textures | **Sub-demo 1** (`assetPixels`) | Works for any $T(x, y)$, minimal code | Fixed resolution; blurs on zoom |
| Vector shapes/glyphs with known piecewise inverse or rank-1 map | **Sub-demo 2** (`regionComponents`) | 100% exact vector, infinite zoom, exact holes | Requires deriving $T^{-1}$ or level sets |
| Arbitrary black-box nonlinear warps of vector shapes | **Sub-demo 3** (SDF + `regionFromField`) | No inverse needed, handles folds/splits, $O(h^2)$ | $O(h)$ corner rounding at sharp tips |

```bash
./lab/scripts/mathdraw-lab lab/demos/TransformComparison.hs
./lab/scripts/mathdraw-lab lab/demos/TransformComparison.hs --target sdfSubDemo
```
