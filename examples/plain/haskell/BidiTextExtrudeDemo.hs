-- BidiTextExtrudeDemo.hs
-- 3D glyph-outline extrusion showcase combining Simplified Chinese (CJK),
-- English (Latin LTR), and Arabic (RTL) in true bidirectional paragraphs
-- mounted on a stepped architectural metallic-slate relief plaque.
module Main (main, renderPreview) where

import Control.Monad (forM)
import DemoText
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Cross-Distro Font Discovery (Arch / Debian / Bundled Fallback)
--------------------------------------------------------------------------------

data ScriptKind = Han | Latn | Arab deriving (Eq, Show)

data Token = Token ScriptKind String

data ShapedToken = ShapedToken
  { stKind :: ScriptKind
  , stRun  :: GlyphRun
  , stAdv  :: Double
  }

specFor :: ScriptKind -> Fonts -> Double -> TextSpec
specFor Han = specHan
specFor Latn = specLatn
specFor Arab = specArab

--------------------------------------------------------------------------------
-- 2. Multilingual Bidirectional Paragraph Content (CJK + English + Arabic RTL)
--------------------------------------------------------------------------------

-- Paragraph 1 (LTR base): Chinese + English + embedded Arabic RTL
ltrParagraph :: [Token]
ltrParagraph =
  [ Token Han  "现代矢量引擎"
  , Token Latn "MathDraw"
  , Token Han  "支持中文、"
  , Token Latn "English"
  , Token Han  "与阿拉伯语"
  , Token Arab "\x0627\&\x0644\&\x0639\&\x0631\&\x0628\&\x064a\&\x0629\&"
  , Token Han  "同段混排，通过"
  , Token Latn "OpenType"
  , Token Han  "字形轮廓将"
  , Token Arab "\x0627\&\x0644\&\x0631\&\x064a\&\x0627\&\x0636\&\x064a\&\x0627\&\x062a\&"
  , Token Han  "直接拉伸为三维实体。"
  ]

-- Paragraph 2 (RTL base): Arabic RTL + embedded English LTR + embedded Chinese CJK
rtlParagraph :: [Token]
rtlParagraph =
  [ Token Arab "\x064a\&\x062f\&\x0639\&\x0645\& \x0645\&\x062d\&\x0631\&\x0643\&"
  , Token Latn "MathDraw"
  , Token Arab "\x0635\&\x0641\&\x0651\& \x0627\&\x0644\&\x0641\&\x0642\&\x0631\&\x0627\&\x062a\&"
  , Token Arab "\x062b\&\x0646\&\x0627\&\x0626\&\x064a\&\x0629\& \x0627\&\x0644\&\x0627\&\x062a\&\x062c\&\x0627\&\x0647\&"
  , Token Arab "\x0645\&\x0639\& \x062a\&\x0636\&\x0645\&\x064a\&\x0646\&"
  , Token Latn "3D Extrusion"
  , Token Arab "\x0648\&\x0639\&\x0628\&\x0627\&\x0631\&\x0627\&\x062a\& \x0645\&\x062b\&\x0644\&"
  , Token Han  "解析几何与矢量排版"
  ]

--------------------------------------------------------------------------------
-- 3. Shaping, Line Wrapping & Exact 3D Baseline-Aligned Glyph Extrusion
--------------------------------------------------------------------------------

ptToWorld :: Double
ptToWorld = 0.145

extrudeDepth :: Double
extrudeDepth = 0.72

shapeTok :: Fonts -> Double -> Token -> Draw ShapedToken
shapeTok fonts sz (Token k s) = do
  run <- shapeText (specFor k fonts sz) s
  let adv = fst (textAdvancePt (glyphRunMetrics run))
  pure (ShapedToken k run adv)

wrapTokens :: Double -> Double -> [ShapedToken] -> [[ShapedToken]]
wrapTokens maxW gap = go [] 0.0
  where
    go cur _ [] = [reverse cur | not (null cur)]
    go cur w (t : ts)
      | null cur                  = go [t] (stAdv t) ts
      | w + gap + stAdv t <= maxW = go (t : cur) (w + gap + stAdv t) ts
      | otherwise                 = reverse cur : go [t] (stAdv t) ts

materialFor :: ScriptKind -> MaterialSpec
materialFor Han = defaultMaterial
  { matBaseColor      = rgb 0.86 0.90 0.96   -- Satin titanium silver (CJK)
  , matSpecular       = 0.52
  , matShininess      = 56.0
  , matCreaseAngleDeg = 35.0
  , matShading        = Gouraud
  }
materialFor Latn = defaultMaterial
  { matBaseColor      = rgb 0.24 0.76 0.86   -- Anodized electric cyan-teal (Latin)
  , matSpecular       = 0.58
  , matShininess      = 64.0
  , matCreaseAngleDeg = 35.0
  , matShading        = Gouraud
  }
materialFor Arab = defaultMaterial
  { matBaseColor      = rgb 0.94 0.70 0.26   -- Burnished champagne gold (Arabic RTL)
  , matSpecular       = 0.62
  , matShininess      = 72.0
  , matCreaseAngleDeg = 35.0
  , matShading        = Gouraud
  }

silFor :: ScriptKind -> SilhouetteSpec
silFor Han  = SilhouetteSpec (Just (strokeSolid (rgba 0.08 0.11 0.16 0.55) 0.24)) Nothing
silFor Latn = SilhouetteSpec (Just (strokeSolid (rgba 0.04 0.14 0.18 0.60) 0.24)) Nothing
silFor Arab = SilhouetteSpec (Just (strokeSolid (rgba 0.18 0.10 0.02 0.60) 0.24)) Nothing

-- Extrude a single shaped token and position it at exact 3D typographic baseline (xPt, yPt, z0)
extrudePlacedToken :: Double -> Double -> Double -> ShapedToken -> Draw Scene3D
extrudePlacedToken xPt yPt z0 tok =
  case inkBounds (glyphRunMetrics (stRun tok)) of
    Nothing -> pure mempty
    Just (l, b, _, t) -> do
      let inkH   = t - b
          scaleH = inkH * ptToWorld
      if inkH <= 1.0e-4
        then pure mempty
        else do
          asset <- assetGlyphRun (rgb 1.0 1.0 1.0) (stRun tok)
          mesh  <- extrudeAsset (defaultExtrude { extrudeHeight = extrudeDepth, extrudeVSegs = 1 }) scaleH asset
          let wx = (xPt + l) * ptToWorld
              wy = (yPt + b) * ptToWorld
              k  = stKind tok
          pure (meshNodeAt (matTranslate (wx, wy, z0)) mesh (materialFor k) (silFor k))

-- Layout wrapped LTR-base paragraph left-aligned at xLeftPt, first baseline yTopPt
buildExtrudedLTR :: Double -> Double -> Double -> Double -> Double -> [[ShapedToken]] -> Draw Scene3D
buildExtrudedLTR xLeftPt yTopPt leadingPt gapPt z0 lns = do
  scenes <- forM (zip [0 :: Int ..] lns) $ \(idx, toks) -> do
    let yPt = yTopPt - fromIntegral idx * leadingPt
        xs  = scanl (\x t -> x + stAdv t + gapPt) xLeftPt toks
    mconcat <$> mapM (\(x, t) -> extrudePlacedToken x yPt z0 t) (zip xs toks)
  pure (mconcat scenes)

-- Layout wrapped RTL-base paragraph right-aligned at xRightPt, first baseline yTopPt
buildExtrudedRTL :: Double -> Double -> Double -> Double -> Double -> [[ShapedToken]] -> Draw Scene3D
buildExtrudedRTL xRightPt yTopPt leadingPt gapPt z0 lns = do
  scenes <- forM (zip [0 :: Int ..] lns) $ \(idx, toks) -> do
    let yPt   = yTopPt - fromIntegral idx * leadingPt
        xEnds = scanl (\x t -> x - stAdv t - gapPt) xRightPt toks
    mconcat <$> mapM (\(xEnd, t) -> extrudePlacedToken (xEnd - stAdv t) yPt z0 t) (zip xEnds toks)
  pure (mconcat scenes)

--------------------------------------------------------------------------------
-- 4. 2D Editorial Header & Script Legend Overlay
--------------------------------------------------------------------------------

vpW, vpH :: Double
vpW = 680.0
vpH = 440.0

scaledW :: Double -> Asset2D -> Double
scaledW targetH a =
  let (aw, ah) = assetSizePt a
  in targetH * aw / max 1.0e-3 ah

stampAt :: Double -> Double -> Double -> Color -> String -> Draw OverlayNode
stampAt x y h col txt = do
  a <- assetText (defaultTextSpec { textSizePt = h }) col txt
  pure (OverlayStamp (StampedAsset2D x y (scaledW h a) h a (Just col)))

rectCmds :: Double -> Double -> Double -> Double -> [PathCmd]
rectCmds x y w h =
  [ MoveTo (x, y), LineTo (x + w, y), LineTo (x + w, y + h), LineTo (x, y + h), ClosePath ]

buildOverlay :: Draw Overlay2DLayer
buildOverlay = do
  let inkFrame  = rgba 0.54 0.62 0.72 0.58
      inkBright = rgb  0.94 0.96 0.99
      inkMuted  = rgb  0.62 0.68 0.76
      cHan      = rgb  0.86 0.90 0.96
      cLatn     = rgb  0.24 0.76 0.86
      cArab     = rgb  0.94 0.70 0.26
      stFrame   = strokeSolid inkFrame 0.75

      border = pathItem (rectCmds 14.0 14.0 (vpW - 28.0) (vpH - 28.0)) Nothing (Just stFrame)
      sw1    = pathItem (rectCmds 28.0 26.0 10.0 7.0) (Just cHan)  Nothing
      sw2    = pathItem (rectCmds 168.0 26.0 10.0 7.0) (Just cLatn) Nothing
      sw3    = pathItem (rectCmds 304.0 26.0 10.0 7.0) (Just cArab) Nothing

  tTitle <- stampAt 28.0 398.0 12.0 inkBright "MULTILINGUAL BIDI 3D GLYPH EXTRUSION"
  tSub   <- stampAt 28.0 383.5  7.4 inkMuted  "OPENTYPE SHAPING  ->  REGION2 OUTLINES  ->  3D RELIEF EXTRUSION  (LTR + RTL)"
  tL1    <- stampAt  43.0 26.0  7.2 inkMuted  "CJK / Simplified Chinese (LTR)"
  tL2    <- stampAt 183.0 26.0  7.2 inkMuted  "English / Latin (LTR)"
  tL3    <- stampAt 319.0 26.0  7.2 inkMuted  "Arabic Script (RTL)"
  tFoot  <- stampAt 552.0 26.0  7.0 cArab     "MATHDRAW 3D TEXT"

  pure (overlayFromNodes (map OverlayPath [border, sw1, sw2, sw3] ++ [tTitle, tSub, tL1, tL2, tL3, tFoot]))

--------------------------------------------------------------------------------
-- 5. Scene Assembly (Stepped Architectural Plaque + 3D Extruded Paragraphs)
--------------------------------------------------------------------------------

buildScene :: Fonts -> Draw Box2D
buildScene fonts = do
  let fontSizePt = 11.5
      maxLinePt  = 248.0
      gapPt      = 3.0
      leadingPt  = 21.0
      divGapPt   = 20.0

  ltrShaped <- mapM (shapeTok fonts fontSizePt) ltrParagraph
  rtlShaped <- mapM (shapeTok fonts fontSizePt) rtlParagraph

  let ltrLines = wrapTokens maxLinePt gapPt ltrShaped
      rtlLines = wrapTokens maxLinePt gapPt rtlShaped
      nLtr     = length ltrLines
      nRtl     = length rtlLines
      -- Exact dynamic vertical layout (zero overlap guaranteed)
      ltrSpan  = fromIntegral (max 1 nLtr - 1) * leadingPt
      rtlSpan  = fromIntegral (max 1 nRtl - 1) * leadingPt
      totalH   = ltrSpan + divGapPt + leadingPt + rtlSpan
      yLtrTop  = 0.5 * totalH
      yLtrBot  = yLtrTop - ltrSpan
      yDivPt   = yLtrBot - 0.5 * (divGapPt + leadingPt) + 3.5
      yRtlTop  = yLtrBot - divGapPt - leadingPt
      yRtlBot  = yRtlTop - rtlSpan

      halfW    = 0.5 * maxLinePt
      xLeft    = -halfW
      xRight   =  halfW

  ltrScene <- buildExtrudedLTR xLeft  yLtrTop leadingPt gapPt 0.0 ltrLines
  rtlScene <- buildExtrudedRTL xRight yRtlTop leadingPt gapPt 0.0 rtlLines

  -- Architectural stepped dark-slate plaque & brass divider bar sized to content
  let padX   = (halfW + 18.0) * ptToWorld
      yMinW  = (yRtlBot - 16.0) * ptToWorld
      yMaxW  = (yLtrTop + 20.0) * ptToWorld
      bevel  = 1.25

  plaqueTopReg  <- regionRect (-padX, yMinW) (padX, yMaxW)
  plaqueBaseReg <- regionRect (-(padX + bevel), yMinW - bevel) (padX + bevel, yMaxW + bevel)
  dividerReg    <- regionRect (-halfW * ptToWorld, -0.32) (halfW * ptToWorld, 0.32)

  plaqueTop  <- meshExtrude (defaultExtrude { extrudeHeight = 1.1, extrudeVSegs = 1 }) plaqueTopReg
  plaqueBase <- meshExtrude (defaultExtrude { extrudeHeight = 1.4, extrudeVSegs = 1 }) plaqueBaseReg
  dividerBar <- meshExtrude (defaultExtrude { extrudeHeight = 0.38, extrudeVSegs = 1 }) dividerReg

  overlay <- buildOverlay

  let slateTopMat = defaultMaterial
        { matBaseColor      = rgb 0.13 0.15 0.19
        , matSpecular       = 0.25
        , matShininess      = 32.0
        , matCreaseAngleDeg = 30.0
        , matShading        = Gouraud
        }
      slateBaseMat = defaultMaterial
        { matBaseColor      = rgb 0.09 0.105 0.135
        , matSpecular       = 0.20
        , matShininess      = 24.0
        , matCreaseAngleDeg = 30.0
        , matShading        = Gouraud
        }
      brassBarMat = defaultMaterial
        { matBaseColor      = rgb 0.88 0.66 0.26
        , matSpecular       = 0.60
        , matShininess      = 64.0
        , matCreaseAngleDeg = 30.0
        , matShading        = Gouraud
        }
      plaqueSil = SilhouetteSpec (Just (strokeSolid (rgba 0.46 0.54 0.66 0.55) 0.45)) Nothing

      -- Dramatic 3/4 architectural perspective framing the entire plaque cleanly
      cam = defaultCamera
        { camEye    = (14.5, -42.0, 40.0)
        , camTarget = (0.0, 0.5 * (yMinW + yMaxW) - 0.8, 0.0)
        , camFovDeg = 27.5
        }
      lit = LightingSpec (-0.42, -0.52, 0.74) 0.36 0.64
      ren = defaultRender { bgColor = Just (rgb 0.075 0.082 0.098) }
      vw  = defaultView { viewCamera = cam, viewLighting = lit, viewRender = ren }

      scene = mconcat
        [ meshNodeAt (matTranslate (0.0, 0.0, -2.5)) plaqueBase slateBaseMat plaqueSil
        , meshNodeAt (matTranslate (0.0, 0.0, -1.1)) plaqueTop  slateTopMat  plaqueSil
        , meshNodeAt (matTranslate (0.0, yDivPt * ptToWorld, 0.0)) dividerBar brassBarMat noSilhouette
        , ltrScene
        , rtlScene
        , overlayNode overlay
        ]

  renderScene vw (Viewport vpW vpH) scene

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  fonts <- loadFonts
  runMathDrawDefault (buildScene fonts >>= pdf "review/bidi_text_extrude_3d.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
