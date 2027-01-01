-- Declarative, TikZ-inspired 2D & 3D drawing EDSL over MathDraw.Lab and Core.Transform.
-- Intentionally not re-exported from MathDraw.Lab so beginners can use
-- `import MathDraw.Lab.Picture` with zero symbol collisions and zero pragmas.
module MathDraw.Lab.Picture
  ( -- * Entrypoints & Export Helpers
    Figure
  , Pic3D
  , picture3d
  , Pic2D
  , picture2d
  , Canvas2D
  , canvas2d
  , savePdf
  , saveSvg
    -- * Shared & 3D Scene Options
  , SceneCanvasOpt
  , size
  , postProcess
  , SceneOpt
  , LightPreset
  , HiddenStyle
  , view
  , eyeAt
  , camRadius
  , autoFit
  , autoLabels
  , noAutoLabels
  , lighting
  , studio
  , soft
  , dramatic
  , flat
  , background
  , hiddenLine
  , autoHidden
  , dashedHidden
  , noHidden
  , penAndWash
  , engraving
  , sketchOnly
  , compactIso
    -- * 2D Plot Options
  , PlotOpt
  , textbook
  , monograph
  , scientific
  , xrange
  , yrange
  , xticks
  , yticks
  , showGrid
  , plotTitle
  , axisLabels
  , asymptotes
  , showLegend
    -- * Free 2D Canvas Options
  , CanvasOpt
  , bounds
  , padding
  , canvasBg
  , handDrawn
    -- * 3D Primitives & Escape Hatches
  , SurfaceResult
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
    -- * 2D Primitives & Escape Hatches
  , plot
  , shade
  , point2d
  , node2d
  , node2dWith
  , rawPlot
    -- * Free 2D Canvas Primitives & Escape Hatch
  , draw2d
  , circle
  , arc
  , polygon
  , dot2d
  , label2d
  , label2dWith
  , rawOverlay
    -- * Path Chaining
  , Path3
  , ToPath3
  , (.--)
  , polyline
  , closed
    -- * Scoped Primitive Options
  , Target (..)
  , OptKind (..)
  , Allows
  , Opt
  , color
  , fill
  , stroke
  , thin
  , medium
  , thick
  , veryThick
  , width
  , dashed
  , dotted
  , dashPattern
  , arrow
  , bothArrows
  , matte
  , glossy
  , glass
  , opacity
  , grid
  , noOutline
  , outlineWidth
  , domain
  , domain2
  , samples
  , samples2
  , extent
  , hiddenDashed
  , noHiddenStroke
  , fontSize
  , offset2d
  , legendLabel
    -- * Colors & Palette
  , ColorLike
  , rgb
  , rgba
  , red
  , blue
  , teal
  , skyBlue
  , orange
  , amber
  , green
  , navy
  , gray
  , ink
  , white
  ) where

import MathDraw.Lab.Base (Figure, rgb, rgba)
import MathDraw.Lab.Internal.Picture2D
import MathDraw.Lab.Internal.PictureCanvas2D
import MathDraw.Lab.Internal.PictureGeom
import MathDraw.Lab.Internal.PictureRender (picture3d)
import MathDraw.Lab.Internal.PictureTypes
import MathDraw.Lab.Runner (daemonSocketFromEnv, exportFigure)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

-- Export a Figure to PDF using the daemon socket from MATHDRAW_SOCKET.
savePdf :: FilePath -> Figure -> IO ()
savePdf = saveFigure

-- Export a Figure to SVG using the daemon socket from MATHDRAW_SOCKET.
saveSvg :: FilePath -> Figure -> IO ()
saveSvg = saveFigure

saveFigure :: FilePath -> Figure -> IO ()
saveFigure outPath fig = do
  sock <- daemonSocketFromEnv
  res <- exportFigure sock outPath fig
  case res of
    Right () -> pure ()
    Left err -> do
      hPutStrLn stderr ("MathDraw.Lab.Picture export failed: " ++ show err)
      exitFailure
