-- Orthogonal, deterministic Excalidraw / Rough.js-style hand-drawn contour
-- transformer for 2D paths, Overlay2DLayers, Euclid scenes, arbitrary font
-- outlines (via Core.Text.glyphRunOutlines), formulas, and projected strokes.
module MathDraw.Lab.Sketch
  ( -- * Style Configuration & Presets
    SketchFillStyle (..)
  , GlyphSketchMode (..)
  , GlyphLayout (..)
  , SketchStyle (..)
  , defaultSketchStyle
  , sketchExcalidraw
  , sketchPencil
  , sketchGlyph
  , sketchTitleHatch
    -- * Low-Level Path Sketchers
  , sketchSegment
  , sketchPolyline
  , sketchPolygon
  , sketchCircle
  , sketchPath
  , sketchPathItem
  , sketchRegion
  , hachureFillRings
    -- * Orthogonal Layer & Scene Transformers
  , sketchOverlay
  , sketchEuclid
    -- * Arbitrary Font & Formula Outline Sketching
  , sketchGlyphOutlines
  , sketchText
  , sketchFormula
    -- * Projected paths and scalar regions
  , sketchPen
  , hatchShadow
  ) where

import Control.Monad (when)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (strokeOf)
import MathDraw.Lab.Euclid
import MathDraw.Lab.Formula (Formula (..), FormulaItem (..))
import MathDraw.Lab.Internal.SketchMath

-- ============================================================================
-- Low-Level Path & Geometry Sketchers
-- ============================================================================

sketchSegment :: SketchStyle -> Int -> C.Pt2 -> C.Pt2 -> [[C.PathCmd]]
sketchSegment = sketchSegmentCmds

sketchPolyline :: SketchStyle -> Int -> [C.Pt2] -> [[C.PathCmd]]
sketchPolyline st tag = sketchPolylineCmds st tag False

sketchPolygon :: SketchStyle -> Int -> [C.Pt2] -> [[C.PathCmd]]
sketchPolygon st tag = sketchPolylineCmds st tag True

sketchCircle :: SketchStyle -> Int -> C.Pt2 -> Double -> [[C.PathCmd]]
sketchCircle st tag (cx, cy) r
  | r <= 1.0e-9 = []
  | otherwise =
      let passes = max 1 (skStrokePasses st)
          n = 48 :: Int
          mkPass pIdx =
            let s0 = hashSeed (skSeed st) (tag * 613 + pIdx * 97)
                (angOff, s1) = randUnit s0
                (rxJit, s2)  = randSigned s1
                (ryJit, _)   = randSigned s2
                rough = max 0.0 (skRoughness st)
                scaleAmp = min (0.045 * r * rough) (1.2 * rough)
                rx = r * (1.0 + 0.025 * rough * rxJit)
                ry = r * (1.0 + 0.025 * rough * ryJit)
                overlap = 0.08 * min 1.0 rough
                pts =
                  [ let th = 2.0 * pi * (angOff + (1.0 + overlap) * fromIntegral i / fromIntegral n)
                        base = (cx + rx * cos th, cy + ry * sin th)
                        (wx, wy) = wobbleField2D (skSeed st + tag * 31 + pIdx * 17)
                                     (max 0.02 (skNoiseFreq st * 1.4 / max 0.4 r)) scaleAmp base
                    in (fst base + wx, snd base + wy)
                  | i <- [0 .. n]
                  ]
            in case pts of
                 (p : ps) -> C.MoveTo p : map C.LineTo ps
                 []       -> []
      in [mkPass p | p <- [0 .. passes - 1]]

-- Convert an arbitrary PathCmd sequence into hand-drawn stroke passes.
sketchPath :: SketchStyle -> Int -> [C.PathCmd] -> [[C.PathCmd]]
sketchPath st tag = sketchStrokeCmds st tag (C.NaturalEnd,C.NaturalEnd) Nothing

strokeItems :: C.StrokeStyle -> [[C.PathCmd]] -> [C.Path2DItem]
strokeItems ss passes =
  [ C.Path2DItem cmds Nothing C.FillNonZero (Just ss {C.strokeWidth = C.strokeWidth ss * scale})
  | (scale,cmds) <- zip (1 : repeat 0.78) passes, not (null cmds) ]

invalidStyle :: String -> Either C.DrawError a
invalidStyle = Left . C.DrawError "INVALID_SKETCH_STYLE"

validatePen :: SketchStyle -> Either C.DrawError ()
validatePen st
  | skStrokePasses st <= 0 = invalidStyle "stroke passes must be positive"
  | any (\v -> v < 0 || isNaN v || isInfinite v) parameters =
      invalidStyle "pen parameters must be finite and nonnegative"
  | otherwise = Right ()
  where parameters = [skRoughness st, skBowing st, skOvershoot st, skNoiseFreq st]

validateHatch :: SketchStyle -> Either C.DrawError ()
validateHatch st
  | gap <= 0 || width <= 0 || any (\x -> isNaN x || isInfinite x) [gap,width,skHachureAngle st] =
      invalidStyle "hatch angle must be finite and width and spacing must be finite and positive"
  | otherwise = Right ()
  where
    gap = skHachureGap st
    width = skHachureWidth st

profileRings :: [C.ProfileRegion] -> [[C.Pt2]]
profileRings = concatMap (\part -> C.profileOuter part : C.profileHoles part)

regionPath :: C.Region2 -> C.Draw [C.PathCmd]
regionPath region = concatMap ring . profileRings <$> C.regionComponents region
  where
    ring [] = []
    ring (p:ps) = C.MoveTo p : map C.LineTo ps ++ [C.ClosePath]

-- The engine keeps placement, opacity, clipping and phase. Only local path
-- data is returned. Splits along one chain use the same seed and arc domain.
sketchPen :: SketchStyle -> C.PaintView -> Either C.DrawError C.Edit
sketchPen st view = do
  validatePen st
  case C.viewPath view of
    Just item | Just ss <- C.pathStroke item ->
      let tips = (C.viewStart view, C.viewEnd view)
          tag = fromIntegral (C.viewStrokeId view)
          strokes = sketchStrokeCmds st tag tips (Just (C.viewArc view)) (C.pathCmds item)
      in Right (C.Replace (strokeItems ss strokes))
    _ -> Right C.Keep

-- A constant field has no relative contrast. Use its absolute luminance
-- so that a white patch remains blank even when it owns level zero.
hatchShadow :: SketchStyle -> C.PaintView -> Either C.DrawError C.Edit
hatchShadow st view = do
  validatePen st
  validateHatch st
  pure (maybe C.Keep hatch (C.viewBand view))
  where
    hatch band =
      let (lo,hi) = C.bandRange band
          C.Color r g b _ = C.bandColor band
          tone | hi == lo = 0.2126*r + 0.7152*g + 0.0722*b
               | otherwise = fromIntegral (C.bandLevel band) / fromIntegral (C.bandLevels band)
          kind = if tone < 0.25 then SketchFillCrossHatch else SketchFillHachure
          cmds = hachureFillRings (st {skFillStyle = kind}) (fromIntegral (C.viewStrokeId view))
                   (profileRings (C.bandRegions band))
          ink = strokeOf (C.Color 0.09 0.12 0.16 1) (skHachureWidth st)
      in C.Replace [C.Path2DItem cmds Nothing C.FillNonZero (Just ink) | tone < 0.5, not (null cmds)]


-- Clip the finished strokes, including curvature, joins and caps. The outline
-- is a separate, centred pen and does not affect the fill's support.
hatched :: SketchStyle -> Int -> [C.PathCmd] -> C.FillRule -> C.StrokeStyle -> [C.OverlayNode]
hatched st tag clip rule pen
  | null cmds = []
  | otherwise = [C.OverlayGroup (C.Overlay2DLayer (Just clip) rule 1 [ink])]
  where
    cmds = hachureFillPath st tag clip
    ink = C.OverlayPath (C.Path2DItem cmds Nothing C.FillNonZero (Just pen))

sketchPathItem :: SketchStyle -> Int -> C.Path2DItem -> [C.OverlayNode]
sketchPathItem st tag it
  | null cmds = []
  | otherwise = fill ++ outline
  where
    cmds = C.pathCmds it
    fill = case C.pathFill it of
      Nothing -> []
      Just _ | skFillStyle st == SketchFillSolid -> [C.OverlayPath it {C.pathStroke = Nothing}]
      Just col -> hatched st (tag * 37 + 11) cmds (C.pathFillRule it) (strokeOf col (skHachureWidth st))
    outline = case C.pathStroke it of
      Nothing -> []
      Just ss -> map C.OverlayPath (strokeItems ss (sketchPath st (tag * 43 + 3) cmds))

sketchRegion :: SketchStyle -> Int -> Maybe C.Color -> Maybe C.StrokeStyle
             -> C.Region2 -> C.Draw [C.OverlayNode]
sketchRegion st tag fill pen region = do
  either C.drawError pure $ do
    validatePen st
    when (fill /= Nothing && skFillStyle st /= SketchFillSolid) (validateHatch st)
  cmds <- regionPath region
  pure (sketchPathItem st tag (C.Path2DItem cmds fill C.FillEvenOdd pen))

-- ============================================================================
-- Orthogonal Overlay2DLayer & Euclid Transformers
-- ============================================================================

sketchOverlay :: SketchStyle -> C.Overlay2DLayer -> C.Overlay2DLayer
sketchOverlay st layer =
  layer { C.overlayNodes = concatMap (sketchNode st) (zip [0 :: Int ..] (C.overlayNodes layer)) }
  where
    sketchNode s (idx, C.OverlayPath it) = sketchPathItem s (idx + 1) it
    sketchNode _ (_, stamp@(C.OverlayStamp _)) = [stamp]
    sketchNode s (idx, C.OverlayGroup sub) =
      [C.OverlayGroup (sketchOverlay (s { skSeed = skSeed s + idx * 101 + 7 }) sub)]

-- World-unit helper for EuclidItem conversion (maps Euclid shapes to hand-drawn EuclidItems).
sketchEuclid :: SketchStyle -> [EuclidItem] -> [EuclidItem]
sketchEuclid st items = concatMap (sketchOne st) (zip [0 :: Int ..] items)
  where
    sketchOne s (idx, EuSegment a b ss) =
      let passes = sketchSegmentCmds s (idx + 1) a b
      in concatMap (\cs -> cmdsToEuSegs ss cs) passes
    sketchOne s (idx, EuPolygon pts mFill mStroke) =
      let fillIts = case mFill of
            Nothing -> []
            Just col -> case skFillStyle s of
              SketchFillSolid -> [EuPolygon (wobbleRing s idx pts) (Just col) Nothing]
              _ -> let hCmds = hachureFillRings s (idx * 37 + 5) [pts]
                       baseW = maybe 0.9 C.strokeWidth mStroke
                       hSt   = strokeOf col (max 0.35 (baseW * skHachureWidth s))
                   in cmdsToEuSegs hSt hCmds
          strokeIts = case mStroke of
            Nothing -> []
            Just ss -> concatMap (cmdsToEuSegs ss) (sketchPolygon s (idx * 29 + 3) pts)
      in fillIts ++ strokeIts
    sketchOne s (idx, EuCircle c r mFill mStroke) =
      let ring = [(fst c + r * cos (2.0 * pi * fromIntegral i / 48.0), snd c + r * sin (2.0 * pi * fromIntegral i / 48.0)) | i <- [0 :: Int .. 47]]
          fillIts = case mFill of
            Nothing -> []
            Just col -> case skFillStyle s of
              SketchFillSolid -> [EuPolygon (wobbleRing s idx ring) (Just col) Nothing]
              _ -> let hCmds = hachureFillRings s (idx * 41 + 9) [ring]
                       baseW = maybe 0.9 C.strokeWidth mStroke
                       hSt   = strokeOf col (max 0.35 (baseW * skHachureWidth s))
                   in cmdsToEuSegs hSt hCmds
          strokeIts = case mStroke of
            Nothing -> []
            Just ss -> concatMap (cmdsToEuSegs ss) (sketchCircle s (idx * 31 + 7) c r)
      in fillIts ++ strokeIts
    sketchOne s (idx, EuClipped c r isOut kids) =
      [EuClipped c r isOut (sketchEuclid (s { skSeed = skSeed s + idx * 71 }) kids)]
    sketchOne s (idx, EuFillEvenOdd col kids) =
      [EuFillEvenOdd col (sketchEuclid (s { skSeed = skSeed s + idx * 83 }) kids)]
    sketchOne _ (_, other) = [other]

wobbleRing :: SketchStyle -> Int -> [C.Pt2] -> [C.Pt2]
wobbleRing st idx pts =
  [ let (wx, wy) = wobbleField2D (skSeed st + idx * 19) (skNoiseFreq st) (0.35 * skRoughness st) p
    in (fst p + wx, snd p + wy)
  | p <- pts ]

cmdsToEuSegs :: C.StrokeStyle -> [C.PathCmd] -> [EuclidItem]
cmdsToEuSegs ss cmds =
  let subs = flattenPathCmds 0.08 cmds
      toSegs (pts, closed) =
        let pairs = if closed then zip pts (drop 1 pts ++ take 1 pts) else zip pts (drop 1 pts)
        in [EuSegment a b ss | (a, b) <- pairs]
  in concatMap toSegs subs

-- ============================================================================
-- Arbitrary Font & Formula Outline Sketching
-- ============================================================================

data GlyphLayout = PerGlyph | JoinedRun deriving (Eq, Show)

jitterGlyph :: SketchStyle -> Int -> Double -> [C.PathCmd] -> [C.PathCmd]
jitterGlyph st _ _ cmds | skGlyphJitter st == 0 = cmds
jitterGlyph st idx emSize cmds =
  case pathBounds cmds of
    Nothing -> cmds
    Just (x0, x1, y0, y1) ->
      let cx = 0.5 * (x0 + x1)
          cy = 0.5 * (y0 + y1)
          s0 = hashSeed (skSeed st) (idx * 173 + 29)
          (uAng,   s1) = randSigned s0
          (uDy,    s2) = randSigned s1
          (uShear, s3) = randSigned s2
          (uSx,    s4) = randSigned s3
          (uSy,    _)  = randSigned s4
          jit = max 0.0 (skGlyphJitter st)
          ang = uAng * jit * 0.115
          dy  = uDy  * jit * 0.072 * emSize
          shx = (-0.055 + uShear * 0.085) * jit
          sx  = 1.0 + uSx * jit * 0.055
          sy  = 1.0 + uSy * jit * 0.065
          ca  = cos ang
          sa  = sin ang
          xf (x, y) =
            let rx = (x - cx) * sx + shx * ry
                ry = (y - cy) * sy
            in (cx + ca * rx - sa * ry, cy + sa * rx + ca * ry + dy)
      in transformPathCmds xf cmds

-- Two shears share one coordinate system across marks, rules and counters.
-- Each depends only on the other coordinate, so neither can fold the plane.
deformRun :: SketchStyle -> GlyphLayout -> Int -> Double -> [C.PathCmd] -> [C.PathCmd]
deformRun st layout pass em
  | em <= 0 || (jit == 0 && amp == 0) = id
  | otherwise = warpPathCmds (em / 4) warp
  where
    jit = case layout of
      PerGlyph -> 0
      JoinedRun -> skGlyphJitter st
    amp = skRoughness st * 0.044 * em
    noise = wobbleField2D (skSeed st + pass * 97) (skNoiseFreq st * 22 / em) amp
    ph = fromIntegral (skSeed st `mod` 97) * 0.13
    warp (x,y) =
      let u = x - 0.065 * jit * y + fst (noise (0,y))
          wave = 0.052 * sin (1.7 * u/em + ph) + 0.026 * cos (3.5 * u/em - ph)
      in (u, y + jit * em * wave + snd (noise (u,0)))

glyphInk :: SketchStyle -> Int -> Double -> C.Color -> C.FillRule
         -> (Int -> [C.PathCmd]) -> [C.OverlayNode]
glyphInk st tag em ink rule draw
  | null first = []
  | otherwise = case skGlyphMode st of
      GlyphWobble -> [C.OverlayPath (C.Path2DItem first (Just ink) rule (Just (strokeOf ink (0.026 * em))))]
      GlyphOutlineOnly -> outlines
      GlyphHatch -> hatched hatch tag first rule (strokeOf ink (skHachureWidth st)) ++ outlines
  where
    first = draw 0
    hatch | skFillStyle st == SketchFillSolid = st {skFillStyle = SketchFillHachure}
          | otherwise = st
    C.Color r g b a = ink
    outline pass =
      let cmds = if pass == 0 then first else draw pass
          col = if pass == 0 then ink else C.Color r g b (a * 0.72)
          width = if pass == 0 then 0.030 * em else 0.0234 * em
      in C.OverlayPath (C.Path2DItem cmds Nothing rule (Just (strokeOf col width)))
    outlines = map outline [0 .. skStrokePasses st - 1]

sketchGlyphOutlines :: SketchStyle -> C.Pt2 -> Double -> C.Color -> [[C.PathCmd]] -> [C.OverlayNode]
sketchGlyphOutlines st origin em ink = concat . zipWith glyph [0 ..]
  where
    glyph idx cmds =
      let posed = jitterGlyph st idx em cmds
          draw pass = transformPathCmds (offset origin) (deformRun st PerGlyph pass em posed)
      in glyphInk st (idx * 61 + 13) em ink C.FillNonZero draw

offset :: C.Pt2 -> C.Pt2 -> C.Pt2
offset (dx,dy) (x,y) = (x+dx,y+dy)

-- Text assets are normalized to the ink rectangle, not the advance box.
-- Resolve overlaps before applying a common deformation to the whole run.
runPath :: C.Pt2 -> C.Color -> C.GlyphRun -> C.Draw [C.PathCmd]
runPath origin ink run = case C.inkBounds (C.glyphRunMetrics run) of
  Nothing -> pure []
  Just (l,b,_,t) -> do
    asset <- C.assetGlyphRun ink run
    cmds <- C.regionFromAsset (t-b) asset >>= regionPath
    pure (transformPathCmds (offset (offset origin (l,b))) cmds)

validateGlyph :: SketchStyle -> Double -> C.Draw ()
validateGlyph st em = either C.drawError pure $ do
  validatePen st
  let jit = skGlyphJitter st
  when (not (em > 0) || isInfinite em) (invalidStyle "em size must be finite and positive")
  when (not (jit >= 0) || isInfinite jit) (invalidStyle "glyph jitter must be finite and nonnegative")
  when (skGlyphMode st == GlyphHatch) (validateHatch st)

sketchText :: SketchStyle -> GlyphLayout -> C.TextSpec -> C.Pt2 -> C.Color -> String
           -> C.Draw (C.TextMetrics, [C.OverlayNode])
sketchText st layout spec origin ink txt = C.withScope C.ReleaseAll $ do
  let em = C.textSizePt spec
  validateGlyph st em
  run <- C.shapeText spec txt
  nodes <- case layout of
    PerGlyph -> do
      outlines <- C.glyphRunOutlines run
      pure (sketchGlyphOutlines st origin em ink outlines)
    JoinedRun -> do
      cmds <- runPath (0,0) ink run
      pure (glyphInk st 13 em ink C.FillEvenOdd
              (\pass -> transformPathCmds (offset origin) (deformRun st JoinedRun pass em cmds)))
  pure (C.glyphRunMetrics run,nodes)

-- A formula shares its baseline and deformation across all its parts.
-- Vector stamps supply a filled region. Explicit path pens remain strokes.
sketchFormula :: SketchStyle -> C.Pt2 -> Double -> Formula -> C.Draw [C.OverlayNode]
sketchFormula st origin em (Formula _ items) = C.withScope C.ReleaseAll $ do
  validateGlyph st em
  concat <$> mapM render items
  where
    place pass = transformPathCmds (offset origin) . deformRun st JoinedRun pass em
    filled ink rule cmds = glyphInk st 13 em ink rule (\pass -> place pass cmds)
    render (FormulaGlyphs at ink run) = filled ink C.FillEvenOdd <$> runPath at ink run
    render (FormulaPath it) =
      let cmds = C.pathCmds it
          fill = maybe [] (\c -> filled c (C.pathFillRule it) cmds) (C.pathFill it)
          stroke = [C.OverlayPath it {C.pathCmds = place 0 cmds, C.pathFill = Nothing}
                   | C.pathStroke it /= Nothing]
      in pure (fill ++ stroke)
    render (FormulaStamp stamp) = do
      let asset = C.stampAsset stamp
          (w,h) = C.assetSizePt asset
          sx = C.stampWidthPt stamp / w
          sy = C.stampHeightPt stamp / h
          xf (x,y) = (C.stampXPt stamp + sx*x, C.stampYPt stamp + sy*y)
          ink = maybe (C.Color 0.1 0.1 0.15 1) id (C.stampColor stamp)
      cmds <- C.regionFromAsset h asset >>= regionPath
      pure (filled ink C.FillEvenOdd (transformPathCmds xf cmds))
