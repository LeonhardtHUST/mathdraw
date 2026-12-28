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
import MathDraw.Lab
import MathDraw.Lab.Formula
import qualified MathDraw.Lab.Internal.Grid as G
import qualified MathDraw.Lab.Internal.Plot2D as P
import MathDraw.Lab.Internal.Workers (runWorkers)
import System.Directory (getTemporaryDirectory, removeFile)
import System.IO (openBinaryTempFile, hClose)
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
                      in satisfied s (PredConcyclic r1 r2 r3 r4) == Right False
  in [ check "exact nonzero determinant cannot prove collinearity" (not (isProved (provePredicate sc (PredCollinear a b c))))
     , check "different sub-micron distances remain unequal" (not (isProved (provePredicate lengths (PredEqualDist w x y z))))
     , check "distinct finite constants stay distinct" (not (isProved (provePredicate offset (PredEqualDist h l h n))))
     , check "constant equations still have residuals" (isLeft (constant 2) && fmap srMaxResidual (constant 1) == Right 0)
     , check "nonfinite constraints fail in either order" (all (isLeft . solve . flip addConstraints s0) [[pin,bad],[bad,pin]])
     , check "inconsistent pins obey configured tolerance" (isLeft (solve (addConstraints [pin,CFixScalar v 1.0e-6] s0)))
     , check "point outside the scene fails safely" (isLeft (solve (addConstraint (CFixPoint c (0,0)) s0)))
     , check "same index with a different declaration cannot alias" (isLeft (solve (addConstraint (CFixPoint foreignPoint (0,0)) triangle)))
     , check "containment ignores winding" (all ((== Right True) . satisfied triangle) [PredInTriangle m p q t, PredInTriangle m p t q])
     , check "degenerate triangle has no interior" (satisfied flat (PredInTriangle u i j k) == Right False)
     , check "bow ties are not convex" (satisfied crossed (PredConvex [h1,h2,h3,h4]) == Right False)
     , check "no negative solved circle radius" (isLeft (solve negativeCircle))
     , check "internal tangency requires two different circles"
         (map (satisfied circles . PredTangentInt outer) [copy,inner] == [Right False,Right True])
     , check "a zero-radius point is not tangent to a circle"
         (satisfied circles (PredTangentExt outer dot) == Right False)
     , check "concyclicity rejects a noncyclic shape at every scale"
         (all noncyclic [1,1.0e-7,1.0e-100])
     , check "convex polygons require area and accept either winding" (map (satisfied triangle . PredConvex) [[],[p,q],[p,q,t],[p,t,q]] == map Right [False,False,True,True])
     ]

proofChecks :: [Check]
proofChecks =
  let (sc,a,b,c,d) = points4 addFixedPoint (0,0) (1,0) (2,0) (3,0)
      (squareSc,w,x,y,z) = points4 addFixedPoint (0,0) (1,0) (1,1) (0,1)
      (sf,p,q,r) = points3 addFreePoint (0,0) (1,0) (0,1)
      equal = PredEqualDist p q p r
      dist = CEqualExpr (ExprDist p q) (ExprDist p r)
      cannot pr = not (isProved pr) && "MathDraw Lab Prover can not prove it now" `isPrefixOf` prSummary pr
      testRatio k = provePredicate (addConstraint (CRatioEq p q p r k) sf) equal
      unequal len =
        let (points,h,i,j) = points3 addFixedPoint (0,0) (len,0) (0,len*2)
        in cannot (provePredicate points (PredEqualDist h i h j))
      contradiction = addConstraint (CEqualExpr (ExprConst 1) (ExprConst 2)) sf
      (stray,_) = addFreePoint (0,23) emptyScene
  in [ check "zero circle determinant needs nondegenerate points" (cannot (provePredicate sc (PredConcyclic a b c d)))
     , check "fixed unit square lies on a circle" (isProved (provePredicate squareSc (PredConcyclic w x y z)))
     , check "unsupported predicates warn" (cannot (provePredicate sc (PredInTriangle a b c d)))
     , check "proof rejects nonfinite inputs" (cannot (testRatio (0/0)) && cannot (testRatio (1/0)))
     , check "exact squares beyond floating point range" (all unequal [1.0e-200,1.0e200])
     , check "inconsistent constant hypotheses must not prove reflexivity"
         (cannot (provePredicate contradiction (PredEqualDist p q p q)))
     , check "exact ratio keeps adjacent doubles distinct" (isProved (testRatio 1) && cannot (testRatio (1 + 2 ** (-52))))
     , check "distance expression is an active hypothesis" (isProved (provePredicate (addConstraint dist sf) equal))
     , check "unbound variables cannot prove reflexivity" (cannot (provePredicate sf (PredEqualDist p stray p stray)))
     , check "solved point lookup checks its scope" (isLeft (solve sc >>= flip solvedPoint stray))
     , check "undefined expression fails at readout"
         (isLeft (solve sc >>= flip geometricSolveValue (ExprDiv (ExprConst 0) (ExprConst 0))))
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
  in [ check "auto-range preserves continuous steep data" (length (sample (*3000) (0,1)) == 1)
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

pureRegressions :: IO ()
pureRegressions = runChecks $ concat [geometryChecks, proofChecks, fieldChecks, plotChecks,
  diffusionChecks, intersectionChecks,
  [ ioCheck "animation cancellation joins all workers" workerCancellation
  , ioCheck "interrupted formula does not shift replies" formulaSession ]]

runRegressions :: FilePath -> IO ()
runRegressions socket = do
  pureRegressions
  runChecks [ ioCheck "camera fits all four margins" (framing (200,200) [(3,0,0)])
            , ioCheck "fit includes all scenes and retreats behind geometry" (framing (300,140) [(5,4,14),(-1,-2,0)])
            , ioCheck "ribbon filaments reach their endpoint" ribbon
            , ioCheck "clipped automatic labels produce visible geometry" nestedLabel
            , ioCheck "invalid even-odd children produce a diagnostic" invalidBoundary
            ]
  where
    drawing = renderEuclid . euclidScene (ptFigure themeTextbook) (-1,1,-1,1) (C.Viewport 200 200)
    invalidBoundary = do
      result <- C.runMathDraw socket (drawing [euFillEvenOdd inkBlack [euSegment inkBlack 1 (0,0) (1,0)]])
      pure $ case result of
        Left (C.DrawError "LAB_EVEN_ODD" _) -> True
        _ -> False
    nestedLabel = do
      dir <- getTemporaryDirectory
      let open = do
            (path,h) <- openBinaryTempFile dir "clipped-label.svg"
            hClose h
            pure path
          render path items = do
            let content = [euClipCircleIn (0,0) 1 [euClipCircleIn (0,0) 0.9 items]]
            result <- C.runMathDraw socket (drawing content >>= C.shipoutSvg path)
            either (fail . show) pure result
            BS.readFile path
      bracket open removeFile $ \file -> do
        blank <- render file []
        label <- render file [euAutoLabel 1 inkBlack (0,0) "A"]
        pure (BS.length label > BS.length blank)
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
