-- Shared domain checks for Lab computations.
module MathDraw.Lab.Internal.Numeric (finite, checkedSize, validSpan, distance2) where

finite :: Double -> Bool
finite x = not (isNaN x || isInfinite x)

validSpan :: Double -> Double -> Bool
validSpan lo hi = lo < hi && all finite [lo,hi,hi-lo]

-- Count the complete working set before narrowing to an array index.
checkedSize :: Integer -> Integer -> [Int] -> Either String Int
checkedSize budget bytesPerCell dimensions
  | null dimensions || any (<2) dimensions = Left "Each grid dimension must have at least two samples"
  | budget <= 0 || bytesPerCell <= 0 = Left "Invalid grid allocation budget"
  | bytes > min budget (toInteger (maxBound :: Int)) =
      Left ("Grid allocation requires " ++ show bytes ++ " bytes, budget " ++ show budget)
  | otherwise = Right (fromInteger cells)
  where
    cells = product (map toInteger dimensions)
    bytes = cells * bytesPerCell

distance2 :: (Double,Double) -> (Double,Double) -> Double
distance2 (x,y) (u,v) =
  let a = abs (x-u)
      b = abs (y-v)
      m = max a b
      q = min a b / m
  in if m == 0 then 0 else m * sqrt (1+q*q)
