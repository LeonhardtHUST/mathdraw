-- Exact linear consequences of polynomial relations over the reals.
module MathDraw.Lab.Internal.Signs
  ( Signs, analyze, entails, nonzeroVariables ) where

import Data.List (minimumBy, nub, partition, tails)
import Data.Ord (comparing)
import MathDraw.Lab.Internal.GeoAlgebra
import MathDraw.Lab.Internal.WuProver

-- A bound is p > 0 when strict, p >= 0 otherwise. Treating different
-- monomials as independent can lose implications but cannot invent one.
data Bound = Bound Bool Poly deriving (Eq, Show)
data Signs = Signs
  { nzVars :: [VarId]
  , nzPolys :: [Poly]
  , inequalities :: [Bound]
  , products :: [Bound]
  , substitutions :: [(VarId, Poly)]
  }

nonzeroPolys :: [Fact] -> [Poly]
nonzeroPolys facts = nub [polyPrimitive p | Fact rel p <- facts, rel == Strict || rel == Unequal]

nonzeroVariables :: [Fact] -> [VarId]
nonzeroVariables facts = nub [v | p <- nonzeroPolys facts, [(m,_)] <- [polyTerms p], v <- monoVars m]

knownNonzero :: Signs -> Poly -> Bool
knownNonzero signs p =
  case polyTerms p of
    [] -> False
    [(m,_)] -> all (`elem` nzVars signs) (monoVars m)
    _ -> polyPrimitive p `elem` nzPolys signs

bounds :: Fact -> [Bound]
bounds (Fact relation p) = case relation of
  Equal -> [Bound False p, Bound False (polyNeg p)]
  Unequal -> []
  Strict -> [Bound True p]
  Weak -> [Bound False p]

-- Multiply certified bounds pairwise. A strict product needs two strict
-- factors. Limit total work before materializing any expanded polynomial.
productBounds :: [Fact] -> [Bound]
productBounds facts =
  let factors = nub [Bound (rel == Strict) (polyNormal p)
                    | Fact rel p <- facts, rel == Strict || rel == Weak, not (polyIsConstant p)]
      cost = sum [polyNumTerms p | Bound _ p <- factors]
  in if cost * cost > termBudget then [] else
       [Bound (s && t) (polyMul p q) | Bound s p:rest <- tails factors, Bound t q <- rest]

-- The sign of an inequality is preserved when the multiplier is a
-- positive constant. Arbitrary pseudo-division is valid only for equations.
specialize :: [(VarId, Poly)] -> Fact -> Either EliminationError Fact
specialize pivots (Fact rel p) = case wuReduceBounded termBudget pivots p of
  Nothing -> Left (Exhausted "inequality reduction")
  Just (r,_) -> Right (Fact rel r)

analyze :: [(VarId, Poly)] -> [Fact] -> Either EliminationError Signs
analyze tri facts = do
  let pivots = [(v,if polyValue (const 0) k < 0 then polyNeg p else p)
               | (v,p) <- tri, let k = polyInitial v p, polyIsConstant k]
  reduced <- mapM (specialize pivots) facts
  let allFacts = facts ++ reduced
      nz = nonzeroPolys allFacts
      signs = Signs (nonzeroVariables allFacts) nz (concatMap bounds allFacts) (productBounds allFacts) pivots
  if any polyIsZero nz || contradicts signs []
    then Left Inconsistent
    else Right signs

entails :: Signs -> Fact -> Bool
entails signs goal = case specialize (substitutions signs) goal of
  Left _ -> False
  Right reduced -> implied signs reduced || (reduced /= goal && implied signs goal)

implied :: Signs -> Fact -> Bool
implied signs (Fact relation p) = case relation of
  Equal -> polyIsZero p || (weak p && weak (polyNeg p))
  Unequal -> knownNonzero signs p || contradicts signs (bounds (Fact Equal p))
  Strict -> contradicts signs [Bound False (polyNeg p)]
  Weak -> weak p
  where weak q = contradicts signs [Bound True (polyNeg q)]

-- Fourier-Motzkin elimination uses only positive integer multipliers.
-- Each derived strict bound requires at least one strict parent or a
-- separate proof of non-vanishing. A budget stop yields no inference.
contradicts :: Signs -> [Bound] -> Bool
contradicts signs extra =
  let base = inequalities signs ++ extra
      monomials = nub [m | Bound _ p <- base, (m,_) <- polyTerms p]
      relevant (Bound _ p) = all (\(m,_) -> m `elem` monomials) (polyTerms p)
      rows = base ++ filter relevant (products signs)
      powers = nub [m | Bound _ p <- rows, (m,_) <- polyTerms p, monoEven m, not (null (monoVars m))]
  in eliminate termBudget (rows ++ [Bound False (polyMonomial m) | m <- powers])
  where
    normalize (Bound strict p) = Bound (strict || knownNonzero signs p) (polyNormal p)
    impossible (Bound strict p) = let c = polyValue (const 0) p in c < 0 || (strict && c == 0)
    constant (Bound _ p) = polyIsConstant p
    eliminate remaining rows =
      let (fixed,active) = partition constant (nub (map normalize rows))
      in any impossible fixed || step remaining active
    step _ [] = False
    step remaining active
      | cost > remaining = False
      | otherwise =
          let ms = nub [m | Bound _ p <- active, (m,_) <- polyTerms p, not (null (monoVars m))]
              (pos,neg,rest) = minimumBy (comparing pairs) (map (split active) ms)
              combinations = [cancel a b | a <- pos, b <- neg]
          in pairs (pos,neg,rest) <= remaining && eliminate (remaining-cost) (rest ++ combinations)
      where cost = sum [polyNumTerms p | Bound _ p <- active]
    pairs (pos,neg,_) = length pos * length neg
    split active m =
      let coeff (Bound _ p) = maybe 0 id (lookup m (polyTerms p))
          (used,rest) = partition ((/=0) . coeff) active
          (pos,neg) = partition ((>0) . fst) [(coeff b,b) | b <- used]
      in (pos,neg,rest)
    cancel (a,Bound s p) (b,Bound t q) =
      Bound (s || t) (polyAdd (polyScale (-b) p) (polyScale a q))
