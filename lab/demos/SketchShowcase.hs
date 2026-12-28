-- | Five-panel Excalidraw / Rough.js orthogonal contour & glyph sketching poster
--   powered by MathDraw.Lab.Sketch, including a complex Lab-only 3D hidden-line
--   experiment to probe Core's 3D-to-2D silhouette exposure boundary.
module SketchShowcase
  ( figure
  ) where

import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual, constD)
import MathDraw.Lab
import System.Directory (doesFileExist)
import System.IO.Unsafe (unsafePerformIO)

cardW, fullW, gapPt, bannerH, hdrH, ftrH :: Double
cardW   = 390.0
gapPt   = 14.0
fullW   = 2.0 * cardW + gapPt
bannerH = 54.0
hdrH    = 34.0
ftrH    = 26.0

-- ============================================================================
-- Fonts & Card Chrome
-- ============================================================================

firstExisting :: [FilePath] -> FilePath -> FilePath
firstExisting cands fallback = unsafePerformIO (go cands)
  where
    go [] = pure fallback
    go (p : ps) = do
      ok <- doesFileExist p
      if ok then pure p else go ps

fontSansBold, fontSansReg, fontSerifBold, fontMono :: C.FontSpec
fontSansBold = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusSans-Bold.otf"
  , "/usr/share/fonts/noto/NotoSans-Bold.ttf"
  ]
fontSansReg = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusSans-Regular.otf"
  , "/usr/share/fonts/noto/NotoSans-Regular.ttf"
  ]
fontSerifBold = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusRoman-Bold.otf"
  , "/usr/share/fonts/opentype/urw-base35/C059-Bold.otf"
  , "/usr/share/fonts/noto/NotoSerif-Bold.ttf"
  , "/usr/share/fonts/TTF/DejaVuSerif-Bold.ttf"
  , "/usr/share/fonts/opentype/urw-base35/NimbusSans-Bold.otf"
  ]
fontMono = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusMonoPS-Regular.otf"
  , "/usr/share/fonts/TTF/DejaVuSansMono.ttf"
  , "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
  ]

fontSpecFrom :: [FilePath] -> C.FontSpec
fontSpecFrom cands = fontSpecFaceFrom [(p, 0) | p <- cands]

fontSpecFaceFrom :: [(FilePath, Int)] -> C.FontSpec
fontSpecFaceFrom cands = unsafePerformIO (go cands)
  where
    go [] = pure (C.FontSpec C.BundledFont 0 [])
    go ((fp, idx) : rest) = do
      ok <- doesFileExist fp
      if ok then pure (C.FontSpec (C.FontFile fp) idx []) else go rest

fontCjk, fontArab, fontHebr :: C.FontSpec
fontCjk = fontSpecFaceFrom
  [ ("/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc", 2)
  , ("/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc", 2)
  , ("/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", 2)
  , ("/usr/share/fonts/wenquanyi/wqy-zenhei/wqy-zenhei.ttc", 0)
  , ("/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf", 0)
  ]
fontArab = fontSpecFaceFrom
  [ ("/usr/share/fonts/noto/NotoNaskhArabic-Bold.ttf", 0)
  , ("/usr/share/fonts/truetype/noto/NotoNaskhArabic-Bold.ttf", 0)
  , ("/usr/share/fonts/noto/NotoSansArabic-Bold.ttf", 0)
  , ("/usr/share/fonts/truetype/noto/NotoSansArabic-Bold.ttf", 0)
  , ("/usr/share/fonts/TTF/DejaVuSans-Bold.ttf", 0)
  , ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 0)
  ]
fontHebr = fontSpecFaceFrom
  [ ("/usr/share/fonts/noto/NotoSansHebrew-Bold.ttf", 0)
  , ("/usr/share/fonts/truetype/noto/NotoSansHebrew-Bold.ttf", 0)
  , ("/usr/share/fonts/noto/NotoSerifHebrew-Bold.ttf", 0)
  , ("/usr/share/fonts/TTF/DejaVuSans-Bold.ttf", 0)
  , ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 0)
  ]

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

polyCmds :: [C.Pt2] -> [C.PathCmd]
polyCmds []       = []
polyCmds (p : ps) = C.MoveTo p : map C.LineTo ps ++ [C.ClosePath]

circleCmds :: C.Pt2 -> Double -> Int -> [C.PathCmd]
circleCmds (cx, cy) r n =
  polyCmds [(cx + r * cos (2.0 * pi * fromIntegral i / fromIntegral n),
             cy + r * sin (2.0 * pi * fromIntegral i / fromIntegral n)) | i <- [0 .. n - 1]]

ellipseCmds :: C.Pt2 -> Double -> Double -> Int -> [C.PathCmd]
ellipseCmds (cx, cy) rx ry n =
  polyCmds [(cx + rx * cos (2.0 * pi * fromIntegral i / fromIntegral n),
             cy + ry * sin (2.0 * pi * fromIntegral i / fromIntegral n)) | i <- [0 .. n - 1]]

starCmds :: C.Pt2 -> Double -> Double -> Int -> [C.PathCmd]
starCmds (cx, cy) rOut rIn k =
  polyCmds
    [ let ang = pi * 0.5 + pi * fromIntegral i / fromIntegral k
          r   = if even i then rOut else rIn
      in (cx + r * cos ang, cy + r * sin ang)
    | i <- [0 .. 2 * k - 1]
    ]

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
      teal = rgb 0.18 0.72 0.62
      wht  = rgb 0.97 0.98 0.99
      sub  = rgb 0.74 0.80 0.88
      bar  = C.Path2DItem (rectCmds 0.0 0.0 fullW 2.5) (Just teal) C.FillNonZero Nothing
  t1 <- stampText fontSansBold 18.0 29.0 15.0 wht
          "SKETCH & EXCALIDRAW  |  ORTHOGONAL CONTOUR & GLYPH TRANSFORMER"
  t2 <- stampText fontSansReg  18.0 11.5  9.4 sub
          "MathDraw.Lab.Sketch: deterministic Rough.js strokes, even-odd hachure, arbitrary font outlines, and 3D hidden-line probe"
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
-- Panel 01: Original Geometry vs Sketch Transformation (Dark Studio Canvas)
-- ============================================================================

panelPrimitives :: Figure
panelPrimitives = do
  let bg      = rgb 0.11 0.12 0.14
      slateF  = rgb 0.22 0.28 0.27
      mintH   = rgb 0.42 0.78 0.68
      amberH  = rgb 0.92 0.70 0.32
      coralH  = rgb 0.88 0.46 0.46
      skyH    = rgb 0.46 0.72 0.94
      chalk   = rgb 0.94 0.95 0.96
      dimTxt  = rgb 0.65 0.68 0.72
      divCol  = rgb 0.30 0.33 0.38
      mkOrig cmds = C.Path2DItem cmds (Just slateF) C.FillNonZero (Just (strokeOf chalk 1.25))
      mkSk cmds col = C.Path2DItem cmds (Just col) C.FillNonZero (Just (strokeOf chalk 1.35))
      yTop = 148.0
      yBot = 36.0
      sRectTop = rectCmds 20.0 yTop 74.0 54.0
      sCirTop  = circleCmds (146.0, yTop + 27.0) 29.0 48
      sTriTop  = polyCmds [(202.0, yTop), (268.0, yTop), (235.0, yTop + 54.0)]
      sStarTop = starCmds (330.0, yTop + 27.0) 31.0 14.0 5
      sRectBot = rectCmds 20.0 yBot 74.0 54.0
      sCirBot  = circleCmds (146.0, yBot + 27.0) 29.0 48
      sTriBot  = polyCmds [(202.0, yBot), (268.0, yBot), (235.0, yBot + 54.0)]
      sStarBot = starCmds (330.0, yBot + 27.0) 31.0 14.0 5
      stHach  = (sketchExcalidraw 11) { skFillStyle = SketchFillHachure, skHachureGap = 5.5, skRoughness = 1.15 }
      stCross = (sketchExcalidraw 17) { skFillStyle = SketchFillCrossHatch, skHachureGap = 6.5, skRoughness = 1.10 }
      stZig   = (sketchExcalidraw 23) { skFillStyle = SketchFillZigZag, skHachureGap = 6.2, skRoughness = 1.15 }
      stSolid = (sketchExcalidraw 31) { skFillStyle = SketchFillSolid, skRoughness = 1.15 }
      origNodes = map (C.OverlayPath . mkOrig) [sRectTop, sCirTop, sTriTop, sStarTop]
      skNodes   = map C.OverlayPath
        (  sketchPathItem stHach  1 (mkSk sRectBot mintH)
        ++ sketchPathItem stCross 2 (mkSk sCirBot  skyH)
        ++ sketchPathItem stZig   3 (mkSk sTriBot  amberH)
        ++ sketchPathItem stSolid 4 (mkSk sStarBot (rgba 0.88 0.46 0.46 0.45))
        )
      divider = C.OverlayPath (C.Path2DItem [C.MoveTo (18.0, 120.0), C.LineTo (372.0, 120.0)]
                  Nothing C.FillNonZero (Just (dashedStroke divCol 0.8 [5.0, 4.0])))
  l1 <- stampText fontSansReg 20.0 212.0 9.5 dimTxt "Original geometry (Path2DItem)"
  l2 <- stampText fontSansReg 20.0 102.0 9.5 dimTxt "sketchPathItem: Hachure | CrossHatch | ZigZag | Solid"
  lA <- stampText fontMono 36.0  15.0 7.2 mintH  "Hachure"
  lB <- stampText fontMono 120.0 15.0 7.2 skyH   "CrossHatch"
  lC <- stampText fontMono 218.0 15.0 7.2 amberH "ZigZag"
  lD <- stampText fontMono 314.0 15.0 7.2 coralH "Solid"
  let body = renderOverlayBox cardW 232.0 bg (origNodes ++ [divider] ++ skNodes ++ [l1, l2, lA, lB, lC, lD])
  wrapCard cardW (rgb 0.18 0.65 0.56)
           "01  ORIGINAL VS SKETCH PRIMITIVES"
           "Single-pass Rough.js transformation across 4 fill modes"
           "sketchPathItem(Hachure / CrossHatch / ZigZag / Solid, passes=2)"
           body

-- ============================================================================
-- Panel 02: Arbitrary Font Outline Sketching (No Hand-Drawn Font File Needed)
-- ============================================================================

panelTypography :: Figure
panelTypography = do
  let bg     = rgb 0.995 0.992 0.982
      ink    = rgb 0.12 0.14 0.20
      cobalt = rgb 0.10 0.34 0.68
      carm   = rgb 0.74 0.18 0.22
      teal   = rgb 0.08 0.48 0.44
      plum   = rgb 0.46 0.20 0.58
      muted  = rgb 0.45 0.49 0.56
      ruleC  = rgb 0.86 0.88 0.92
      shCjk    = C.ShapingSpec [] (Just "zh-Hans") (Just "Hans") (Just C.LeftToRight)
      shArab   = C.ShapingSpec [] (Just "ar") (Just "Arab") (Just C.RightToLeft)
      shHebr   = C.ShapingSpec [] (Just "he") (Just "Hebr") (Just C.RightToLeft)
      tsCjkWob = C.TextSpec fontCjk shCjk 14.2
      tsCjkHat = C.TextSpec fontCjk shCjk 25.0
      tsCjkOut = C.TextSpec fontCjk shCjk 15.5
      tsLatHat = textSpec fontSerifBold 25.0
      tsArab   = C.TextSpec fontArab shArab 20.5
      tsHebr   = C.TextSpec fontHebr shHebr 18.5
      stWob    = (sketchGlyph 42) { skRoughness = 1.15, skGlyphJitter = 1.05, skNoiseFreq = 0.22 }
      stArab   = (sketchGlyph 64) { skRoughness = 1.20, skGlyphJitter = 0.0,  skNoiseFreq = 0.20 }
      stHat    = (sketchTitleHatch 99) { skRoughness = 1.10, skGlyphJitter = 0.90, skStrokePasses = 2, skHachureGap = 2.5, skHachureWidth = 0.60 }
      stOut    = (sketchTitleHatch 77) { skGlyphMode = GlyphOutlineOnly, skRoughness = 1.10, skGlyphJitter = 0.95, skStrokePasses = 2 }
  lbl1   <- stampText fontMono 16.0 214.0 7.2 cobalt "A. GlyphWobble: Mixed Latin + CJK (NotoSansCJK-Bold SC)"
  wobIts <- sketchText stWob tsCjkWob (16.0, 191.0) cobalt "Smooth 流形 & 拓扑空间 (Manifolds)"
  lbl2   <- stampText fontMono 16.0 165.0 7.2 carm "B. GlyphHatch: Even-Odd Hole-Preserving Latin + CJK"
  hatLat <- sketchText stHat tsLatHat (16.0, 130.0) carm "EXCALIDRAW"
  hatCjk <- sketchText stHat tsCjkHat (246.0, 131.0) teal "手绘数学"
  lbl3   <- stampText fontMono 16.0 105.0 7.2 plum "C. RTL Scripts: Cursive Arabic (Arab/RTL) + Hebrew (Hebr/RTL)"
  arabIt <- sketchText stArab tsArab (20.0, 74.0) plum "الرياضيات والهندسة"
  hebrIt <- sketchText stHat  tsHebr (232.0, 75.0) cobalt "מתמטיקה"
  lbl4   <- stampText fontMono 16.0 47.0 7.2 ink "D. GlyphOutlineOnly: Hollow Hand-Drawn Multi-Script Poster"
  outLat <- sketchText stOut (textSpec fontSansBold 16.5) (16.0, 19.0) ink "MATHDRAW 2026"
  outCjk <- sketchText stOut tsCjkOut (194.0, 19.5) ink "中英与RTL手绘"
  let rules =
        [ C.OverlayPath (C.Path2DItem [C.MoveTo (16.0, y), C.LineTo (374.0, y)] Nothing C.FillNonZero (Just (strokeOf ruleC 0.6)))
        | y <- [178.0, 118.0, 60.0] ]
      nodes = rules ++ [lbl1] ++ map C.OverlayPath wobIts
              ++ [lbl2] ++ map C.OverlayPath (hatLat ++ hatCjk)
              ++ [lbl3] ++ map C.OverlayPath (arabIt ++ hebrIt)
              ++ [lbl4] ++ map C.OverlayPath (outLat ++ outCjk)
      body = renderOverlayBox cardW 232.0 bg nodes
  wrapCard cardW carm
           "02  ARBITRARY FONT OUTLINE SKETCHING"
           "Latin, CJK (SC) & RTL (Arabic / Hebrew) via Core.Text.glyphRunOutlines"
           "Zero hand-drawn font files: Noto CJK / Naskh Arabic / Hebrew outlines"
           body

-- ============================================================================
-- Panel 03: Excalidraw Architecture Diagram (Cylinders, Cloud, Mobile, Arrows)
-- ============================================================================

sketchArrow2D :: SketchStyle -> Int -> C.Color -> Double -> Maybe [Double] -> C.Pt2 -> C.Pt2 -> [C.Path2DItem]
sketchArrow2D st tag col sw mDash p0@(x0, y0) p1@(x1, y1) =
  let dx = x1 - x0
      dy = y1 - y0
      l  = max 1.0e-6 (sqrt (dx * dx + dy * dy))
      tx = dx / l
      ty = dy / l
      nx = -ty
      ny = tx
      hl = 9.5
      hw = 5.5
      w1 = (x1 - hl * tx + hw * nx, y1 - hl * ty + hw * ny)
      w2 = (x1 - hl * tx - hw * nx, y1 - hl * ty - hw * ny)
      ss = maybe (strokeOf col sw) (dashedStroke col sw) mDash
      shaftCmds = sketchSegment (st { skStrokePasses = 1 }) (tag * 13) p0 p1
      headCmds  = sketchSegment (st { skStrokePasses = 1 }) (tag * 17 + 1) w1 p1
                  ++ sketchSegment (st { skStrokePasses = 1 }) (tag * 17 + 2) w2 p1
  in [C.Path2DItem cs Nothing C.FillNonZero (Just ss) | cs <- shaftCmds]
     ++ [C.Path2DItem cs Nothing C.FillNonZero (Just (strokeOf col sw)) | cs <- headCmds]

cylinderNodes :: SketchStyle -> Int -> C.Pt2 -> Double -> Double -> C.Color -> C.Color -> [C.Path2DItem]
cylinderNodes st tag (cx, cy) rx h fillC inkC =
  let ry = 0.28 * rx
      bodyRect = rectCmds (cx - rx) cy (2.0 * rx) h
      topEll   = ellipseCmds (cx, cy + h) rx ry 36
      botEll   = ellipseCmds (cx, cy) rx ry 36
      stSolid  = st { skFillStyle = SketchFillSolid, skRoughness = 0.85 }
      bodyFill = [C.Path2DItem bodyRect (Just fillC) C.FillNonZero Nothing]
      botFill  = [C.Path2DItem botEll (Just fillC) C.FillNonZero Nothing]
      topItem  = sketchPathItem stSolid (tag * 11 + 1) (C.Path2DItem topEll (Just (rgb 0.92 0.94 0.97)) C.FillNonZero (Just (strokeOf inkC 1.05)))
      sides    = concatMap (\cs -> [C.Path2DItem cs Nothing C.FillNonZero (Just (strokeOf inkC 1.05))])
                   (sketchSegment st (tag * 11 + 2) (cx - rx, cy) (cx - rx, cy + h)
                    ++ sketchSegment st (tag * 11 + 3) (cx + rx, cy) (cx + rx, cy + h))
      botArc   = [ (cx + rx * cos th, cy + ry * sin th)
                 | i <- [0 :: Int .. 20], let th = pi + pi * fromIntegral i / 20.0 ]
      botStr   = [C.Path2DItem cs Nothing C.FillNonZero (Just (strokeOf inkC 1.05))
                 | cs <- sketchPolyline st (tag * 11 + 4) botArc]
  in bodyFill ++ botFill ++ sides ++ botStr ++ topItem

panelArchitecture :: Figure
panelArchitecture = do
  let bg    = rgb 0.996 0.996 0.998
      ink   = rgb 0.14 0.16 0.22
      blue  = rgb 0.08 0.44 0.78
      slate = rgb 0.83 0.86 0.91
      cyan  = rgb 0.20 0.68 0.82
      amber = rgb 0.92 0.68 0.18
      stBox = (sketchExcalidraw 55) { skFillStyle = SketchFillSolid, skRoughness = 0.90 }
      stHch = (sketchExcalidraw 61) { skFillStyle = SketchFillCrossHatch, skHachureGap = 4.2, skRoughness = 0.75 }
      stTxt = (sketchGlyph 71) { skRoughness = 0.80, skGlyphJitter = 0.65 }
      -- Outer dashed cloud boundary
      outerFrame = sketchPathItem (stBox { skStrokePasses = 1 }) 1
        (C.Path2DItem (rectCmds 16.0 104.0 358.0 108.0) Nothing C.FillNonZero (Just (dashedStroke blue 1.6 [6.0, 5.0])))
      -- Two databases
      db1 = cylinderNodes stBox 2 (96.0, 150.0) 28.0 42.0 slate ink
      db2 = cylinderNodes stBox 3 (294.0, 150.0) 28.0 42.0 slate ink
      -- Icons inside DB2 (triangle, diamond, circle)
      icTri = sketchPathItem stBox 4 (C.Path2DItem (polyCmds [(274.0, 166.0), (288.0, 166.0), (281.0, 180.0)]) (Just (rgb 0.56 0.60 0.66)) C.FillNonZero (Just (strokeOf ink 0.85)))
      icDia = sketchPathItem stBox 5 (C.Path2DItem (polyCmds [(296.0, 174.0), (304.0, 182.0), (312.0, 174.0), (304.0, 166.0)]) (Just (rgb 0.56 0.60 0.66)) C.FillNonZero (Just (strokeOf ink 0.85)))
      icCir = sketchPathItem stBox 6 (C.Path2DItem (circleCmds (295.0, 158.0) 6.5 24) (Just (rgb 0.56 0.60 0.66)) C.FillNonZero (Just (strokeOf ink 0.85)))
      -- Cloud blob using Manifold's deterministic smoothBlob!
      cloudSpec = (defaultBlobSpec 19)
        { blobCenter = (195.0, 108.0), blobAspect = (36.0, 20.0)
        , blobHarmonics = 5, blobAmplitude = 0.19, blobSmoothness = 1.45
        , blobDents = [LocalDent (0.52 * pi) 0.20 0.36, LocalDent (1.48 * pi) 0.16 0.42]
        , blobSamples = 72 }
      cloudItem = sketchPathItem stBox 7 (C.Path2DItem (polyCmds (blobPoints cloudSpec)) (Just slate) C.FillNonZero (Just (strokeOf ink 1.15)))
      -- Mobile phone wireframe with cross-hatched blocks
      phoneOuter = sketchPathItem stBox 8 (C.Path2DItem (rectCmds 172.0 16.0 46.0 62.0) (Just (rgb 0.96 0.97 0.98)) C.FillNonZero (Just (strokeOf ink 1.1)))
      phoneTop   = sketchPathItem stHch 9 (C.Path2DItem (rectCmds 177.0 54.0 36.0 18.0) (Just cyan) C.FillNonZero (Just (strokeOf ink 0.75)))
      phoneMid   = sketchPathItem stHch 10 (C.Path2DItem (rectCmds 177.0 32.0 16.0 16.0) (Just amber) C.FillNonZero (Just (strokeOf ink 0.75)))
      phoneBot   = sketchPathItem stHch 11 (C.Path2DItem (rectCmds 197.0 22.0 16.0 12.0) (Just amber) C.FillNonZero (Just (strokeOf ink 0.75)))
      -- Connecting sketchy arrows
      aUp  = sketchArrow2D stBox 21 blue 1.8 Nothing (195.0, 80.0) (195.0, 91.0)
      aL   = sketchArrow2D stBox 22 blue 1.6 (Just [5.0, 4.0]) (164.0, 118.0) (128.0, 138.0)
      aR   = sketchArrow2D stBox 23 blue 1.6 (Just [5.0, 4.0]) (226.0, 118.0) (254.0, 138.0)
  tBraces <- sketchText stTxt (textSpec fontSansBold 14.0) (84.0, 165.0) (rgb 0.32 0.36 0.42) "{ }"
  tDb1    <- sketchText stTxt (textSpec fontSansReg 10.5) (50.0, 134.0) ink "Document DB"
  tDb2    <- sketchText stTxt (textSpec fontSansReg 10.5) (260.0, 134.0) ink "Object Storage"
  tCloud  <- sketchText stTxt (textSpec fontSansBold 11.0) (179.0, 104.0) ink "cloud"
  tMob    <- sketchText stTxt (textSpec fontSansReg 10.0) (179.0, 4.5) ink "Mobile"
  let items = outerFrame ++ db1 ++ db2 ++ icTri ++ icDia ++ icCir ++ cloudItem
              ++ phoneOuter ++ phoneTop ++ phoneMid ++ phoneBot ++ aUp ++ aL ++ aR
              ++ tBraces ++ tDb1 ++ tDb2 ++ tCloud ++ tMob
      body = renderOverlayBox cardW 220.0 bg (map C.OverlayPath items)
  wrapCard cardW blue
           "03  EXCALIDRAW ARCHITECTURE DIAGRAM"
           "Cylinders, smoothBlob cloud, cross-hatched mobile & sketchy arrows"
           "sketchPathItem + sketchText + smoothBlob (100% deterministic)"
           body

-- ============================================================================
-- Panel 04: Orthogonal Manifold Composition (Manifold -> sketchEuclid)
-- ============================================================================

panelManifoldSketch :: Figure
panelManifoldSketch = do
  let fig     = ptFigure themeTextbook
      ink     = fpInk (ftPalette fig)
      blueA   = rgb 0.08 0.48 0.72
      mintB   = rgb 0.22 0.68 0.56
      amber   = rgb 0.84 0.52 0.14
      specM   = (defaultBlobSpec 17)
        { blobCenter = (-1.15, 0.25), blobAspect = (1.58, 1.05), blobHarmonics = 5
        , blobAmplitude = 0.19, blobSmoothness = 1.50
        , blobDents = [LocalDent (0.50 * pi) 0.32 0.38, LocalDent (1.45 * pi) 0.28 0.42]
        , blobSamples = 96 }
      specU   = (defaultBlobSpec 31)
        { blobCenter = (-1.20, 0.20), blobAspect = (0.62, 0.42), blobHarmonics = 4
        , blobAmplitude = 0.08, blobSmoothness = 1.8, blobSamples = 64 }
      specN   = (defaultBlobSpec 29)
        { blobCenter = (1.55, -0.05), blobAspect = (1.10, 0.88), blobHarmonics = 5
        , blobAmplitude = 0.18, blobSmoothness = 1.55
        , blobDents = [LocalDent (0.95 * pi) 0.30 0.42], blobSamples = 84 }
      arrMap  = mapArrow (defaultMapArrow (-0.65, 0.25) (0.78, 0.05))
                  { maBend = 0.26, maColor = ink, maStrokeWidth = 1.15, maHeadSize = 0.20
                  , maLabel = Just "f : M \\to N", maLabelT = 0.50, maLabelOffset = 0.34 }
      rawManifold =
        smoothBlob (rgba 0.90 0.94 0.98 0.70) ink 1.25 specM
        ++ smoothBlob blueA blueA 0.85 specU
        ++ smoothBlob mintB ink 1.15 specN
        ++ arrMap
      -- One-line orthogonal sketch transformation of existing Manifold items!
      stEuM = (sketchExcalidraw 88)
        { skRoughness = 0.09, skBowing = 0.85, skStrokePasses = 2
        , skFillStyle = SketchFillHachure, skHachureGap = 0.18, skHachureWidth = 0.65
        , skNoiseFreq = 2.6 }
      skItems = sketchEuclid stEuM rawManifold
                ++ [ euCenterLabel 0.76 ink (-2.40, 1.32) "M"
                   , euCenterLabel 0.72 blueA (-1.20, 0.82) "U"
                   , euCenterLabel 0.76 ink (2.55, 0.98) "N"
                   , euCenterLabel 0.66 amber (0.0, -1.35) "\\text{sketchEuclid (smoothBlob + mapArrow)}"
                   ]
      diag = renderEuclid (euclidScene fig (-3.15, 3.15, -1.65, 1.72) (C.Viewport cardW 220.0) skItems)
  wrapCard cardW amber
           "04  ORTHOGONAL MANIFOLD SKETCH"
           "Passing MathDraw.Lab.Manifold items directly into sketchEuclid"
           "Zero changes to Manifold: smoothBlob + mapArrow -> sketchEuclid"
           diag

-- ============================================================================
-- Panel 05: Complex Hand-Drawn 3D Hidden-Line Experiment (Pure Lab Probe)
-- ============================================================================

-- Low-frequency deterministic wobble added directly in 3D surface equations
-- so Core's real 3D hidden-line silhouette itself looks hand-drawn.
torusSurfDual :: Dual -> Dual -> (Dual, Dual, Dual)
torusSurfDual u v =
  let bigR = constD 1.18 + constD 0.045 * sin (constD 3.0 * u + constD 0.4) + constD 0.025 * cos (constD 5.0 * u - constD 1.1)
      litR = constD 0.44 + constD 0.028 * sin (constD 2.0 * v + constD 1.3 * u) + constD 0.018 * cos (constD 4.0 * v - constD 2.0 * u)
      rRad = bigR + litR * cos v
  in (rRad * cos u, rRad * sin u, litR * sin v)

torusPt :: Double -> Double -> C.Pt3
torusPt u v =
  let bigR = 1.18 + 0.045 * sin (3.0 * u + 0.4) + 0.025 * cos (5.0 * u - 1.1)
      litR = 0.44 + 0.028 * sin (2.0 * v + 1.3 * u) + 0.018 * cos (4.0 * v - 2.0 * u)
      rRad = bigR + litR * cos v
  in (rRad * cos u, rRad * sin u, litR * sin v)

panel3DHiddenLineLeft :: Figure
panel3DHiddenLineLeft = do
  let vp    = C.Viewport (cardW) 208.0
      st3   = (sketchExcalidraw 101) { skRoughness = 1.0, skNoiseFreq = 0.14 }
      torus = paramSurfaceDual torusSurfDual (0.0, 2.0 * pi) (0.0, 2.0 * pi) (44, 24) (True, True)
      -- Cutting plane intersecting the torus (true 3D mutual occlusion!)
      cutPlane = paramSurfaceDual
                   (\u v -> (u, v, constD (-0.12) + constD 0.18 * u + constD 0.04 * sin (constD 2.5 * u)))
                   (-1.75, 1.75) (-1.35, 1.35) (16, 16) (False, False)
      paperMat = (matteMaterial (rgba 0.985 0.980 0.968 1.0)) { C.matShading = C.Faceted, C.matCelBands = Just 2 }
      planeMat = (matteMaterial (rgba 0.90 0.94 0.98 0.72))
        { C.matBackColor = Just (rgba 0.86 0.90 0.95 0.72), C.matTransparency = C.WholeObjectGroup }
      silVis = C.SilhouetteSpec
        (Just (strokeOf (rgb 0.10 0.12 0.16) 1.35))
        (Just (C.AboveFills (dashedStroke (rgba 0.48 0.52 0.58 0.55) 0.55 [3.0, 3.0])))
      silPln = silhouetteOutline 0.85
      -- Perturbed 3D latitude & longitude ribs via sketchCurve3D
      ribStroke = strokeOf (rgba 0.42 0.46 0.52 0.58) 0.55
      uRibs = [ line3d ribStroke (sketchCurve3D st3 (10 + i) 0.020 (\v -> torusPt (2.0 * pi * fromIntegral i / 12.0) v) (0.0, 2.0 * pi) 44)
              | i <- [0 :: Int .. 11] ]
      vRibs = [ line3d ribStroke (sketchCurve3D st3 (40 + j) 0.020 (\u -> torusPt u (2.0 * pi * fromIntegral j / 6.0)) (0.0, 2.0 * pi) 56)
              | j <- [0 :: Int .. 5] ]
      cam = cameraFrom (3.35, -3.55, 2.35) (0.0, 0.0, -0.10) 34.0
      lit = C.LightingSpec (0.4, -0.5, 0.75) 0.55 0.45
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just (rgb 0.996 0.995 0.992)) Nothing
  render3d (C.ViewSpec cam lit ren Nothing) vp $
    scene3d ( [ solid paperMat silVis torus
              , solid planeMat silPln cutPlane
              ] ++ uRibs ++ vRibs
              ++ [ label3d (0.0, -1.65, -0.78) (0.0, -4.0) (rgb 0.16 0.18 0.24) "$T^2 \\cap P$ (wobbled mesh + 3D hidden-line)" ]
            )

trefoilPt :: Double -> C.Pt3
trefoilPt t =
  let x = 0.56 * (sin t + 2.0 * sin (2.0 * t))
      y = 0.56 * (cos t - 2.0 * cos (2.0 * t))
      z = -0.52 * sin (3.0 * t)
  in (x, y, z)

wobblySphereDual :: Dual -> Dual -> (Dual, Dual, Dual)
wobblySphereDual u v =
  let r = constD 0.88 + constD 0.032 * sin (constD 3.0 * u) * sin (constD 2.0 * v)
            + constD 0.022 * cos (constD 4.0 * v + u)
  in (r * sin v * cos u, r * sin v * sin u, r * cos v)

wobblySpherePt :: Double -> Double -> C.Pt3
wobblySpherePt u v =
  let r = 0.88 + 0.032 * sin (3.0 * u) * sin (2.0 * v) + 0.022 * cos (4.0 * v + u)
  in (r * sin v * cos u, r * sin v * sin u, r * cos v)

panel3DHiddenLineRight :: Figure
panel3DHiddenLineRight = do
  let vp     = C.Viewport (cardW) 208.0
      st3    = (sketchExcalidraw 202) { skRoughness = 1.0, skNoiseFreq = 0.16 }
      sph    = paramSurfaceDual wobblySphereDual (0.0, 2.0 * pi) (0.006, pi - 0.006) (36, 22) (True, False)
      sphMat = (matteMaterial (rgba 0.96 0.97 0.99 0.86))
        { C.matBackColor = Just (rgba 0.92 0.94 0.97 0.86), C.matTransparency = C.WholeObjectGroup }
      silSph = C.SilhouetteSpec
        (Just (strokeOf (rgb 0.12 0.14 0.18) 1.30))
        (Just (C.AboveFills (dashedStroke (rgba 0.50 0.54 0.60 0.50) 0.50 [3.0, 3.0])))
      ribSt  = strokeOf (rgba 0.46 0.50 0.58 0.52) 0.50
      merids = [ line3d ribSt (sketchCurve3D st3 (70 + i) 0.016 (\v -> wobblySpherePt (pi * fromIntegral i / 5.0) v) (0.08, pi - 0.08) 36)
               | i <- [0 :: Int .. 4] ]
      parals = [ line3d ribSt (sketchCurve3D st3 (90 + j) 0.016 (\u -> wobblySpherePt u (pi * fromIntegral j / 5.0)) (0.0, 2.0 * pi) 44)
               | j <- [1 :: Int .. 4] ]
      -- Double-pass sketched trefoil knot weaving in front of & behind the sphere!
      knot1  = line3d (strokeOf (rgb 0.10 0.28 0.66) 2.15)
                 (sketchCurve3D st3 301 0.028 trefoilPt (0.0, 2.0 * pi) 120)
      knot2  = line3d (strokeOf (rgba 0.10 0.28 0.66 0.65) 1.25)
                 (sketchCurve3D st3 302 0.042 trefoilPt (0.0, 2.0 * pi) 120)
      cam = cameraFrom (3.40, -3.50, 2.15) (0.0, 0.0, -0.12) 34.0
      lit = C.LightingSpec (0.45, -0.50, 0.72) 0.52 0.48
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just (rgb 0.996 0.995 0.992)) Nothing
  render3d (C.ViewSpec cam lit ren Nothing) vp $
    scene3d ([ solid sphMat silSph sph, knot1, knot2 ] ++ merids ++ parals
             ++ [ label3d (0.0, -1.65, -0.82) (0.0, -4.0) (rgb 0.16 0.18 0.24) "$S^2$ + double-pass trefoil knot (3D occlusion)" ])

panel3DProbe :: Figure
panel3DProbe =
  wrapCard fullW (rgb 0.26 0.22 0.56)
           "05  COMPLEX 3D HIDDEN-LINE SKETCH PROBE (ZERO CORE CHANGES)"
           "Wobbled Dual meshes + sketchCurve3D ribs under Core HiddenLine occlusion — probing what Core lacks"
           "Lab-only 3D probe: real occlusion works, but Core silhouette cannot yet export 2D [PathCmd] for double-stroke / 2D hatch"
           (hstackSepM gapPt [panel3DHiddenLineLeft, panel3DHiddenLineRight])

-- ============================================================================
-- Full Five-Panel Poster Assembly
-- ============================================================================

figure :: Figure
figure =
  vstackSepM gapPt
    [ buildMasthead
    , hstackSepM gapPt [panelPrimitives, panelTypography]
    , hstackSepM gapPt [panelArchitecture, panelManifoldSketch]
    , panel3DProbe
    ]
