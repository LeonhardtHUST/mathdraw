-- | Hand-drawn shapes, glyphs and projected ink on one five-panel poster.
module SketchShowcase
  ( figure
  ) where

import qualified MathDraw.Core as C
import BoxTransformShowcase (torusView, knotView, penWash)
import MathDraw.Lab
import qualified MathDraw.Lab.Formula as F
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
          "MathDraw.Lab.Sketch: deterministic Rough.js strokes, even-odd hachure, arbitrary font outlines, and projected ink"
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
panelPrimitives = C.withScope (C.TransferToParent C.boxResources) $ do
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
      yTop = 218.0
      yBot = 106.0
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
      skNodes   =
        (  sketchPathItem stHach  1 (mkSk sRectBot mintH)
        ++ sketchPathItem stCross 2 (mkSk sCirBot  skyH)
        ++ sketchPathItem stZig   3 (mkSk sTriBot  amberH)
        ++ sketchPathItem stSolid 4 (mkSk sStarBot (rgba 0.88 0.46 0.46 0.45))
        )
      divider = C.OverlayPath (C.Path2DItem [C.MoveTo (18.0, 190.0), C.LineTo (372.0, 190.0)]
                  Nothing C.FillNonZero (Just (dashedStroke divCol 0.8 [5.0, 4.0])))
  l1 <- stampText fontSansReg 20.0 282.0 9.5 dimTxt "Original geometry (Path2DItem)"
  l2 <- stampText fontSansReg 20.0 172.0 9.5 dimTxt "sketchPathItem: Hachure | CrossHatch | ZigZag | Solid"
  lA <- stampText fontMono 36.0  85.0 7.2 mintH  "Hachure"
  lB <- stampText fontMono 120.0 85.0 7.2 skyH   "CrossHatch"
  lC <- stampText fontMono 218.0 85.0 7.2 amberH "ZigZag"
  lD <- stampText fontMono 314.0 85.0 7.2 coralH "Solid"
  regions <- regionRow
  let nodes = origNodes ++ [divider] ++ skNodes ++ [l1,l2,lA,lB,lC,lD] ++ regions
  wrapCard cardW (rgb 0.18 0.65 0.56)
           "01  ORIGINAL VS SKETCH PRIMITIVES"
           "Hachure, crosshatch, zigzag and solid fills"
           "sketchPathItem for paths / sketchRegion for Boolean results"
           (renderOverlayBox cardW 302 bg nodes)

regionRow :: C.Draw [C.OverlayNode]
regionRow = do
  let palette = [rgb 0.42 0.78 0.68, rgb 0.46 0.72 0.94, rgb 0.92 0.70 0.32, rgb 0.94 0.51 0.51]
      ops = [(C.RegionUnion,"Union"), (C.RegionIntersect,"Intersection"),
             (C.RegionDifference,"Difference"), (C.RegionXor,"XOR")]
      header = rgb 0.65 0.68 0.72
      divider = C.OverlayPath (C.Path2DItem [C.MoveTo (18,69), C.LineTo (372,69)]
                Nothing C.FillNonZero (Just (dashedStroke (rgb 0.30 0.33 0.38) 0.8 [5,4])))
      style = (sketchPencil 24) {skHachureGap=2.8, skHachureWidth=0.8, skStrokePasses=1}
      disk x = C.regionFromPath C.FillNonZero (C.AssetFlattenSpec 12) (circleCmds (x,32) 15.5 64)
      example (x,ink,(op,label)) = do
        a <- disk (x-7)
        b <- disk (x+7)
        region <- C.regionBool op a b
        hatched <- sketchRegion style 12 (Just ink) (Just (strokeOf ink 1.05)) region
        text <- stampText fontMono (x - 2.16 * fromIntegral (length label)) 5.5 7.2 ink label
        pure (text : hatched)
  heading <- stampText fontSansReg 20 54 9.5 header "Boolean regions with clipped hatching"
  samples <- mapM example (zip3 [57,146,235,330] palette ops)
  pure (divider : heading : concat samples)

-- ============================================================================
-- Panel 02: Arbitrary Font Outline Sketching (No Hand-Drawn Font File Needed)
-- ============================================================================

panelTypography :: Figure
panelTypography = C.withScope (C.TransferToParent C.boxResources) $ do
  let bg     = rgb 0.995 0.992 0.982
      ink    = rgb 0.12 0.14 0.20
      cobalt = rgb 0.10 0.34 0.68
      carm   = rgb 0.74 0.18 0.22
      teal   = rgb 0.08 0.48 0.44
      plum   = rgb 0.46 0.20 0.58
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
      stArab   = (sketchTitleHatch 64) {skRoughness=0.75, skGlyphJitter=0.90, skStrokePasses=1,
                                        skHachureGap=1.45, skHachureWidth=0.36}
      stHat    = (sketchTitleHatch 99) { skRoughness = 1.10, skGlyphJitter = 0.90, skStrokePasses = 2, skHachureGap = 2.5, skHachureWidth = 0.60 }
      stOut    = (sketchTitleHatch 77) { skGlyphMode = GlyphOutlineOnly, skRoughness = 1.10, skGlyphJitter = 0.95, skStrokePasses = 2 }
  lbl1   <- stampText fontMono 16.0 284.0 7.2 cobalt "A. GlyphWobble: Mixed Latin + CJK (NotoSansCJK-Bold SC)"
  (_, wobIts) <- sketchText stWob PerGlyph tsCjkWob (16.0, 261.0) cobalt "Smooth 流形 & 拓扑空间 (Manifolds)"
  lbl2   <- stampText fontMono 16.0 235.0 7.2 carm "B. GlyphHatch: Even-Odd Hole-Preserving Latin + CJK"
  (_, hatLat) <- sketchText stHat PerGlyph tsLatHat (16.0, 200.0) carm "EXCALIDRAW"
  (_, hatCjk) <- sketchText stHat PerGlyph tsCjkHat (246.0, 201.0) teal "手绘数学"
  lbl3   <- stampText fontMono 16.0 175.0 7.2 plum "C. RTL: Joined Arabic run and individual Hebrew glyphs"
  (_, arabIt) <- sketchText stArab JoinedRun tsArab (20.0, 144.0) plum "الرياضيات والهندسة"
  (_, hebrIt) <- sketchText stHat PerGlyph tsHebr (232.0, 145.0) cobalt "מתמטיקה"
  lbl4   <- stampText fontMono 16.0 117.0 7.2 ink "D. GlyphOutlineOnly: Hollow Hand-Drawn Multi-Script Poster"
  (_, outLat) <- sketchText stOut PerGlyph (textSpec fontSansBold 16.5) (16.0, 89.0) ink "MATHDRAW 2026"
  (_, outCjk) <- sketchText stOut PerGlyph tsCjkOut (194.0, 89.5) ink "中英与RTL手绘"
  maths <- formulaRow ruleC
  let rules =
        [ C.OverlayPath (C.Path2DItem [C.MoveTo (16.0, y), C.LineTo (374.0, y)] Nothing C.FillNonZero (Just (strokeOf ruleC 0.6)))
        | y <- [248.0, 188.0, 130.0] ]
      nodes = rules ++ [lbl1] ++ wobIts ++ [lbl2] ++ hatLat ++ hatCjk
              ++ [lbl3] ++ arabIt ++ hebrIt ++ [lbl4] ++ outLat ++ outCjk ++ maths
  wrapCard cardW carm
           "02  ARBITRARY FONT OUTLINE SKETCHING"
           "Latin, CJK, Arabic, Hebrew and handwritten mathematics"
           "sketchText (PerGlyph / JoinedRun) and sketchFormula"
           (renderOverlayBox cardW 302 bg nodes)

formulaRow :: C.Color -> C.Draw [C.OverlayNode]
formulaRow ruleC = do
  asset <- F.latex "$\\displaystyle\\int_0^\\infty e^{-x^2}\\,dx=\\frac{\\sqrt{\\pi}}{2}$"
  let (w,h) = C.assetSizePt asset
      scale = min (146 / w) (36 / h)
      width = w * scale
      height = h * scale
      ink = rgb 0.10 0.34 0.68
      y = 26 - height / 2
      stamp = C.StampedAsset2D 0 0 width height asset (Just ink)
      formula = F.Formula (F.InkOnly width height) [F.FormulaStamp stamp]
      original = C.OverlayStamp stamp {C.stampXPt=100-width/2, C.stampYPt=y, C.stampColor=Just inkBlack}
      divider = C.OverlayPath (C.Path2DItem [C.MoveTo (16,69), C.LineTo (374,69)]
                  Nothing C.FillNonZero (Just (strokeOf ruleC 0.6)))
      arrow = sketchArrow2D (sketchPencil 257) 1 ink 1.1 Nothing (181,26) (209,26)
      pen = (sketchGlyph 29) {skRoughness=0.72, skGlyphJitter=0.88}
  label <- stampText fontMono 16 55 7.2 ink "E. Gaussian integral: LaTeX to handwritten mathematics"
  written <- sketchFormula pen (290-width/2,y) (12 * scale) formula
  pure ([divider,label,original] ++ map C.OverlayPath arrow ++ written)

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

cylinderNodes :: SketchStyle -> Int -> C.Pt2 -> Double -> Double -> C.Color -> C.Color -> [C.OverlayNode]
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
  in map C.OverlayPath (bodyFill ++ botFill ++ sides ++ botStr) ++ topItem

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
  (_, tBraces) <- sketchText stTxt PerGlyph (textSpec fontSansBold 14.0) (84.0, 165.0) (rgb 0.32 0.36 0.42) "{ }"
  (_, tDb1) <- sketchText stTxt PerGlyph (textSpec fontSansReg 10.5) (50.0, 134.0) ink "Document DB"
  (_, tDb2) <- sketchText stTxt PerGlyph (textSpec fontSansReg 10.5) (260.0, 134.0) ink "Object Storage"
  (_, tCloud) <- sketchText stTxt PerGlyph (textSpec fontSansBold 11.0) (179.0, 104.0) ink "cloud"
  (_, tMob) <- sketchText stTxt PerGlyph (textSpec fontSansReg 10.0) (179.0, 4.5) ink "Mobile"
  let items = outerFrame ++ db1 ++ db2 ++ icTri ++ icDia ++ icCir ++ cloudItem
              ++ phoneOuter ++ phoneTop ++ phoneMid ++ phoneBot ++ map C.OverlayPath (aUp ++ aL ++ aR)
              ++ tBraces ++ tDb1 ++ tDb2 ++ tCloud ++ tMob
      body = renderOverlayBox cardW 220.0 bg items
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
-- Panel 05: the exact surfaces supply visibility, then a local pen edits the result.
-- ============================================================================

projectedInk :: Figure
projectedInk =
  let vp = C.Viewport cardW 208
      draw source = source >>= C.transformBox (penWash ((sketchPencil 917) {skRoughness=1.2}))
  in wrapCard fullW (rgb 0.26 0.22 0.56)
       "05  PROJECTED INK"
       "Hand-drawn visible outlines and curves over the original shading"
       "Left: a torus and a glass section. Right: two dashed pens on opposite sides of the transparent fill."
       (hstackSepM gapPt [draw (torusView vp), draw (knotView vp (-pi/3))])

-- ============================================================================
-- Full Five-Panel Poster Assembly
-- ============================================================================

figure :: Figure
figure =
  vstackSepM gapPt
    [ buildMasthead
    , hstackSepM gapPt [panelPrimitives, panelTypography]
    , hstackSepM gapPt [panelArchitecture, panelManifoldSketch]
    , projectedInk
    ]
