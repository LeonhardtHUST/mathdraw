{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE TypeOperators #-}

-- 3D primitive builders for MathDraw.Lab.Picture delegating to Lab.Geometry,
-- Lab.Surfaces, Lab.Annotation, and Core text/formula assets.
module MathDraw.Lab.Internal.PictureGeom
  ( SurfaceResult (..)
  , surface
  , surfaceNum
  , plane
  , sphere
  , cylinder
  , draw
  , curve
  , node
  , nodeWith
  , mathNode
  , textNode
  , rawItem
  , rawShape
  , parseMathDelimiter
  ) where

import GHC.Stack (HasCallStack)
import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual)
import MathDraw.Lab.Annotation (MeasuredLabel (..), measureText)
import MathDraw.Lab.Base (dashedStroke, labError, rgba, strokeOf)
import MathDraw.Lab.Geometry
  ( Item3D
  , Shape3D
  , curve3d
  , cylinderAt
  , itemFromDraw
  , rotateAxis3d
  , scene3d
  , shapeFromDraw
  , solid
  , sphereAt
  , transformShape
  , translate3d
  )
import MathDraw.Lab.Internal.Mat4 (add3, cross3, dot3, norm3, normalize3, scaleVec3, sub3)
import MathDraw.Lab.Internal.PictureOpts
import MathDraw.Lab.Internal.PictureTypes
import MathDraw.Lab.Surfaces (paramSurfaceDual)

-- Dispatch heightfield (z = f x y) and parametric (x, y, z) = f u v through one surface verb.
class SurfaceResult r where
  evalSurf :: (Dual -> Dual -> r) -> Dual -> Dual -> (Dual, Dual, Dual)

instance SurfaceResult Dual where
  evalSurf f u v = (u, v, f u v)

instance (x ~ Dual, y ~ Dual, z ~ Dual) => SurfaceResult (x, y, z) where
  evalSurf f u v = f u v

surface :: (HasCallStack, SurfaceResult r) => [Opt 'TSurface] -> (Dual -> Dual -> r) -> Pic3D ()
surface opts f = emitItem3D $ itemFromDraw $ do
  cfg <- resolveSurfaceCfg opts
  let shp = paramSurfaceDual (evalSurf f) (scDomainU cfg) (scDomainV cfg)
              (scSamplesU cfg, scSamplesV cfg) (False, False)
      mat = buildMaterial (scColor cfg) (scGlossy cfg) (scAlpha cfg) (scGrid cfg)
      sil = buildSilhouette (scOutline cfg) False
  scene3d [solid mat sil shp]

surfaceNum :: HasCallStack => [Opt 'TSurface] -> (Double -> Double -> Double) -> Pic3D ()
surfaceNum opts f = emitItem3D $ itemFromDraw $ do
  cfg <- resolveSurfaceCfg opts
  let (u0, u1) = scDomainU cfg
      (v0, v1) = scDomainV cfg
      nu = scSamplesU cfg
      nv = scSamplesV cfg
      du = (u1 - u0) / fromIntegral nu
      dv = (v1 - v0) / fromIntegral nv
      epsU = max 1.0e-5 (du * 0.05)
      epsV = max 1.0e-5 (dv * 0.05)
      us = [u0 + du * fromIntegral i | i <- [0 .. nu]]
      vs = [v0 + dv * fromIntegral j | j <- [0 .. nv]]
      pts = [(u, v, f u v) | v <- vs, u <- us]
      nrm u v =
        let dzdu = (f (u + epsU) v - f (u - epsU) v) / (2.0 * epsU)
            dzdv = (f u (v + epsV) - f u (v - epsV)) / (2.0 * epsV)
        in normalize3 (-dzdu, -dzdv, 1.0)
      nrms = [nrm u v | v <- vs, u <- us]
      shp = shapeFromDraw (C.meshParamSurface (C.ParamGridSpec (nu + 1) (nv + 1) (u0, u1) (v0, v1) pts nrms False False))
      mat = buildMaterial (scColor cfg) (scGlossy cfg) (scAlpha cfg) (scGrid cfg)
      sil = buildSilhouette (scOutline cfg) False
  scene3d [solid mat sil shp]

plane :: HasCallStack => [Opt 'TPlane] -> C.Pt3 -> C.Vec3 -> Pic3D ()
plane opts center normalVec = emitItem3D $ itemFromDraw $ do
  cfg <- resolvePlaneCfg opts
  if not (checkFinite3 center && checkFinite3 normalVec) || norm3 normalVec < 1.0e-12
    then labError "LAB_INVALID_PICTURE" "plane requires a finite center and non-zero normal vector"
    else do
      let n = normalize3 normalVec
          ref = if abs (dot3 n (0.0, 0.0, 1.0)) > 0.95 then (0.0, 1.0, 0.0) else (0.0, 0.0, 1.0)
          e1 = normalize3 (cross3 ref n)
          e2 = normalize3 (cross3 n e1)
          r = plExtent cfg
          corner s t = add3 center (add3 (scaleVec3 (s * r) e1) (scaleVec3 (t * r) e2))
          pts = [corner (-1) (-1), corner 1 (-1), corner (-1) 1, corner 1 1]
          nrms = replicate 4 n
          shp = shapeFromDraw (C.meshParamSurface (C.ParamGridSpec 2 2 (-r, r) (-r, r) pts nrms False False))
          mat = buildMaterial (plColor cfg) (plGlossy cfg) (plAlpha cfg) (plGrid cfg)
          sil = buildSilhouette (plOutline cfg) False
      scene3d [solid mat sil shp]

sphere :: HasCallStack => [Opt 'TSolid] -> C.Pt3 -> Double -> Pic3D ()
sphere opts center radius = emitItem3D $ itemFromDraw $ do
  cfg <- resolveSolidCfg opts
  if not (checkFinite3 center && checkFinite radius) || radius <= 0.0
    then labError "LAB_INVALID_PICTURE" ("sphere requires a finite center and radius > 0, got " ++ show radius)
    else do
      let shp = sphereAt center radius (soSamplesU cfg) (soSamplesV cfg)
          mat = buildMaterial (soColor cfg) (soGlossy cfg) (soAlpha cfg) (soGrid cfg)
          sil = buildSilhouette (soOutline cfg) False
      scene3d [solid mat sil shp]

cylinder :: HasCallStack => [Opt 'TSolid] -> C.Pt3 -> C.Pt3 -> Double -> Pic3D ()
cylinder opts p0 p1 radius = emitItem3D $ itemFromDraw $ do
  cfg <- resolveSolidCfg opts
  let delta = sub3 p1 p0
      len = norm3 delta
  if not (checkFinite3 p0 && checkFinite3 p1 && checkFinite radius) || radius <= 0.0 || len < 1.0e-12
    then labError "LAB_INVALID_PICTURE" "cylinder requires distinct finite endpoints and radius > 0"
    else do
      let dir = scaleVec3 (1.0 / len) delta
          base = cylinderAt (0.0, 0.0, 0.0) radius (0.0, len) (soSamplesU cfg) (max 2 (soSamplesV cfg `div` 2)) True
          oriented = orientFromZ dir base
          shp = transformShape (translate3d p0) oriented
          mat = buildMaterial (soColor cfg) (soGlossy cfg) (soAlpha cfg) (soGrid cfg)
          sil = buildSilhouette (soOutline cfg) False
      scene3d [solid mat sil shp]

orientFromZ :: C.Vec3 -> Shape3D -> Shape3D
orientFromZ dir shp
  | dot3 (0.0, 0.0, 1.0) dir > 0.999999 = shp
  | dot3 (0.0, 0.0, 1.0) dir < -0.999999 = transformShape (rotateAxis3d (1.0, 0.0, 0.0) pi) shp
  | otherwise =
      let axis = normalize3 (cross3 (0.0, 0.0, 1.0) dir)
          ang = acos (max (-1.0) (min 1.0 (dot3 (0.0, 0.0, 1.0) dir)))
      in transformShape (rotateAxis3d axis ang) shp

draw :: (HasCallStack, ToPath3 p) => [Opt 'TStroke] -> p -> Pic3D ()
draw opts pathInput = emitItem3D $ itemFromDraw $ do
  cfg <- resolveStrokeCfg opts
  let Path3 rawPts isClosed = toPath3 pathInput
      pts = case rawPts of
        (p : _) | isClosed -> rawPts ++ [p]
        _                  -> rawPts
  if length pts < 2 || not (all checkFinite3 pts)
    then labError "LAB_INVALID_PICTURE" "draw requires at least 2 finite 3D points"
    else pure (strokeSceneNode cfg (C.Curve3D pts []))

curve :: HasCallStack => [Opt 'TStroke] -> (Double -> C.Pt3) -> Pic3D ()
curve opts f = emitItem3D $ itemFromDraw $ do
  cfg <- resolveStrokeCfg opts
  let crv = curve3d f (stDomain cfg) (stSamples cfg)
  if not (all checkFinite3 (C.curvePoints crv))
    then labError "LAB_INVALID_PICTURE" "curve produced non-finite 3D coordinates"
    else pure (strokeSceneNode cfg crv)

strokeSceneNode :: StrokeCfg -> C.Curve3D -> C.Scene3D
strokeSceneNode cfg crv =
  let col@(C.Color r g b a) = stColor cfg
      w = stWidth cfg
      vis = if null (stDash cfg) then strokeOf col w else dashedStroke col w (stDash cfg)
      hidPen = dashedStroke (rgba r g b (a * 0.52)) (max 0.55 (w * 0.72)) [4.0, 2.8]
      hid = case stHidden cfg of
        Just True  -> Just (C.AboveFills hidPen)
        Just False -> Nothing
        Nothing    -> Nothing
      coneR = max 0.035 (0.028 * w)
      coneL = max 0.11 (0.085 * w)
      mkEnd = [C.CurveMarker 1.0 (C.ConeMarker3D coneR coneL col C.ConeAlignChord) | stArrowEnd cfg]
      mkStart = [C.CurveMarker 0.0 (C.ConeMarker3D coneR coneL col C.ConeAlignChord) | stArrowStart cfg]
  in mempty { C.sceneCurves = [C.CurveNode crv vis hid Nothing (mkStart ++ mkEnd)] }

-- Detect "$$...$$" or "$...$" math mode delimiters without misclassifying plain text.
parseMathDelimiter :: String -> Maybe String
parseMathDelimiter s
  | length s >= 5 && take 2 s == "$$" && drop (length s - 2) s == "$$" =
      let body = take (length s - 4) (drop 2 s)
      in if null body || '$' `elem` body then Nothing else Just body
  | length s >= 3 && head s == '$' && last s == '$' =
      let body = init (tail s)
      in if null body || '$' `elem` body then Nothing else Just body
  | otherwise = Nothing

node :: HasCallStack => C.Pt3 -> String -> Pic3D ()
node = nodeWith []

nodeWith :: HasCallStack => [Opt 'TLabel] -> C.Pt3 -> String -> Pic3D ()
nodeWith opts anchor txt = case parseMathDelimiter txt of
  Just latex -> mathNode opts anchor latex
  Nothing    -> textNode opts anchor txt

mathNode :: HasCallStack => [Opt 'TLabel] -> C.Pt3 -> String -> Pic3D ()
mathNode opts anchor latex = emitLabel3D $ do
  cfg <- resolveLabelCfg opts
  if not (checkFinite3 anchor)
    then labError "LAB_INVALID_PICTURE" "node anchor coordinates must be finite"
    else do
      let wrapped = case parseMathDelimiter latex of
            Just _  -> latex
            Nothing -> "$" ++ latex ++ "$"
      asset <- C.assetFormula C.FormulaLaTeX wrapped
      let (w, h) = C.assetSizePt asset
          lbl = C.Label3D anchor (lbOffset cfg) asset w h (Just (lbColor cfg))
      pure (lbl, not (lbHasOffset cfg))

textNode :: HasCallStack => [Opt 'TLabel] -> C.Pt3 -> String -> Pic3D ()
textNode opts anchor txt = emitLabel3D $ do
  cfg <- resolveLabelCfg opts
  if not (checkFinite3 anchor)
    then labError "LAB_INVALID_PICTURE" "node anchor coordinates must be finite"
    else do
      ml <- measureText (lbFontSize cfg) (lbColor cfg) txt
      let lbl = C.Label3D anchor (lbOffset cfg) (mlAsset ml) (mlWidthPt ml) (mlHeightPt ml) (Just (lbColor cfg))
      pure (lbl, not (lbHasOffset cfg))

rawItem :: Item3D -> Pic3D ()
rawItem = emitItem3D

rawShape :: HasCallStack => [Opt 'TSolid] -> Shape3D -> Pic3D ()
rawShape opts shp = emitItem3D $ itemFromDraw $ do
  cfg <- resolveSolidCfg opts
  let mat = buildMaterial (soColor cfg) (soGlossy cfg) (soAlpha cfg) (soGrid cfg)
      sil = buildSilhouette (soOutline cfg) False
  scene3d [solid mat sil shp]
