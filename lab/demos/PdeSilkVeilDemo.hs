-- | Pure-stroke PDE Vortex-Flow Silk Veil demo calling MathDraw.Lab.DiffusionCurves Mode 3:
--   * Solves 2D Vortex Streamfunction Poisson PDE (Delta psi = -omega)
--   * RK4-advects 410 pure-vector hairline material-line slices (zero fills / zero gradients)
--   * Optical silk creases emerge naturally as Lagrangian Coherent Structures
module PdeSilkVeilDemo
  ( figure
  ) where

import qualified MathDraw.Core as C
import MathDraw.Lab
import System.Directory (doesFileExist)
import System.IO.Unsafe (unsafePerformIO)

cardW, cardH, padX, hdrH, ftrH, artX0, artY0, artW, artH :: Double
cardW = 680.0
cardH = 520.0
padX  = 20.0
hdrH  = 52.0
ftrH  = 28.0
artX0 = padX
artY0 = ftrH + 8.0
artW  = cardW - 2.0 * padX
artH  = cardH - hdrH - ftrH - 16.0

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

buildMaskAndChrome :: C.Draw [C.OverlayNode]
buildMaskAndChrome = do
  let inkTitle = rgb 0.10 0.14 0.24
      inkSub   = rgb 0.36 0.42 0.52
      inkFoot  = rgb 0.46 0.52 0.62
      cardBg   = rgb 0.992 0.995 0.998
      frameSt  = strokeOf (rgb 0.84 0.87 0.92) 0.9

      mTop   = C.Path2DItem (rectCmds 0.0 (artY0 + artH) cardW (cardH - artY0 - artH)) (Just cardBg) C.FillNonZero Nothing
      mBot   = C.Path2DItem (rectCmds 0.0 0.0 cardW artY0) (Just cardBg) C.FillNonZero Nothing
      mLeft  = C.Path2DItem (rectCmds 0.0 artY0 artX0 artH) (Just cardBg) C.FillNonZero Nothing
      mRight = C.Path2DItem (rectCmds (artX0 + artW) artY0 (cardW - artX0 - artW) artH) (Just cardBg) C.FillNonZero Nothing

      artBorder  = C.Path2DItem (rectCmds artX0 artY0 artW artH) Nothing C.FillNonZero (Just (strokeOf (rgb 0.88 0.91 0.95) 0.75))
      cardBorder = C.Path2DItem (rectCmds 0.5 0.5 (cardW - 1.0) (cardH - 1.0)) Nothing C.FillNonZero (Just frameSt)

  tEn <- stampSpec (specLatn 11.5) artX0 (cardH - 24.0) 11.5 inkTitle
           "PDE VORTEX-FLOW SILK VEIL  |  PURE VECTOR STROKES"
  tCn <- stampSpec (specHan   8.5) artX0 (cardH - 40.0)  8.5 inkSub
           "MathDraw.Lab.DiffusionCurves \x6a21\x5f0f 3\xff1a\x4e8c\x7ef4\x6da1\x91cf\x6cca\x677e PDE (Delta psi = -omega) + \x7269\x8d28\x7ebf\x5e73\x6d41"
  tFt <- stampSpec (specLatn  6.8) artX0 11.0 6.8 inkFoot
           "128x96 RED-BLACK SOR POISSON PDE  |  410 RK4 MATERIAL-LINE SLICES  |  PURE 2D VECTOR PATHS"

  pure
    [ C.OverlayPath mTop
    , C.OverlayPath mBot
    , C.OverlayPath mLeft
    , C.OverlayPath mRight
    , C.OverlayPath artBorder
    , C.OverlayPath cardBorder
    , tEn, tCn, tFt
    ]

figure :: Figure
figure = do
  chrome <- buildMaskAndChrome
  veils <- labResult (buildFlowVeilNodes (artX0, artY0, artW, artH) defaultFlowVeilSpec)
  let artBg = C.OverlayPath (C.Path2DItem (rectCmds artX0 artY0 artW artH) (Just (rgb 1.0 1.0 1.0)) C.FillNonZero Nothing)
      ov    = C.Overlay2DLayer Nothing C.FillNonZero 1.0 (artBg : veils ++ chrome)
      cam   = C.CameraSpec (0.0, 0.0, 5.0) (0.0, 0.0, 0.0) 35.0 Nothing Nothing Nothing
      lit   = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren   = C.RenderSpec C.HiddenLine C.HiddenLine (Just (rgb 0.992 0.995 0.998)) Nothing
      vw    = C.ViewSpec cam lit ren Nothing
  C.renderScene vw (C.Viewport cardW cardH) ((mempty { C.sceneOverlays2d = [ov] }))
