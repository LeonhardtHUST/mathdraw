-- Exact, bounded algebraic implication. No numerical samples enter a proof.
module MathDraw.Lab.Internal.GeoProof
  ( ProofResult (..), ProofStatus (..), isProved, provePredicate, unproved ) where

import Data.List (intercalate, nub)
import MathDraw.Lab.Internal.GeoAlgebra
import MathDraw.Lab.Internal.GeoModel
import MathDraw.Lab.Internal.Signs
import MathDraw.Lab.Internal.WuProver

data ProofStatus = ProofProved | ProofConditional | ProofUnproved deriving (Show, Eq)

data ProofResult = ProofResult
  { prStatus :: ProofStatus
  , prAssumptions :: [Constraint]
  , prNonDegeneracy :: [String]
  , prCaseSplits :: Int
  , prTriangularSize :: Int
  , prSummary :: String
  } deriving (Show, Eq)

isProved :: ProofResult -> Bool
isProved = (== ProofProved) . prStatus

warning :: String
warning = "MathDraw Lab Prover can not prove it now. "

unproved :: SceneSpec -> String -> ProofResult
unproved sc reason = ProofResult ProofUnproved (ssAssumptions sc) [] 0 0 (warning ++ reason)

-- A rigid change of frame must preserve both the premises and the conclusion.
sceneVarSetup :: SceneSpec -> Constraint -> (VarId -> Poly, VarId -> Int, VarId -> String, String)
sceneVarSetup sc goal =
  let hasFixed = any (not . null . coordinatePins) (goal : sceneConditions sc)
      uncPts   = [slotIndex i | UncPoint (PtVar i) _ <- ssUnconstrained sc]
      uncScs   = [slotIndex i | UncScalar (ScalarVar i) _ <- ssUnconstrained sc]
      zeroVars = case uncPts of
                   (p1 : p2 : _) | not hasFixed -> [p1, p1 + 1, p2 + 1]
                   _                            -> []
      paramVars = concat [[i, i + 1] | i <- uncPts] ++ uncScs
      vPoly i = if i `elem` zeroVars then polyZero else polyVar i
      vRank i = if i `elem` paramVars then 1 else i + 2
      ptNames = concat [[(i, "x_" ++ nm), (i + 1, "y_" ++ nm)] | (nm, PtVar k) <- ssPointNames sc, let i = slotIndex k]
      cNames  = concat [[(i, "x_" ++ nm), (i + 1, "y_" ++ nm), (i + 2, "r_" ++ nm)] | (nm, CircVar k) <- ssCircleNames sc, let i = slotIndex k]
      allNames = ptNames ++ cNames
      vName i = maybe ("v" ++ show i) id (lookup i allNames)
      frame = if null zeroVars then "" else
        "In the coordinate frame with " ++ intercalate " = " (map vName zeroVars) ++ " = 0. "
  in (vPoly, vRank, vName, frame)

data Context = Context
  { facts :: [Fact]
  , triangular :: [(VarId,Poly)]
  , signs :: Signs
  }

prepare :: (VarId -> Int) -> [Fact] -> Either EliminationError Context
prepare rank premises = do
  let equations = [p | Fact Equal p <- premises]
  tri <- wuTriangulate termBudget rank (nonzeroVariables premises) equations
  knowledge <- analyze tri premises
  pure (Context premises tri knowledge)

-- A pseudo-reduction to zero proves the implication where its multipliers
-- are nonzero. Each missing locus is checked with the original hypotheses.
obligations :: Context -> Fact -> Either String [Poly]
obligations ctx goal@(Fact relation p)
  | relation /= Equal =
      if entails (signs ctx) goal then Right [] else Left "unresolved sign or domain condition"
  | otherwise = case wuReduceBounded termBudget (triangular ctx) p of
      Nothing -> Left "pseudo-reduction budget exceeded"
      Just (r,initials)
        | entails (signs ctx) (Fact Equal r) -> Right initials
        | otherwise -> Left "nonzero exact remainder"

data Coverage = Coverage [Poly] Int

cover :: (VarId -> Int) -> [Fact] -> Int -> Context -> Either String Coverage
cover rank goals fuel ctx = do
  multipliers <- nub . map polyPrimitive . concat <$> mapM (obligations ctx) goals
  let unresolved = filter (not . entails (signs ctx) . Fact Unequal) multipliers
      share = fuel `div` max 1 (length unresolved)
  cases <- mapM (zeroCase share) unresolved
  pure (Coverage (concat [ps | Coverage ps _ <- cases]) (sum [n | Coverage _ n <- cases]))
  where
    zeroCase share p
      | entails (signs ctx) (Fact Equal p) = Left "vanishing multiplier"
      | share <= 0 = Right (Coverage [p] 0)
      | otherwise = case prepare rank (Fact Equal p : facts ctx) of
          Left Inconsistent -> Right (Coverage [] 1)
          Left (Exhausted _) -> Right (Coverage [p] 1)
          Right special -> Right (joinCase p (cover rank goals (share-1) special))
    joinCase _ (Right (Coverage [] n)) = Coverage [] (1+n)
    joinCase p (Right (Coverage _ n)) = Coverage [p] (1+n)
    joinCase p (Left _) = Coverage [p] 1

provePredicate :: SceneSpec -> Constraint -> ProofResult
provePredicate sc goal =
  let (vp,rank,vName,frame) = sceneVarSetup sc goal
      prepared = do
        validateScene sc
        let radii = [Fact Weak (vp (i+2)) | Declaration i Circle _ _ _ <- ssScope sc]
        premises <- concat <$> mapM (constraintFacts vp) (sceneConditions sc)
        case prepare rank (nub (radii ++ premises)) of
          Left Inconsistent -> Left "inconsistent hypotheses"
          Left (Exhausted region) -> Left (region ++ " budget exceeded")
          Right ctx -> Right ctx
      prove = do
        validateConstraint (ssScope sc) goal
        ctx <- prepared
        goals <- constraintFacts vp goal
        Coverage pending splits <- cover rank goals termBudget ctx
        let conditions = [formatPoly vName p ++ " /= 0" | p <- pending]
            result status = ProofResult status (ssAssumptions sc) conditions splits (length (triangular ctx))
        pure $ case conditions of
          [] -> result ProofProved "QED (exact polynomial implication)"
          _ -> result ProofConditional
                 (warning ++ "Conditional implication only. " ++ frame ++ "Requires " ++ intercalate ", " conditions)
  in either (unproved sc) id prove
