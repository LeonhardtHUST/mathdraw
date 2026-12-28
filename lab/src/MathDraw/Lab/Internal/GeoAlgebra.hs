-- Compile both hypotheses and goals to exact real polynomial relations.
module MathDraw.Lab.Internal.GeoAlgebra
  ( Relation (..), Fact (..), constraintFacts, holdsAt, termBudget ) where

import Data.List (tails)
import Data.Ratio (denominator, numerator)
import MathDraw.Lab.Internal.GeoModel
import MathDraw.Lab.Internal.WuProver

data Relation = Equal | Unequal | Strict | Weak deriving (Eq, Show)
data Fact = Fact Relation Poly deriving (Eq, Show)
type Coordinates = VarId -> Poly
type Point = (Poly, Poly)

termBudget :: Int
termBudget = 2500

holdsAt :: (VarId -> Rational) -> Fact -> Bool
holdsAt at (Fact relation p) =
  let x = polyValue at p
  in case relation of
    Equal -> x == 0
    Unequal -> x /= 0
    Strict -> x > 0
    Weak -> x >= 0

square :: Num a => a -> a
square x = x * x

-- Clear denominators only after lifting a finite input exactly.
rationalEquation :: Poly -> Rational -> Poly
rationalEquation p r = polySub (polyScale (denominator r) p) (polyConst (numerator r))

polyLinearConst :: Poly -> Double -> Poly
polyLinearConst p = rationalEquation p . toRational

polySqDist :: (Poly, Poly) -> (Poly, Poly) -> Poly
polySqDist (x1, y1) (x2, y2) =
  let dx = polySub x2 x1
      dy = polySub y2 y1
  in polyAdd (polyMul dx dx) (polyMul dy dy)

polyConcyclic :: (Poly, Poly) -> (Poly, Poly) -> (Poly, Poly) -> (Poly, Poly) -> Poly
polyConcyclic (x1, y1) (x2, y2) (x3, y3) (x4, y4) =
  let ax = polySub x2 x1; ay = polySub y2 y1; asq = polyAdd (polyMul ax ax) (polyMul ay ay)
      bx = polySub x3 x1; by = polySub y3 y1; bsq = polyAdd (polyMul bx bx) (polyMul by by)
      cx = polySub x4 x1; cy = polySub y4 y1; csq = polyAdd (polyMul cx cx) (polyMul cy cy)
      t1 = polyMul ax  (polySub (polyMul by csq) (polyMul bsq cy))
      t2 = polyMul ay  (polySub (polyMul bx csq) (polyMul bsq cx))
      t3 = polyMul asq (polySub (polyMul bx cy)  (polyMul by cx))
  in polyAdd (polySub t1 t2) t3


pointAt :: Coordinates -> PtVar -> Point
pointAt vp (PtVar k) = let i = slotIndex k in (vp i, vp (i+1))

circleAt :: Coordinates -> CircVar -> (Point, Poly)
circleAt vp (CircVar k) = let i = slotIndex k in ((vp i,vp (i+1)), vp (i+2))

minus :: Point -> Point -> Point
minus (x,y) (u,v) = (polySub x u, polySub y v)

cross :: Point -> Point -> Poly
cross (x,y) (u,v) = polySub (polyMul x v) (polyMul y u)

dot :: Point -> Point -> Poly
dot (x,y) (u,v) = polyAdd (polyMul x u) (polyMul y v)

det :: Point -> Point -> Point -> Poly
det a b c = cross (minus b a) (minus c a)

squared :: Poly -> Poly
squared p = polyMul p p

-- Keep a rational function's denominator and all original poles. In particular
-- multiplying a quotient by zero never makes a pole a valid input.
data Fraction = Fraction Poly Poly [Fact]

whole :: Poly -> Fraction
whole x = Fraction x (polyConst 1) []

constant :: Double -> Fraction
constant x = let r = toRational x in Fraction (polyConst (numerator r)) (polyConst (denominator r)) []

times :: Poly -> Poly -> Either String Poly
times a b
  | polyNumTerms a * polyNumTerms b > termBudget = Left "expression budget exceeded"
  | otherwise = Right (polyMul a b)

combine :: (Poly -> Poly -> Poly) -> Fraction -> Fraction -> Either String Fraction
combine op (Fraction x m u) (Fraction y n v) = do
  a <- times x n
  b <- times y m
  d <- times m n
  let result = op a b
  if polyNumTerms result > termBudget then Left "expression budget exceeded"
    else pure (Fraction result d (u ++ v))

multiply :: Fraction -> Fraction -> Either String Fraction
multiply (Fraction x m u) (Fraction y n v) =
  Fraction <$> times x y <*> times m n <*> pure (u ++ v)

divide :: Fraction -> Fraction -> Either String Fraction
divide a (Fraction y n v) = multiply a (Fraction n y (Fact Unequal y : v))

-- Squared magnitudes permit comparisons without introducing approximate roots.
magnitude :: Coordinates -> GeoExpr -> Maybe Fraction
magnitude vp expr = case expr of
  ExprDist a b -> Just (whole (polySqDist (pt a) (pt b)))
  ExprArea a b c -> Just (Fraction (squared (det (pt a) (pt b) (pt c))) (polyConst 4) [])
  _ -> Nothing
  where pt = pointAt vp

expression :: Coordinates -> GeoExpr -> Either String Fraction
expression vp expr =
  let binary op a b = do
        x <- expression vp a
        y <- expression vp b
        op x y
  in case expr of
    ExprConst c -> Right (constant c)
    ExprScalar (ScalarVar k) -> Right (whole (vp (slotIndex k)))
    ExprRadius c -> Right (whole (snd (circleAt vp c)))
    ExprAdd a b -> binary (combine polyAdd) a b
    ExprSub a b -> binary (combine polySub) a b
    ExprMul a b | a == b, Just q <- magnitude vp a -> Right q
                | otherwise -> binary multiply a b
    ExprDiv a b -> binary divide a b
    _ -> Left "unsupported algebraic expression"

relationToZero :: Relation -> Fraction -> Either String [Fact]
relationToZero rel (Fraction x d guards) = do
  p <- case rel of
    Equal -> pure x
    Unequal -> pure x
    _ -> times x d
  pure (guards ++ [Fact rel p])

compareExpressions :: Coordinates -> Relation -> GeoExpr -> GeoExpr -> Either String [Fact]
compareExpressions vp rel a b =
  let difference x y = combine polySub x y >>= relationToZero rel
      compareMagnitude left mag expr = do
        rhs <- expression vp expr
        let compareSquare = do
              q <- multiply rhs rhs
              if left then difference mag q else difference q mag
        case expr of
          ExprConst c | c < 0 -> pure [Fact rel (polyConst (if left then 1 else -1))]
                      | otherwise -> compareSquare
          _ | rel == Equal -> (++) <$> relationToZero Weak rhs <*> compareSquare
            | otherwise -> Left "comparison requires the sign of the other operand"
  in case (magnitude vp a, magnitude vp b) of
    (Just x, Just y) -> difference x y
    (Just x, _) -> compareMagnitude True x b
    (_, Just y) -> compareMagnitude False y a
    _ -> expression vp (ExprSub a b) >>= relationToZero rel

-- Preserve factor information before expansion. The zeros of a product
-- are the union of the zeros of its factors. Magnitudes have known sign.
signFacts :: Coordinates -> Relation -> GeoExpr -> Either String [Fact]
signFacts vp rel e =
  let magnitudeSign nonzero = if rel == Weak then pure [Fact Weak polyZero] else constraintFacts vp nonzero
  in case e of
    ExprArea a b c -> magnitudeSign (NonCollinear a b c)
    ExprDist a b -> magnitudeSign (Distinct a b)
    ExprSub a (ExprConst 0) -> signFacts vp rel a
    ExprSub a b -> compareExpressions vp rel a b
    ExprMul a b | rel == Unequal -> (++) <$> signFacts vp Unequal a <*> signFacts vp Unequal b
                | a == b && rel == Strict -> signFacts vp Unequal a
                | a == b -> do
                    Fraction _ _ guards <- expression vp e
                    pure (Fact Weak polyZero : guards)
    _ -> expression vp e >>= relationToZero rel

-- Every emitted condition has the same meaning in a premise and a conclusion.
constraintFacts :: Coordinates -> Constraint -> Either String [Fact]
constraintFacts vp con = do
  domain <- concat <$> mapM (constraintFacts vp) (domainConditions con)
  body <- relationFacts vp con
  pure (domain ++ body)

relationFacts :: Coordinates -> Constraint -> Either String [Fact]
relationFacts vp con =
  let pt = pointAt vp
      circ = circleAt vp
      vector a b = minus (pt b) (pt a)
      area a b c = det (pt a) (pt b) (pt c)
      dist a b = polySqDist (pt a) (pt b)
      zeros = Right . map (Fact Equal)
      sides (a,b,c) = [dist a b,dist b c,dist c a]
      tangent op c d =
        let (u,r) = circ c
            (v,s) = circ d
            centers = polySqDist u v
        in Right [Fact Strict centers, Fact Equal (polySub centers (squared (op r s)))]
  in case con of
    _ | pins@(_:_) <- fixedValues con -> zeros [polyLinearConst (vp i) x | (i,x) <- pins]
    CDistEq a b d -> zeros [rationalEquation (dist a b) (square (toRational d))]
    CEqualDist a b c d -> zeros [polySub (dist a b) (dist c d)]
    CRatioEq a b c d k ->
      let r = square (toRational k)
      in zeros [polySub (polyScale (denominator r) (dist a b)) (polyScale (numerator r) (dist c d))]
    CMidpoint m a b ->
      let (x,y) = vector a m
          (u,v) = vector m b
      in zeros [polySub x u,polySub y v]
    CCollinear a b c -> zeros [area a b c]
    CParallel a b c d -> zeros [cross (vector a b) (vector c d)]
    CPerpendicular a b c d -> zeros [dot (vector a b) (vector c d)]
    CConcyclic a b c d -> zeros [polyConcyclic (pt a) (pt b) (pt c) (pt d)]
    COnCircle p c -> let (center,r) = circ c in zeros [polySub (polySqDist (pt p) center) (squared r)]
    CCongruentTri abc def -> zeros (zipWith polySub (sides abc) (sides def))
    CSimilarTri abc def ->
      let pairs xs = zip xs (drop 1 xs)
          sameRatio (x,y) (u,v) = polySub (polyMul x v) (polyMul y u)
      in zeros (zipWith sameRatio (pairs (sides abc)) (pairs (sides def)))
    CTangentExt c d -> tangent polyAdd c d
    CTangentInt c d -> tangent polySub c d
    CTangentLineSigned c a b sense ->
      let (center,r) = circ c
          h = det (pt a) (pt b) center
      in Right [Fact Strict (if sense > 0 then h else polyNeg h),
                Fact Equal (polySub (squared h) (polyMul (squared r) (dist a b)))]
    CEqualExpr a b -> compareExpressions vp Equal a b
    CPositiveArea a b c m -> Right [Fact Strict (area a b c), Fact Weak (polyLinearConst (area a b c) m)]
    CPositiveRadius c m -> Right [Fact Weak (polyLinearConst (snd (circ c)) m)]
    CDistMin a b d -> Right [Fact Weak (rationalEquation (dist a b) (square (toRational d)))]
    Distinct a b -> Right [Fact Strict (dist a b)]
    NonCollinear a b c -> Right [Fact Unequal (area a b c)]
    NonZero expr -> signFacts vp Unequal expr
    Positive expr -> signFacts vp Strict expr
    NonNegative expr -> signFacts vp Weak expr
    CAngleVal {} -> Left "unsupported angle"
    CAngleEq {} -> Left "unsupported angle"
    _ -> regionFacts vp con

regionFacts :: Coordinates -> Constraint -> Either String [Fact]
regionFacts vp con =
  let pt = pointAt vp
      determinant a b c = det (pt a) (pt b) (pt c)
      dist a b = polySqDist (pt a) (pt b)
      edges vs = zip vs (drop 1 vs ++ take 1 vs)
      side orientation margin len2 h =
        Fact Weak (polyMul orientation h) :
        [Fact Weak (polySub (polyScale (denominator m) (squared h)) (polyScale (numerator m) len2))
        | margin > 0, let m = square (toRational margin)]
  in case con of
    CInDisk p c m ->
      let (center,r) = circleAt vp c
          radius = polyLinearConst r m
          n = denominator (toRational m)
      in Right [Fact Weak radius, Fact Weak (polySub (squared radius) (polyScale (n*n) (polySqDist (pt p) center)))]
    COnSegment p a b m ->
      let v = minus (pt b) (pt a)
          within k = polySub (polyScale (denominator q) k) (polyScale (numerator q) (dist a b))
          q = toRational m
          u = dot (minus (pt p) (pt a)) v
      in Right [Fact Equal (determinant a b p), Fact Weak (within u), Fact Weak (within (polySub (dist a b) u))]
    CInTriangle p a b c m | m >= 0 ->
      Right (concat [side (determinant a b c) m (dist u v) (determinant u v p) | (u,v) <- edges [a,b,c]])
    CConvex vs@(a:rest) m | m >= 0 ->
      let orientation = foldr polyAdd polyZero (zipWith (determinant a) rest (drop 1 rest))
          distinct = [Fact Strict (dist p q) | p:ps <- tails vs, q <- ps]
          turns = [side orientation m (polyConst 1) (determinant u v p)
                  | (u,v) <- edges vs, p <- vs, p /= u, p /= v]
      in Right (Fact Unequal orientation : distinct ++ concat turns)
    _ -> Left "unsupported region or margin"
