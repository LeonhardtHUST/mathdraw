{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE StrictData #-}

-- Axis-free 2D vector drawing canvas over MathDraw.Core.renderOverlay,
-- with isotropic world-to-viewport mapping, arrowheads, LaTeX/text labels,
-- and optional one-flag handDrawn sketch conversion.
module MathDraw.Lab.Internal.PictureCanvas2D
  ( canvas2d
  , draw2d
  , circle
  , arc
  , polygon
  , dot2d
  , label2d
  , label2dWith
  , rawOverlay
  ) where

import Data.List (foldl')
import Data.Maybe (fromMaybe)
import GHC.Stack (HasCallStack)
import qualified MathDraw.Core as C
import MathDraw.Lab.Annotation (MeasuredLabel (..), measureText)
import MathDraw.Lab.Base (Figure, dashedStroke, labError, panelScope, rgba, strokeOf)
import MathDraw.Lab.Internal.PictureGeom (parseMathDelimiter)
import MathDraw.Lab.Internal.PictureOpts (checkDomain, checkFinite)
import MathDraw.Lab.Internal.PictureTypes
import MathDraw.Lab.Sketch (SketchFillStyle (..), SketchStyle (..), sketchExcalidraw, sketchOverlay)

data CanvasCfg = CanvasCfg
  { ccWidth   :: Double
  , ccHeight  :: Double
  , ccBounds  :: Maybe ((Double, Double), (Double, Double))
  , ccPadding :: Double
  , ccBg      :: Maybe C.Color
  , ccSketch  :: Maybe Int
  , ccPost    :: C.BoxTransform
  }

defaultCanvasCfg :: CanvasCfg
defaultCanvasCfg = CanvasCfg
  { ccWidth   = 280.0
  , ccHeight  = 240.0
  , ccBounds  = Nothing
  , ccPadding = 18.0
  , ccBg      = Just white
  , ccSketch  = Nothing
  , ccPost    = mempty
  }

data IsoMap = IsoMap Double Double Double

toScreen :: IsoMap -> C.Pt2 -> C.Pt2
toScreen (IsoMap sc ox oy) (x, y) = (ox + x * sc, oy + y * sc)

draw2d :: HasCallStack => [Opt 'TStroke] -> [C.Pt2] -> Canvas2D ()
draw2d opts pts = emitCanvas2D (C2Draw opts pts)

circle :: HasCallStack => [Opt 'TShape2D] -> C.Pt2 -> Double -> Canvas2D ()
circle opts c r = emitCanvas2D (C2Circle opts c r)

arc :: HasCallStack => [Opt 'TShape2D] -> C.Pt2 -> Double -> Double -> Double -> Canvas2D ()
arc opts c r a0 a1 = emitCanvas2D (C2Arc opts c r a0 a1)

polygon :: HasCallStack => [Opt 'TShape2D] -> [C.Pt2] -> Canvas2D ()
polygon opts pts = emitCanvas2D (C2Polygon opts pts)

dot2d :: HasCallStack => [Opt 'TPoint2D] -> C.Pt2 -> Canvas2D ()
dot2d opts pt = emitCanvas2D (C2Dot opts pt)

label2d :: HasCallStack => C.Pt2 -> String -> Canvas2D ()
label2d = label2dWith []

label2dWith :: HasCallStack => [Opt 'TLabel] -> C.Pt2 -> String -> Canvas2D ()
label2dWith opts pt txt = emitCanvas2D (C2Label opts pt txt)

rawOverlay :: C.OverlayNode -> Canvas2D ()
rawOverlay = emitCanvas2D . C2Raw

resolveCanvasCfg :: HasCallStack => [CanvasOpt] -> C.Draw CanvasCfg
resolveCanvasCfg opts = do
  let cfg = foldl' step defaultCanvasCfg opts
  if not (checkFinite (ccWidth cfg) && ccWidth cfg > 0.0 && checkFinite (ccHeight cfg) && ccHeight cfg > 0.0)
    then labError "LAB_INVALID_PICTURE" "canvas2d size width and height must be positive finite numbers"
    else if not (checkFinite (ccPadding cfg) && ccPadding cfg >= 0.0)
      then labError "LAB_INVALID_PICTURE" "canvas2d padding must be finite and >= 0"
      else do
        case ccBounds cfg of
          Just (xr, yr) -> checkDomain "bounds x" xr >> checkDomain "bounds y" yr
          Nothing       -> pure ()
        pure cfg
  where
    step c = \case
      CanvasSize w h       -> c { ccWidth = w, ccHeight = h }
      CanvasBounds xr yr   -> c { ccBounds = Just (xr, yr) }
      CanvasPadding p      -> c { ccPadding = p }
      CanvasBg col         -> c { ccBg = Just col }
      CanvasHandDrawn seed -> c { ccSketch = Just seed }
      CanvasPost tr        -> c { ccPost = ccPost c <> tr }

itemSamplePts :: Canvas2DItem -> [C.Pt2]
itemSamplePts = \case
  C2Draw _ pts          -> pts
  C2Circle _ (x, y) r   -> [(x - r, y - r), (x + r, y + r)]
  C2Arc _ (x, y) r a b  ->
    let ts = [a + (b - a) * fromIntegral k / 16.0 | k <- [0 :: Int .. 16]]
    in (x, y) : [(x + r * cos (t * pi / 180.0), y + r * sin (t * pi / 180.0)) | t <- ts]
  C2Polygon _ pts       -> pts
  C2Dot _ pt            -> [pt]
  C2Label _ pt _        -> [pt]
  C2Raw _               -> []

computeIsoMap :: CanvasCfg -> [Canvas2DItem] -> IsoMap
computeIsoMap cfg items =
  let ((x0, x1), (y0, y1)) = case ccBounds cfg of
        Just b  -> b
        Nothing -> inferBounds (concatMap itemSamplePts items)
      pad = min (ccPadding cfg) (0.4 * min (ccWidth cfg) (ccHeight cfg))
      availW = max 1.0 (ccWidth cfg - 2.0 * pad)
      availH = max 1.0 (ccHeight cfg - 2.0 * pad)
      spanX = max 1.0e-6 (x1 - x0)
      spanY = max 1.0e-6 (y1 - y0)
      sc = min (availW / spanX) (availH / spanY)
      ox = 0.5 * (ccWidth cfg - spanX * sc) - x0 * sc
      oy = 0.5 * (ccHeight cfg - spanY * sc) - y0 * sc
  in IsoMap sc ox oy

inferBounds :: [C.Pt2] -> ((Double, Double), (Double, Double))
inferBounds pts = case filter (\(x, y) -> checkFinite x && checkFinite y) pts of
  [] -> ((-1.0, 1.0), (-1.0, 1.0))
  ps ->
    let xs = map fst ps
        ys = map snd ps
        (minX, maxX) = (minimum xs, maximum xs)
        (minY, maxY) = (minimum ys, maximum ys)
        dx = if maxX - minX < 1.0e-6 then 1.0 else (maxX - minX) * 0.05
        dy = if maxY - minY < 1.0e-6 then 1.0 else (maxY - minY) * 0.05
    in ((minX - dx, maxX + dx), (minY - dy, maxY + dy))

polyCmds :: Bool -> [C.Pt2] -> [C.PathCmd]
polyCmds isClosed = \case
  []     -> []
  (p:ps) -> C.MoveTo p : map C.LineTo ps ++ [C.ClosePath | isClosed]

arrowHead :: C.Color -> Double -> C.Pt2 -> C.Pt2 -> C.OverlayNode
arrowHead col w (x0, y0) (x1, y1) =
  let dx = x1 - x0
      dy = y1 - y0
      len = max 1.0e-9 (sqrt (dx * dx + dy * dy))
      (ux, uy) = (dx / len, dy / len)
      (nx, ny) = (-uy, ux)
      hl = max 6.0 (4.6 * w)
      hw = hl * 0.36
      back = hl * 0.78
      pTip = (x1, y1)
      pL   = (x1 - hl * ux + hw * nx, y1 - hl * uy + hw * ny)
      pMid = (x1 - back * ux, y1 - back * uy)
      pR   = (x1 - hl * ux - hw * nx, y1 - hl * uy - hw * ny)
  in C.OverlayPath (C.Path2DItem (polyCmds True [pTip, pL, pMid, pR]) (Just col) C.FillNonZero Nothing)

resolveShapeStyle :: HasCallStack => [Opt 'TShape2D] -> C.Draw (Maybe C.Color, Maybe C.StrokeStyle)
resolveShapeStyle opts = do
  let (mCol, mFill, mStr, mW, mDash, mAlpha, mOut) =
        foldl' step (Nothing, Nothing, Nothing, Nothing, Nothing, Nothing, Just (Just 1.15)) opts
  case mAlpha of
    Just a | not (checkFinite a && a >= 0.0 && a <= 1.0) ->
      labError "LAB_INVALID_PICTURE" "opacity/glass must be in [0, 1]"
    _ -> pure ()
  let fillC = fmap (applyAlpha (fromMaybe 1.0 mAlpha)) mFill
      w = fromMaybe 1.15 mW
      stCol = case (mStr, mCol, mFill) of
        (Just c, _, _)        -> Just c
        (Nothing, Just c, _)  -> Just c
        (Nothing, Nothing, Nothing) -> Just ink
        (Nothing, Nothing, Just c)  -> Just c
      mkStroke c = case mDash of
        Just ds | not (null ds) -> dashedStroke c w ds
        _                       -> strokeOf c w
      st = case mOut of
        Just Nothing -> Nothing
        _            -> fmap mkStroke stCol
  if not (checkFinite w && w > 0.0)
    then labError "LAB_INVALID_PICTURE" "shape stroke width must be finite and > 0"
    else pure (fillC, st)
  where
    applyAlpha a (C.Color r g b a0) = rgba r g b (a0 * a)
    step (c, f, st, w, d, a, o) = \case
      OptColor col   -> (Just col, f, st, w, d, a, o)
      OptFill col    -> (c, Just col, st, w, d, a, o)
      OptStroke col  -> (c, f, Just col, w, d, a, o)
      OptWidth wv    -> (c, f, st, Just wv, d, a, o)
      OptDash ds     -> (c, f, st, w, Just ds, a, o)
      OptAlpha av    -> (c, f, st, w, d, Just av, o)
      OptOutline mo  -> (c, f, st, w, d, a, Just mo)
      _              -> (c, f, st, w, d, a, o)

renderDraw2D :: HasCallStack => IsoMap -> [Opt 'TStroke] -> [C.Pt2] -> C.Draw [C.OverlayNode]
renderDraw2D im opts pts = do
  let (col, w, ds, aStart, aEnd) = foldl' step (ink, 1.25, [], False, False) opts
  if length pts < 2 || not (all (\(x, y) -> checkFinite x && checkFinite y) pts)
    then labError "LAB_INVALID_PICTURE" "draw2d requires at least 2 finite 2D points"
    else if not (checkFinite w && w > 0.0)
      then labError "LAB_INVALID_PICTURE" "draw2d stroke width must be finite and > 0"
      else do
        let spts = map (toScreen im) pts
            st = if null ds then strokeOf col w else dashedStroke col w ds
            lineNode = C.OverlayPath (C.Path2DItem (polyCmds False spts) Nothing C.FillNonZero (Just st))
            headEnd = case reverse spts of
              (p1 : p0 : _) | aEnd -> [arrowHead col w p0 p1]
              _                    -> []
            headStart = case spts of
              (p0 : p1 : _) | aStart -> [arrowHead col w p1 p0]
              _                      -> []
        pure (lineNode : headStart ++ headEnd)
  where
    step (c, w, d, s, e) = \case
      OptColor col    -> (col, w, d, s, e)
      OptStroke col   -> (col, w, d, s, e)
      OptWidth wv     -> (c, wv, d, s, e)
      OptDash pat     -> (c, w, pat, s, e)
      OptArrow s' e'  -> (c, w, d, s', e')
      _               -> (c, w, d, s, e)

renderCanvasItem :: HasCallStack => IsoMap -> Canvas2DItem -> C.Draw [C.OverlayNode]
renderCanvasItem im = \case
  C2Draw opts pts -> renderDraw2D im opts pts
  C2Circle opts (cx, cy) r -> do
    if not (checkFinite cx && checkFinite cy && checkFinite r && r > 0.0)
      then labError "LAB_INVALID_PICTURE" "circle requires finite center and radius > 0"
      else do
        (mFill, mSt) <- resolveShapeStyle opts
        let n = 72 :: Int
            pts = [ toScreen im (cx + r * cos a, cy + r * sin a)
                  | k <- [0 .. n - 1], let a = 2.0 * pi * fromIntegral k / fromIntegral n ]
        pure [C.OverlayPath (C.Path2DItem (polyCmds True pts) mFill C.FillNonZero mSt)]
  C2Arc opts center@(cx, cy) r deg0 deg1 -> do
    if not (checkFinite cx && checkFinite cy && checkFinite r && r > 0.0 && checkFinite deg0 && checkFinite deg1)
      then labError "LAB_INVALID_PICTURE" "arc requires finite center, radius > 0, and finite angles"
      else do
        (mFill, mSt) <- resolveShapeStyle opts
        let n = max 12 (ceiling (abs (deg1 - deg0) / 5.0) :: Int)
            arcPts = [ toScreen im (cx + r * cos a, cy + r * sin a)
                     | k <- [0 .. n]
                     , let a = (deg0 + (deg1 - deg0) * fromIntegral k / fromIntegral n) * pi / 180.0 ]
            scCenter = toScreen im center
            (cmds, fillC) = case mFill of
              Just fc -> (polyCmds True (scCenter : arcPts), Just fc)
              Nothing -> (polyCmds False arcPts, Nothing)
        pure [C.OverlayPath (C.Path2DItem cmds fillC C.FillNonZero mSt)]
  C2Polygon opts pts -> do
    if length pts < 3 || not (all (\(x, y) -> checkFinite x && checkFinite y) pts)
      then labError "LAB_INVALID_PICTURE" "polygon requires at least 3 finite 2D points"
      else do
        (mFill, mSt) <- resolveShapeStyle opts
        pure [C.OverlayPath (C.Path2DItem (polyCmds True (map (toScreen im) pts)) mFill C.FillNonZero mSt)]
  C2Dot opts pt@(x, y) -> do
    let (col, rad) = foldl' stepDot (ink, 2.6) opts
    if not (checkFinite x && checkFinite y && checkFinite rad && rad > 0.0)
      then labError "LAB_INVALID_PICTURE" "dot2d requires finite coordinates and radius > 0"
      else do
        let (sx, sy) = toScreen im pt
            pts = [ (sx + rad * cos a, sy + rad * sin a)
                  | k <- [0 :: Int .. 23], let a = 2.0 * pi * fromIntegral k / 24.0 ]
        pure [C.OverlayPath (C.Path2DItem (polyCmds True pts) (Just col) C.FillNonZero Nothing)]
  C2Label opts pt@(x, y) txt -> do
    let (col, fsz, (dx, dy)) = foldl' stepLbl (ink, 10.5, (0.0, 0.0)) opts
    if not (checkFinite x && checkFinite y && checkFinite fsz && fsz > 0.0)
      then labError "LAB_INVALID_PICTURE" "label2d requires finite anchor and fontSize > 0"
      else do
        let (sx, sy) = toScreen im pt
        case parseMathDelimiter txt of
          Just _ -> do
            asset <- C.assetFormula C.FormulaLaTeX txt
            let (w0, h0) = C.assetSizePt asset
                sc = fsz / 10.5
                (w, h) = (w0 * sc, h0 * sc)
            pure [C.OverlayStamp (C.StampedAsset2D (sx - 0.5 * w + dx) (sy - 0.5 * h + dy) w h asset (Just col))]
          Nothing -> do
            ml <- measureText fsz col txt
            let (w, h) = (mlWidthPt ml, mlHeightPt ml)
            pure [C.OverlayStamp (C.StampedAsset2D (sx - 0.5 * w + dx) (sy - 0.5 * h + dy) w h (mlAsset ml) (Just col))]
  C2Raw node -> pure [node]
  where
    stepDot (c, r) = \case
      OptColor col -> (col, r)
      OptFill col  -> (col, r)
      OptWidth wv  -> (c, wv)
      _            -> (c, r)
    stepLbl (c, f, o) = \case
      OptColor col    -> (col, f, o)
      OptFontSize sz  -> (c, sz, o)
      OptOffset2D off -> (c, f, off)
      _               -> (c, f, o)

canvas2d :: HasCallStack => [CanvasOpt] -> Canvas2D () -> Figure
canvas2d opts body = panelScope $ do
  cfg <- resolveCanvasCfg opts
  let items = execCanvas2D body
      im = computeIsoMap cfg items
      vp = C.Viewport (ccWidth cfg) (ccHeight cfg)
  nodes <- concat <$> mapM (renderCanvasItem im) items
  let bgRect = case ccBg cfg of
        Nothing  -> []
        Just col ->
          let frame = strokeOf (rgba 0.78 0.81 0.85 0.65) 0.5
              rectPts = [(0, 0), (ccWidth cfg, 0), (ccWidth cfg, ccHeight cfg), (0, ccHeight cfg)]
          in [C.OverlayPath (C.Path2DItem (polyCmds True rectPts) (Just col) C.FillNonZero (Just frame))]
      contentLayer = C.Overlay2DLayer Nothing C.FillNonZero 1.0 nodes
      styledLayer = case ccSketch cfg of
        Nothing   -> contentLayer
        Just seed ->
          let st = (sketchExcalidraw seed)
                { skRoughness = 1.15
                , skBowing = 0.85
                , skFillStyle = SketchFillHachure
                , skHachureGap = 5.0
                , skHachureWidth = 0.65
                }
          in sketchOverlay st contentLayer
      fullLayer = C.Overlay2DLayer Nothing C.FillNonZero 1.0 (bgRect ++ C.overlayNodes styledLayer)
  box <- C.renderOverlay vp fullLayer
  C.transformBox (ccPost cfg) box
