-- Pure mathematical kernel for MathDraw.Lab.Manifold:
-- deterministic PRNG, C-infinity Fourier radial blobs with localized dents,
-- exact Dual-number frames and curvature, arc-length reparameterization,
-- Catmull-Rom interpolation, and 2D intersection/self-intersection checks.
module MathDraw.Lab.Internal.ManifoldMath
  ( LocalDent (..)
  , BlobSpec (..)
  , defaultBlobSpec
  , evalBlobDual
  , evalBlob
  , blobPoints
  , blobAnchor
  , blobContains
  , curveVelocityDual
  , curveFrameAndKappa
  , maxCurvatureOn
  , hasSelfIntersection
  , arcLengthParams
  , catmullRomChain
  , quadBezierSamples
  , quadBezierTangent
  , intersectConvexPolys
  ) where

import Data.Bits (shiftR, xor)
import Data.Word (Word64)
import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual (..), constD, dualVal)
import MathDraw.Lab.Euclid (dist2)
import MathDraw.Lab.Internal.Numeric (finite)

-- ============================================================================
-- Deterministic Pure PRNG (SplitMix64)
-- ============================================================================

splitMixNext :: Word64 -> (Double, Word64)
splitMixNext s =
  let z0 = s + 0x9e3779b97f4a7c15
      z1 = (z0 `xor` (z0 `shiftR` 30)) * 0xbf58476d1ce4e5b9
      z2 = (z1 `xor` (z1 `shiftR` 27)) * 0x94d049bb133111eb
      z3 = z2 `xor` (z2 `shiftR` 31)
      u  = fromIntegral (z3 `shiftR` 11) / fromIntegral ((1 :: Word64) * 9007199254740992)
  in (2.0 * u - 1.0, z0)

fourierCoeffs :: Int -> Int -> [(Double, Double)]
fourierCoeffs seed count
  | count <= 0 = []
  | otherwise  = go count (fromIntegral seed `xor` 0x243f6a8885a308d3)
  where
    go 0 _  = []
    go n st =
      let (a, st1) = splitMixNext st
          (b, st2) = splitMixNext st1
      in (a, b) : go (n - 1) st2

-- ============================================================================
-- Deterministic Smooth Blobs (Fourier Radial Basis + Localized Dents)
-- ============================================================================

data LocalDent = LocalDent
  { dentAngle :: Double
  , dentDepth :: Double
  , dentWidth :: Double
  } deriving (Show, Eq)

data BlobSpec = BlobSpec
  { blobSeed       :: Int
  , blobCenter     :: C.Pt2
  , blobAspect     :: (Double, Double)
  , blobAngle      :: Double
  , blobHarmonics  :: Int
  , blobAmplitude  :: Double
  , blobSmoothness :: Double
  , blobDents      :: [LocalDent]
  , blobMinRadius  :: Double
  , blobSamples    :: Int
  } deriving (Show, Eq)

defaultBlobSpec :: Int -> BlobSpec
defaultBlobSpec seed = BlobSpec
  { blobSeed       = seed
  , blobCenter     = (0.0, 0.0)
  , blobAspect     = (1.6, 1.1)
  , blobAngle      = 0.0
  , blobHarmonics  = 5
  , blobAmplitude  = 0.16
  , blobSmoothness = 2.0
  , blobDents      = []
  , blobMinRadius  = 0.25
  , blobSamples    = 160
  }

wrapPi :: Double -> Double
wrapPi th =
  let twoPi = 2.0 * pi
      k     = fromIntegral (floor ((th + pi) / twoPi) :: Int)
  in th - k * twoPi

wrapPiDual :: Dual -> Dual
wrapPiDual (Dual v dv) = Dual (wrapPi v) dv

evalRadiusDual :: BlobSpec -> Dual -> Dual
evalRadiusDual sp th =
  let kMax   = max 1 (blobHarmonics sp)
      coeffs = zip [2 .. kMax] (fourierCoeffs (blobSeed sp) (kMax - 1))
      alpha  = max 0.5 (blobSmoothness sp)
      amp    = blobAmplitude sp
      harmTerm (k, (ak, bk)) =
        let kf = fromIntegral k
            w  = amp / ((0.5 * kf) ** alpha)
            kt = constD kf * th
        in constD (w * ak) * cos kt + constD (w * bk) * sin kt
      dentTerm d =
        let sig = max 1.0e-3 (dentWidth d)
            dt  = wrapPiDual (th - constD (dentAngle d))
            u   = dt / constD sig
        in constD (dentDepth d) * exp (constD (-0.5) * u * u)
      rRaw = constD 1.0 + sum (map harmTerm coeffs) - sum (map dentTerm (blobDents sp))
      rMin = max 1.0e-3 (blobMinRadius sp)
  in if dualVal rRaw < rMin then constD rMin else rRaw

evalBlobDual :: BlobSpec -> Dual -> (Dual, Dual)
evalBlobDual sp th =
  let r        = evalRadiusDual sp th
      (rx, ry) = blobAspect sp
      lx       = constD rx * r * cos th
      ly       = constD ry * r * sin th
      ca       = constD (cos (blobAngle sp))
      sa       = constD (sin (blobAngle sp))
      (cx, cy) = blobCenter sp
  in (constD cx + ca * lx - sa * ly, constD cy + sa * lx + ca * ly)

evalBlob :: BlobSpec -> Double -> C.Pt2
evalBlob sp th =
  let (Dual x _, Dual y _) = evalBlobDual sp (constD th)
  in (x, y)

blobPoints :: BlobSpec -> [C.Pt2]
blobPoints sp =
  let n = max 12 (blobSamples sp)
  in [evalBlob sp (2.0 * pi * fromIntegral i / fromIntegral n) | i <- [0 .. n - 1]]

blobAnchor :: BlobSpec -> Double -> Double -> C.Pt2
blobAnchor sp rho th =
  let (cx, cy) = blobCenter sp
      (bx, by) = evalBlob sp th
  in (cx + rho * (bx - cx), cy + rho * (by - cy))

blobContains :: BlobSpec -> C.Pt2 -> Bool
blobContains sp (px, py) =
  let (cx, cy) = blobCenter sp
      dx       = px - cx
      dy       = py - cy
      ca       = cos (blobAngle sp)
      sa       = sin (blobAngle sp)
      lx       = ca * dx + sa * dy
      ly       = -sa * dx + ca * dy
      (rx, ry) = blobAspect sp
  in if rx <= 1.0e-12 || ry <= 1.0e-12
       then False
       else let ux = lx / rx
                uy = ly / ry
                th = atan2 uy ux
                r  = dualVal (evalRadiusDual sp (constD th))
            in hypot2 ux uy <= r

hypot2 :: Double -> Double -> Double
hypot2 x y = sqrt (x * x + y * y)

-- ============================================================================
-- Exact Dual-Number Velocity, Frenet Frame, Curvature & Self-Intersection
-- ============================================================================

curveVelocityDual :: (Dual -> (Dual, Dual)) -> Double -> (C.Pt2, C.Pt2)
curveVelocityDual f t =
  let (Dual x dx, Dual y dy) = f (Dual t 1.0)
  in ((x, y), (dx, dy))

curveFrameAndKappa
  :: (Dual -> (Dual, Dual))
  -> Double
  -> Either String (C.Pt2, C.Pt2, C.Pt2, Double)
curveFrameAndKappa f t =
  let (p@(px, py), (vx, vy)) = curveVelocityDual f t
      spd = hypot2 vx vy
  in if not (finite px && finite py && finite vx && finite vy) || spd < 1.0e-12
       then Left ("curveFrameAndKappa: zero or non-finite velocity")
       else let tx = vx / spd
                ty = vy / spd
                nx = ty
                ny = -tx
                h  = 1.0e-5
                (_, (vxP, vyP)) = curveVelocityDual f (t + h)
                (_, (vxM, vyM)) = curveVelocityDual f (t - h)
                dAng = wrapPi (atan2 vyP vxP - atan2 vyM vxM)
                kappa = dAng / (2.0 * h * spd)
            in if finite kappa
                 then Right (p, (tx, ty), (nx, ny), kappa)
                 else Left ("curveFrameAndKappa: non-finite curvature")

maxCurvatureOn :: (Dual -> (Dual, Dual)) -> (Double, Double) -> Int -> Either String Double
maxCurvatureOn f (t0, t1) samples
  | samples < 4 || t1 <= t0 = Left ("maxCurvatureOn: invalid domain or samples")
  | otherwise = do
      let ts = [t0 + (t1 - t0) * fromIntegral i / fromIntegral samples | i <- [0 .. samples - 1]]
      ks <- mapM (\t -> (\(_, _, _, k) -> abs k) <$> curveFrameAndKappa f t) ts
      pure (maximum ks)

orient2 :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Double
orient2 (ax, ay) (bx, by) (cx, cy) = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)

segmentsCross :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Bool
segmentsCross a b c d =
  let o1 = orient2 a b c
      o2 = orient2 a b d
      o3 = orient2 c d a
      o4 = orient2 c d b
  in o1 * o2 < -1.0e-14 && o3 * o4 < -1.0e-14

hasSelfIntersection :: Bool -> [C.Pt2] -> Bool
hasSelfIntersection closed pts =
  let n = length pts
      segs = if closed
               then zip pts (drop 1 pts ++ take 1 pts)
               else zip pts (drop 1 pts)
      m = length segs
      indexed = zip [0 :: Int ..] segs
      adjacent i j = abs (i - j) <= 1 || (closed && ((i == 0 && j == m - 1) || (j == 0 && i == m - 1)))
  in n >= 4 && any (\(i, (a, b)) -> any (\(j, (c, d)) -> i < j && not (adjacent i j) && segmentsCross a b c d) indexed) indexed

-- ============================================================================
-- Arc-Length Reparameterization, Bezier & Catmull-Rom Helpers
-- ============================================================================

arcLengthParams :: (Double -> C.Pt2) -> Int -> Int -> [Double]
arcLengthParams f dense count
  | count <= 1 = [0.5]
  | otherwise =
      let n   = max 64 dense
          ts  = [fromIntegral i / fromIntegral n | i <- [0 .. n]]
          pts = map f ts
          lens = scanl (+) 0.0 (zipWith dist2 pts (drop 1 pts))
          total = last lens
          table = zip lens ts
          lookupS target = go table
            where
              go [] = 1.0
              go [(_, t)] = t
              go ((s0, t0) : rest@((s1, t1) : _))
                | target <= s1 || s1 <= s0 =
                    let frac = if s1 <= s0 then 0.0 else (target - s0) / (s1 - s0)
                    in t0 + max 0.0 (min 1.0 frac) * (t1 - t0)
                | otherwise = go rest
      in if total <= 1.0e-12
           then [fromIntegral i / fromIntegral (count - 1) | i <- [0 .. count - 1]]
           else [lookupS (total * fromIntegral i / fromIntegral (count - 1)) | i <- [0 .. count - 1]]

catmullRomSeg :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> C.Pt2
catmullRomSeg (x0, y0) (x1, y1) (x2, y2) (x3, y3) t =
  let t2 = t * t
      t3 = t2 * t
      eval a b c d = 0.5 * ((2.0 * b) + (-a + c) * t + (2.0 * a - 5.0 * b + 4.0 * c - d) * t2 + (-a + 3.0 * b - 3.0 * c + d) * t3)
  in (eval x0 x1 x2 x3, eval y0 y1 y2 y3)

catmullRomChain :: [C.Pt2] -> Int -> [C.Pt2]
catmullRomChain pts perSeg
  | length pts < 2 = pts
  | otherwise =
      let m = max 2 perSeg
          ext = head pts : pts ++ [last pts]
          quads = zip4 ext (drop 1 ext) (drop 2 ext) (drop 3 ext)
          sampleQ (p0, p1, p2, p3) = [catmullRomSeg p0 p1 p2 p3 (fromIntegral i / fromIntegral m) | i <- [0 .. m - 1]]
      in concatMap sampleQ quads ++ [last pts]
  where
    zip4 (a:as) (b:bs) (c:cs) (d:ds) = (a,b,c,d) : zip4 as bs cs ds
    zip4 _ _ _ _                     = []

quadBezierSamples :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Int -> [C.Pt2]
quadBezierSamples (x0, y0) (x1, y1) (x2, y2) n =
  let m = max 2 n
      eval t =
        let u = 1.0 - t
        in (u * u * x0 + 2.0 * u * t * x1 + t * t * x2, u * u * y0 + 2.0 * u * t * y1 + t * t * y2)
  in [eval (fromIntegral i / fromIntegral m) | i <- [0 .. m]]

quadBezierTangent :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> C.Pt2
quadBezierTangent (x0, y0) (x1, y1) (x2, y2) t =
  let u = 1.0 - t
  in (2.0 * u * (x1 - x0) + 2.0 * t * (x2 - x1), 2.0 * u * (y1 - y0) + 2.0 * t * (y2 - y1))

-- ============================================================================
-- 2D Convex Polygon Intersection (Sutherland-Hodgman)
-- ============================================================================

signedArea2 :: [C.Pt2] -> Double
signedArea2 pts =
  let segs = zip pts (drop 1 pts ++ take 1 pts)
  in 0.5 * sum [x1 * y2 - x2 * y1 | ((x1, y1), (x2, y2)) <- segs]

ensureCCW :: [C.Pt2] -> [C.Pt2]
ensureCCW pts = if signedArea2 pts < 0.0 then reverse pts else pts

clipHalfPlane :: C.Pt2 -> C.Pt2 -> [C.Pt2] -> [C.Pt2]
clipHalfPlane _ _ [] = []
clipHalfPlane a b poly =
  let inside p = orient2 a b p >= -1.0e-12
      inter p1@(x1, y1) p2@(x2, y2) =
        let d1 = orient2 a b p1
            d2 = orient2 a b p2
            denom = d1 - d2
            t = if abs denom < 1.0e-15 then 0.5 else d1 / denom
        in (x1 + t * (x2 - x1), y1 + t * (y2 - y1))
      step (s, e)
        | inside s && inside e = [e]
        | inside s             = [inter s e]
        | inside e             = [inter s e, e]
        | otherwise            = []
  in concatMap step (zip poly (drop 1 poly ++ take 1 poly))

intersectConvexPolys :: [C.Pt2] -> [C.Pt2] -> [C.Pt2]
intersectConvexPolys subj clip
  | length subj < 3 || length clip < 3 = []
  | otherwise =
      let cPoly = ensureCCW clip
          edges = zip cPoly (drop 1 cPoly ++ take 1 cPoly)
      in foldl (\acc (a, b) -> clipHalfPlane a b acc) (ensureCCW subj) edges
