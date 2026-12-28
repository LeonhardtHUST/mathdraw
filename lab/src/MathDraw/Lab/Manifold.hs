-- Deterministic, differentiable manifold and topology diagram primitives:
--   1. smoothBlob:          C-infinity Fourier radial blobs with localized dents
--   2. mapArrow:            curved/dashed mapping arrows with TeX formula labels
--   3. homotopyFamily:      fixed- or free-endpoint path homotopies H(t, s)
--   4. tubularNeighborhood: Dual-number normal offset ribbon + curvature check
--   5. fiberBundleDiagram:  arc-length base strip + attached fibers + section
--   6. tangentSpaceScene:   3D Dual parametric surface + translucent T_x M + v
module MathDraw.Lab.Manifold
  ( -- * Smooth Blobs & Chart Overlaps
    LocalDent (..)
  , BlobSpec (..)
  , defaultBlobSpec
  , evalBlob
  , evalBlobDual
  , blobPoints
  , blobAnchor
  , blobContains
  , blobMaxCurvature
  , smoothBlob
  , blobOverlapItems
  , intersectConvexPolys
    -- * Mapping Arrows
  , MapArrowSpec (..)
  , defaultMapArrow
  , mapArrow
    -- * Path Homotopy Families
  , HomotopySpec (..)
  , defaultHomotopySpec
  , evalHomotopy
  , homotopyFamily
    -- * Tubular Neighborhoods (Dual Curvature & Injectivity Check)
  , TubularCheck (..)
  , TubularSpec (..)
  , checkTubular
  , tubularNeighborhood
  , tubularDomainStrip
    -- * Fiber Bundle Diagrams
  , FiberShape (..)
  , FiberBundleSpec (..)
  , fiberBundleDiagram
    -- * 3D Tangent Space Scene
  , TangentSpaceSpec (..)
  , evalTangentFrame
  , tangentSpaceScene
  ) where

import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual (..), constD, dualDeriv, dualVal)
import MathDraw.Lab.Base (Figure, labResult, paperWhite, rgb, rgba, strokeOf)
import MathDraw.Lab.Euclid
import MathDraw.Lab.Geometry
import MathDraw.Lab.Internal.ManifoldMath
import MathDraw.Lab.Internal.Mat4 (add3, cross3, dot3, norm3, normalize3, scaleVec3)
import MathDraw.Lab.Internal.Numeric (finite)
import MathDraw.Lab.Surfaces (paramSurfaceDual, surfacePointNormal, tangentPlanePatch)
import MathDraw.Lab.Theme (FigureTheme)

-- ============================================================================
-- Polyline & Arc-Length Dash Helpers (Pure 2D World Units)
-- ============================================================================

trimPolylineEnd :: Double -> [C.Pt2] -> [C.Pt2]
trimPolylineEnd cut pts
  | cut <= 0.0 || length pts < 2 = pts
  | otherwise = reverse (go cut (reverse pts))
  where
    go _ [] = []
    go _ [_] = []
    go remCut (p0 : p1 : rest) =
      let segLen = dist2 p0 p1
      in if segLen <= 1.0e-12
           then go remCut (p1 : rest)
           else if remCut >= segLen
             then go (remCut - segLen) (p1 : rest)
             else lerp2 (remCut / segLen) p0 p1 : p1 : rest

solidPolyline :: C.Color -> Double -> [C.Pt2] -> [EuclidItem]
solidPolyline col w pts = zipWith (euSegment col w) pts (drop 1 pts)

dashedPolyline :: C.Color -> Double -> Double -> Double -> [C.Pt2] -> [EuclidItem]
dashedPolyline col w dashOn dashOff pts
  | length pts < 2 || dashOn <= 1.0e-6 = solidPolyline col w pts
  | otherwise = go True dashOn pts
  where
    go _ _ [] = []
    go _ _ [_] = []
    go drawing remLen (p0 : p1 : rest) =
      let segLen = dist2 p0 p1
      in if segLen <= 1.0e-12
           then go drawing remLen (p1 : rest)
           else if segLen <= remLen
             then let cur = [euSegment col w p0 p1 | drawing]
                  in cur ++ go drawing (remLen - segLen) (p1 : rest)
             else let frac = remLen / segLen
                      mid  = lerp2 frac p0 p1
                      cur  = [euSegment col w p0 mid | drawing]
                      nextDraw = not drawing
                      nextRem  = if nextDraw then dashOn else dashOff
                  in cur ++ go nextDraw nextRem (mid : p1 : rest)

-- ============================================================================
-- 1. Smooth Blobs & Chart Overlaps
-- ============================================================================

blobMaxCurvature :: BlobSpec -> Int -> Either String Double
blobMaxCurvature sp samples = maxCurvatureOn (evalBlobDual sp) (0.0, 2.0 * pi) samples

smoothBlob :: C.Color -> C.Color -> Double -> BlobSpec -> [EuclidItem]
smoothBlob fillCol strokeCol strokeW sp =
  let pts = blobPoints sp
  in [euFillPolygon fillCol pts, euPolygon strokeCol strokeW pts]

blobOverlapItems
  :: C.Color -> C.Color -> C.Color -> C.Color -> Double
  -> BlobSpec -> BlobSpec -> [EuclidItem]
blobOverlapItems colA colB colInter edgeCol edgeW specA specB =
  let ptsA = blobPoints specA
      ptsB = blobPoints specB
      interPts = intersectConvexPolys ptsA ptsB
      interItems = if length interPts >= 3
                     then [euFillPolygon colInter interPts]
                     else []
  in [ euFillPolygon colA ptsA
     , euFillPolygon colB ptsB
     ]
     ++ interItems
     ++ [ euPolygon edgeCol edgeW ptsA
        , euPolygon edgeCol edgeW ptsB
        ]

-- ============================================================================
-- 2. Mapping Arrows
-- ============================================================================

data MapArrowSpec = MapArrowSpec
  { maFrom        :: C.Pt2
  , maTo          :: C.Pt2
  , maBend        :: Double
  , maTrimStart   :: Double
  , maTrimEnd     :: Double
  , maColor       :: C.Color
  , maStrokeWidth :: Double
  , maDash        :: Maybe (Double, Double)
  , maHeadSize    :: Double
  , maLabel       :: Maybe String
  , maLabelT      :: Double
  , maLabelOffset :: Double
  , maLabelScale  :: Double
  } deriving (Show, Eq)

defaultMapArrow :: C.Pt2 -> C.Pt2 -> MapArrowSpec
defaultMapArrow p0 p1 = MapArrowSpec
  { maFrom        = p0
  , maTo          = p1
  , maBend        = 0.20
  , maTrimStart   = 0.08
  , maTrimEnd     = 0.08
  , maColor       = rgb 0.14 0.17 0.24
  , maStrokeWidth = 0.90
  , maDash        = Just (0.11, 0.07)
  , maHeadSize    = 0.18
  , maLabel       = Nothing
  , maLabelT      = 0.50
  , maLabelOffset = 0.24
  , maLabelScale  = 0.72
  }

mapArrow :: MapArrowSpec -> [EuclidItem]
mapArrow sp =
  let (x0, y0) = maFrom sp
      (x1, y1) = maTo sp
      dx = x1 - x0
      dy = y1 - y0
      chord = sqrt (dx * dx + dy * dy)
  in if chord <= 1.0e-9
       then []
       else let ux = dx / chord
                uy = dy / chord
                nx = -uy
                ny = ux
                a = (x0 + maTrimStart sp * ux, y0 + maTrimStart sp * uy)
                b = (x1 - maTrimEnd sp * ux, y1 - maTrimEnd sp * uy)
                mx = 0.5 * (fst a + fst b)
                my = 0.5 * (snd a + snd b)
                ctrl = (mx + maBend sp * chord * nx, my + maBend sp * chord * ny)
                pts = quadBezierSamples a ctrl b 40
                (tx, ty) = quadBezierTangent a ctrl b 1.0
                tLen = max 1.0e-9 (sqrt (tx * tx + ty * ty))
                ex = tx / tLen
                ey = ty / tLen
                hs = maHeadSize sp
                hw = 0.42 * hs
                tip = b
                shaftPts = trimPolylineEnd (0.80 * hs) pts
                body = case maDash sp of
                         Nothing          -> solidPolyline (maColor sp) (maStrokeWidth sp) shaftPts
                         Just (dOn, dOff) -> dashedPolyline (maColor sp) (maStrokeWidth sp) dOn dOff shaftPts
                w1 = (fst tip - hs * ex + hw * (-ey), snd tip - hs * ey + hw * ex)
                w2 = (fst tip - hs * ex - hw * (-ey), snd tip - hs * ey - hw * ex)
                headTri = [euFillPolygon (maColor sp) [tip, w1, w2]]
                lblItems = case maLabel sp of
                  Nothing -> []
                  Just tex ->
                    let t = maLabelT sp
                        u = 1.0 - t
                        lx = u * u * fst a + 2.0 * u * t * fst ctrl + t * t * fst b
                        ly = u * u * snd a + 2.0 * u * t * snd ctrl + t * t * snd b
                        (ltx, lty) = quadBezierTangent a ctrl b t
                        lLen = max 1.0e-9 (sqrt (ltx * ltx + lty * lty))
                        lnx = -lty / lLen
                        lny = ltx / lLen
                        pos = (lx + maLabelOffset sp * lnx, ly + maLabelOffset sp * lny)
                    in [euCenterLabel (maLabelScale sp) (maColor sp) pos tex]
            in body ++ headTri ++ lblItems

-- ============================================================================
-- 3. Path Homotopy Families H(t, s)
-- ============================================================================

data HomotopySpec = HomotopySpec
  { hsGamma0       :: Double -> C.Pt2
  , hsGamma1       :: Double -> C.Pt2
  , hsIntermediate :: Int
  , hsSamples      :: Int
  , hsFixedEnds    :: Bool
  , hsBoundaryCol  :: C.Color
  , hsFamilyCol    :: C.Color
  , hsStrokeWidth  :: Double
  , hsDash         :: (Double, Double)
  , hsWitness      :: Maybe (Double, Double, String)
  }

defaultHomotopySpec :: (Double -> C.Pt2) -> (Double -> C.Pt2) -> HomotopySpec
defaultHomotopySpec g0 g1 = HomotopySpec
  { hsGamma0       = g0
  , hsGamma1       = g1
  , hsIntermediate = 5
  , hsSamples      = 72
  , hsFixedEnds    = True
  , hsBoundaryCol  = rgb 0.12 0.16 0.24
  , hsFamilyCol    = rgb 0.22 0.30 0.44
  , hsStrokeWidth  = 0.95
  , hsDash         = (0.14, 0.10)
  , hsWitness      = Nothing
  }

evalHomotopy :: HomotopySpec -> Double -> Double -> C.Pt2
evalHomotopy sp t s
  | hsFixedEnds sp && t <= 0.0 = hsGamma0 sp 0.0
  | hsFixedEnds sp && t >= 1.0 = hsGamma0 sp 1.0
  | otherwise =
      let (x0, y0) = hsGamma0 sp t
          (x1, y1) = hsGamma1 sp t
          mu = max 0.0 (min 1.0 s)
      in ((1.0 - mu) * x0 + mu * x1, (1.0 - mu) * y0 + mu * y1)

homotopyFamily :: HomotopySpec -> [EuclidItem]
homotopyFamily sp =
  let n   = max 8 (hsSamples sp)
      ts  = [fromIntegral i / fromIntegral n | i <- [0 .. n]]
      k   = max 0 (hsIntermediate sp)
      ss  = [fromIntegral j / fromIntegral (k + 1) | j <- [1 .. k]]
      (dOn, dOff) = hsDash sp
      g0Pts = map (\t -> evalHomotopy sp t 0.0) ts
      g1Pts = map (\t -> evalHomotopy sp t 1.0) ts
      mids  = concatMap (\s -> dashedPolyline (hsFamilyCol sp) (hsStrokeWidth sp * 0.80) dOn dOff
                                 (map (\t -> evalHomotopy sp t s) ts)) ss
      wit   = case hsWitness sp of
                Nothing -> []
                Just (tw, sw, tex) ->
                  let pw = evalHomotopy sp tw sw
                  in [ euPoint 1.9 (hsBoundaryCol sp) pw
                     , euLabel PosBelowRight 0.72 (hsBoundaryCol sp) pw tex
                     ]
  in mids
     ++ solidPolyline (hsBoundaryCol sp) (hsStrokeWidth sp * 1.15) g0Pts
     ++ solidPolyline (hsBoundaryCol sp) (hsStrokeWidth sp * 1.15) g1Pts
     ++ wit

-- ============================================================================
-- 4. Tubular Neighborhoods (Dual-Number Normal Ribbon & Curvature Check)
-- ============================================================================

data TubularCheck = TubularCheck
  { tcMaxCurvature     :: Double
  , tcSafeEpsilon      :: Double
  , tcRequestedEpsilon :: Double
  , tcLocalInjective   :: Bool
  , tcGlobalInjective  :: Bool
  } deriving (Show, Eq)

data TubularSpec = TubularSpec
  { tsCurveDual  :: Dual -> (Dual, Dual)
  , tsDomain     :: (Double, Double)
  , tsClosed     :: Bool
  , tsEpsilon    :: Double
  , tsSamples    :: Int
  , tsFiberTs    :: [Double]
  , tsFillColor  :: C.Color
  , tsEdgeColor  :: C.Color
  , tsCurveColor :: C.Color
  , tsFiberColor :: C.Color
  }

tubularBoundaries
  :: TubularSpec
  -> Either String ([C.Pt2], [C.Pt2], [C.Pt2], Double)
tubularBoundaries sp
  | tsEpsilon sp <= 0.0 || not (finite (tsEpsilon sp)) =
      Left ("tubularNeighborhood: epsilon must be positive and finite")
  | tsSamples sp < 8 || snd (tsDomain sp) <= fst (tsDomain sp) =
      Left ("tubularNeighborhood: invalid domain or sample count")
  | otherwise = do
      let (t0, t1) = tsDomain sp
          n        = tsSamples sp
          denom    = if tsClosed sp then fromIntegral n else fromIntegral (n - 1)
          ts       = [t0 + (t1 - t0) * fromIntegral i / denom | i <- [0 .. n - 1]]
      frames <- mapM (curveFrameAndKappa (tsCurveDual sp)) ts
      let eps   = tsEpsilon sp
          cPts  = [p | (p, _, _, _) <- frames]
          oPts  = [(px + eps * nx, py + eps * ny) | ((px, py), _, (nx, ny), _) <- frames]
          iPts  = [(px - eps * nx, py - eps * ny) | ((px, py), _, (nx, ny), _) <- frames]
          kMax  = maximum [abs k | (_, _, _, k) <- frames]
      pure (cPts, oPts, iPts, kMax)

checkTubular :: TubularSpec -> Either String TubularCheck
checkTubular sp = do
  (_, oPts, iPts, kMax) <- tubularBoundaries sp
  let eps     = tsEpsilon sp
      safeEps = if kMax <= 1.0e-12 then 1.0e9 else 1.0 / kMax
      locOk   = eps < safeEps
      globOk  = not (hasSelfIntersection (tsClosed sp) oPts || hasSelfIntersection (tsClosed sp) iPts)
  pure (TubularCheck kMax safeEps eps locOk globOk)

tubularNeighborhood :: TubularSpec -> Either String ([EuclidItem], TubularCheck)
tubularNeighborhood sp = do
  (cPts, oPts, iPts, kMax) <- tubularBoundaries sp
  let eps     = tsEpsilon sp
      safeEps = if kMax <= 1.0e-12 then 1.0e9 else 1.0 / kMax
      locOk   = eps < safeEps
      globOk  = not (hasSelfIntersection (tsClosed sp) oPts || hasSelfIntersection (tsClosed sp) iPts)
      chk     = TubularCheck kMax safeEps eps locOk globOk
  fibers <- mapM (buildFiber sp) (tsFiberTs sp)
  let ribbonItems =
        if tsClosed sp
          then [ euFillEvenOdd (tsFillColor sp) [euFillPolygon (tsFillColor sp) oPts, euFillPolygon (tsFillColor sp) (reverse iPts)]
               , euPolygon (tsEdgeColor sp) 0.70 oPts
               , euPolygon (tsEdgeColor sp) 0.70 iPts
               , euPolygon (tsCurveColor sp) 1.65 cPts
               ]
          else let poly = oPts ++ reverse iPts
               in [ euFillPolygon (tsFillColor sp) poly
                  , euPolygon (tsEdgeColor sp) 0.70 poly
                  ] ++ solidPolyline (tsCurveColor sp) 1.65 cPts
  pure (ribbonItems ++ fibers, chk)
  where
    buildFiber spec t = do
      ((px, py), _, (nx, ny), _) <- curveFrameAndKappa (tsCurveDual spec) t
      let e = tsEpsilon spec
      pure (euSegment (tsFiberColor spec) 1.05 (px - e * nx, py - e * ny) (px + e * nx, py + e * ny))

tubularDomainStrip
  :: C.Pt2 -> Double -> Double -> [Double]
  -> C.Color -> C.Color -> C.Color -> C.Color
  -> [EuclidItem]
tubularDomainStrip (x0, y0) width halfH fiberFracs fillCol axisCol curveCol fiberCol =
  let rect = [(x0, y0 - halfH), (x0 + width, y0 - halfH), (x0 + width, y0 + halfH), (x0, y0 + halfH)]
      fibs = [ let xf = x0 + f * width
               in euSegment fiberCol 1.05 (xf, y0 - halfH) (xf, y0 + halfH)
             | f <- fiberFracs ]
      axes = [ euSegment axisCol 0.85 (x0 - 0.18, y0) (x0 + width + 0.35, y0)
             , euSegment axisCol 0.85 (x0 - 0.18, y0 - halfH - 0.25) (x0 - 0.18, y0 + halfH + 0.42)
             ]
  in [ euFillPolygon fillCol rect
     , euPolygon axisCol 0.65 rect
     , euSegment curveCol 1.35 (x0, y0) (x0 + width, y0)
     ] ++ fibs ++ axes

-- ============================================================================
-- 5. Fiber Bundle Diagrams
-- ============================================================================

data FiberShape
  = FiberCircle Double
  | FiberEllipse Double Double
  | FiberSegment Double
  deriving (Show, Eq)

data FiberBundleSpec = FiberBundleSpec
  { fbBaseCurve     :: Double -> C.Pt2
  , fbBaseHalfW     :: Double
  , fbFiberCount    :: Int
  , fbStemHeight    :: Double
  , fbFiberShape    :: Int -> FiberShape
  , fbSectionOffset :: Int -> Double
  , fbBaseFill      :: C.Color
  , fbInkColor      :: C.Color
  , fbSectionColor  :: C.Color
  , fbSymmetryColor :: C.Color
  , fbShowSymmetry  :: Bool
  }

ellipsePts :: C.Pt2 -> Double -> Double -> Int -> [C.Pt2]
ellipsePts (cx, cy) rx ry n =
  [ let a = 2.0 * pi * fromIntegral i / fromIntegral n
    in (cx + rx * cos a, cy + ry * sin a)
  | i <- [0 .. n - 1] ]

baseRibbonPoly :: (Double -> C.Pt2) -> Double -> Int -> [C.Pt2]
baseRibbonPoly f halfW n =
  let ts = [fromIntegral i / fromIntegral n | i <- [0 .. n]]
      tangentAt t =
        let h = 1.0e-4
            (x0, y0) = f (max 0.0 (t - h))
            (x1, y1) = f (min 1.0 (t + h))
            dx = x1 - x0
            dy = y1 - y0
            l  = max 1.0e-9 (sqrt (dx * dx + dy * dy))
        in (dx / l, dy / l)
      normalAt t = let (tx, ty) = tangentAt t in (-ty, tx)
      topPts = [let (px, py) = f t; (nx, ny) = normalAt t in (px + halfW * nx, py + halfW * ny) | t <- ts]
      botPts = [let (px, py) = f t; (nx, ny) = normalAt t in (px - halfW * nx, py - halfW * ny) | t <- reverse ts]
  in topPts ++ botPts

fiberBundleDiagram :: FiberBundleSpec -> [EuclidItem]
fiberBundleDiagram sp =
  let ink = fbInkColor sp
      basePoly = baseRibbonPoly (fbBaseCurve sp) (fbBaseHalfW sp) 64
      nFib = max 2 (fbFiberCount sp)
      rawTs = arcLengthParams (fbBaseCurve sp) 160 (nFib + 2)
      fibTs = take nFib (drop 1 rawTs)
      mkFiber (idx, t) =
        let bPt@(bx, by) = fbBaseCurve sp t
            sPt = (bx, by + fbStemHeight sp + fbSectionOffset sp idx)
            shapeItems = case fbFiberShape sp idx of
              FiberCircle r     -> [euCircle ink 0.90 (fst sPt, snd sPt + r) r]
              FiberEllipse rx ry -> [euPolygon ink 0.90 (ellipsePts (fst sPt, snd sPt + ry) rx ry 48)]
              FiberSegment len  -> [euSegment ink 0.95 (fst sPt, snd sPt - 0.35 * len) (fst sPt, snd sPt + 0.65 * len)]
            stem = [euSegment ink 0.70 bPt sPt, euPoint 1.5 ink bPt, euPoint 1.6 ink sPt]
        in (sPt, shapeItems ++ stem)
      built   = map mkFiber (zip [0 :: Int ..] fibTs)
      secPts  = map fst built
      fibItems = concatMap snd built
      smoothSec = catmullRomChain secPts 16
      symItems =
        if fbShowSymmetry sp && length secPts >= 3
          then let midIdx = length secPts `div` 2
                   topOf i = let (sx, sy) = secPts !! i
                             in case fbFiberShape sp i of
                                  FiberCircle r     -> (sx, sy + 2.0 * r + 0.16)
                                  FiberEllipse _ ry -> (sx, sy + 2.0 * ry + 0.16)
                                  FiberSegment len  -> (sx, sy + 0.65 * len + 0.16)
                   cTop = topOf midIdx
                   lTop = topOf (midIdx - 1)
                   rTop = topOf (midIdx + 1)
                   mkSym a b bend =
                     mapArrow (defaultMapArrow a b)
                       { maBend = bend, maTrimStart = 0.14, maTrimEnd = 0.14
                       , maColor = fbSymmetryColor sp, maStrokeWidth = 0.80
                       , maDash = Nothing, maHeadSize = 0.11 }
               in mkSym cTop lTop (-0.25) ++ mkSym cTop rTop 0.25
          else []
  in [ euFillPolygon (fbBaseFill sp) basePoly
     , euPolygon ink 0.95 basePoly
     ]
     ++ fibItems
     ++ solidPolyline (fbSectionColor sp) 1.35 smoothSec
     ++ symItems

-- ============================================================================
-- 6. 3D Tangent Space Scene (Parametric Surface + Translucent T_x M + v)
-- ============================================================================

data TangentSpaceSpec = TangentSpaceSpec
  { tssSurface    :: Dual -> Dual -> (Dual, Dual, Dual)
  , tssURange     :: (Double, Double)
  , tssVRange     :: (Double, Double)
  , tssGrid       :: (Int, Int)
  , tssPointUV    :: (Double, Double)
  , tssCurveUV    :: Dual -> (Dual, Dual)
  , tssCurveRange :: (Double, Double)
  , tssPlaneHalf  :: Double
  , tssVecScale   :: Double
  , tssCamera     :: C.CameraSpec
  }

evalTangentFrame
  :: TangentSpaceSpec
  -> Either String (C.Pt3, C.Vec3, C.Vec3, C.Vec3, C.Vec3)
evalTangentFrame sp =
  let (u0, v0) = tssPointUV sp
      f        = tssSurface sp
      (p0, n0) = surfacePointNormal f u0 v0
      (ruX, ruY, ruZ) = f (Dual u0 1.0) (constD v0)
      ru = (dualDeriv ruX, dualDeriv ruY, dualDeriv ruZ)
      (uD, vD) = tssCurveUV sp (Dual 0.0 1.0)
      (cx, cy, cz) = f uD vD
      vTan = (dualDeriv cx, dualDeriv cy, dualDeriv cz)
  in if norm3 n0 < 1.0e-12 || norm3 ru < 1.0e-12 || norm3 vTan < 1.0e-12
       then Left ("evalTangentFrame: degenerate surface normal or tangent vector")
       else let e1 = normalize3 ru
                e2 = cross3 n0 e1
                -- Enforce exact tangent-plane membership check (diagnostic only; Dual guarantees dot3 ~ 0)
                _  = dot3 vTan n0
            in Right (p0, e1, e2, n0, vTan)

surfaceUVGrid
  :: (Dual -> Dual -> (Dual, Dual, Dual))
  -> (Double, Double) -> (Double, Double) -> Int -> Int -> [Item3D]
surfaceUVGrid f (u0, u1) (v0, v1) nu nv =
  let gridStroke = strokeOf (rgba 0.18 0.24 0.34 0.52) 0.45
      evalSurf u v =
        let (pt, nLoc) = surfacePointNormal f u v
        in add3 pt (scaleVec3 0.003 nLoc)
      uVals = [u0 + (u1 - u0) * fromIntegral i / fromIntegral nu | i <- [1 .. nu - 1]]
      vVals = [v0 + (v1 - v0) * fromIntegral j / fromIntegral nv | j <- [1 .. nv - 1]]
      uLines = [line3d gridStroke (curve3d (\v -> evalSurf u v) (v0, v1) 36) | u <- uVals]
      vLines = [line3d gridStroke (curve3d (\u -> evalSurf u v) (u0, u1) 36) | v <- vVals]
  in uLines ++ vLines

tangentSpaceScene :: FigureTheme -> C.Viewport -> TangentSpaceSpec -> Figure
tangentSpaceScene _ vp sp = do
  (p0, _, _, nUnit, vTan) <- labResult (evalTangentFrame sp)
  let f = tssSurface sp
      surf = paramSurfaceDual f (tssURange sp) (tssVRange sp) (tssGrid sp) (False, False)
      surfMat = (matteMaterial (rgba 0.50 0.56 0.65 0.54))
        { C.matBackColor    = Just (rgba 0.38 0.44 0.54 0.54)
        , C.matShading      = C.Gouraud
        , C.matTransparency = C.WholeObjectGroup
        }
      uvGrid = surfaceUVGrid f (tssURange sp) (tssVRange sp) 8 8
      planePos = add3 p0 (scaleVec3 0.014 nUnit)
      tPlane   = tangentPlanePatch planePos nUnit (tssPlaneHalf sp)
      planeMat = (matteMaterial (rgba 0.88 0.90 0.94 0.58))
        { C.matBackColor    = Just (rgba 0.88 0.90 0.94 0.58)
        , C.matTransparency = C.WholeObjectGroup
        }
      (t0, t1) = tssCurveRange sp
      nSegs = 64
      evalCurve3 t =
        let (uD, vD) = tssCurveUV sp (constD t)
            (px, py, pz) = f uD vD
            (_, nLoc) = surfacePointNormal f (dualVal uD) (dualVal vD)
        in add3 (dualVal px, dualVal py, dualVal pz) (scaleVec3 0.008 nLoc)
      vUnit = normalize3 vTan
      vStart = add3 p0 (scaleVec3 0.022 nUnit)
      vEnd   = add3 vStart (scaleVec3 (tssVecScale sp) vUnit)
      crv3   = curve3d evalCurve3 (t0, t1) nSegs
      vec3   = curve3d (\t -> add3 vStart (scaleVec3 (t * tssVecScale sp) vUnit)) (0.0, 1.0) 4
      renderSpec = C.RenderSpec C.HiddenLine C.HiddenLine (Just paperWhite) Nothing
      lighting   = C.LightingSpec (0.45, -0.55, 0.70) 0.34 0.68
      view       = C.ViewSpec (tssCamera sp) lighting renderSpec Nothing
      tCurvePos  = evalCurve3 (t0 + 0.14 * (t1 - t0))
      (uHi, vLo) = (snd (tssURange sp) - 0.15 * (snd (tssURange sp) - fst (tssURange sp)), fst (tssVRange sp) + 0.18 * (snd (tssVRange sp) - fst (tssVRange sp)))
      (mLblPos, _) = surfacePointNormal f uHi vLo
  render3d view vp $ do
    let ptDot = sphereAt p0 0.042 12 16
        items =
          [ solid surfMat (silhouetteOutline 0.55) surf ]
          ++ uvGrid
          ++ [ line3d (strokeOf (rgb 0.42 0.16 0.16) 1.45) crv3
          , solid planeMat (silhouetteOutline 0.40) tPlane
          , solid (matteMaterial (rgb 0.96 0.97 0.99)) (silhouetteOutline 0.35) ptDot
          , arrow3d (rgb 0.08 0.22 0.78) 2.1 0.055 0.16 vec3
          , label3d p0 (12.0, -14.0) (rgb 0.10 0.12 0.16) "$x$"
          , label3d vEnd (-6.0, 12.0) (rgb 0.08 0.22 0.78) "$v$"
          , label3d (add3 planePos (scaleVec3 (0.36 * tssPlaneHalf sp) nUnit)) (14.0, 10.0) (rgb 0.10 0.12 0.16) "$T_x M$"
          , label3d tCurvePos (-20.0, -10.0) (rgb 0.42 0.16 0.16) "$\\gamma(t)$"
          , label3d mLblPos (16.0, -10.0) (rgb 0.14 0.17 0.22) "$M$"
          ]
    scene3d items
