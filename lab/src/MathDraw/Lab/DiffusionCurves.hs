-- | Experimental PDE-based Diffusion Curves & Translucent Diffusion Ribbons
-- for MathDraw.Lab, inspired by Orzan et al. (SIGGRAPH 2008):
-- "Diffusion Curves: A Vector Representation for Smooth-Shaded Images".
--
-- Maps 2D elliptic PDE solutions (Laplace / Poisson + spatially varying blur)
-- directly onto MathDraw's pure-vector PDF Type 4 Gouraud triangle meshes.
module MathDraw.Lab.DiffusionCurves
  ( RGB
  , ColorStop (..)
  , BlurStop (..)
  , DiffusionCurve (..)
  , DiffusionCanvasSpec (..)
  , DiffusionRibbonSpec (..)
  , defaultGridBudget
  , defaultDiffusionCanvasSpec
  , sampleCubicBezier
  , sampleBezierSpline
  , evalColorStops
  , evalBlurStops
  , buildDiffusionCanvasScene
  , renderDiffusionCanvas
  , buildDiffusionRibbonScene
  , renderDiffusionRibbon
  , VortexSpec (..)
  , FlowVeilSpec (..)
  , defaultFlowVeilSpec
  , buildFlowVeilNodes
  , renderFlowVeil
  ) where

import Control.Monad (forM_, unless)
import qualified Data.Array as A
import Data.Array.ST (newArray, readArray, runSTArray, writeArray)
import Data.List (foldl')
import qualified MathDraw.Lab.Internal.Grid as G
import MathDraw.Lab.Internal.Numeric (finite, validSpan, distance2)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (labResult, rgb, rgba, strokeOf, dashedStroke)
import MathDraw.Lab.Internal.Mat4 (matIdentity)

--------------------------------------------------------------------------------
-- Core Data Structures (Orzan et al. 2008 + Translucent Silk Ribbon)
--------------------------------------------------------------------------------

type RGB = (Double, Double, Double)

-- | Color control point at curve parameter @t in [0, 1]@.
data ColorStop = ColorStop
  { csParam :: !Double
  , csColor :: !RGB
  } deriving (Show, Eq)

-- | Blur control point (radius @sigma@ in domain units) at @t in [0, 1]@.
data BlurStop = BlurStop
  { bsParam :: !Double
  , bsSigma :: !Double
  } deriving (Show, Eq)

-- | A single Orzan et al. (2008) Diffusion Curve with independent geometry,
-- left/right half-space color controls, and spatially varying blur controls.
data DiffusionCurve = DiffusionCurve
  { dcPath        :: ![C.Pt2]
  , dcLeftColors  :: ![ColorStop]
  , dcRightColors :: ![ColorStop]
  , dcBlur        :: ![BlurStop]
  } deriving (Show, Eq)

-- | Configuration for full-canvas Poisson Diffusion Curves.
data DiffusionCanvasSpec = DiffusionCanvasSpec
  { dcsBounds     :: !(Double, Double, Double, Double) -- ^ (xMin, xMax, yMin, yMax)
  , dcsBudgetBytes :: !Integer
  , dcsGrid       :: !(Int, Int)                       -- ^ (nx, ny) PDE grid resolution
  , dcsIterations :: !Int                              -- ^ Fine-level SOR iterations
  , dcsShowCurves :: !Bool                             -- ^ Overlay subtle curve guide strokes
  } deriving (Show, Eq)

defaultDiffusionCanvasSpec :: DiffusionCanvasSpec
defaultDiffusionCanvasSpec = DiffusionCanvasSpec
  { dcsBounds     = (-1.4, 1.4, -1.0, 1.0)
  , dcsBudgetBytes = defaultGridBudget
  , dcsGrid       = (136, 96)
  , dcsIterations = 240
  , dcsShowCurves = True
  }

-- | Configuration for a translucent PDE-diffused silk ribbon (folding wave).
data DiffusionRibbonSpec = DiffusionRibbonSpec
  { drsBounds    :: !(Double, Double, Double, Double) -- ^ (xMin, xMax, yMin, yMax)
  , drsTopCurve  :: Double -> C.Pt2                     -- ^ Upper boundary curve gamma_1(u), u in [0,1]
  , drsBotCurve  :: Double -> C.Pt2                     -- ^ Lower boundary curve gamma_2(u), u in [0,1]
  , drsZProfile  :: Double -> Double -> Double        -- ^ Subtle 3D fold height z(u, v) for alpha layering
  , drsTopColors :: ![ColorStop]                      -- ^ Dirichlet colors along v = 1
  , drsBotColors :: ![ColorStop]                      -- ^ Dirichlet colors along v = 0
  , drsBudgetBytes :: !Integer
  , drsGrid      :: !(Int, Int)                       -- ^ (nU, nV) structured ribbon mesh
  , drsOpacity   :: !Double                           -- ^ Base translucency alpha in (0, 1]
  , drsFilaments :: !Int                              -- ^ Count of fine translucent silk streamlines
  }

--------------------------------------------------------------------------------
-- Curve & Attribute Interpolation Helpers
--------------------------------------------------------------------------------

clamp01 :: Double -> Double
clamp01 x
  | x < 0.0   = 0.0
  | x > 1.0   = 1.0
  | otherwise = x
{-# INLINE clamp01 #-}

lerp :: Double -> Double -> Double -> Double
lerp a b t = a + (b - a) * t
{-# INLINE lerp #-}

lerpRgb :: RGB -> RGB -> Double -> RGB
lerpRgb (r0, g0, b0) (r1, g1, b1) t =
  (lerp r0 r1 t, lerp g0 g1 t, lerp b0 b1 t)
{-# INLINE lerpRgb #-}

-- | Sample a cubic Bezier segment into @n + 1@ points.
sampleCubicBezier :: Int -> C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> [C.Pt2]
sampleCubicBezier n (x0, y0) (x1, y1) (x2, y2) (x3, y3) =
  let m = max 2 n
  in [ let t  = fromIntegral i / fromIntegral m
           u  = 1.0 - t
           b0 = u * u * u
           b1 = 3.0 * u * u * t
           b2 = 3.0 * u * t * t
           b3 = t * t * t
       in (b0*x0 + b1*x1 + b2*x2 + b3*x3, b0*y0 + b1*y1 + b2*y2 + b3*y3)
     | i <- [0 .. m] ]

-- | Sample a chained list of cubic Bezier segments without duplicating shared joints.
sampleBezierSpline :: Int -> [(C.Pt2, C.Pt2, C.Pt2, C.Pt2)] -> [C.Pt2]
sampleBezierSpline _ [] = []
sampleBezierSpline nPerSeg ((p0, p1, p2, p3) : rest) =
  sampleCubicBezier nPerSeg p0 p1 p2 p3
    ++ concatMap (\(a, b, c, d) -> drop 1 (sampleCubicBezier nPerSeg a b c d)) rest

-- | Linearly interpolate RGB color stops along @t in [0, 1]@.
evalColorStops :: [ColorStop] -> Double -> RGB
evalColorStops [] _ = (0.5, 0.5, 0.5)
evalColorStops [ColorStop _ c] _ = c
evalColorStops (ColorStop t0 c0 : rest) t
  | t <= t0   = c0
  | otherwise = go t0 c0 rest
  where
    go _ cPrev [] = cPrev
    go tPrev cPrev (ColorStop tCur cCur : xs)
      | t <= tCur =
          let u = if tCur > tPrev then (t - tPrev) / (tCur - tPrev) else 0.0
          in lerpRgb cPrev cCur (clamp01 u)
      | otherwise = go tCur cCur xs

-- | Linearly interpolate blur stops along @t in [0, 1]@.
evalBlurStops :: [BlurStop] -> Double -> Double
evalBlurStops [] _ = 0.0
evalBlurStops [BlurStop _ s] _ = max 0.0 s
evalBlurStops (BlurStop t0 s0 : rest) t
  | t <= t0   = max 0.0 s0
  | otherwise = go t0 s0 rest
  where
    go _ sPrev [] = max 0.0 sPrev
    go tPrev sPrev (BlurStop tCur sCur : xs)
      | t <= tCur =
          let u = if tCur > tPrev then (t - tPrev) / (tCur - tPrev) else 0.0
          in max 0.0 (lerp sPrev sCur (clamp01 u))
      | otherwise = go tCur sCur xs

-- Core defaults over MathDraw.Core (no external Plain dependency inside Lab).
labDefaultMaterial :: C.MaterialSpec
labDefaultMaterial = C.MaterialSpec
  { C.matBaseColor      = rgb 0.85 0.88 0.92
  , C.matBackColor      = Nothing
  , C.matSpecular       = 0.0
  , C.matShininess      = 1.0
  , C.matCreaseAngleDeg = 180.0
  , C.matCelBands       = Nothing
  , C.matMeshEdge       = Nothing
  , C.matTransparency   = C.PerFacet
  , C.matShading        = C.Gouraud
  }

labNoSilhouette :: C.SilhouetteSpec
labNoSilhouette = C.SilhouetteSpec Nothing Nothing

labDefaultRender :: C.RenderSpec
labDefaultRender = C.RenderSpec C.HiddenLine C.HiddenLine Nothing Nothing

labOverlayFromNodes :: [C.OverlayNode] -> C.Overlay2DLayer
labOverlayFromNodes = C.Overlay2DLayer Nothing C.FillNonZero 1.0

labMeshNode :: C.Mesh3D -> C.MaterialSpec -> C.SilhouetteSpec -> C.Scene3D
labMeshNode m mat sil = mempty { C.sceneMeshes = [C.MeshNode m matIdentity mat sil] }

labCurveNode :: C.Curve3D -> C.StrokeStyle -> Maybe C.HiddenStroke -> C.Scene3D
labCurveNode geom vis hid = mempty { C.sceneCurves = [C.CurveNode geom vis hid Nothing []] }

labOverlayNode :: C.Overlay2DLayer -> C.Scene3D
labOverlayNode o = mempty { C.sceneOverlays2d = [o] }
-- Budget for the lattice, constraint accumulators and solver planes, in bytes.
defaultGridBudget :: Integer
defaultGridBudget = 256 * 1024 * 1024

validPoint :: C.Pt2 -> Bool
validPoint (x,y) = finite x && finite y

inUnit :: Double -> Bool
inUnit t = 0 <= t && t <= 1

validStops :: [ColorStop] -> Bool
validStops stops = ordered (map csParam stops) &&
  all (\(ColorStop _ (r,g,b)) -> all inUnit [r,g,b]) stops

ordered :: [Double] -> Bool
ordered ts = all inUnit ts && and (zipWith (<) ts (drop 1 ts))

-- Strict sums keep the memory used by repeated hits bounded per node.
data Total = Total !Double !Double !Double !Double
data Constraint = Constraint !Total !Total !Total !Double
data Stamp = Pin RGB | Jump RGB RGB Double

emptyConstraint :: Constraint
emptyConstraint = let zero = Total 0 0 0 0 in Constraint zero zero zero 0

add :: Total -> RGB -> Total
add (Total n r g b) (x,y,z) = Total (n+1) (r+x) (g+y) (b+z)

mean :: Total -> RGB
mean (Total n r g b) = (r/k,g/k,b/k) where k = max 1 n

stamp :: Constraint -> Stamp -> Constraint
stamp (Constraint c a b s) (Pin ink) = Constraint (add c ink) a b s
stamp (Constraint c a b s) (Jump x y sigma) = Constraint c (add a x) (add b y) (s+sigma)

-- Parameterize stops in physical arc length, but measure offsets normal to
-- the segment in lattice coordinates. Opposite pins cannot round to one cell.
curveStamps :: G.Grid -> DiffusionCurve -> Either String [(Int, Stamp)]
curveStamps g dc = do
  let pts = dcPath dc
      ls = zipWith distance2 pts (drop 1 pts)
      total = sum ls
      latticePts = map (G.lattice g) pts
  unless (all validPoint pts && all validPoint latticePts && finite total && total > 0)
    (Left "Diffusion curve requires a finite path of positive length")
  unless (validStops (dcLeftColors dc) && validStops (dcRightColors dc) &&
          ordered (map bsParam (dcBlur dc)) && all (\s -> finite (bsSigma s) && bsSigma s >= 0) (dcBlur dc))
    (Left "Invalid diffusion curve stops")
  let offsets = scanl (+) 0 ls
      edges = zip (zip latticePts (drop 1 latticePts)) (zip offsets ls)
  unless (all (finite . uncurry distance2 . fst) edges) (Left "Unrepresentable curve span")
  pure (concatMap (segment total) edges)
  where
    at x y val
      | x < -0.5 || y < -0.5 || x > fromIntegral (G.width g) - 0.5 || y > fromIntegral (G.height g) - 0.5 = []
      | ix < 0 || iy < 0 || ix >= G.width g || iy >= G.height g = []
      | otherwise = [(iy * G.width g + ix,val)]
      where (ix,iy) = (round x,round y)
    segment total ((p@(x0,y0),q@(x1,y1)),(s,len))
      | d == 0 = []
      | otherwise = concatMap emit (samples p q)
      where
        d = distance2 p q
        nx = (y0-y1)/d
        ny = (x1-x0)/d
        emit f =
          let x = lerp x0 x1 f
              y = lerp y0 y1 f
              t = clamp01 ((s+f*len)/total)
              l@(r,gc,b) = evalColorStops (dcLeftColors dc) t
              rgt@(u,v,w) = evalColorStops (dcRightColors dc) t
              delta z = ((r-u)*z,(gc-v)*z,(b-w)*z)
              sigma = evalBlurStops (dcBlur dc) t
          in at (x+nx) (y+ny) (Pin l) ++ at (x-nx) (y-ny) (Pin rgt) ++
             at x y (Jump (delta nx) (delta ny) sigma)
    -- Half-cell spacing on the major axis, bounded by the actual window.
    samples (x,y) (u,v)
      | abs (u-x) >= abs (v-y) = sweep (G.width g) x u
      | otherwise = sweep (G.height g) y v
    sweep n a b =
      let low = max (-2) (min a b)
          high = min (fromIntegral n + 1) (max a b)
          first = floor (2*low) + 1 :: Int
          final = ceiling (2*high) - 1
      in if low > high then [] else 0:1:[(fromIntegral i/2-a)/(b-a) | i <- [first..final]]

raster :: G.Grid -> [[(Int,Stamp)]] -> A.Array Int Constraint
raster g strokes = runSTArray $ do
  a <- newArray (G.bounds g) emptyConstraint
  forM_ strokes $ \stroke -> forM_ stroke $ \(i,s) -> do
    c <- readArray a i
    writeArray a i $! stamp c s
  pure a

-- Fields keep their grid so callers cannot supply a different sampling stride.
data Colors = Colors !G.Scalar !G.Scalar !G.Scalar

colorAt :: (G.Scalar -> a -> Double) -> Colors -> a -> RGB
colorAt lookupValue (Colors r g b) p = (lookupValue r p,lookupValue g p,lookupValue b p)

channels :: ((RGB -> Double) -> Either String G.Scalar) -> Either String Colors
channels f = Colors <$> f (\(r,_,_) -> r) <*> f (\(_,g,_) -> g) <*> f (\(_,_,b) -> b)

solveDiffusionCanvasGrid :: DiffusionCanvasSpec -> [DiffusionCurve] -> Either String Colors
solveDiffusionCanvasGrid spec curves = do
  g <- G.grid (dcsBudgetBytes spec) 512 (dcsBounds spec) (dcsGrid spec)
  strokes <- mapM (curveStamps g) curves
  let constraints = raster g strokes
      at i = constraints A.! i
      hits i = let Constraint _ (Total n _ _ _) _ _ = at i in n
      sigma i = let Constraint _ _ _ s = at i in s / max 1 (hits i)
      iters = dcsIterations spec
  blur <- G.solve g iters ((>0) . hits) sigma (const 0)
  let fixed i = let Constraint (Total n _ _ _) _ _ _ = at i in n > 0
      seed i = let Constraint c _ _ _ = at i in if fixed i then mean c else (0.98,0.98,0.99)
      gradX i = let Constraint _ a _ _ = at i in mean a
      gradY i = let Constraint _ _ b _ = at i in mean b
      channel component = do
        plane <- G.solve g iters fixed (component . seed) (divergence g (component . gradX) (component . gradY))
        G.tabulate g (clamp01 . gaussian g blur plane)
  channels channel

-- Source for -Delta I = -div w, with w measured as a jump per grid edge.
divergence :: G.Grid -> (Int -> Double) -> (Int -> Double) -> Int -> Double
divergence g gx gy i = 0.5 * (wx*(gx left - gx right) + wy*(gy down - gy up))
  where
    (wx,wy) = G.weights g
    (x,y) = G.coordinates g i
    nx = G.width g
    left = if x == 0 then i else i-1
    right = if x+1 == nx then i else i+1
    down = if y == 0 then i else i-nx
    up = if y+1 == G.height g then i else i+nx

-- A circular Gaussian in domain units, truncated at two standard deviations
-- along each axis and renormalized at the edge of the domain.
gaussian :: G.Grid -> G.Scalar -> G.Scalar -> Int -> Double
gaussian g blur plane i
  | sigma <= 0 = G.value plane i
  | otherwise = total / weight
  where
    sigma = G.value blur i
    (x,y) = G.coordinates g i
    axis k n h =
      let radius = ceiling (min (fromIntegral n) (2*(sigma/h)))
          w j = let u = fromIntegral (j-k)*h/sigma in exp (-0.5*u*u)
      in [(j,w j) | j <- [max 0 (k-radius)..min (n-1) (k+radius)]]
    xs = axis x (G.width g) (G.dx g)
    ys = axis y (G.height g) (G.dy g)
    terms = [(v*G.width g+u,a*b) | (u,a) <- xs, (v,b) <- ys]
    accumulate (s,m) (j,w) =
      let s' = s + w*G.value plane j
          m' = m + w
      in s' `seq` m' `seq` (s',m')
    (total,weight) = foldl' accumulate (0,0) terms

-- | Build a 3D flat-plane pure-vector Type 4 scene for Orzan Diffusion Curves.
buildDiffusionCanvasScene :: DiffusionCanvasSpec -> [DiffusionCurve] -> C.Draw C.Scene3D
buildDiffusionCanvasScene spec curves = do
  cols <- labResult (solveDiffusionCanvasGrid spec curves)
  let (xMin, xMax, yMin, yMax) = dcsBounds spec
      (nx, ny) = dcsGrid spec
      dx = (xMax - xMin) / fromIntegral (nx - 1)
      dy = (yMax - yMin) / fromIntegral (ny - 1)
      verts =
        [ (xMin + fromIntegral ix * dx, yMin + fromIntegral iy * dy, 0.0)
        | iy <- [0 .. ny - 1]
        , ix <- [0 .. nx - 1]
        ]
      idx ix iy = iy * nx + ix
      faces = concat
        [ [ [idx ix iy, idx (ix + 1) iy, idx (ix + 1) (iy + 1)]
          , [idx ix iy, idx (ix + 1) (iy + 1), idx ix (iy + 1)]
          ]
        | iy <- [0 .. ny - 2]
        , ix <- [0 .. nx - 2]
        ]
      cornerCols = [ colorAt G.value cols k | tri <- faces, k <- tri ]

  mRaw <- C.meshPolyhedron verts faces
  mesh <- C.meshSetVertexColors cornerCols mRaw

  let mat = labDefaultMaterial
        { C.matBaseColor      = rgb 1.0 1.0 1.0
        , C.matBackColor      = Nothing
        , C.matSpecular       = 0.0
        , C.matShininess      = 1.0
        , C.matCreaseAngleDeg = 180.0
        , C.matShading        = C.Gouraud
        }
      guideStroke = dashedStroke (rgba 0.12 0.15 0.22 0.42) 0.55 [3.0, 2.4]
      guides = if dcsShowCurves spec
                 then mconcat
                   [ labCurveNode (C.Curve3D [ (x, y, 0.008) | (x, y) <- dcPath dc ] []) guideStroke Nothing
                   | dc <- curves ]
                 else mempty
  pure (mconcat [ labMeshNode mesh mat labNoSilhouette, guides ])

-- | Render a Diffusion Canvas into a 2D Box via distortion-free orthographic-like projection.
renderDiffusionCanvas :: C.Viewport -> DiffusionCanvasSpec -> [DiffusionCurve] -> C.Draw C.Box2D
renderDiffusionCanvas vp spec curves = do
  sc <- buildDiffusionCanvasScene spec curves
  let (xMin, xMax, yMin, yMax) = dcsBounds spec
      cx = 0.5 * (xMin + xMax)
      cy = 0.5 * (yMin + yMax)
      halfH = 0.5 * (yMax - yMin)
      fovDeg = 16.0
      camZ   = halfH / tan (0.5 * fovDeg * pi / 180.0)
      cam = C.CameraSpec (cx, cy - 1.0e-5, camZ) (cx, cy, 0.0) fovDeg Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = labDefaultRender { C.bgColor = Just (rgb 0.985 0.988 0.992) }
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw vp sc

-- Harmonic interpolation on the parameter square with prescribed end bands.
solveRibbonLaplace :: DiffusionRibbonSpec -> Either String Colors
solveRibbonLaplace spec = do
  let (x0,x1,y0,y1) = drsBounds spec
      n = drsFilaments spec
      (nu,_) = drsGrid spec
      budget = drsBudgetBytes spec - toInteger nu * toInteger n * 3 * 8
  unless (validSpan x0 x1 && validSpan y0 y1 && n >= 0 &&
          drsOpacity spec > 0 && drsOpacity spec <= 1 &&
          validStops (drsBotColors spec) && validStops (drsTopColors spec))
    (Left "Invalid ribbon domain, opacity, filaments or colors")
  g <- G.grid budget 256 (0,1,0,1) (drsGrid spec)
  let fixed i = let (_,j) = G.coordinates g i in j == 0 || j+1 == G.height g
      seed i = let (u,v) = G.position g i
               in lerpRgb (evalColorStops (drsBotColors spec) u) (evalColorStops (drsTopColors spec) u) v
  channels (\f -> G.solve g 80 fixed (f . seed) (const 0))

-- | Build a translucent folding PDE-diffused silk ribbon scene with caustic edge
-- concentration and gossamer translucent streamlines.
buildDiffusionRibbonScene :: DiffusionRibbonSpec -> C.Draw C.Scene3D
buildDiffusionRibbonScene spec = do
  baseCols <- labResult (solveRibbonLaplace spec)
  let (nU, nV) = drsGrid spec

      -- Evaluate ribbon geometry and silk-organza caustic density (pinched folds & edges saturate!)
      evalPt iu iv =
        let u = fromIntegral iu / fromIntegral (nU - 1)
            v = fromIntegral iv / fromIntegral (nV - 1)
            (xb, yb) = drsBotCurve spec u
            (xt, yt) = drsTopCurve spec u
            x = lerp xb xt v
            y = lerp yb yt v
            z = drsZProfile spec u v
            width = sqrt ((xt - xb)*(xt - xb) + (yt - yb)*(yt - yb))
            -- Narrow pinched twists and outer edges concentrate silk color; wide loops turn airy pastel
            edgeRim   = (abs (2.0 * v - 1.0)) ** 1.65
            pinchDens = clamp01 (0.36 / max 0.10 width)
            satMix    = clamp01 (0.38 + 0.48 * edgeRim + 0.38 * pinchDens)
            cHarm     = colorAt G.value baseCols (iv * nU + iu)
            cSilk     = lerpRgb (0.985, 0.985, 0.992) cHarm satMix
        in ((x, y, z), cSilk)

      ptsAndCols = [ evalPt iu iv | iv <- [0 .. nV - 1], iu <- [0 .. nU - 1] ]
      verts = map fst ptsAndCols
      cols  = map snd ptsAndCols
      idx iu iv = iv * nU + iu
      positions = A.listArray (0,nU*nV-1) verts
      orientTri [a, b, c] =
        let (x0, y0, z0) = positions A.! a
            (x1, y1, z1) = positions A.! b
            (x2, y2, z2) = positions A.! c
            ux = x1 - x0; uy = y1 - y0; uz = z1 - z0
            vx = x2 - x0; vy = y2 - y0; vz = z2 - z0
            cx = uy * vz - uz * vy
            cy = uz * vx - ux * vz
            cz = ux * vy - uy * vx
        in if cx == 0 && cy == 0 && cz == 0
             then []
             else [if cz < 0.0 then [a, c, b] else [a, b, c]]
      orientTri _ = []
      faces = concatMap orientTri $ concat
        [ [ [idx iu iv, idx (iu + 1) iv, idx (iu + 1) (iv + 1)]
          , [idx iu iv, idx (iu + 1) (iv + 1), idx iu (iv + 1)]
          ]
        | iv <- [0 .. nV - 2]
        , iu <- [0 .. nU - 2]
        ]
      colors = A.listArray (0,nU*nV-1) cols
      cornerCols = [ colors A.! k | tri <- faces, k <- tri ]

  labResult (unless (all (\(x,y,z) -> all finite [x,y,z]) verts) (Left "Nonfinite ribbon geometry"))
  mRaw <- C.meshPolyhedron verts faces
  ribbonMesh <- C.meshSetVertexColors cornerCols mRaw

  let op  = clamp01 (drsOpacity spec)
      mat = labDefaultMaterial
        { C.matBaseColor      = rgba 1.0 1.0 1.0 op
        , C.matBackColor      = Just (rgba 1.0 1.0 1.0 op)
        , C.matSpecular       = 0.0
        , C.matShininess      = 1.0
        , C.matCreaseAngleDeg = 180.0
        , C.matShading        = C.Gouraud
        }

      -- Gossamer translucent silk filaments along iso-v streamlines
      nFil = max 0 (drsFilaments spec)
      filamentNodes =
        if nFil <= 0
          then mempty
          else mconcat
            [ let vf = fromIntegral kf / fromIntegral (max 1 (nFil - 1)) :: Double
                  iv = min (nV - 1) (round (vf * fromIntegral (nV - 1)) :: Int)
                  -- Split each streamline into color-matched segments for smooth spectral tint
                  nChunks = 14 :: Int
                  chunkU  = max 2 ((nU - 1) `div` nChunks)
                  mkChunk u0 =
                    let u1 = min (nU - 1) (u0 + chunkU)
                        uMid = (u0 + u1) `div` 2
                        (cr, cg, cb) = colorAt G.value baseCols (iv * nU + uMid)
                        isEdge = kf == 0 || kf == nFil - 1
                        lw     = if isEdge then 0.48 else 0.18
                        al     = if isEdge then 0.48 else 0.17
                        st     = strokeOf (rgba cr cg cb al) lw
                        pts    = [ let (p, _) = evalPt iu iv
                                       (px, py, pz) = p
                                   in (px, py, pz + 0.002)
                                 | iu <- [u0 .. u1] ]
                    in labCurveNode (C.Curve3D pts []) st Nothing
              in mconcat [ mkChunk u0 | u0 <- [0,chunkU .. nU-2] ]
            | kf <- [0 .. nFil - 1]
            ]

  pure (mconcat [ labMeshNode ribbonMesh mat labNoSilhouette, filamentNodes ])

-- | Render a translucent Diffusion Ribbon into a 2D Box.
renderDiffusionRibbon :: C.Viewport -> DiffusionRibbonSpec -> C.Draw C.Box2D
renderDiffusionRibbon vp spec = do
  sc <- buildDiffusionRibbonScene spec
  let (xMin, xMax, yMin, yMax) = drsBounds spec
      cx = 0.5 * (xMin + xMax)
      cy = 0.5 * (yMin + yMax)
      halfH = 0.5 * (yMax - yMin)
      fovDeg = 18.0
      camZ   = halfH / tan (0.5 * fovDeg * pi / 180.0)
      cam = C.CameraSpec (cx, cy - 1.0e-5, camZ) (cx, cy, 0.0) fovDeg Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = labDefaultRender { C.bgColor = Just (rgb 1.0 1.0 1.0) }
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw vp sc

--------------------------------------------------------------------------------
-- Pure-Stroke PDE Vortex-Flow Silk Veil (Delta psi = -omega + RK4)
--------------------------------------------------------------------------------

-- | Gaussian vorticity source for the 2D streamfunction Poisson PDE @Delta psi = -omega@.
data VortexSpec = VortexSpec
  { vsCenter    :: !C.Pt2    -- ^ Vortex core position @(cx, cy)@ in domain coordinates
  , vsAmplitude :: !Double -- ^ Peak vorticity (negative = clockwise, positive = CCW)
  , vsSigma     :: !Double -- ^ Gaussian core radius @sigma@
  } deriving (Show, Eq)

-- | Configuration for a pure-stroke PDE Vortex-Flow Silk Veil (zero polygon fills,
-- zero C.Gouraud gradients). Optical silk creases emerge naturally as Lagrangian
-- Coherent Structures where dense RK4-advected material-line slices fold and stack.
data FlowVeilSpec = FlowVeilSpec
  { fvsBounds        :: !(Double, Double, Double, Double) -- ^ Visible art window @(xMin, xMax, yMin, yMax)@
  , fvsBudgetBytes   :: !Integer
  , fvsGrid          :: !(Int, Int)                       -- ^ Poisson PDE grid @(nx, ny)@
  , fvsSorIters      :: !Int                              -- ^ Red-Black SOR sweep count
  , fvsVortices      :: ![VortexSpec]                     -- ^ Gaussian vorticity sources
  , fvsDrift         :: !C.Pt2                              -- ^ Uniform background velocity @(vx0, vy0)@
  , fvsFilaments     :: ![[C.Pt2]]                          -- ^ Initial material curves @X_k(s, 0)@
  , fvsDt            :: !Double                           -- ^ RK4 advection time step
  , fvsSteps         :: !Int                              -- ^ Number of time-slice curves per filament
  , fvsStrokeWidthPt :: !Double                           -- ^ Hairline stroke width in pt
  , fvsBaseAlpha     :: !Double                           -- ^ Per-slice low opacity in @(0, 1]@
  , fvsColorStops    :: ![ColorStop]                      -- ^ Spatial spectral stops (used when @fvsColorField == Nothing@)
  , fvsColorField    :: !(Maybe (DiffusionCanvasSpec, [DiffusionCurve]))
                                                          -- ^ Optional Laplace/Poisson PDE color field
  } deriving (Show, Eq)

-- | Default 5-vortex configuration producing a luminous rose-gold-emerald-sapphire silk veil.
defaultFlowVeilSpec :: FlowVeilSpec
defaultFlowVeilSpec = FlowVeilSpec
  { fvsBounds   = (0.0, 1.0, 0.0, 1.0)
  , fvsBudgetBytes = defaultGridBudget
  , fvsGrid     = (128, 96)
  , fvsSorIters = 300
  , fvsVortices =
      [ VortexSpec (0.36, 0.22) (-9.5)  0.19
      , VortexSpec (0.62, 0.72) ( 11.0) 0.20
      , VortexSpec (0.86, 0.44) (-10.5) 0.18
      , VortexSpec (0.16, 0.66) (  6.5) 0.22
      , VortexSpec (0.66, 0.10) (  7.5) 0.17
      ]
  , fvsDrift = (0.16, -0.08)
  , fvsFilaments =
      [ [ let u = fromIntegral i / (96.0 :: Double)
              x = lerp (-0.14) 0.94 u
              y = 0.42 - 0.44 * u + 0.13 * sin (u * 2.3 * pi)
          in (x, y)
        | i <- [0 :: Int .. 96] ]
      , [ let u = fromIntegral i / (90.0 :: Double)
              y = lerp 1.14 (-0.14) u
              x = 0.54 + 0.24 * u + 0.11 * sin (u * 2.2 * pi + 0.6)
          in (x, y)
        | i <- [0 :: Int .. 90] ]
      ]
  , fvsDt            = 0.0044
  , fvsSteps         = 205
  , fvsStrokeWidthPt = 0.56
  , fvsBaseAlpha     = 0.15
  , fvsColorStops =
      [ ColorStop 0.00 (0.86, 0.18, 0.30)
      , ColorStop 0.17 (0.90, 0.32, 0.14)
      , ColorStop 0.34 (0.95, 0.72, 0.10)
      , ColorStop 0.50 (0.86, 0.84, 0.14)
      , ColorStop 0.64 (0.18, 0.52, 0.24)
      , ColorStop 0.76 (0.08, 0.38, 0.56)
      , ColorStop 0.88 (0.08, 0.32, 0.66)
      , ColorStop 1.00 (0.06, 0.24, 0.58)
      ]
  , fvsColorField = Nothing
  }

solveStreamfunction :: FlowVeilSpec -> Either String G.Scalar
solveStreamfunction spec = do
  let (x0,x1,y0,y1) = fvsBounds spec
      px = (x1-x0)/4
      py = (y1-y0)/4
      dom = (x0-px,x1+px,y0-py,y1+py)
      vortexOk (VortexSpec p a s) = validPoint p && finite a && finite s && s > 0
      pathOk pts = length pts >= 2 && all validPoint pts
      ptsCount = sum (map (toInteger . length) (fvsFilaments spec))
      bytes = 2*8*ptsCount*toInteger (fvsSteps spec)
  unless (validSpan x0 x1 && validSpan y0 y1 && validPoint (fvsDrift spec) &&
          all vortexOk (fvsVortices spec) && all pathOk (fvsFilaments spec) &&
          finite (fvsDt spec) && fvsSteps spec > 0 && fvsStrokeWidthPt spec > 0 &&
          finite (fvsStrokeWidthPt spec) && inUnit (fvsBaseAlpha spec) && fvsBaseAlpha spec > 0)
    (Left "Invalid flow domain, vortices, filaments or stroke")
  g <- G.grid (fvsBudgetBytes spec - bytes) 64 dom (fvsGrid spec)
  let edge i = let (x,y) = G.coordinates g i in x == 0 || x+1 == G.width g || y == 0 || y+1 == G.height g
      h = min (G.dx g) (G.dy g)
      source i = sum (map (vorticity (G.position g i)) (fvsVortices spec)) * h * h
      vorticity (x,y) (VortexSpec (cx,cy) amp sigma) =
        let u = (x-cx)/sigma
            v = (y-cy)/sigma
        in amp * exp (-0.5*(u*u+v*v))
  G.solve g (fvsSorIters spec) edge (const 0) source

flowColor :: FlowVeilSpec -> Either String (C.Pt2 -> RGB)
flowColor spec = case fvsColorField spec of
  Just (canvas,curves) -> colorAt G.sample <$> solveDiffusionCanvasGrid canvas curves
  Nothing -> do
    let stops = fvsColorStops spec
        (x0,x1,y0,y1) = fvsBounds spec
    unless (validStops stops) (Left "Invalid flow color stops")
    pure (\(x,y) -> evalColorStops stops (0.94*(x-x0)/(x1-x0) + 0.08*(y1-y)/(y1-y0) - 0.02))

-- | Build pure-vector 2D stroke overlay nodes for a PDE Vortex-Flow Silk Veil
-- mapped into the target rectangle @(artX0, artY0, artW, artH)@.
buildFlowVeilNodes :: (Double, Double, Double, Double) -> FlowVeilSpec -> Either String [C.OverlayNode]
buildFlowVeilNodes (artX0, artY0, artW, artH) spec = do
  unless (validSpan artX0 (artX0+artW) && validSpan artY0 (artY0+artH)) (Left "Invalid veil viewport")
  psi <- solveStreamfunction spec
  sampleColor <- flowColor spec
  let (xMin, xMax, yMin, yMax) = fvsBounds spec
      spanX = xMax - xMin
      spanY = yMax - yMin
      (driftX, driftY) = fvsDrift spec
      eps = 0.008 * min spanX spanY
      vel (x,y) =
        let gx = (G.sample psi (x+eps,y) - G.sample psi (x-eps,y)) / (2*eps)
            gy = (G.sample psi (x,y+eps) - G.sample psi (x,y-eps)) / (2*eps)
        in (gy + driftX, -gx + driftY)
      dt = fvsDt spec
      rk4 (x, y) =
        let (vx1, vy1) = vel (x, y)
            (vx2, vy2) = vel (x + 0.5 * dt * vx1, y + 0.5 * dt * vy1)
            (vx3, vy3) = vel (x + 0.5 * dt * vx2, y + 0.5 * dt * vy2)
            (vx4, vy4) = vel (x + dt * vx3,       y + dt * vy3)
        in ( x + (dt / 6.0) * (vx1 + 2.0 * vx2 + 2.0 * vx3 + vx4)
           , y + (dt / 6.0) * (vy1 + 2.0 * vy2 + 2.0 * vy3 + vy4)
           )

      toArt (x, y) =
        ( artX0 + ((x - xMin) / spanX) * artW
        , artY0 + ((y - yMin) / spanY) * artH
        )

      emitCurve lw al pts = go pts
        where
          go (p0 : p1 : p2 : rest) =
            let (cr, cg, cb) = sampleColor p1
                cmds = [C.MoveTo (toArt p0), C.LineTo (toArt p1), C.LineTo (toArt p2)]
                st   = strokeOf (rgba cr cg cb al) lw
            in C.OverlayPath (C.Path2DItem cmds Nothing C.FillNonZero (Just st)) : go (p2 : rest)
          go [p0, p1] =
            let pMid = (fst p0/2 + fst p1/2, snd p0/2 + snd p1/2)
                (cr, cg, cb) = sampleColor pMid
                cmds = [C.MoveTo (toArt p0), C.LineTo (toArt p1)]
                st   = strokeOf (rgba cr cg cb al) lw
            in [C.OverlayPath (C.Path2DItem cmds Nothing C.FillNonZero (Just st))]
          go _ = []

      slices pts = take (fvsSteps spec) (iterate (map rk4) pts)
      emit (k,pts) = do
        let rim = k == 0 || k == fvsSteps spec - 1
            alpha = fvsBaseAlpha spec
            width = fvsStrokeWidthPt spec
        unless (all (validPoint . toArt) pts) (Left "Nonfinite flow trajectory")
        pure (if rim then emitCurve (width*1.15) (min 0.42 (alpha*2.1)) pts
                     else emitCurve width alpha pts)
      frames = concatMap (zip [0..] . slices) (fvsFilaments spec)
  unless (eps > 0) (Left "Unrepresentable flow derivative step")
  concat <$> mapM emit frames

-- | Render a standalone pure-stroke PDE Vortex-Flow Silk Veil into a 2D Box.
renderFlowVeil :: C.Viewport -> FlowVeilSpec -> C.Draw C.Box2D
renderFlowVeil vp@(C.Viewport vwPt vhPt) spec = do
  veils <- labResult (buildFlowVeilNodes (0.0, 0.0, vwPt, vhPt) spec)
  let rect x y w h =
        [ C.MoveTo (x, y), C.LineTo (x + w, y), C.LineTo (x + w, y + h), C.LineTo (x, y + h), C.ClosePath ]
      artBg = C.OverlayPath (C.Path2DItem (rect 0.0 0.0 vwPt vhPt) (Just (rgb 1.0 1.0 1.0)) C.FillNonZero Nothing)
      ov    = labOverlayFromNodes (artBg : veils)
      cam   = C.CameraSpec (0.0, 0.0, 5.0) (0.0, 0.0, 0.0) 35.0 Nothing Nothing Nothing
      lit   = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren   = labDefaultRender { C.bgColor = Just (rgb 1.0 1.0 1.0) }
      vw    = C.ViewSpec cam lit ren Nothing
  C.renderScene vw vp (labOverlayNode ov)
