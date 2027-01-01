-- Opt-in domain checks layered over the public Dual arithmetic. Do not expose
-- a constructor or value-only comparisons that can silently discard errors.
module MathDraw.Lab.Internal.CheckedDual
  ( CheckedDual, DifferentialError (..), checkedConstant, checkedDerivative
  , surfacePointNormalChecked ) where

import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual (..), dualVal, dualDeriv)
import MathDraw.Lab.Internal.Numeric (finite)
import MathDraw.Lab.Internal.SurfaceFrame (FrameError, regularFrame)

data DifferentialError = UndefinedDifferential String | NonFiniteDifferential
                       | InvalidSurfaceFrame FrameError
  deriving (Show, Eq)

-- Dependency is structural, not the value of the current tangent seed.
data CheckedDual = Invalid DifferentialError | Valid !Bool !Dual

make :: Bool -> Dual -> CheckedDual
make active a
  | finite (dualVal a) && finite (dualDeriv a) = Valid active a
  | otherwise = Invalid NonFiniteDifferential

checkedConstant :: Double -> CheckedDual
checkedConstant x = make False (Dual x 0)

variable :: Double -> Double -> CheckedDual
variable x d = make True (Dual x d)

-- Constant compositions only need a defined real value. Nonconstant ones must
-- also lie in the supported differentiable interior of the operation.
unary :: String -> (Double -> Bool) -> (Double -> Double) -> (Dual -> Dual)
      -> CheckedDual -> CheckedDual
unary _ _ _ _ bad@(Invalid _) = bad
unary _ _ scalar _ (Valid False x) = checkedConstant (scalar (dualVal x))
unary name ok _ op (Valid True x)
  | ok (dualVal x) = make True (op x)
  | otherwise = Invalid (UndefinedDifferential name)

smooth :: (Dual -> Dual) -> CheckedDual -> CheckedDual
smooth op badOrValue = case badOrValue of
  Invalid err -> Invalid err
  Valid active x -> make active (op x)

binary :: (Dual -> Dual -> Dual) -> CheckedDual -> CheckedDual -> CheckedDual
binary _ bad@(Invalid _) _ = bad
binary _ _ bad@(Invalid _) = bad
binary f (Valid a x) (Valid b y) = make (a || b) (f x y)

instance Num CheckedDual where
  (+) = binary (+)
  (-) = binary (-)
  (*) = binary (*)
  negate = smooth negate
  abs = unary "abs" (/=0) abs abs
  signum = unary "signum" (/=0) signum signum
  fromInteger = checkedConstant . fromInteger

instance Fractional CheckedDual where
  (/) = binary quotient
    where quotient (Dual x dx) (Dual y dy) =
            let q = x/y in Dual q ((dx-q*dy)/y)
  fromRational = checkedConstant . fromRational

checkedPower :: CheckedDual -> CheckedDual -> CheckedDual
checkedPower bad@(Invalid _) _ = bad
checkedPower _ bad@(Invalid _) = bad
checkedPower (Valid a x) (Valid b y)
  | vx == 0 && vy <= 0 = Invalid (UndefinedDifferential "power at zero")
  | not a && not b = checkedConstant (vx ** vy)
  | vx <= 0 && (b || not integerPower) = Invalid (UndefinedDifferential "real power")
  | otherwise = make (a || b) (x ** y)
  where
    vx = dualVal x
    vy = dualVal y
    integerPower = vy == fromInteger (round vy)

instance Floating CheckedDual where
  pi = checkedConstant pi
  (**) = checkedPower
  exp = smooth exp
  log = unary "log" (>0) log log
  sqrt = unary "sqrt" (>0) sqrt sqrt
  sin = smooth sin
  cos = smooth cos
  asin = unary "asin" ((<1) . abs) asin asin
  acos = unary "acos" ((<1) . abs) acos acos
  atan = smooth atan
  sinh = smooth sinh
  cosh = smooth cosh
  asinh = smooth asinh
  acosh = unary "acosh" (>1) acosh acosh
  atanh = unary "atanh" ((<1) . abs) atanh atanh

unpack :: CheckedDual -> Either DifferentialError Dual
unpack (Invalid err) = Left err
unpack (Valid _ x) = Right x

checkedDerivative :: (CheckedDual -> CheckedDual) -> Double
                  -> Either DifferentialError (Double,Double)
checkedDerivative f x
  | not (finite x) = Left NonFiniteDifferential
  | otherwise = do
      d <- unpack (f (variable x 1))
      pure (dualVal d,dualDeriv d)

surfacePointNormalChecked :: (CheckedDual -> CheckedDual -> (CheckedDual,CheckedDual,CheckedDual))
                          -> Double -> Double -> Either DifferentialError (C.Pt3,C.Vec3)
surfacePointNormalChecked f u v
  | not (finite u && finite v) = Left NonFiniteDifferential
  | otherwise = do
      (x,y,z) <- partial 1 0
      (i,j,k) <- partial 0 1
      let p = (dualVal x,dualVal y,dualVal z)
          d a b c = (dualDeriv a,dualDeriv b,dualDeriv c)
      (_,_,n) <- either (Left . InvalidSurfaceFrame) Right (regularFrame p (d x y z) (d i j k))
      pure (p,n)
  where
    partial du dv = let (a,b,c) = f (variable u du) (variable v dv)
                    in (,,) <$> unpack a <*> unpack b <*> unpack c
