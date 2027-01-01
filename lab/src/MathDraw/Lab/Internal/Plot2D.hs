-- Internal 2D curve sampling, discontinuity splitting, clipping, and tick helpers.
module MathDraw.Lab.Internal.Plot2D
  ( PlotBounds (..)
  , PlotRect (..)
  , SampleConfig (..)
  , defaultSampleConfig
  , samplingConfig, SamplingIssue (..), probeCurveSampling
  , splitDomainByBreaks
  , sampleFunctionSegments
  , inferYRange
  , niceTicks
  , formatTick
  , dataToScreen
  , clipPolylineToRect
  , polylineToPathCmds
  ) where

import Data.List (group, sort)
import qualified MathDraw.Core as C
import MathDraw.Lab.Internal.Numeric (finite)
import Numeric (showEFloat, showFFloat)

data PlotBounds = PlotBounds
  { pbXMin :: Double
  , pbXMax :: Double
  , pbYMin :: Double
  , pbYMax :: Double
  } deriving (Show, Eq)

data PlotRect = PlotRect
  { prX0 :: Double
  , prY0 :: Double
  , prW  :: Double
  , prH  :: Double
  } deriving (Show, Eq)

data SampleConfig = SampleConfig
  { scBaseSamples   :: Int
  , scJumpLimitFrac :: Double
  , scBreakMargin   :: Double
  } deriving (Show, Eq)

defaultSampleConfig :: SampleConfig
defaultSampleConfig = SampleConfig
  { scBaseSamples   = 240
  , scJumpLimitFrac = 0.45
  , scBreakMargin   = 1.0e-4
  }

-- Limit the opt-in probe and base sampling controls, not historical defaults.
samplingConfig :: Int -> Either String SampleConfig
samplingConfig n
  | n < 16 || n > 65536 = Left "Sample interval count must be in [16,65536]"
  | otherwise = Right (defaultSampleConfig {scBaseSamples = n})

data SamplingIssue = NonFiniteInterval (Double,Double)
                   | UnresolvedInterval (Double,Double)
                   | MidpointDeviation (Double,Double) Double
  deriving (Show, Eq)

-- A bounded, independent midpoint comparison against the endpoint chord.
-- An empty list means no observed discrepancy, not completeness. No jumps
-- are bridged automatically: test each known continuous domain separately.
probeCurveSampling :: Int -> Double -> (Double -> Double) -> (Double,Double)
                   -> Either String [SamplingIssue]
probeCurveSampling n tol f (lo,hi) = do
  _ <- samplingConfig n
  if not (all finite [lo,hi,hi-lo,tol]) || hi <= lo || tol < 0
    then Left "Expected increasing finite bounds, finite span and non-negative finite absolute tolerance"
    else pure (concat (zipWith inspect grid (drop 1 grid)))
  where
    at i | i == n = hi
         | otherwise = lo + (hi-lo)*(fromIntegral i / fromIntegral n)
    grid = [(x,f x) | i <- [0..n], let x = at i]
    inspect (a,ya) (b,yb)
      | not (a < mid && mid < b) = [UnresolvedInterval bounds]
      | not (all finite [ya,yb,ym]) = [NonFiniteInterval bounds]
      | not (finite delta) = [UnresolvedInterval bounds]
      | delta > tol = [MidpointDeviation bounds delta]
      | otherwise = []
      where bounds = (a,b)
            mid = a+(b-a)/2
            ym = f mid
            delta = abs (ym-(ya/2+yb/2))

-- Leave space only at actual breaks, always retaining part of each interval.
splitDomainByBreaks :: (Double,Double) -> [Double] -> Double -> [(Double,Double)]
splitDomainByBreaks (lo,hi) breaks margin
  | not (all finite [lo,hi,hi-lo,margin]) || lo >= hi = []
  | otherwise = [(x,y) | (a,b) <- zip cuts (drop 1 cuts)
                       , let pad = min (max 0 margin) ((b-a)/4)
                       , let x = if a == lo then a else a+pad
                       , let y = if b == hi then b else b-pad
                       , x < y]
  where
    cuts = lo : uniqueSorted [x | x <- breaks, finite x, lo < x, x < hi] ++ [hi]

uniqueSorted :: [Double] -> [Double]
uniqueSorted = map head . group . sort

-- Determine the vertical scale from finite data before testing continuity.
-- A steep secant is not evidence of a pole when the midpoint agrees.
sampleFunctionSegments
  :: SampleConfig -> (Double -> Double) -> (Double,Double) -> [Double]
  -> Maybe (Double,Double) -> [[C.Pt2]]
sampleFunctionSegments cfg f dom breaks bounds =
  let domains = splitDomainByBreaks dom breaks (scBreakMargin cfg)
      total = sum [b-a | (a,b) <- domains]
      sample (a,b) =
        let n = max 8 (round (fromIntegral (max 16 (scBaseSamples cfg)) * ((b-a)/total)) :: Int)
            at i = if i == n then b else a + (b-a)*(fromIntegral i / fromIntegral n)
            pts = [(x,f x) | i <- [0..n], let x = at i]
            (low,high) = maybe (inferYRange [pts]) id bounds
        in splitOnJumps f (scJumpLimitFrac cfg * (high-low)) pts
  in concatMap sample domains

splitOnJumps :: (Double -> Double) -> Double -> [C.Pt2] -> [[C.Pt2]]
splitOnJumps f threshold = finish . foldl step ([],[])
  where
    step (acc,cur) p@(_,y)
      | not (finite y) = (flush cur acc,[])
      | prev:_ <- cur, gap prev p = (flush cur acc,[p])
      | otherwise = (acc,p:cur)
    gap (x,a) (y,b)
      | abs (a-b) <= threshold = False
      | otherwise =
          let mid = f (x+(y-x)/2)
          in not (finite mid) || abs (mid-(0.5*a+0.5*b)) > abs (a-b)/4
    flush points@(_:_:_) acc = reverse points : acc
    flush _ acc = acc
    finish (acc,cur) = reverse (flush cur acc)

inferYRange :: [[C.Pt2]] -> (Double,Double)
inferYRange segs =
  case [y | seg <- segs, (_,y) <- seg, finite y] of
    [] -> (-1,1)
    ys -> let lo = minimum ys
              hi = maximum ys
              pad = if lo == hi then max 1 (abs lo * 0.08) else 0.08*(hi-lo)
          in (lo-pad,hi+pad)

-- Generate decimal multiples exactly, then round each tick once. This also
-- avoids fixed absolute thresholds around zero and oversized Int indices.
niceTicks :: (Double,Double) -> Int -> [Double]
niceTicks (lo,hi) count
  | not (all finite [lo,hi,hi-lo]) || hi <= lo || count < 2 = []
  | raw == 0 = [lo,hi]
  | otherwise = uniqueSorted [v | i <- [first..lastIndex], let v = fromRational (fromInteger i*step)
                                , v >= lo, v <= hi]
  where
    raw = (hi-lo)/fromIntegral (count-1)
    mag = 10 ^^ (floor (logBase 10 raw) :: Int) :: Rational
    step = mag * maybe 10 id (pick [1,2,2.5,5,10])
    pick [] = Nothing
    pick (n:ns) | fromRational (n*mag) >= raw = Just n
                | otherwise = pick ns
    first = floor (toRational lo / step)
    lastIndex = ceiling (toRational hi / step)

-- Shortest decimal that round-trips the tick, including explicitly set ticks.
formatTick :: Double -> String
formatTick v
  | v == 0 = "0"
  | otherwise =
      let fmt = if abs v < 0.001 || abs v >= 1.0e7 then showEFloat else showFFloat
          (mantissa,power) = break (== 'e') (fmt Nothing v "")
      in case reverse mantissa of
        '0':'.':rest -> reverse rest ++ power
        _ -> mantissa ++ power

-- Map data coordinates to top-left screen coordinates (pt).
dataToScreen :: PlotBounds -> PlotRect -> C.Pt2 -> C.Pt2
dataToScreen b r (x, y) =
  let tx = (x - pbXMin b) / (pbXMax b - pbXMin b)
      ty = (y - pbYMin b) / (pbYMax b - pbYMin b)
  in (prX0 r + tx * prW r, prY0 r + ty * prH r)

-- Clip a polyline in data coordinates to PlotBounds using Liang-Barsky per segment.
clipPolylineToRect :: PlotBounds -> [C.Pt2] -> [[C.Pt2]]
clipPolylineToRect b pts =
  let segs = zip pts (drop 1 pts)
      step (acc, cur) (p0, p1) =
        case clipSegment b p0 p1 of
          Nothing -> (flush cur acc, [])
          Just (q0, q1) ->
            case cur of
              [] -> (acc, [q1, q0])
              (lastPt : _)
                | lastPt == q0 -> (acc, q1 : cur)
                | otherwise                  -> (flush cur acc, [q1, q0])
      flush cur acc = if length cur >= 2 then reverse cur : acc else acc
      (done, tailSeg) = foldl step ([], []) segs
  in reverse (flush tailSeg done)

clipSegment :: PlotBounds -> C.Pt2 -> C.Pt2 -> Maybe (C.Pt2, C.Pt2)
clipSegment b (x0, y0) (x1, y1) =
  let dx = x1 - x0
      dy = y1 - y0
      checks =
        [ (-dx, x0 - pbXMin b)
        , ( dx, pbXMax b - x0)
        , (-dy, y0 - pbYMin b)
        , ( dy, pbYMax b - y0)
        ]
  in case foldl clipEdge (Just (0.0, 1.0)) checks of
       Nothing -> Nothing
       Just (t0,t1) ->
         let at t | t == 0 = (x0,y0)
                  | t == 1 = (x1,y1)
                  | otherwise = (x0+t*dx,y0+t*dy)
         in Just (at t0,at t1)

clipEdge :: Maybe (Double, Double) -> (Double, Double) -> Maybe (Double, Double)
clipEdge Nothing _ = Nothing
clipEdge (Just (t0, t1)) (p, q)
  | p == 0 = if q < 0.0 then Nothing else Just (t0, t1)
  | p < 0.0 =
      let r = q / p
      in if r > t1 then Nothing else Just (max t0 r, t1)
  | otherwise =
      let r = q / p
      in if r < t0 then Nothing else Just (t0, min t1 r)

polylineToPathCmds :: [C.Pt2] -> [C.PathCmd]
polylineToPathCmds [] = []
polylineToPathCmds (p : ps) = C.MoveTo p : map C.LineTo ps
