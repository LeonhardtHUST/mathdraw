-- Resolve fonts once, before the pure drawing session starts.
module DemoText (Fonts, loadFonts, specHan, specLatn, specArab, stampSpec) where

import MathDraw.Plain
import System.Directory (doesFileExist)

data Fonts = Fonts FontSpec FontSpec FontSpec

findFont :: [FilePath] -> Int -> FontSpec -> IO FontSpec
findFont [] _ fallback = pure fallback
findFont (p : ps) idx fallback = do
  exists <- doesFileExist p
  if exists then pure (FontSpec (FontFile p) idx []) else findFont ps idx fallback

loadFonts :: IO Fonts
loadFonts = do
  let paths dirs names = [ "/usr/share/fonts/" ++ dir ++ "/" ++ name | name <- names, dir <- dirs ]
      cjk = paths ["noto-cjk", "opentype/noto"]
      noto = paths ["noto", "truetype/noto"]
      bundled p = FontSpec (FontFile ("assets/text/" ++ p)) 0 []
  -- Index 2 in the Noto CJK collection selects the Simplified Chinese face.
  han <- findFont (cjk ["NotoSansCJK-Bold.ttc", "NotoSansCJK-Regular.ttc"]) 2 (bundled "Han.otf")
  latn <- findFont (noto ["NotoSans-Bold.ttf", "NotoSans-Regular.ttf"]) 0 (FontSpec BundledFont 0 [])
  arab <- findFont (noto ["NotoSansArabic-Bold.ttf", "NotoNaskhArabic-Bold.ttf", "NotoSansArabic-Regular.ttf"])
                   0 (bundled "Arabic.ttf")
  pure (Fonts han latn arab)

specHan, specLatn, specArab :: Fonts -> Double -> TextSpec
specHan  (Fonts f _ _) = TextSpec f (ShapingSpec [] (Just "zh-Hans") (Just "Hani") (Just LeftToRight))
specLatn (Fonts _ f _) = TextSpec f (ShapingSpec [] (Just "en") (Just "Latn") (Just LeftToRight))
specArab (Fonts _ _ f) = TextSpec f (ShapingSpec [] (Just "ar") (Just "Arab") (Just RightToLeft))

stampSpec :: TextSpec -> Double -> Double -> Color -> String -> Draw OverlayNode
stampSpec sp x y col txt = do
  run <- shapeText sp txt
  a <- assetGlyphRun col run
  let (aw, ah) = assetSizePt a
      h = textSizePt sp
      w = h * aw / max 1.0e-3 ah
  pure (OverlayStamp (StampedAsset2D x y w h a (Just col)))
