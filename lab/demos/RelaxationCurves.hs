module RelaxationCurves (figure) where

import MathDraw.Lab.Picture

-- Time and the time constant are both in seconds.
decay :: Double -> String -> Pic2D ()
decay tau name =
  plot [domain (0, 3), legendLabel name] (\t -> exp (-t / tau))

figure :: Figure
figure = picture2d [xrange (0, 3), yrange (0, 1), axisLabels "Time (s)" "A/A0", showLegend] $ do
  decay 0.5 "0.5 s"
  decay 1.0 "1.0 s"
