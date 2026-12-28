-- Use the same geometric construction with automatic label placement.
module AutoLabelShowcase (figure, apolloniusAutoLabels) where

import EuclidShowcase (apolloniusWith)
import MathDraw.Lab

apolloniusAutoLabels :: Figure
apolloniusAutoLabels = apolloniusWith (const euAutoLabel)

figure :: Figure
figure = apolloniusAutoLabels
