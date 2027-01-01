import MathDraw.Lab.Picture

figure :: Figure
figure = picture3d [view 60 30] $ do
  surface [domain2 (-2, 2) (-2, 2), fill teal]
    (\x y -> x * y)
