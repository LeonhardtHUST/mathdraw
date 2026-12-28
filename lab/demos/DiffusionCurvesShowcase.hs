-- | Two-panel pure-vector PDE Diffusion Curves showcase:
--   Panel 1 (Top):    Translucent Spectral Diffusion Ribbon (2D Laplace PDE + caustic density)
--   Panel 2 (Bottom): Orzan et al. (SIGGRAPH 2008) Open-Curve Poisson Diffusion + variable blur
module DiffusionCurvesShowcase
  ( figure
  ) where

import qualified MathDraw.Core as C
import MathDraw.Lab
import System.Directory (doesFileExist)
import System.IO.Unsafe (unsafePerformIO)

panelW, panelH :: Double
panelW = 760.0
panelH = 340.0

firstExisting :: [FilePath] -> FilePath -> FilePath
firstExisting cands fallback = unsafePerformIO (go cands)
  where
    go [] = pure fallback
    go (p : ps) = do
      ok <- doesFileExist p
      if ok then pure p else go ps

fontHan :: C.FontSpec
fontHan =
  let p = firstExisting
            [ "/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc"
            , "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
            ]
            "assets/text/Han.otf"
      idx = if p == "assets/text/Han.otf" then 0 else 2
  in C.FontSpec (C.FontFile p) idx []

fontLatn :: C.FontSpec
fontLatn =
  let p = firstExisting
            [ "/usr/share/fonts/noto/NotoSans-Bold.ttf"
            , "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
            ]
            ""
  in if null p then C.FontSpec C.BundledFont 0 [] else C.FontSpec (C.FontFile p) 0 []

specLatn :: Double -> C.TextSpec
specLatn sz = C.TextSpec fontLatn (C.ShapingSpec [] (Just "en") (Just "Latn") (Just C.LeftToRight)) sz

specHan :: Double -> C.TextSpec
specHan sz = C.TextSpec fontHan (C.ShapingSpec [] (Just "zh-Hans") (Just "Hani") (Just C.LeftToRight)) sz

scaledW :: Double -> C.Asset2D -> Double
scaledW targetH a =
  let (aw, ah) = C.assetSizePt a
  in targetH * aw / max 1.0e-3 ah

stampSpec :: C.TextSpec -> Double -> Double -> Double -> C.Color -> String -> C.Draw C.OverlayNode
stampSpec sp x y h col txt = do
  run <- C.shapeText (sp { C.textSizePt = h }) txt
  a   <- C.assetGlyphRun col run
  pure (C.OverlayStamp (C.StampedAsset2D x y (scaledW h a) h a (Just col)))

rectCmds :: Double -> Double -> Double -> Double -> [C.PathCmd]
rectCmds x y w h =
  [ C.MoveTo (x, y), C.LineTo (x + w, y), C.LineTo (x + w, y + h), C.LineTo (x, y + h), C.ClosePath ]

buildCardOverlay :: String -> String -> String -> C.Draw C.Overlay2DLayer
buildCardOverlay titleEn subtitleCn footerSpec = do
  let inkTitle = rgb 0.10 0.14 0.24
      inkSub   = rgb 0.36 0.42 0.52
      inkFoot  = rgb 0.46 0.52 0.62
      barFill  = rgb 0.992 0.995 0.998
      divSt    = strokeOf (rgb 0.87 0.90 0.94) 0.75
      hdrH     = 48.0
      ftrH     = 26.0
      hdrBand  = C.Path2DItem (rectCmds 0.0 (panelH - hdrH) panelW hdrH) (Just barFill) C.FillNonZero Nothing
      ftrBand  = C.Path2DItem (rectCmds 0.0 0.0 panelW ftrH) (Just barFill) C.FillNonZero Nothing
      hdrLine  = C.Path2DItem [C.MoveTo (18.0, panelH - hdrH), C.LineTo (panelW - 18.0, panelH - hdrH)] Nothing C.FillNonZero (Just divSt)
      ftrLine  = C.Path2DItem [C.MoveTo (18.0, ftrH), C.LineTo (panelW - 18.0, ftrH)] Nothing C.FillNonZero (Just divSt)
      border   = C.Path2DItem (rectCmds 0.5 0.5 (panelW - 1.0) (panelH - 1.0)) Nothing C.FillNonZero (Just (strokeOf (rgb 0.82 0.86 0.91) 1.0))

  tEn <- stampSpec (specLatn 11.5) 20.0 (panelH - 22.0) 11.5 inkTitle titleEn
  tCn <- stampSpec (specHan   8.5) 20.0 (panelH - 38.0)  8.5 inkSub   subtitleCn
  tFt <- stampSpec (specLatn  6.8) 20.0  9.5             6.8 inkFoot  footerSpec
  pure (C.Overlay2DLayer Nothing C.FillNonZero 1.0
    [ C.OverlayPath hdrBand
    , C.OverlayPath ftrBand
    , C.OverlayPath hdrLine
    , C.OverlayPath ftrLine
    , C.OverlayPath border
    , tEn, tCn, tFt
    ])

catmullRom1D :: Double -> Double -> Double -> Double -> Double -> Double
catmullRom1D p0 p1 p2 p3 t =
  let t2 = t * t
      t3 = t2 * t
  in 0.5 * ( (2.0 * p1)
           + (-p0 + p2) * t
           + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
           + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
           )

evalCatmullRom :: [C.Pt2] -> Double -> C.Pt2
evalCatmullRom [] _ = (0.0, 0.0)
evalCatmullRom [p] _ = p
evalCatmullRom pts uRaw =
  let u  = max 0.0 (min 1.0 uRaw)
      n  = length pts - 1
      s  = u * fromIntegral n
      i  = min (n - 1) (max 0 (floor s))
      t  = s - fromIntegral i
      at k = pts !! max 0 (min n k)
      (x0, y0) = at (i - 1)
      (x1, y1) = at i
      (x2, y2) = at (i + 1)
      (x3, y3) = at (i + 2)
  in (catmullRom1D x0 x1 x2 x3 t, catmullRom1D y0 y1 y2 y3 t)

mainSilkRibbonSpec :: DiffusionRibbonSpec
mainSilkRibbonSpec = DiffusionRibbonSpec
  { drsBounds = (-2.40, 2.40, -1.08, 1.24)
  , drsTopCurve = evalCatmullRom
      [ (-2.40, -0.24), (-1.88,  0.08), (-1.30,  0.48), (-0.54,  0.88), (-0.18,  0.44)
      , (-0.12, -0.32), ( 0.26, -0.08), ( 0.64,  0.12), ( 0.94, -0.06), ( 1.20,  0.30)
      , ( 1.34, -0.34), ( 1.68,  0.20), ( 1.94,  0.48), ( 2.10,  0.10), ( 2.40,  0.68)
      ]
  , drsBotCurve = evalCatmullRom
      [ (-2.40, -0.46), (-1.82, -0.44), (-1.24,  0.14), (-0.84,  0.28), (-0.38, -0.20)
      , (-0.06, -0.36), ( 0.24, -0.80), ( 0.66, -0.66), ( 0.82, -0.04), ( 1.08, -0.24)
      , ( 1.26,  0.14), ( 1.58, -0.82), ( 1.98, -0.58), ( 2.08,  0.28), ( 2.40,  0.32)
      ]
  , drsZProfile = \u v ->
      0.06 * sin (u * 5.0 * pi) * (v - 0.5)
        + 0.03 * cos (u * 3.0 * pi)
  , drsTopColors =
      [ ColorStop 0.00 (0.14, 0.72, 0.94)
      , ColorStop 0.15 (0.28, 0.44, 0.92)
      , ColorStop 0.28 (0.58, 0.24, 0.88)
      , ColorStop 0.39 (0.94, 0.32, 0.68)
      , ColorStop 0.48 (0.96, 0.48, 0.16)
      , ColorStop 0.58 (0.12, 0.78, 0.42)
      , ColorStop 0.67 (0.08, 0.56, 0.88)
      , ColorStop 0.76 (0.86, 0.08, 0.52)
      , ColorStop 0.86 (0.12, 0.78, 0.38)
      , ColorStop 0.93 (0.12, 0.22, 0.88)
      , ColorStop 1.00 (0.76, 0.06, 0.62)
      ]
  , drsBotColors =
      [ ColorStop 0.00 (0.18, 0.82, 0.66)
      , ColorStop 0.16 (0.36, 0.74, 0.96)
      , ColorStop 0.30 (0.88, 0.34, 0.72)
      , ColorStop 0.42 (0.96, 0.40, 0.54)
      , ColorStop 0.52 (0.96, 0.56, 0.36)
      , ColorStop 0.60 (0.96, 0.84, 0.42)
      , ColorStop 0.70 (0.14, 0.24, 0.86)
      , ColorStop 0.78 (0.94, 0.18, 0.26)
      , ColorStop 0.87 (0.96, 0.72, 0.48)
      , ColorStop 0.94 (0.16, 0.32, 0.90)
      , ColorStop 1.00 (0.92, 0.34, 0.48)
      ]
  , drsBudgetBytes = defaultGridBudget
  , drsGrid      = (220, 26)
  , drsOpacity   = 0.74
  , drsFilaments = 15
  }

buildPanel1 :: Figure
buildPanel1 = do
  scMain <- buildDiffusionRibbonScene mainSilkRibbonSpec
  ov     <- buildCardOverlay
              "01  DIFFUSION RIBBON  |  TRANSLUCENT SPECTRAL SILK WAVE"
              "\x53cc\x8fb9\x8272\x5e26 Laplace PDE \x6269\x6563 (Delta C = 0) + \x6298\x53e0\x7126\x6563\x5bc6\x5ea6 + \x4e1d\x7ef8\x6d41\x7ebf"
              "MATHDRAW.LAB.DIFFUSIONCURVES  |  220x26 STRUCTURED GOURAUD MESH  |  PDF SHADINGTYPE 4"
  let (xMin, xMax, yMin, yMax) = drsBounds mainSilkRibbonSpec
      cx = 0.5 * (xMin + xMax)
      cy = 0.5 * (yMin + yMax)
      halfH = 0.5 * (yMax - yMin)
      fovDeg = 18.0
      camZ   = halfH / tan (0.5 * fovDeg * pi / 180.0)
      cam = C.CameraSpec (cx, cy - 1.0e-5, camZ) (cx, cy, 0.0) fovDeg Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just (rgb 1.0 1.0 1.0)) Nothing
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw (C.Viewport panelW panelH) (mconcat [scMain, (mempty { C.sceneOverlays2d = [ov] })])

orzanCanvasSpec :: DiffusionCanvasSpec
orzanCanvasSpec = DiffusionCanvasSpec
  { dcsBounds     = (-2.48, 2.48, -1.02, 1.18)
  , dcsBudgetBytes = defaultGridBudget
  , dcsGrid       = (188, 84)
  , dcsIterations = 260
  , dcsShowCurves = True
  }

orzanCurves :: [DiffusionCurve]
orzanCurves =
  [ DiffusionCurve
      { dcPath = sampleBezierSpline 48
          [ ((-1.92, -0.44), (-1.22,  0.76), (-0.42, -0.78), ( 0.28,  0.14))
          , (( 0.28,  0.14), ( 0.82,  0.84), ( 1.42, -0.58), ( 1.94,  0.26))
          ]
      , dcLeftColors =
          [ ColorStop 0.00 (0.08, 0.26, 0.68)
          , ColorStop 0.45 (0.06, 0.66, 0.72)
          , ColorStop 1.00 (0.20, 0.80, 0.52)
          ]
      , dcRightColors =
          [ ColorStop 0.00 (0.94, 0.28, 0.22)
          , ColorStop 0.50 (0.98, 0.70, 0.22)
          , ColorStop 1.00 (0.99, 0.94, 0.80)
          ]
      , dcBlur =
          [ BlurStop 0.00 0.006
          , BlurStop 0.45 0.028
          , BlurStop 1.00 0.135
          ]
      }
  , DiffusionCurve
      { dcPath = sampleCubicBezier 56
          (-0.55, 0.62) (0.25, 0.40) (0.95, 0.66) (1.76, 0.56)
      , dcLeftColors =
          [ ColorStop 0.00 (0.42, 0.14, 0.68)
          , ColorStop 0.55 (0.86, 0.16, 0.54)
          , ColorStop 1.00 (0.96, 0.46, 0.66)
          ]
      , dcRightColors =
          [ ColorStop 0.00 (0.96, 0.97, 1.00)
          , ColorStop 0.55 (0.76, 0.90, 0.98)
          , ColorStop 1.00 (0.98, 0.92, 0.96)
          ]
      , dcBlur =
          [ BlurStop 0.00 0.080
          , BlurStop 0.50 0.006
          , BlurStop 1.00 0.085
          ]
      }
  , DiffusionCurve
      { dcPath = sampleCubicBezier 56
          (-1.78, 0.48) (-1.38, 0.10) (-1.12, -0.60) (-0.42, -0.68)
      , dcLeftColors =
          [ ColorStop 0.00 (0.96, 0.96, 0.98)
          , ColorStop 0.50 (0.78, 0.88, 0.98)
          , ColorStop 1.00 (0.42, 0.64, 0.94)
          ]
      , dcRightColors =
          [ ColorStop 0.00 (0.72, 0.12, 0.48)
          , ColorStop 0.50 (0.92, 0.36, 0.24)
          , ColorStop 1.00 (0.96, 0.74, 0.38)
          ]
      , dcBlur =
          [ BlurStop 0.00 0.012
          , BlurStop 0.55 0.010
          , BlurStop 1.00 0.095
          ]
      }
  ]

buildPanel2 :: Figure
buildPanel2 = do
  sc <- buildDiffusionCanvasScene orzanCanvasSpec orzanCurves
  ov <- buildCardOverlay
          "02  ORZAN DIFFUSION CURVES  |  OPEN-CURVE POISSON FIELD"
          "Orzan et al. (SIGGRAPH 2008) \x5f00\x653e\x66f2\x7ebf\x53cc\x4fa7\x6cca\x677e\x6269\x6563 (Delta I = div w) + \x7a7a\x95f4\x53d8\x5316\x6a21\x7cca (Delta B = 0)"
          "3 OPEN CUBIC BEZIER CURVES  |  188x84 RED-BLACK SOR POISSON SOLVER  |  PURE VECTOR TYPE 4 MESH"
  let (xMin, xMax, yMin, yMax) = dcsBounds orzanCanvasSpec
      cx = 0.5 * (xMin + xMax)
      cy = 0.5 * (yMin + yMax)
      halfH = 0.5 * (yMax - yMin)
      fovDeg = 18.0
      camZ   = halfH / tan (0.5 * fovDeg * pi / 180.0)
      cam = C.CameraSpec (cx, cy - 1.0e-5, camZ) (cx, cy, 0.0) fovDeg Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just (rgb 0.98 0.985 0.992)) Nothing
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw (C.Viewport panelW panelH) (mconcat [sc, (mempty { C.sceneOverlays2d = [ov] })])

figure :: Figure
figure = do
  p1 <- panelScope buildPanel1
  p2 <- panelScope buildPanel2
  pure (vstack [p1, p2])
