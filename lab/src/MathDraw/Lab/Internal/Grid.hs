-- Uniform rectangular lattices. All indexing and interpolation use the
-- same validated shape as the discretization.
module MathDraw.Lab.Internal.Grid
  ( Grid, grid, width, height, dx, dy, count, bounds, indices
  , coordinates, position, lattice, weights, solve, Scalar, value, sample, tabulate
  ) where

import Control.Monad (forM_, replicateM_, unless)
import Control.Monad.ST (ST)
import Data.Array.ST (STUArray, readArray, runSTUArray, thaw, writeArray)
import Data.Array.Unboxed (UArray, (!), listArray, elems)
import MathDraw.Lab.Internal.Numeric (checkedSize, finite, validSpan)

data Grid = Grid
  { origin :: !(Double, Double)
  , width :: !Int, height :: !Int
  , dx :: !Double, dy :: !Double
  , count :: !Int
  }

grid :: Integer -> Integer -> (Double,Double,Double,Double) -> (Int,Int) -> Either String Grid
grid budget bytes (x0,x1,y0,y1) (nx,ny) = do
  n <- checkedSize budget bytes [nx,ny]
  let g = Grid (x0,y0) nx ny ((x1-x0)/fromIntegral (nx-1)) ((y1-y0)/fromIntegral (ny-1)) n
      (wx,wy) = weights g
  unless (validSpan x0 x1 && validSpan y0 y1 && wx > 0 && wy > 0 &&
          x0 + dx g > x0 && x1 - dx g < x1 && y0 + dy g > y0 && y1 - dy g < y1)
    (Left "Invalid or unrepresentable grid spacing")
  pure g

bounds :: Grid -> (Int,Int)
bounds g = (0,count g-1)

indices :: Grid -> [Int]
indices g = [0..count g-1]

coordinates :: Grid -> Int -> (Int,Int)
coordinates g i = let (y,x) = i `quotRem` width g in (x,y)

position :: Grid -> Int -> (Double,Double)
position g i = (x0 + fromIntegral x * dx g, y0 + fromIntegral y * dy g)
  where
    (x,y) = coordinates g i
    (x0,y0) = origin g

lattice :: Grid -> (Double,Double) -> (Double,Double)
lattice g (x,y) = ((x-x0)/dx g,(y-y0)/dy g)
  where (x0,y0) = origin g

-- Multiply -Laplacian and its source by min(dx,dy)^2. This avoids
-- forming reciprocals of tiny squared mesh spacings.
weights :: Grid -> (Double,Double)
weights g = (square (h / dx g), square (h / dy g))
  where
    h = min (dx g) (dy g)
    square a = a*a

data Scalar = Scalar !Grid !(UArray Int Double)

tabulate :: Grid -> (Int -> Double) -> Either String Scalar
tabulate g f
  | all finite (elems a) = Right (Scalar g a)
  | otherwise = Left "Nonfinite grid value"
  where a = listArray (bounds g) (map f (indices g))

value :: Scalar -> Int -> Double
value (Scalar _ a) i = a ! i

sample :: Scalar -> (Double,Double) -> Double
sample (Scalar g a) pt =
  mix ty (mix tx (a ! i) (a ! (i+1))) (mix tx (a ! j) (a ! (j+1)))
  where
    (x,y) = lattice g pt
    cell n u = let t = max 0 (min (fromIntegral (n-1)) u)
                   k = min (n-2) (floor t)
               in (k,t-fromIntegral k)
    (ix,tx) = cell (width g) x
    (iy,ty) = cell (height g) y
    i = iy * width g + ix
    j = i + width g
    mix t b c = (1-t)*b + t*c

-- Red-black SOR for a prescribed source, Dirichlet nodes and no flux
-- across the other outer edges. The result is a finite iterate.
solve :: Grid -> Int -> (Int -> Bool) -> (Int -> Double) -> (Int -> Double) -> Either String Scalar
solve g steps fixed seed source
  | steps <= 0 = Left "Grid solver requires a positive iteration count"
  | any (not . finite) (elems rhs) || any (not . finite) (elems initial) =
      Left "Nonfinite grid constraints"
  | any (not . finite) (elems result) = Left "Nonfinite grid solution"
  | otherwise = Right (Scalar g result)
  where
    mask :: UArray Int Bool
    mask = listArray (bounds g) (map fixed (indices g))
    plane f = listArray (bounds g) (map f (indices g)) :: UArray Int Double
    initial = plane seed
    rhs = plane source
    nx = width g
    ny = height g
    (wx,wy) = weights g
    relaxation = 1.8
    result = runSTUArray $ do
      a <- thaw initial
      replicateM_ steps (sweep a 0 >> sweep a 1)
      pure a
    sweep :: STUArray s Int Double -> Int -> ST s ()
    sweep a parity = forM_ [0..ny-1] $ \y -> do
      let start = (y+parity) `rem` 2
      forM_ [start,start+2..nx-1] $ \x -> do
        let i = y*nx+x
        unless (mask ! i) (update a i x y)
    update :: STUArray s Int Double -> Int -> Int -> Int -> ST s ()
    update a i x y = do
      l <- if x == 0 then pure 0 else readArray a (i-1)
      r <- if x+1 == nx then pure 0 else readArray a (i+1)
      b <- if y == 0 then pure 0 else readArray a (i-nx)
      t <- if y+1 == ny then pure 0 else readArray a (i+nx)
      u <- readArray a i
      let neighbors k n = if k == 0 || k+1 == n then 1 else 2
          denom = wx*neighbors x nx + wy*neighbors y ny
          target = (wx*(l+r) + wy*(b+t) + rhs ! i) / denom
      writeArray a i (u + relaxation*(target-u))
