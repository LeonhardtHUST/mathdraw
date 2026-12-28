-- Pure-Haskell Wu's Method (Ritt-Wu Characteristic Set) automated theorem prover
-- over exact integer-primitive multivariate polynomials Z[u_1..u_d, x_1..x_m].
-- Zero external dependencies: uses sparse sorted monomials, divide-and-conquer
-- multiplication, exact pseudo-division, and a hard term-count budget to prevent swell.
module MathDraw.Lab.Internal.WuProver
  ( VarId
  , Mono
  , Poly
  , polyZero
  , polyConst
  , polyVar
  , polyIsZero
  , polyIsConstant
  , polyNumTerms
  , polyAdd
  , polySub
  , polyNeg
  , polyMul
  , polyScale
  , polyPrimitive
  , polyPremBounded
  , wuTriangulate
  , wuReduceBounded
  , formatPoly
  ) where

import Data.List (intercalate, minimumBy)
import Data.Ord (comparing)

type VarId = Int
type Exponent = Integer

-- Monomial: strictly ascending list of (VarId, positive exponent).
newtype Mono = Mono [(VarId, Exponent)] deriving (Eq, Show)

-- True lexicographic monomial order (compatible with multiplication: m1 < m2 => m*m1 < m*m2).
instance Ord Mono where
  compare (Mono a) (Mono b) = go a b
    where
      go [] [] = EQ
      go [] _  = LT
      go _  [] = GT
      go ((v1, e1) : xt) ((v2, e2) : yt)
        | v1 < v2   = GT
        | v1 > v2   = LT
        | e1 /= e2  = compare e1 e2
        | otherwise = go xt yt

-- Sparse polynomial: strictly ascending by Mono, all coefficients nonzero.
newtype Poly = Poly [(Mono, Integer)] deriving (Eq, Show)

monoOne :: Mono
monoOne = Mono []

monoVar :: VarId -> Exponent -> Mono
monoVar v e
  | e <= 0    = monoOne
  | otherwise = Mono [(v, e)]

monoMul :: Mono -> Mono -> Mono
monoMul (Mono a) (Mono b) = Mono (go a b)
  where
    go [] ys = ys
    go xs [] = xs
    go xs@((v1, e1) : xt) ys@((v2, e2) : yt)
      | v1 < v2   = (v1, e1) : go xt ys
      | v1 > v2   = (v2, e2) : go xs yt
      | otherwise = (v1, e1 + e2) : go xt yt

monoDeg :: VarId -> Mono -> Exponent
monoDeg v (Mono xs) = maybe 0 id (lookup v xs)

monoDropVar :: VarId -> Mono -> Mono
monoDropVar v (Mono xs) = Mono (filter ((/= v) . fst) xs)

monoVars :: Mono -> [VarId]
monoVars (Mono xs) = map fst xs

-- ============================================================================
-- Sparse Multivariate Polynomial Arithmetic
-- ============================================================================

polyZero :: Poly
polyZero = Poly []

polyConst :: Integer -> Poly
polyConst 0 = polyZero
polyConst c = Poly [(monoOne, c)]

polyVar :: VarId -> Poly
polyVar v = Poly [(monoVar v 1, 1)]

polyIsZero :: Poly -> Bool
polyIsZero (Poly ts) = null ts

polyIsConstant :: Poly -> Bool
polyIsConstant (Poly ts) = all ((== monoOne) . fst) ts

polyNumTerms :: Poly -> Int
polyNumTerms (Poly ts) = length ts

polyNeg :: Poly -> Poly
polyNeg (Poly ts) = Poly [(m, -c) | (m, c) <- ts]

polyScale :: Integer -> Poly -> Poly
polyScale 0 _         = polyZero
polyScale k (Poly ts) = Poly [(m, k * c) | (m, c) <- ts]

polyAdd :: Poly -> Poly -> Poly
polyAdd (Poly a) (Poly b) = Poly (merge a b)
  where
    merge [] ys = ys
    merge xs [] = xs
    merge xs@((m1, c1) : xt) ys@((m2, c2) : yt)
      | m1 < m2   = (m1, c1) : merge xt ys
      | m1 > m2   = (m2, c2) : merge xs yt
      | otherwise =
          let s = c1 + c2
          in if s == 0 then merge xt yt else (m1, s) : merge xt yt

polySub :: Poly -> Poly -> Poly
polySub a b = polyAdd a (polyNeg b)

polyMulTerm :: (Mono, Integer) -> Poly -> Poly
polyMulTerm (_, 0) _ = polyZero
polyMulTerm (m1, c1) (Poly ts) = Poly [(monoMul m1 m2, c1 * c2) | (m2, c2) <- ts]

-- Balanced pairwise merge for O(N log N) sparse multiplication.
polySumList :: [Poly] -> Poly
polySumList []  = polyZero
polySumList [p] = p
polySumList ps  = polySumList (pairUp ps)
  where
    pairUp []           = []
    pairUp [x]          = [x]
    pairUp (x : y : zs) = let s = polyAdd x y in s : pairUp zs

polyMul :: Poly -> Poly -> Poly
polyMul (Poly []) _ = polyZero
polyMul _ (Poly []) = polyZero
polyMul p@(Poly ts1) q@(Poly ts2)
  | length ts1 > length ts2 = polyMul q p
  | otherwise               = polySumList [polyMulTerm t q | t <- ts1]

-- Divide out integer content (GCD of all coefficients) and normalize sign.
polyPrimitive :: Poly -> Poly
polyPrimitive (Poly []) = polyZero
polyPrimitive (Poly ts) =
  let g = foldl1 gcd (map (abs . snd) ts)
      sgn = if snd (last ts) < 0 then (-1) else 1
      d = g * sgn
  in Poly [(m, c `div` d) | (m, c) <- ts]

-- ============================================================================
-- Variable Class, Degree, Initial & Bounded Exact Pseudo-Division
-- ============================================================================

polyClass :: (VarId -> Int) -> Poly -> Maybe (Int, VarId)
polyClass rankFn (Poly ts) =
  let vs = [(rankFn v, v) | (m, _) <- ts, v <- monoVars m, rankFn v > 0]
  in if null vs then Nothing else Just (maximum vs)

polyDeg :: VarId -> Poly -> Exponent
polyDeg v (Poly ts) = foldl (\acc (m, _) -> max acc (monoDeg v m)) 0 ts

polyInitial :: VarId -> Poly -> Poly
polyInitial v p@(Poly ts) =
  let d = polyDeg v p
  in if d <= 0
       then p
       else Poly [(monoDropVar v m, c) | (m, c) <- ts, monoDeg v m == d]

-- Exact pseudo-remainder prem(a, b, v) with a hard term-count limit.
-- Returns Nothing if intermediate polynomial exceeds maxTerms.
polyPremBounded :: Int -> VarId -> Poly -> Poly -> Maybe (Poly, [Poly])
polyPremBounded maxTerms v a0 b0 =
  if db <= 0 || polyIsZero a0
    then Just (a0, [])
    else go a0 False
  where
    db = polyDeg v b0
    ib = polyInitial v b0
    go a used
      | polyIsZero a = Just (polyZero, [ib | used])
      | polyNumTerms a > maxTerms = Nothing
      | da < db = Just (polyPrimitive a, [ib | used])
      | tooLarge ib a || tooLarge ca b0 = Nothing
      | otherwise =
          let shift = Poly [(monoVar v (da - db), 1)]
              term = polyMul (polyMul ca shift) b0
              reduced = polySub (polyMul ib a) term
          in go (polyPrimitive reduced) True
      where
        da = polyDeg v a
        ca = polyInitial v a
    tooLarge p q = polyNumTerms p * polyNumTerms q > maxTerms * 6

-- Each replacement is a polynomial consequence of the original hypotheses.
-- Only multipliers used when reducing the goal require nonzero evidence.
wuTriangulate :: Int -> (VarId -> Int) -> [Poly] -> Either String [(VarId, Poly)]
wuTriangulate budget rankFn raw = go budget (nonzero (map polyPrimitive raw)) []
  where
    nonzero = filter (not . polyIsZero)
    go _ [] acc = Right (reverse acc)
    go remaining pool acc
      | any polyIsConstant pool = Left "inconsistent polynomial hypotheses"
      | remaining <= 0 || sum (map polyNumTerms pool) > budget = Left "triangulation budget exceeded"
      | otherwise =
          let classed = [(cls, p) | p <- pool, Just cls <- [polyClass rankFn p]]
          in case classed of
            [] -> Left "unclassified hypothesis"
            _ -> eliminate remaining classed acc
    eliminate remaining classed acc =
      let top@(_,v) = maximum (map fst classed)
          atTop = [p | (c,p) <- classed, c == top]
          below = [p | (c,p) <- classed, c /= top]
          pivot = minimumBy (comparing (\p -> (polyDeg v p, polyNumTerms p))) atTop
          others = removeFirst pivot atTop
      in case mapM (\q -> polyPremBounded budget v q pivot) others of
        Nothing -> Left "pseudo-division budget exceeded"
        Just reduced -> case nonzero (map fst reduced) of
          [] -> go (remaining-1) below ((v,pivot):acc)
          rest -> go (remaining-1) (pivot:rest ++ below) acc

removeFirst :: Eq a => a -> [a] -> [a]
removeFirst _ [] = []
removeFirst x (y : ys)
  | x == y    = ys
  | otherwise = y : removeFirst x ys

wuReduceBounded :: Int -> [(VarId, Poly)] -> Poly -> Maybe (Poly, [Poly])
wuReduceBounded maxTerms triSet g0 = go triSet (polyPrimitive g0) []
  where
    go [] g inits = Just (g, inits)
    go ((v, p) : rest) g inits
      | polyIsZero g = Just (polyZero, inits)
      | polyDeg v g < polyDeg v p = go rest g inits
      | otherwise =
          case polyPremBounded maxTerms v g p of
            Nothing        -> Nothing
            Just (g', newI) -> go rest g' (inits ++ newI)

-- ============================================================================
-- Human-Readable Formatting (for Non-Degeneracy Conditions)
-- ============================================================================

formatPoly :: (VarId -> String) -> Poly -> String
formatPoly _ (Poly []) = "0"
formatPoly varName (Poly ts) =
  let fmtMono (Mono []) = ""
      fmtMono (Mono vs) = intercalate "*" [if e == 1 then varName v else varName v ++ "^" ++ show e | (v, e) <- vs]
      fmtTerm (m, c) =
        let ms = fmtMono m
        in if null ms
             then show c
             else case c of
                    1    -> ms
                    (-1) -> "-" ++ ms
                    _    -> show c ++ "*" ++ ms
  in intercalate " + " (map fmtTerm ts)
