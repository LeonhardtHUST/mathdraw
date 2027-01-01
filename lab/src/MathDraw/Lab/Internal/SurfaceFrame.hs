-- Relative rank and direction checks for a surface Jacobian.
module MathDraw.Lab.Internal.SurfaceFrame
  ( FrameError (..), unitDirection, regularFrame, legacyPartials ) where

import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual (..), dualVal, dualDeriv)
import MathDraw.Lab.Internal.Mat4 (cross3, norm3)
import MathDraw.Lab.Internal.Numeric (finite)

data FrameError = NonFiniteFrame | RankDeficient | RankUnresolved
  deriving (Show, Eq)

triple :: (a -> b) -> (a,a,a) -> (b,b,b)
triple f (x,y,z) = (f x,f y,f z)

finite3 :: C.Vec3 -> Bool
finite3 (x,y,z) = all finite [x,y,z]

-- Divide each component by its maximum, never by a potentially overflowing
-- reciprocal. This also handles finite subnormal tangents.
unitDirection :: C.Vec3 -> Either FrameError C.Vec3
unitDirection v@(x,y,z)
  | not (finite3 v) = Left NonFiniteFrame
  | m == 0 = Left RankDeficient
  | otherwise = Right (triple (/norm3 s) s)
  where
    m = maximum [abs x,abs y,abs z]
    s = triple (/m) v

regularFrame :: C.Pt3 -> C.Vec3 -> C.Vec3
             -> Either FrameError (C.Pt3,C.Vec3,C.Vec3)
regularFrame p ru rv
  | not (finite3 p) = Left NonFiniteFrame
  | otherwise = do
      e1 <- unitDirection ru
      ev <- unitDirection rv
      let cross = cross3 e1 ev
      if norm3 cross <= angleFloor
        then Left (if cross == (0,0,0) && exactlyParallel ru rv then RankDeficient else RankUnresolved)
        else do
          n <- unitDirection cross
          pure (p,e1,n)
  where
    -- Dimensionless angular resolution; not an absolute length in world units.
    angleFloor = 64 * encodeFloat 1 (1-floatDigits (0::Double))
    -- A rounded zero need not be a truly parallel pair of binary inputs.
    exactlyParallel a b = case (triple toRational a,triple toRational b) of
      ((x,y,z),(i,j,k)) -> x*j == y*i && y*k == z*j && z*i == x*k

legacyPartials :: (Dual -> Dual -> (Dual,Dual,Dual)) -> Double -> Double
               -> (C.Pt3,C.Vec3,C.Vec3)
legacyPartials f u v = (triple dualVal uJet,triple dualDeriv uJet,triple dualDeriv vJet)
  where
    uJet = f (Dual u 1) (Dual v 0)
    vJet = f (Dual u 0) (Dual v 1)
