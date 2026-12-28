-- Orthogonal, deterministic Excalidraw / Rough.js-style hand-drawn contour
-- transformer for 2D paths, Overlay2DLayers, Euclid scenes, arbitrary font
-- outlines (via Core.Text.glyphRunOutlines), formulas, and 3D Lab curves.
module MathDraw.Lab.Sketch
  ( -- * Style Configuration & Presets
    SketchFillStyle (..)
  , GlyphSketchMode (..)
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
  , hachureFillRings
    -- * Orthogonal Layer & Scene Transformers
  , sketchOverlay
  , sketchEuclid
    -- * Arbitrary Font & Formula Outline Sketching
  , sketchGlyphOutlines
  , sketchText
  , sketchFormula
    -- * Lab-Side 3D Curve Sketching
  , sketchCurve3D
  ) where

import qualified MathDraw.Core as C
import MathDraw.Lab.Base (strokeOf)
import MathDraw.Lab.Euclid
import MathDraw.Lab.Formula (Formula, FormulaError, formulaToPaths)
import MathDraw.Lab.Geometry (curve3d)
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
sketchPath st tag cmds =
  let subs = flattenPathCmds 1.6 cmds
      passes = max 1 (skStrokePasses st)
      rough = max 0.0 (skRoughness st)
      mkPass pIdx = concat
        [ if length pts <= 6
            then concat (sketchPolylineCmds (st { skStrokePasses = 1 }) (tag * 13 + pIdx * 7 + sIdx) closed pts)
            else let amp = min 1.6 (0.75 * rough)
                     wPts = [ let (wx, wy) = wobbleField2D (skSeed st + tag * 53 + pIdx * 29 + sIdx)
                                               (skNoiseFreq st) amp pt
                              in (fst pt + wx, snd pt + wy)
                            | pt <- pts ]
                 in case wPts of
                      (p : ps) -> C.MoveTo p : map C.LineTo ps ++ [C.ClosePath | closed]
                      []       -> []
        | (sIdx, (pts, closed)) <- zip [0 :: Int ..] subs
        , length pts >= 2
        ]
  in [mkPass p | p <- [0 .. passes - 1]]

-- Orthogonal transformer on a single Core Path2DItem (fill -> hachure/solid, stroke -> rough passes).
sketchPathItem :: SketchStyle -> Int -> C.Path2DItem -> [C.Path2DItem]
sketchPathItem st tag it =
  let cmds = C.pathCmds it
      fillItems = case C.pathFill it of
        Nothing -> []
        Just col -> case skFillStyle st of
          SketchFillSolid ->
            let wCmds = wobblePathCmds (skSeed st + tag * 19) (skNoiseFreq st) (0.35 * skRoughness st) cmds
            in [C.Path2DItem wCmds (Just col) (C.pathFillRule it) Nothing]
          _ ->
            let hCmds = hachureFillPath st (tag * 37 + 11) cmds
                baseW = maybe 1.0 C.strokeWidth (C.pathStroke it)
                hSt   = strokeOf col (max 0.35 (baseW * skHachureWidth st))
            in if null hCmds then [] else [C.Path2DItem hCmds Nothing C.FillNonZero (Just hSt)]
      strokeItems = case C.pathStroke it of
        Nothing -> []
        Just ss ->
          let passCmds = sketchPath st (tag * 43 + 3) cmds
              mkPass (pIdx, pCmds) =
                let wMul = if pIdx == 0 then 1.0 else 0.78
                    ss'  = ss { C.strokeWidth = C.strokeWidth ss * wMul }
                in C.Path2DItem pCmds Nothing C.FillNonZero (Just ss')
          in [mkPass p | p <- zip [0 :: Int ..] passCmds, not (null (snd p))]
  in fillItems ++ strokeItems

-- ============================================================================
-- Orthogonal Overlay2DLayer & Euclid Transformers
-- ============================================================================

sketchOverlay :: SketchStyle -> C.Overlay2DLayer -> C.Overlay2DLayer
sketchOverlay st layer =
  layer { C.overlayNodes = concatMap (sketchNode st) (zip [0 :: Int ..] (C.overlayNodes layer)) }
  where
    sketchNode s (idx, C.OverlayPath it) = map C.OverlayPath (sketchPathItem s (idx + 1) it)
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

jitterGlyph :: SketchStyle -> Int -> Int -> Double -> [C.PathCmd] -> [C.PathCmd]
jitterGlyph st passIdx idx emSize cmds =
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
          ph  = fromIntegral (skSeed st `mod` 97) * 0.13
          xf (x, y)
            | jit <= 1.0e-6 =
                -- Continuous word-level calligraphy wave & slant (keeps cursive Arabic joins intact)
                let wave = 0.052 * emSize * sin (x * 0.085 + ph)
                         + 0.026 * emSize * cos (x * 0.175 - ph)
                    sl   = (-0.065) * (y - y0)
                in (x + sl, y + wave)
            | otherwise =
                let rx0 = (x - cx) * sx
                    ry0 = (y - cy) * sy
                    rx1 = rx0 + shx * ry0
                in (cx + ca * rx1 - sa * ry0, cy + sa * rx1 + ca * ry0 + dy)
          amp  = max 0.0 (skRoughness st) * 0.044 * emSize
          freq = skNoiseFreq st * (22.0 / max 6.0 emSize)
      in wobblePathCmds (skSeed st + passIdx * 97) freq amp (transformPathCmds xf cmds)

sketchGlyphOutlines
  :: SketchStyle -> Double -> C.Color -> [[C.PathCmd]] -> [C.Path2DItem]
sketchGlyphOutlines st emSize col outlines =
  concatMap (renderOne st emSize col) (zip [0 :: Int ..] outlines)
  where
    roundStroke c w = (strokeOf c w) { C.strokeLineCap = C.CapRound, C.strokeLineJoin = C.JoinRound }
    fadeColor (C.Color r g b a) f = C.Color r g b (a * f)
    renderOne s em c (idx, rawCmds)
      | null rawCmds = []
      | otherwise =
          let jCmds  = jitterGlyph s 0 idx em rawCmds
              passes = max 1 (min 3 (skStrokePasses s))
              outW   = max 0.45 (0.030 * em)
              mkOut p =
                let pCmds = if p == 0 then jCmds else jitterGlyph s p idx em rawCmds
                    pCol  = if p == 0 then c else fadeColor c 0.72
                    pW    = if p == 0 then outW else outW * 0.78
                in C.Path2DItem pCmds Nothing C.FillNonZero (Just (roundStroke pCol pW))
          in case skGlyphMode s of
               GlyphWobble ->
                 let haloW = max 0.30 (0.026 * em)
                 in [C.Path2DItem jCmds (Just c) C.FillNonZero (Just (roundStroke c haloW))]
               GlyphOutlineOnly ->
                 [mkOut p | p <- [0 .. passes - 1]]
               GlyphHatch ->
                 let hCmds = hachureFillPath s (idx * 61 + 13) jCmds
                     hW    = max 0.35 (0.024 * em * skHachureWidth s)
                     hIt   = [C.Path2DItem hCmds Nothing C.FillNonZero (Just (roundStroke c hW)) | not (null hCmds)]
                 in hIt ++ [mkOut p | p <- [0 .. passes - 1]]

sketchText
  :: SketchStyle -> C.TextSpec -> C.Pt2 -> C.Color -> String -> C.Draw [C.Path2DItem]
sketchText st tspec (ox, oy) col txt = do
  run <- C.shapeText tspec txt
  outlines <- C.glyphRunOutlines run
  let shifted = [transformPathCmds (\(x, y) -> (x + ox, y + oy)) g | g <- outlines, not (null g)]
      em = max 6.0 (C.textSizePt tspec)
  pure (sketchGlyphOutlines st em col shifted)

sketchFormula
  :: SketchStyle -> C.Pt2 -> Double -> Formula -> C.Draw (Either FormulaError [C.Path2DItem])
sketchFormula st (ox, oy) emHint fm = do
  eItems <- formulaToPaths fm
  case eItems of
    Left err -> pure (Left err)
    Right items ->
      let convert (idx, it) =
            let cmds = transformPathCmds (\(x, y) -> (x + ox, y + oy)) (C.pathCmds it)
                col  = maybe (C.Color 0.1 0.1 0.15 1.0) id (C.pathFill it)
            in sketchGlyphOutlines (st { skSeed = skSeed st + idx * 23 }) emHint col [cmds]
      in pure (Right (concatMap convert (zip [0 :: Int ..] items)))

-- ============================================================================
-- Lab-Side 3D Curve Sketching (Zero Core Changes)
-- ============================================================================

sketchCurve3D
  :: SketchStyle -> Int -> Double -> (Double -> C.Pt3) -> (Double, Double) -> Int -> C.Curve3D
sketchCurve3D st tag amp f range segs =
  curve3d (\t -> sketchCurve3DPt st tag amp (f t)) range segs
