{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE StrictData #-}

-- Option folding, default resolution, and HasCallStack validation for Picture.
module MathDraw.Lab.Internal.PictureOpts
  ( SurfaceCfg (..)
  , SolidCfg (..)
  , PlaneCfg (..)
  , StrokeCfg (..)
  , LabelCfg (..)
  , SceneCfg (..)
  , resolveSurfaceCfg
  , resolveSolidCfg
  , resolvePlaneCfg
  , resolveStrokeCfg
  , resolveLabelCfg
  , resolveSceneCfg
  , buildMaterial
  , buildSilhouette
  , checkFinite
  , checkFinite3
  , checkDomain
  ) where

import Data.List (foldl')
import GHC.Stack (HasCallStack)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (dashedStroke, inkBlack, labError, rgba, strokeOf)
import MathDraw.Lab.Geometry (glossyMaterial, matteMaterial)
import MathDraw.Lab.Internal.PictureTypes

data SurfaceCfg = SurfaceCfg
  { scColor    :: C.Color
  , scGlossy   :: Bool
  , scAlpha    :: Double
  , scGrid     :: Bool
  , scOutline  :: Maybe Double
  , scDomainU  :: (Double, Double)
  , scDomainV  :: (Double, Double)
  , scSamplesU :: Int
  , scSamplesV :: Int
  } deriving stock (Show, Eq)

data SolidCfg = SolidCfg
  { soColor    :: C.Color
  , soGlossy   :: Bool
  , soAlpha    :: Double
  , soGrid     :: Bool
  , soOutline  :: Maybe Double
  , soSamplesU :: Int
  , soSamplesV :: Int
  } deriving stock (Show, Eq)

data PlaneCfg = PlaneCfg
  { plColor   :: C.Color
  , plGlossy  :: Bool
  , plAlpha   :: Double
  , plGrid    :: Bool
  , plOutline :: Maybe Double
  , plExtent  :: Double
  } deriving stock (Show, Eq)

data StrokeCfg = StrokeCfg
  { stColor      :: C.Color
  , stWidth      :: Double
  , stDash       :: [Double]
  , stArrowStart :: Bool
  , stArrowEnd   :: Bool
  , stDomain     :: (Double, Double)
  , stSamples    :: Int
  , stHidden     :: Maybe Bool
  } deriving stock (Show, Eq)

data LabelCfg = LabelCfg
  { lbColor     :: C.Color
  , lbFontSize  :: Double
  , lbOffset    :: C.Pt2
  , lbHasOffset :: Bool
  } deriving stock (Show, Eq)

data SceneCfg = SceneCfg
  { snAzimDeg    :: Double
  , snElevDeg    :: Double
  , snEyeTarget  :: Maybe (C.Pt3, C.Pt3)
  , snCamRadius  :: Maybe Double
  , snAutoMargin :: Double
  , snWidthPt    :: Double
  , snHeightPt   :: Double
  , snLighting   :: LightPreset
  , snBackground :: Maybe C.Color
  , snHidden     :: HiddenStyle
  , snStyle      :: StylePreset
  , snPost       :: C.BoxTransform
  , snAutoLabels :: Bool
  }

checkFinite :: Double -> Bool
checkFinite x = not (isNaN x || isInfinite x)

checkFinite3 :: C.Pt3 -> Bool
checkFinite3 (x, y, z) = checkFinite x && checkFinite y && checkFinite z

checkDomain :: HasCallStack => String -> (Double, Double) -> C.Draw ()
checkDomain label (a, b)
  | checkFinite a && checkFinite b && a < b = pure ()
  | otherwise = labError "LAB_INVALID_PICTURE"
      (label ++ " domain must be finite with lo < hi, got " ++ show (a, b))

checkAlpha :: HasCallStack => Double -> C.Draw ()
checkAlpha a
  | checkFinite a && a > 0.0 && a <= 1.0 = pure ()
  | otherwise = labError "LAB_INVALID_PICTURE"
      ("glass/opacity alpha must be finite and in (0, 1], got " ++ show a)

checkOutline :: HasCallStack => Maybe Double -> C.Draw ()
checkOutline Nothing = pure ()
checkOutline (Just w)
  | checkFinite w && w > 0.0 = pure ()
  | otherwise = labError "LAB_INVALID_PICTURE"
      ("outlineWidth must be finite and positive, got " ++ show w)

checkSamples :: HasCallStack => String -> Int -> C.Draw ()
checkSamples label n
  | n >= 2 = pure ()
  | otherwise = labError "LAB_INVALID_PICTURE"
      (label ++ " requires at least 2 samples, got " ++ show n)

resolveSurfaceCfg :: HasCallStack => [Opt 'TSurface] -> C.Draw SurfaceCfg
resolveSurfaceCfg opts = do
  let base = SurfaceCfg teal True 1.0 False (Just 0.95) (-1.0, 1.0) (-1.0, 1.0) 40 40
      step c = \case
        OptColor col       -> c { scColor = col }
        OptFill col        -> c { scColor = col }
        OptGlossy g        -> c { scGlossy = g }
        OptAlpha a         -> c { scAlpha = a }
        OptGrid g          -> c { scGrid = g }
        OptOutline mw      -> c { scOutline = mw }
        OptDomain2 du dv   -> c { scDomainU = du, scDomainV = dv }
        OptSamples2 nu nv  -> c { scSamplesU = nu, scSamplesV = nv }
        _                  -> c
      cfg = foldl' step base opts
  checkAlpha (scAlpha cfg)
  checkOutline (scOutline cfg)
  checkDomain "surface u" (scDomainU cfg)
  checkDomain "surface v" (scDomainV cfg)
  checkSamples "surface u" (scSamplesU cfg)
  checkSamples "surface v" (scSamplesV cfg)
  pure cfg

resolveSolidCfg :: HasCallStack => [Opt 'TSolid] -> C.Draw SolidCfg
resolveSolidCfg opts = do
  let base = SolidCfg orange True 1.0 False (Just 0.85) 48 24
      step c = \case
        OptColor col      -> c { soColor = col }
        OptFill col       -> c { soColor = col }
        OptGlossy g       -> c { soGlossy = g }
        OptAlpha a        -> c { soAlpha = a }
        OptGrid g         -> c { soGrid = g }
        OptOutline mw     -> c { soOutline = mw }
        OptSamples2 nu nv -> c { soSamplesU = nu, soSamplesV = nv }
        _                 -> c
      cfg = foldl' step base opts
  checkAlpha (soAlpha cfg)
  checkOutline (soOutline cfg)
  checkSamples "solid u" (soSamplesU cfg)
  checkSamples "solid v" (soSamplesV cfg)
  pure cfg

resolvePlaneCfg :: HasCallStack => [Opt 'TPlane] -> C.Draw PlaneCfg
resolvePlaneCfg opts = do
  let base = PlaneCfg skyBlue False 0.45 False (Just 0.70) 2.0
      step c = \case
        OptColor col  -> c { plColor = col }
        OptFill col   -> c { plColor = col }
        OptGlossy g   -> c { plGlossy = g }
        OptAlpha a    -> c { plAlpha = a }
        OptGrid g     -> c { plGrid = g }
        OptOutline mw -> c { plOutline = mw }
        OptExtent r   -> c { plExtent = r }
        _             -> c
      cfg = foldl' step base opts
  checkAlpha (plAlpha cfg)
  checkOutline (plOutline cfg)
  if checkFinite (plExtent cfg) && plExtent cfg > 0.0
    then pure cfg
    else labError "LAB_INVALID_PICTURE" ("plane extent must be finite and positive, got " ++ show (plExtent cfg))

resolveStrokeCfg :: HasCallStack => [Opt 'TStroke] -> C.Draw StrokeCfg
resolveStrokeCfg opts = do
  let base = StrokeCfg ink 1.15 [] False False (0.0, 1.0) 160 Nothing
      step c = \case
        OptColor col      -> c { stColor = col }
        OptStroke col     -> c { stColor = col }
        OptWidth w        -> c { stWidth = w }
        OptDash ds        -> c { stDash = ds }
        OptArrow s e      -> c { stArrowStart = s, stArrowEnd = e }
        OptDomain1 d      -> c { stDomain = d }
        OptSamples1 n     -> c { stSamples = n }
        OptHiddenStroke h -> c { stHidden = h }
        _                 -> c
      cfg = foldl' step base opts
  if not (checkFinite (stWidth cfg)) || stWidth cfg <= 0.0
    then labError "LAB_INVALID_PICTURE" ("stroke width must be finite and positive, got " ++ show (stWidth cfg))
    else if any (\d -> not (checkFinite d) || d < 0.0) (stDash cfg)
      then labError "LAB_INVALID_PICTURE" "dash pattern entries must be finite and nonnegative"
      else do
        checkDomain "curve" (stDomain cfg)
        checkSamples "curve" (stSamples cfg)
        pure cfg

resolveLabelCfg :: HasCallStack => [Opt 'TLabel] -> C.Draw LabelCfg
resolveLabelCfg opts = do
  let base = LabelCfg ink 10.5 (6.0, 6.0) False
      step c = \case
        OptColor col    -> c { lbColor = col }
        OptFontSize pt  -> c { lbFontSize = pt }
        OptOffset2D off -> c { lbOffset = off, lbHasOffset = True }
        _               -> c
      cfg = foldl' step base opts
      (ox, oy) = lbOffset cfg
  if not (checkFinite (lbFontSize cfg)) || lbFontSize cfg <= 0.0
    then labError "LAB_INVALID_PICTURE" ("fontSize must be finite and positive, got " ++ show (lbFontSize cfg))
    else if not (checkFinite ox && checkFinite oy)
      then labError "LAB_INVALID_PICTURE" "offset2d coordinates must be finite"
      else pure cfg

resolveSceneCfg :: HasCallStack => [SceneOpt] -> C.Draw SceneCfg
resolveSceneCfg opts = do
  let base = SceneCfg 55.0 28.0 Nothing Nothing 14.0 420.0 300.0 LightStudio Nothing HiddenAuto PresetNative mempty True
      step c = \case
        SceneView az el    -> c { snAzimDeg = az, snElevDeg = el, snEyeTarget = Nothing }
        SceneEye eye tgt   -> c { snEyeTarget = Just (eye, tgt) }
        SceneRadius r      -> c { snCamRadius = Just r }
        SceneAutoFit m     -> c { snAutoMargin = m, snCamRadius = Nothing }
        SceneSize w h      -> c { snWidthPt = w, snHeightPt = h }
        SceneLight lp      -> c { snLighting = lp }
        SceneBackground bg -> c { snBackground = Just bg }
        SceneHidden hs     -> c { snHidden = hs }
        SceneStyle sp      -> c { snStyle = sp }
        ScenePost tx       -> c { snPost = snPost c <> tx }
        SceneAutoLabels al -> c { snAutoLabels = al }
      cfg = foldl' step base opts
  if not (checkFinite (snWidthPt cfg) && checkFinite (snHeightPt cfg) && snWidthPt cfg > 0.0 && snHeightPt cfg > 0.0)
    then labError "LAB_INVALID_PICTURE" "size width and height must be finite and positive"
    else if not (checkFinite (snAzimDeg cfg) && checkFinite (snElevDeg cfg))
      then labError "LAB_INVALID_PICTURE" "view angles must be finite"
      else case snStyle cfg of
        PresetCompactIso n | n < 1 ->
          labError "LAB_INVALID_PICTURE" ("compactIso band count must be positive, got " ++ show n)
        _ -> pure cfg

buildMaterial :: C.Color -> Bool -> Double -> Bool -> C.MaterialSpec
buildMaterial (C.Color r g b a0) isGlossy alpha hasGrid =
  let col = rgba r g b (a0 * alpha)
      base = if isGlossy then glossyMaterial col else matteMaterial col
      trans = if a0 * alpha < 0.999 then C.WholeObjectGroup else C.PerFacet
      gridPen = strokeOf (rgba 0.08 0.14 0.22 0.32) 0.32
      edgeSpec = if hasGrid then Just (C.ParameterGrid gridPen) else Nothing
  in base { C.matTransparency = trans, C.matMeshEdge = edgeSpec }

buildSilhouette :: Maybe Double -> Bool -> C.SilhouetteSpec
buildSilhouette Nothing _ = C.SilhouetteSpec Nothing Nothing
buildSilhouette (Just w) withHidden =
  let vis = Just (strokeOf inkBlack w)
      hid = if withHidden
            then Just (C.AboveFills (dashedStroke (rgba 0.20 0.25 0.34 0.58) (max 0.45 (w * 0.65)) [3.6, 2.6]))
            else Nothing
  in C.SilhouetteSpec vis hid
