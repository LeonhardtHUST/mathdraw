-- Multilingual bidirectional paragraph typesetting: Chinese (CJK) + Arabic (RTL) + English (LTR).
module BidiParagraphDemo
  ( figure
  , study
  ) where

import Control.Monad (forM)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (Figure)
import System.Directory (doesFileExist)
import System.IO.Unsafe (unsafePerformIO)
import TextCommon

data ScriptKind = Han | Arab | Latn deriving (Eq)

data Token = Token ScriptKind String

data ShapedToken = ShapedToken
  { stKind :: ScriptKind
  , stRun  :: C.GlyphRun
  , stAdv  :: Double
  }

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
            [ "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc"
            , "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
            ]
            "assets/text/Han.otf"
      idx = if p == "assets/text/Han.otf" then 0 else 2
  in C.FontSpec (C.FontFile p) idx []

fontArab :: C.FontSpec
fontArab =
  let p = firstExisting
            [ "/usr/share/fonts/noto/NotoSansArabic-Regular.ttf"
            , "/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf"
            , "/usr/share/fonts/noto/NotoNaskhArabic-Regular.ttf"
            , "/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf"
            ]
            "assets/text/Arabic.ttf"
  in C.FontSpec (C.FontFile p) 0 []

fontLatn :: C.FontSpec
fontLatn =
  let p = firstExisting
            [ "/usr/share/fonts/noto/NotoSans-Regular.ttf"
            , "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"
            ]
            ""
  in if null p
       then C.FontSpec C.BundledFont 0 []
       else C.FontSpec (C.FontFile p) 0 []

specFor :: ScriptKind -> Double -> C.TextSpec
specFor Han  sz = C.TextSpec fontHan  (C.ShapingSpec [] (Just "zh-Hans") (Just "Hani") (Just C.LeftToRight)) sz
specFor Arab sz = C.TextSpec fontArab (C.ShapingSpec [] (Just "ar")      (Just "Arab") (Just C.RightToLeft)) sz
specFor Latn sz = C.TextSpec fontLatn (C.ShapingSpec [] (Just "en")      (Just "Latn") (Just C.LeftToRight)) sz

colorFor :: ScriptKind -> C.Color
colorFor Han  = navy
colorFor Latn = teal
colorFor Arab = gold

shapeTok :: Double -> Token -> C.Draw ShapedToken
shapeTok sz (Token k s) = do
  run <- C.shapeText (specFor k sz) s
  pure (ShapedToken k run (advance run))

wrapTokens :: Double -> Double -> [ShapedToken] -> [[ShapedToken]]
wrapTokens maxW gap = go [] 0.0
  where
    go cur _ [] = [reverse cur | not (null cur)]
    go cur w (t : ts)
      | null cur = go [t] (stAdv t) ts
      | w + gap + stAdv t <= maxW = go (t : cur) (w + gap + stAdv t) ts
      | otherwise = reverse cur : go [t] (stAdv t) ts

-- Layout a wrapped LTR-base paragraph left-aligned at x0, first baseline y0.
layoutLTR :: Double -> Double -> Double -> Double -> [[ShapedToken]] -> C.Draw [C.StampedAsset2D]
layoutLTR x0 y0 leading gap lns = concat <$> forM (zip [0 :: Int ..] lns) placeLine
  where
    placeLine (idx, toks) =
      let y = y0 - fromIntegral idx * leading
          xs = scanl (\x t -> x + stAdv t + gap) x0 toks
      in mapM (\(x, t) -> stamp (colorFor (stKind t)) (x, y) (stRun t)) (zip xs toks)

-- Layout a wrapped RTL-base paragraph right-aligned at xRight, first baseline y0.
-- Tokens are placed visually right-to-left along each line while embedded LTR runs
-- keep their internal left-to-right glyph order.
layoutRTL :: Double -> Double -> Double -> Double -> [[ShapedToken]] -> C.Draw [C.StampedAsset2D]
layoutRTL xRight y0 leading gap lns = concat <$> forM (zip [0 :: Int ..] lns) placeLine
  where
    placeLine (idx, toks) =
      let y = y0 - fromIntegral idx * leading
          step x t = x - stAdv t - gap
          xEnds = scanl step xRight toks
      in mapM (\(xEnd, t) -> stamp (colorFor (stKind t)) (xEnd - stAdv t, y) (stRun t)) (zip xEnds toks)

ltrParagraph :: [Token]
ltrParagraph =
  [ Token Han  "在现代出版级矢量引擎"
  , Token Latn "MathDraw"
  , Token Han  "中，同一自然段"
  , Token Han  "可以无缝混排"
  , Token Han  "简体中文、英文"
  , Token Han  "与阿拉伯语（"
  , Token Arab "\x0627\&\x0644\&\x0644\&\x063a\&\x0629\& \x0627\&\x0644\&\x0639\&\x0631\&\x0628\&\x064a\&\x0629\&"
  , Token Han  "）。底层通过"
  , Token Latn "OpenType"
  , Token Han  "塑形与"
  , Token Latn "PDF"
  , Token Han  "字体子集嵌入，"
  , Token Han  "同时保持"
  , Token Arab "\x0627\&\x0644\&\x0631\&\x064a\&\x0627\&\x0636\&\x064a\&\x0627\&\x062a\& \x0648\&\x0627\&\x0644\&\x0647\&\x0646\&\x062f\&\x0633\&\x0629\&"
  , Token Han  "的从右向左连写"
  , Token Han  "与"
  , Token Latn "LTR / RTL"
  , Token Han  "统一基线对齐；"
  , Token Han  "无论是"
  , Token Arab "\x0631\&\x0633\&\x0645\& \x0645\&\x062a\&\x062c\&\x0647\&\x064a\& \x062f\&\x0642\&\x064a\&\x0642\&"
  , Token Han  "还是跨语种学术注释，"
  , Token Han  "都能直接输出"
  , Token Han  "高保真矢量图形。"
  ]

rtlParagraph :: [Token]
rtlParagraph =
  [ Token Arab "\x064a\&\x062f\&\x0639\&\x0645\& \x0645\&\x062d\&\x0631\&\x0643\&"
  , Token Latn "MathDraw"
  , Token Arab "\x0635\&\x0641\&\x0651\& \x0627\&\x0644\&\x0641\&\x0642\&\x0631\&\x0627\&\x062a\&"
  , Token Arab "\x062b\&\x0646\&\x0627\&\x0626\&\x064a\&\x0629\& \x0627\&\x0644\&\x0627\&\x062a\&\x062c\&\x0627\&\x0647\&"
  , Token Arab "\x0628\&\x062f\&\x0642\&\x0629\& \x0639\&\x0627\&\x0644\&\x064a\&\x0629\&\x060c\&"
  , Token Arab "\x062d\&\x064a\&\x062b\& \x062a\&\x062a\&\x062f\&\x0641\&\x0642\&"
  , Token Arab "\x0627\&\x0644\&\x0646\&\x0635\&\x0648\&\x0635\& \x0627\&\x0644\&\x0639\&\x0631\&\x0628\&\x064a\&\x0629\&"
  , Token Arab "\x0645\&\x0646\& \x0627\&\x0644\&\x064a\&\x0645\&\x064a\&\x0646\&"
  , Token Arab "\x0625\&\x0644\&\x0649\& \x0627\&\x0644\&\x064a\&\x0633\&\x0627\&\x0631\&"
  , Token Arab "\x0645\&\x0639\& \x062a\&\x0636\&\x0645\&\x064a\&\x0646\& \x0645\&\x0635\&\x0637\&\x0644\&\x062d\&\x0627\&\x062a\&"
  , Token Latn "Vector Graphics"
  , Token Arab "\x0648\&\x0639\&\x0628\&\x0627\&\x0631\&\x0627\&\x062a\& \x0635\&\x064a\&\x0646\&\x064a\&\x0629\& \x0645\&\x062b\&\x0644\&"
  , Token Han  "解析几何与矢量排版"
  , Token Arab "\x0639\&\x0644\&\x0649\& \x062e\&\x0637\& \x0623\&\x0633\&\x0627\&\x0633\& \x0645\&\x0648\&\x062d\&\x0651\&\x062f\&"
  , Token Arab "\x0645\&\x0639\& \x062a\&\x0636\&\x0645\&\x064a\&\x0646\& \x0643\&\x0627\&\x0645\&\x0644\& \x0644\&\x0644\&\x062e\&\x0637\&\x0648\&\x0637\&"
  , Token Arab "\x0641\&\x064a\& \x0645\&\x0644\&\x0641\&\x0627\&\x062a\&"
  , Token Latn "PDF & SVG"
  , Token Arab "."
  ]

study :: Study
study = do
  let w = 460.0
      h = 258.0
      marginX = 24.0
      colW = w - 2.0 * marginX
      bodySz = 10.5
      leading = 18.5
      gap = 2.0

  -- Header & legend
  titleHan  <- C.shapeText (specFor Han  11.5) "多语言双向混排段落"
  titleSep  <- C.shapeText (specFor Latn 11.0) " · "
  titleEng  <- C.shapeText (specFor Latn 11.0) "Chinese + RTL + English"
  lblLtr    <- C.shapeText (specFor Latn  8.2) "LTR-base paragraph (Chinese + Arabic RTL + English)"
  lblRtl    <- C.shapeText (specFor Latn  8.2) "RTL-base paragraph (Arabic + English + Chinese)"
  legHan    <- C.shapeText (specFor Han   8.0) "中文"
  legLatn   <- C.shapeText (specFor Latn  8.0) "English"
  legArab   <- C.shapeText (specFor Arab  8.2) "\x0627\&\x0644\&\x0639\&\x0631\&\x0628\&\x064a\&\x0629\&"

  -- Shape and wrap both paragraphs
  shapedLtr <- mapM (shapeTok bodySz) ltrParagraph
  shapedRtl <- mapM (shapeTok bodySz) rtlParagraph
  let linesLtr = wrapTokens colW gap shapedLtr
      linesRtl = wrapTokens colW gap shapedRtl
  stampsLtr <- layoutLTR marginX 196.0 leading gap linesLtr
  stampsRtl <- layoutRTL (w - marginX) 84.0 leading gap linesRtl

  -- Header stamps
  let x1 = marginX
      x2 = x1 + advance titleHan
      x3 = x2 + advance titleSep
  sTitleHan <- stamp navy (x1, 234.0) titleHan
  sTitleSep <- stamp (C.Color 0.45 0.48 0.52 1) (x2, 234.0) titleSep
  sTitleEng <- stamp teal (x3, 234.0) titleEng

  -- Legend stamps (top-right)
  let lx3 = w - marginX - advance legArab
      lx2 = lx3 - 10.0 - advance legLatn
      lx1 = lx2 - 10.0 - advance legHan
  sLegHan  <- stamp navy (lx1, 235.0) legHan
  sLegLatn <- stamp teal (lx2, 235.0) legLatn
  sLegArab <- stamp gold (lx3, 235.0) legArab

  -- Section captions
  sLblLtr <- stamp (C.Color 0.36 0.40 0.46 1) (marginX, 214.0) lblLtr
  sLblRtl <- stamp (C.Color 0.36 0.40 0.46 1) (marginX, 102.0) lblRtl

  -- Subtle card frame, divider, and baseline tick guides
  let borderSt = C.StrokeStyle (C.Color 0.80 0.84 0.88 1) 0.7 [] C.JoinMiter C.CapButt 4
      divSt    = C.StrokeStyle (C.Color 0.86 0.89 0.92 1) 0.55 [] C.JoinMiter C.CapButt 4
      tickSt   = C.StrokeStyle (C.Color 0.78 0.82 0.86 1) 0.5 [] C.JoinMiter C.CapButt 4
      cardBg   = C.Path2DItem (rect (0, 0, w, h)) (Just (C.Color 0.99 0.995 1.0 1)) C.FillNonZero (Just borderSt)
      topRule  = C.Path2DItem [C.MoveTo (marginX, 226.0), C.LineTo (w - marginX, 226.0)] Nothing C.FillNonZero (Just divSt)
      midRule  = C.Path2DItem [C.MoveTo (marginX, 116.0), C.LineTo (w - marginX, 116.0)] Nothing C.FillNonZero (Just divSt)
      ltrTicks =
        [ C.Path2DItem [C.MoveTo (marginX - 8.0, y), C.LineTo (marginX - 3.0, y)] Nothing C.FillNonZero (Just tickSt)
        | idx <- [0 .. length linesLtr - 1]
        , let y = 196.0 - fromIntegral idx * leading
        ]
      rtlTicks =
        [ C.Path2DItem [C.MoveTo (w - marginX + 3.0, y), C.LineTo (w - marginX + 8.0, y)] Nothing C.FillNonZero (Just tickSt)
        | idx <- [0 .. length linesRtl - 1]
        , let y = 84.0 - fromIntegral idx * leading
        ]
      pathsAll = [cardBg, topRule, midRule] ++ ltrTicks ++ rtlTicks
      stampsAll = [sTitleHan, sTitleSep, sTitleEng, sLegHan, sLegLatn, sLegArab, sLblLtr, sLblRtl] ++ stampsLtr ++ stampsRtl
  box <- panel w h [layer pathsAll stampsAll]
  pure (box, "bidi-paragraph-lines:" ++ show (length linesLtr) ++ "+" ++ show (length linesRtl))

figure :: Figure
figure = fst <$> study
