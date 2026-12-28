-- Exact, bounded algebraic implication. No numerical samples enter a proof.
module MathDraw.Lab.Internal.GeoProof
  ( ProofResult (..), isProved, provePredicate, unproved ) where

import Data.List (intercalate, nub)
import Data.Ratio (denominator, numerator)
import MathDraw.Lab.Internal.GeoModel
import MathDraw.Lab.Internal.WuProver

data ProofResult
  = ProofProved { prTriangularSize :: Int, prSummary :: String }
  | ProofConditional { prTriangularSize :: Int, prNonDegeneracy :: [String], prSummary :: String }
  | ProofUnproved { prSummary :: String }
  deriving (Show, Eq)

isProved :: ProofResult -> Bool
isProved ProofProved {} = True
isProved _ = False

warning :: String
warning = "MathDraw Lab Prover can not prove it now. "

unproved :: String -> ProofResult
unproved reason = ProofUnproved (warning ++ reason)

wuTermBudget :: Int
wuTermBudget = 2500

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

-- Build a variable-to-polynomial map applying WLOG Euclidean gauge (A=(0,0), yB=0)
-- whenever the scene has >= 2 unconstrained points and no fixed-coordinate pins.
sceneVarSetup :: SceneSpec -> (VarId -> Poly, VarId -> Int, VarId -> String, String)
sceneVarSetup sc =
  let hasFixed = any isFixedCoord (ssConstraints sc)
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
  where
    isFixedCoord (CFixPoint {})        = True
    isFixedCoord (CFixCircle {})       = True
    isFixedCoord (CFixCircleCenter {}) = True
    isFixedCoord _                     = False

constraintToPolys :: (VarId -> Poly) -> Constraint -> [Poly]
constraintToPolys vp con =
  let pt (PtVar k) = let i = slotIndex k in (vp i, vp (i + 1))
      ci (CircVar k) = let i = slotIndex k in (vp i, vp (i + 1), vp (i + 2))
  in case con of
    CFixPoint pv (tx, ty)        -> let (x, y) = pt pv in [polyLinearConst x tx, polyLinearConst y ty]
    CFixCircle cv (tx, ty) tr    -> let (cx, cy, r) = ci cv in [polyLinearConst cx tx, polyLinearConst cy ty, polyLinearConst r tr]
    CFixCircleCenter cv (tx, ty) -> let (cx, cy, _) = ci cv in [polyLinearConst cx tx, polyLinearConst cy ty]
    CFixScalar (ScalarVar i) tv  -> [polyLinearConst (vp (slotIndex i)) tv]
    CDistEq a b d                -> [rationalEquation (polySqDist (pt a) (pt b)) (square (toRational d))]
    CEqualDist a b c d           -> [polySub (polySqDist (pt a) (pt b)) (polySqDist (pt c) (pt d))]
    CRatioEq a b c d k           ->
      let r = square (toRational k)
      in [polySub (polyScale (denominator r) (polySqDist (pt a) (pt b)))
                  (polyScale (numerator r)   (polySqDist (pt c) (pt d)))]
    CMidpoint m a b ->
      let (xm, ym) = pt m; (xa, ya) = pt a; (xb, yb) = pt b
      in [polySub (polyScale 2 xm) (polyAdd xa xb), polySub (polyScale 2 ym) (polyAdd ya yb)]
    CCollinear a b c ->
      let (x1, y1) = pt a; (x2, y2) = pt b; (x3, y3) = pt c
      in [polySub (polyMul (polySub x2 x1) (polySub y3 y1)) (polyMul (polySub y2 y1) (polySub x3 x1))]
    CParallel a b c d ->
      let (x1, y1) = pt a; (x2, y2) = pt b; (x3, y3) = pt c; (x4, y4) = pt d
      in [polySub (polyMul (polySub x2 x1) (polySub y4 y3)) (polyMul (polySub y2 y1) (polySub x4 x3))]
    CPerpendicular a b c d ->
      let (x1, y1) = pt a; (x2, y2) = pt b; (x3, y3) = pt c; (x4, y4) = pt d
      in [polyAdd (polyMul (polySub x2 x1) (polySub x4 x3)) (polyMul (polySub y2 y1) (polySub y4 y3))]
    CConcyclic a b c d -> [polyConcyclic (pt a) (pt b) (pt c) (pt d)]
    COnCircle p c ->
      let (cx, cy, r) = ci c
      in [polySub (polySqDist (pt p) (cx, cy)) (polyMul r r)]
    CCongruentTri (a1, b1, c1) (a2, b2, c2) ->
      [ polySub (polySqDist (pt a1) (pt b1)) (polySqDist (pt a2) (pt b2))
      , polySub (polySqDist (pt b1) (pt c1)) (polySqDist (pt b2) (pt c2))
      , polySub (polySqDist (pt c1) (pt a1)) (polySqDist (pt c2) (pt a2)) ]
    CSimilarTri (a1, b1, c1) (a2, b2, c2) ->
      [ polySub (polyMul (polySqDist (pt a1) (pt b1)) (polySqDist (pt b2) (pt c2)))
                (polyMul (polySqDist (pt b1) (pt c1)) (polySqDist (pt a2) (pt b2)))
      , polySub (polyMul (polySqDist (pt b1) (pt c1)) (polySqDist (pt c2) (pt a2)))
                (polyMul (polySqDist (pt c1) (pt a1)) (polySqDist (pt b2) (pt c2))) ]
    _ -> []

-- A polynomial numerator over a positive integer denominator.
type Fraction = (Poly, Integer)

expression :: (VarId -> Poly) -> GeoExpr -> Either String Fraction
expression vp expr =
  let binary op a b = do
        (x,m) <- expression vp a
        (y,n) <- expression vp b
        op x m y n
      add op x m y n = limited (op (polyScale n x) (polyScale m y)) (m*n)
      multiply x m y n
        | polyNumTerms x * polyNumTerms y > wuTermBudget = Left "expression budget exceeded"
        | otherwise = limited (polyMul x y) (m*n)
      limited x m | polyNumTerms x <= wuTermBudget = Right (x,m)
                  | otherwise = Left "expression budget exceeded"
  in case expr of
    ExprConst c -> let r = toRational c in Right (polyConst (numerator r),denominator r)
    ExprScalar (ScalarVar k) -> Right (vp (slotIndex k),1)
    ExprRadius (CircVar k) -> Right (vp (slotIndex k + 2),1)
    ExprAdd a b -> binary (add polyAdd) a b
    ExprSub a b -> binary (add polySub) a b
    ExprMul a b -> binary multiply a b
    ExprDiv a (ExprConst b) | b /= 0 -> do
      (x,m) <- expression vp a
      let q = recip (toRational b)
      limited (polyScale (numerator q) x) (denominator q*m)
    _ -> Left "unsupported or undefined expression"

expressionEquation :: (VarId -> Poly) -> GeoExpr -> GeoExpr -> Either String Poly
expressionEquation vp a b = case (a,b) of
  (ExprDist u v,ExprDist p q) -> Right (polySub (dist u v) (dist p q))
  (ExprDist u v,rhs) -> squared u v rhs
  (lhs,ExprDist u v) -> squared u v lhs
  _ -> fst <$> expression vp (ExprSub a b)
  where
    xy (PtVar k) = (vp (slotIndex k),vp (slotIndex k+1))
    dist u v = polySqDist (xy u) (xy v)
    squared u v rhs = do
      (x,m) <- expression vp (ExprMul rhs rhs)
      pure (polySub (polyScale m (dist u v)) x)

-- Dropping a domain inequality proves a stronger polynomial implication.
-- Missing equations, on the other hand, must be reported to the caller.
hypothesis :: (VarId -> Poly) -> Constraint -> Either String [Poly]
hypothesis vp con = case con of
  CEqualExpr a b -> (:[]) <$> expressionEquation vp a b
  CPositiveArea {} -> Right []
  CPositiveRadius {} -> Right []
  CDistMin {} -> Right []
  CInDisk {} -> Right []
  CInTriangle {} -> Right []
  CConvex {} -> Right []
  _ -> case constraintToPolys vp con of
    [] -> Left "unsupported hypothesis"
    polys -> Right polys

type Triangular = [(VarId,Poly)]

reduce :: Triangular -> Poly -> Either String (Poly,[Poly])
reduce tri p = case wuReduceBounded wuTermBudget tri p of
  Nothing -> Left "pseudo-reduction budget exceeded"
  Just result -> Right result

-- A vanishing determinant alone also admits collinear and repeated points.
domainConditions :: (VarId -> Poly) -> GeoPredicate -> [Poly]
domainConditions vp (PredConcyclic a b c d) =
  let xy (PtVar key) = (vp (slotIndex key),vp (slotIndex key+1))
  in constraintToPolys vp (CCollinear a b c) ++ [polySqDist (xy d) (xy p) | p <- [a,b,c]]
domainConditions _ _ = []

-- A constant nonzero remainder certifies non-vanishing without additional
-- assumptions: each reduction multiplies the input and subtracts equations.
condition :: Triangular -> Poly -> Either String [Poly]
condition tri p = do
  (r,_) <- reduce tri p
  if polyIsZero r then Left "degenerate hypothesis" else pure [p | not (polyIsConstant r)]

proveGoal :: String -> (VarId -> Poly) -> (VarId -> String) -> Triangular -> GeoPredicate -> Either String ProofResult
proveGoal frame vp vName tri pr = do
  let goals = constraintToPolys vp (predicateToConstraint pr)
  if null goals then Left "unsupported predicate" else pure ()
  results <- mapM (reduce tri) goals
  if all (polyIsZero . fst) results then pure () else Left "nonzero exact remainder"
  let required = nub (map polyPrimitive (domainConditions vp pr ++ concatMap snd results))
  pending <- concat <$> mapM (condition tri) required
  let conditions = [formatPoly vName p ++ " /= 0" | p <- pending]
  pure $ case conditions of
    [] -> ProofProved (length tri) "QED (exact polynomial implication)"
    _ -> ProofConditional (length tri) conditions
           (warning ++ "Conditional implication only. " ++ frame ++ "Requires " ++ intercalate ", " conditions)

provePredicate :: SceneSpec -> GeoPredicate -> ProofResult
provePredicate sc =
  let (vp,rank,vName,frame) = sceneVarSetup sc
      prepared = do
        validateScene sc
        hyps <- concat <$> mapM (hypothesis vp) (ssConstraints sc)
        wuTriangulate wuTermBudget rank hyps
      prove pr = do
        validateConstraint (ssScope sc) (predicateToConstraint pr)
        tri <- prepared
        proveGoal frame vp vName tri pr
  in either unproved id . prove
