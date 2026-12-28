-- Internal numerical engine for MathDraw.Lab.GeometricScene:
-- forward-mode dual numbers, Gaussian elimination with partial pivoting,
-- and multi-start Levenberg-Marquardt damped least squares.
module MathDraw.Lab.Internal.GeoSolver
  ( Dual (..)
  , dConst
  , dSqrt
  , dHypot
  , dHinge
  , dot
  , normInf
  , solveLinear
  , runLM
  , lcgStep
  , lcgUniforms
  , jitterVec
  ) where

import Data.List (maximumBy)
import Data.Ord (comparing)
import MathDraw.Lab.Internal.Numeric (finite)

-- ============================================================================
-- Forward-Mode Dual Numbers
-- ============================================================================

data Dual = Dual !Double !Double deriving (Show, Eq)

dConst :: Double -> Dual
dConst x = Dual x 0.0

instance Num Dual where
  Dual a da + Dual b db = Dual (a + b) (da + db)
  Dual a da - Dual b db = Dual (a - b) (da - db)
  Dual a da * Dual b db = Dual (a * b) (da * b + a * db)
  negate (Dual a da)    = Dual (-a) (-da)
  abs (Dual a da)       = Dual (abs a) (if a >= 0.0 then da else -da)
  signum (Dual a _)     = Dual (signum a) 0.0
  fromInteger n         = Dual (fromInteger n) 0.0

instance Fractional Dual where
  Dual a da / Dual b db = let q = a / b in Dual q ((da - q * db) / b)
  fromRational r        = Dual (fromRational r) 0.0

dSqrt :: Dual -> Dual
dSqrt (Dual a da)
  | a == 0 && da == 0 = dConst 0
  | otherwise    = let s = sqrt a in Dual s (da / (2.0 * s))

dHypot :: Dual -> Dual -> Dual
dHypot x@(Dual a _) y@(Dual b _)
  | not (finite a && finite b) = dConst (0/0)
  | m == 0 = dConst 0
  | otherwise = let u = x / dConst m
                    v = y / dConst m
                in dConst m * dSqrt (u*u + v*v)
  where m = max (abs a) (abs b)

-- Smooth hinge barrier: active only when v > 0 (penalizes violation).
dHinge :: Dual -> Dual
dHinge v@(Dual a da)
  | a <= 0 && finite a && finite da = dConst 0
  | otherwise = v

-- ============================================================================
-- Vector Helpers & Dense Linear Solver (Partial Pivoting)
-- ============================================================================

dot :: [Double] -> [Double] -> Double
dot u v = sum (zipWith (*) u v)

normInf :: [Double] -> Double
normInf [] = 0.0
normInf xs
  | all finite xs = maximum (map abs xs)
  | otherwise = 1/0

costSq :: [Double] -> Double
costSq r = 0.5 * dot r r

solveLinear :: [[Double]] -> [Double] -> Maybe [Double]
solveLinear aMat bVec = backSub <$> forwardElim (zipWith (\row b -> row ++ [b]) aMat bVec)

forwardElim :: [[Double]] -> Maybe [[Double]]
forwardElim [] = Just []
forwardElim rows =
  let (pivIdx, pivRow) = maximumBy (comparing (abs . head . snd)) (zip [0 :: Int ..] rows)
      pivVal = head pivRow
  in if abs pivVal < 1.0e-15 || not (finite pivVal)
       then Nothing
       else
         let rest = [r | (i, r) <- zip [0 :: Int ..] rows, i /= pivIdx]
             elim r =
               let f = head r / pivVal
               in zipWith (\rv pv -> rv - f * pv) (tail r) (tail pivRow)
         in (pivRow :) <$> forwardElim (map elim rest)

backSub :: [[Double]] -> [Double]
backSub = foldr step []
  where
    step row solved =
      let piv = head row
          coeffs = init (tail row)
          rhs = last row
          s = sum (zipWith (*) coeffs solved)
      in ((rhs - s) / piv) : solved

-- ============================================================================
-- Levenberg-Marquardt Damped Least Squares
-- ============================================================================

lmStep :: [Double] -> [[Double]] -> Double -> Maybe [Double]
lmStep r jCols lambda =
  let jtj = [[dot u v | v <- jCols] | u <- jCols]
      g   = [negate (dot col r) | col <- jCols]
      damped =
        [ [ if i == j then val + lambda * (max 1.0e-6 val + 1.0e-6) else val
          | (j, val) <- zip [0 :: Int ..] row ]
        | (i, row) <- zip [0 :: Int ..] jtj ]
  in solveLinear damped g

-- The residual is independent of the number of variables. Never reduce a
-- non-finite Jacobian or accept an invalid trial step.
runLM
  :: ([Double] -> [Double])
  -> ([Double] -> [[Double]])
  -> Int -> Double -> [Double] -> Maybe ([Double], Int)
runLM residual jacobian maxIter tol initial = go 0 1.0e-3 initial (residual initial)
  where
    go iter lambda x r
      | not (all finite x && all finite r && all (all finite) cols) = Nothing
      | normInf r <= tol = Just (x,iter)
      | iter >= maxIter || null x = Nothing
      | otherwise = case lmStep r cols lambda of
          Nothing -> retry
          Just dx -> tryStep (zipWith (+) x dx)
      where
        cols = jacobian x
        retry = go (iter+1) (min 1.0e8 (lambda * 10)) x r
        tryStep x' =
          let r' = residual x'
          in if all finite x' && all finite r' && costSq r' < costSq r
               then go (iter+1) (max 1.0e-12 (lambda * 0.3)) x' r'
               else retry

-- ============================================================================
-- Deterministic PRNG (LCG) for Multi-Start & RandomInstance
-- ============================================================================

lcgStep :: Int -> Int
lcgStep s = (1103515245 * s + 12345) `mod` 2147483648

-- Generate n deterministic pseudo-random numbers in [0, 1].
lcgUniforms :: Int -> Int -> [Double]
lcgUniforms seed count = go (abs seed + 1) count
  where
    go _ k | k <= 0 = []
    go s k =
      let s' = lcgStep s
          u  = fromIntegral (s' `mod` 1000003) / 1000003.0
      in u : go s' (k - 1)

jitterVec :: Int -> Double -> [Double] -> [Double]
jitterVec 0 _ xs = xs
jitterVec seed scale xs =
  let us = lcgUniforms (seed * 97 + 13) (length xs)
  in zipWith (\v u -> v + scale * (2.0 * u - 1.0)) xs us
