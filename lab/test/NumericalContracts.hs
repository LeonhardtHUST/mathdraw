-- Public-entry numerical regressions which do not need a rendering daemon.
module NumericalContracts (runNumericalContracts) where

import Control.Monad (unless)
import Data.Either (isLeft)
import MathDraw.Core.Dual (Dual (..), constD, dualDeriv)
import qualified MathDraw.Lab as L

expect :: String -> Bool -> IO ()
expect label value = do
  unless value (fail label)
  putStrLn ("  [PASS] " ++ label)

runNumericalContracts :: IO ()
runNumericalContracts = do
  differentialChecks
  differentialRangeChecks
  frameChecks
  samplingChecks
  streamlineChecks

differentialChecks :: IO ()
differentialChecks = do
  let deriv = L.checkedDerivative
      reject f x = isLeft (deriv f x)
      approx a b = abs (a-b) < 1e-12
  expect "legacy display pole retained, strict pole not silently zero"
    (dualDeriv (sqrt (Dual 0 1)) == 0 && reject sqrt 0)
  expect "inverse trig and hyperbolic endpoints rejected"
    (and [reject asin 1,reject acos (-1),reject acosh 1,reject atanh 1,reject atanh (-1)])
  expect "open-domain, nonfinite and nondifferentiable inputs rejected"
    (and [reject log (-1),reject sqrt (-1),reject abs 0,reject signum 0,reject id (1/0)])
  expect "zero slope is not proof of local constancy"
    (reject (\x -> sqrt (x*x)) 0 && reject (\x -> (-2) ** (1+x*x)) 0)
  expect "structurally constant valid endpoint and integer power remain usable"
    (deriv (const (sqrt 0)) 1 == Right (0,0) && deriv (\x -> x ** 3) (-2) == Right (-8,12))
  expect "strict regular interior square-root slope" (deriv sqrt 4 == Right (2,0.25))
  expect "undefined endpoint surface normal versus analytic one-sided limit"
    (isLeft (L.surfacePointNormalChecked (\u v -> (u,v,sqrt u)) 0 0)
      && case L.surfacePointNormalChecked (\u v -> (u,v,sqrt u)) 0.25 0 of
           Right ((_,_,h),(x,y,z)) -> approx h 0.5 && approx x (-sqrt 0.5) && y == 0 && approx z (sqrt 0.5)
           _ -> False)

relativeSlope :: (L.CheckedDual -> L.CheckedDual) -> Double -> Double -> Bool
relativeSlope f x expected = case L.checkedDerivative f x of
  Right (_,d) -> abs (d/expected - 1) < 2e-13
  Left _ -> False

differentialRangeChecks :: IO ()
differentialRangeChecks = do
  let d = L.checkedDerivative
      close = relativeSlope
      tiny = encodeFloat 1 (-1074) :: Double
      constant = L.checkedConstant
  expect "large inverse hyperbolic slopes survive squared-scale overflow"
    (close (\x -> asinh (1e200*x)) 1 1 && close (\x -> acosh (1e200*x)) 1 1
      && close (\x -> asinh (1e200*x)) (-1) 1)
  expect "arctangent derivative remains representable through large input scaling"
    (close (\x -> atan (1e200*x)) 1 1e-200 && close (\x -> atan (1e200*x)) (-1) 1e-200)
  expect "inverse hyperbolic surface normal follows derivative, not a false flat chart"
    (case L.surfacePointNormalChecked (\u v -> (u,v,asinh (1e200*u))) 1 1 of
       Right (_, (nx,ny,nz)) -> ny == 0 && abs (nx+sqrt 0.5) < 1e-12 && abs (nz-sqrt 0.5) < 1e-12
       Left _ -> False)
  expect "quotient derivative does not cancel due to its rounded primal value"
    (let k = 1/3 :: Double
         target = fromRational ((toRational k * 3 - 1)/9)
     in close (\t -> (1+constant k*t)/(3+t)) 0 target)
  expect "two rounded-away derivative products combine to a representable subnormal"
    (d (\t -> (0.5+constant tiny*t)*(0.5+constant tiny*t)) 0 == Right (0.25,tiny))
  expect "cancelling product derivatives may be finite even when each term overflows"
    (case d (\t -> (1e150+1e160*t)*(1e150-1e160*t)) 0 of
       Right (v,0) -> abs (v/1e300-1) < 1e-12
       _ -> False)
  expect "real integer power derivatives retain both signs and extreme scales"
    (close (\x -> (1e300*x)**(-1)) 1 (-1e-300)
     && close (\x -> (-1e300*x)**(-1)) 1 1e-300
     && close (\t -> (1e-100+1e300*t)**(3+t)) 0 3e100)
  expect "subnormal powers and exponentials do not amplify rounded values into bad slopes"
    (close (\t -> (2e-108+1e300*t)**3) 0 1.2e85
     && close (\t -> exp (-744.5+1e300*t)) 0 ((1e300*exp(-372.25))*exp(-372.25)))
  expect "saturated tanh retains its local derivative, including large incoming scales"
    (close (\x -> tanh (25*x)) 1 (100*exp(-50)/(1+exp(-50))^ (2::Int))
     && close (\x -> tanh (400+1e300*x)) 0 ((4*1e300*exp(-400))*exp(-400)))
  expect "nonzero local quantities lost completely to zero are explicit errors"
    (d (\t -> (1e-200*t)/1e200) 1 == Left L.UnrepresentableDifferential
     && d (\t -> exp (-800+1e300*t)) 0 == Left L.UnrepresentableDifferential
     && d (\t -> constant tiny*t) 0.25 == Left L.UnrepresentableDifferential
     && d atan 1e200 == Left L.UnrepresentableDifferential)

frameChecks :: IO ()
frameChecks = do
  let yz s t u v = (0,s*u,t*v)
      scales = [(1,1),(1e-7,1e-7),(1e-200,1e-200),(1e200,1e200),(1e-200,1e200),(-1e200,1e-200)]
      normal s t = (signum s*signum t,0,0)
      frame f = L.evalTangentFrame $ L.TangentSpaceSpec f (-1,1) (-1,1) (4,4) (0,0)
                (\x -> (x,0)) (-1,1) 1 1 (L.cameraFrom (1,2,3) (0,0,0) 30)
      compat (s,t) = snd (L.surfacePointNormal (yz (constD s) (constD t)) 0 0) == normal s t
      strict (s,t) = fmap snd (L.surfacePointNormalChecked (yz (L.checkedConstant s) (L.checkedConstant t)) 0 0)
                     == Right (normal s t)
  expect "resolved displayed normals invariant to Jacobian units and orientation" (all compat scales)
  expect "checked normals withstand cross-product overflow, underflow and reflection" (all strict scales)
  expect "rank-one and unresolved near-parallel Jacobians are not regular"
    (L.surfacePointNormalChecked (\u v -> (u+v,0,0)) 0 0 == Left (L.InvalidSurfaceFrame L.RankDeficient)
     && L.surfacePointNormalChecked (\u v -> (u+v,1e-16*v,0)) 0 0 == Left (L.InvalidSurfaceFrame L.RankUnresolved))
  expect "tangent frame uses raw partials, not a previously substituted display normal"
    (isLeft (frame (\u v -> (u+v,0,0))) && case frame (yz 1e-200 1e-200) of
       Right (_,e1,e2,n,t) -> e1 == (0,1,0) && e2 == (0,0,1) && n == (1,0,0) && t == (0,1e-200,0)
       _ -> False)

samplingChecks :: IO ()
samplingChecks = do
  let probe = L.probeCurveSampling 240 1e-8
      carrier cycles x = cos (cycles*2*pi*x)
      severe (L.MidpointDeviation _ d) = d > 1.99
      severe _ = False
  expect "240 periodic oscillations invisible at endpoints detected at all 240 midpoints"
    (case probe (carrier 240) (0,1) of
       Right issues -> length issues == 240 && all severe issues
       _ -> False)
  expect "even the independent midpoint probe has aliases, never a proof of completeness"
    (probe (carrier 480) (0,1) == Right [])
  expect "nonfinite samples and unrepresentable midpoint reported"
    (case (probe (const (0/0)) (0,1),probe id (1,1+2.220446049250313e-16)) of
       (Right (L.NonFiniteInterval _: _),Right (L.UnresolvedInterval _: _)) -> True
       _ -> False)
  expect "sample limits validated; linear samples agree with their chords"
    (isLeft (L.withSampleIntervals 65537 (L.plot id (0,1)))
     && isLeft (L.probeCurveSampling 15 0 id (0,1)) && probe (\x -> 3*x+1) (0,1) == Right [])

streamlineChecks :: IO ()
streamlineChecks = do
  let stiff x _ = (-100*x,0)
      short = (L.defaultIntegrateSpec ((-100,100),(-1,1))) {L.intMaxSteps=1}
      observed = L.probeRK4Step 0.04 stiff (1,0)
      small = L.probeRK4Step 0.001 stiff (1,0)
  expect "display integrator still gives R(-4)=5; step doubling exposes instability"
    (last (L.streamPoints (L.integrateStreamline short stiff (1,0))) == (5,0)
      && case observed of
           Right ((x,0),d) -> abs (x-1/9) < 1e-12 && abs (d-44/9) < 1e-12
           _ -> False)
  expect "smaller steps resolve this test, without asserting a universal error bound"
    (case small of
       Right ((x,0),d) -> abs (x-exp (-0.1)) < 1e-8 && d < 1e-7
       _ -> False)
  expect "nonfinite intermediate stage and vanishing step are not accepted"
    (isLeft (L.probeRK4Step 0 stiff (1,0)) && isLeft (L.probeRK4Step (encodeFloat 3 (-1074)) stiff (1,0))
      && isLeft (L.probeRK4Step 8 (\_ _ -> (1e308,0)) (1,0)))
