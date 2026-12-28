-- | Five-panel classical manifold & topology textbook poster powered by
--   MathDraw.Lab.Manifold (deterministic seeded C-infinity blobs, Dual-number
--   curvature & tangent frames, path homotopies, fiber bundles, and map arrows).
module ManifoldShowcase
  ( figure
  ) where

import qualified MathDraw.Core as C
import MathDraw.Core.Dual (constD)
import MathDraw.Lab
import System.Directory (doesFileExist)
import System.IO.Unsafe (unsafePerformIO)
import Text.Printf (printf)

cardW, fullW, gapPt, bannerH, hdrH, ftrH :: Double
cardW   = 390.0
gapPt   = 14.0
fullW   = 2.0 * cardW + gapPt
bannerH = 54.0
hdrH    = 34.0
ftrH    = 26.0

-- ============================================================================
-- Typography & Pure-Vector Card Chrome
-- ============================================================================

firstExisting :: [FilePath] -> FilePath -> FilePath
firstExisting cands fallback = unsafePerformIO (go cands)
  where
    go [] = pure fallback
    go (p : ps) = do
      ok <- doesFileExist p
      if ok then pure p else go ps

fontSansBold, fontSansReg, fontMono :: C.FontSpec
fontSansBold = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusSans-Bold.otf"
  , "/usr/share/fonts/noto/NotoSans-Bold.ttf"
  ]
fontSansReg = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusSans-Regular.otf"
  , "/usr/share/fonts/noto/NotoSans-Regular.ttf"
  ]
fontMono = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusMonoPS-Regular.otf"
  , "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
  ]

fontSpecFrom :: [FilePath] -> C.FontSpec
fontSpecFrom cands =
  let p = firstExisting cands ""
  in if null p then C.FontSpec C.BundledFont 0 [] else C.FontSpec (C.FontFile p) 0 []

textSpec :: C.FontSpec -> Double -> C.TextSpec
textSpec f sz = C.TextSpec f (C.ShapingSpec [] (Just "en") (Just "Latn") (Just C.LeftToRight)) sz

stampText :: C.FontSpec -> Double -> Double -> Double -> C.Color -> String -> C.Draw C.OverlayNode
stampText f x y sz col txt = do
  run <- C.shapeText (textSpec f sz) txt
  a   <- C.assetGlyphRun col run
  let (aw, ah) = C.assetSizePt a
  pure (C.OverlayStamp (C.StampedAsset2D x y aw ah a (Just col)))

rectCmds :: Double -> Double -> Double -> Double -> [C.PathCmd]
rectCmds x y w h =
  [ C.MoveTo (x, y), C.LineTo (x + w, y), C.LineTo (x + w, y + h), C.LineTo (x, y + h), C.ClosePath ]

renderOverlayBox :: Double -> Double -> C.Color -> [C.OverlayNode] -> Figure
renderOverlayBox w h bg nodes = do
  let ov  = C.Overlay2DLayer Nothing C.FillNonZero 1.0 nodes
      cam = C.CameraSpec (0.0, -1.0e-5, 10.0) (0.0, 0.0, 0.0) 20.0 Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just bg) Nothing
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw (C.Viewport w h) (mempty { C.sceneOverlays2d = [ov] })

buildMasthead :: Figure
buildMasthead = do
  let navy = rgb 0.08 0.12 0.20
      gold = rgb 0.84 0.62 0.22
      wht  = rgb 0.97 0.98 0.99
      sub  = rgb 0.74 0.80 0.88
      bar  = C.Path2DItem (rectCmds 0.0 0.0 fullW 2.5) (Just gold) C.FillNonZero Nothing
  t1 <- stampText fontSansBold 18.0 29.0 15.0 wht
          "MANIFOLDS & TOPOLOGY  |  DETERMINISTIC DIFFERENTIABLE DIAGRAMS"
  t2 <- stampText fontSansReg  18.0 11.5  9.4 sub
          "MathDraw.Lab.Manifold: seeded C-infinity blobs, Dual-number tangent & curvature frames, homotopies, and fiber bundles"
  renderOverlayBox fullW bannerH navy [C.OverlayPath bar, t1, t2]

buildCardHeader :: Double -> C.Color -> String -> String -> Figure
buildCardHeader w accent title subtitle = do
  let bg   = rgb 0.988 0.991 0.996
      inkT = rgb 0.10 0.14 0.24
      inkS = rgb 0.40 0.45 0.54
      topB = C.Path2DItem (rectCmds 0.0 (hdrH - 2.0) w 2.0) (Just accent) C.FillNonZero Nothing
      rule = C.Path2DItem [C.MoveTo (0.0, 0.5), C.LineTo (w, 0.5)]
               Nothing C.FillNonZero (Just (strokeOf (rgb 0.84 0.87 0.92) 0.8))
  t1 <- stampText fontSansBold 12.0 18.5 10.0 inkT title
  t2 <- stampText fontSansReg  12.0  6.5  7.8 inkS subtitle
  renderOverlayBox w hdrH bg [C.OverlayPath topB, C.OverlayPath rule, t1, t2]

buildCardFooter :: Double -> String -> Figure
buildCardFooter w txt = do
  let bg   = rgb 0.962 0.970 0.982
      inkF = rgb 0.24 0.30 0.40
      topR = C.Path2DItem [C.MoveTo (0.0, ftrH - 0.5), C.LineTo (w, ftrH - 0.5)]
               Nothing C.FillNonZero (Just (strokeOf (rgb 0.84 0.87 0.92) 0.8))
      botR = C.Path2DItem [C.MoveTo (0.0, 0.5), C.LineTo (w, 0.5)]
               Nothing C.FillNonZero (Just (strokeOf (rgb 0.80 0.84 0.90) 0.9))
  t1 <- stampText fontMono 11.0 9.0 7.1 inkF txt
  renderOverlayBox w ftrH bg [C.OverlayPath topR, C.OverlayPath botR, t1]

wrapCard :: Double -> C.Color -> String -> String -> String -> Figure -> Figure
wrapCard w accent title sub foot body =
  vstackM [buildCardHeader w accent title sub, body, buildCardFooter w foot]

-- ============================================================================
-- Panel 01: Coordinate Charts & Transition Maps (Smooth Blobs + Map Arrows)
-- ============================================================================

axes2D :: C.Pt2 -> Double -> Double -> C.Color -> [EuclidItem]
axes2D (x0, y0) wx wy col =
  let aX = mapArrow (defaultMapArrow (x0, y0) (x0 + wx, y0))
             { maBend = 0.0, maTrimStart = 0.0, maTrimEnd = 0.0
             , maDash = Nothing, maStrokeWidth = 0.85, maHeadSize = 0.14, maColor = col }
      aY = mapArrow (defaultMapArrow (x0, y0) (x0, y0 + wy))
             { maBend = 0.0, maTrimStart = 0.0, maTrimEnd = 0.0
             , maDash = Nothing, maStrokeWidth = 0.85, maHeadSize = 0.14, maColor = col }
  in aX ++ aY

panelAtlas :: Figure
panelAtlas = do
  let fig     = ptFigure themeTextbook
      ink     = fpInk (ftPalette fig)
      blueA   = rgb 0.04 0.50 0.72
      mintB   = rgb 0.76 0.91 0.82
      tealAB  = rgb 0.04 0.74 0.72
      edgeCol = rgba 0.10 0.25 0.38 0.55

      -- Deterministic multi-lobe organic manifold blob M (seed = 17, 5 smooth dents)
      specM = (defaultBlobSpec 17)
        { blobCenter     = (-0.04, 1.44)
        , blobAspect     = (2.62, 1.42)
        , blobAngle      = 0.05
        , blobHarmonics  = 6
        , blobAmplitude  = 0.20
        , blobSmoothness = 1.45
        , blobDents      = [ LocalDent (0.46 * pi) 0.34 0.36
                           , LocalDent (0.94 * pi) 0.24 0.34
                           , LocalDent (1.28 * pi) 0.26 0.38
                           , LocalDent (1.64 * pi) 0.32 0.36
                           , LocalDent (1.98 * pi) 0.24 0.32
                           ]
        }
      -- Two overlapping smooth neighborhoods inside M
      specUa = (defaultBlobSpec 31)
        { blobCenter     = (-0.36, 1.38)
        , blobAspect     = (0.76, 0.46)
        , blobHarmonics  = 4
        , blobAmplitude  = 0.06
        , blobSmoothness = 2.0
        }
      specUb = (defaultBlobSpec 37)
        { blobCenter     = (0.36, 1.38)
        , blobAspect     = (0.76, 0.46)
        , blobHarmonics  = 4
        , blobAmplitude  = 0.06
        , blobSmoothness = 2.0
        }
      -- Mapped coordinate chart images in R^n and R^m
      chartA = specUa { blobCenter = (-1.92, -1.25), blobAspect = (0.76, 0.42) }
      chartB = specUb { blobCenter = (1.92, -1.25),  blobAspect = (0.78, 0.39) }
      chartAInter = specUb { blobCenter = (-1.20, -1.25), blobAspect = (0.60, 0.38) }
      chartBInter = specUa { blobCenter = (1.20, -1.25),  blobAspect = (0.60, 0.35) }

      arrPhiA = mapArrow (defaultMapArrow (-0.70, 1.24) (-1.98, -0.95))
                  { maBend = 0.24, maLabel = Just "\\varphi_{\\alpha}", maLabelT = 0.62, maLabelOffset = 0.34 }
      arrPhiB = mapArrow (defaultMapArrow (0.70, 1.24) (2.02, -0.95))
                  { maBend = -0.24, maLabel = Just "\\varphi_{\\beta}", maLabelT = 0.62, maLabelOffset = -0.34 }
      arrAB   = mapArrow (defaultMapArrow (-1.36, -1.04) (1.38, -1.04))
                  { maBend = 0.22, maLabel = Just "\\varphi_{\\alpha\\beta}", maLabelT = 0.50, maLabelOffset = 0.24 }
      arrBA   = mapArrow (defaultMapArrow (1.38, -1.46) (-1.36, -1.46))
                  { maBend = 0.22, maLabel = Just "\\varphi_{\\beta\\alpha}", maLabelT = 0.50, maLabelOffset = 0.26 }

      interPtsA = intersectConvexPolys (blobPoints chartA) (blobPoints chartAInter)
      interPtsB = intersectConvexPolys (blobPoints chartB) (blobPoints chartBInter)
      items =
        smoothBlob (rgba 0.96 0.97 0.99 0.70) ink 1.25 specM
        ++ blobOverlapItems blueA mintB tealAB edgeCol 0.65 specUa specUb
        ++ axes2D (-2.88, -1.90) 1.95 1.35 ink
        ++ axes2D (1.02, -1.90) 1.95 1.35 ink
        ++ [ euFillPolygon blueA (blobPoints chartA)
           , euFillPolygon tealAB interPtsA
           , euPolygon edgeCol 0.55 (blobPoints chartA)
           , euFillPolygon tealAB (blobPoints chartB)
           , euFillPolygon mintB interPtsB
           , euPolygon edgeCol 0.55 (blobPoints chartB)
           ]
        ++ arrPhiA ++ arrPhiB ++ arrAB ++ arrBA
        ++ [ euCenterLabel 0.76 ink (-2.42, 2.42) "M"
           , euCenterLabel 0.70 ink (-0.86, 2.02) "U_{\\alpha}"
           , euCenterLabel 0.70 ink (0.94, 1.98) "U_{\\beta}"
           , euCenterLabel 0.74 ink (-1.92, -2.18) "\\mathbb{R}^n"
           , euCenterLabel 0.74 ink (1.92, -2.18) "\\mathbb{R}^m"
           ]
      diag = renderEuclid (euclidScene fig (-3.25, 3.25, -2.42, 2.82) (C.Viewport cardW 232.0) items)
  wrapCard cardW blueA
           "01  ATLAS & TRANSITION MAPS"
           "Seeded C-infinity multi-lobe manifold M (seed=17) with chart overlap"
           "smoothBlob(seed=17, k=6, dents=5) + blobOverlapItems + 4x mapArrow"
           diag

-- ============================================================================
-- Panel 02: 3D Tangent Space T_x M (Dual Parametric Surface + Translucent Plane)
-- ============================================================================

panelTangentSpace :: Figure
panelTangentSpace = do
  let fig = ptFigure themeTextbook
      sp  = TangentSpaceSpec
        { tssSurface    = \u v ->
            let z = constD 0.44
                  - constD 0.22 * u * u
                  - constD 0.15 * v * v
                  - constD 0.05 * u * v
                  + constD 0.08 * sin (constD 2.4 * u + constD 0.5 * v) * cos (constD 1.6 * v)
                  + constD 0.05 * cos (constD 2.6 * u - constD 1.9 * v)
            in (u, v, z)
        , tssURange     = (-1.38, 1.38)
        , tssVRange     = (-1.22, 1.22)
        , tssGrid       = (32, 32)
        , tssPointUV    = (0.04, 0.04)
        , tssCurveUV    = \t ->
            -- Tangent at t=0 sweeps cleanly left-forward; higher-order waves add multi-bend S-shape
            let u = constD 0.04 - constD 0.92 * t + constD 0.14 * t * t * sin (constD 3.4 * t)
                v = constD 0.04 - constD 0.26 * t + constD 0.26 * t * t * cos (constD 2.8 * t)
            in (u, v)
        , tssCurveRange = (-0.98, 1.24)
        , tssPlaneHalf  = 0.88
        , tssVecScale   = 0.86
        , tssCamera     = cameraFrom (2.60, -2.90, 1.80) (0.0, 0.0, 0.22) 32.0
        }
  (_, _, _, (nx, ny, nz), (vx, vy, vz)) <- labResult (evalTangentFrame sp)
  let orthErr = abs (nx * vx + ny * vy + nz * vz)
      foot = printf "Dual tangent frame: |v . N| = %.2e (undulating patch + sinuous curve)" orthErr
      diag = tangentSpaceScene fig (C.Viewport cardW 232.0) sp
  wrapCard cardW (rgb 0.08 0.22 0.78)
           "02  TANGENT SPACE T_x M"
           "Translucent UV-grid Gouraud surface, tangent plane, and sinuous curve"
           foot diag

-- ============================================================================
-- Panel 03: Fiber Bundle Intuition (Base Strip + Arc-Length Fibers + Section)
-- ============================================================================

panelFiberBundle :: Figure
panelFiberBundle = do
  let fig    = ptFigure themeTextbook
      ink    = fpInk (ftPalette fig)
      cobalt = figureAccent fig 0
      pine   = figureAccent fig 2
      -- Multi-bend smooth S-wave base space B
      baseFn t =
        let x = -2.45 + 4.90 * t
            y = -0.56 + 0.25 * sin (2.0 * pi * t + 0.35) + 0.13 * sin (3.0 * pi * t - 0.6)
        in (x, y)
      shapeAt i = case i `mod` 2 of
        0 -> FiberEllipse 0.15 0.34
        _ -> FiberCircle 0.26
      fbSpec = FiberBundleSpec
        { fbBaseCurve     = baseFn
        , fbBaseHalfW     = 0.15
        , fbFiberCount    = 6
        , fbStemHeight    = 0.84
        , fbFiberShape    = shapeAt
        , fbSectionOffset = \i -> 0.14 * sin (fromIntegral i * 1.45 + 0.3)
        , fbBaseFill      = rgb 0.95 0.91 0.82
        , fbInkColor      = ink
        , fbSectionColor  = cobalt
        , fbSymmetryColor = pine
        , fbShowSymmetry  = True
        }
      lblFib = mapArrow (defaultMapArrow (-2.55, 1.18) (-2.04, 0.84))
                 { maBend = 0.28, maDash = Nothing, maStrokeWidth = 0.75
                 , maHeadSize = 0.10, maColor = ink }
      lblBase = mapArrow (defaultMapArrow (-0.18, -1.04) (-0.10, -0.58))
                  { maBend = -0.18, maDash = Nothing, maStrokeWidth = 0.75
                  , maHeadSize = 0.10, maColor = ink }
      items =
        fiberBundleDiagram fbSpec
        ++ lblFib ++ lblBase
        ++ [ euCenterLabel 0.70 ink (-2.56, 1.32) "\\text{fiber } F_b"
           , euCenterLabel 0.70 pine (0.0, 1.66) "\\text{local symmetry}"
           , euCenterLabel 0.70 cobalt (2.38, 0.22) "\\text{section } s"
           , euCenterLabel 0.70 ink (-0.15, -1.20) "\\text{base space } B"
           ]
      diag = renderEuclid (euclidScene fig (-3.10, 3.10, -1.40, 2.18) (C.Viewport cardW 205.0) items)
  wrapCard cardW pine
           "03  FIBER BUNDLE INTUITION"
           "Wavy multi-bend base strip B, varying fibers F_b, and sinuous section"
           "fiberBundleDiagram(n=6, multi-bend base) + Catmull-Rom section"
           diag

-- ============================================================================
-- Panel 04: Fixed-Endpoint Path Homotopy H(t, s)
-- ============================================================================

evalCubic :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> C.Pt2
evalCubic (x0, y0) (x1, y1) (x2, y2) (x3, y3) t =
  let u  = 1.0 - t
      b0 = u * u * u
      b1 = 3.0 * u * u * t
      b2 = 3.0 * u * t * t
      b3 = t * t * t
  in (b0 * x0 + b1 * x1 + b2 * x2 + b3 * x3, b0 * y0 + b1 * y1 + b2 * y2 + b3 * y3)

panelHomotopy :: Figure
panelHomotopy = do
  let fig = ptFigure themeTextbook
      ink = fpInk (ftPalette fig)
      xPt = (-2.42, 0.04)
      yPt = (1.92, 0.96)
      -- Smooth endpoint-vanishing envelope (exact 0.0 at t=0 and t=1)
      env t = 4.0 * t * (1.0 - t)
      -- Multi-inflection S-wave upper path & multi-bend overhanging lower path
      g0 t =
        let (bx, by) = evalCubic xPt (-1.28, 1.46) (0.72, 0.02) yPt t
            w = env t * (0.20 * sin (2.0 * pi * t) + 0.14 * sin (4.0 * pi * t - 0.35))
        in (bx, by + w)
      g1 t =
        let (bx, by) = evalCubic xPt (-0.78, -1.92) (3.45, -0.74) yPt t
            w = env t * (-0.28 * sin (2.0 * pi * t) + 0.20 * sin (4.0 * pi * t + 0.30))
        in (bx, by + w)
      hSp = (defaultHomotopySpec g0 g1)
        { hsIntermediate = 5
        , hsSamples      = 120
        , hsBoundaryCol  = ink
        , hsFamilyCol    = rgb 0.20 0.28 0.42
        , hsStrokeWidth  = 0.95
        , hsDash         = (0.16, 0.11)
        , hsWitness      = Just (0.34, 0.56, "H(t, s)")
        }
      p0  = evalHomotopy hSp 0.22 0.0
      p1  = evalHomotopy hSp 0.33 1.0
      items =
        homotopyFamily hSp
        ++ [ euPoint 1.8 ink xPt, euPoint 1.8 ink yPt
           , euPoint 1.7 ink p0,  euPoint 1.7 ink p1
           , euLabel PosLeft       0.78 ink xPt "x"
           , euLabel PosAboveRight 0.78 ink yPt "y"
           , euLabel PosAboveLeft  0.74 ink p0 "\\gamma_0(t)"
           , euLabel PosBelow      0.74 ink p1 "\\gamma_1(t)"
           ]
      diag = renderEuclid (euclidScene fig (-2.98, 2.98, -1.52, 1.52) (C.Viewport cardW 205.0) items)
  wrapCard cardW (rgb 0.22 0.30 0.48)
           "04  PATH HOMOTOPY H(t, s)"
           "Multi-inflection deformation between gamma_0 and gamma_1 with fixed x, y"
           "homotopyFamily(5 interior waves, exact endpoints H(0,s)=x, H(1,s)=y)"
           diag

-- ============================================================================
-- Panel 05: Tubular Neighborhood + Live Dual Curvature Safety Check
-- ============================================================================

panelTubular :: Figure
panelTubular = do
  let fig     = ptFigure themeTextbook
      ink     = fpInk (ftPalette fig)
      carmine = figureAccent fig 1
      pine    = figureAccent fig 2
      greyFil = rgb 0.58 0.60 0.64

      -- Multi-bay undulating closed curve with 3 smooth concavities & verified safe tube
      bayBlob = (defaultBlobSpec 23)
        { blobCenter     = (2.45, 0.08)
        , blobAspect     = (1.68, 1.08)
        , blobAngle      = 0.08
        , blobHarmonics  = 6
        , blobAmplitude  = 0.16
        , blobSmoothness = 1.65
        , blobDents      = [ LocalDent (0.52 * pi) 0.44 0.44
                           , LocalDent (1.22 * pi) 0.32 0.46
                           , LocalDent (1.78 * pi) 0.32 0.44
                           ]
        , blobMinRadius  = 0.32
        , blobSamples    = 220
        }
      fiberTs = [0.38 * pi, 0.46 * pi, 0.54 * pi, 0.62 * pi, 0.70 * pi]
      tubSpec = TubularSpec
        { tsCurveDual  = evalBlobDual bayBlob
        , tsDomain     = (0.0, 2.0 * pi)
        , tsClosed     = True
        , tsEpsilon    = 0.10
        , tsSamples    = 220
        , tsFiberTs    = fiberTs
        , tsFillColor  = greyFil
        , tsEdgeColor  = rgb 0.30 0.32 0.36
        , tsCurveColor = carmine
        , tsFiberColor = pine
        }
  (tubItems, chk) <- labResult (tubularNeighborhood tubSpec)
  let domStrip = tubularDomainStrip (-4.55, -0.30) 3.45 0.14 [0.28, 0.36, 0.44, 0.52, 0.60]
                   greyFil ink carmine pine
      phiArr = mapArrow (defaultMapArrow (-0.65, -0.10) (0.42, 0.35))
                 { maBend = 0.28, maDash = Nothing, maStrokeWidth = 1.1
                 , maHeadSize = 0.18, maLabel = Just "\\varphi", maLabelT = 0.48, maLabelOffset = 0.24 }
      items =
        domStrip ++ phiArr ++ tubItems
        ++ [ euCenterLabel 0.72 ink (-4.73, 0.36) "s"
           , euCenterLabel 0.72 ink (-0.62, -0.30) "t"
           , euCenterLabel 0.64 ink (-4.92, -0.14) "\\epsilon"
           , euCenterLabel 0.64 ink (-4.96, -0.46) "-\\epsilon"
           , euCenterLabel 0.66 ink (-4.55, -0.62) "a"
           , euCenterLabel 0.66 ink (-1.10, -0.62) "b"
           , euCenterLabel 0.76 carmine (4.35, 0.18) "\\gamma"
           ]
      diag = renderEuclid (euclidScene fig (-5.35, 4.95, -1.25, 1.55) (C.Viewport fullW 188.0) items)
      foot = printf "Dual curvature check: kappa_max = %.3f | safe eps < 1/kappa_max = %.3f | requested eps = %.3f | local=%s global=%s"
               (tcMaxCurvature chk) (tcSafeEpsilon chk) (tcRequestedEpsilon chk)
               (show (tcLocalInjective chk)) (show (tcGlobalInjective chk))
  wrapCard fullW carmine
           "05  TUBULAR NEIGHBORHOOD  |  phi(s, t) = gamma(t) + s R_90(v(t))"
           "Dual-number unit normals, orthogonal green fibers, and automatic injectivity verification"
           foot diag

-- ============================================================================
-- Full Five-Panel Poster Assembly
-- ============================================================================

figure :: Figure
figure =
  vstackSepM gapPt
    [ buildMasthead
    , hstackSepM gapPt [panelAtlas, panelTangentSpace]
    , hstackSepM gapPt [panelFiberBundle, panelHomotopy]
    , panelTubular
    ]
