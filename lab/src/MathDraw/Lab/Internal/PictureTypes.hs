{-# LANGUAGE ConstraintKinds #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE KindSignatures #-}
{-# LANGUAGE StrictData #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE TypeOperators #-}
{-# LANGUAGE UndecidableInstances #-}

-- Core types, scoped option constraints with custom TypeError diagnostics,
-- TikZ-style path chaining, palette overloading, and Pic3D/Pic2D writer monads.
module MathDraw.Lab.Internal.PictureTypes
  ( Target (..)
  , OptKind (..)
  , Allows
  , Opt (..)
  , LightPreset (..)
  , HiddenStyle (..)
  , StylePreset (..)
  , SceneOpt (..)
  , PlotThemePreset (..)
  , PlotOpt (..)
  , CanvasOpt (..)
  , SceneCanvasOpt (..)
  , Path3 (..)
  , ToPath3 (..)
  , (.--)
  , polyline
  , closed
  , ColorLike (..)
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
  , Pic3DState (..)
  , Pic3D (..)
  , emptyPic3D
  , emitItem3D
  , emitLabel3D
  , execPic3D
  , execPic3DParts
  , Pic2DItem (..)
  , Pic2DState (..)
  , Pic2D (..)
  , emptyPic2D
  , emitItem2D
  , execPic2D
  , Canvas2DItem (..)
  , Canvas2DState (..)
  , Canvas2D (..)
  , emptyCanvas2D
  , emitCanvas2D
  , execCanvas2D
    -- * Scoped Option Constructors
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
    -- * Scene Option Constructors (3D & 2D)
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
  , bounds
  , padding
  , canvasBg
  , handDrawn
  ) where

import Data.Kind (Constraint)
import GHC.TypeLits (ErrorMessage (..), Symbol, TypeError)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (rgb)
import MathDraw.Lab.Calculus (Plot2D)
import MathDraw.Lab.Geometry (Item3D)

-- Closed data kind of 2D/3D primitive targets for compile-time option scoping.
data Target
  = TSurface
  | TSolid
  | TPlane
  | TStroke
  | TLabel
  | TPlot
  | TShade
  | TPoint2D
  | TShape2D

-- Closed data kind of option categories checked against each Target.
data OptKind
  = OFill
  | OStroke
  | OWidth
  | ODash
  | OArrow
  | OMaterial
  | OGlass
  | OGrid
  | OOutline
  | ODomain1
  | ODomain2
  | OSamples1
  | OSamples2
  | OExtent
  | OHidden
  | OTextSize
  | OOffset
  | OLegendLabel

type family OptName (o :: OptKind) :: Symbol where
  OptName 'OFill        = "fill"
  OptName 'OStroke      = "stroke"
  OptName 'OWidth       = "thin/medium/thick/width"
  OptName 'ODash        = "dashed/dotted/dashPattern"
  OptName 'OArrow       = "arrow/bothArrows"
  OptName 'OMaterial    = "matte/glossy"
  OptName 'OGlass       = "glass/opacity"
  OptName 'OGrid        = "grid"
  OptName 'OOutline     = "noOutline/outlineWidth"
  OptName 'ODomain1     = "domain"
  OptName 'ODomain2     = "domain2"
  OptName 'OSamples1    = "samples"
  OptName 'OSamples2    = "samples2"
  OptName 'OExtent      = "extent"
  OptName 'OHidden      = "hiddenDashed/noHiddenStroke"
  OptName 'OTextSize    = "fontSize"
  OptName 'OOffset      = "offset2d"
  OptName 'OLegendLabel = "legendLabel"

type family TargetName (t :: Target) :: Symbol where
  TargetName 'TSurface = "surface"
  TargetName 'TSolid   = "sphere/cylinder/rawShape"
  TargetName 'TPlane   = "plane"
  TargetName 'TStroke  = "draw/curve"
  TargetName 'TLabel   = "nodeWith/node2dWith"
  TargetName 'TPlot    = "plot"
  TargetName 'TShade   = "shade"
  TargetName 'TPoint2D = "point2d/dot2d"
  TargetName 'TShape2D = "circle/arc/polygon"

type family ValidHint (t :: Target) :: Symbol where
  ValidHint 'TSurface = "color, fill, matte/glossy, glass/opacity, grid, noOutline/outlineWidth, domain2, samples2"
  ValidHint 'TSolid   = "color, fill, matte/glossy, glass/opacity, grid, noOutline/outlineWidth, samples2"
  ValidHint 'TPlane   = "color, fill, matte/glossy, glass/opacity, grid, noOutline/outlineWidth, extent"
  ValidHint 'TStroke  = "color, stroke, thin/medium/thick/width, dashed/dotted, arrow/bothArrows, domain, samples, hiddenDashed/noHiddenStroke"
  ValidHint 'TLabel   = "color, fontSize, offset2d"
  ValidHint 'TPlot    = "color, stroke, thin/medium/thick/width, dashed/dotted/dashPattern, domain, legendLabel"
  ValidHint 'TShade   = "color, fill, glass/opacity, domain"
  ValidHint 'TPoint2D = "color, fill, width"
  ValidHint 'TShape2D = "color, fill, stroke, thin/medium/thick/width, dashed/dotted/dashPattern, glass/opacity, noOutline/outlineWidth"

type family Allows (o :: OptKind) (t :: Target) :: Constraint where
  Allows 'OFill        'TSurface = ()
  Allows 'OFill        'TSolid   = ()
  Allows 'OFill        'TPlane   = ()
  Allows 'OFill        'TShade   = ()
  Allows 'OFill        'TPoint2D = ()
  Allows 'OStroke      'TStroke  = ()
  Allows 'OStroke      'TPlot    = ()
  Allows 'OWidth       'TStroke  = ()
  Allows 'OWidth       'TPlot    = ()
  Allows 'OWidth       'TPoint2D = ()
  Allows 'ODash        'TStroke  = ()
  Allows 'ODash        'TPlot    = ()
  Allows 'OArrow       'TStroke  = ()
  Allows 'OMaterial    'TSurface = ()
  Allows 'OMaterial    'TSolid   = ()
  Allows 'OMaterial    'TPlane   = ()
  Allows 'OGlass       'TSurface = ()
  Allows 'OGlass       'TSolid   = ()
  Allows 'OGlass       'TPlane   = ()
  Allows 'OGlass       'TShade   = ()
  Allows 'OGrid        'TSurface = ()
  Allows 'OGrid        'TSolid   = ()
  Allows 'OGrid        'TPlane   = ()
  Allows 'OOutline     'TSurface = ()
  Allows 'OOutline     'TSolid   = ()
  Allows 'OOutline     'TPlane   = ()
  Allows 'ODomain1     'TStroke  = ()
  Allows 'ODomain1     'TPlot    = ()
  Allows 'ODomain1     'TShade   = ()
  Allows 'ODomain2     'TSurface = ()
  Allows 'OSamples1    'TStroke  = ()
  Allows 'OSamples2    'TSurface = ()
  Allows 'OSamples2    'TSolid   = ()
  Allows 'OExtent      'TPlane   = ()
  Allows 'OHidden      'TStroke  = ()
  Allows 'OTextSize    'TLabel   = ()
  Allows 'OOffset      'TLabel   = ()
  Allows 'OLegendLabel 'TPlot    = ()
  Allows 'OFill        'TShape2D = ()
  Allows 'OStroke      'TShape2D = ()
  Allows 'OWidth       'TShape2D = ()
  Allows 'ODash        'TShape2D = ()
  Allows 'OGlass       'TShape2D = ()
  Allows 'OOutline     'TShape2D = ()
  Allows o t = TypeError
    ( 'Text "Option `" ':<>: 'Text (OptName o) ':<>: 'Text "` cannot be used on `"
      ':<>: 'Text (TargetName t) ':<>: 'Text "`."
      ':$$: 'Text "Hint: valid options for `" ':<>: 'Text (TargetName t) ':<>: 'Text "` are: "
      ':<>: 'Text (ValidHint t) )

-- Uniform phantom-tagged option type so users write plain Haskell lists.
data Opt (t :: Target)
  = OptColor C.Color
  | OptFill C.Color
  | OptStroke C.Color
  | OptWidth Double
  | OptDash [Double]
  | OptArrow Bool Bool
  | OptGlossy Bool
  | OptAlpha Double
  | OptGrid Bool
  | OptOutline (Maybe Double)
  | OptDomain1 (Double, Double)
  | OptDomain2 (Double, Double) (Double, Double)
  | OptSamples1 Int
  | OptSamples2 Int Int
  | OptExtent Double
  | OptHiddenStroke (Maybe Bool)
  | OptFontSize Double
  | OptOffset2D C.Pt2
  | OptLegendLabel String
  deriving stock (Show, Eq)

data LightPreset = LightStudio | LightSoft | LightDramatic | LightFlat
  deriving stock (Show, Eq)

data HiddenStyle = HiddenAuto | HiddenDashed | HiddenNone
  deriving stock (Show, Eq)

data StylePreset
  = PresetNative
  | PresetPenAndWash Int
  | PresetEngraving Int
  | PresetSketchOnly Int
  | PresetCompactIso Int
  deriving stock (Show, Eq)

data SceneOpt
  = SceneView Double Double
  | SceneEye C.Pt3 C.Pt3
  | SceneRadius Double
  | SceneAutoFit Double
  | SceneSize Double Double
  | SceneLight LightPreset
  | SceneBackground C.Color
  | SceneHidden HiddenStyle
  | SceneStyle StylePreset
  | ScenePost C.BoxTransform
  | SceneAutoLabels Bool

data PlotThemePreset = ThemeTextbook | ThemeMonograph | ThemeScientific
  deriving stock (Show, Eq)

data PlotOpt
  = PlotSize Double Double
  | PlotThemeOpt PlotThemePreset
  | PlotXRange (Double, Double)
  | PlotYRange (Double, Double)
  | PlotXTicks [Double]
  | PlotYTicks [Double]
  | PlotShowGrid
  | PlotTitle String
  | PlotAxisLabels String String
  | PlotAsymptotes [Double]
  | PlotShowLegend
  | PlotPost C.BoxTransform


data CanvasOpt
  = CanvasSize Double Double
  | CanvasBounds (Double, Double) (Double, Double)
  | CanvasPadding Double
  | CanvasBg C.Color
  | CanvasHandDrawn Int
  | CanvasPost C.BoxTransform

-- Shared canvas & transform options usable in picture3d, picture2d, and canvas2d.
class SceneCanvasOpt o where
  size        :: Double -> Double -> o
  postProcess :: C.BoxTransform -> o

instance SceneCanvasOpt SceneOpt where
  size        = SceneSize
  postProcess = ScenePost

instance SceneCanvasOpt PlotOpt where
  size        = PlotSize
  postProcess = PlotPost

instance SceneCanvasOpt CanvasOpt where
  size        = CanvasSize
  postProcess = CanvasPost

-- Chainable 3D polyline with optional closure.
data Path3 = Path3
  { p3Points :: [C.Pt3]
  , p3Closed :: Bool
  } deriving stock (Show, Eq)

class ToPath3 a where
  toPath3 :: a -> Path3

instance (x ~ Double, y ~ Double, z ~ Double) => ToPath3 (x, y, z) where
  toPath3 p = Path3 [p] False

instance ToPath3 Path3 where
  toPath3 = id

infixl 6 .--
(.--) :: ToPath3 a => a -> C.Pt3 -> Path3
a .-- p =
  let Path3 pts cl = toPath3 a
  in Path3 (pts ++ [p]) cl

polyline :: [C.Pt3] -> Path3
polyline pts = Path3 pts False

closed :: Path3 -> Path3
closed (Path3 pts _) = Path3 pts True

-- Palette constants work directly as Color values or as target-appropriate Opts.
class ColorLike a where
  fromColor :: C.Color -> a

instance ColorLike C.Color where
  fromColor = id

instance ColorLike (Opt t) where
  fromColor = OptColor

red, blue, teal, skyBlue, orange, amber, green, navy, gray, ink, white :: ColorLike a => a
red     = fromColor (rgb 0.80 0.21 0.17)
blue    = fromColor (rgb 0.18 0.45 0.74)
teal    = fromColor (rgb 0.10 0.56 0.54)
skyBlue = fromColor (rgb 0.36 0.64 0.94)
orange  = fromColor (rgb 0.88 0.46 0.14)
amber   = fromColor (rgb 0.84 0.62 0.14)
green   = fromColor (rgb 0.18 0.56 0.35)
navy    = fromColor (rgb 0.09 0.18 0.30)
gray    = fromColor (rgb 0.45 0.50 0.56)
ink     = fromColor (rgb 0.11 0.14 0.18)
white   = fromColor (rgb 0.99 0.99 0.99)

-- Lightweight Writer state monad for 3D pictures.
data Pic3DState = Pic3DState
  { pic3Items  :: [Item3D]
  , pic3Labels :: [C.Draw (C.Label3D, Bool)]
  }

newtype Pic3D a = Pic3D (Pic3DState -> (a, Pic3DState))

instance Functor Pic3D where
  fmap f (Pic3D g) = Pic3D (\s -> let (a, s') = g s in (f a, s'))

instance Applicative Pic3D where
  pure a = Pic3D (\s -> (a, s))
  Pic3D ff <*> Pic3D fa = Pic3D (\s ->
    let (f, s1) = ff s
        (a, s2) = fa s1
    in (f a, s2))

instance Monad Pic3D where
  Pic3D fa >>= k = Pic3D (\s ->
    let (a, s1) = fa s
        Pic3D fb = k a
    in fb s1)

emptyPic3D :: Pic3DState
emptyPic3D = Pic3DState [] []

emitItem3D :: Item3D -> Pic3D ()
emitItem3D it = Pic3D (\s -> ((), s { pic3Items = it : pic3Items s }))

emitLabel3D :: C.Draw (C.Label3D, Bool) -> Pic3D ()
emitLabel3D lb = Pic3D (\s -> ((), s { pic3Labels = lb : pic3Labels s }))

execPic3D :: Pic3D () -> [Item3D]
execPic3D (Pic3D run) = reverse (pic3Items (snd (run emptyPic3D)))

execPic3DParts :: Pic3D () -> ([Item3D], [C.Draw (C.Label3D, Bool)])
execPic3DParts (Pic3D run) =
  let st = snd (run emptyPic3D)
  in (reverse (pic3Items st), reverse (pic3Labels st))

-- Lightweight Writer state monad for 2D function/annotation plots.
data Pic2DItem
  = Item2DCurve [Opt 'TPlot] (Double -> Double)
  | Item2DShade [Opt 'TShade] (Double -> Double)
  | Item2DPoint [Opt 'TPoint2D] C.Pt2
  | Item2DLabel [Opt 'TLabel] C.Pt2 String
  | Item2DRaw (Plot2D -> Plot2D)

newtype Pic2DState = Pic2DState
  { pic2Items :: [Pic2DItem]
  }

newtype Pic2D a = Pic2D (Pic2DState -> (a, Pic2DState))

instance Functor Pic2D where
  fmap f (Pic2D g) = Pic2D (\s -> let (a, s') = g s in (f a, s'))

instance Applicative Pic2D where
  pure a = Pic2D (\s -> (a, s))
  Pic2D ff <*> Pic2D fa = Pic2D (\s ->
    let (f, s1) = ff s
        (a, s2) = fa s1
    in (f a, s2))

instance Monad Pic2D where
  Pic2D fa >>= k = Pic2D (\s ->
    let (a, s1) = fa s
        Pic2D fb = k a
    in fb s1)

emptyPic2D :: Pic2DState
emptyPic2D = Pic2DState []

emitItem2D :: Pic2DItem -> Pic2D ()
emitItem2D it = Pic2D (\s -> ((), s { pic2Items = it : pic2Items s }))

execPic2D :: Pic2D () -> [Pic2DItem]
execPic2D (Pic2D run) = reverse (pic2Items (snd (run emptyPic2D)))


-- Lightweight Writer state monad for free axis-free 2D vector canvases.
data Canvas2DItem
  = C2Draw [Opt 'TStroke] [C.Pt2]
  | C2Circle [Opt 'TShape2D] C.Pt2 Double
  | C2Arc [Opt 'TShape2D] C.Pt2 Double Double Double
  | C2Polygon [Opt 'TShape2D] [C.Pt2]
  | C2Dot [Opt 'TPoint2D] C.Pt2
  | C2Label [Opt 'TLabel] C.Pt2 String
  | C2Raw C.OverlayNode

newtype Canvas2DState = Canvas2DState
  { c2Items :: [Canvas2DItem]
  }

newtype Canvas2D a = Canvas2D (Canvas2DState -> (a, Canvas2DState))

instance Functor Canvas2D where
  fmap f (Canvas2D g) = Canvas2D (\st -> let (a, st') = g st in (f a, st'))

instance Applicative Canvas2D where
  pure a = Canvas2D (\st -> (a, st))
  Canvas2D ff <*> Canvas2D fa = Canvas2D (\st ->
    let (f, st1) = ff st
        (a, st2) = fa st1
    in (f a, st2))

instance Monad Canvas2D where
  Canvas2D fa >>= k = Canvas2D (\st ->
    let (a, st1) = fa st
        Canvas2D fb = k a
    in fb st1)

emptyCanvas2D :: Canvas2DState
emptyCanvas2D = Canvas2DState []

emitCanvas2D :: Canvas2DItem -> Canvas2D ()
emitCanvas2D it = Canvas2D (\st -> ((), st { c2Items = it : c2Items st }))

execCanvas2D :: Canvas2D () -> [Canvas2DItem]
execCanvas2D (Canvas2D run) = reverse (c2Items (snd (run emptyCanvas2D)))

-- Scoped option smart constructors.
color :: C.Color -> Opt t
color = OptColor

fill :: Allows 'OFill t => C.Color -> Opt t
fill = OptFill

stroke :: Allows 'OStroke t => C.Color -> Opt t
stroke = OptStroke

thin, medium, thick, veryThick :: Allows 'OWidth t => Opt t
thin      = OptWidth 0.55
medium    = OptWidth 1.05
thick     = OptWidth 1.75
veryThick = OptWidth 2.65

width :: Allows 'OWidth t => Double -> Opt t
width = OptWidth

dashed, dotted :: Allows 'ODash t => Opt t
dashed = OptDash [4.5, 3.0]
dotted = OptDash [1.2, 2.4]

dashPattern :: Allows 'ODash t => [Double] -> Opt t
dashPattern = OptDash

arrow, bothArrows :: Allows 'OArrow t => Opt t
arrow      = OptArrow False True
bothArrows = OptArrow True True

matte, glossy :: Allows 'OMaterial t => Opt t
matte  = OptGlossy False
glossy = OptGlossy True

glass, opacity :: Allows 'OGlass t => Double -> Opt t
glass   = OptAlpha
opacity = OptAlpha

grid :: Allows 'OGrid t => Opt t
grid = OptGrid True

noOutline :: Allows 'OOutline t => Opt t
noOutline = OptOutline Nothing

outlineWidth :: Allows 'OOutline t => Double -> Opt t
outlineWidth = OptOutline . Just

domain :: Allows 'ODomain1 t => (Double, Double) -> Opt t
domain = OptDomain1

domain2 :: Allows 'ODomain2 t => (Double, Double) -> (Double, Double) -> Opt t
domain2 = OptDomain2

samples :: Allows 'OSamples1 t => Int -> Opt t
samples = OptSamples1

samples2 :: Allows 'OSamples2 t => Int -> Int -> Opt t
samples2 = OptSamples2

extent :: Allows 'OExtent t => Double -> Opt t
extent = OptExtent

hiddenDashed, noHiddenStroke :: Allows 'OHidden t => Opt t
hiddenDashed   = OptHiddenStroke (Just True)
noHiddenStroke = OptHiddenStroke (Just False)

fontSize :: Allows 'OTextSize t => Double -> Opt t
fontSize = OptFontSize

offset2d :: Allows 'OOffset t => Double -> Double -> Opt t
offset2d dx dy = OptOffset2D (dx, dy)

legendLabel :: Allows 'OLegendLabel t => String -> Opt t
legendLabel = OptLegendLabel

-- 3D Scene option constructors.
view :: Double -> Double -> SceneOpt
view = SceneView

eyeAt :: C.Pt3 -> C.Pt3 -> SceneOpt
eyeAt = SceneEye

camRadius :: Double -> SceneOpt
camRadius = SceneRadius

autoFit :: Double -> SceneOpt
autoFit = SceneAutoFit

autoLabels :: SceneOpt
autoLabels = SceneAutoLabels True

noAutoLabels :: SceneOpt
noAutoLabels = SceneAutoLabels False

lighting :: LightPreset -> SceneOpt
lighting = SceneLight

studio, soft, dramatic, flat :: LightPreset
studio   = LightStudio
soft     = LightSoft
dramatic = LightDramatic
flat     = LightFlat

background :: C.Color -> SceneOpt
background = SceneBackground

hiddenLine :: HiddenStyle -> SceneOpt
hiddenLine = SceneHidden

autoHidden, dashedHidden, noHidden :: HiddenStyle
autoHidden   = HiddenAuto
dashedHidden = HiddenDashed
noHidden     = HiddenNone

penAndWash, engraving, sketchOnly :: SceneOpt
penAndWash = SceneStyle (PresetPenAndWash 917)
engraving  = SceneStyle (PresetEngraving 917)
sketchOnly = SceneStyle (PresetSketchOnly 917)

compactIso :: Int -> SceneOpt
compactIso n = SceneStyle (PresetCompactIso n)

-- 2D Plot option constructors.
textbook, monograph, scientific :: PlotOpt
textbook   = PlotThemeOpt ThemeTextbook
monograph  = PlotThemeOpt ThemeMonograph
scientific = PlotThemeOpt ThemeScientific

xrange :: (Double, Double) -> PlotOpt
xrange = PlotXRange

yrange :: (Double, Double) -> PlotOpt
yrange = PlotYRange

xticks :: [Double] -> PlotOpt
xticks = PlotXTicks

yticks :: [Double] -> PlotOpt
yticks = PlotYTicks

showGrid :: PlotOpt
showGrid = PlotShowGrid

plotTitle :: String -> PlotOpt
plotTitle = PlotTitle

axisLabels :: String -> String -> PlotOpt
axisLabels = PlotAxisLabels

asymptotes :: [Double] -> PlotOpt
asymptotes = PlotAsymptotes

showLegend :: PlotOpt
showLegend = PlotShowLegend

-- Free 2D canvas option constructors.
bounds :: (Double, Double) -> (Double, Double) -> CanvasOpt
bounds = CanvasBounds

padding :: Double -> CanvasOpt
padding = CanvasPadding

canvasBg :: C.Color -> CanvasOpt
canvasBg = CanvasBg

handDrawn :: CanvasOpt
handDrawn = CanvasHandDrawn 917
