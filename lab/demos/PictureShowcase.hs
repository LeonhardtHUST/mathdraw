-- MathDraw.Lab.Picture Showcase:
--   Demonstrates the declarative TikZ-inspired 3D EDSL with zero LANGUAGE pragmas.
--   Compares Native, Pen & Wash, Engraving, and Sketch Only style presets side by side
--   on the same concise saddle-surface scene.
module PictureShowcase
  ( figure
  , saddleNative
  , saddlePenAndWash
  , saddleEngraving
  , saddleSketchOnly
  ) where

import qualified MathDraw.Lab.Geometry as G
import qualified MathDraw.Lab.Layout as L
import MathDraw.Lab.Picture

saddleScene :: Pic3D ()
saddleScene = do
  surface [domain2 (-1.8, 1.8) (-1.8, 1.8), fill teal] (\x y -> 0.42 * x * y)
  plane   [glass 0.42, fill skyBlue, extent 2.1] (0, 0, 0) (0, 0, 1)
  draw    [red, thick, arrow] $ (0, 0, 0.25) .-- (1.45, -1.10, 1.25)
  sphere  [fill orange] (0, 0, 0.72) 0.28
  node    (-1.45, -1.15, 1.55) "$z = 0.42xy$"

panelBase :: [SceneOpt]
panelBase = [size 270 215, view 58 28, lighting studio]

titled :: String -> [SceneOpt] -> Figure
titled title extra = picture3d (panelBase ++ extra) $ do
  saddleScene
  rawItem (G.titleOverlay2d 270.0 title)

saddleNative :: Figure
saddleNative = titled "Native Vector" []

saddlePenAndWash :: Figure
saddlePenAndWash = titled "Pen & Wash (penAndWash)" [penAndWash]

saddleEngraving :: Figure
saddleEngraving = titled "Engraving (engraving)" [engraving]

saddleSketchOnly :: Figure
saddleSketchOnly = titled "Sketch Only (sketchOnly)" [sketchOnly]

figure :: Figure
figure = L.gridSepM 2 14.0 14.0
  [ saddleNative
  , saddlePenAndWash
  , saddleEngraving
  , saddleSketchOnly
  ]
