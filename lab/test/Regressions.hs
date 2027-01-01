-- Regression cases exercise contracts that a parseable PDF cannot check.
module Regressions (runRegressions, pureRegressions) where

import qualified CoaxialPencilsShowcase as Pencils
import Control.Concurrent (newEmptyMVar, putMVar, takeMVar, forkFinally, killThread, newChan, writeChan, readChan, isEmptyMVar)
import Control.Exception (SomeException, bracket, finally, displayException, evaluate, try)
import Control.Monad (unless)
import qualified Data.ByteString as BS
import Data.Either (isLeft)
import Data.List (isPrefixOf, nub, sort)
import qualified MathDraw.Core as C
import MathDraw.Core.Dual (constD)
import MathDraw.Lab
import MathDraw.Lab.Formula
import qualified MathDraw.Lab.Internal.Grid as G
import qualified MathDraw.Lab.Internal.PictureGeom as PG
import qualified MathDraw.Lab.Internal.PictureRender as PR
import qualified MathDraw.Lab.Internal.Plot2D as P
import MathDraw.Lab.Internal.Workers (runWorkers)
import System.Directory (getTemporaryDirectory, removeFile)
import System.Environment (lookupEnv)
import System.IO (openBinaryTempFile, hClose)
import System.Process (readProcess)
import System.Timeout (timeout)

type Check = (String, IO Bool)

check :: String -> Bool -> Check
check label value = ioCheck label (evaluate value)

ioCheck :: String -> IO Bool -> Check
ioCheck = (,)

runChecks :: [Check] -> IO ()
runChecks cases = do
  results <- mapM run cases
  unless (and results) (fail "Lab regression failed")
  where
    run (label, action) = do
      result <- try action :: IO (Either SomeException Bool)
      let passed = either (const False) id result
          detail = either ((" " ++) . displayException) (const "") result
      putStrLn ((if passed then "  [PASS] " else "  [FAIL] ") ++ label ++ detail)
      pure passed

solve :: SceneSpec -> Either String SolvedScene
solve = solveScene defaultSolveConfig

type NewPoint = C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)

points3 :: NewPoint -> C.Pt2 -> C.Pt2 -> C.Pt2 -> (SceneSpec,PtVar,PtVar,PtVar)
points3 create p q t =
  let (a,s1) = create p emptyScene
      (b,s2) = create q s1
      (c,s3) = create t s2
  in (s3,a,b,c)

points4 :: NewPoint -> C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> (SceneSpec,PtVar,PtVar,PtVar,PtVar)
points4 create p q t u =
  let (s3,a,b,c) = points3 create p q t
      (d,s4) = create u s3
  in (s4,a,b,c,d)

geometryChecks :: [Check]
geometryChecks =
  let (sc,a,b,c) = points3 addFixedPoint (0,0) (1.0e13,0) (0,5.0e-13)
      (triangle,p,q,t,m) = points4 addFixedPoint (0,0) (1,0) (0,1) (0.2,0.2)
      (flat,i,j,k,u) = points4 addFixedPoint (0,0) (0,0) (0,0) (2,3)
      (context,w,x,y,z) = points4 addFreePoint (0,0) (5.0e-7,0) (1,0) (1,9.0e-7)
      lengths = addConstraints [CDistEq w x 5.0e-7, CDistEq y z 9.0e-7] context
      (offset,h,l,n) = points3 addFixedPoint (0,0) (1,0) (0,1.0000000000005)
      (v,s0) = addFreeScalar 0 emptyScene
      pin = CFixScalar v 0
      zero = ExprConst 0
      bad = CEqualExpr (ExprDiv zero zero) zero
      satisfied s pr = fmap (\sol -> toPassed (geometricTest 1.0e-8 [sol] pr)) (solve s)
      constant r = solve (addConstraint (CEqualExpr (ExprConst 1) (ExprConst r)) emptyScene)
      (crossed,h1,h2,h3,h4) = points4 addFixedPoint (0,0) (1,1) (0,1) (1,0)
      (_,negativeCircle) = addFreeCircle (0,0) (-1) emptyScene
      (foreignPoint,_) = addFixedPoint (3,2) emptyScene
      (outer,c0) = addFixedCircle (0,0) 2 emptyScene
      (copy,c1) = addFixedCircle (0,0) 2 c0
      (inner,c2) = addFixedCircle (1,0) 1 c1
      (dot,circles) = addFixedCircle (2,0) 0 c2
      tiny t' = points4 addFixedPoint (0,0) (t',0) (t',t') (0,2*t')
      noncyclic len = let (s,r1,r2,r3,r4) = tiny len
                      in satisfied s (CConcyclic r1 r2 r3 r4) == Right False
  in [ check "exact nonzero determinant cannot prove collinearity" (not (isProved (provePredicate sc (CCollinear a b c))))
     , check "different sub-micron distances remain unequal" (not (isProved (provePredicate lengths (CEqualDist w x y z))))
     , check "distinct finite constants stay distinct" (not (isProved (provePredicate offset (CEqualDist h l h n))))
     , check "constant equations still have residuals" (isLeft (constant 2) && fmap srMaxResidual (constant 1) == Right 0)
     , check "nonfinite constraints fail in either order" (all (isLeft . solve . flip addConstraints s0) [[pin,bad],[bad,pin]])
     , check "inconsistent pins obey configured tolerance" (isLeft (solve (addConstraints [pin,CFixScalar v 1.0e-6] s0)))
     , check "point outside the scene fails safely" (isLeft (solve (addConstraint (CFixPoint c (0,0)) s0)))
     , check "same index with a different declaration cannot alias" (isLeft (solve (addConstraint (CFixPoint foreignPoint (0,0)) triangle)))
     , check "containment ignores winding" (all ((== Right True) . satisfied triangle) [CInTriangle m p q t 0, CInTriangle m p t q 0])
     , check "degenerate triangle has no interior" (satisfied flat (CInTriangle u i j k 0) == Right False)
     , check "bow ties are not convex" (satisfied crossed (CConvex [h1,h2,h3,h4] 0) == Right False)
     , check "no negative solved circle radius" (isLeft (solve negativeCircle))
     , check "internal tangency requires two different circles"
         (map (satisfied circles . CTangentInt outer) [copy,inner] == [Right False,Right True])
     , check "a zero-radius point is not tangent to a circle"
         (satisfied circles (CTangentExt outer dot) == Right False)
     , check "concyclicity rejects a noncyclic shape at every scale"
         (all noncyclic [1,1.0e-7,1.0e-100])
     , check "convex polygons require area and accept either winding" (map (satisfied triangle . flip CConvex 0) [[],[p,q],[p,q,t],[p,t,q]] == map Right [False,False,True,True])
     ]

proofChecks :: [Check]
proofChecks =
  let (sc,a,b,c,d) = points4 addFixedPoint (0,0) (1,0) (2,0) (3,0)
      (squareSc,w,x,y,z) = points4 addFixedPoint (0,0) (1,0) (1,1) (0,1)
      (sf,p,q,r) = points3 addFreePoint (0,0) (1,0) (0,1)
      equal = CEqualDist p q p r
      dist = CEqualExpr (ExprDist p q) (ExprDist p r)
      cannot pr = not (isProved pr) && "MathDraw Lab Prover can not prove it now" `isPrefixOf` prSummary pr
      testRatio k = provePredicate (addConstraint (CRatioEq p q p r k) sf) equal
      unequal len =
        let (points,h,i,j) = points3 addFixedPoint (0,0) (len,0) (0,len*2)
        in cannot (provePredicate points (CEqualDist h i h j))
      contradiction = addConstraint (CEqualExpr (ExprConst 1) (ExprConst 2)) sf
      (stray,_) = addFreePoint (0,23) emptyScene
  in [ check "zero circle determinant needs nondegenerate points" (cannot (provePredicate sc (CConcyclic a b c d)))
     , check "fixed unit square lies on a circle" (isProved (provePredicate squareSc (CConcyclic w x y z)))
     , check "unsupported predicates warn" (cannot (provePredicate sc (CAngleVal a b c 0)))
     , check "proof rejects nonfinite inputs" (cannot (testRatio (0/0)) && cannot (testRatio (1/0)))
     , check "exact squares beyond floating point range" (all unequal [1.0e-200,1.0e200])
     , check "inconsistent constant hypotheses must not prove reflexivity"
         (cannot (provePredicate contradiction (CEqualDist p q p q)))
     , check "exact ratio keeps adjacent doubles distinct" (isProved (testRatio 1) && cannot (testRatio (1 + 2 ** (-52))))
     , check "distance expression is an active hypothesis" (isProved (provePredicate (addConstraint dist sf) equal))
     , check "unbound variables cannot prove reflexivity" (cannot (provePredicate sf (CEqualDist p stray p stray)))
     , check "solved point lookup checks its scope" (isLeft (solve sc >>= flip solvedPoint stray))
     , check "undefined expression fails at readout"
         (isLeft (solve sc >>= flip geometricSolveValue (ExprDiv (ExprConst 0) (ExprConst 0))))
     ]


-- The same sign and case rules must work without points, circles or samples.
scalarChecks :: [Check]
scalarChecks =
  let (u,s1) = addFreeScalar 0 emptyScene
      (v,s2) = addFreeScalar 1 s1
      (w,sc) = addFreeScalar 2 s2
      x = ExprScalar u
      y = ExprScalar v
      z = ExprScalar w
      zero = ExprConst 0
      one = ExprConst 1
      mul = ExprMul
      difference = ExprSub
      sq a = mul a a
      gt a b = Positive (difference a b)
      ge a b = NonNegative (difference a b)
      eq a = CEqualExpr a zero
      proof hs = provePredicate (assuming hs sc)
      yes hs = isProved . proof hs
      no hs = (== ProofUnproved) . prStatus . proof hs
      impossible hs = no hs (eq zero)
      unsafe = proof [eq (mul x y)] (eq y)
      split = proof [eq (mul x y),eq (mul (difference x one) y)] (eq y)
      delta = ExprConst (1 + 2 ** (-52))
      positiveX = assuming [Positive x] sc
      positiveXY = assuming [Positive y] positiveX
      bad = assuming [NonZero x, CFixScalar u 0] sc
      pole = ExprDiv x x
  in [ check "exceptional zero branch prevents invalid cancellation"
         (prStatus unsafe == ProofConditional && not (isProved unsafe) &&
          prAssumptions unsafe == [eq (mul x y)] && length (prNonDegeneracy unsafe) == 1 &&
          "MathDraw Lab Prover can not prove it now." `isPrefixOf` prSummary unsafe)
     , check "nonzero assumption discharges only its own multiplier"
         (yes [NonZero x,eq (mul x y)] (eq y) && not (yes [NonZero z,eq (mul x y)] (eq y)))
     , check "two independent equations cover complementary scalar cases"
         (isProved split && null (prNonDegeneracy split) && prCaseSplits split > 0)
     , check "weak inequality permits the zero factor" (not (yes [NonNegative x,eq (mul x y)] (eq y)))
     , check "strict and weak bounds compose by transitivity" (yes [gt x y,ge y z] (gt x z))
     , check "weak inequalities cannot prove a strict bound" (no [ge x y,ge y z] (gt x z))
     , check "weak bound and disequality imply strict positivity" (yes [NonNegative x,NonZero x] (Positive x))
     , check "positive factors imply a positive product" (yes [Positive x,Positive y] (Positive (mul x y)))
     , check "squares are nonnegative before assigning any variables"
         (yes [] (NonNegative (sq (difference x y))) && no [] (Positive (sq x)))
     , check "a difference squared is positive under disequality"
         (yes [NonZero (difference x y)] (Positive (sq (difference x y))))
     , check "negative values stay negative through a signed pivot"
         (yes [CEqualExpr (difference zero x) one] (gt zero x) && no [CFixScalar u (-1)] (Positive x))
     , check "adjacent binary bounds use exact rational order"
         (yes [ge x delta] (gt x one) && impossible [ge one x,ge x delta])
     , check "a strict cycle rejects even a reflexive target" (impossible [gt x y,ge y z,ge z x])
     , check "two negative factors cannot be used to assert a negative product"
         (impossible [gt zero x,gt zero y,gt zero (mul x y)])
     , check "a nonzero product forces each factor to be nonzero"
         (all (yes [NonZero (mul x y)] . NonZero) [x,y])
     , check "division retains its original pole under cancellation"
         (yes [NonZero x] (CEqualExpr pole one) && no [] (CEqualExpr pole one) &&
          impossible [eq x,eq (mul zero pole)])
     , check "negative denominators reverse inequalities" (yes [CFixScalar u (-2)] (gt zero (ExprDiv one x)))
     , check "strict assumptions are local to a derived scene"
         (prAssumptions (provePredicate positiveXY (Positive x)) == [Positive x,Positive y] &&
          not (isProved (provePredicate positiveX (Positive y))) && no [] (Positive x))
     , check "numerical tolerance cannot satisfy conflicting scalar assumptions"
         (isLeft (solve bad) && not (isProved (provePredicate bad (eq zero))))
     , check "exact sign guards distinguish underflow from zero"
         (yes [CFixScalar u 1.0e-200] (Positive (sq x)) &&
          fmap (\s -> toPassed (geometricTest 0 [s] (NonZero (sq x)))) (solve (addConstraint (CFixScalar u 1.0e-200) sc)) == Right True)
     ]

domainChecks :: [Check]
domainChecks =
  let (s,a,b,c,d) = points4 addFreePoint (0,0) (1,0) (1,1) (0,1)
      tri = NonCollinear a b c
      (circle,s1) = addFreeCircle (0,0) 1 s
      radius = ExprRadius circle
      area = ExprArea a b c
      (base,fa,fb,fc) = points3 addFixedPoint (0,0) (1,0) (0,1)
      yes hs = isProved . provePredicate (assuming hs s1)
      rejects hs = prStatus (provePredicate (assuming hs s1) (CCollinear a a a)) == ProofUnproved
      (scVar,(p,q,_,_),_) = sceneVarignon
      cyclic = CConcyclic a b c d
      degenerate = [CCollinear a b c, CPositiveArea a b c 0]
      invalid = assuming [NonZero (ExprConst (0/0))] s
      (e,(v1,v2,v3),(o,g,h)) = sceneEulerLine
      (sim,(p1,p2,p3),pt,_,(l,m,n)) = sceneSimsonLine
      verdict = provePredicate sim (CCollinear l m n)
      right i j k = CPerpendicular i j i k
      special con = isProved (provePredicate (assuming [con] sim) (CCollinear l m n))
      euler con = isProved (provePredicate (assuming [con] e) (CCollinear o g h))
      eulerProof = provePredicate e (CCollinear o g h)
  in [ check "scene hypotheses and case obligations remain separate"
         (isProved verdict && prAssumptions verdict == [NonCollinear p1 p2 p3] &&
          null (prNonDegeneracy verdict) && prCaseSplits verdict > 0 &&
          isProved eulerProof && prAssumptions eulerProof == [NonCollinear v1 v2 v3] &&
          null (prNonDegeneracy eulerProof))
     , check "Simson permits right angles at every vertex"
         (all special [right p1 p2 p3,right p2 p3 p1,right p3 p1 p2])
     , check "Simson includes a point coincident with a vertex" (all (\v -> special (CDistEq pt v 0)) [p1,p2,p3])
     , check "Euler includes coincident centers and right angles"
         (all euler [CEqualDist v1 v2 v1 v3, right v1 v2 v3, right v2 v1 v3, right v3 v1 v2] &&
          isProved (provePredicate (assuming [CEqualDist v1 v2 v1 v3,CEqualDist v1 v2 v2 v3] e) (CCollinear o g h)))
     , check "coordinate choice cannot prove absolute coordinates"
         (all (not . isProved . provePredicate scVar) [CFixPoint p (0,0),CFixPoint q (1,0)])
     , check "a real coordinate pin can be proved" (isProved (provePredicate base (CFixPoint fb (1,0))))
     , check "noncollinearity implies three distinct pairs"
         (all (yes [tri]) [Distinct a b,Distinct b c,Distinct c a])
     , check "noncollinearity does not prescribe an orientation" (not (yes [tri] (CPositiveArea a b c 0)))
     , check "area sign and nondegeneracy agree for both orientations"
         (yes [CPositiveArea a b c 0] tri && yes [CPositiveArea b a c 0] tri &&
          yes [tri] (Positive area) && yes [Positive area] tri)
     , check "positive distance bound implies distinctness" (yes [CDistMin a b 0.01] (Distinct a b))
     , check "zero distance bound permits coincident endpoints" (not (yes [CDistMin a b 0] (Distinct a b)))
     , check "circle lower bound implies strict radius" (yes [CPositiveRadius circle 2] (Positive radius))
     , check "circle geometry rejects negative radii" (rejects [Positive (ExprSub (ExprConst 0) radius)])
     , check "cyclic quadrilateral entails nondegeneracy" (yes [cyclic] tri && yes [cyclic] (Distinct d a))
     , check "opposite collinearity premises cannot prove reflexivity" (rejects degenerate && rejects (reverse degenerate))
     , check "a zero radius cannot be assumed positive" (rejects [CPositiveRadius circle 0,CEqualExpr radius (ExprConst 0)])
     , check "squaring a distance retains the sign of the other operand"
         (not (isProved (provePredicate base (CEqualExpr (ExprDist fa fb) (ExprConst (-1))))) &&
          rejects [CEqualExpr (ExprDist a b) (ExprConst (-1))])
     , check "invalid assumptions and handles fail before evaluation"
         (isLeft (solve invalid) && not (isProved (provePredicate invalid tri)) &&
          not (isProved (provePredicate (assuming [Distinct fa fc] s) (CCollinear a a a))))
     , check "solving and numerical testing use the same nondegeneracy rule"
         (isLeft (solve (assuming [NonCollinear fa fb fb] base)) &&
          fmap (\sol -> toPassed (geometricTest 0 [sol] (NonCollinear fa fb fc))) (solve base) == Right True)
     ]

fieldChecks :: [Check]
fieldChecks =
  let spec = C.Field3Spec 2 3 4 (0,0,0) (1,1,1)
      sample grid = sampleField3D grid (\(x,y,z) -> x+2*y+z)
      combine grid = do
        a <- sample spec
        b <- sample grid
        blendField3D (+) a b
      wrong = spec { C.field3Nx=3, C.field3Ny=2 }
  in [ check "scalar field validates dimensions before allocation"
         (all (isLeft . sample) [spec { C.field3Nx=1 },spec { C.field3Ny=maxBound }])
     , check "scalar field requires complete double buffer"
         (all (isLeft . field3FromBytes spec . flip BS.replicate 0) [191,193,200])
     , check "scalar field refuses nonfinite samples" (isLeft (sampleField3D spec (const (0/0))))
     , check "blending equal byte counts requires equal lattices"
         (isLeft (combine wrong) && isLeft (combine (spec { C.field3Max=(1,2,1) })))
     , check "blending preserves the full grid"
         (fmap field3Bytes (combine spec) == fmap field3Bytes (sampleField3D spec (\(x,y,z) -> 2*(x+2*y+z))))
     ]

plotChecks :: [Check]
plotChecks =
  let sample g bounds = P.sampleFunctionSegments P.defaultSampleConfig g bounds [] Nothing
      f x y = (2*x-1)*(2*y-1) - 0.6
      edges g = sort [sort [segStart e,segEnd e] | e <- marchingSquares ((0,1),(0,1)) (1,1) [0] g]
      ticks = P.niceTicks (0.02,0.021) 5
      oscillations cfg =
        let pts = concat (P.sampleFunctionSegments cfg (\x -> cos (480*pi*x)) (0,1) [] Nothing)
            heights = map snd pts
        in (length pts,minimum heights,maximum heights)
  in [ check "explicit sampling density restores both extremes of the known carrier"
         (oscillations P.defaultSampleConfig == (241,1,1)
          && fmap oscillations (P.samplingConfig 1920) == Right (1921,-1,1))
     , check "auto-range preserves continuous steep data" (length (sample (*3000) (0,1)) == 1)
     , check "short domains are not discontinuities" (length (sample id (0,1.0e-5)) == 1)
     , check "tick labels stay distinct" (length (nub (map P.formatTick ticks)) == length ticks)
     , check "short-domain data spans its whole viewport"
         (P.dataToScreen (P.PlotBounds 0 1.0e-15 0 1.0e-15) (P.PlotRect 0 0 200 200) (1.0e-15,1.0e-15) == (200,200))
     , check "a steep cropped line stays connected"
         (length (P.sampleFunctionSegments P.defaultSampleConfig (*1.0e9) (-1,1) [] (Just (-1,1))) == 1)
     , check "bilinear saddle zero level crosses exactly"
         (edges (\x y -> (x-0.5)*(y-0.5)) == [[(0,0.5),(1,0.5)],[(0.5,0),(0.5,1)]])
     , check "bilinear saddle invariant under negation"
         (edges f == edges (\x y -> negate (f x y)) && edges f == [[(0,0.2),(0.2,0)],[(0.8,1),(1,0.8)]])
     ]

veilColors :: (Int,Int) -> Double -> [C.Pt2] -> Bool -> [C.Pt2] -> Either String [C.Color]
veilColors size width pts flipped samples =
  let (l,r) = if flipped then ((0,0,1),(1,0,0)) else ((1,0,0),(0,0,1))
      path = if flipped then reverse pts else pts
      bounds = (0,width,0,1)
      curve = DiffusionCurve path [ColorStop 0 l] [ColorStop 0 r] []
      canvas = defaultDiffusionCanvasSpec { dcsGrid=size, dcsBounds=bounds }
      veil = defaultFlowVeilSpec { fvsSteps=1, fvsBounds=bounds, fvsGrid=(4,4), fvsSorIters=1, fvsFilaments=[[(x-0.01,y),(x+0.01,y)] | (x,y)<-samples]
                                 , fvsColorField=Just (canvas,[curve]) }
  in do
    nodes <- buildFlowVeilNodes (0,0,width,1) veil
    pure [C.strokeColor st | C.OverlayPath item <- nodes, Just st <- [C.pathStroke item]]

diffusionChecks :: [Check]
diffusionChecks =
  let small = veilColors (8,8) 1 [(0,0.5),(1,0.5)] False [(0.5,0.25),(0.5,0.75)]
      rect rev = veilColors (17,17) 4 [(2,0),(2,1)] rev [(1.5,0.5),(2,0.5),(2.5,0.5)]
      redBlue (C.Color r _ b _) = r - b
      harmonic = do
        g <- G.grid defaultGridBudget 64 (0,4,0,1) (15,13)
        let boundary i = let (x,y) = G.coordinates g i in x == 0 || y == 0 || x == 14 || y == 12
            exact i = let (x,y) = G.position g i in x*x-y*y
            start i = if boundary i then exact i else 0
        u <- G.solve g 300 boundary start (const 0)
        pure (all (\i -> abs (G.value u i - exact i) < 1.0e-9) (G.indices g))
      sameField = do
        a <- rect False
        b <- rect True
        pure (length a == 3 && head (map redBlue a) > 0 && last (map redBlue a) < 0 &&
              and (zipWith (\x y -> abs (redBlue x - redBlue y) < 1.0e-8) a b))
      invalid spec = isLeft (buildFlowVeilNodes (0,0,1,1) spec)
  in [ check "color field is sampled with its own dimensions" (fmap (map (signum . redBlue)) small == Right [-1,1])
     , check "reversing the curve and swapping inks preserves the field"
         (sameField == Right True)
     , check "harmonic polynomial on unequal grid spacing" (harmonic == Right True)
     , check "diffusion dimensions and budgets precede allocation"
         (all invalid [defaultFlowVeilSpec {fvsGrid=(1,8)},defaultFlowVeilSpec {fvsGrid=(maxBound,maxBound)}
                      ,defaultFlowVeilSpec {fvsBudgetBytes=65536},defaultFlowVeilSpec {fvsBounds=(0,0,0,1)}
                      ,defaultFlowVeilSpec {fvsColorField=Just (defaultDiffusionCanvasSpec {dcsGrid=(8,0)},[])}])
     ]

formulaSession :: IO Bool
formulaSession = withTeXSession (TeXConfig "test/delayed_formula.py") $ \session -> do
  let send key = fmap (either (\(FormulaError msg) -> msg) (const "ok")) (realtimeTeX session key)
  warm <- send "warmup"
  first <- timeout 80000 (send "A")
  second <- send "B"
  third <- send "C"
  pure (warm == "warmup" && first == Nothing && second == "TeX session closed" && third == second)

workerCancellation :: IO Bool
workerCancellation = do
  ready <- newChan
  finished <- newChan
  gate <- newEmptyMVar
  done <- newEmptyMVar
  let worker = (writeChan ready () >> takeMVar gate) `finally` writeChan finished ()
      twice ch = readChan ch >> readChan ch
  coordinator <- forkFinally (runWorkers 2 worker :: IO (Either String ())) (putMVar done)
  twice ready
  killThread coordinator
  stopped <- timeout 2000000 (takeMVar done)
  clean <- timeout 2000000 (twice finished)
  blocked <- isEmptyMVar gate
  pure (maybe False isLeft stopped && clean == Just () && blocked)

-- Numerical checks on the displayed construction only.
checkPencils :: Pencils.Diagram -> Bool
checkPencils d =
  let pts = Pencils.markedPoints d
      a = Pencils.horizontalPencil d
      b = Pencils.verticalPencil d
      on p (c,r) = abs (dist2 p c - r) <= 1.0e-9
      covers cs p = length (filter (on p) cs) == 1
      eight c = length (filter (\p -> on p c) pts) == 8
      perpendicular (x,r) (y,s) = let delta = dist2 x y in abs (delta*delta-r*r-s*s) <= 1.0e-9
  in length (nub pts) == 32 && length a == 4 && length b == 4
     && all (covers a) pts && all (covers b) pts && all eight (a ++ b)
     && and [perpendicular x y | x <- a, y <- b]

intersectionChecks :: [Check]
intersectionChecks =
  let line y = interLC (-2,y) (2,y) (0,0) 1
      ll = interLL (0,0) (1,0)
      diameter r = interLC (-1,0) (1,0) (0,0) r == Right (Secant (-r,0) (r,0))
      chordOk = case line 0.6 of
        Right (Secant a b) -> let onBoth (x,y) = y == 0.6 && abs (x*x+y*y-1) < 1.0e-15
                               in fst a < fst b && onBoth a && onBoth b
        _ -> False
  in [ check "each of the eight circles contains eight marked points in orthogonal pencils"
         (fmap checkPencils Pencils.constructDiagram == Right True)
     , check "parallel coincident and degenerate lines are distinct"
         (ll (0,1) (1,1) == Left ParallelLines && ll (2,0) (3,0) == Left CoincidentLines &&
          ll (0,0) (0,0) == Left DegenerateLine)
     , check "a small determinant still gives a true intersection"
         (ll (0,1.0e-22) (1,-1.0e-22) == Right (0.5,0))
     , check "no false circle intersections"
         (line 2 == Left NoIntersection && line (1+2**(-52)) == Left NoIntersection &&
          line 1 == Right (Tangent (0,1)) && (line 1 >>= chordEnds) == Left NoSecondIntersection)
     , check "secant endpoints satisfy both equations" chordOk
     , check "diameters stay representable across the double range" (all diameter [1.0e-200,1,1.0e200])
     , check "projection is independent of line scale"
         (projectOntoLine (1,1) (0,0) (1.0e-12,0) == Right (1,0) &&
          projectOntoLine (0,1) (0,0) (0,0) == Left DegenerateLine)
     , check "undefined triangle centers are rejected at any scale"
         (circumcenter (0,0) (1,0) (2,0) == Left DegenerateTriangle &&
          circumcenter (0,0) (2.0e-160,0) (0,2.0e-160) == Right (1.0e-160,1.0e-160) &&
          excenters (1,0) (1,0) (0,1) == Left DegenerateTriangle)
     , check "inversion distinguishes the pole and line images"
         (invertPoint (0,0) 1 (0,0) == Left InversionPole &&
          invertCircle (0,0) 1 ((1,0),1) == Left LineImage &&
          invertPoint (0,0) 1 (1.0e-12,0) == Right (1.0e12,0))
     , check "a nearly radial Poincare geodesic is still circular"
         (case poincareGeodesic (0.2,0) (0.3,1.0e-11) of
            Right (OrthogonalCircle _ _) -> True
            _ -> False)
     , check "a true diameter and a point outside the disk are distinct"
         (poincareGeodesic (0.2,0) (-0.5,0) == Right Diameter &&
          poincareGeodesic (1,0) (0,0) == Left OutsideUnitDisk)
     , check "nearest intersection at large scale"
         (interLCNextTo (1.0e200,0) (0,0) (1,0) (0,0) 1 == Right (1,0))
     ]

manifoldChecks :: [Check]
manifoldChecks =
  let b1 = (defaultBlobSpec 42)
             { blobDents = [LocalDent (0.5 * pi) 0.35 0.45, LocalDent (1.5 * pi) 0.30 0.45] }
      b2 = defaultBlobSpec 43
      deepDent = (defaultBlobSpec 7)
             { blobAspect = (1.0, 1.0), blobMinRadius = 0.28
             , blobDents = [LocalDent 0.0 5.0 0.5] }
      circleDual r th = (constD r * cos th, constD r * sin th)
      mkTub r eps = TubularSpec (circleDual r) (0.0, 2.0 * pi) True eps 96 [0.0, 1.0]
                      inkBlack inkBlack inkBlack inkBlack
      homSp = defaultHomotopySpec (\t -> (t, 4.0 * t * (1.0 - t))) (\t -> (t, -3.2 * t * (1.0 - t)))
      tsSp = TangentSpaceSpec
               (\u v -> (u, v, constD 0.4 - constD 0.25 * u * u - constD 0.18 * v * v))
               (-1.5, 1.5) (-1.5, 1.5) (16, 16) (0.2, -0.1)
               (\t -> (constD 0.2 + t, constD (-0.1) + constD 0.6 * t))
               (-0.8, 0.8) 0.9 0.7 (cameraFrom (2.5, -2.5, 2.0) (0.0, 0.0, 0.0) 32.0)
  in [ check "smoothBlob is bitwise deterministic per seed and varies across seeds"
         (blobPoints b1 == blobPoints b1 && blobPoints b1 /= blobPoints b2)
     , check "smoothBlob enforces positive radial floor with deep dents"
         (all (\(x, y) -> sqrt (x * x + y * y) >= 0.279) (blobPoints deepDent)
          && blobContains deepDent (0.0, 0.0))
     , check "tubularNeighborhood measures exact circle curvature and checks injectivity"
         (case (checkTubular (mkTub 2.0 0.5), checkTubular (mkTub 2.0 2.5)) of
            (Right okC, Right badC) ->
              abs (tcMaxCurvature okC - 0.5) < 1.0e-8
              && tcLocalInjective okC && tcGlobalInjective okC
              && not (tcLocalInjective badC)
            _ -> False)
     , check "homotopyFamily fixes endpoints for every s in [0,1]"
         (all (\sVal -> evalHomotopy homSp 0.0 sVal == (0.0, 0.0)
                        && evalHomotopy homSp 1.0 sVal == (1.0, 0.0))
              [0.0, 0.2, 0.5, 0.8, 1.0])
     , check "tangentSpaceScene tangent vector is orthogonal to exact Dual normal"
         (case evalTangentFrame tsSp of
            Right (_, _, _, (nx, ny, nz), (vx, vy, vz)) ->
              abs (nx * vx + ny * vy + nz * vz) < 1.0e-12
            Left _ -> False)
     ]

sketchChecks :: [Check]
sketchChecks =
  let st1 = sketchExcalidraw 42
      st2 = sketchExcalidraw 43
      stZero = (sketchExcalidraw 42) { skRoughness = 0.0, skStrokePasses = 1 }
      rectCmds = [C.MoveTo (0.0, 0.0), C.LineTo (40.0, 0.0), C.LineTo (40.0, 30.0), C.LineTo (0.0, 30.0), C.ClosePath]
      rectItem = C.Path2DItem rectCmds (Just inkBlack) C.FillNonZero (Just (strokeOf inkBlack 1.0))
      outerSq  = [(0.0, 0.0), (40.0, 0.0), (40.0, 40.0), (0.0, 40.0)]
      innerSq  = [(14.0, 14.0), (26.0, 14.0), (26.0, 26.0), (14.0, 26.0)]
      stHole   = (sketchExcalidraw 7) { skRoughness = 0.0, skHachureAngle = 0.0, skHachureGap = 2.0, skFillStyle = SketchFillHachure }
      hCmds    = hachureFillRings stHole 1 [outerSq, innerSq]
      square a b = [(a,a), (b,a), (b,b), (a,b)]
      zig = stHole { skFillStyle = SketchFillZigZag, skHachureGap = 4 }
      joins = hachureFillRings zig 1 [square 0 12, square 4 8]
      crossesHole (C.MoveTo (x,y) : C.LineTo (u,v) : rest) =
        let ts = [0.01, 0.02 .. 0.99]
            inside z = z > 4 && z < 8
            hits t = inside (x + (u-x)*t) && inside (y + (v-y)*t)
        in any hits ts || crossesHole rest
      crossesHole (_ : rest) = crossesHole rest
      crossesHole [] = False
      dense = hachureFillRings (stHole { skHachureGap = 1 }) 1 [[(0,0), (10,0), (10,500), (0,500)]]
      midPts (C.MoveTo (x0, y0) : C.LineTo (x1, y1) : rest) = ((0.5 * (x0 + x1), 0.5 * (y0 + y1))) : midPts rest
      midPts (_ : rest) = midPts rest
      midPts [] = []
      mids = midPts hCmds
      outsideHole (mx, my) = mx < 13.9 || mx > 26.1 || my < 13.9 || my > 26.1
      ov = C.Overlay2DLayer Nothing C.FillNonZero 1.0
             [C.OverlayGroup (C.Overlay2DLayer Nothing C.FillNonZero 1.0 [C.OverlayPath rectItem])]
      ovSk = sketchOverlay st1 ov
      closedPass cs = length [() | C.MoveTo _ <- cs] == 1 && last cs == C.ClosePath
      roundArc = [C.MoveTo (0,0), C.ArcTo 10 10 0 False True (20,0)]
      island = hachureFillRings stHole 1 [square 0 30, square 6 24, square 10 20]
      disjoint = hachureFillRings zig 1 [square 0 12, square 20 32]
      rotated = hachureFillRings (stHole {skFillStyle = SketchFillCrossHatch,
                                          skHachureAngle = 45}) 1 [square 0 20]
      along f g (C.MoveTo (x,y) : C.LineTo (u,v) : rest) =
        (f (u-x) (v-y) && g (x,y) (u,v)) || along f g rest
      along f g (_ : rest) = along f g rest
      along _ _ [] = False
      diagonal sign dx dy = abs (dx - sign * dy) < 1e-8
      anyPair _ _ = True
      hasGroup (C.OverlayGroup _) = True
      hasGroup _ = False
      neutral = (sketchGlyph 7) {skGlyphJitter=0,skRoughness=0,skGlyphMode=GlyphOutlineOnly}
      contours = [[C.MoveTo (0,y),C.LineTo (6,2),C.LineTo (8,5),C.ClosePath] | y <- [0,4]]
      tips cs = [pt | C.MoveTo pt <- cs]
      unchanged = [tips (C.pathCmds it) | C.OverlayPath it <- sketchGlyphOutlines neutral (0,0) 20 inkBlack contours]
  in [ check "disabling jitter and roughness preserves glyph origins at different descents"
         (unchanged == map tips contours)
     , check "sketchPathItem is bitwise deterministic per seed and varies across seeds"
         (sketchPathItem st1 1 rectItem == sketchPathItem st1 1 rectItem
          && sketchPathItem st1 1 rectItem /= sketchPathItem st2 1 rectItem)
     , check "sketchSegment with zero roughness preserves exact endpoints"
         (sketchSegment stZero 1 (1.0, 2.0) (9.0, 5.0) == [[C.MoveTo (1.0, 2.0), C.LineTo (9.0, 5.0)]])
     , check "hachureFillRings excludes interior hole via even-odd scanlines"
         (not (null mids) && all outsideHole mids)
     , check "ZigZag connecting strokes stay out of the square hole"
         (not (null joins) && not (crossesHole joins))
     , check "dense hatching reaches the last scanline"
         ([y | C.MoveTo (_, y) <- dense] == [0.5, 1.5 .. 499.5])
     , check "a closed path stays closed with a single pen start per pass"
         (all closedPass (sketchPolygon st1 2 (square 0 12)))
     , check "sketch arcs retain the elliptical sweep"
         (all (any (\p -> case p of C.LineTo (_,y) -> abs y > 8; _ -> False))
          (sketchPath st1 2 roundArc))
     , check "a hole's island owns its own hatch"
         ((15,15) `elem` midPts island && not ((15,9) `elem` midPts island))
     , check "disjoint components cannot be joined across empty space"
         (not (along anyPair (\(x,_) (u,_) -> min x u < 20 && max x u > 12) disjoint))
     , check "cross-hatching follows both rotated directions"
         (all (\s -> along (diagonal s) anyPair rotated) [-1,1])
     , check "sketchSegment generates exact multi-stroke pass count"
         (length (sketchSegment st1 3 (0.0, 0.0) (50.0, 0.0)) == 2)
     , check "sketchOverlay preserves nested OverlayGroup structure"
         (any hasGroup (C.overlayNodes ovSk))
     ]

-- Each row is rendered in a single overlay. No outline may hide a bad clip.
regionProbe :: C.Draw (C.Box2D,Bool)
regionProbe = do
  let rectangle a b c d = C.regionFromPath C.FillNonZero (C.AssetFlattenSpec 12)
        [C.MoveTo (a,b),C.LineTo (c,b),C.LineTo (c,d),C.LineTo (a,d),C.ClosePath]
      pen = (sketchExcalidraw 35) {skHachureAngle=0,skHachureGap=4,skHachureWidth=5,
                                  skRoughness=0.8,skBowing=1.5}
      draw kind = sketchRegion (pen {skFillStyle=kind}) 8 (Just inkBlack) Nothing
      example (x,op) = do
        lhs <- rectangle (x+5) 80 (x+31) 120
        rhs <- rectangle (x+19) 80 (x+45) 120
        C.regionBool op lhs rhs >>= draw SketchFillZigZag
  row <- mapM example (zip [0,54,108,162] [C.RegionUnion,C.RegionIntersect,C.RegionDifference,C.RegionXor])
  outer <- rectangle 6 6 94 66
  hole <- rectangle 18 18 82 54
  island <- rectangle 34 28 66 44
  rim <- C.regionBool C.RegionDifference outer hole
  nested <- C.regionBool C.RegionUnion rim island >>= draw SketchFillCrossHatch
  left <- rectangle 106 8 138 60
  right <- rectangle 174 8 206 60
  bridge <- rectangle 130 33 182 35
  lobes <- C.regionBool C.RegionUnion left right
  connected <- C.regionBool C.RegionUnion lobes bridge
  narrow <- draw SketchFillHachure connected
  empty <- C.regionBool C.RegionXor outer outer >>= draw SketchFillHachure
  unpainted <- sketchRegion pen 3 Nothing Nothing connected
  let nodes = concat row ++ nested ++ narrow
      clipped (C.OverlayGroup (C.Overlay2DLayer (Just clip) C.FillEvenOdd 1 [C.OverlayPath hatch])) =
        not (null clip) && not (null (C.pathCmds hatch)) && C.pathStroke hatch == Just (strokeOf inkBlack 5)
      clipped _ = False
  panel <- C.renderOverlay (C.Viewport 220 128) (C.Overlay2DLayer Nothing C.FillNonZero 1 nodes)
  pure (panel, length nodes == 6 && all clipped nodes && null empty && null unpainted)

regionOutput :: FilePath -> IO Bool
regionOutput socket = do
  out <- lookupEnv "MATHDRAW_LAB_ARTIFACTS"
  result <- C.runMathDraw socket $ C.withScope C.ReleaseAll $ do
    (panel,ok) <- regionProbe
    case out of
      Nothing -> pure ()
      Just dir -> do
        let path ext = dir ++ "/regions." ++ ext
        _ <- C.shipoutPdf (path "pdf") (C.PdfSpec C.PdfPreferEmbedded Nothing) panel
        C.shipoutSvg (path "svg") C.defaultSvgSpec panel
    pure ok
  either (fail . show) pure result

-- Use the installed face index as well as the file for CJK collections.
fixtureFont :: String -> IO C.FontSpec
fixtureFont family = do
  match <- readProcess "fc-match" ["-f","%{file}\n%{index}\n%{family}",family ++ ":style=Bold"] ""
  case lines match of
    [path,idx,families] | family `elem` splitFamilies families ->
      pure (C.FontSpec (C.FontFile path) (read idx) [])
    _ -> fail ("Missing exact font family for " ++ family)
  where
    splitFamilies value = case break (== ',') value of
      (name,[]) -> [name]
      (name,_:rest) -> name : splitFamilies rest

neutralPen :: SketchStyle
neutralPen = (sketchGlyph 28) {skGlyphMode=GlyphOutlineOnly,skGlyphJitter=0,skRoughness=0}

shapedText :: FilePath -> IO Bool
shapedText socket = do
  cjk <- fixtureFont "Noto Sans CJK SC"
  hebr <- fixtureFont "Noto Sans Hebrew"
  let spec face script dir = C.TextSpec face (C.ShapingSpec [] Nothing (Just script) (Just dir)) 20
      latin = spec (C.FontSpec C.BundledFont 0 []) "Latn" C.LeftToRight
      checkGlyphs (ts,msg) = do
        run <- C.shapeText ts msg
        paths <- C.glyphRunOutlines run
        (metrics,nodes) <- sketchText neutralPen PerGlyph ts (0,0) inkBlack msg
        let actual = [C.pathCmds it | C.OverlayPath it <- nodes]
        pure (not (null actual) && actual == filter (not . null) paths && metrics == C.glyphRunMetrics run)
  result <- C.runMathDraw socket $ do
    glyphs <- mapM checkGlyphs [(latin,"  gyp "), (spec cjk "Hans" C.LeftToRight,"手绘数学"),
                               (spec hebr "Hebr" C.RightToLeft,"מתמטיקה")]
    blank <- sketchText neutralPen JoinedRun latin (12,14) inkBlack "   "
    let (metrics,nodes) = blank
    pure (and glyphs && null nodes && C.inkBounds metrics == Nothing && fst (C.textAdvancePt metrics) > 0)
  either (fail . show) pure result

joinedArabic :: FilePath -> IO Bool
joinedArabic socket = do
  face <- fixtureFont "Noto Naskh Arabic"
  let spec script = C.TextSpec face (C.ShapingSpec [] (Just "ar") script (Just C.RightToLeft)) 20.5
      phrase = "الرياضيات والهندسة"
      arabic = spec (Just "Arab")
      pen = (sketchTitleHatch 72) {skStrokePasses=1,skHachureGap=1.5}
      draw st ts = sketchText st JoinedRun ts (10,30) inkBlack
      checkRun msg = do
        run <- C.shapeText arabic msg
        let metrics = C.glyphRunMetrics run
            (l,b,_,t) = maybe (0,0,0,0) id (C.inkBounds metrics)
        asset <- C.assetGlyphRun inkBlack run
        parts <- C.regionFromAsset (t-b) asset >>= C.regionComponents
        let rings = concatMap (\r -> C.profileOuter r : C.profileHoles r) parts
            positions = [(10+(l+x),30+(b+y)) | ring <- rings, (x,y) <- ring]
        shaped <- draw neutralPen arabic msg
        auto <- draw neutralPen (spec Nothing) msg
        let neutral = case snd shaped of
              [C.OverlayPath it] -> C.pathFillRule it == C.FillEvenOdd
                && [q | c <- C.pathCmds it, q <- endpoints c] == positions
                && length (filter (== C.ClosePath) (C.pathCmds it)) == length rings
              _ -> False
        pure (neutral && auto == shaped && fst shaped == metrics && not (null parts)
              && not (null (concatMap C.profileHoles parts)))
      endpoints (C.MoveTo p) = [p]
      endpoints (C.LineTo p) = [p]
      endpoints _ = []
  result <- C.runMathDraw socket $ do
    runs <- mapM checkRun [phrase,unwords (replicate 8 phrase),"  السَّلَامُ  "]
    (_,nodes) <- draw pen arabic phrase
    let clipsMatch = case nodes of
          [C.OverlayGroup layer,C.OverlayPath outline] ->
            C.overlayClip layer == Just (C.pathCmds outline) && C.overlayClipRule layer == C.FillEvenOdd
              && not (null (C.overlayNodes layer))
          _ -> False
    pure (and runs && clipsMatch)
  either (fail . show) pure result

formulaInk :: FilePath -> IO Bool
formulaInk socket = do
  let ts = C.TextSpec (C.FontSpec C.BundledFont 0 []) (C.ShapingSpec [] Nothing Nothing Nothing) 18
      bar = C.Path2DItem [C.MoveTo (3,4),C.LineTo (24,4)] Nothing C.FillNonZero (Just (strokeOf inkBlack 1))
  result <- C.runMathDraw socket $ do
    run <- C.shapeText ts "0"
    asset <- C.assetGlyphRun inkBlack run
    let stamp = C.StampedAsset2D 2 5 16 12 asset (Just steelBlue)
        formula = Formula (InkOnly 30 30) [FormulaGlyphs (0,18) inkBlack run,FormulaPath bar,FormulaStamp stamp]
    nodes <- sketchFormula neutralPen (8,6) 18 formula
    pure $ case nodes of
      [C.OverlayPath glyph,C.OverlayPath line,C.OverlayPath ink] ->
        not (null (C.pathCmds glyph)) && C.pathStroke line == C.pathStroke bar
          && C.pathCmds line == [C.MoveTo (11,10),C.LineTo (32,10)]
          && length (filter (== C.ClosePath) (C.pathCmds ink)) == 2
          && fmap C.strokeColor (C.pathStroke ink) == Just steelBlue
      _ -> False
  either (fail . show) pure result


pictureChecks :: [Check]
pictureChecks =
  let (exHi, eyHi, ezHi) = PR.sphericalEye 0.0 95.0 10.0
      (exLo, eyLo, ezLo) = PR.sphericalEye 90.0 (-95.0) 10.0
      rHi = sqrt (exHi * exHi + eyHi * eyHi)
      rLo = sqrt (exLo * exLo + eyLo * eyLo)
  in [ check "parseMathDelimiter detects single dollar math"
         (PG.parseMathDelimiter "$z = 0.4xy$" == Just "z = 0.4xy")
     , check "parseMathDelimiter detects double dollar math"
         (PG.parseMathDelimiter "$$x^2 + y^2$$" == Just "x^2 + y^2")
     , check "parseMathDelimiter leaves plain text untouched"
         (PG.parseMathDelimiter "plain label" == Nothing)
     , check "parseMathDelimiter ignores unclosed dollar signs"
         (PG.parseMathDelimiter "cost $5" == Nothing)
     , check "sphericalEye clamps north pole elevation away from 90 deg"
         (rHi > 0.20 && ezHi > 9.9 && ezHi < 10.0)
     , check "sphericalEye clamps south pole elevation away from -90 deg"
         (rLo > 0.20 && ezLo < -9.9 && ezLo > -10.0)
     ]

pureRegressions :: IO ()
pureRegressions = runChecks $ concat [geometryChecks, proofChecks, scalarChecks, domainChecks, fieldChecks, plotChecks,
  diffusionChecks, intersectionChecks, manifoldChecks, sketchChecks, pictureChecks,
  [ ioCheck "animation cancellation joins all workers" workerCancellation
  , ioCheck "interrupted formula does not shift replies" formulaSession ]]

runRegressions :: FilePath -> IO ()
runRegressions socket = do
  pureRegressions
  runChecks [ ioCheck "camera fits all four margins" (framing (200,200) [(3,0,0)])
            , ioCheck "fit includes all scenes and retreats behind geometry" (framing (300,140) [(5,4,14),(-1,-2,0)])
            , ioCheck "ribbon filaments reach their endpoint" ribbon
            , ioCheck "clipped automatic labels produce visible geometry" nestedLabel
            , ioCheck "sketchEuclid keeps the solid mapArrow head while hatching ordinary triangles" arrowMarker
            , ioCheck "invalid even-odd children produce a diagnostic" invalidBoundary
            , ioCheck "Boolean hatching clips wide strokes through holes and a narrow bridge" (regionOutput socket)
            , ioCheck "per-glyph placement preserves Latin CJK Hebrew and whitespace advance" (shapedText socket)
            , ioCheck "joined Arabic preserves counters marks and positions under script inference and repetition" (joinedArabic socket)
            , ioCheck "formula glyphs stroked rules and scaled stamps retain their layout and ink" (formulaInk socket)
            ]
  where
    drawing = renderEuclid . euclidScene (ptFigure themeTextbook) (-1,1,-1,1) (C.Viewport 200 200)
    invalidBoundary = do
      result <- C.runMathDraw socket (drawing [euFillEvenOdd inkBlack [euSegment inkBlack 1 (0,0) (1,0)]])
      pure $ case result of
        Left (C.DrawError "LAB_EVEN_ODD" _) -> True
        _ -> False
    withDrawing action = do
      dir <- getTemporaryDirectory
      let open = do
            (path,h) <- openBinaryTempFile dir "euclid.svg"
            hClose h
            pure path
          render path items = do
            let content = [euClipCircleIn (0,0) 1 [euClipCircleIn (0,0) 0.9 items]]
            result <- C.runMathDraw socket (drawing content >>= C.shipoutSvg path C.defaultSvgSpec)
            either (fail . show) pure result
            BS.readFile path
      bracket open removeFile (action . render)
    nestedLabel = withDrawing $ \render -> do
      blank <- render []
      label <- render [euAutoLabel 1 inkBlack (0,0) "A"]
      pure (BS.length label > BS.length blank)
    arrowMarker = withDrawing $ \render -> do
      let spec = (defaultMapArrow (-0.65, 0.25) (0.78, 0.05))
                   { maBend = 0.26, maHeadSize = 0.20, maStrokeWidth = 1.15 }
          arrow = mapArrow spec
          (shaft, marker) = span isSegment arrow
          isSegment EuSegment{} = True
          isSegment _ = False
          style mode = (sketchExcalidraw 88)
            { skRoughness = 0.09, skBowing = 0.85, skStrokePasses = 2
            , skFillStyle = mode, skHachureGap = 0.18, skHachureWidth = 0.65, skNoiseFreq = 2.6 }
          sameHead mode = do
            let sketch = sketchEuclid (style mode)
            expected <- render (sketch shaft ++ marker)
            actual <- render (sketch arrow)
            pure (expected == actual)
          triangle = euFillPolygon (maColor spec) [(0,0),(-0.2,0.084),(-0.2,-0.084)]
          hatching = sketchEuclid ((style SketchFillHachure) {skHachureGap = 0.04}) [triangle]
      blank <- render []
      headOnly <- render marker
      intact <- mapM sameHead [SketchFillHachure, SketchFillCrossHatch, SketchFillZigZag, SketchFillSolid]
      pure (headOnly /= blank && not (null shaft) && and intact && not (null hatching) && all isSegment hatching)
    framing (width,height) centers = do
      let cam = (cameraFrom (0,0,10) (0,0,0) 35) {C.camOrthoHalfHeight=Just 5}
          vp = C.Viewport width height
          obj center = solid (matteMaterial (rgb 1 0 0)) (C.SilhouetteSpec Nothing Nothing) (sphereAt center 1 16 8)
          inside (Just m) =
            let (x0,y0) = C.smInkMin m
                (x1,y1) = C.smInkMax m
            in minimum [x0,y0,width-x1,height-y1] >= 9.999 && not (C.smBehindCamera m)
          inside Nothing = False
      got <- C.runMathDraw socket $ do
        scenes <- mapM (\p -> scene3d [obj p]) centers
        fit <- fitOrthoCamera 10 vp cam scenes
        mapM (C.measureScene fit vp) scenes
      pure $ either (const False) (all inside) got
    ribbon = do
      let spec n = DiffusionRibbonSpec (0,1,0,1) (\u -> (u,1)) (\u -> (u,0)) (\_ _ -> 0) [] [] defaultGridBudget (n,5) 0.8 2
          reach sc = maximum [u | node <- C.sceneCurves sc, (u,_,_) <- C.curvePoints (C.curveGeometry node)]
      got <- C.runMathDraw socket (mapM (fmap reach . buildDiffusionRibbonScene . spec) [40,64,220])
      pure (got == Right [1,1,1])
