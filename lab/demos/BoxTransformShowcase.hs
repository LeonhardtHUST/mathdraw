-- Six views of one immutable projection. Both the sketch poster and the
-- animation import these scene builders and the same pen compositions.
module BoxTransformShowcase
  ( linesPage, rdoPage, washPage, sketchPage, hatchPage, animationPage
  , torusView, knotView, penWash, compactFrame, frameAt, sampleCount, sampleFps
  ) where

import Data.Char (digitToInt)
import qualified MathDraw.Core as C
import MathDraw.Lab (Figure, SketchStyle (..), curve3d, dashedStroke, glossyMaterial,
                     hatchShadow, identity3d, line3d, matteMaterial, rgb, rgba, scene3d, silhouetteOutline,
                     sketchPen, sketchPencil, strokeOf, transformMatrix)

-- The source of a mark survives a change of representation.
lineInk, surfaces, rims, gridInk, shadeRegions :: C.Selection
lineInk = C.allOf [C.roles [C.OutlineRole,C.CurveRole,C.EdgeRole], C.formIs C.StrokeForm]
surfaces = C.allOf [C.roles [C.SurfaceRole], C.formIs C.MeshForm]
rims = C.allOf [lineInk,C.roles [C.OutlineRole]]
gridInk = C.allOf [lineInk,C.roles [C.CurveRole,C.EdgeRole]]
shadeRegions = C.allOf [C.roles [C.SurfaceRole],C.formIs C.BandForm]

rdoRim, rdoGrid, rdoWash :: C.RdoProfile
rdoRim = C.RdoProfile 0.25 0.25 0.01
rdoGrid = C.RdoProfile 0.45 0.50 0.025
rdoWash = C.RdoProfile 0.65 0.50 0.035

onlyLines, fittedLines, penDrawing, shadedHatch, compactFrame, levels :: C.BoxTransform
onlyLines = C.keepOnly lineInk
fittedLines = onlyLines <> C.simplifyPaths lineInk rdoRim
penDrawing = onlyLines <> C.rewrite lineInk (sketchPen pencil) <> C.simplifyPaths lineInk rdoRim
levels = C.makeBands surfaces (C.IsoBandSpec 4 1 C.ChannelLuminance 0 (C.RdoProfile 0 0 0))
shadedHatch = levels
  <> C.keepOnly (C.anyOf [lineInk,shadeRegions])
  <> C.rewrite shadeRegions (hatchShadow pencil)
  <> C.rewrite lineInk (sketchPen pencil)
  <> C.simplifyPaths (C.formIs C.StrokeForm) rdoRim
compactFrame =
  C.makeBands surfaces (C.IsoBandSpec 16 0.88 C.ChannelLuminance 1.5 rdoWash)
  <> C.simplifyPaths gridInk rdoGrid
  <> C.simplifyPaths rims rdoRim

penWash :: SketchStyle -> C.BoxTransform
penWash style = C.rewrite
  (C.allOf [lineInk, C.roles [C.OutlineRole,C.CurveRole], C.visiblePen]) (sketchPen style)

pencil :: SketchStyle
pencil = (sketchPencil 917) {skRoughness=1.2, skHachureGap=3.9, skHachureWidth=0.66}

navy, jade, coral, muted, mist :: C.Color
navy = rgb 0.066 0.14 0.22
jade = rgb 0.02 0.44 0.43
coral = rgb 0.82 0.23 0.13
muted = rgb 0.28 0.37 0.45
mist = rgb 0.92 0.95 0.96

rimPen, gridStroke, hidden :: C.StrokeStyle
rimPen = strokeOf navy 1.16
gridStroke = strokeOf (rgba 0.05 0.21 0.28 0.42) 0.34
hidden = dashedStroke (rgba 0.24 0.27 0.38 0.72) 0.69 [3.8,2.8]

column, gap, width :: Double
column = 374
gap = 16
width = 2*column + gap

pageView :: C.Viewport
pageView = C.Viewport column 222

view :: C.Pt3 -> Double -> C.ViewSpec
view eye radius =
  C.ViewSpec (C.CameraSpec eye (0,0,0) 34 (Just radius) Nothing Nothing)
    (C.LightingSpec (-0.28,-0.53,0.80) 0.35 0.68)
    (C.RenderSpec C.HiddenLine C.HiddenLine Nothing Nothing) Nothing

cycleRange :: (Double, Double)
cycleRange = (0,2*pi)

-- Explicit normals make the parameter grid and its supporting surface
-- use identical vertices at every seam.
torusView :: C.Viewport -> Figure
torusView vp = do
  let sample n = [2*pi*fromIntegral i/fromIntegral n | i <- [0::Int .. n]]
      angles = [(u,v) | v <- sample 16, u <- sample 44]
      point (u,v) = let r = 1.22 + 0.43*cos v in (r*cos u,r*sin u,0.43*sin v)
      normal (u,v) = (cos v*cos u,cos v*sin u,sin v)
      plane = [(u,v,0.21*u-0.07) | v <- [-1.3,1.3], u <- [-1.9,1.9]]
      jadeMat = (glossyMaterial (rgb 0.18 0.72 0.67)) {C.matMeshEdge=Just (C.ParameterGrid gridStroke)}
      glass = (matteMaterial (rgba 0.40 0.65 0.97 0.38)) {C.matTransparency=C.WholeObjectGroup}
      rim = C.SilhouetteSpec (Just rimPen) (Just (C.AboveFills hidden))
      arc t = (1.62*cos t,1.62*sin t,0.85*sin (2*t))
  ring <- C.meshParamSurface (C.ParamGridSpec 45 17 cycleRange cycleRange
                                (map point angles) (map normal angles) True True)
  pane <- C.meshParamSurface (C.ParamGridSpec 2 2 (-1.9,1.9) (-1.3,1.3) plane [] False False)
  let shape m material sil = C.MeshNode m (transformMatrix identity3d) material sil
      meshes = [shape ring jadeMat rim, shape pane glass (silhouetteOutline 0.76)]
      wire = C.CurveNode (curve3d arc cycleRange 720) rimPen Nothing Nothing []
  C.renderScene (view (2.65,-5.3,2.72) 1.64) vp mempty {C.sceneMeshes=meshes,C.sceneCurves=[wire]}

trefoil :: Double -> C.Pt3
trefoil t = (0.56*(sin t + 2*sin (2*t)),0.56*(cos t - 2*cos (2*t)),-0.56*sin (3*t))

-- The two dashed pens have different compositing positions. The glyph,
-- the stamp with a counter and the surface decal must not become line art.
knotView :: C.Viewport -> Double -> Figure
knotView vp@(C.Viewport w h) angle = do
  ball <- C.meshSphere (C.SphereSpec (0,0,0) 0.91 64 32)
  let tint = (glossyMaterial (rgba 0.45 0.70 0.94 0.76)) {C.matTransparency=C.WholeObjectGroup}
      dashed = dashedStroke (rgb 0.59 0.18 0.13) 1.15 [5.5,3.1]
      rim = C.SilhouetteSpec (Just rimPen) (Just (C.AboveFills hidden))
      orbit s = (1.3*cos s,0.85*sin s,0.32*sin s)
      loop = C.CurveNode (curve3d trefoil cycleRange 960) (strokeOf coral 2.7)
               (Just (C.InScene dashed)) Nothing []
      wire = C.CurveNode (curve3d orbit cycleRange 360) (strokeOf jade 0.95)
               (Just (C.AboveFills (dashedStroke jade 0.85 [3,2.5]))) Nothing []
      shaft t = let (x,y,z)=trefoil t in (x,y,z+0.01)
      arrow = C.CurveNode (curve3d shaft (0.35,0.80) 64) (strokeOf coral 1.5) Nothing Nothing
                [C.CurveMarker 1 (C.ConeMarker3D 0.06 0.17 coral C.ConeAlignChord)]
      mark = C.WrapPolygon [(0,0.5),(0.5,0),(1,0.5),(0.5,1)] (rgb 0.98 0.70 0.20)
      eye = (5.3*cos angle,5.3*sin angle,3.6)
  patch <- C.wrapOnto ball (C.UVRect 5.1 5.61 0.65 1.15)
             (C.WrapSpec 0.006 0.04) (C.WrapStyle 1 Nothing C.HideBack) mark
  caption <- label (w-59) 15 9 muted "3 / 2"
  let circles = poly (circle 8) ++ poly (circle 4)
      circle r = [(w-76+r*cos t,18+r*sin t) | i <- [0::Int .. 39], let t=pi*fromIntegral i/20]
      glyph = C.OverlayPath (C.Path2DItem circles (Just coral) C.FillEvenOdd Nothing)
      decoration = C.Overlay2DLayer (Just (rect 0 0 w h)) C.FillNonZero 1 [glyph,caption]
      node = C.MeshNode ball (transformMatrix identity3d) tint rim
  C.renderScene (view eye 1.82) vp
    mempty {C.sceneMeshes=[node],C.sceneCurves=[loop,wire,arrow],
            C.sceneWrapped=[patch],C.sceneOverlays2d=[decoration]}

sampleCount, sampleFps :: Int
sampleCount = 20
sampleFps = 10

frameAt :: Int -> Figure
frameAt i = knotView pageView (2*pi*fromIntegral i/fromIntegral sampleCount - pi/3)


-- Publication layout. Captions and swatches are composed after editing.
poly :: [C.Pt2] -> [C.PathCmd]
poly [] = []
poly (a:as) = C.MoveTo a : map C.LineTo as ++ [C.ClosePath]

rect :: Double -> Double -> Double -> Double -> [C.PathCmd]
rect x y w h = poly [(x,y),(x+w,y),(x+w,y+h),(x,y+h)]

block :: C.Color -> Double -> Double -> Double -> Double -> C.OverlayNode
block color x y w h = C.OverlayPath (C.Path2DItem (rect x y w h) (Just color) C.FillNonZero Nothing)

font :: Double -> C.TextSpec
font = C.TextSpec (C.FontSpec C.BundledFont 0 []) (C.ShapingSpec [] Nothing Nothing Nothing)

label :: Double -> Double -> Double -> C.Color -> String -> C.Draw C.OverlayNode
label x y size color content = do
  asset <- C.shapeText (font size) content >>= C.assetGlyphRun color
  let (w,h) = C.assetSizePt asset
  pure (C.OverlayStamp (C.StampedAsset2D x y w h asset (Just color)))

strip :: Double -> [C.OverlayNode] -> [C.Draw C.OverlayNode] -> Figure
strip h decor titles = do
  stamps <- sequence titles
  C.renderOverlay (C.Viewport width h) (C.Overlay2DLayer Nothing C.FillNonZero 1 (decor ++ stamps))

titleBar :: String -> String -> String -> Figure
titleBar code title notes =
  strip 70 [block jade 0 4 4 62, block mist 17 4 (width-17) 0.9]
    [label 18 49 9.5 jade ("MATHDRAW   /   PROJECTED INK                                      " ++ code)
    ,label 17 15 24 navy title, label 381 19 10.7 muted notes]

rowLabel :: String -> String -> Figure
rowLabel a b =
  strip 26 [block mist 0 2 width 22]
    [label 9 8 10 navy a, label (column+gap+9) 8 10 jade b]

pair :: C.Box2D -> C.Box2D -> C.Box2D
pair a b = C.hcat [a,C.strutX gap,b]

comparison :: C.BoxTransform -> Figure -> Figure
comparison edit source = do
  original <- source
  pair original <$> C.transformBox edit original

sheet :: String -> String -> String -> String -> C.BoxTransform -> Figure -> Figure
sheet number title notes variant program detail = do
  a <- comparison program (torusView pageView)
  b <- comparison program (frameAt 0)
  proof <- detail
  bar <- titleBar number title notes
  aTag <- rowLabel "A    Torus with a glass section" ("A    " ++ variant)
  bTag <- rowLabel "B    Trefoil with a translucent sphere" ("B    " ++ variant)
  pure (C.vcat [bar,aTag,a,bTag,b,proof])

detailRow :: String -> String -> Figure -> Figure
detailRow a b body = do
  result <- body
  titles <- rowLabel a b
  pure (C.vcat [titles,result,C.strutY 3])

-- An opaque panel completely interrupts one stroke. A second dashed pen
-- crosses a transparent panel at the same screen position in both columns.
blocker :: Double -> Figure
blocker alpha = do
  let points = [(x,y,1) | y <- [-26,26], x <- [-46,46]]
      material = (matteMaterial (rgba 0.22 0.62 0.72 alpha)) {C.matSpecular=0}
      cable y = curve3d (\x -> (x,y+6*sin (x/26),0)) (-153,153) 306
      dashed = dashedStroke coral 1.3 [5,3]
      wire y h = C.CurveNode (cable y) (strokeOf navy 1.6) h Nothing []
      pens = [wire 13 Nothing, wire (-13) (Just (C.AboveFills dashed))]
      glass = [wire 13 (Just (C.InScene dashed)),wire (-13) (Just (C.AboveFills dashed))]
  board <- C.meshParamSurface (C.ParamGridSpec 2 2 (-46,46) (-26,26) points [] False False)
  let node = C.MeshNode board (transformMatrix identity3d) material (silhouetteOutline 0.7)
  C.renderScene (view (0,0,6) 37) (C.Viewport column 74)
    mempty {C.sceneMeshes=[node],C.sceneCurves=if alpha == 1 then pens else glass}

linesPage :: Figure
linesPage = sheet "29a" "Extracting line work" "Select by source, including hidden pens and grid edges."
  "All projected strokes" onlyLines
  (detailRow "C    Opaque plate, with and without a hidden pen" "C    The omitted interval stays empty"
    (comparison onlyLines (blocker 1)))

washPage :: Figure
washPage = sheet "29c" "Two strokes over colour" "Only visible outlines and space curves receive a second pass."
  "Pen and wash" (penWash pencil)
  (detailRow "C    Behind glass, then above the fills" "C    Hidden pens keep their original compositing"
    (comparison (penWash pencil) (blocker 0.6)))

-- A dense stroke has a sharp centre corner. The magnifier reads only the
-- selected path. Command counts come from that same immutable snapshot.
foldedLine :: Figure
foldedLine = do
  let sample x = (x, 6*sin (x/9) + 9*max 0 (1-abs x/14) - 3, 0)
  scene3d [line3d (strokeOf jade 1.25) (curve3d sample (-150,150) 900)]
    >>= C.renderScene (view (0,0,6) 42) (C.Viewport column 84)

mapCommand :: (C.Pt2 -> C.Pt2) -> C.PathCmd -> C.PathCmd
mapCommand f cmd = case cmd of
  C.MoveTo p -> C.MoveTo (f p)
  C.LineTo p -> C.LineTo (f p)
  C.QuadTo q p -> C.QuadTo (f q) (f p)
  C.CubicTo a b p -> C.CubicTo (f a) (f b) (f p)
  C.ArcTo rx ry a la sw p -> C.ArcTo (3*rx) (3*ry) a la sw (f p)
  C.ClosePath -> C.ClosePath

magnify :: Bool -> C.Draw C.BoxTransform
magnify count = do
  digits <- mapM (\c -> C.shapeText (font 11) [c] >>= C.glyphRunOutlines) ['0'..'9']
  let zoom (x,y) = (column/2 + 3*(x-column/2),38+3*(y-42))
      putDigit (i,c) = concatMap (map (mapCommand (\(x,y) -> (x+8+8*i,y+66)))) (digits !! digitToInt c)
      note n = C.Path2DItem (concatMap putDigit (zip [0..] (show n))) (Just navy) C.FillNonZero Nothing
      enlarge v = case C.viewPath v of
        Just p -> let cmds = C.pathCmds p
                  in Right (C.Replace (p {C.pathCmds=map (mapCommand zoom) cmds} : [note (length cmds) | count]))
        Nothing -> Right C.Keep
  pure (C.rewrite lineInk enlarge)

detailStroke :: Bool -> C.BoxTransform -> C.BoxTransform -> Figure
detailStroke count a b = do
  original <- foldedLine
  zoom <- magnify count
  pair <$> C.transformBox (a <> zoom) original <*> C.transformBox (b <> zoom) original

rdoPage :: Figure
rdoPage = sheet "29b" "Fitting the line work" "The final fitted path must stay within 0.25 pt of the input."
  "Fitted strokes" fittedLines
  (detailRow "C    3x detail, original command count" "C    3x detail, fitted command count"
    (detailStroke True onlyLines fittedLines))

sketchPage :: Figure
sketchPage = sheet "29d" "Drawing in two passes" "The same seed follows each stroke across visibility cuts."
  "Hand-drawn line work" penDrawing
  (detailRow "C    3x detail, sketch then fit" "C    3x detail, fit then sketch"
    (detailStroke False penDrawing (fittedLines <> C.rewrite lineInk (sketchPen pencil))))


-- Disjoint strips of a single field put a hole through the darkest band.
ramp :: Figure
ramp = do
  let quad x y u v = [(x,y),(u,y),(u,v),(x,v)]
      strips = [quad 12 10 28 74, quad 28 10 52 30, quad 28 54 52 74, quad 52 10 212 74,
                quad 236 18 263 66, quad 274 18 301 66, quad 322 18 362 66]
      pts = concat strips
      vs = [(x-column/2,y-42,0) | (x,y) <- pts]
      indices = [[i,i+1,i+2,i+3] | i <- [0,4 .. length pts-4]]
      value x | x >= 322 = 1
              | x >= 274 = 0.35
              | x >= 236 = 0.06
              | otherwise = (x-12)/200
      palette = [(s,s,s) | (x,_) <- pts, let s=value x]
      mat = (matteMaterial (rgb 1 1 1)) {C.matSpecular=0}
      camera = (view (0,0,6) 42) {C.viewLighting=C.LightingSpec (0,0,1) 1 0}
  mesh <- C.meshPolyhedron vs indices >>= C.meshUpdateVertices vs (Just palette)
  let node = C.MeshNode mesh (transformMatrix identity3d) mat (C.SilhouetteSpec Nothing Nothing)
  C.renderScene camera (C.Viewport column 84) mempty {C.sceneMeshes=[node]}

hatchPage :: Figure
hatchPage = sheet "29e" "Hatching the shadows" "Cross-hatch the darkest band and leave the light half empty."
  "Hatching and hand-drawn outlines" shadedHatch
  (detailRow "C    Four tone bands, a hole, two islands and white" "C    Clipped ink follows the same boundaries" proof)
  where
    proof = do
      raw <- ramp
      pair <$> C.transformBox levels raw <*> C.transformBox shadedHatch raw

animationPage :: Figure
animationPage = do
  let row k = do
        let tag = "Frame " ++ show k
        images <- comparison compactFrame (frameAt k)
        captions <- rowLabel (tag ++ "    Native shading") (tag ++ "    16 bands and fitted strokes")
        pure (C.vcat [captions,images])
  frames <- mapM row [0,5,15]
  title <- titleBar "29f" "One turn around a trefoil" "20 frames at 10 fps. Each pair shares one projection."
  pure (C.vcat (title:frames))
