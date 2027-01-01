{-# LANGUAGE LambdaCase #-}

-- Camera framing, lighting presets, transformBox style presets, and picture3d assembly.
module MathDraw.Lab.Internal.PictureRender
  ( picture3d
  , sphericalEye
  , styleTransform
  , projectPt3
  , autoPlaceLabels3d
  ) where

import GHC.Stack (HasCallStack)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (Figure, dashedStroke, panelScope, rgba)
import MathDraw.Lab.Geometry (scene3d)
import qualified MathDraw.Lab.Internal.LabelPlacer as LP
import MathDraw.Lab.Internal.Mat4 (cross3, dot3, normalize3, sub3)
import MathDraw.Lab.Internal.PictureOpts
import MathDraw.Lab.Internal.PictureTypes
import MathDraw.Lab.Sketch (SketchStyle (..), hatchShadow, sketchPen, sketchPencil)
import MathDraw.Lab.Surfaces (fitOrthoCamera)

-- Convert azimuth/elevation degrees to a unit-scaled camera position (clamped away from poles).
sphericalEye :: Double -> Double -> Double -> C.Pt3
sphericalEye azimDeg elevDeg dist =
  let clampedEl = max (-88.5) (min 88.5 elevDeg)
      az = azimDeg * pi / 180.0
      el = clampedEl * pi / 180.0
      ce = cos el
  in (dist * ce * cos az, dist * ce * sin az, dist * sin el)

lightingPreset :: LightPreset -> C.LightingSpec
lightingPreset = \case
  LightStudio   -> C.LightingSpec (-0.32, -0.52, 0.79) 0.34 0.70
  LightSoft     -> C.LightingSpec (-0.20, -0.35, 0.91) 0.48 0.52
  LightDramatic -> C.LightingSpec (-0.55, -0.62, 0.56) 0.20 0.85
  LightFlat     -> C.LightingSpec (0.0, 0.0, 1.0) 0.92 0.08

applyHiddenPolicy :: HiddenStyle -> C.Scene3D -> C.Scene3D
applyHiddenPolicy HiddenNone sc = sc
applyHiddenPolicy style sc =
  let patchCurve cn = case C.curveHidden cn of
        Just _  -> cn
        Nothing ->
          let vis = C.curveVisible cn
              C.Color r g b a = C.strokeColor vis
              w = max 0.50 (C.strokeWidth vis * 0.68)
              hid = dashedStroke (rgba r g b (a * 0.52)) w [4.0, 2.8]
          in case style of
               HiddenDashed -> cn { C.curveHidden = Just (C.AboveFills hid) }
               HiddenAuto   -> cn
      patchMesh mn = case C.hiddenOutline (C.nodeSilhouette mn) of
        Just _  -> mn
        Nothing -> case (style, C.visibleOutline (C.nodeSilhouette mn)) of
          (HiddenDashed, Just vis) ->
            let C.Color r g b a = C.strokeColor vis
                w = max 0.45 (C.strokeWidth vis * 0.65)
                hid = C.AboveFills (dashedStroke (rgba r g b (a * 0.52)) w [3.6, 2.6])
            in mn { C.nodeSilhouette = (C.nodeSilhouette mn) { C.hiddenOutline = Just hid } }
          _ -> mn
  in sc { C.sceneCurves = map patchCurve (C.sceneCurves sc)
        , C.sceneMeshes = map patchMesh (C.sceneMeshes sc) }

styleTransform :: StylePreset -> C.BoxTransform
styleTransform = \case
  PresetNative -> mempty
  PresetPenAndWash seed ->
    let pencil = (sketchPencil seed) { skRoughness = 1.15 }
        sel = C.allOf [C.roles [C.OutlineRole, C.CurveRole], C.formIs C.StrokeForm, C.visiblePen]
    in C.rewrite sel (sketchPen pencil)
  PresetEngraving seed ->
    let pencil = (sketchPencil seed) { skRoughness = 1.15, skHachureGap = 3.8, skHachureWidth = 0.64 }
        lineInk = C.allOf [C.roles [C.OutlineRole, C.CurveRole, C.EdgeRole], C.formIs C.StrokeForm]
        surfaces = C.allOf [C.roles [C.SurfaceRole], C.formIs C.MeshForm]
        shadeRegions = C.allOf [C.roles [C.SurfaceRole], C.formIs C.BandForm]
        chrome = C.roles [C.MarkerRole, C.LabelRole, C.OverlayRole, C.BackgroundRole, C.FrameRole]
        rdoRim = C.RdoProfile 0.25 0.25 0.01
    in C.makeBands surfaces (C.IsoBandSpec 4 1.0 C.ChannelLuminance 0.0 (C.RdoProfile 0 0 0))
       <> C.keepOnly (C.anyOf [lineInk, shadeRegions, chrome])
       <> C.rewrite shadeRegions (hatchShadow pencil)
       <> C.rewrite lineInk (sketchPen pencil)
       <> C.simplifyPaths (C.formIs C.StrokeForm) rdoRim
  PresetSketchOnly seed ->
    let pencil = (sketchPencil seed) { skRoughness = 1.15 }
        lineInk = C.allOf [C.roles [C.OutlineRole, C.CurveRole, C.EdgeRole], C.formIs C.StrokeForm]
        chrome = C.roles [C.MarkerRole, C.LabelRole, C.OverlayRole, C.BackgroundRole, C.FrameRole]
        rdoRim = C.RdoProfile 0.25 0.25 0.01
    in C.keepOnly (C.anyOf [lineInk, chrome])
       <> C.rewrite lineInk (sketchPen pencil)
       <> C.simplifyPaths lineInk rdoRim
  PresetCompactIso bands ->
    let surfaces = C.allOf [C.roles [C.SurfaceRole], C.formIs C.MeshForm]
        rims = C.allOf [C.roles [C.OutlineRole], C.formIs C.StrokeForm]
        gridInk = C.allOf [C.roles [C.CurveRole, C.EdgeRole], C.formIs C.StrokeForm]
        rdoWash = C.RdoProfile 0.65 0.50 0.035
        rdoGrid = C.RdoProfile 0.45 0.50 0.025
        rdoRim = C.RdoProfile 0.25 0.25 0.01
    in C.makeBands surfaces (C.IsoBandSpec bands 0.88 C.ChannelLuminance 1.5 rdoWash)
       <> C.simplifyPaths gridInk rdoGrid
       <> C.simplifyPaths rims rdoRim

resolveCamera :: SceneCfg -> C.Viewport -> C.Scene3D -> C.Draw C.CameraSpec
resolveCamera cfg vp sc =
  let (eye, tgt) = case snEyeTarget cfg of
        Just pair -> pair
        Nothing   -> (sphericalEye (snAzimDeg cfg) (snElevDeg cfg) 8.0, (0.0, 0.0, 0.0))
      baseCam = C.CameraSpec eye tgt 34.0 (snCamRadius cfg) Nothing Nothing
  in case snCamRadius cfg of
       Just _  -> pure baseCam
       Nothing -> fitOrthoCamera (snAutoMargin cfg) vp baseCam [sc]

-- Project a 3D world point to 2D viewport coordinates (pt) matching mathdraw-core.
projectPt3 :: C.CameraSpec -> C.Viewport -> C.Pt3 -> Maybe C.Pt2
projectPt3 cam (C.Viewport vw vh) p =
  let fwd = normalize3 (sub3 (C.camTarget cam) (C.camEye cam))
      up0 = if abs (dot3 fwd (0.0, 0.0, 1.0)) > 0.995 then (0.0, 1.0, 0.0) else (0.0, 0.0, 1.0)
      right = normalize3 (cross3 fwd up0)
      up = cross3 right fwd
      rel = sub3 p (C.camEye cam)
      xCam = dot3 rel right
      yCam = dot3 rel up
      zCam = dot3 rel fwd
      aspect = vw / vh
  in case C.camOrthoHalfHeight cam of
       Just hh ->
         let hw = hh * aspect
         in Just ((xCam / hw * 0.5 + 0.5) * vw, (yCam / hh * 0.5 + 0.5) * vh)
       Nothing
         | zCam <= 1.0e-6 -> Nothing
         | otherwise ->
             let f = 1.0 / tan (C.camFovDeg cam * pi / 360.0)
                 nx = (xCam * f / aspect) / zCam
                 ny = (yCam * f) / zCam
             in Just ((nx * 0.5 + 0.5) * vw, (ny * 0.5 + 0.5) * vh)

-- Automatically place unpinned 3D labels in screen space avoiding all curves and pinned labels.
autoPlaceLabels3d :: C.CameraSpec -> C.Viewport -> [C.CurveNode] -> [C.Label3D] -> [(C.Label3D, Bool)] -> [C.Label3D]
autoPlaceLabels3d cam vp@(C.Viewport vw vh) curves fixedLabels picLabels =
  let curveObs = concatMap curveSegs curves
      curveSegs cn =
        let pts = C.curvePoints (C.curveGeometry cn)
        in [ LP.ObsSegment a b
           | (p0, p1) <- zip pts (drop 1 pts)
           , Just a <- [projectPt3 cam vp p0]
           , Just b <- [projectPt3 cam vp p1]
           ]
      pinnedBox l = case projectPt3 cam vp (C.labelAnchor l) of
        Nothing -> []
        Just (ax, ay) ->
          let (ox, oy) = C.labelOffsetPt l
              x0 = ax + ox
              y0 = ay + oy
          in [LP.ObsBox (LP.Box x0 y0 (x0 + C.labelWidthPt l) (y0 + C.labelHeightPt l))]
      pinnedObs = concatMap pinnedBox (fixedLabels ++ [l | (l, False) <- picLabels])
      indexedAuto =
        [ (idx, l, pt2)
        | (idx, (l, True)) <- zip [0 :: Int ..] picLabels
        , Just pt2 <- [projectPt3 cam vp (C.labelAnchor l)]
        ]
      anchorObs = [LP.ObsPoint pt2 2.5 | (_, _, pt2) <- indexedAuto]
      reqs = [LP.LabelReq pt2 (C.labelWidthPt l) (C.labelHeightPt l) | (_, l, pt2) <- indexedAuto]
      placed = LP.placeLabels vw vh (curveObs ++ pinnedObs ++ anchorObs) reqs
      solvedMap =
        [ (idx, l { C.labelOffsetPt = (x0 - ax, y0 - ay) })
        | ((idx, l, (ax, ay)), LP.PlacedLabel (LP.Box x0 y0 _ _) _ _) <- zip indexedAuto placed
        ]
      lookupPlaced idx orig = maybe orig id (lookup idx solvedMap)
  in [lookupPlaced idx l | (idx, (l, _)) <- zip [0 :: Int ..] picLabels]

picture3d :: HasCallStack => [SceneOpt] -> Pic3D () -> Figure
picture3d opts body = panelScope $ do
  cfg <- resolveSceneCfg opts
  let (items, labelDraws) = execPic3DParts body
  geomScene <- scene3d items
  picLabels <- sequence labelDraws
  let rawScene = geomScene <> mempty { C.sceneLabels = map fst picLabels }
      sc0 = applyHiddenPolicy (snHidden cfg) rawScene
      vp = C.Viewport (snWidthPt cfg) (snHeightPt cfg)
  cam <- resolveCamera cfg vp sc0
  let finalLabels =
        if snAutoLabels cfg
          then C.sceneLabels geomScene ++ autoPlaceLabels3d cam vp (C.sceneCurves sc0) (C.sceneLabels geomScene) picLabels
          else C.sceneLabels sc0
      sc = sc0 { C.sceneLabels = finalLabels }
      rSpec = C.RenderSpec C.HiddenLine C.HiddenLine (snBackground cfg) Nothing
      vSpec = C.ViewSpec cam (lightingPreset (snLighting cfg)) rSpec Nothing
      tx = styleTransform (snStyle cfg) <> snPost cfg
  box <- C.renderScene vSpec vp sc
  C.transformBox tx box
