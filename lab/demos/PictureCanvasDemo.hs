-- Zero-pragma Napoleon's Theorem showcase built with MathDraw.Lab.Picture canvas2d.
-- Compares crisp publication vector geometry against one-flag `handDrawn` sketching.
module PictureCanvasDemo
  ( figure
  , napoleonVector
  , napoleonSketch
  ) where

import qualified MathDraw.Lab.Layout as L
import MathDraw.Lab.Picture

outwardApex :: (Double, Double) -> (Double, Double) -> (Double, Double)
outwardApex (x1, y1) (x2, y2) =
  let (dx, dy) = (x2 - x1, y2 - y1)
      s3 = 0.8660254037844386
  in (x1 + 0.5 * dx + s3 * dy, y1 - s3 * dx + 0.5 * dy)

centroid3 :: (Double, Double) -> (Double, Double) -> (Double, Double) -> (Double, Double)
centroid3 (x1, y1) (x2, y2) (x3, y3) = ((x1 + x2 + x3) / 3, (y1 + y2 + y3) / 3)

dist2 :: (Double, Double) -> (Double, Double) -> Double
dist2 (x1, y1) (x2, y2) = sqrt ((x2 - x1) ^ (2 :: Int) + (y2 - y1) ^ (2 :: Int))

angleDeg :: (Double, Double) -> (Double, Double) -> Double
angleDeg (x1, y1) (x2, y2) = atan2 (y2 - y1) (x2 - x1) * 180.0 / pi

napoleonScene :: String -> Canvas2D ()
napoleonScene title = do
  let a = (-0.95, -0.35)
      b = ( 1.05, -0.45)
      c = ( 0.15,  0.95)
      p = outwardApex a b
      q = outwardApex b c
      r = outwardApex c a
      o1 = centroid3 a b p
      o2 = centroid3 b c q
      o3 = centroid3 c a r
      r1 = dist2 a b / sqrt 3
      r2 = dist2 b c / sqrt 3
      r3 = dist2 c a / sqrt 3
      aStart = angleDeg o1 o2

  -- Three circumcircles concurring at the Fermat point
  circle [dashed, gray, thin] o1 r1
  circle [dashed, gray, thin] o2 r2
  circle [dashed, gray, thin] o3 r3

  -- Outer equilateral triangles on each edge
  polygon [fill skyBlue, opacity 0.20, stroke blue, thin]  [a, b, p]
  polygon [fill teal,    opacity 0.20, stroke teal, thin]  [b, c, q]
  polygon [fill amber,   opacity 0.22, stroke amber, thin] [c, a, r]

  -- Original scalene triangle + exact 60-degree sector arc at O1
  polygon [fill white, opacity 0.85, stroke ink, medium] [a, b, c]
  arc [fill red, opacity 0.24, stroke red, thin] o1 0.38 aStart (aStart + 60.0)

  -- Inner Napoleon equilateral triangle connecting the three centers
  polygon [fill orange, opacity 0.26, stroke red, thick] [o1, o2, o3]

  -- Key vertices & centers
  mapM_ (dot2d [ink, width 2.6]) [a, b, c]
  mapM_ (dot2d [red, width 2.8]) [o1, o2, o3]

  -- LaTeX & plain text annotations
  label2dWith [offset2d (-10) (-6)]    a  "$A$"
  label2dWith [offset2d 10 (-6)]       b  "$B$"
  label2dWith [offset2d 0 11]          c  "$C$"
  label2dWith [red, offset2d 0 (-12)]  o1 "$O_1$"
  label2dWith [red, offset2d 12 4]     o2 "$O_2$"
  label2dWith [red, offset2d (-12) 4]  o3 "$O_3$"
  label2dWith [ink, fontSize 10.5] (0.05, 2.28) title

baseOpts :: [CanvasOpt]
baseOpts = [size 285 265, bounds (-2.45, 2.60) (-2.30, 2.48)]

napoleonVector :: Figure
napoleonVector = canvas2d baseOpts (napoleonScene "Napoleon's Theorem (Vector)")

napoleonSketch :: Figure
napoleonSketch = canvas2d (baseOpts ++ [handDrawn]) (napoleonScene "Napoleon's Theorem (handDrawn)")

figure :: Figure
figure = L.hstackSepM 14.0 [napoleonVector, napoleonSketch]
