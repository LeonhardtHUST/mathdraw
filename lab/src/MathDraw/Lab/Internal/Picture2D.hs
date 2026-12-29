{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE StrictData #-}

-- Declarative 2D plotting primitives and renderer for MathDraw.Lab.Picture,
-- delegating to MathDraw.Lab.Calculus and MathDraw.Lab.Theme.
module MathDraw.Lab.Internal.Picture2D
  ( picture2d
  , plot
  , shade
  , point2d
  , node2d
  , node2dWith
  , rawPlot
  ) where

import Control.Monad (foldM)
import Data.List (foldl')
import Data.Maybe (fromMaybe)
import GHC.Stack (HasCallStack)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (Figure, dashedStroke, labError, panelScope, rgba, strokeOf)
import qualified MathDraw.Lab.Calculus as Calc
import MathDraw.Lab.Internal.PictureOpts (checkDomain, checkFinite)
import MathDraw.Lab.Internal.PictureTypes
import MathDraw.Lab.Theme (PlotTheme, themeMonograph, themeScientific, themeTextbook)

data PlotCfg = PlotCfg
  { pcWidth      :: Double
  , pcHeight     :: Double
  , pcTheme      :: PlotThemePreset
  , pcXRange     :: Maybe (Double, Double)
  , pcYRange     :: Maybe (Double, Double)
  , pcXTicks     :: Maybe [Double]
  , pcYTicks     :: Maybe [Double]
  , pcShowGrid   :: Bool
  , pcTitle      :: Maybe String
  , pcAxisLabels :: Maybe (String, String)
  , pcAsymptotes :: [Double]
  , pcShowLegend :: Bool
  , pcPost       :: C.BoxTransform
  }

defaultPlotCfg :: PlotCfg
defaultPlotCfg = PlotCfg
  { pcWidth      = 280.0
  , pcHeight     = 205.0
  , pcTheme      = ThemeTextbook
  , pcXRange     = Nothing
  , pcYRange     = Nothing
  , pcXTicks     = Nothing
  , pcYTicks     = Nothing
  , pcShowGrid   = False
  , pcTitle      = Nothing
  , pcAxisLabels = Nothing
  , pcAsymptotes = []
  , pcShowLegend = False
  , pcPost       = mempty
  }

resolvePlotCfg :: HasCallStack => [PlotOpt] -> C.Draw PlotCfg
resolvePlotCfg opts = do
  let cfg = foldl' step defaultPlotCfg opts
  if not (checkFinite (pcWidth cfg) && pcWidth cfg > 0.0 && checkFinite (pcHeight cfg) && pcHeight cfg > 0.0)
    then labError "LAB_INVALID_PICTURE" "picture2d size width and height must be positive finite numbers"
    else do
      maybe (pure ()) (checkDomain "xrange") (pcXRange cfg)
      maybe (pure ()) (checkDomain "yrange") (pcYRange cfg)
      pure cfg
  where
    step c = \case
      PlotSize w h       -> c { pcWidth = w, pcHeight = h }
      PlotThemeOpt th    -> c { pcTheme = th }
      PlotXRange r       -> c { pcXRange = Just r }
      PlotYRange r       -> c { pcYRange = Just r }
      PlotXTicks ts      -> c { pcXTicks = Just ts }
      PlotYTicks ts      -> c { pcYTicks = Just ts }
      PlotShowGrid       -> c { pcShowGrid = True }
      PlotTitle t        -> c { pcTitle = Just t }
      PlotAxisLabels x y -> c { pcAxisLabels = Just (x, y) }
      PlotAsymptotes as  -> c { pcAsymptotes = pcAsymptotes c ++ as }
      PlotShowLegend     -> c { pcShowLegend = True }
      PlotPost tr        -> c { pcPost = pcPost c <> tr }

toPlotTheme :: PlotThemePreset -> PlotTheme
toPlotTheme = \case
  ThemeTextbook   -> themeTextbook
  ThemeMonograph  -> themeMonograph
  ThemeScientific -> themeScientific

plot :: HasCallStack => [Opt 'TPlot] -> (Double -> Double) -> Pic2D ()
plot opts f = emitItem2D (Item2DCurve opts f)

shade :: HasCallStack => [Opt 'TShade] -> (Double -> Double) -> Pic2D ()
shade opts f = emitItem2D (Item2DShade opts f)

point2d :: HasCallStack => [Opt 'TPoint2D] -> C.Pt2 -> Pic2D ()
point2d opts pt = emitItem2D (Item2DPoint opts pt)

node2d :: HasCallStack => C.Pt2 -> String -> Pic2D ()
node2d = node2dWith []

node2dWith :: HasCallStack => [Opt 'TLabel] -> C.Pt2 -> String -> Pic2D ()
node2dWith opts pt txt = emitItem2D (Item2DLabel opts pt txt)

rawPlot :: (Calc.Plot2D -> Calc.Plot2D) -> Pic2D ()
rawPlot f = emitItem2D (Item2DRaw f)

applyCurve :: HasCallStack => (Double, Double) -> [Opt 'TPlot] -> (Double -> Double) -> Maybe Calc.Plot2D -> C.Draw Calc.Plot2D
applyCurve defDom opts f mPlot = do
  let (mCol, mW, mDash, mDom, mLbl) = foldl' step (Nothing, Nothing, Nothing, Nothing, Nothing) opts
      dom = fromMaybe defDom mDom
  checkDomain "plot domain" dom
  case mW of
      Just w | not (checkFinite w && w > 0.0) ->
        labError "LAB_INVALID_PICTURE" "plot stroke width must be finite and > 0"
      _ -> do
        let explicit = case (mCol, mW, mDash) of
              (Nothing, Nothing, Nothing) -> Nothing
              _ ->
                let c = fromMaybe ink mCol
                    w = fromMaybe 1.35 mW
                in Just $ case mDash of
                     Just ds | not (null ds) -> dashedStroke c w ds
                     _                       -> strokeOf c w
        pure $ case (mPlot, explicit) of
          (Nothing, Nothing) -> case mLbl of
            Nothing -> Calc.plot f dom
            Just _  -> Calc.plotWith (strokeOf ink 1.35) mLbl f dom
          (Nothing, Just st) -> Calc.plotWith st mLbl f dom
          (Just p, Nothing)  -> Calc.addCurveAuto mLbl f dom p
          (Just p, Just st)  -> Calc.addCurve st mLbl f dom p
  where
    step (c, w, d, dm, l) = \case
      OptColor col     -> (Just col, w, d, dm, l)
      OptStroke col    -> (Just col, w, d, dm, l)
      OptWidth wv      -> (c, Just wv, d, dm, l)
      OptDash ds       -> (c, w, Just ds, dm, l)
      OptDomain1 r     -> (c, w, d, Just r, l)
      OptLegendLabel s -> (c, w, d, dm, Just s)
      _                -> (c, w, d, dm, l)

applyItem2D :: HasCallStack => (Double, Double) -> Calc.Plot2D -> Pic2DItem -> C.Draw Calc.Plot2D
applyItem2D defDom p0 = \case
  Item2DCurve opts f -> applyCurve defDom opts f (Just p0)
  Item2DShade opts f -> do
    let (col, alpha, mDom) = foldl' stepShade (blue, 0.25, Nothing) opts
        dom = fromMaybe defDom mDom
        C.Color r g b _ = col
    checkDomain "shade domain" dom
    if not (checkFinite alpha && alpha >= 0.0 && alpha <= 1.0)
      then labError "LAB_INVALID_PICTURE" "shade requires opacity in [0, 1]"
      else pure (Calc.addShadedIntegral (rgba r g b alpha) f dom p0)
  Item2DPoint opts pt@(x, y) -> do
    let (col, rad) = foldl' stepPt (ink, 2.5) opts
    if not (checkFinite x && checkFinite y && checkFinite rad && rad > 0.0)
      then labError "LAB_INVALID_PICTURE" "point2d requires finite coordinates and radius > 0"
      else pure (Calc.addPointMarker col rad pt p0)
  Item2DLabel opts pt@(x, y) txt -> do
    let (mCol, off) = foldl' stepLbl (Nothing, (0.0, 0.0)) opts
    if not (checkFinite x && checkFinite y)
      then labError "LAB_INVALID_PICTURE" "node2d anchor coordinates must be finite"
      else pure (Calc.labelAt pt off mCol txt p0)
  Item2DRaw fn -> pure (fn p0)
  where
    stepShade (c, a, d) = \case
      OptColor col -> (col, a, d)
      OptFill col  -> (col, a, d)
      OptAlpha av  -> (c, av, d)
      OptDomain1 r -> (c, a, Just r)
      _            -> (c, a, d)
    stepPt (c, r) = \case
      OptColor col -> (col, r)
      OptFill col  -> (col, r)
      OptWidth wv  -> (c, wv)
      _            -> (c, r)
    stepLbl (c, o) = \case
      OptColor col    -> (Just col, o)
      OptOffset2D off -> (c, off)
      _               -> (c, o)

applyPlotCfg :: PlotCfg -> Calc.Plot2D -> Calc.Plot2D
applyPlotCfg cfg p0 =
  let p1 = Calc.withViewport (pcWidth cfg) (pcHeight cfg) (Calc.withPlotTheme (toPlotTheme (pcTheme cfg)) p0)
      p2 = maybe p1 (`Calc.withXRange` p1) (pcXRange cfg)
      p3 = maybe p2 (`Calc.withYRange` p2) (pcYRange cfg)
      p4 = maybe p3 (`Calc.withXTicks` p3) (pcXTicks cfg)
      p5 = maybe p4 (`Calc.withYTicks` p4) (pcYTicks cfg)
      p6 = if pcShowGrid cfg then Calc.withGrid p5 else p5
      p7 = maybe p6 (`Calc.withTitle` p6) (pcTitle cfg)
      p8 = maybe p7 (\(xl, yl) -> Calc.withLabels xl yl p7) (pcAxisLabels cfg)
      p9 = if null (pcAsymptotes cfg) then p8 else Calc.withAsymptotes (pcAsymptotes cfg) p8
  in if pcShowLegend cfg then Calc.withLegend p9 else p9

picture2d :: HasCallStack => [PlotOpt] -> Pic2D () -> Figure
picture2d opts body = panelScope $ do
  cfg <- resolvePlotCfg opts
  let items = execPic2D body
      defDom = fromMaybe (-3.5, 3.5) (pcXRange cfg)
  pInit <- case items of
    (Item2DCurve cOpts f : rest) -> do
      pFirst <- applyCurve defDom cOpts f Nothing
      foldM (applyItem2D defDom) pFirst rest
    _ -> labError "LAB_INVALID_PICTURE" "picture2d requires at least one plot curve"
  box <- Calc.render2d (applyPlotCfg cfg pInit)
  C.transformBox (pcPost cfg) box
