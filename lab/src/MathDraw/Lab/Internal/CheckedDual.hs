-- Opt-in domain and range checks for forward-mode binary64 differentiation. Do not expose
-- a constructor or value-only comparisons that can silently discard errors.
module MathDraw.Lab.Internal.CheckedDual
  ( CheckedDual, DifferentialError (..), checkedConstant, checkedDerivative
  , surfacePointNormalChecked ) where

import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual (..), dualVal, dualDeriv)
import MathDraw.Lab.Internal.Numeric (finite)
import MathDraw.Lab.Internal.SurfaceFrame (FrameError, regularFrame)

data DifferentialError = UndefinedDifferential String | NonFiniteDifferential
                       | UnrepresentableDifferential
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

-- Local algebra uses exact ratios of the incoming finite binary64 values.
-- This avoids overflow, underflow and cancellation in intermediate products;
-- it does not recover precision lost by earlier primitives or libm functions.
rounded :: Rational -> Either DifferentialError Double
rounded r
  | not (finite d) = Left NonFiniteDifferential
  | d == 0 && r /= 0 = Left UnrepresentableDifferential
  | otherwise = Right d
  where d = fromRational r

scalar :: Bool -> Double -> Either DifferentialError Double
scalar nonzero x
  | not (finite x) = Left NonFiniteDifferential
  | nonzero && x == 0 = Left UnrepresentableDifferential
  | otherwise = Right x

finish :: Bool -> Either DifferentialError Dual -> CheckedDual
finish active = either Invalid (make active)

exact :: Rational -> Rational -> Either DifferentialError Dual
exact x dx = Dual <$> rounded x <*> rounded dx

type Slope = Double -> Double -> Either DifferentialError Rational

-- Constant compositions only need a representable real value. Active
-- compositions must also lie in the differentiable interior.
unary :: String -> (Double -> Bool) -> (Double -> Either DifferentialError Double)
      -> Slope -> CheckedDual -> CheckedDual
unary _ _ _ _ bad@(Invalid _) = bad
unary name ok value slope (Valid active (Dual x dx))
  | active && not (ok x) = Invalid (UndefinedDifferential name)
  | otherwise = finish active $ do
      v <- value x
      d <- if dx == 0 then Right 0 else slope x dx >>= rounded
      pure (Dual v d)

always :: Double -> Bool
always = const True

ordinary :: (Double -> Double) -> Double -> Either DifferentialError Double
ordinary f = scalar False . f

nonzeroInputs :: (Double -> Double) -> Double -> Either DifferentialError Double
nonzeroInputs f x = scalar (x /= 0) (f x)

scaled :: (Double -> Double) -> Slope
scaled f x dx = do
  k <- scalar False (f x)
  pure (toRational dx * toRational k)

divByFactors :: Double -> [Double] -> Either DifferentialError Rational
divByFactors dx factors
  | any (not . finite) factors = Left NonFiniteDifferential
  | any (==0) factors = Left UnrepresentableDifferential
  | otherwise = Right (toRational dx / product (map toRational factors))

binary :: (Dual -> Dual -> Either DifferentialError Dual) -> CheckedDual -> CheckedDual -> CheckedDual
binary _ bad@(Invalid _) _ = bad
binary _ _ bad@(Invalid _) = bad
binary f (Valid a x) (Valid b y) = finish (a || b) (f x y)

additive :: (Rational -> Rational -> Rational) -> Dual -> Dual -> Either DifferentialError Dual
additive op (Dual x dx) (Dual y dy) = exact (op (toRational x) (toRational y)) (op (toRational dx) (toRational dy))

times :: Dual -> Dual -> Either DifferentialError Dual
times (Dual x dx) (Dual y dy) = exact (a*b) (toRational dx*b + a*toRational dy)
  where
    a = toRational x
    b = toRational y

quotient :: Dual -> Dual -> Either DifferentialError Dual
quotient (Dual x dx) (Dual y dy)
  | y == 0 = Left (UndefinedDifferential "division by zero")
  | otherwise = exact (a/b) ((toRational dx*b - a*toRational dy)/(b*b))
  where
    a = toRational x
    b = toRational y

instance Num CheckedDual where
  (+) = binary (additive (+))
  (-) = binary (additive (-))
  (*) = binary times
  negate = unary "negate" always (ordinary negate) (scaled (const (-1)))
  abs = unary "abs" (/=0) (ordinary abs) (scaled signum)
  signum = unary "signum" (/=0) (ordinary signum) (scaled (const 0))
  fromInteger n = finish False (exact (fromInteger n) 0)

instance Fractional CheckedDual where
  (/) = binary quotient
  fromRational r = finish False (exact r 0)

checkedPower :: CheckedDual -> CheckedDual -> CheckedDual
checkedPower bad@(Invalid _) _ = bad
checkedPower _ bad@(Invalid _) = bad
checkedPower (Valid a (Dual x dx)) (Valid b (Dual y dy))
  | x == 0 && y <= 0 = Invalid (UndefinedDifferential "power at zero")
  | x <= 0 && (a || b) && (b || not integerPower) =
      Invalid (UndefinedDifferential "real power")
  | otherwise = finish (a || b) $ do
      v <- scalar (x /= 0) value
      d <- rounded (powerSlope v x dx y dy)
      pure (Dual v d)
  where
    n = round y :: Integer
    integerPower = y == fromInteger n
    -- libm magnitude avoids overflowing the positive integer power before
    -- taking the reciprocal for a negative exponent.
    value | x < 0 && integerPower = if odd n then negate magnitude else magnitude
          | otherwise = x ** y
    magnitude = abs x ** y

powerSlope :: Double -> Double -> Double -> Double -> Double -> Rational
powerSlope v x dx y dy
  | x == 0 = if y == 1 then toRational dx else 0
  | otherwise = magnitude * (baseTerm + exponentTerm)
  where
    -- A rounded subnormal value may have very few significant bits; do not
    -- magnify its rounding error into a normal-sized derivative.
    magnitude | isDenormalized v =
                  toRational (signum v) * toRational (abs x ** (y/2)) ^ (2::Int)
              | otherwise = toRational v
    baseTerm = toRational y * toRational dx / toRational x
    -- No log of a negative base for a constant integer exponent.
    exponentTerm = if dy == 0 then 0 else toRational dy * toRational (log x)

-- Keep scales as separate factors, so their product never has to fit in a
-- Double. Loss of a nonzero final slope to zero is reported, not accepted.
atanSlope, asinhSlope, acoshSlope, asinSlope, atanhSlope, tanhSlope, expSlope :: Slope

unitCorrection :: Double -> Double
unitCorrection x = let i = 1/x in 1+i*i
atanSlope x dx
  | abs x > 1 = divByFactors dx [x,x,unitCorrection x]
  | otherwise = divByFactors dx [1+x*x]

asinhSlope x dx
  | abs x > 1 = divByFactors dx [abs x,sqrt (unitCorrection x)]
  | otherwise = divByFactors dx [sqrt (1+x*x)]

acoshSlope x dx = divByFactors dx [sqrt (x-1),sqrt (x+1)]

asinSlope x dx = divByFactors dx [sqrt ((1-x)*(1+x))]

atanhSlope x dx = divByFactors dx [1-x,1+x]

tanhSlope x dx = do
  -- exp(-|x|/2)^4 is sech's exponentially small term without premature
  -- underflow when a large incoming slope keeps the result representable.
  q <- scalar True (exp (-abs x/2))
  let e = toRational q ^ (4::Int)
  pure (4 * toRational dx * e / ((1+e)*(1+e)))

expSlope x dx = do
  q <- scalar True (exp (x/2))
  pure (toRational dx * toRational q ^ (2::Int))

instance Floating CheckedDual where
  pi = checkedConstant pi
  (**) = checkedPower
  exp = unary "exp" always (scalar True . exp) expSlope
  log = unary "log" (>0) (ordinary log) (\x dx -> divByFactors dx [x])
  sqrt = unary "sqrt" (>0) (nonzeroInputs sqrt) (\x dx -> divByFactors dx [2,sqrt x])
  sin = unary "sin" always (ordinary sin) (scaled cos)
  cos = unary "cos" always (ordinary cos) (scaled (negate . sin))
  tan = unary "tan" always (ordinary tan) (\x dx -> divByFactors dx [cos x,cos x])
  asin = unary "asin" ((<1) . abs) (nonzeroInputs asin) asinSlope
  acos = unary "acos" ((<1) . abs) (ordinary acos) (\x dx -> negate <$> asinSlope x dx)
  atan = unary "atan" always (nonzeroInputs atan) atanSlope
  sinh = unary "sinh" always (nonzeroInputs sinh) (scaled cosh)
  cosh = unary "cosh" always (ordinary cosh) (scaled sinh)
  tanh = unary "tanh" always (nonzeroInputs tanh) tanhSlope
  asinh = unary "asinh" always (nonzeroInputs asinh) asinhSlope
  acosh = unary "acosh" (>1) (ordinary acosh) acoshSlope
  atanh = unary "atanh" ((<1) . abs) (nonzeroInputs atanh) atanhSlope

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
