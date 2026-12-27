-- MandelbulbDemo.hs
-- Pure Haskell2010 procedural 3D Power-8 Mandelbulb fractal (z -> z^8 + c):
--   * Analytical Triplex Distance Estimator (DE) with orbit-trap coloring
--   * Brick-based Octree-Pruned 3D Surface Nets isosurface extraction
--   * 2-step Newton projection onto the exact DE(p) = iso surface
--   * Analytical tetrahedron-gradient normals (sub-voxel micro-relief)
--   * 6-tap directional DE Ambient Occlusion + 14-step soft DE shadows
--   * Warm antique-gold / sandstone palette on midnight-navy canvas
--   * Pure vector PDF output via MathDraw Type 4 Gouraud shading
module Main (main, renderPreview) where

import Data.Array.Unboxed (UArray, (!), listArray)
import Data.Bits (shiftL, (.|.))
import qualified Data.IntMap.Strict as IM
import Data.List (foldl')
import DemoText
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Viewport, Camera & Fractal Domain Constants
--------------------------------------------------------------------------------

vpW, vpH :: Double
vpW = 600.0
vpH = 600.0

-- Slightly elevated 3/4 view showing the polar crown crater & 8-fold equatorial buds
camEyePos :: Pt3
camEyePos = (0.52, -3.62, 2.02)

camTargetPos :: Pt3
camTargetPos = (0.0, 0.0, -0.02)

camFov :: Double
camFov = 38.0

-- Grid resolution (must be a multiple of brickSz = 4).
-- 104^3 gives crisp multi-scale fractal detail while keeping pure-vector PDF compact.
gridN :: Int
gridN = 160

brickSz :: Int
brickSz = 4

domainHalf :: Double
domainHalf = 1.26

cellH :: Double
cellH = (2.0 * domainHalf) / fromIntegral gridN

isoLevel :: Double
isoLevel = 0.0028

gridCoord :: Int -> Double
gridCoord i = -domainHalf + fromIntegral i * cellH

--------------------------------------------------------------------------------
-- 2. Strict 3D Vector Helpers
--------------------------------------------------------------------------------

clamp01 :: Double -> Double
clamp01 x
  | x < 0.0   = 0.0
  | x > 1.0   = 1.0
  | otherwise = x
{-# INLINE clamp01 #-}

clampNeg1To1 :: Double -> Double
clampNeg1To1 x
  | x < -1.0  = -1.0
  | x >  1.0  =  1.0
  | otherwise =  x
{-# INLINE clampNeg1To1 #-}

lerp :: Double -> Double -> Double -> Double
lerp a b t = a + (b - a) * t
{-# INLINE lerp #-}

lerpRgb :: (Double, Double, Double) -> (Double, Double, Double) -> Double -> (Double, Double, Double)
lerpRgb (r0, g0, b0) (r1, g1, b1) t =
  (lerp r0 r1 t, lerp g0 g1 t, lerp b0 b1 t)
{-# INLINE lerpRgb #-}

--------------------------------------------------------------------------------
-- 3. Power-8 Mandelbulb Analytical Distance Estimator & Orbit Traps
--------------------------------------------------------------------------------

-- Fast scalar Power-8 Mandelbulb DE (used during octree pruning & grid sampling)
mandelbulbDE :: Pt3 -> Double
mandelbulbDE (cx, cy, cz) = go (0 :: Int) cx cy cz 1.0
  where
    maxIter = 12 :: Int
    go i zx zy zz dr
      | i >= maxIter = 0.0
      | otherwise =
          let r2 = zx * zx + zy * zy + zz * zz
          in if r2 > 4.0
               then
                 let r = sqrt r2
                 in 0.5 * r * log r / dr
               else
                 let r   = sqrt r2
                     invR = if r > 1.0e-12 then 1.0 / r else 0.0
                     th  = acos (clampNeg1To1 (zz * invR))
                     ph  = atan2 zy zx
                     r2' = r2 * r2          -- r^4
                     r7  = r2' * r2 * r     -- r^7
                     zr  = r2' * r2'        -- r^8
                     dr' = 8.0 * r7 * dr + 1.0
                     th8 = 8.0 * th
                     ph8 = 8.0 * ph
                     sTh = sin th8
                     nx  = zr * sTh * cos ph8 + cx
                     ny  = zr * sTh * sin ph8 + cy
                     nz  = zr * cos th8       + cz
                 in go (i + 1) nx ny nz dr'
{-# INLINE mandelbulbDE #-}

-- Full Mandelbulb evaluation returning (DE, minTrapR, minTrapZ, finalIterFrac)
mandelbulbDETrap :: Pt3 -> (Double, Double, Double, Double)
mandelbulbDETrap (cx, cy, cz) = go (0 :: Int) cx cy cz 1.0 1.0e9 1.0e9
  where
    maxIter = 12 :: Int
    go i zx zy zz dr tr tz
      | i >= maxIter = (0.0, tr, tz, 1.0)
      | otherwise =
          let r2 = zx * zx + zy * zy + zz * zz
              r  = sqrt r2
              tr' = min tr r
              tz' = min tz (abs zz)
          in if r2 > 4.0
               then (0.5 * r * log r / dr, tr', tz', fromIntegral i / fromIntegral maxIter)
               else
                 let invR = if r > 1.0e-12 then 1.0 / r else 0.0
                     th  = acos (clampNeg1To1 (zz * invR))
                     ph  = atan2 zy zx
                     r2' = r2 * r2
                     r7  = r2' * r2 * r
                     zr  = r2' * r2'
                     dr' = 8.0 * r7 * dr + 1.0
                     th8 = 8.0 * th
                     ph8 = 8.0 * ph
                     sTh = sin th8
                     nx  = zr * sTh * cos ph8 + cx
                     ny  = zr * sTh * sin ph8 + cy
                     nz  = zr * cos th8       + cz
                 in go (i + 1) nx ny nz dr' tr' tz'

-- Signed field: negative inside, positive outside
sdf :: Pt3 -> Double
sdf p = mandelbulbDE p - isoLevel
{-# INLINE sdf #-}

-- 4-tap tetrahedron analytical gradient normal (captures sub-voxel micro-relief)
mandelbulbNormal :: Pt3 -> Pt3
mandelbulbNormal (x, y, z) =
  let e  = 0.0004
      d1 = mandelbulbDE (x + e, y - e, z - e)
      d2 = mandelbulbDE (x - e, y - e, z + e)
      d3 = mandelbulbDE (x - e, y + e, z - e)
      d4 = mandelbulbDE (x + e, y + e, z + e)
      gx = d1 - d2 - d3 + d4
      gy = -d1 - d2 + d3 + d4
      gz = -d1 + d2 - d3 + d4
  in vUnit (gx, gy, gz)

-- 2-step Newton projection onto DE(p) = isoLevel, clamped within the cell
projectToIso :: Pt3 -> Pt3
projectToIso p0 = step (step p0)
  where
    maxShift = 0.45 * cellH
    step p =
      let d = sdf p
          n = mandelbulbNormal p
          s = max (-maxShift) (min maxShift d)
      in vSub p (vScale s n)

--------------------------------------------------------------------------------
-- 4. Multi-Scale Sandstone / Antique Gold Shading (DE AO + Soft DE Shadows)
--------------------------------------------------------------------------------

-- 6-tap directional DE Ambient Occlusion
computeAO :: Pt3 -> Pt3 -> Double
computeAO p n =
  let taps :: [(Double, Double)]
      taps =
        [ (0.012, 0.34)
        , (0.026, 0.28)
        , (0.052, 0.22)
        , (0.100, 0.16)
        , (0.190, 0.11)
        , (0.340, 0.07)
        ]
      occ = foldl' (\acc (t, w) ->
              let q = vAdd p (vScale t n)
                  d = mandelbulbDE q
                  delta = max 0.0 (t - d) / t
              in acc + w * delta
            ) 0.0 taps
  in clamp01 (1.0 - 1.38 * occ)

-- 14-step soft DE shadow ray march toward key light
computeSoftShadow :: Pt3 -> Pt3 -> Double
computeSoftShadow p lDir = go (0 :: Int) 0.018 1.0
  where
    go i t res
      | i >= 14 || t > 1.65 = clamp01 res
      | otherwise =
          let q = vAdd p (vScale t lDir)
              d = mandelbulbDE q - 0.5 * isoLevel
          in if d < 0.0005
               then 0.08
               else
                 let res' = min res (6.5 * d / t)
                     stepT = max 0.014 (min 0.18 d)
                 in go (i + 1) (t + stepT) res'

-- Warm sandstone / antique gold shader matching the reference Mandelbulb aesthetic
shadeFractal :: Pt3 -> Pt3 -> (Double, Double, Double)
shadeFractal p n =
  let (_, tr, tz, _) = mandelbulbDETrap p
      v     = vUnit (vSub camEyePos p)
      lKey  = vUnit (-0.36, -0.56, 0.75)
      lFill = vUnit ( 0.72, -0.28, -0.18)
      lRim  = vUnit ( 0.15,  0.65,  0.74)
      hVec  = vUnit (vAdd lKey v)

      ao    = computeAO p n
      sh    = computeSoftShadow (vAdd p (vScale 0.008 n)) lKey
      ndKey = max 0.0 (vDot n lKey)
      ndFil = max 0.0 (vDot n lFill)
      ndRim = max 0.0 (vDot n lRim)
      ndv   = max 0.0 (vDot n v)
      fres  = (1.0 - ndv) ** 2.6
      spec  = 0.16 * (max 0.0 (vDot n hVec) ** 18.0) * sh * ao

      -- Multi-stop scientific gradient:
      --   Deep crevices/low-trap -> Sapphire/Indigo -> Amethyst-Coral -> Molten Gold -> Champagne tips
      (_, _, pz) = p
      radN = clamp01 ((vNorm p - 0.78) / 0.40)
      latN = clamp01 ((pz + 0.95) / 1.90)
      tR   = clamp01 ((tr - 0.22) / 0.72)
      tZ   = clamp01 (tz / 0.58)
      -- Combined multi-scale gradient spanning full [0,1] from cool deep valleys to sunlit gold buds
      uRaw  = 0.42 * radN + 0.22 * latN + 0.18 * tR + 0.06 * tZ + 0.12 * ao
      uGrad = clamp01 ((uRaw - 0.20) / 0.68)
      c0 = (0.08, 0.24, 0.64)  -- Deep sapphire-cobalt valleys
      c1 = (0.38, 0.18, 0.68)  -- Royal amethyst-violet
      c2 = (0.82, 0.26, 0.46)  -- Luminous crimson-coral
      c3 = (0.95, 0.58, 0.20)  -- Molten copper-amber
      c4 = (1.00, 0.89, 0.54)  -- Sunlit champagne-gold tips
      gradCol u
        | u < 0.25  = lerpRgb c0 c1 (u / 0.25)
        | u < 0.52  = lerpRgb c1 c2 ((u - 0.25) / 0.27)
        | u < 0.78  = lerpRgb c2 c3 ((u - 0.52) / 0.26)
        | otherwise = lerpRgb c3 c4 ((u - 0.78) / 0.22)
      (ar, ag, ab) = gradCol uGrad

      -- Lighting accumulation
      diffKey = (0.14 + 0.86 * sh) * (ndKey ** 0.88)
      ambTerm = 0.20 * (ao ** 1.25)
      filTerm = 0.18 * ndFil * ao
      rimTerm = 0.16 * ndRim * fres * ao

      -- Warm key light, slightly cool-slate shadow fill, golden grazing rim
      r = ar * (ambTerm + 1.05 * diffKey * (0.42 + 0.58 * ao) + 0.75 * filTerm) + 0.95 * spec + 0.85 * rimTerm
      g = ag * (ambTerm + 0.96 * diffKey * (0.42 + 0.58 * ao) + 0.80 * filTerm) + 0.84 * spec + 0.72 * rimTerm
      b = ab * (ambTerm + 0.78 * diffKey * (0.42 + 0.58 * ao) + 0.95 * filTerm) + 0.62 * spec + 0.48 * rimTerm

      -- Gentle filmic tone-curve & contrast lift
      tone x =
        let y = clamp01 x
        in y / (y + 0.18) * 1.18
  in (clamp01 (tone r), clamp01 (tone g), clamp01 (tone b))

--------------------------------------------------------------------------------
-- 5. Brick-Based Octree-Pruned 3D Surface Nets Extractor
--------------------------------------------------------------------------------

-- Pack 3D cell coordinates (0..gridN-1) into a single Int key
cellKey :: Int -> Int -> Int -> Int
cellKey ix iy iz = ix .|. (iy `shiftL` 8) .|. (iz `shiftL` 16)
{-# INLINE cellKey #-}

-- 12 cube edges by local corner index (0..7 where bit0=x, bit1=y, bit2=z)
cubeEdges :: [(Int, Int)]
cubeEdges =
  [ (0, 1), (2, 3), (4, 5), (6, 7)
  , (0, 2), (1, 3), (4, 6), (5, 7)
  , (0, 4), (1, 5), (2, 6), (3, 7)
  ]

cornerOffset :: Int -> (Int, Int, Int)
cornerOffset 0 = (0, 0, 0)
cornerOffset 1 = (1, 0, 0)
cornerOffset 2 = (0, 1, 0)
cornerOffset 3 = (1, 1, 0)
cornerOffset 4 = (0, 0, 1)
cornerOffset 5 = (1, 0, 1)
cornerOffset 6 = (0, 1, 1)
cornerOffset 7 = (1, 1, 1)
cornerOffset _ = (0, 0, 0)
{-# INLINE cornerOffset #-}

-- Collect all active bricks (bx, by, bz) of size brickSz^3 that may intersect isoLevel
collectActiveBricks :: [(Int, Int, Int)]
collectActiveBricks =
  let nB = gridN `div` brickSz

      goBox x0 x1 y0 y1 z0 z1 acc
        | x0 >= x1 || y0 >= y1 || z0 >= z1 = acc
        | (x1 - x0) <= 1 && (y1 - y0) <= 1 && (z1 - z0) <= 1 =
            let cx = gridCoord (x0 * brickSz) + 0.5 * fromIntegral brickSz * cellH
                cy = gridCoord (y0 * brickSz) + 0.5 * fromIntegral brickSz * cellH
                cz = gridCoord (z0 * brickSz) + 0.5 * fromIntegral brickSz * cellH
                halfDiag = 0.8660254 * fromIntegral brickSz * cellH
                d = mandelbulbDE (cx, cy, cz) - isoLevel
            in if d > 1.25 * halfDiag then acc else (x0, y0, z0) : acc
        | otherwise =
            let dx = fromIntegral ((x1 - x0) * brickSz) * cellH
                dy = fromIntegral ((y1 - y0) * brickSz) * cellH
                dz = fromIntegral ((z1 - z0) * brickSz) * cellH
                cx = gridCoord (x0 * brickSz) + 0.5 * dx
                cy = gridCoord (y0 * brickSz) + 0.5 * dy
                cz = gridCoord (z0 * brickSz) + 0.5 * dz
                halfDiag = 0.5 * sqrt (dx * dx + dy * dy + dz * dz)
                d = mandelbulbDE (cx, cy, cz) - isoLevel
            in if d > 1.25 * halfDiag
                 then acc
                 else
                   let xm = (x0 + x1) `div` 2
                       ym = (y0 + y1) `div` 2
                       zm = (z0 + z1) `div` 2
                       xs = if x1 - x0 <= 1 then [(x0, x1)] else [(x0, xm), (xm, x1)]
                       ys = if y1 - y0 <= 1 then [(y0, y1)] else [(y0, ym), (ym, y1)]
                       zs = if z1 - z0 <= 1 then [(z0, z1)] else [(z0, zm), (zm, z1)]
                   in foldl' (\a (ax0, ax1) ->
                        foldl' (\a1 (ay0, ay1) ->
                          foldl' (\a2 (az0, az1) ->
                            goBox ax0 ax1 ay0 ay1 az0 az1 a2
                          ) a1 zs
                        ) a ys
                      ) acc xs
  in goBox 0 nB 0 nB 0 nB []

-- Sample a 5x5x5 corner block for one brick and extract all surface-crossing cells
-- Each cell entry stores: (cellKey, (ix, iy, iz, vertexPos, corner0Sign, cornerXSign, cornerYSign, cornerZSign))
data CellInfo = CellInfo
  { ciKey  :: !Int
  , ciX    :: !Int
  , ciY    :: !Int
  , ciZ    :: !Int
  , ciPos  :: !Pt3
  , ciS0   :: !Bool   -- True if corner (ix, iy, iz) is inside (f < 0)
  , ciSX   :: !Bool   -- True if corner (ix+1, iy, iz) is inside
  , ciSY   :: !Bool   -- True if corner (ix, iy+1, iz) is inside
  , ciSZ   :: !Bool   -- True if corner (ix, iy, iz+1) is inside
  }

extractBrickCells :: (Int, Int, Int) -> [CellInfo] -> [CellInfo]
extractBrickCells (bx, by, bz) acc0 =
  let xBase = bx * brickSz
      yBase = by * brickSz
      zBase = bz * brickSz
      sLen  = brickSz + 1
      arr :: UArray Int Double
      arr = listArray (0, sLen * sLen * sLen - 1)
        [ sdf (gridCoord (xBase + dx), gridCoord (yBase + dy), gridCoord (zBase + dz))
        | dz <- [0 .. brickSz]
        , dy <- [0 .. brickSz]
        , dx <- [0 .. brickSz]
        ]
      val dx dy dz = arr ! (dx + sLen * (dy + sLen * dz))
      stepCell acc (lx, ly, lz) =
        let f0 = val lx       ly       lz
            f1 = val (lx + 1) ly       lz
            f2 = val lx       (ly + 1) lz
            f3 = val (lx + 1) (ly + 1) lz
            f4 = val lx       ly       (lz + 1)
            f5 = val (lx + 1) ly       (lz + 1)
            f6 = val lx       (ly + 1) (lz + 1)
            f7 = val (lx + 1) (ly + 1) (lz + 1)
            in0 = f0 < 0.0; in1 = f1 < 0.0; in2 = f2 < 0.0; in3 = f3 < 0.0
            in4 = f4 < 0.0; in5 = f5 < 0.0; in6 = f6 < 0.0; in7 = f7 < 0.0
            allSame = (in0 == in1) && (in0 == in2) && (in0 == in3)
                      && (in0 == in4) && (in0 == in5) && (in0 == in6) && (in0 == in7)
        in if allSame
             then acc
             else
               let ix = xBase + lx
                   iy = yBase + ly
                   iz = zBase + lz
                   fs = [f0, f1, f2, f3, f4, f5, f6, f7]
                   fAt k = fs !! k
                   (sx, sy, sz, cnt) = foldl' (\(ax, ay, az, c) (e0, e1) ->
                     let va = fAt e0
                         vb = fAt e1
                     in if (va < 0.0) /= (vb < 0.0)
                          then
                            let t = clamp01 (va / (va - vb))
                                (ox0, oy0, oz0) = cornerOffset e0
                                (ox1, oy1, oz1) = cornerOffset e1
                                px = gridCoord ix + (fromIntegral ox0 + t * fromIntegral (ox1 - ox0)) * cellH
                                py = gridCoord iy + (fromIntegral oy0 + t * fromIntegral (oy1 - oy0)) * cellH
                                pz = gridCoord iz + (fromIntegral oz0 + t * fromIntegral (oz1 - oz0)) * cellH
                            in (ax + px, ay + py, az + pz, c + (1 :: Int))
                          else (ax, ay, az, c)
                     ) (0.0, 0.0, 0.0, 0) cubeEdges
                   invC = 1.0 / fromIntegral (max 1 cnt)
                   rawP = (sx * invC, sy * invC, sz * invC)
                   snappedP = projectToIso rawP
               in CellInfo
                    { ciKey = cellKey ix iy iz
                    , ciX   = ix
                    , ciY   = iy
                    , ciZ   = iz
                    , ciPos = snappedP
                    , ciS0  = in0
                    , ciSX  = in1
                    , ciSY  = in2
                    , ciSZ  = in4
                    } : acc
      coords = [ (lx, ly, lz)
               | lz <- [0 .. brickSz - 1]
               , ly <- [0 .. brickSz - 1]
               , lx <- [0 .. brickSz - 1] ]
  in foldl' stepCell acc0 coords

-- Build the front-facing Surface Nets mesh with analytical DE shading
buildMandelbulbMesh :: Draw (Mesh3D, Int, Int)
buildMandelbulbMesh = do
  let bricks = collectActiveBricks
      cells  = foldl' (flip extractBrickCells) [] bricks
      -- Map cellKey -> (globalIdx, CellInfo)
      cellMap :: IM.IntMap (Int, CellInfo)
      cellMap = IM.fromList [ (ciKey ci, (idx, ci)) | (idx, ci) <- zip [0 ..] cells ]

      -- Emit quads for the 3 canonical edges of each cell if sign flips
      -- Culls strictly back-facing quads (dot(normal, viewDir) < -0.22) to halve PDF size
      -- while keeping silhouette contours 100% watertight.
      tryQuad :: Int -> Int -> Int -> Int -> Bool -> [[Int]] -> [[Int]]
      tryQuad k0 k1 k2 k3 flipW acc =
        case (IM.lookup k0 cellMap, IM.lookup k1 cellMap, IM.lookup k2 cellMap, IM.lookup k3 cellMap) of
          (Just (i0, c0), Just (i1, c1), Just (i2, c2), Just (i3, c3)) ->
            let (a, b, c, d, pa, pb, pc, pd) =
                  if flipW
                    then (i0, i3, i2, i1, ciPos c0, ciPos c3, ciPos c2, ciPos c1)
                    else (i0, i1, i2, i3, ciPos c0, ciPos c1, ciPos c2, ciPos c3)
                qNorm = vUnit (vCross (vSub pc pa) (vSub pd pb))
                qCent = vScale 0.25 (vAdd (vAdd pa pb) (vAdd pc pd))
                vDir  = vUnit (vSub camEyePos qCent)
            in if vDot qNorm vDir > -0.22
                 then [a, b, c] : [a, c, d] : acc
                 else acc
          _ -> acc

      rawFaces = foldl' (\acc ci ->
        let ix = ciX ci; iy = ciY ci; iz = ciZ ci
            s0 = ciS0 ci
            -- Edge along +X: shared by cells (ix, iy, iz), (ix, iy-1, iz), (ix, iy-1, iz-1), (ix, iy, iz-1)
            a1 = if s0 /= ciSX ci && iy > 0 && iz > 0
                   then tryQuad
                          (cellKey ix iy       iz)
                          (cellKey ix (iy - 1) iz)
                          (cellKey ix (iy - 1) (iz - 1))
                          (cellKey ix iy       (iz - 1))
                          (not s0) acc
                   else acc
            -- Edge along +Y: shared by cells (ix, iy, iz), (ix, iy, iz-1), (ix-1, iy, iz-1), (ix-1, iy, iz)
            a2 = if s0 /= ciSY ci && ix > 0 && iz > 0
                   then tryQuad
                          (cellKey ix       iy iz)
                          (cellKey ix       iy (iz - 1))
                          (cellKey (ix - 1) iy (iz - 1))
                          (cellKey (ix - 1) iy iz)
                          (not s0) a1
                   else a1
            -- Edge along +Z: shared by cells (ix, iy, iz), (ix-1, iy, iz), (ix-1, iy-1, iz), (ix, iy-1, iz)
            a3 = if s0 /= ciSZ ci && ix > 0 && iy > 0
                   then tryQuad
                          (cellKey ix       iy       iz)
                          (cellKey (ix - 1) iy       iz)
                          (cellKey (ix - 1) (iy - 1) iz)
                          (cellKey ix       (iy - 1) iz)
                          (not s0) a2
                   else a2
        in a3
        ) [] cells

      -- Compact vertices: keep ONLY vertices referenced by surviving front-facing triangles
      usedSet = foldl' (\m tri -> foldl' (\m' v -> IM.insert v () m') m tri) IM.empty rawFaces
      usedList = IM.keys usedSet
      remap :: IM.IntMap Int
      remap = IM.fromList (zip usedList [0 ..])

      cellArr = IM.fromList (zip [0 ..] cells)
      (finalVerts, finalCols) = unzip
        [ let ci = cellArr IM.! oldIdx
              p  = ciPos ci
              n  = mandelbulbNormal p
              c  = shadeFractal p n
          in (p, c)
        | oldIdx <- usedList
        ]
      finalFaces = [ [remap IM.! i0, remap IM.! i1, remap IM.! i2] | [i0, i1, i2] <- rawFaces ]
      colMap     = IM.fromList (zip [0 ..] finalCols)
      cornerCols = [ colMap IM.! idx | tri <- finalFaces, idx <- tri ]

  mRaw <- meshPolyhedron finalVerts finalFaces
  m    <- meshSetVertexColors cornerCols mRaw
  pure (m, length finalVerts, length finalFaces)

--------------------------------------------------------------------------------
-- 6. Minimalist Dark-Mode Museum Overlay
--------------------------------------------------------------------------------

buildOverlay :: Fonts -> Int -> Int -> Draw Overlay2DLayer
buildOverlay fonts nVerts nTris = do
  let inkGold  = rgb  0.92 0.78 0.48
      inkMute  = rgba 0.72 0.75 0.82 0.82
      inkFrame = rgba 0.84 0.72 0.46 0.28
      stFrame  = strokeSolid inkFrame 0.65

      border = pathItem
        [ MoveTo (16.0, 16.0), LineTo (vpW - 16.0, 16.0)
        , LineTo (vpW - 16.0, vpH - 16.0), LineTo (16.0, vpH - 16.0), ClosePath ]
        Nothing (Just stFrame)

  t1 <- stampSpec (specLatn fonts 15.0) 30.0 (vpH - 42.0) inkGold "MANDELBULB  P = 8"
  t2 <- stampSpec (specHan fonts 8.5) 30.0 (vpH - 57.0) inkMute
          "三维分形隐式等值面  |  z -> z^8 + c"
  let statStr = "SURFACE NETS " ++ show gridN ++ "^3  |  "
                ++ show nVerts ++ " VERTS  |  "
                ++ show nTris  ++ " TRIS  |  PURE VECTOR TYPE 4"
  t3 <- stampSpec (specLatn fonts 6.8) 30.0 26.0 inkMute statStr
  pure (overlayFromNodes [OverlayPath border, t1, t2, t3])

--------------------------------------------------------------------------------
-- 7. Scene Assembly
--------------------------------------------------------------------------------

buildScene :: Fonts -> Draw Box2D
buildScene fonts = do
  (bulbMesh, nV, nT) <- buildMandelbulbMesh
  overlay <- buildOverlay fonts nV nT

  let mat = defaultMaterial
        { matBaseColor      = rgb 1.0 1.0 1.0
        , matBackColor      = Nothing
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      cam = defaultCamera
        { camEye    = camEyePos
        , camTarget = camTargetPos
        , camFovDeg = camFov
        }
      -- Pure ambient in MathDraw so our analytical DE + AO + soft-shadow shader
      -- baked into vertex colors drives 100% of the lighting fidelity.
      lit = LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = defaultRender { bgColor = Just (rgb 0.014 0.022 0.044) }
      tun = defaultTuning
        { tunPanelBorderWidthPt       = 0.0
        , tunMaxVisibilityMemoryBytes = 1024 * 1024 * 1024
        }
      vw  = defaultView
        { viewCamera   = cam
        , viewLighting = lit
        , viewRender   = ren
        , viewTuning   = Just tun
        }

      scene = mconcat
        [ meshNode bulbMesh mat noSilhouette
        , overlayNode overlay
        ]

  renderScene vw (Viewport vpW vpH) scene

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  fonts <- loadFonts
  runMathDrawDefault (buildScene fonts >>= pdf "review/mandelbulb_p8_vector.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
