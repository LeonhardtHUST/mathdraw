module Main (main) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Environment (getArgs)
import System.Exit (exitFailure)

pageW, pageH :: Double
pageW = 660.0
pageH = 650.0

pageBgColor, cardFill, cardBorder, inkDark, inkMuted, accentBlue, accentRed, accentTeal, guideGray :: Color
pageBgColor = Color 0.975 0.978 0.985 1.0
cardFill    = Color 1.0   1.0   1.0   1.0
cardBorder  = Color 0.82  0.85  0.90  1.0
inkDark     = Color 0.12  0.14  0.18  1.0
inkMuted    = Color 0.42  0.46  0.54  1.0
accentBlue  = Color 0.16  0.42  0.76  1.0
accentRed   = Color 0.78  0.22  0.24  1.0
accentTeal  = Color 0.10  0.52  0.48  1.0
guideGray   = Color 0.72  0.76  0.82  1.0

rectCmds :: Double -> Double -> Double -> Double -> [PathCmd]
rectCmds x y w h =
  [ MoveTo (x, y)
  , LineTo (x + w, y)
  , LineTo (x + w, y + h)
  , LineTo (x, y + h)
  , ClosePath
  ]

lineCmds :: Pt2 -> Pt2 -> [PathCmd]
lineCmds a b = [MoveTo a, LineTo b]

fillRect :: Color -> Maybe StrokeStyle -> Double -> Double -> Double -> Double -> OverlayNode
fillRect col mStroke x y w h =
  OverlayPath (Path2DItem (rectCmds x y w h) (Just col) FillNonZero mStroke)

strokeRect :: StrokeStyle -> Double -> Double -> Double -> Double -> OverlayNode
strokeRect st x y w h =
  OverlayPath (Path2DItem (rectCmds x y w h) Nothing FillNonZero (Just st))

strokeSeg :: StrokeStyle -> Pt2 -> Pt2 -> OverlayNode
strokeSeg st a b =
  OverlayPath (Path2DItem (lineCmds a b) Nothing FillNonZero (Just st))

latinFont :: FontSpec
latinFont = FontSpec BundledFont 0 []

findFont :: [(FilePath, Int)] -> FontSpec -> IO FontSpec
findFont [] fallback = pure fallback
findFont ((fp, idx) : rest) fallback = do
  ok <- doesFileExist fp
  if ok then pure (FontSpec (FontFile fp) idx []) else findFont rest fallback

loadDemoFonts :: IO (FontSpec, FontSpec, FontSpec)
loadDemoFonts = do
  tt <- findFont
    [ ("/usr/share/fonts/TTF/DejaVuSansMono.ttf", 0)
    , ("/usr/share/fonts/noto/NotoSansMono-Regular.ttf", 0)
    , ("/usr/share/fonts/liberation/LiberationMono-Regular.ttf", 0)
    , ("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 0)
    , ("/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf", 0)
    ] latinFont
  cjk <- findFont
    [ ("/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", 2)
    , ("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", 2)
    ] (FontSpec (FontFile "assets/text/Han.otf") 0 [])
  ar <- findFont
    [ ("/usr/share/fonts/noto/NotoNaskhArabic-Regular.ttf", 0)
    , ("/usr/share/fonts/noto/NotoSansArabic-Regular.ttf", 0)
    , ("/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf", 0)
    , ("/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf", 0)
    ] (FontSpec (FontFile "assets/text/Arabic.ttf") 0 [])
  pure (tt, cjk, ar)

textSpec :: FontSpec -> Maybe TextDirection -> Double -> TextSpec
textSpec f dir sz = TextSpec f (ShapingSpec [] Nothing Nothing dir) sz

placeLabel :: TextSpec -> Double -> Color -> Double -> Double -> String -> Draw [OverlayNode]
placeLabel ts maxW col x topY str = do
  wt <- wrapText ts ((defaultParagraph maxW) { paraHyphenation = False }) str
  let by = topY - paraHeightPt (wrappedMetrics wt)
  overlayNodes <$> overlayWrappedText col (x, by) wt

placeBlockTopLeft
  :: TextSpec -> ParagraphSpec -> Color -> Double -> Double -> Bool -> String
  -> Draw (ParagraphMetrics, [OverlayNode])
placeBlockTopLeft ts ps col x topY showMaxGuide str = do
  wt <- wrapText ts ps str
  let m = wrappedMetrics wt
      by = topY - paraHeightPt m
  layer <- overlayWrappedText col (x, by) wt
  let logicalBox = strokeRect (strokeSolid (Color 0.84 0.89 0.96 1.0) 0.6) x by (paraWidthPt m) (paraHeightPt m)
      maxGuide =
        [ strokeSeg (strokeDashed guideGray 0.6 3.0 2.5)
            (x + paraMaxWidthPt ps, by - 4.0) (x + paraMaxWidthPt ps, topY + 4.0)
        | showMaxGuide
        ]
  pure (m, [logicalBox] ++ maxGuide ++ overlayNodes layer)

placeBlockTopRight
  :: TextSpec -> ParagraphSpec -> Color -> Double -> Double -> String
  -> Draw (ParagraphMetrics, [OverlayNode])
placeBlockTopRight ts ps col rightX topY str = do
  wt <- wrapText ts ps str
  let m = wrappedMetrics wt
      bx = rightX - paraWidthPt m
      by = topY - paraHeightPt m
  layer <- overlayWrappedText col (bx, by) wt
  let logicalBox = strokeRect (strokeSolid (Color 0.86 0.92 0.90 1.0) 0.6) bx by (paraWidthPt m) (paraHeightPt m)
      maxGuide = strokeSeg (strokeDashed guideGray 0.6 3.0 2.5)
                   (rightX - paraMaxWidthPt ps, by - 4.0) (rightX - paraMaxWidthPt ps, topY + 4.0)
      rightEdge = strokeSeg (strokeSolid accentTeal 0.8) (rightX, by - 4.0) (rightX, topY + 4.0)
  pure (m, [logicalBox, maxGuide, rightEdge] ++ overlayNodes layer)

sectionCard :: Double -> Double -> Double -> Double -> String -> Draw [OverlayNode]
sectionCard x y w h title = do
  let bg = fillRect cardFill (Just (strokeSolid cardBorder 0.8)) x y w h
      headerBar = fillRect (Color 0.94 0.96 0.99 1.0) Nothing (x + 0.4) (y + h - 22.0) (w - 0.8) 21.6
  titleNodes <- placeLabel (textSpec latinFont Nothing 9.2) (w - 18.0)
                  accentBlue (x + 10.0) (y + h - 6.0) title
  pure ([bg, headerBar] ++ titleNodes)

buildDemo :: (FontSpec, FontSpec, FontSpec) -> FilePath -> FilePath -> Draw ()
buildDemo (ttFont, cjkFont, arabicFont) pdfPath svgPath = do
  let pageBg = fillRect pageBgColor Nothing 0 0 pageW pageH

  bannerTitle <- placeLabel (textSpec latinFont Nothing 13.5) 620.0
                   inkDark 20.0 (pageH - 14.0)
                   "MathDraw.Plain wrapText Demo (Core RPC v15: SMAWK OptimalFit + TeX Hyphenation)"
  bannerSub   <- placeLabel (textSpec latinFont Nothing 8.5) 620.0
                   inkMuted 20.0 (pageH - 32.0)
                   "Default TeX Liang hyphenation (English, Mixed CJK-English, ttfamily monospace), OptimalFit vs FirstFit, Arabic RTL, and metrics."

  -- Row 1 (y = 418..600, h = 182)
  -- Panel 1 (Top-Left): English Hyphenation ON (default) vs OFF
  let p1x = 20.0; p1y = 418.0; p1w = 305.0; p1h = 182.0
  card1 <- sectionCard p1x p1y p1w p1h "1. English Hyphenation: ON (default) vs OFF"
  let hyphSample = "Differential geometry investigates extraordinary Riemannian parameterizations and characteristic decompositions."
      enSpec     = textSpec latinFont Nothing 8.8
      hColW      = 126.0
  lblHyphOn  <- placeLabel (textSpec latinFont Nothing 7.8) 140.0 accentBlue (p1x + 12.0) (p1y + p1h - 29.0) "hyphenation = True (default)"
  (_, blkHyphOn) <- placeBlockTopLeft enSpec (defaultParagraph hColW)
                      inkDark (p1x + 12.0) (p1y + p1h - 44.0) True hyphSample
  lblHyphOff <- placeLabel (textSpec latinFont Nothing 7.8) 140.0 accentRed (p1x + 160.0) (p1y + p1h - 29.0) "hyphenation = False"
  (_, blkHyphOff) <- placeBlockTopLeft enSpec ((defaultParagraph hColW) { paraHyphenation = False })
                       inkDark (p1x + 160.0) (p1y + p1h - 44.0) True hyphSample

  -- Panel 2 (Top-Right): Mixed Chinese + English Hyphenation & TeX Blank-Line Collapse
  let p2x = 335.0; p2y = 418.0; p2w = 305.0; p2h = 182.0
  card2 <- sectionCard p2x p2y p2w p2h "2. Mixed Chinese-English Hyphenation & TeX Collapse"
  let mixText =
        "在微分几何中，extraordinary Riemannian parameterizations 与 differential 拓扑结构常需要中英文混合断行，同时兼顾中文标点避头尾。\n\n\n"
        ++ "连续空行按类 TeX 规则折叠为单个空行。"
      cjkSpec = textSpec cjkFont Nothing 9.2
      cjkPara = (defaultParagraph 222.0)
                  { paraLineHeightFactor = 1.1
                  , paraParagraphGapPt   = 6.0
                  }
  lblMix <- placeLabel (textSpec latinFont Nothing 7.6) 280.0 inkMuted (p2x + 12.0) (p2y + p2h - 29.0)
              "NotoSansCJK + hypher (default True) + TeX parskip = 6pt (\\n\\n\\n -> 1 \\par)"
  (_, blkMix) <- placeBlockTopLeft cjkSpec cjkPara inkDark (p2x + 14.0) (p2y + p2h - 45.0) True mixText

  -- Row 2 (y = 218..404, h = 186)
  -- Panel 3 (Mid-Left): ttfamily (DejaVu Sans Mono) Hyphenation ON vs OFF
  let p3x = 20.0; p3y = 218.0; p3w = 305.0; p3h = 186.0
  card3 <- sectionCard p3x p3y p3w p3h "3. Monospace (ttfamily): DejaVu Sans Mono Hyphenation"
  let ttSample = "Deterministic characteristic triangulations simplify computational representations automatically."
      ttSpec   = textSpec ttFont Nothing 8.2
      ttColW   = 128.0
  lblTtOn  <- placeLabel (textSpec latinFont Nothing 7.8) 140.0 accentBlue (p3x + 12.0) (p3y + p3h - 29.0) "ttfamily + hyphenation = True"
  (_, blkTtOn) <- placeBlockTopLeft ttSpec (defaultParagraph ttColW)
                    inkDark (p3x + 12.0) (p3y + p3h - 44.0) True ttSample
  lblTtOff <- placeLabel (textSpec latinFont Nothing 7.8) 140.0 accentRed (p3x + 160.0) (p3y + p3h - 29.0) "ttfamily + hyphenation = False"
  (_, blkTtOff) <- placeBlockTopLeft ttSpec ((defaultParagraph ttColW) { paraHyphenation = False })
                     inkDark (p3x + 160.0) (p3y + p3h - 44.0) True ttSample

  -- Panel 4 (Mid-Right): OptimalFit vs FirstFit (hyphenation = False)
  let p4x = 335.0; p4y = 218.0; p4w = 305.0; p4h = 186.0
  card4 <- sectionCard p4x p4y p4w p4h "4. OptimalFit (SMAWK) vs FirstFit (Greedy)"
  let optSample = "textwrap: an efficient and powerful library for wrapping text across multiple lines."
      optSpec   = textSpec latinFont Nothing 9.2
      optColW   = 118.0
  lblOpt <- placeLabel (textSpec latinFont Nothing 7.8) 136.0 accentBlue (p4x + 12.0) (p4y + p4h - 29.0) "OptimalFit (max = 118pt)"
  (_, blkOpt) <- placeBlockTopLeft optSpec ((defaultParagraph optColW) { paraHyphenation = False })
                   inkDark (p4x + 12.0) (p4y + p4h - 44.0) True optSample
  lblGreedy <- placeLabel (textSpec latinFont Nothing 7.8) 136.0 accentRed (p4x + 158.0) (p4y + p4h - 29.0) "FirstFit (max = 118pt)"
  (_, blkGreedy) <- placeBlockTopLeft optSpec ((defaultParagraph optColW) { paraAlgorithm = WrapFirstFit, paraHyphenation = False })
                      inkDark (p4x + 158.0) (p4y + p4h - 44.0) True optSample

  -- Row 3 (y = 18..204, h = 186)
  -- Panel 5 (Bottom-Left): Arabic RTL
  let p5x = 20.0; p5y = 18.0; p5w = 305.0; p5h = 186.0
  card5 <- sectionCard p5x p5y p5w p5h "5. Arabic (RTL): RightToLeft Shaping & AlignRight"
  let arText =
        "تحتاج الرسوم الرياضية والخرائط الذهنية إلى تخطيط نصوص دقيق يوازن طول الأسطر تلقائيا.\n\n"
        ++ "يحافظ التشكيل العربي على اتصال الحروف ومحاذاتها لليمين."
      arSpec = textSpec arabicFont (Just RightToLeft) 10.8
      arPara = (defaultParagraph 265.0)
                 { paraAlign = AlignRight
                 , paraLineHeightFactor = 1.15
                 }
  lblAr <- placeLabel (textSpec latinFont Nothing 7.6) 280.0 inkMuted (p5x + 12.0) (p5y + p5h - 29.0)
             "RightToLeft + AlignRight (teal = right anchor, dashed = max_width)"
  (_, blkAr) <- placeBlockTopRight arSpec arPara inkDark (p5x + p5w - 16.0) (p5y + p5h - 46.0) arText

  -- Panel 6 (Bottom-Right): Alignment & Baseline / Ink Metrics
  let p6x = 335.0; p6y = 18.0; p6w = 305.0; p6h = 186.0
  card6 <- sectionCard p6x p6y p6w p6h "6. AlignLeft / Center / Right & Baseline / Ink Metrics"
  let alignSample = "Compact node\nwith balanced\nwrapped lines"
      aSpec = textSpec latinFont Nothing 8.8
      aW = 84.0
  lblL <- placeLabel (textSpec latinFont Nothing 7.8) aW accentBlue (p6x + 12.0) (p6y + p6h - 29.0) "AlignLeft"
  (_, blkL) <- placeBlockTopLeft aSpec ((defaultParagraph aW) { paraAlign = AlignLeft })
                 inkDark (p6x + 12.0) (p6y + p6h - 44.0) False alignSample

  lblC <- placeLabel (textSpec latinFont Nothing 7.8) aW accentTeal (p6x + 110.0) (p6y + p6h - 29.0) "AlignCenter"
  (_, blkC) <- placeBlockTopLeft aSpec ((defaultParagraph aW) { paraAlign = AlignCenter })
                 inkDark (p6x + 110.0) (p6y + p6h - 44.0) False alignSample

  lblR <- placeLabel (textSpec latinFont Nothing 7.8) aW accentRed (p6x + 208.0) (p6y + p6h - 29.0) "AlignRight"
  (_, blkR) <- placeBlockTopLeft aSpec ((defaultParagraph aW) { paraAlign = AlignRight })
                 inkDark (p6x + 208.0) (p6y + p6h - 44.0) False alignSample

  let metricX = p6x + 14.0
      metricTopY = p6y + 72.0
      metricSpec = textSpec latinFont Nothing 9.8
      metricPara = (defaultParagraph 222.0) { paraAlign = AlignCenter, paraLineHeightFactor = 1.2 }
  (metricPm, metricBlk) <- placeBlockTopLeft metricSpec metricPara inkDark metricX metricTopY False
                       "Typographic metrics: first & last baselines (blue/red)\nand exact union ink box (teal dashed)."
  let mBy = metricTopY - paraHeightPt metricPm
      bFirst = strokeSeg (strokeSolid accentBlue 0.7)
                 (metricX - 4.0, mBy + paraFirstBaselineY metricPm) (metricX + paraWidthPt metricPm + 4.0, mBy + paraFirstBaselineY metricPm)
      bLast  = strokeSeg (strokeSolid accentRed 0.7)
                 (metricX - 4.0, mBy + paraLastBaselineY metricPm) (metricX + paraWidthPt metricPm + 4.0, mBy + paraLastBaselineY metricPm)
      inkBox = case paraInk metricPm of
        Just (ix0, iy0, ix1, iy1) ->
          [strokeRect (strokeDashed accentTeal 0.7 2.5 2.0) (metricX + ix0) (mBy + iy0) (ix1 - ix0) (iy1 - iy0)]
        Nothing -> []

  let allNodes = concat
        [ [pageBg]
        , bannerTitle, bannerSub
        , card1, lblHyphOn, blkHyphOn, lblHyphOff, blkHyphOff
        , card2, lblMix, blkMix
        , card3, lblTtOn, blkTtOn, lblTtOff, blkTtOff
        , card4, lblOpt, blkOpt, lblGreedy, blkGreedy
        , card5, lblAr, blkAr
        , card6, lblL, blkL, lblC, blkC, lblR, blkR
        , metricBlk, [bFirst, bLast], inkBox
        ]
      scene = overlayNode (overlayFromNodes allNodes)
      vp = Viewport pageW pageH
      viewSpec = defaultView { viewTuning = Just (defaultTuning { tunPanelBorderWidthPt = 0.0 }) }

  panel <- renderScene viewSpec vp scene
  pdf pdfPath panel
  shipoutSvg svgPath defaultSvgSpec panel

main :: IO ()
main = do
  args <- getArgs
  createDirectoryIfMissing True "review"
  fonts <- loadDemoFonts
  let (pdfPath, svgPath, runAction) = case args of
        [s, p, g] -> (p, g, runMathDraw s (buildDemo fonts p g))
        _         -> ("review/wrap_text_demo.pdf", "review/wrap_text_demo.svg", runMathDrawDefault (buildDemo fonts "review/wrap_text_demo.pdf" "review/wrap_text_demo.svg"))
  res <- runAction
  case res of
    Right () -> putStrLn ("Rendered " ++ pdfPath ++ " and " ++ svgPath)
    Left err -> do
      putStrLn ("WrapTextDemo failed: " ++ show err)
      exitFailure
