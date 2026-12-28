-- Declarative 2D geometric constraint solver and conjecture finder
-- (inspired by Wolfram GeometricScene, RandomInstance, GeometricSolveValues,
-- GeometricTest, and FindGeometricConjectures).
module MathDraw.Lab.GeometricScene
  ( -- * Scene Variables, Steps & Specification
    PtVar
  , CircVar
  , ScalarVar
  , GeoExpr (..)
  , Constraint (..)
  , GeometricStep (..)
  , SceneSpec
  , GeometricScene
  , emptyScene
  , addFreePoint
  , addFreePointNamed
  , addFixedPoint
  , addFixedPointNamed
  , addUnconstrainedPoint
  , addFreeCircle
  , addFreeCircleNamed
  , addFixedCircle
  , addFreeScalar
  , addUnconstrainedScalar
  , addConstraint
  , addConstraints
  , assuming
  , addStep
  , sceneSteps
  , scenePointNames
  , sceneCircleNames
    -- * Solving & RandomInstance Sampling
  , SolveConfig (..)
  , defaultSolveConfig
  , SolvedScene, srValues, srMaxResidual, srIterations, srRestartUsed
  , solveScene
  , randomInstance
  , randomInstances
  , solvedPoint
  , solvedCircle
  , solvedScalar
    -- * GeometricSolveValues
  , geometricSolveValue
  , geometricSolveValues
    -- * GeometricTest
  , TestOutcome (..)
  , geometricTest
    -- * FindGeometricConjectures
  , ConjectureKind (..)
  , Conjecture (..)
  , findGeometricConjectures
  , formatConjecture
    -- * Wu's Method Algebraic Prover (Discover -> Prove Closed Loop)
  , ProofStatus (..)
  , ProofResult
  , prStatus
  , prAssumptions
  , prNonDegeneracy
  , prCaseSplits
  , prTriangularSize
  , prSummary
  , ProvedConjecture (..)
  , isProved
  , provePredicate
  , proveConjecture
  , findAndProveConjectures
    -- * Famous Theorem Scene Entities
  , sceneMalfatti
  , sceneVarignon
  , sceneEulerLine
  , sceneSimsonLine
  ) where

import Data.Array (Array, (!), (//), elems, listArray)
import Data.List (nub, sortOn)
import qualified MathDraw.Core as C
import MathDraw.Lab.Internal.GeoAlgebra (constraintFacts, holdsAt)
import MathDraw.Lab.Internal.GeoModel
import MathDraw.Lab.Internal.WuProver (polyVar)
import MathDraw.Lab.Internal.GeoSolver
import MathDraw.Lab.Internal.Numeric (finite)
import MathDraw.Lab.Internal.GeoProof

-- ============================================================================
-- Dual-Number Expression & Constraint Evaluation
-- ============================================================================

type Values = Array Int Dual

vector :: [a] -> Array Int a
vector xs = listArray (0,length xs-1) xs

getPt :: Array Int a -> PtVar -> (a,a)
getPt xs (PtVar k) = let i = slotIndex k in (xs ! i, xs ! (i+1))

getCirc :: Array Int a -> CircVar -> (a,a,a)
getCirc xs (CircVar k) = let i = slotIndex k in (xs ! i, xs ! (i+1), xs ! (i+2))

getScalar :: Array Int a -> ScalarVar -> a
getScalar xs (ScalarVar k) = xs ! slotIndex k

distDual :: Values -> PtVar -> PtVar -> Dual
distDual xs p1 p2 =
  let (x1, y1) = getPt xs p1
      (x2, y2) = getPt xs p2
  in dHypot (x2 - x1) (y2 - y1)

cosAngleDual :: Values -> PtVar -> PtVar -> PtVar -> Dual
cosAngleDual xs pA pV pB =
  let (xa, ya) = getPt xs pA
      (xv, yv) = getPt xs pV
      (xb, yb) = getPt xs pB
      ux = xa - xv; uy = ya - yv
      vx = xb - xv; vy = yb - yv
  in (ux * vx + uy * vy) / (dHypot ux uy * dHypot vx vy)

dAcos :: Dual -> Dual
dAcos v@(Dual a da)
  | not (finite a && finite da) = v
  | abs a >= 1 = dConst (acos (signum a))
  | otherwise = Dual (acos a) (-da / sqrt (1 - a*a))

evalExprDual :: Values -> GeoExpr -> Dual
evalExprDual xs expr = case expr of
  ExprConst v       -> dConst v
  ExprScalar sv     -> getScalar xs sv
  ExprDist a b      -> distDual xs a b
  ExprAngle a v b   -> dAcos (cosAngleDual xs a v b)
  ExprArea a b c    ->
    let (x1, y1) = getPt xs a; (x2, y2) = getPt xs b; (x3, y3) = getPt xs c
    in dConst 0.5 * abs ((x2 - x1) * (y3 - y1) - (y2 - y1) * (x3 - x1))
  ExprRadius cv     -> let (_, _, r) = getCirc xs cv in r
  ExprAdd e1 e2     -> evalExprDual xs e1 + evalExprDual xs e2
  ExprSub e1 e2     -> evalExprDual xs e1 - evalExprDual xs e2
  ExprMul e1 e2     -> evalExprDual xs e1 * evalExprDual xs e2
  ExprDiv e1 e2     -> evalExprDual xs e1 / evalExprDual xs e2

-- The determinant and the squared mean of the squared distances are
-- homogeneous of degree four. Rescale before forming either product.
concyclicResidual :: Values -> PtVar -> PtVar -> PtVar -> PtVar -> Dual
concyclicResidual xs p1 p2 p3 p4 =
  let (x1, y1) = getPt xs p1; (x2, y2) = getPt xs p2
      (x3, y3) = getPt xs p3; (x4, y4) = getPt xs p4
      extent = dConst (normInf [v | Dual v _ <- [x2-x1,y2-y1,x3-x1,y3-y1,x4-x1,y4-y1]])
      row x y = let u = (x-x1)/extent; v = (y-y1)/extent in (u,v,u*u+v*v)
      (ax,ay,asq) = row x2 y2
      (bx,by,bsq) = row x3 y3
      (cx,cy,csq) = row x4 y4
      det = ax * (by * csq - bsq * cy)
          - ay * (bx * csq - bsq * cx)
          + asq * (bx * cy - by * cx)
      scale = (asq + bsq + csq) / 3
  in det / (scale * scale)

evalConstraint :: Values -> Constraint -> [Dual]
evalConstraint xs con = case con of
  CFixPoint pv (tx, ty)         -> let (x, y) = getPt xs pv in [x - dConst tx, y - dConst ty]
  CFixCircle cv (tx, ty) tr     -> let (cx, cy, r) = getCirc xs cv in [cx - dConst tx, cy - dConst ty, r - dConst tr]
  CFixCircleCenter cv (tx, ty)  -> let (cx, cy, _) = getCirc xs cv in [cx - dConst tx, cy - dConst ty]
  CFixScalar sv tv              -> [getScalar xs sv - dConst tv]
  CDistEq p1 p2 target          -> [distDual xs p1 p2 - dConst target]
  CEqualDist p1 p2 p3 p4        -> [distDual xs p1 p2 - distDual xs p3 p4]
  CRatioEq p1 p2 p3 p4 k        -> [distDual xs p1 p2 - dConst k * distDual xs p3 p4]
  CMidpoint m a b               ->
    let (xm, ym) = getPt xs m; (xa, ya) = getPt xs a; (xb, yb) = getPt xs b
    in [xm - dConst 0.5 * (xa + xb), ym - dConst 0.5 * (ya + yb)]
  CCollinear p1 p2 p3           ->
    let (x1, y1) = getPt xs p1; (x2, y2) = getPt xs p2; (x3, y3) = getPt xs p3
    in [(x2 - x1) * (y3 - y1) - (y2 - y1) * (x3 - x1)]
  CParallel p1 p2 p3 p4         ->
    let (x1, y1) = getPt xs p1; (x2, y2) = getPt xs p2
        (x3, y3) = getPt xs p3; (x4, y4) = getPt xs p4
    in [(x2 - x1) * (y4 - y3) - (y2 - y1) * (x4 - x3)]
  CPerpendicular p1 p2 p3 p4    ->
    let (x1, y1) = getPt xs p1; (x2, y2) = getPt xs p2
        (x3, y3) = getPt xs p3; (x4, y4) = getPt xs p4
    in [(x2 - x1) * (x4 - x3) + (y2 - y1) * (y4 - y3)]
  CConcyclic p1 p2 p3 p4        -> [concyclicResidual xs p1 p2 p3 p4]
  CAngleEq a1 v1 b1 a2 v2 b2    -> [cosAngleDual xs a1 v1 b1 - cosAngleDual xs a2 v2 b2]
  CAngleVal a v b theta         -> [cosAngleDual xs a v b - dConst (cos theta)]
  CConvex pts margin -> polygonResidual xs pts margin
  CCongruentTri (a1, b1, c1) (a2, b2, c2) ->
    [ distDual xs a1 b1 - distDual xs a2 b2
    , distDual xs b1 c1 - distDual xs b2 c2
    , distDual xs c1 a1 - distDual xs c2 a2 ]
  CSimilarTri (a1, b1, c1) (a2, b2, c2) ->
    [ distDual xs a1 b1 * distDual xs b2 c2 - distDual xs b1 c1 * distDual xs a2 b2
    , distDual xs b1 c1 * distDual xs c2 a2 - distDual xs c1 a1 * distDual xs b2 c2 ]
  COnCircle pv cv ->
    let (px, py) = getPt xs pv; (cx, cy, r) = getCirc xs cv
    in [dHypot (px - cx) (py - cy) - r]
  CTangentLineSigned cv p1 p2 sgn ->
    let (cx, cy, r) = getCirc xs cv
        (x1, y1) = getPt xs p1; (x2, y2) = getPt xs p2
        dx = x2 - x1; dy = y2 - y1
    in [(dx * (cy - y1) - dy * (cx - x1)) / dHypot dx dy - dConst sgn * r]
  CTangentExt c1 c2 ->
    let (x1, y1, r1) = getCirc xs c1; (x2, y2, r2) = getCirc xs c2
    in [dHypot (x2 - x1) (y2 - y1) - (r1 + r2)]
  CTangentInt c1 c2 ->
    let (x1, y1, r1) = getCirc xs c1; (x2, y2, r2) = getCirc xs c2
    in [dHypot (x2 - x1) (y2 - y1) - (r1 - r2)]
  CInDisk pv cv margin ->
    let (px, py) = getPt xs pv; (cx, cy, r) = getCirc xs cv
    in [dHinge (dHypot (px - cx) (py - cy) - (r - dConst margin))]
  CInTriangle pv a b c margin ->
    let direction = signum (area2 xs a b c)
        sideDist p1 p2 =
          let (x1,y1) = getPt xs p1; (x2,y2) = getPt xs p2
              dist = direction * area2 xs p1 p2 pv / dHypot (x2-x1) (y2-y1)
          in dHinge (dConst margin - dist)
    in [sideDist a b, sideDist b c, sideDist c a]
  COnSegment pv a b margin ->
    let (px, py) = getPt xs pv; (x1, y1) = getPt xs a; (x2, y2) = getPt xs b
        dx = x2 - x1; dy = y2 - y1
        len2 = dx * dx + dy * dy
        t = ((px - x1) * dx + (py - y1) * dy) / len2
        col = (dx * (py - y1) - dy * (px - x1)) / dSqrt len2
    in [col, dHinge (dConst margin - t), dHinge (t - (dConst 1.0 - dConst margin))]
  CEqualExpr e1 e2              -> [evalExprDual xs e1 - evalExprDual xs e2]
  CPositiveRadius cv minR       -> let (_, _, r) = getCirc xs cv in [dHinge (dConst minR - r)]
  CPositiveArea p1 p2 p3 minA   ->
    let (x1, y1) = getPt xs p1; (x2, y2) = getPt xs p2; (x3, y3) = getPt xs p3
    in [dHinge (dConst minA - ((x2 - x1) * (y3 - y1) - (y2 - y1) * (x3 - x1)))]
  CDistMin p1 p2 minD           -> [dHinge (dConst minD - distDual xs p1 p2)]
  Positive e                    -> [dHinge (negate (evalExprDual xs e))]
  NonNegative e                 -> [dHinge (negate (evalExprDual xs e))]
  NonZero {}                    -> []
  Distinct {}                   -> []
  NonCollinear {}               -> []

area2 :: Values -> PtVar -> PtVar -> PtVar -> Dual
area2 xs a b c =
  let (x,y) = getPt xs a; (u,v) = getPt xs b; (p,q) = getPt xs c
  in (u-x)*(q-y) - (v-y)*(p-x)

-- A convex polygon lies in one consistently oriented half-plane of every
-- boundary edge. Testing just consecutive turns also admits star polygons.
polygonArea2 :: Values -> [PtVar] -> Dual
polygonArea2 _ [] = 0
polygonArea2 xs (a:rest) = sum (zipWith (area2 xs a) rest (drop 1 rest))

polygonResidual :: Values -> [PtVar] -> Double -> [Dual]
polygonResidual xs vs margin =
  let edges = zip vs (drop 1 vs ++ take 1 vs)
      direction = signum (polygonArea2 xs vs)
  in [dHinge (dConst margin - direction * area2 xs a b p)
     | (a,b) <- edges, p <- vs, p /= a, p /= b]

-- Domain checks are independent of a user's residual tolerance.
defined :: Values -> Constraint -> Bool
defined xs con = all (defined xs) (domainConditions con) && valid
  where
    at i = let Dual v _ = xs ! i in toRational v
    pointAt (PtVar k) = (at (slotIndex k),at (slotIndex k+1))
    center (CircVar k) = (at (slotIndex k),at (slotIndex k+1))
    exact = either (const False) (all (holdsAt at)) (constraintFacts polyVar con)
    valid = case con of
      CTangentInt c d -> center c /= center d
      CTangentExt c d -> center c /= center d
      Distinct a b -> pointAt a /= pointAt b
      NonCollinear {} -> exact
      Positive {} -> exact
      NonNegative {} -> exact
      NonZero {} -> exact
      CPositiveArea {} -> exact
      CConvex ps _ ->
        let Dual area _ = polygonArea2 xs ps
        in length (nub (map pointAt ps)) == length ps && finite area && area /= 0
      _ -> True

-- LM varies only free coordinates. Reconstruct the full vector for each
-- evaluation so that a pin has its exact value and a zero derivative.
residuals :: [Constraint] -> Values -> [Dual]
residuals cs ds = concatMap (evalConstraint ds) cs

jacobian :: ([Dual] -> [Dual]) -> [Double] -> [[Double]]
jacobian evaluate xs =
  let column j = [dv | Dual _ dv <- evaluate [Dual v (if i == j then 1 else 0) | (i,v) <- zip [0..] xs]]
  in map column [0..length xs-1]

checkedResidual :: Scope -> [Constraint] -> [Double] -> Either String Double
checkedResidual scope cs xs = do
  let ds = vector (map dConst xs)
      err = normInf [val | Dual val _ <- residuals cs ds]
      radii = [r | Declaration i Circle _ _ _ <- scope, let Dual r _ = ds ! (i+2)]
  finiteValues (err:xs)
  if all (>=0) radii then pure () else Left "Negative circle radius"
  if all (defined ds) cs then pure () else Left "Degenerate geometry"
  pure err

-- ============================================================================
-- Multi-Start LM Solver & RandomInstance Sampling
-- ============================================================================

data SolveConfig = SolveConfig
  { scMaxIter  :: Int
  , scRestarts :: Int
  , scTol      :: Double
  , scJitter   :: Double
  } deriving (Show, Eq)

defaultSolveConfig :: SolveConfig
defaultSolveConfig = SolveConfig
  { scMaxIter  = 160
  , scRestarts = 8
  , scTol      = 1.0e-10
  , scJitter   = 0.35
  }

data SolvedScene = SolvedScene
  { srScope       :: Scope
  , srData        :: Array Int Double
  , srMaxResidual :: Double
  , srIterations  :: Int
  , srRestartUsed :: Int
  } deriving (Show,Eq)

srValues :: SolvedScene -> [Double]
srValues = elems . srData

solveScene :: SolveConfig -> SceneSpec -> Either String SolvedScene
solveScene cfg sc = do
  validateScene sc
  finiteValues [scTol cfg, scJitter cfg]
  if scTol cfg < 0 || scJitter cfg < 0 || scMaxIter cfg < 0 || scRestarts cfg < 0
    then Left "Invalid solver configuration"
    else attempt 0
  where
    cs = sceneConditions sc
    pins = concatMap fixedValues cs
    free = [i | i <- [0..ssNumScalars sc-1], i `notElem` map fst pins]
    base = vector (ssInitial sc) // pins
    expand xs = fmap dConst base // zip free xs
    evaluate = residuals cs . expand
    errors xs = [val | Dual val _ <- evaluate (map dConst xs)]
    attempt k
      | k > scRestarts cfg = Left "No finite, non-degenerate solution within the requested tolerance"
      | otherwise =
          let start = jitterVec k (scJitter cfg) [base ! i | i <- free]
              result = runLM errors (jacobian evaluate) (scMaxIter cfg) (scTol cfg) start
          in case result of
            Just (xs,it) | let values = base // zip free xs
                         , Right err <- checkedResidual (ssScope sc) cs (elems values)
                         , err <= scTol cfg -> Right (SolvedScene (ssScope sc) values err it k)
            _ -> attempt (k+1)

-- Sample all UnconstrainedParameters deterministically from a seed and pin them.
instantiateUnconstrained :: Int -> SceneSpec -> SceneSpec
instantiateUnconstrained seed sc =
  let unc = ssUnconstrained sc
      us  = lcgUniforms (seed * 313 + 71) (2 * length unc + 4)
      go [] _ acc = acc
      go (UncPoint pv (x0, x1, y0, y1) : rest) (u1 : u2 : rs) acc =
        let pt = (x0 + u1 * (x1 - x0), y0 + u2 * (y1 - y0))
        in go rest rs (CFixPoint pv pt : acc)
      go (UncScalar sv (lo, hi) : rest) (u1 : rs) acc =
        go rest rs (CFixScalar sv (lo + u1 * (hi - lo)) : acc)
      go _ _ acc = acc
      pins = go unc us []
  in sc { ssConstraints = ssConstraints sc ++ pins }

randomInstance :: Int -> SolveConfig -> SceneSpec -> Either String SolvedScene
randomInstance seed cfg sc =
  let scInst = instantiateUnconstrained seed sc
      xBase  = ssInitial scInst
      x0     = jitterVec (seed + 1) (scJitter cfg * 0.5) xBase
      scSeed = scInst { ssInitial = x0 }
  in solveScene cfg scSeed

randomInstances :: Int -> Int -> SolveConfig -> SceneSpec -> [SolvedScene]
randomInstances seed count cfg sc = take count (go seed (count * 8))
  where
    go _ budget | budget <= 0 = []
    go s budget =
      case randomInstance s cfg sc of
        Right sol -> sol : go (s + 17) (budget - 1)
        Left _    -> go (s + 17) (budget - 1)

solvedPoint :: SolvedScene -> PtVar -> Either String C.Pt2
solvedPoint sol p@(PtVar key) =
  validateSlot (srScope sol) key >> pure (getPt (srData sol) p)

solvedCircle :: SolvedScene -> CircVar -> Either String (C.Pt2,Double)
solvedCircle sol c@(CircVar key) = do
  validateSlot (srScope sol) key
  let (x,y,r) = getCirc (srData sol) c
  pure ((x,y),r)

solvedScalar :: SolvedScene -> ScalarVar -> Either String Double
solvedScalar sol v@(ScalarVar key) =
  validateSlot (srScope sol) key >> pure (getScalar (srData sol) v)

geometricSolveValue :: SolvedScene -> GeoExpr -> Either String Double
geometricSolveValue sol expr = do
  validateExpr (srScope sol) expr
  let Dual val _ = evalExprDual (fmap dConst (srData sol)) expr
  finiteValues [val]
  pure val

geometricSolveValues :: SolvedScene -> [GeoExpr] -> Either String [Double]
geometricSolveValues sol = mapM (geometricSolveValue sol)

-- ============================================================================
-- GeometricTest
-- ============================================================================

data TestOutcome = TestOutcome
  { toPassed   :: Bool
  , toMaxError :: Double
  , toSummary  :: String
  } deriving (Show, Eq)

geometricTest :: Double -> [SolvedScene] -> Constraint -> TestOutcome
geometricTest tol sols con =
  let test sol = validateConstraint (srScope sol) con >> checkedResidual (srScope sol) [con] (srValues sol)
      invalid reason = TestOutcome False (1/0) ("Invalid geometric test. " ++ reason)
  in case mapM test sols of
    Left reason -> invalid reason
    Right [] -> invalid "No solutions"
    Right errs ->
      let err = maximum errs
          ok = finite tol && tol >= 0 && err <= tol
          msg = (if ok then "PASS" else "FAIL") ++ " (maxErr=" ++ show err ++ ", n=" ++ show (length sols) ++ ")"
      in TestOutcome ok err msg

-- ============================================================================
-- FindGeometricConjectures (Multi-Instance Automated Theorem Discovery)
-- ============================================================================

data ConjectureKind
  = ConjCollinear String String String
  | ConjMidpoint String String String
  | ConjConcyclic String String String String
  | ConjParallel String String String String
  | ConjPerp String String String String
  | ConjEqualDist String String String String
  deriving (Show, Eq)

data Conjecture = Conjecture
  { conjKind     :: ConjectureKind
  , conjMaxError :: Double
  , conjLabel    :: String
  } deriving (Show, Eq)

formatConjecture :: Conjecture -> String
formatConjecture = conjLabel

-- Normalized collinearity residual (distance from b to line ac, scale-free).
collinearErr :: SolvedScene -> PtVar -> PtVar -> PtVar -> Double
collinearErr sol a b c =
  let (x1, y1) = getPt (srData sol) a
      (x2, y2) = getPt (srData sol) b
      (x3, y3) = getPt (srData sol) c
      cross = abs ((x2 - x1) * (y3 - y1) - (y2 - y1) * (x3 - x1))
      d12 = hypot2 (x2 - x1) (y2 - y1)
      d23 = hypot2 (x3 - x2) (y3 - y2)
      d31 = hypot2 (x1 - x3) (y1 - y3)
      perim = max 1.0e-9 (d12 + d23 + d31)
  in cross / (perim * perim)

hypot2 :: Double -> Double -> Double
hypot2 dx dy = sqrt (dx * dx + dy * dy)

distinctPts :: [SolvedScene] -> [PtVar] -> Bool
distinctPts sols pts =
  all (\s -> all (\(p, q) ->
    let (x1, y1) = getPt (srData s) p; (x2, y2) = getPt (srData s) q
    in hypot2 (x2 - x1) (y2 - y1) > 1.0e-3) (pairs pts)) sols
  where
    pairs [] = []
    pairs (x : xs) = [(x, y) | y <- xs] ++ pairs xs

findGeometricConjectures :: Int -> Int -> SceneSpec -> [Conjecture]
findGeometricConjectures seed numInst sc =
  let cfg  = defaultSolveConfig { scRestarts = 4, scMaxIter = 140 }
      sols = if null (ssUnconstrained sc)
               then case solveScene cfg sc of { Right s -> [s]; Left _ -> [] }
               else randomInstances seed numInst cfg sc
      pts  = ssPointNames sc
      tol  = 1.0e-5
  in if null sols then []
     else sortOn conjMaxError $
            discoverTriples tol sols pts ++ discoverQuadruples tol sols pts

discoverTriples :: Double -> [SolvedScene] -> [(String, PtVar)] -> [Conjecture]
discoverTriples tol sols pts =
  let idxPts = zip [0 :: Int ..] pts
      triples = [ (a, b, c)
                | (i, a) <- idxPts, (j, b) <- idxPts, j > i
                , (k, c) <- idxPts, k > j ]
      checkCol ((na, pa), (nb, pb), (nc, pc)) =
        let err = maximum [collinearErr s pa pb pc | s <- sols]
        in [Conjecture (ConjCollinear na nb nc) err ("Collinear(" ++ na ++ ", " ++ nb ++ ", " ++ nc ++ ")")
           | distinctPts sols [pa, pb, pc] && err < tol]
      checkMid ((na, pa), (nb, pb), (nc, pc)) =
        let tryM (nm, pm) (n1, p1) (n2, p2) =
              let e = toMaxError (geometricTest tol sols (CMidpoint pm p1 p2))
              in [Conjecture (ConjMidpoint nm n1 n2) e (nm ++ " = Midpoint(" ++ n1 ++ ", " ++ n2 ++ ")")
                 | distinctPts sols [pm, p1, p2] && e < tol]
        in tryM (na, pa) (nb, pb) (nc, pc)
           ++ tryM (nb, pb) (na, pa) (nc, pc)
           ++ tryM (nc, pc) (na, pa) (nb, pb)
  in concatMap checkCol triples ++ concatMap checkMid triples

discoverQuadruples :: Double -> [SolvedScene] -> [(String, PtVar)] -> [Conjecture]
discoverQuadruples tol sols pts =
  let idxPts = zip [0 :: Int ..] pts
      quads = [ (a, b, c, d)
              | (i, a) <- idxPts, (j, b) <- idxPts, j > i
              , (k, c) <- idxPts, k > j, (l, d) <- idxPts, l > k ]
      segs = [ ((i, a), (j, b)) | (i, a) <- idxPts, (j, b) <- idxPts, j > i ]
      segPairs = [ (s1, s2)
                 | (p, s1@((i1, _), (j1, _))) <- zip [0 :: Int ..] segs
                 , (q, s2@((i2, _), (j2, _))) <- zip [0 :: Int ..] segs
                 , q > p, i1 /= i2, i1 /= j2, j1 /= i2, j1 /= j2 ]
      checkConc ((na, pa), (nb, pb), (nc, pc), (nd, pd)) =
        let notCol = all (\(u, v, w) -> maximum [collinearErr s u v w | s <- sols] > 1.0e-3)
                       [(pa, pb, pc), (pa, pb, pd), (pa, pc, pd), (pb, pc, pd)]
            e = toMaxError (geometricTest tol sols (CConcyclic pa pb pc pd))
        in [Conjecture (ConjConcyclic na nb nc nd) e ("Concyclic(" ++ na ++ ", " ++ nb ++ ", " ++ nc ++ ", " ++ nd ++ ")")
           | distinctPts sols [pa, pb, pc, pd] && notCol && e < tol]
      checkSegPair (((_, (na, pa)), (_, (nb, pb))), ((_, (nc, pc)), (_, (nd, pd)))) =
        let ok = distinctPts sols [pa, pb, pc, pd]
            ePar  = toMaxError (geometricTest tol sols (CParallel pa pb pc pd))
            ePerp = toMaxError (geometricTest tol sols (CPerpendicular pa pb pc pd))
            eDist = toMaxError (geometricTest tol sols (CEqualDist pa pb pc pd))
        in [Conjecture (ConjParallel na nb nc nd) ePar (na ++ nb ++ " || " ++ nc ++ nd) | ok && ePar < tol]
           ++ [Conjecture (ConjPerp na nb nc nd) ePerp (na ++ nb ++ " perp " ++ nc ++ nd) | ok && ePerp < tol]
           ++ [Conjecture (ConjEqualDist na nb nc nd) eDist ("|" ++ na ++ nb ++ "| = |" ++ nc ++ nd ++ "|") | ok && eDist < tol]
  in concatMap checkConc quads ++ concatMap checkSegPair segPairs

-- ============================================================================
-- Built-In Famous Theorem Scenes (Wolfram GeometricScene Entities)
-- ============================================================================

-- Malfatti's problem: three mutually tangent circles inside a scalene triangle.
sceneMalfatti :: (SceneSpec, (PtVar, PtVar, PtVar), (CircVar, CircVar, CircVar))
sceneMalfatti =
  let (vA, s1) = addFixedPointNamed "A" (0.0, 0.0) emptyScene
      (vB, s2) = addFixedPointNamed "B" (5.6, 0.0) s1
      (vC, s3) = addFixedPointNamed "C" (1.5, 4.1) s2
      (c1, s4) = addFreeCircleNamed "C1" (1.2, 0.9) 0.7 s3
      (c2, s5) = addFreeCircleNamed "C2" (3.6, 0.8) 0.7 s4
      (c3, s6) = addFreeCircleNamed "C3" (1.8, 2.5) 0.7 s5
      sc = addStep "Malfatti tangencies"
             [ CTangentLineSigned c1 vA vB 1.0, CTangentLineSigned c1 vC vA 1.0
             , CTangentLineSigned c2 vA vB 1.0, CTangentLineSigned c2 vB vC 1.0
             , CTangentLineSigned c3 vB vC 1.0, CTangentLineSigned c3 vC vA 1.0
             , CTangentExt c1 c2, CTangentExt c2 c3, CTangentExt c3 c1
             , CPositiveRadius c1 0.1, CPositiveRadius c2 0.1, CPositiveRadius c3 0.1
             ] s6
  in (sc, (vA, vB, vC), (c1, c2, c3))

-- Varignon's Theorem: midpoints of any convex quadrilateral form a parallelogram
-- of exactly half the area.
sceneVarignon :: (SceneSpec, (PtVar, PtVar, PtVar, PtVar), (PtVar, PtVar, PtVar, PtVar))
sceneVarignon =
  let (pA, s1) = addUnconstrainedPoint "A" (0.0, 1.2, 0.0, 1.0) emptyScene
      (pB, s2) = addUnconstrainedPoint "B" (3.2, 4.8, 0.0, 1.1) s1
      (pC, s3) = addUnconstrainedPoint "C" (2.8, 4.5, 2.6, 3.8) s2
      (pD, s4) = addUnconstrainedPoint "D" (0.2, 1.6, 2.4, 3.6) s3
      (m1, s5) = addFreePointNamed "M1" (2.0, 0.4) s4
      (m2, s6) = addFreePointNamed "M2" (3.8, 1.8) s5
      (m3, s7) = addFreePointNamed "M3" (2.2, 3.2) s6
      (m4, s8) = addFreePointNamed "M4" (0.6, 1.7) s7
      sc = addStep "Edge midpoints"
             [ CConvex [pA, pB, pC, pD] 0.2
             , CMidpoint m1 pA pB, CMidpoint m2 pB pC
             , CMidpoint m3 pC pD, CMidpoint m4 pD pA
             ] s8
  in (sc, (pA, pB, pC, pD), (m1, m2, m3, m4))

-- Euler Line: circumcenter O, centroid G, and orthocenter H of any triangle
-- are collinear (discovered automatically by findGeometricConjectures).
sceneEulerLine :: (SceneSpec, (PtVar, PtVar, PtVar), (PtVar, PtVar, PtVar))
sceneEulerLine =
  let (pA, s1) = addUnconstrainedPoint "A" (0.0, 1.0, 0.0, 0.8) emptyScene
      (pB, s2) = addUnconstrainedPoint "B" (3.6, 5.0, 0.0, 0.8) s1
      (pC, s3) = addUnconstrainedPoint "C" (1.2, 3.0, 2.6, 4.0) s2
      (pO, s4) = addFreePointNamed "O" (2.2, 1.4) s3
      (pG, s5) = addFreePointNamed "G" (2.2, 1.3) s4
      (pH, s6) = addFreePointNamed "H" (2.2, 1.8) s5
      (mAB, s7) = addFreePoint (2.2, 0.2) s6
      (mBC, s8) = addFreePoint (3.2, 1.8) s7
      sc = assuming [NonCollinear pA pB pC]
         $ addStep "Circumcenter O" [CEqualDist pO pA pO pB, CEqualDist pO pB pO pC]
         $ addStep "Centroid G" [CMidpoint mAB pA pB, CMidpoint mBC pB pC, CCollinear pC pG mAB, CCollinear pA pG mBC]
         $ addStep "Orthocenter H" [CPerpendicular pA pH pB pC, CPerpendicular pB pH pC pA] s8
  in (sc, (pA, pB, pC), (pO, pG, pH))

-- Simson Line: for any point P on the circumcircle of triangle ABC, the feet D, E, F
-- of the perpendiculars from P to sides BC, CA, AB are collinear!
sceneSimsonLine :: (SceneSpec, (PtVar, PtVar, PtVar), PtVar, CircVar, (PtVar, PtVar, PtVar))
sceneSimsonLine =
  let (pA, s1) = addUnconstrainedPoint "A" (0.1, 0.9, 0.1, 0.7) emptyScene
      (pB, s2) = addUnconstrainedPoint "B" (3.8, 4.9, 0.0, 0.7) s1
      (pC, s3) = addUnconstrainedPoint "C" (1.2, 2.8, 2.7, 3.8) s2
      (cO, s4) = addFreeCircleNamed "Omega" (2.3, 1.5) 2.2 s3
      (pP, s5) = addFreePointNamed "P" (4.4, 2.8) s4
      (pD, s6) = addFreePointNamed "D" (3.1, 2.0) s5
      (pE, s7) = addFreePointNamed "E" (2.0, 2.6) s6
      (pF, s8) = addFreePointNamed "F" (4.3, 0.3) s7
      sc = assuming [NonCollinear pA pB pC]
         $ addStep "Circumcircle" [COnCircle pA cO, COnCircle pB cO, COnCircle pC cO]
         $ addStep "Point P on circumcircle" [COnCircle pP cO]
         $ addStep "Perpendicular feet D, E, F"
             [ CCollinear pD pB pC, CPerpendicular pP pD pB pC
             , CCollinear pE pC pA, CPerpendicular pP pE pC pA
             , CCollinear pF pA pB, CPerpendicular pP pF pA pB ] s8
  in (sc, (pA, pB, pC), pP, cO, (pD, pE, pF))

data ProvedConjecture = ProvedConjecture
  { pcConjecture :: Conjecture
  , pcProof      :: ProofResult
  } deriving (Show, Eq)

conjectureToPredicate :: SceneSpec -> Conjecture -> Maybe Constraint
conjectureToPredicate sc conj =
  let lk nm = lookup nm (ssPointNames sc)
  in case conjKind conj of
    ConjCollinear a b c     -> CCollinear <$> lk a <*> lk b <*> lk c
    ConjMidpoint m a b      -> CMidpoint <$> lk m <*> lk a <*> lk b
    ConjConcyclic a b c d   -> CConcyclic <$> lk a <*> lk b <*> lk c <*> lk d
    ConjParallel a b c d    -> CParallel <$> lk a <*> lk b <*> lk c <*> lk d
    ConjPerp a b c d        -> CPerpendicular <$> lk a <*> lk b <*> lk c <*> lk d
    ConjEqualDist a b c d   -> CEqualDist <$> lk a <*> lk b <*> lk c <*> lk d

proveConjecture :: SceneSpec -> Conjecture -> ProofResult
proveConjecture sc =
  let prove = provePredicate sc
  in maybe (unproved sc "unknown point in conjecture") prove . conjectureToPredicate sc

findAndProveConjectures :: Int -> Int -> SceneSpec -> [ProvedConjecture]
findAndProveConjectures seed numInst sc =
  let prove = proveConjecture sc
  in [ProvedConjecture c (prove c) | c <- findGeometricConjectures seed numInst sc]
