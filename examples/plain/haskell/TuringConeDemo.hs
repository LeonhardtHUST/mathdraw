-- TuringConeDemo.hs
-- Pure Haskell2010 Gray-Scott Reaction-Diffusion (Turing Patterns) side-by-side showcase:
--   * Left panel:  2D planar Gray-Scott labyrinth pattern reconstructed via Marching Squares
--                  loop stitching into pure vector closed regions (FillEvenOdd) + crisp contours
--   * Right panel: Exact same pure-vector Asset2D mapped seamlessly onto a 3D cone using
--                  MathDraw's native `wrapOnto` surface decal primitive
module Main (main, renderPreview) where

import Data.Array.Unboxed (UArray, (!), listArray)
import Data.List (foldl')
import qualified Data.Map.Strict as M
import DemoText
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Layout, Fonts & Overlay Helpers
--------------------------------------------------------------------------------

leftW, rightW, panelH :: Double
leftW  = 310.0
rightW = 340.0
panelH = 350.0

rectCmds :: Double -> Double -> Double -> Double -> [PathCmd]
rectCmds x y w h =
  [ MoveTo (x, y), LineTo (x + w, y), LineTo (x + w, y + h), LineTo (x, y + h), ClosePath ]

--------------------------------------------------------------------------------
-- 2. Pure Haskell Gray-Scott Reaction-Diffusion Solver (Coral / Labyrinth Regime)
--------------------------------------------------------------------------------

gsN :: Int
gsN = 124

-- Deterministic LCG for reproducible organic Turing seeds
lcgNext :: Int -> Int
lcgNext s = (1103515245 * s + 12345) `mod` 2147483648

initSeeds :: [(Int, Int, Int)]
initSeeds = go (48 :: Int) 42193 []
  where
    go 0 _ acc = acc
    go k s acc =
      let s1 = lcgNext s
          s2 = lcgNext s1
          s3 = lcgNext s2
          cx = (s1 `div` 65536) `mod` gsN
          cy = (s2 `div` 65536) `mod` gsN
          r  = 2 + ((s3 `div` 65536) `mod` 3)
      in go (k - 1) s3 ((cx, cy, r) : acc)

-- Run Gray-Scott PDE:
--   du/dt = Du * lap(u) - u*v^2 + F*(1 - u)
--   dv/dt = Dv * lap(v) + u*v^2 - (F + k)*v
-- Classic labyrinth/coral parameters: Du = 0.16, Dv = 0.08, F = 0.037, k = 0.060
solveGrayScott :: Int -> UArray Int Double
solveGrayScott nSteps = snd (go nSteps u0 v0)
  where
    n  = gsN
    n2 = n * n
    du = 0.16 :: Double
    dv = 0.08 :: Double
    fRate = 0.037 :: Double
    kRate = 0.060 :: Double

    inSeed x y = any (\(cx, cy, r) ->
      let dx = min (abs (x - cx)) (n - abs (x - cx))
          dy = min (abs (y - cy)) (n - abs (y - cy))
      in dx * dx + dy * dy <= r * r
      ) initSeeds

    u0 :: UArray Int Double
    u0 = listArray (0, n2 - 1)
      [ if inSeed x y then 0.50 else 1.00 | y <- [0 .. n - 1], x <- [0 .. n - 1] ]

    v0 :: UArray Int Double
    v0 = listArray (0, n2 - 1)
      [ if inSeed x y then 0.25 else 0.00 | y <- [0 .. n - 1], x <- [0 .. n - 1] ]

    step :: UArray Int Double -> UArray Int Double -> (UArray Int Double, UArray Int Double)
    step u v =
      let at arr x y = arr ! (((y `mod` n) * n) + (x `mod` n))
          lap arr x y =
            0.20 * (at arr (x - 1) y + at arr (x + 1) y + at arr x (y - 1) + at arr x (y + 1))
            + 0.05 * (at arr (x - 1) (y - 1) + at arr (x + 1) (y - 1)
                    + at arr (x - 1) (y + 1) + at arr (x + 1) (y + 1))
            - at arr x y
          u' = listArray (0, n2 - 1)
            [ let ui  = u ! idx
                  vi  = v ! idx
                  uvv = ui * vi * vi
                  val = ui + (du * lap u x y - uvv + fRate * (1.0 - ui))
              in max 0.0 (min 1.0 val)
            | y <- [0 .. n - 1], x <- [0 .. n - 1], let idx = y * n + x ]
          v' = listArray (0, n2 - 1)
            [ let ui  = u ! idx
                  vi  = v ! idx
                  uvv = ui * vi * vi
                  val = vi + (dv * lap v x y + uvv - (fRate + kRate) * vi)
              in max 0.0 (min 1.0 val)
            | y <- [0 .. n - 1], x <- [0 .. n - 1], let idx = y * n + x ]
      in (u', v')

    go 0 u v = (u, v)
    go s u v =
      let (u1, v1) = step u v
      in u1 `seq` v1 `seq` go (s - 1) u1 v1

--------------------------------------------------------------------------------
-- 3. Marching Squares Contour Extraction & Closed Vector Loop Reconstruction
--------------------------------------------------------------------------------

-- Quantized vertex key for exact segment-to-loop stitching
type QPt = (Int, Int)

quantPt :: Pt2 -> QPt
quantPt (x, y) = (round (x * 10000.0), round (y * 10000.0))

-- Extract closed vector loops at isoVal from the 2D field (padded with a 0.0 border
-- so every region V >= isoVal forms guaranteed closed loops for FillEvenOdd).
extractClosedLoops :: UArray Int Double -> Double -> Double -> [[Pt2]]
extractClosedLoops field isoVal boxSize = stitchSegments rawSegs
  where
    n   = gsN
    padN = n + 2
    val x y
      | x <= 0 || y <= 0 || x >= padN - 1 || y >= padN - 1 = 0.0
      | otherwise = field ! ((y - 1) * n + (x - 1))

    toCoord :: Double -> Double
    toCoord g = (g / fromIntegral (padN - 1)) * boxSize

    interp :: Double -> Double -> Double
    interp a b =
      let denom = b - a
      in if abs denom < 1.0e-12 then 0.5 else max 0.0 (min 1.0 ((isoVal - a) / denom))

    -- Oriented Marching Squares segments (keeps interior V >= isoVal on the left)
    cellSegs x y =
      let v0 = val x       y        -- bottom-left
          v1 = val (x + 1) y        -- bottom-right
          v2 = val (x + 1) (y + 1)  -- top-right
          v3 = val x       (y + 1)  -- top-left
          b0 = if v0 >= isoVal then 1 else 0 :: Int
          b1 = if v1 >= isoVal then 2 else 0
          b2 = if v2 >= isoVal then 4 else 0
          b3 = if v3 >= isoVal then 8 else 0
          code = b0 + b1 + b2 + b3
          fx = fromIntegral x :: Double
          fy = fromIntegral y :: Double
          eBot = (toCoord (fx + interp v0 v1), toCoord fy)
          eRgt = (toCoord (fx + 1.0),          toCoord (fy + interp v1 v2))
          eTop = (toCoord (fx + interp v3 v2), toCoord (fy + 1.0))
          eLft = (toCoord fx,                  toCoord (fy + interp v0 v3))
          midV = 0.25 * (v0 + v1 + v2 + v3)
      in case code of
           0  -> []
           15 -> []
           1  -> [(eLft, eBot)]
           2  -> [(eBot, eRgt)]
           3  -> [(eLft, eRgt)]
           4  -> [(eRgt, eTop)]
           5  -> if midV >= isoVal then [(eLft, eTop), (eRgt, eBot)] else [(eLft, eBot), (eRgt, eTop)]
           6  -> [(eBot, eTop)]
           7  -> [(eLft, eTop)]
           8  -> [(eTop, eLft)]
           9  -> [(eTop, eBot)]
           10 -> if midV >= isoVal then [(eBot, eLft), (eTop, eRgt)] else [(eBot, eRgt), (eTop, eLft)]
           11 -> [(eTop, eRgt)]
           12 -> [(eRgt, eLft)]
           13 -> [(eRgt, eBot)]
           14 -> [(eBot, eLft)]
           _  -> []

    rawSegs = concat [ cellSegs x y | y <- [0 .. padN - 2], x <- [0 .. padN - 2] ]

    -- Stitch directed segments into closed loops via O(N log N) map
    stitchSegments segs =
      let adj0 = foldl' (\m (a, b) -> M.insert (quantPt a) (a, b) m) M.empty segs
          go m acc
            | M.null m = acc
            | otherwise =
                let ((k0, (p0, p1)), m1) = M.deleteFindMin m
                    (loop, m2) = traceLoop k0 p0 p1 m1 [p0]
                in go m2 (if length loop >= 3 then loop : acc else acc)
          traceLoop startK _ curP m acc =
            let ck = quantPt curP
            in if ck == startK
                 then (reverse acc, m)
                 else case M.lookup ck m of
                        Nothing -> (reverse (curP : acc), m)
                        Just (_, nextP) -> traceLoop startK curP nextP (M.delete ck m) (curP : acc)
      in go adj0 []

-- One pass of Chaikin-like corner smoothing on closed loops (keeps pure vector curves organic)
smoothLoop :: [Pt2] -> [Pt2]
smoothLoop pts
  | length pts < 4 = pts
  | otherwise =
      let n = length pts
          pAt i = pts !! (i `mod` n)
      in [ let (x0, y0) = pAt (i - 1)
               (x1, y1) = pAt i
               (x2, y2) = pAt (i + 1)
           in (0.20 * x0 + 0.60 * x1 + 0.20 * x2, 0.20 * y0 + 0.60 * y1 + 0.20 * y2)
         | i <- [0 .. n - 1] ]

loopsToCmds :: [[Pt2]] -> [PathCmd]
loopsToCmds = concatMap oneLoop
  where
    oneLoop []       = []
    oneLoop (p : ps) = MoveTo p : map LineTo ps ++ [ClosePath]

-- Build the reusable pure-vector Turing Pattern Asset2D (240x240 pt)
buildTuringAsset :: Draw Asset2D
buildTuringAsset = do
  let field  = solveGrayScott 2600
      boxSz  = 240.0
      loops  = map smoothLoop (extractClosedLoops field 0.235 boxSz)
      cmds   = loopsToCmds loops
      fillC  = rgb 0.20 0.64 0.86
      edgeC  = rgb 0.08 0.40 0.64
      -- Transparent-background compound Path2DItem (FillEvenOdd punches out inner holes)
      -- so when wrapped onto the 3D cone, the cone's 3D Gouraud shading shines through!
      patItem = Path2DItem cmds (Just fillC) FillEvenOdd (Just (strokeSolid edgeC 0.42))
  assetPath [patItem]

--------------------------------------------------------------------------------
-- 4. Left Panel (2D Planar Pure-Vector Turing Pattern)
--------------------------------------------------------------------------------

buildPlanarPanel :: Fonts -> Asset2D -> Draw Box2D
buildPlanarPanel fonts turingAsset = do
  let inkTitle = rgb  0.10 0.16 0.24
      inkSub   = rgb  0.34 0.42 0.52
      inkFrame = rgba 0.66 0.74 0.82 0.78
      stFrame  = strokeSolid inkFrame 0.75
      stBox    = strokeSolid (rgba 0.18 0.48 0.68 0.65) 0.90

      outerBorder = pathItem (rectCmds 10.0 10.0 (leftW - 20.0) (panelH - 20.0)) Nothing (Just stFrame)
      artSz = 236.0
      artX  = 0.5 * (leftW - artSz)
      artY  = 44.0
      artBg     = pathItem (rectCmds artX artY artSz artSz) (Just (rgb 0.972 0.988 0.996)) Nothing
      artBorder = pathItem (rectCmds artX artY artSz artSz) Nothing (Just stBox)
      artStamp  = OverlayStamp (StampedAsset2D artX artY artSz artSz turingAsset Nothing)

  tEn <- stampSpec (specLatn fonts 11.4) 20.0 (panelH - 29.0) inkTitle "GRAY-SCOTT TURING PATTERN"
  tCn <- stampSpec (specHan fonts 8.5) 20.0 (panelH - 43.0) inkSub
           "反应扩散系统  |  平面纯矢量等值区域"
  tFt <- stampSpec (specLatn fonts 6.8) 20.0 21.0 inkSub
           "Du = 0.16, Dv = 0.08, F = 0.037, k = 0.060  |  MARCHING SQUARES"

  let ov  = overlayFromNodes [OverlayPath outerBorder, OverlayPath artBg, artStamp, OverlayPath artBorder, tEn, tCn, tFt]
      ren = defaultRender { bgColor = Just (rgb 0.988 0.992 0.996) }
      tun = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      vw  = defaultView { viewRender = ren, viewTuning = Just tun }
  renderScene vw (Viewport leftW panelH) (overlayNode ov)

--------------------------------------------------------------------------------
-- 5. Right Panel (3D Cone Mapped via Native `wrapOnto`)
--------------------------------------------------------------------------------

-- Full sharp-apex cone parametric surface: u in [-pi, pi], v in [0.0, 1.0]
coneSurface :: Dual -> Dual -> (Dual, Dual, Dual)
coneSurface u v =
  let r = constD 1.44 * (constD 1.0 - v)
      z = constD (-1.28) + constD 2.76 * v
  in (r * cos u, r * sin u, z)

buildConePanel :: Fonts -> Asset2D -> Draw Box2D
buildConePanel fonts turingAsset = do
  coneMesh <- sampleSurface coneSurface (-pi, pi) (0.0, 1.0) (72, 36) (True, False)

  -- Wrap the EXACT same pure-vector Turing Asset2D seamlessly around the cone!
  wrappedTuring <- wrapOnto
    coneMesh
    (UVRect (-pi) pi 0.01 0.985)
    (WrapSpec 0.014 0.035)
    defaultWrapStyle
    (WrapAsset turingAsset)

  let inkTitle = rgb  0.10 0.16 0.24
      inkSub   = rgb  0.34 0.42 0.52
      inkFrame = rgba 0.66 0.74 0.82 0.78
      stFrame  = strokeSolid inkFrame 0.75
      border   = pathItem (rectCmds 10.0 10.0 (rightW - 20.0) (panelH - 20.0)) Nothing (Just stFrame)

  tEn <- stampSpec (specLatn fonts 11.4) 20.0 (panelH - 29.0) inkTitle "3D CONICAL PROJECTION"
  tCn <- stampSpec (specHan fonts 8.5) 20.0 (panelH - 43.0) inkSub
           "三维圆锥面映射  |  wrapOnto 纯矢量贴图"
  tFt <- stampSpec (specLatn fonts 6.8) 20.0 21.0 inkSub
           "NATIVE wrapOnto UV DECAL  |  SEAMLESS 2*PI CONICAL WRAP"

  let ov = overlayFromNodes [OverlayPath border, tEn, tCn, tFt]

      coneMat = defaultMaterial
        { matBaseColor      = rgb 0.90 0.94 0.98
        , matBackColor      = Just (rgb 0.78 0.84 0.90)
        , matSpecular       = 0.24
        , matShininess      = 32.0
        , matCreaseAngleDeg = 40.0
        , matShading        = Gouraud
        }
      coneSil = SilhouetteSpec
        { visibleOutline = Just (strokeSolid (rgba 0.10 0.34 0.52 0.72) 0.70)
        , hiddenOutline  = Nothing
        }
      cam = defaultCamera
        { camEye    = (0.0, -7.25, 2.55)
        , camTarget = (0.0, 0.0, 0.12)
        , camFovDeg = 35.0
        }
      lit = LightingSpec (-0.52, -0.52, 0.68) 0.34 0.66
      ren = defaultRender { bgColor = Just (rgb 0.984 0.989 0.995) }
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
        [ meshNode coneMesh coneMat coneSil
        , wrappedNode wrappedTuring
        , overlayNode ov
        ]
  renderScene vw (Viewport rightW panelH) scene

--------------------------------------------------------------------------------
-- 6. Side-by-Side Diptych Page Assembly
--------------------------------------------------------------------------------

buildScene :: Fonts -> Draw Box2D
buildScene fonts = do
  turingAsset <- buildTuringAsset
  pLeft       <- buildPlanarPanel fonts turingAsset
  pRight      <- buildConePanel fonts turingAsset
  pure (grid2D 14.0 14.0 [[pLeft, pRight]])

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  fonts <- loadFonts
  runMathDrawDefault (buildScene fonts >>= pdf "review/turing_pattern_cone.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
