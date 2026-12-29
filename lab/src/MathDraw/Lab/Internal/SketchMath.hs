-- Pure mathematical kernel for MathDraw.Lab.Sketch:
-- SplitMix64 deterministic PRNG, continuous 2D spatial wobble field,
-- Rough.js-style bowed/multi-pass segment sketching, adaptive Bezier flattening,
-- rotated even-odd scanline hachure/cross-hatch/zigzag filling.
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
  , sketchStrokeCmds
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

-- A pass follows the source arc, including across visibility splits.
sketchStrokeCmds :: SketchStyle -> Int -> (C.Endpoint, C.Endpoint)
                 -> Maybe (Double, Double) -> [C.PathCmd] -> [[C.PathCmd]]
sketchStrokeCmds st tag tips domain cmds
  | null cmds = []
  | skRoughness st <= 0 = replicate count cmds
  | otherwise = [concatMap (draw p) subs | p <- [0 .. count - 1]]
  where
    count = max 1 (skStrokePasses st)
    subs = zip [0 :: Int ..] (flattenPathCmds 1.6 cmds)
    draw p (i,(pts,closed)) =
      let seed = fromIntegral (hashSeed (skSeed st) (tag * 997 + p * 131 + i))
      in traceStroke st seed tips domain closed pts

traceStroke :: SketchStyle -> Int -> (C.Endpoint, C.Endpoint) -> Maybe (Double, Double)
            -> Bool -> [C.Pt2] -> [C.PathCmd]
traceStroke st seed (firstTip,lastTip) domain closed points
  | length points < 2 || total <= 0 = []
  | closed = C.MoveTo (head ink) : strokes ++ [C.ClosePath]
  | otherwise = C.MoveTo (head ink) : strokes
  where
    pts = if closed && last points /= head points then points ++ take 1 points else points
    arcs = scanl (+) 0 (zipWith dist2 pts (tail pts))
    total = last arcs
    along s = case domain of
      Just (a,b) -> a + (b-a) * (s/total)
      Nothing -> s
    rough = skRoughness st
    amplitude = min (0.125 * total) (0.8 * rough)
    wobble s (x,y) =
      let (u,v) = wobbleField2D seed (skNoiseFreq st) amplitude (along s,0)
      in (x+u,y+v)
    tip kind s pt@(x,y) (u,v)
      | kind /= C.NaturalEnd = pt
      | otherwise =
          let (a,b) = wobble s pt
              k = skOvershoot st * min 1 rough
          in (a + k*(x-u), b + k*(y-v))
    adjust s p
      | closed && s == total = wobble 0 p
      | closed = wobble s p
      | s == 0 = tip firstTip s p (pts !! 1)
      | s == total = tip lastTip s p (pts !! (length pts - 2))
      | otherwise = wobble s p
    ink = zipWith adjust arcs pts
    strokes = [bowed st seed (along s) a b | (s,a,b) <- zip3 arcs ink (tail ink), a /= b]

bowed :: SketchStyle -> Int -> Double -> C.Pt2 -> C.Pt2 -> C.PathCmd
bowed st seed s a@(x,y) b@(u,v)
  | len * skNoiseFreq st <= 1 || skBowing st == 0 || skRoughness st == 0 = C.LineTo b
  | otherwise = C.CubicTo (control (1/3)) (control (2/3)) b
  where
    len = dist2 a b
    dx = u-x
    dy = v-y
    (w,_) = wobbleField2D (seed + 31) (skNoiseFreq st) (skBowing st * skRoughness st) (s+len/2,0)
    control t = (x + t*dx - w*dy/len, y + t*dy + w*dx/len)

sketchSegmentCmds :: SketchStyle -> Int -> C.Pt2 -> C.Pt2 -> [[C.PathCmd]]
sketchSegmentCmds st tag p0 p1 = sketchPolylineCmds st tag False [p0,p1]

sketchPolylineCmds :: SketchStyle -> Int -> Bool -> [C.Pt2] -> [[C.PathCmd]]
sketchPolylineCmds st tag closed (p:ps@(_:_)) =
  sketchStrokeCmds st tag (C.NaturalEnd,C.NaturalEnd) Nothing
    (C.MoveTo p : map C.LineTo ps ++ [C.ClosePath | closed])
sketchPolylineCmds _ _ _ _ = []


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

-- Convert SVG endpoint arcs to center form. The last knot is the original
-- endpoint, so roundoff cannot move an occlusion contact or an arrow joint.
arcSamples :: Double -> C.Pt2 -> Double -> Double -> Double -> Bool -> Bool -> C.Pt2 -> [C.Pt2]
arcSamples spacing a@(x0,y0) rx ry degrees large sweep b@(x1,y1)
  | a == b = []
  | rx == 0 || ry == 0 = [b]
  | otherwise = [at (start + delta * fromIntegral i / fromIntegral n) | i <- [1..n-1]] ++ [b]
  where
    phi = degrees * pi / 180
    (x,y) = rot2 (-phi) ((x0-x1)/2,(y0-y1)/2)
    scale = max 1 (sqrt ((x/rx)*(x/rx) + (y/ry)*(y/ry)))
    u = abs rx * scale
    v = abs ry * scale
    r2 = (x/u)*(x/u) + (y/v)*(y/v)
    factor = (if large == sweep then -1 else 1) * sqrt (max 0 ((1-r2)/r2))
    cx = factor * u * (y/v)
    cy = -factor * v * (x/u)
    start = atan2 ((y-cy)/v) ((x-cx)/u)
    diff = atan2 ((-y-cy)/v) ((-x-cx)/u) - start
    delta | sweep && diff < 0 = diff + 2*pi
          | not sweep && diff > 0 = diff - 2*pi
          | otherwise = diff
    n = max 2 (ceiling (abs delta * max u v / spacing) :: Int)
    at th = let (dx,dy) = rot2 phi (cx + u*cos th,cy + v*sin th)
            in ((x0+x1)/2 + dx,(y0+y1)/2 + dy)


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
          n = max 2 (ceiling (segLen / stepTol) :: Int)
          pts = [evalQuad curPt c p (fromIntegral i / fromIntegral n) | i <- [1 .. n]]
      in go start p (reverse pts ++ cur) acc rest
    go start curPt cur acc (C.CubicTo c1 c2 p : rest) =
      let segLen = dist2 curPt c1 + dist2 c1 c2 + dist2 c2 p
          n = max 3 (ceiling (segLen / stepTol) :: Int)
          pts = [evalCubic curPt c1 c2 p (fromIntegral i / fromIntegral n) | i <- [1 .. n]]
      in go start p (reverse pts ++ cur) acc rest
    go start curPt cur acc (C.ArcTo rx ry phi large sweep p : rest) =
      let pts = arcSamples stepTol curPt rx ry phi large sweep p
      in go start p (reverse pts ++ cur) acc rest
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

type Interval = (Double, Double)
type Edge = (C.Pt2, C.Pt2)

-- Half-open edge crossings count each vertex once.
scanIntervals :: Double -> [Edge] -> [Interval]
scanIntervals y edges = pairs (sort crossings)
  where
    crossings = [x0 + (y-y0) * (x1-x0) / (y1-y0)
                | ((x0,y0),(x1,y1)) <- edges, (y0 <= y) /= (y1 <= y)]
    pairs (a:b:rest) = [(a,b) | a < b] ++ pairs rest
    pairs _ = []

-- Project the candidate connector onto [0,1]. It must be covered in full
-- by the even-odd interior or a collinear piece of the boundary.
contained :: [Edge] -> C.Pt2 -> C.Pt2 -> Bool
contained edges a@(x,y) b@(u,v)
  | a == b = False
  | otherwise = covered 0 (sort (boundary ++ scanIntervals 0 projected))
  where
    dx = u-x
    dy = v-y
    project (px,py) = (((px-x)*dx+(py-y)*dy)/(dx*dx+dy*dy), dx*(py-y)-dy*(px-x))
    projected = [(project p,project q) | (p,q) <- edges]
    boundary = [(min s t,max s t) | ((s,0),(t,0)) <- projected]
    covered end _ | end >= 1 = True
    covered end ((lo,hi):rest) = lo <= end && covered (max end hi) rest
    covered _ [] = False

-- All components use the same physical origin. Skip gaps between their
-- vertical extents without building a table proportional to page height.
rows :: Double -> [[C.Pt2]] -> [Integer]
rows gap rings = emit (sort (map extent rings))
  where
    extent pts = let ys = map snd pts
                     index y = ceiling (y/gap - 0.5)
                 in (index (minimum ys),index (maximum ys))
    emit [] = []
    emit ((lo,hi):rest) = [lo .. hi-1] ++ emitAfter hi rest
    emitAfter _ [] = []
    emitAfter prev ((lo,hi):rest) =
      [max prev lo .. hi-1] ++ emitAfter (max prev hi) rest

hachurePass :: SketchStyle -> Int -> Double -> [[C.Pt2]] -> [C.PathCmd]
hachurePass st tag angleDeg rawRings
  | not (gap > 0) || isInfinite gap = []
  | otherwise = render Nothing (concatMap scan (rows gap rings))
  where
    gap = skHachureGap st
    rad = angleDeg * pi / 180
    rings = [map (rot2 (-rad)) r | r <- rawRings, length r >= 3]
    edges = concatMap (\r -> zip r (tail r ++ take 1 r)) rings
    zig = skFillStyle st == SketchFillZigZag
    scan i =
      let y = (fromInteger i + 0.5) * gap
          spans = scanIntervals y edges
          oriented = if zig && odd i then [(b,a) | (a,b) <- reverse spans] else spans
      in [(i,(a,y),(b,y)) | (a,b) <- oriented]
    one = st {skStrokePasses = 1, skOvershoot = 0, skRoughness = 0.65 * skRoughness st}
    draw i p q =
      let seed = fromIntegral (hashSeed (skSeed st) (tag * 1009 + fromInteger i))
          a = rot2 rad p
          b = rot2 rad q
      in [C.MoveTo a, bowed one seed (fst p) a b]
    join (Just (j,p)) i a | zig && j+1 == i && contained edges p a = draw i p a
    join _ _ _ = []
    render _ [] = []
    render prev ((i,a,b):rest) = join prev i a ++ draw i a b ++ render (Just (i,b)) rest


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
