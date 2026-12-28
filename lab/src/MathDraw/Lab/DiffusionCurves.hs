{-# LANGUAGE BangPatterns #-}
-- | Experimental PDE-based Diffusion Curves & Translucent Diffusion Ribbons
-- for MathDraw.Lab, inspired by Orzan et al. (SIGGRAPH 2008):
-- "Diffusion Curves: A Vector Representation for Smooth-Shaded Images".
--
-- Maps 2D elliptic PDE solutions (Laplace / Poisson + spatially varying blur)
-- directly onto MathDraw's pure-vector PDF Type 4 C.Gouraud triangle meshes.
module MathDraw.Lab.DiffusionCurves
  ( RGB
  , ColorStop (..)
  , BlurStop (..)
  , DiffusionCurve (..)
  , DiffusionCanvasSpec (..)
  , DiffusionRibbonSpec (..)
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

import Foreign.Marshal.Array (allocaArray)
import Foreign.Ptr (Ptr)
import Foreign.Storable (peekElemOff, pokeElemOff)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (rgb, rgba, strokeOf, dashedStroke)
import MathDraw.Lab.Internal.Mat4 (matIdentity)
import System.IO.Unsafe (unsafePerformIO)

--------------------------------------------------------------------------------
-- 1. Core Data Structures (Orzan et al. 2008 + Translucent Silk Ribbon)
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
  , dcsGrid       :: !(Int, Int)                       -- ^ (nx, ny) PDE grid resolution
  , dcsIterations :: !Int                              -- ^ Fine-level SOR iterations
  , dcsShowCurves :: !Bool                             -- ^ Overlay subtle curve guide strokes
  } deriving (Show, Eq)

defaultDiffusionCanvasSpec :: DiffusionCanvasSpec
defaultDiffusionCanvasSpec = DiffusionCanvasSpec
  { dcsBounds     = (-1.4, 1.4, -1.0, 1.0)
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
  , drsGrid      :: !(Int, Int)                       -- ^ (nU, nV) structured ribbon mesh
  , drsOpacity   :: !Double                           -- ^ Base translucency alpha in (0, 1]
  , drsFilaments :: !Int                              -- ^ Count of fine translucent silk streamlines
  }

--------------------------------------------------------------------------------
-- 2. Curve & Attribute Interpolation Helpers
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
          let u = if tCur > tPrev + 1.0e-12 then (t - tPrev) / (tCur - tPrev) else 0.0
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
          let u = if tCur > tPrev + 1.0e-12 then (t - tPrev) / (tCur - tPrev) else 0.0
          in max 0.0 (lerp sPrev sCur (clamp01 u))
      | otherwise = go tCur sCur xs

-- Balanced binary tree for O(log N) vertex color lookup
data IdxTree a = Leaf a | Node Int (IdxTree a) (IdxTree a)

buildTree :: [a] -> IdxTree a
buildTree xs = go (length xs) xs
  where
    go _ [x] = Leaf x
    go n ys  =
      let mid = n `div` 2
          (ls, rs) = splitAt mid ys
      in Node mid (go mid ls) (go (n - mid) rs)

lookupTree :: IdxTree a -> Int -> a
lookupTree (Leaf x) _ = x
lookupTree (Node mid l r) i
  | i < mid   = lookupTree l i
  | otherwise = lookupTree r (i - mid)

--------------------------------------------------------------------------------
-- 3. Fast Pure-Base 2D Poisson / Laplace SOR Solver (Orzan et al. 2008)
--------------------------------------------------------------------------------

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

initCanvasBuffers
  :: Int
  -> Ptr Int -> Ptr Double -> Ptr Double -> Ptr Double
  -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double
  -> Ptr Int -> Ptr Double -> IO ()
initCanvasBuffers nCells maskPtr rPtr gPtr bPtr wxR wyR wxG wyG wxB wyB bMask bVal = go 0
  where
    go !i
      | i >= nCells = pure ()
      | otherwise = do
          pokeElemOff maskPtr i (0 :: Int)
          pokeElemOff rPtr    i (0.98 :: Double)
          pokeElemOff gPtr    i (0.98 :: Double)
          pokeElemOff bPtr    i (0.99 :: Double)
          pokeElemOff wxR     i (0.0 :: Double)
          pokeElemOff wyR     i (0.0 :: Double)
          pokeElemOff wxG     i (0.0 :: Double)
          pokeElemOff wyG     i (0.0 :: Double)
          pokeElemOff wxB     i (0.0 :: Double)
          pokeElemOff wyB     i (0.0 :: Double)
          pokeElemOff bMask   i (0 :: Int)
          pokeElemOff bVal    i (0.0 :: Double)
          go (i + 1)

rasterDiffusionCurve
  :: (Double, Double, Double, Double) -> (Int, Int)
  -> Ptr Int -> Ptr Double -> Ptr Double -> Ptr Double
  -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double
  -> Ptr Int -> Ptr Double
  -> DiffusionCurve -> IO ()
rasterDiffusionCurve (xMin, xMax, yMin, yMax) (nx, ny) maskPtr rPtr gPtr bPtr wxR wyR wxG wyG wxB wyB bMask bVal dc =
  mapM_ rasterSeg segs
  where
    dx = (xMax - xMin) / fromIntegral (nx - 1)
    dy = (yMax - yMin) / fromIntegral (ny - 1)
    toIx x = round ((x - xMin) / dx) :: Int
    toIy y = round ((y - yMin) / dy) :: Int
    inB ix iy = ix >= 0 && ix < nx && iy >= 0 && iy < ny
    stampRgb ix iy (cr, cg, cb) =
      if inB ix iy then do
        let idx = iy * nx + ix
        pokeElemOff maskPtr idx (1 :: Int)
        pokeElemOff rPtr idx cr
        pokeElemOff gPtr idx cg
        pokeElemOff bPtr idx cb
      else pure ()
    stampGrad ix iy (dr, dg, db) nxN nyN =
      if inB ix iy then do
        let idx = iy * nx + ix
        pokeElemOff wxR idx (dr * nxN); pokeElemOff wyR idx (dr * nyN)
        pokeElemOff wxG idx (dg * nxN); pokeElemOff wyG idx (dg * nyN)
        pokeElemOff wxB idx (db * nxN); pokeElemOff wyB idx (db * nyN)
      else pure ()
    stampBlur ix iy sig =
      if inB ix iy then do
        let idx = iy * nx + ix
        pokeElemOff bMask idx (1 :: Int)
        pokeElemOff bVal idx sig
      else pure ()
    pts = dcPath dc
    segLens = zipWith (\(x0, y0) (x1, y1) ->
                sqrt ((x1 - x0)*(x1 - x0) + (y1 - y0)*(y1 - y0))) pts (drop 1 pts)
    cumLens = scanl (+) 0.0 segLens
    totLen  = max 1.0e-9 (last cumLens)
    segs    = zip3 pts (drop 1 pts) cumLens
    dOff    = 1.45 * min dx dy
    rasterSeg ((x0, y0), (x1, y1), s0) = do
      let slen = sqrt ((x1 - x0)*(x1 - x0) + (y1 - y0)*(y1 - y0))
      if slen < 1.0e-9 then pure () else do
        let nxN = -(y1 - y0) / slen
            nyN =  (x1 - x0) / slen
            nSub = max 1 (ceiling (slen / (0.42 * min dx dy)) :: Int)
            goSub !k
              | k > nSub = pure ()
              | otherwise = do
                  let f = fromIntegral k / fromIntegral nSub
                      px = lerp x0 x1 f; py = lerp y0 y1 f
                      t = clamp01 ((s0 + f * slen) / totLen)
                      cl@(lr, lg, lb) = evalColorStops (dcLeftColors dc) t
                      cr@(rr, rg, rb) = evalColorStops (dcRightColors dc) t
                      sig = evalBlurStops (dcBlur dc) t
                  stampRgb (toIx (px + dOff * nxN)) (toIy (py + dOff * nyN)) cl
                  stampRgb (toIx (px - dOff * nxN)) (toIy (py - dOff * nyN)) cr
                  stampGrad (toIx px) (toIy py) (lr - rr, lg - rg, lb - rb) nxN nyN
                  stampBlur (toIx px) (toIy py) (sig / min dx dy)
                  goSub (k + 1)
        goSub 0

buildDivergence :: Int -> Int -> Ptr Double -> Ptr Double -> Ptr Double -> IO ()
buildDivergence nx ny wx wy rhs = goY 0
  where
    goY !iy
      | iy >= ny = pure ()
      | otherwise = goX 0 >> goY (iy + 1)
      where
        goX !ix
          | ix >= nx = pure ()
          | otherwise = do
              let ixM = max 0 (ix - 1); ixP = min (nx - 1) (ix + 1)
                  iyM = max 0 (iy - 1); iyP = min (ny - 1) (iy + 1)
              wxP <- peekElemOff wx (iy * nx + ixP)
              wxM <- peekElemOff wx (iy * nx + ixM)
              wyP <- peekElemOff wy (iyP * nx + ix)
              wyM <- peekElemOff wy (iyM * nx + ix)
              pokeElemOff rhs (iy * nx + ix) (0.5 * ((wxP - wxM) + (wyP - wyM)))
              goX (ix + 1)

solveMaskedSOR :: Int -> Int -> Ptr Int -> Ptr Double -> Maybe (Ptr Double) -> Int -> IO ()
solveMaskedSOR nx ny mPtr uPtr mRhs nIt = loop 0
  where
    omega = 1.88 :: Double
    loop !it
      | it >= nIt = pure ()
      | otherwise = sweep 0 >> sweep 1 >> loop (it + 1)
    sweep !parity = goY 0
      where
        goY !iy
          | iy >= ny = pure ()
          | otherwise = goX ((iy + parity) `mod` 2) >> goY (iy + 1)
          where
            goX !ix
              | ix >= nx = pure ()
              | otherwise = do
                  let idx = iy * nx + ix
                  fixed <- peekElemOff mPtr idx
                  if fixed /= 0 then goX (ix + 2) else do
                    let ixM = max 0 (ix - 1); ixP = min (nx - 1) (ix + 1)
                        iyM = max 0 (iy - 1); iyP = min (ny - 1) (iy + 1)
                    uL <- peekElemOff uPtr (iy * nx + ixM)
                    uR <- peekElemOff uPtr (iy * nx + ixP)
                    uD <- peekElemOff uPtr (iyM * nx + ix)
                    uU <- peekElemOff uPtr (iyP * nx + ix)
                    rhsV <- case mRhs of
                      Nothing -> pure 0.0
                      Just rp -> peekElemOff rp idx
                    uOld <- peekElemOff uPtr idx
                    let !uTarget = 0.25 * (uL + uR + uD + uU - rhsV)
                        !uNew    = uOld + omega * (uTarget - uOld)
                    pokeElemOff uPtr idx uNew
                    goX (ix + 2)

applyVariableBlur
  :: Int -> Int
  -> Ptr Double -> Ptr Double -> Ptr Double -> Ptr Double
  -> Ptr Double -> Ptr Double -> Ptr Double -> IO ()
applyVariableBlur nx ny rPtr gPtr bPtr bVal outR outG outB = goY 0
  where
    goY !iy
      | iy >= ny = pure ()
      | otherwise = goX 0 >> goY (iy + 1)
      where
        goX !ix
          | ix >= nx = pure ()
          | otherwise = do
              let idx = iy * nx + ix
              sig <- peekElemOff bVal idx
              if sig < 0.35 then do
                cr <- peekElemOff rPtr idx; cg <- peekElemOff gPtr idx; cb <- peekElemOff bPtr idx
                pokeElemOff outR idx (clamp01 cr)
                pokeElemOff outG idx (clamp01 cg)
                pokeElemOff outB idx (clamp01 cb)
              else do
                let rad = min 6 (max 1 (ceiling (2.0 * sig) :: Int))
                    inv2s2 = 1.0 / (2.0 * sig * sig)
                    accumY !dyOff !sr !sg !sb !sw
                      | dyOff > rad = pure (sr, sg, sb, sw)
                      | otherwise = do
                          let sy = max 0 (min (ny - 1) (iy + dyOff))
                          (sr1, sg1, sb1, sw1) <- accumX (-rad) sy dyOff sr sg sb sw
                          accumY (dyOff + 1) sr1 sg1 sb1 sw1
                    accumX !dxOff !sy !dyOff !sr !sg !sb !sw
                      | dxOff > rad = pure (sr, sg, sb, sw)
                      | otherwise = do
                          let sx = max 0 (min (nx - 1) (ix + dxOff))
                              d2 = fromIntegral (dxOff*dxOff + dyOff*dyOff) :: Double
                              w  = exp (-d2 * inv2s2)
                              j  = sy * nx + sx
                          cr <- peekElemOff rPtr j; cg <- peekElemOff gPtr j; cb <- peekElemOff bPtr j
                          accumX (dxOff + 1) sy dyOff (sr + w*cr) (sg + w*cg) (sb + w*cb) (sw + w)
                (sr, sg, sb, sw) <- accumY (-rad) 0.0 0.0 0.0 0.0
                let invW = 1.0 / max 1.0e-12 sw
                pokeElemOff outR idx (clamp01 (sr * invW))
                pokeElemOff outG idx (clamp01 (sg * invW))
                pokeElemOff outB idx (clamp01 (sb * invW))
              goX (ix + 1)

-- | Solve 2D Diffusion Curves PDE on an @(nx, ny)@ grid:
--   1. Stamp left/right color sources at offset @+-d * N@ & gradient field @w = (cl - cr) N@
--   2. Solve Poisson equation @Delta I = div w@ via Red-Black SOR (zero external deps)
--   3. Solve blur diffusion @Delta B = 0@ & apply spatially varying Gaussian reblur
solveDiffusionCanvasGrid :: DiffusionCanvasSpec -> [DiffusionCurve] -> [RGB]
solveDiffusionCanvasGrid spec curves = unsafePerformIO $ do
  let bounds = dcsBounds spec
      (nx, ny) = dcsGrid spec
      nCells = nx * ny
      iters  = max 40 (dcsIterations spec)
  allocaArray nCells $ \maskPtr ->
    allocaArray nCells $ \rPtr -> allocaArray nCells $ \gPtr -> allocaArray nCells $ \bPtr ->
    allocaArray nCells $ \wxR -> allocaArray nCells $ \wyR ->
    allocaArray nCells $ \wxG -> allocaArray nCells $ \wyG ->
    allocaArray nCells $ \wxB -> allocaArray nCells $ \wyB ->
    allocaArray nCells $ \bMask -> allocaArray nCells $ \bVal -> do
      initCanvasBuffers nCells maskPtr rPtr gPtr bPtr wxR wyR wxG wyG wxB wyB bMask bVal
      mapM_ (rasterDiffusionCurve bounds (nx, ny) maskPtr rPtr gPtr bPtr wxR wyR wxG wyG wxB wyB bMask bVal) curves
      allocaArray nCells $ \rhsR -> allocaArray nCells $ \rhsG -> allocaArray nCells $ \rhsB -> do
        buildDivergence nx ny wxR wyR rhsR
        buildDivergence nx ny wxG wyG rhsG
        buildDivergence nx ny wxB wyB rhsB
        solveMaskedSOR nx ny maskPtr rPtr (Just rhsR) iters
        solveMaskedSOR nx ny maskPtr gPtr (Just rhsG) iters
        solveMaskedSOR nx ny maskPtr bPtr (Just rhsB) iters
        solveMaskedSOR nx ny bMask bVal Nothing (max 60 (iters `div` 2))
        allocaArray nCells $ \outR -> allocaArray nCells $ \outG -> allocaArray nCells $ \outB -> do
          applyVariableBlur nx ny rPtr gPtr bPtr bVal outR outG outB
          let collect !i !acc
                | i < 0     = pure acc
                | otherwise = do
                    cr <- peekElemOff outR i; cg <- peekElemOff outG i; cb <- peekElemOff outB i
                    collect (i - 1) ((cr, cg, cb) : acc)
          collect (nCells - 1) []

-- | Build a 3D flat-plane pure-vector Type 4 scene for Orzan Diffusion Curves.
buildDiffusionCanvasScene :: DiffusionCanvasSpec -> [DiffusionCurve] -> C.Draw C.Scene3D
buildDiffusionCanvasScene spec curves = do
  let (xMin, xMax, yMin, yMax) = dcsBounds spec
      (nx, ny) = dcsGrid spec
      dx = (xMax - xMin) / fromIntegral (nx - 1)
      dy = (yMax - yMin) / fromIntegral (ny - 1)
      cols = solveDiffusionCanvasGrid spec curves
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
      colTree = buildTree cols
      cornerCols = [ lookupTree colTree k | tri <- faces, k <- tri ]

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

--------------------------------------------------------------------------------
-- 4. Translucent PDE-Diffused Silk Ribbon (Folding Wave + Gossamer Streamlines)
--------------------------------------------------------------------------------

-- | Solve 2D Laplace PDE @Delta I = 0@ on the structured @(nU, nV)@ ribbon domain
-- with Dirichlet boundary colors on @v = 0@ (bottom curve) and @v = 1@ (top curve).
solveRibbonLaplace :: Int -> Int -> [ColorStop] -> [ColorStop] -> [RGB]
solveRibbonLaplace nU nV botStops topStops = unsafePerformIO $ do
  let nCells = nU * nV
  allocaArray nCells $ \rPtr ->
    allocaArray nCells $ \gPtr ->
    allocaArray nCells $ \bPtr -> do
      -- Initialize with linear interpolation between bottom and top curves
      let initRow !iv
            | iv >= nV = pure ()
            | otherwise = goU 0 >> initRow (iv + 1)
            where
              v = fromIntegral iv / fromIntegral (nV - 1)
              goU !iu
                | iu >= nU = pure ()
                | otherwise = do
                    let u = fromIntegral iu / fromIntegral (nU - 1)
                        cB = evalColorStops botStops u
                        cT = evalColorStops topStops u
                        (cr, cg, cb) = lerpRgb cB cT v
                        idx = iv * nU + iu
                    pokeElemOff rPtr idx cr
                    pokeElemOff gPtr idx cg
                    pokeElemOff bPtr idx cb
                    goU (iu + 1)
      initRow 0

      -- 80 sweeps of Red-Black SOR on interior rows (1 .. nV - 2) for true harmonic diffusion
      let solveCh :: Ptr Double -> IO ()
          solveCh ptr = loop (0 :: Int)
            where
              omega = 1.78 :: Double
              loop !it
                | it >= 80 = pure ()
                | otherwise = sweep 0 >> sweep 1 >> loop (it + 1)
              sweep !par = goV 1
                where
                  goV !iv
                    | iv >= nV - 1 = pure ()
                    | otherwise = goU ((iv + par) `mod` 2) >> goV (iv + 1)
                    where
                      goU !iu
                        | iu >= nU = pure ()
                        | otherwise = do
                            let iuM = max 0 (iu - 1)
                                iuP = min (nU - 1) (iu + 1)
                                idx = iv * nU + iu
                            uL <- peekElemOff ptr (iv * nU + iuM)
                            uR <- peekElemOff ptr (iv * nU + iuP)
                            uD <- peekElemOff ptr ((iv - 1) * nU + iu)
                            uU <- peekElemOff ptr ((iv + 1) * nU + iu)
                            u0 <- peekElemOff ptr idx
                            pokeElemOff ptr idx (u0 + omega * (0.25 * (uL + uR + uD + uU) - u0))
                            goU (iu + 2)
      solveCh rPtr
      solveCh gPtr
      solveCh bPtr

      let collect !i !acc
            | i < 0     = pure acc
            | otherwise = do
                cr <- peekElemOff rPtr i
                cg <- peekElemOff gPtr i
                cb <- peekElemOff bPtr i
                collect (i - 1) ((clamp01 cr, clamp01 cg, clamp01 cb) : acc)
      collect (nCells - 1) []

-- | Build a translucent folding PDE-diffused silk ribbon scene with caustic edge
-- concentration and gossamer translucent streamlines.
buildDiffusionRibbonScene :: DiffusionRibbonSpec -> C.Draw C.Scene3D
buildDiffusionRibbonScene spec = do
  let (nU, nV) = drsGrid spec
      baseCols = solveRibbonLaplace nU nV (drsBotColors spec) (drsTopColors spec)
      colTree  = buildTree baseCols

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
            cHarm     = lookupTree colTree (iv * nU + iu)
            cSilk     = lerpRgb (0.985, 0.985, 0.992) cHarm satMix
        in ((x, y, z), cSilk)

      ptsAndCols = [ evalPt iu iv | iv <- [0 .. nV - 1], iu <- [0 .. nU - 1] ]
      verts = map fst ptsAndCols
      cols  = map snd ptsAndCols
      idx iu iv = iv * nU + iu
      vPosTree = buildTree verts
      orientTri [a, b, c] =
        let (x0, y0, z0) = lookupTree vPosTree a
            (x1, y1, z1) = lookupTree vPosTree b
            (x2, y2, z2) = lookupTree vPosTree c
            ux = x1 - x0; uy = y1 - y0; uz = z1 - z0
            vx = x2 - x0; vy = y2 - y0; vz = z2 - z0
            cx = uy * vz - uz * vy
            cy = uz * vx - ux * vz
            cz = ux * vy - uy * vx
        in if (cx * cx + cy * cy + cz * cz) <= 1.0e-12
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
      vColTree = buildTree cols
      cornerCols = [ lookupTree vColTree k | tri <- faces, k <- tri ]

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
                  mkChunk cIdx =
                    let u0 = cIdx * chunkU
                        u1 = min (nU - 1) (u0 + chunkU)
                        uMid = (u0 + u1) `div` 2
                        (cr, cg, cb) = lookupTree colTree (iv * nU + uMid)
                        isEdge = kf == 0 || kf == nFil - 1
                        lw     = if isEdge then 0.48 else 0.18
                        al     = if isEdge then 0.48 else 0.17
                        st     = strokeOf (rgba cr cg cb al) lw
                        pts    = [ let (p, _) = evalPt iu iv
                                       (px, py, pz) = p
                                   in (px, py, pz + 0.002)
                                 | iu <- [u0 .. u1] ]
                    in if u1 > u0 then labCurveNode (C.Curve3D pts []) st Nothing else mempty
              in mconcat [ mkChunk cIdx | cIdx <- [0 .. nChunks] ]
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
-- 6. Mode 3: Pure-Stroke PDE Vortex-Flow Silk Veil (Delta psi = -omega + RK4)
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

evalVorticity :: [VortexSpec] -> Double -> Double -> Double
evalVorticity vs x y = go vs 0.0
  where
    go [] !acc = acc
    go (VortexSpec (cx, cy) amp sig : rest) !acc =
      let dx = x - cx
          dy = y - cy
          s2 = max 1.0e-6 (2.0 * sig * sig)
      in go rest (acc + amp * exp (-(dx * dx + dy * dy) / s2))

solveStreamfunctionGrid
  :: (Double, Double, Double, Double)
  -> (Int, Int)
  -> Int
  -> [VortexSpec]
  -> IdxTree Double
solveStreamfunctionGrid (dX0, dX1, dY0, dY1) (nxIn, nyIn) nIters vortices = unsafePerformIO $ do
  let nx = max 16 nxIn
      ny = max 16 nyIn
      n  = nx * ny
      hx = (dX1 - dX0) / fromIntegral (nx - 1)
      hy = (dY1 - dY0) / fromIntegral (ny - 1)
      invHx2 = 1.0 / (hx * hx)
      invHy2 = 1.0 / (hy * hy)
      denom  = 2.0 * (invHx2 + invHy2)
  allocaArray n $ \psiPtr ->
    allocaArray n $ \rhsPtr -> do
      let initGrid !iy
            | iy >= ny  = pure ()
            | otherwise = goX 0 >> initGrid (iy + 1)
            where
              y = dY0 + fromIntegral iy * hy
              goX !ix
                | ix >= nx  = pure ()
                | otherwise = do
                    let x   = dX0 + fromIntegral ix * hx
                        idx = iy * nx + ix
                    pokeElemOff psiPtr idx (0.0 :: Double)
                    pokeElemOff rhsPtr idx (evalVorticity vortices x y)
                    goX (ix + 1)
      initGrid 0

      let sor :: Ptr Double -> Ptr Double -> IO ()
          sor p r = loop (0 :: Int)
            where
              wSor = 1.84 :: Double
              maxIt = max 20 nIters
              loop !it
                | it >= maxIt = pure ()
                | otherwise   = sweep 0 >> sweep 1 >> loop (it + 1)
              sweep !par = goY 1
                where
                  goY !iy
                    | iy >= ny - 1 = pure ()
                    | otherwise    = goX (1 + ((iy + par) `mod` 2)) >> goY (iy + 1)
                    where
                      goX !ix
                        | ix >= nx - 1 = pure ()
                        | otherwise    = do
                            let idx = iy * nx + ix
                            pL <- peekElemOff p (idx - 1)
                            pR <- peekElemOff p (idx + 1)
                            pD <- peekElemOff p (idx - nx)
                            pU <- peekElemOff p (idx + nx)
                            om <- peekElemOff r idx
                            p0 <- peekElemOff p idx
                            let target = ((pL + pR) * invHx2 + (pD + pU) * invHy2 + om) / denom
                            pokeElemOff p idx (p0 + wSor * (target - p0))
                            goX (ix + 2)
      sor psiPtr rhsPtr

      let collect !i !acc
            | i < 0     = pure acc
            | otherwise = do
                v <- peekElemOff psiPtr i
                collect (i - 1) (v : acc)
      vals <- collect (n - 1) []
      pure (buildTree vals)

sampleScalarGrid
  :: (Double, Double, Double, Double)
  -> (Int, Int)
  -> IdxTree Double
  -> Double -> Double -> Double
sampleScalarGrid (dX0, dX1, dY0, dY1) (nx, ny) tree x y =
  let fx  = (x - dX0) / max 1.0e-9 (dX1 - dX0) * fromIntegral (nx - 1)
      fy  = (y - dY0) / max 1.0e-9 (dY1 - dY0) * fromIntegral (ny - 1)
      ix0 = max 0 (min (nx - 2) (floor fx))
      iy0 = max 0 (min (ny - 2) (floor fy))
      tx  = clamp01 (fx - fromIntegral ix0)
      ty  = clamp01 (fy - fromIntegral iy0)
      at ix iy = lookupTree tree (iy * nx + ix)
      v00 = at ix0 iy0
      v10 = at (ix0 + 1) iy0
      v01 = at ix0 (iy0 + 1)
      v11 = at (ix0 + 1) (iy0 + 1)
  in lerp (lerp v00 v10 tx) (lerp v01 v11 tx) ty
{-# INLINE sampleScalarGrid #-}

sampleRgbGrid
  :: (Double, Double, Double, Double)
  -> (Int, Int)
  -> IdxTree RGB
  -> Double -> Double -> RGB
sampleRgbGrid (dX0, dX1, dY0, dY1) (nx, ny) tree x y =
  let fx  = (x - dX0) / max 1.0e-9 (dX1 - dX0) * fromIntegral (nx - 1)
      fy  = (y - dY0) / max 1.0e-9 (dY1 - dY0) * fromIntegral (ny - 1)
      ix0 = max 0 (min (nx - 2) (floor fx))
      iy0 = max 0 (min (ny - 2) (floor fy))
      tx  = clamp01 (fx - fromIntegral ix0)
      ty  = clamp01 (fy - fromIntegral iy0)
      at ix iy = lookupTree tree (iy * nx + ix)
      c00 = at ix0 iy0
      c10 = at (ix0 + 1) iy0
      c01 = at ix0 (iy0 + 1)
      c11 = at (ix0 + 1) (iy0 + 1)
  in lerpRgb (lerpRgb c00 c10 tx) (lerpRgb c01 c11 tx) ty
{-# INLINE sampleRgbGrid #-}

-- | Build pure-vector 2D stroke overlay nodes for a PDE Vortex-Flow Silk Veil
-- mapped into the target rectangle @(artX0, artY0, artW, artH)@.
buildFlowVeilNodes :: (Double, Double, Double, Double) -> FlowVeilSpec -> [C.OverlayNode]
buildFlowVeilNodes (artX0, artY0, artW, artH) spec =
  let (xMin, xMax, yMin, yMax) = fvsBounds spec
      spanX = max 1.0e-6 (xMax - xMin)
      spanY = max 1.0e-6 (yMax - yMin)
      -- Pad Poisson PDE domain by 25% on all sides so boundary conditions stay off-stage
      dom   = (xMin - 0.25 * spanX, xMax + 0.25 * spanX, yMin - 0.25 * spanY, yMax + 0.25 * spanY)
      (nxIn, nyIn) = fvsGrid spec
      gridSz = (max 16 nxIn, max 16 nyIn)
      psiTree = solveStreamfunctionGrid dom gridSz (fvsSorIters spec) (fvsVortices spec)
      (driftX, driftY) = fvsDrift spec
      eps = 0.008 * min spanX spanY

      vel (x, y) =
        let dPsiDx = (sampleScalarGrid dom gridSz psiTree (x + eps) y
                    - sampleScalarGrid dom gridSz psiTree (x - eps) y) / (2.0 * eps)
            dPsiDy = (sampleScalarGrid dom gridSz psiTree x (y + eps)
                    - sampleScalarGrid dom gridSz psiTree x (y - eps)) / (2.0 * eps)
        in (dPsiDy + driftX, -dPsiDx + driftY)

      dt = fvsDt spec
      rk4 (x, y) =
        let (vx1, vy1) = vel (x, y)
            (vx2, vy2) = vel (x + 0.5 * dt * vx1, y + 0.5 * dt * vy1)
            (vx3, vy3) = vel (x + 0.5 * dt * vx2, y + 0.5 * dt * vy2)
            (vx4, vy4) = vel (x + dt * vx3,       y + dt * vy3)
        in ( x + (dt / 6.0) * (vx1 + 2.0 * vx2 + 2.0 * vx3 + vx4)
           , y + (dt / 6.0) * (vy1 + 2.0 * vy2 + 2.0 * vy3 + vy4)
           )

      nSteps = max 1 (fvsSteps spec)
      advect pts0 = go 0 pts0 []
        where
          go !k cur acc
            | k >= nSteps = reverse acc
            | otherwise   = go (k + 1) (map rk4 cur) (cur : acc)

      -- Optional Laplace/Poisson PDE color field lookup; falls back to spatial ColorStops
      sampleColor = case fvsColorField spec of
        Just (cSpec, curves) ->
          let cTree = buildTree (solveDiffusionCanvasGrid cSpec curves)
              cBounds = dcsBounds cSpec
              (cnx, cny) = dcsGrid cSpec
          in \(x, y) -> sampleRgbGrid cBounds (max 16 cnx, max 16 cny) cTree x y
        Nothing ->
          let stops = fvsColorStops spec
          in \(x, y) ->
               let nx = (x - xMin) / spanX
                   ny = (y - yMin) / spanY
               in evalColorStops stops (nx * 0.94 + (1.0 - ny) * 0.08 - 0.02)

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
            let pMid = (0.5 * (fst p0 + fst p1), 0.5 * (snd p0 + snd p1))
                (cr, cg, cb) = sampleColor pMid
                cmds = [C.MoveTo (toArt p0), C.LineTo (toArt p1)]
                st   = strokeOf (rgba cr cg cb al) lw
            in [C.OverlayPath (C.Path2DItem cmds Nothing C.FillNonZero (Just st))]
          go _ = []

      lwBase = max 0.05 (fvsStrokeWidthPt spec)
      alBase = clamp01 (fvsBaseAlpha spec)
      emitFil slices =
        let n = length slices
            mk (k, pts) =
              let isRim = k == 0 || k == n - 1
                  al = if isRim then min 0.42 (alBase * 2.1) else alBase
                  w  = if isRim then lwBase * 1.15 else lwBase
              in emitCurve w al pts
        in concatMap mk (zip [0 :: Int ..] slices)
  in concatMap (emitFil . advect) (fvsFilaments spec)

-- | Render a standalone pure-stroke PDE Vortex-Flow Silk Veil into a 2D Box.
renderFlowVeil :: C.Viewport -> FlowVeilSpec -> C.Draw C.Box2D
renderFlowVeil vp@(C.Viewport vwPt vhPt) spec = do
  let rect x y w h =
        [ C.MoveTo (x, y), C.LineTo (x + w, y), C.LineTo (x + w, y + h), C.LineTo (x, y + h), C.ClosePath ]
      artBg = C.OverlayPath (C.Path2DItem (rect 0.0 0.0 vwPt vhPt) (Just (rgb 1.0 1.0 1.0)) C.FillNonZero Nothing)
      veils = buildFlowVeilNodes (0.0, 0.0, vwPt, vhPt) spec
      ov    = labOverlayFromNodes (artBg : veils)
      cam   = C.CameraSpec (0.0, 0.0, 5.0) (0.0, 0.0, 0.0) 35.0 Nothing Nothing Nothing
      lit   = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren   = labDefaultRender { C.bgColor = Just (rgb 1.0 1.0 1.0) }
      vw    = C.ViewSpec cam lit ren Nothing
  C.renderScene vw vp (labOverlayNode ov)
