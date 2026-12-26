-- Expert numerical tolerance and fitting controls for mathdraw-daemon.
module MathDraw.Core.Tuning
  ( TuningSpec (..)
  ) where

import Data.Word (Word64)

data TuningSpec = TuningSpec
  { tunHlrRayBias         :: Double
  , tunHlrRayBiasMin      :: Double
  , tunHlrPierceEps       :: Double
  , tunSilOpenRayBias     :: Double
  , tunSilSmoothNormBias  :: Double
  , tunSilSmoothViewBias  :: Double
  , tunSilCornerSplitDeg  :: Double
  , tunSilSimplifyPt      :: Double
  , tunRasterMaxPx        :: Int
  , tunAntiSeamBevelPt    :: Double
  , tunPanelBorderWidthPt :: Double
  , tunMaxVisibilityMemoryBytes :: Word64
  } deriving (Show, Eq)
