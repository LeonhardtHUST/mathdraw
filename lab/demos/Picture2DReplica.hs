-- Zero-pragma 2D monograph damped-oscillation replica built with MathDraw.Lab.Picture.
module Picture2DReplica (figure) where

import MathDraw.Lab.Picture

figure :: Figure
figure = picture2d
  [ size 280 205
  , monograph
  , xrange (-3.5, 3.5)
  , yrange (-1.15, 1.15)
  , xticks [-3, -2, -1, 1, 2, 3]
  , yticks [-1, -0.5, 0.5, 1]
  ] $ do
  plot [] (\x -> exp (-0.35 * x * x) * sin (3 * x))
  plot [] (\x -> exp (-0.35 * x * x))
  plot [] (\x -> negate (exp (-0.35 * x * x)))
  node2d (-3.48, 0.90) "$f(x) = e^{-0.35x^2}\\sin 3x$"
  node2dWith [offset2d 4 4]     (1.20, 0.72)  "$+e^{-0.35x^2}$"
  node2dWith [offset2d 4 (-10)] (1.20, -0.78) "$-e^{-0.35x^2}$"
