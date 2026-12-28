-- Pure mathematical kernel for MathDraw.Lab.Sketch:
-- SplitMix64 deterministic PRNG, continuous 2D spatial wobble field,
-- Rough.js-style bowed/multi-pass segment sketching, adaptive Bezier flattening,
-- rotated even-odd scanline hachure/cross-hatch/zigzag filling, and 3D curve jitter.
module MathDraw.Lab.Internal.SketchMath
  ( SketchFillStyle (..)
  , GlyphSketchMode (..)
  , SketchStyle (..)
  , defaultSketchStyle
  , sketchExcalidraw
  , sketchPencil
  , sketchGlyph
  , sketchTitleHatch
  , hashSeed
  , randUnit
  , randSigned
  , wobbleField2D
  , sketchSegmentCmds
  , sketchPolylineCmds
  , flattenPathCmds
  , wobblePathCmds
  , transformPathCmds
  , pathBounds
  , hachureFillRings
  , hachureFillPath
  , sketchCurve3DPt
  ) where

import Data.Bits (shiftR, xor)
import Data.List (sort)
import Data.Word (Word64)
import qualified MathDraw.Core as C
import MathDraw.Lab.Euclid (dist2)

-- ============================================================================
-- Configuration Types & Presets
-- ============================================================================

data SketchFillStyle
  = SketchFillSolid
  | SketchFillHachure
  | SketchFillCrossHatch
  | SketchFillZigZag
  deriving (Show, Eq)

data GlyphSketchMode
  = GlyphWobble
  | GlyphHatch
  | GlyphOutlineOnly
  deriving (Show, Eq)

data SketchStyle = SketchStyle
  { skSeed         :: Int
  , skRoughness    :: Double
  , skBowing       :: Double
  , skStrokePasses :: Int
  , skOvershoot    :: Double
  , skFillStyle    :: SketchFillStyle
  , skHachureAngle :: Double
  , skHachureGap   :: Double
  , skHachureWidth :: Double
  , skGlyphMode    :: GlyphSketchMode
  , skGlyphJitter  :: Double
  , skNoiseFreq    :: Double
  } deriving (Show, Eq)

defaultSketchStyle :: Int -> SketchStyle
defaultSketchStyle seed = SketchStyle
  { skSeed         = seed
  , skRoughness    = 1.0
  , skBowing       = 1.0
  , skStrokePasses = 2
  , skOvershoot    = 0.014
  , skFillStyle    = SketchFillHachure
  , skHachureAngle = -41.0
  , skHachureGap   = 4.5
  , skHachureWidth = 0.65
  , skGlyphMode    = GlyphWobble
  , skGlyphJitter  = 0.35
  , skNoiseFreq    = 0.14
  }

sketchExcalidraw :: Int -> SketchStyle
sketchExcalidraw = defaultSketchStyle

sketchPencil :: Int -> SketchStyle
sketchPencil seed = (defaultSketchStyle seed)
  { skRoughness    = 0.65
  , skBowing       = 0.75
  , skHachureGap   = 3.4
  , skHachureWidth = 0.52
  }

sketchGlyph :: Int -> SketchStyle
sketchGlyph seed = (defaultSketchStyle seed)
  { skRoughness    = 0.55
  , skBowing       = 0.50
  , skStrokePasses = 1
  , skFillStyle    = SketchFillSolid
  , skGlyphMode    = GlyphWobble
  , skGlyphJitter  = 0.45
  , skNoiseFreq    = 0.22
  }

sketchTitleHatch :: Int -> SketchStyle
sketchTitleHatch seed = (defaultSketchStyle seed)
  { skRoughness    = 0.85
  , skBowing       = 0.75
  , skStrokePasses = 2
  , skFillStyle    = SketchFillHachure
  , skHachureAngle = -41.0
  , skHachureGap   = 3.2
  , skHachureWidth = 0.55
  , skGlyphMode    = GlyphHatch
  , skGlyphJitter  = 0.35
  , skNoiseFreq    = 0.14
  }

-- ============================================================================
-- Deterministic Pure PRNG (SplitMix64) & Continuous 2D Wobble Field
-- ============================================================================

splitMix64 :: Word64 -> Word64
splitMix64 s =
  let z0 = s + 0x9e3779b97f4a7c15
      z1 = (z0 `xor` (z0 `shiftR` 30)) * 0xbf58476d1ce4e5b9
      z2 = (z1 `xor` (z1 `shiftR` 27)) * 0x94d049bb133111eb
  in z2 `xor` (z2 `shiftR` 31)

hashSeed :: Int -> Int -> Word64
hashSeed seed tag =
  let s0 = fromIntegral seed `xor` 0x243f6a8885a308d3
      t0 = fromIntegral tag * 0x9e3779b97f4a7c15
  in splitMix64 (s0 `xor` t0)

randUnit :: Word64 -> (Double, Word64)
randUnit st =
  let st1 = st + 0x9e3779b97f4a7c15
      z   = splitMix64 st1
      u   = fromIntegral (z `shiftR` 11) / 9007199254740992.0
  in (u, st1)

randSigned :: Word64 -> (Double, Word64)
randSigned st =
  let (u, st1) = randUnit st
  in (2.0 * u - 1.0, st1)

-- Smooth deterministic 2D vector noise field for coherent curve & glyph wobble.
wobbleField2D :: Int -> Double -> Double -> C.Pt2 -> C.Pt2
wobbleField2D seed freq amp (x, y)
  | amp <= 1.0e-12 || freq <= 1.0e-12 = (0.0, 0.0)
  | otherwise =
      let st0 = hashSeed seed 7919
          term st wMul (kx, ky) =
            let (p1, sa) = randUnit st
                (p2, sb) = randUnit sa
                a1 = freq * (kx * x + ky * y) + 2.0 * pi * p1
                a2 = freq * (-ky * x + kx * y) + 2.0 * pi * p2
            in ((wMul * sin a1, wMul * cos a2), sb)
          ((x1, y1), s1) = term st0 0.45 (1.00, 0.37)
          ((x2, y2), s2) = term s1  0.30 (-0.61, 1.18)
          ((x3, y3), s3) = term s2  0.17 (1.43, -1.07)
          ((x4, y4), _)  = term s3  0.08 (2.11, 1.89)
      in (amp * (x1 + x2 + x3 + x4), amp * (y1 + y2 + y3 + y4))

-- ============================================================================
-- Rough.js-Style Segment & Polyline Sketching
-- ============================================================================

sketchSegmentOnce :: SketchStyle -> Word64 -> C.Pt2 -> C.Pt2 -> [C.PathCmd]
sketchSegmentOnce st s0 p0@(x0, y0) p1@(x1, y1) =
  let len = dist2 p0 p1
      r   = max 0.0 (skRoughness st)
  in if len <= 1.0e-9 || r <= 1.0e-9
       then [C.MoveTo p0, C.LineTo p1]
       else let maxOff = min (len * 0.125) (1.65 * r)
                dx = x1 - x0
                dy = y1 - y0
                tx = dx / len
                ty = dy / len
                nx = -ty
                ny = tx
                (u1, s1) = randSigned s0
                (u2, s2) = randSigned s1
                (u3, s3) = randSigned s2
                (u4, s4) = randSigned s3
                (ub, s5) = randSigned s4
                (uc, s6) = randSigned s5
                (ud, _)  = randSigned s6
                ov = skOvershoot st * len * min 1.0 r
                a0 = (x0 + maxOff * 0.55 * u1 - ov * tx, y0 + maxOff * 0.55 * u2 - ov * ty)
                a1 = (x1 + maxOff * 0.55 * u3 + ov * tx, y1 + maxOff * 0.55 * u4 + ov * ty)
                bow = skBowing st * maxOff * 0.90 * ub
                c1x = fst a0 + 0.35 * (fst a1 - fst a0) + bow * nx + 0.35 * maxOff * uc
                c1y = snd a0 + 0.35 * (snd a1 - snd a0) + bow * ny + 0.35 * maxOff * ud
                c2x = fst a0 + 0.72 * (fst a1 - fst a0) + bow * 0.85 * nx - 0.30 * maxOff * ud
                c2y = snd a0 + 0.72 * (snd a1 - snd a0) + bow * 0.85 * ny + 0.30 * maxOff * uc
            in [C.MoveTo a0, C.CubicTo (c1x, c1y) (c2x, c2y) a1]

sketchSegmentCmds :: SketchStyle -> Int -> C.Pt2 -> C.Pt2 -> [[C.PathCmd]]
sketchSegmentCmds st tag p0 p1 =
  let passes = max 1 (skStrokePasses st)
  in [sketchSegmentOnce st (hashSeed (skSeed st) (tag * 31 + p)) p0 p1 | p <- [0 .. passes - 1]]

sketchPolylineCmds :: SketchStyle -> Int -> Bool -> [C.Pt2] -> [[C.PathCmd]]
sketchPolylineCmds st tag closed pts
  | length pts < 2 = []
  | otherwise =
      let segs = if closed
                   then zip pts (drop 1 pts ++ take 1 pts)
                   else zip pts (drop 1 pts)
          passes = max 1 (skStrokePasses st)
          mkPass pIdx = concat
            [ sketchSegmentOnce st (hashSeed (skSeed st) (tag * 997 + pIdx * 131 + i)) a b
            | (i, (a, b)) <- zip [0 :: Int ..] segs
            ]
      in [mkPass p | p <- [0 .. passes - 1]]

-- ============================================================================
-- Path Flattening, Coherent Wobble & Affine Transforms
-- ============================================================================

evalQuad :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> C.Pt2
evalQuad (x0, y0) (x1, y1) (x2, y2) t =
  let u = 1.0 - t
  in (u * u * x0 + 2.0 * u * t * x1 + t * t * x2, u * u * y0 + 2.0 * u * t * y1 + t * t * y2)

evalCubic :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> C.Pt2
evalCubic (x0, y0) (x1, y1) (x2, y2) (x3, y3) t =
  let u = 1.0 - t
      b0 = u * u * u
      b1 = 3.0 * u * u * t
      b2 = 3.0 * u * t * t
      b3 = t * t * t
  in (b0 * x0 + b1 * x1 + b2 * x2 + b3 * x3, b0 * y0 + b1 * y1 + b2 * y2 + b3 * y3)

-- Flatten PathCmd list into subpaths (points, isClosed) using chord-based subdivision.
flattenPathCmds :: Double -> [C.PathCmd] -> [([C.Pt2], Bool)]
flattenPathCmds tol cmds = reverse (finalize curSub accSubs)
  where
    stepTol = max 0.05 tol
    (curSub, accSubs) = go (0.0, 0.0) (0.0, 0.0) [] [] cmds
    finalize [] acc = acc
    finalize revPts acc = (reverse revPts, False) : acc
    go _ _ cur acc [] = (cur, acc)
    go _ _ cur acc (C.MoveTo p : rest) =
      let acc' = finalize cur acc
      in go p p [p] acc' rest
    go start _ cur acc (C.LineTo p : rest) =
      go start p (p : cur) acc rest
    go start curPt cur acc (C.QuadTo c p : rest) =
      let segLen = dist2 curPt c + dist2 c p
          n = max 2 (min 24 (ceiling (segLen / stepTol) :: Int))
          pts = [evalQuad curPt c p (fromIntegral i / fromIntegral n) | i <- [1 .. n]]
      in go start p (reverse pts ++ cur) acc rest
    go start curPt cur acc (C.CubicTo c1 c2 p : rest) =
      let segLen = dist2 curPt c1 + dist2 c1 c2 + dist2 c2 p
          n = max 3 (min 32 (ceiling (segLen / stepTol) :: Int))
          pts = [evalCubic curPt c1 c2 p (fromIntegral i / fromIntegral n) | i <- [1 .. n]]
      in go start p (reverse pts ++ cur) acc rest
    go start _ cur acc (C.ArcTo _ _ _ _ _ p : rest) =
      go start p (p : cur) acc rest
    go start _ cur acc (C.ClosePath : rest) =
      let acc' = if length cur >= 2 then (reverse cur, True) : acc else acc
      in go start start [] acc' rest

wobblePt :: Int -> Double -> Double -> C.Pt2 -> C.Pt2
wobblePt seed freq amp p@(x, y) =
  let (wx, wy) = wobbleField2D seed freq amp p
  in (x + wx, y + wy)

wobblePathCmds :: Int -> Double -> Double -> [C.PathCmd] -> [C.PathCmd]
wobblePathCmds seed freq amp cmds = go (0.0, 0.0) (0.0, 0.0) cmds
  where
    w  = wobblePt seed freq amp
    wc = wobblePt (seed + 31) (freq * 1.15) (amp * 1.35)
    maxSeg = max 1.2 (2.6 / max 0.05 freq)
    subdivideSeg a b =
      let len = dist2 a b
          n   = max 1 (min 5 (ceiling (len / maxSeg) :: Int))
          mk i =
            let t0 = fromIntegral (i - 1) / fromIntegral n
                t1 = fromIntegral i / fromIntegral n
                tm = 0.5 * (t0 + t1)
                p1 = (fst a + t1 * (fst b - fst a), snd a + t1 * (snd b - snd a))
                pm = (fst a + tm * (fst b - fst a), snd a + tm * (snd b - snd a))
            in C.QuadTo (wc pm) (w p1)
      in if len <= 1.0e-4 then [] else [mk i | i <- [1 .. n]]
    go _ _ [] = []
    go _ _ (C.MoveTo p : rest) = C.MoveTo (w p) : go p p rest
    go st cur (C.LineTo p : rest) = subdivideSeg cur p ++ go st p rest
    go st _ (C.QuadTo c p : rest) = C.QuadTo (wc c) (w p) : go st p rest
    go st _ (C.CubicTo c1 c2 p : rest) = C.CubicTo (wc c1) (wc c2) (w p) : go st p rest
    go st _ (C.ArcTo rx ry rot la sw p : rest) = C.ArcTo rx ry rot la sw (w p) : go st p rest
    go st cur (C.ClosePath : rest) =
      let closeSeg = if dist2 cur st > maxSeg then subdivideSeg cur st else []
      in closeSeg ++ (C.ClosePath : go st st rest)

transformPathCmds :: (C.Pt2 -> C.Pt2) -> [C.PathCmd] -> [C.PathCmd]
transformPathCmds g = map f
  where
    f (C.MoveTo p)         = C.MoveTo (g p)
    f (C.LineTo p)         = C.LineTo (g p)
    f (C.QuadTo c p)       = C.QuadTo (g c) (g p)
    f (C.CubicTo c1 c2 p)  = C.CubicTo (g c1) (g c2) (g p)
    f (C.ArcTo rx ry rot la sw p) = C.ArcTo rx ry rot la sw (g p)
    f C.ClosePath          = C.ClosePath

pathBounds :: [C.PathCmd] -> Maybe (Double, Double, Double, Double)
pathBounds cmds =
  let pts = concatMap cmdPts cmds
  in case pts of
       [] -> Nothing
       _  -> Just (minimum (map fst pts), maximum (map fst pts), minimum (map snd pts), maximum (map snd pts))
  where
    cmdPts (C.MoveTo p)         = [p]
    cmdPts (C.LineTo p)         = [p]
    cmdPts (C.QuadTo c p)       = [c, p]
    cmdPts (C.CubicTo c1 c2 p)  = [c1, c2, p]
    cmdPts (C.ArcTo _ _ _ _ _ p) = [p]
    cmdPts C.ClosePath          = []

-- ============================================================================
-- Universal Even-Odd Scanline Hachure / Cross-Hatch / ZigZag Filler
-- ============================================================================

rot2 :: Double -> C.Pt2 -> C.Pt2
rot2 rad (x, y) =
  let c = cos rad
      s = sin rad
  in (c * x - s * y, s * x + c * y)

scanlineCrossings :: Double -> [([C.Pt2], Bool)] -> [Double]
scanlineCrossings y rings = sort (concatMap ringCross rings)
  where
    ringCross (pts, _)
      | length pts < 3 = []
      | otherwise =
          let edges = zip pts (drop 1 pts ++ take 1 pts)
          in [ x0 + (y - y0) * (x1 - x0) / (y1 - y0)
             | ((x0, y0), (x1, y1)) <- edges
             , (y0 <= y && y < y1) || (y1 <= y && y < y0)
             ]

pairEvenOdd :: [Double] -> [(Double, Double)]
pairEvenOdd (a : b : rest) = (a, b) : pairEvenOdd rest
pairEvenOdd _              = []

hachurePass :: SketchStyle -> Int -> Double -> [[C.Pt2]] -> [C.PathCmd]
hachurePass st tag angleDeg rawRings =
  let validRings = [r | r <- rawRings, length r >= 3]
  in if null validRings
       then []
       else let rad = angleDeg * pi / 180.0
                rotRings = [(map (rot2 (-rad)) r, True) | r <- validRings]
                allYs = [y | (r, _) <- rotRings, (_, y) <- r]
                yMin = minimum allYs
                yMax = maximum allYs
                gap  = max 1.0e-3 (skHachureGap st)
                spanY = yMax - yMin
                nLines = min 400 (max 1 (floor (spanY / gap) :: Int))
                ys = [yMin + (fromIntegral i + 0.5) * gap | i <- [0 .. nLines - 1], yMin + (fromIntegral i + 0.5) * gap < yMax]
                stOne = st { skStrokePasses = 1, skOvershoot = 0.0, skRoughness = 0.65 * skRoughness st }
                segsAt (lineIdx, y) =
                  let xs = pairEvenOdd (scanlineCrossings y rotRings)
                  in [ (lineIdx * 17 + j, rot2 rad (xa, y), rot2 rad (xb, y))
                     | (j, (xa, xb)) <- zip [0 :: Int ..] xs
                     , xb - xa > 1.0e-3
                     ]
                allSegs = concatMap segsAt (zip [0 :: Int ..] ys)
            in case skFillStyle st of
                 SketchFillZigZag -> zigzagCmds stOne tag allSegs
                 _ -> concat
                   [ sketchSegmentOnce stOne (hashSeed (skSeed st) (tag * 1009 + k)) p0 p1
                   | (k, p0, p1) <- allSegs
                   ]

zigzagCmds :: SketchStyle -> Int -> [(Int, C.Pt2, C.Pt2)] -> [C.PathCmd]
zigzagCmds _ _ [] = []
zigzagCmds st tag segs =
  let oriented = [if even i then (k, a, b) else (k, b, a) | (i, (k, a, b)) <- zip [0 :: Int ..] segs]
      stroke (k, a, b) = sketchSegmentOnce st (hashSeed (skSeed st) (tag * 1009 + k)) a b
      conn ((k, _, b), (_, c, _)) = sketchSegmentOnce st (hashSeed (skSeed st) (tag * 2017 + k)) b c
  in concatMap stroke oriented ++ concatMap conn (zip oriented (drop 1 oriented))

hachureFillRings :: SketchStyle -> Int -> [[C.Pt2]] -> [C.PathCmd]
hachureFillRings st tag rings =
  case skFillStyle st of
    SketchFillSolid      -> []
    SketchFillHachure    -> hachurePass st tag (skHachureAngle st) rings
    SketchFillZigZag     -> hachurePass st tag (skHachureAngle st) rings
    SketchFillCrossHatch ->
      hachurePass st tag (skHachureAngle st) rings
      ++ hachurePass st (tag + 5003) (skHachureAngle st + 90.0) rings

hachureFillPath :: SketchStyle -> Int -> [C.PathCmd] -> [C.PathCmd]
hachureFillPath st tag cmds =
  let rings = [pts | (pts, isClosed) <- flattenPathCmds 1.2 cmds, isClosed && length pts >= 3]
  in hachureFillRings st tag rings

-- ============================================================================
-- Deterministic 3D Curve Jitter (Pure Lab 3D Sketch Experiment)
-- ============================================================================

sketchCurve3DPt :: SketchStyle -> Int -> Double -> C.Pt3 -> C.Pt3
sketchCurve3DPt st tag amp (x, y, z)
  | amp <= 1.0e-12 || skRoughness st <= 1.0e-9 = (x, y, z)
  | otherwise =
      let s0 = hashSeed (skSeed st) (tag * 409 + 17)
          freq = max 0.5 (skNoiseFreq st * 18.0)
          (dx, dy) = wobbleField2D (fromIntegral s0) freq (amp * skRoughness st) (x + 0.7 * z, y - 0.5 * z)
          (dz, _)  = wobbleField2D (fromIntegral (s0 + 97)) freq (amp * skRoughness st * 0.8) (z + 0.4 * x, x - y)
      in (x + dx, y + dy, z + dz)
