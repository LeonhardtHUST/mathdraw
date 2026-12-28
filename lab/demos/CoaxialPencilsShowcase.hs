-- | Complete quadrilateral with 32 points on two orthogonal pencils of circles.
--
-- Showcases 'MathDraw.Lab.Euclid' and zero-hint 'euAutoLabels' on a 50-label theorem plate:
-- the 16 incenters and excenters of the four triangles of a complete quadrilateral ABCDEF,
-- together with 16 secondary triple intersections of the 24 diameter circles, lie by eights
-- on 8 circles forming two orthogonal 4-circle coaxial pencils (O1..O4 along axis l and
-- O5..O8 along axis l') intersecting perpendicularly at the Miquel point M, with the
-- circle on diameter O4-O8 passing through midpoints P', Q', R' and M.
module CoaxialPencilsShowcase
  ( figure, Diagram, constructDiagram, horizontalPencil, verticalPencil, markedPoints
  ) where

import qualified MathDraw.Core as C
import MathDraw.Lab

rot2 :: Double -> C.Pt2 -> C.Pt2
rot2 th (x, y) = (x * cos th - y * sin th, x * sin th + y * cos th)

miquelPoint :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
miquelPoint a b d e f = do
  o1 <- circumcenter a b e
  o2 <- circumcenter a d f
  reflectOverLine a o1 o2

type Quartet = (C.Pt2,C.Pt2,C.Pt2,C.Pt2)
type Pencil = [(C.Pt2,Double)]

data Diagram = Diagram
  { vertices :: [C.Pt2]
  , sides :: [(C.Pt2,C.Pt2)]
  , miquel :: C.Pt2
  , bisectors :: [Quartet]
  , secondary :: [C.Pt2]
  , midpoints :: [C.Pt2]
  , horizontalPencil, verticalPencil :: Pencil
  , diameterCircle :: (C.Pt2,Double)
  }

-- Reflection across the line of centers gives the second intersection.
otherIntersections :: C.Pt2 -> [(C.Pt2,C.Pt2)] -> Either ConstructionError [C.Pt2]
otherIntersections center = mapM (\(p,q) -> reflectOverLine p center q)

constructDiagram :: Either ConstructionError Diagram
constructDiagram = do
  let a0 = (-2.00,  0.00)
      b0 = (-0.07, -0.91)
      c0 = (-0.11, -0.32)
      d0 = (-1.07,  1.08)
  e0 <- interLL a0 d0 b0 c0
  f0 <- interLL a0 b0 d0 c0
  m0 <- miquelPoint a0 b0 d0 e0 f0
  let mk4 x y z = do
        i <- incenter x y z
        (ea,eb,ec) <- excenters x y z
        pure (i,ea,eb,ec)
  (p0, pa0, pb0, pe0) <- mk4 a0 b0 e0
  (q0, qa0, qd0, qf0) <- mk4 a0 d0 f0
  (r0, rb0, rc0, rf0) <- mk4 b0 c0 f0
  (s0, sc0, sd0, se0) <- mk4 c0 d0 e0

  -- Circumcenters of the two pencils.
  --   Horizontal axis l  (non-intersecting pencil): O1..O4
  --   Vertical   axis l' (intersecting pencil):     O5..O8
  o1_0 <- circumcenter pe0 qf0 r0
  o2_0 <- circumcenter pb0 qd0 rc0
  o3_0 <- circumcenter p0  q0  rf0
  o4_0 <- circumcenter pa0 qa0 rb0
  o5_0 <- circumcenter p0  qa0 rc0
  o6_0 <- circumcenter pe0 qd0 rb0
  o7_0 <- circumcenter pa0 q0  r0
  o8_0 <- circumcenter pb0 qf0 rf0

  -- Align l (O2 -> O4) horizontally and l' (O6 -> O8) vertically
  let angL  = atan2 (snd o4_0 - snd o2_0) (fst o4_0 - fst o2_0)
      trRaw pt = rot2 (-angL) (fst pt - fst m0, snd pt - snd m0)
      flipY = if snd (trRaw o8_0) < snd (trRaw o6_0) then (-1.0) else 1.0
      tr pt = let (x, y) = trRaw pt in (x, flipY * y)

      ptA = tr a0; ptB = tr b0; ptC = tr c0
      ptD = tr d0; ptE = tr e0; ptF = tr f0
      ptM = tr m0

      ptP = tr p0; ptPa = tr pa0; ptPb = tr pb0; ptPe = tr pe0
      ptQ = tr q0; ptQa = tr qa0; ptQd = tr qd0; ptQf = tr qf0
      ptR = tr r0; ptRb = tr rb0; ptRc = tr rc0; ptRf = tr rf0
      ptS = tr s0; ptSc = tr sc0; ptSd = tr sd0; ptSe = tr se0

      ptO1 = tr o1_0; ptO2 = tr o2_0; ptO3 = tr o3_0; ptO4 = tr o4_0
      ptO5 = tr o5_0; ptO6 = tr o6_0; ptO7 = tr o7_0; ptO8 = tr o8_0

      pen1 = [(ptO1, dist2 ptO1 ptPe), (ptO2, dist2 ptO2 ptPb), (ptO3, dist2 ptO3 ptP),  (ptO4, dist2 ptO4 ptPa)]
      pen2 = [(ptO5, dist2 ptO5 ptP),  (ptO6, dist2 ptO6 ptPe), (ptO7, dist2 ptO7 ptPa), (ptO8, dist2 ptO8 ptPb)]

  row1 <- otherIntersections ptO1 [(ptPe,ptO6),(ptQf,ptO8),(ptR,ptO7),(ptS,ptO5)]
  row2 <- otherIntersections ptO2 [(ptPb,ptO8),(ptQd,ptO6),(ptRc,ptO5),(ptSc,ptO7)]
  row3 <- otherIntersections ptO3 [(ptP,ptO5),(ptQ,ptO7),(ptRf,ptO8),(ptSe,ptO6)]
  row4 <- otherIntersections ptO4 [(ptPa,ptO7),(ptQa,ptO5),(ptRb,ptO6),(ptSd,ptO8)]
  pure Diagram
    { vertices = [ptA,ptB,ptC,ptD,ptE,ptF]
    , sides = [(ptA,ptE),(ptA,ptF),(ptB,ptE),(ptD,ptF)]
    , miquel = ptM
    , bisectors = [(ptP,ptPa,ptPb,ptPe),(ptQ,ptQa,ptQd,ptQf)
                  ,(ptR,ptRb,ptRc,ptRf),(ptS,ptSc,ptSd,ptSe)]
    , secondary = row1 ++ row2 ++ row3 ++ row4
    , midpoints = [midpoint2 ptPa ptPb,midpoint2 ptQa ptQf,midpoint2 ptRb ptRf]
    , horizontalPencil = pen1
    , verticalPencil = pen2
    , diameterCircle = (midpoint2 ptO4 ptO8,0.5 * dist2 ptO4 ptO8)
    }

quartetPoints :: Quartet -> [C.Pt2]
quartetPoints (p,a,b,c) = [p,a,b,c]

markedPoints :: Diagram -> [C.Pt2]
markedPoints d = concatMap quartetPoints (bisectors d) ++ secondary d

diagramLabels :: Diagram -> [(C.Pt2,String)]
diagramLabels d =
  zip (vertices d ++ [miquel d]) (map (:[]) "ABCDEFM")
  ++ zip (concatMap quartetPoints (bisectors d))
         ["P","P_A","P_B","P_E","Q","Q_A","Q_D","Q_F","R","R_B","R_C","R_F","S","S_C","S_D","S_E"]
  ++ zip (secondary d) [[name,'_',n] | n <- "1234", name <- "PQRS"]
  ++ zip (midpoints d) ["P'","Q'","R'"]
  ++ zip (map fst (horizontalPencil d ++ verticalPencil d)) [['O','_',n] | n <- "12345678"]

figure :: Figure
figure = do
  d <- labResult constructDiagram
  let fig     = ptFigure themeTextbook
      ss      = ftStrokeScale fig
      ink     = fpInk (ftPalette fig)
      cobalt  = figureAccent fig 0
      carmine = figureAccent fig 1
      pine    = figureAccent fig 2
      amber   = rgba 0.80 0.50 0.08 0.90
      indigo  = rgba 0.34 0.28 0.62 0.92
      faint   = rgba 0.45 0.49 0.55 0.24

      ptM = miquel d
      pen1 = horizontalPencil d
      pen2 = verticalPencil d
      (cProof5,rProof5) = diameterCircle d
      labels = diagramLabels d
      circBounds = concat [[(x-r,y-r),(x+r,y+r)] | ((x,y),r) <- pen1 ++ pen2]
      allPts = map fst labels ++ circBounds
      xSpan = maximum (map fst allPts) - minimum (map fst allPts)
      ySpan = maximum (map snd allPts) - minimum (map snd allPts)
      padX  = 0.09 * xSpan
      padY  = 0.09 * ySpan
      xMin  = minimum (map fst allPts) - padX
      xMax  = maximum (map fst allPts) + padX
      yMin  = minimum (map snd allPts) - padY * 1.95
      yMax  = maximum (map snd allPts) + padY

      wWorld = xMax - xMin
      hWorld = yMax - yMin
      vpW = if wWorld >= hWorld then 580.0 else 580.0 * (wWorld / hWorld)
      vpH = if hWorld >= wWorld then 580.0 else 580.0 * (hWorld / wWorld)

      exTri (p,pa,pb,pe) =
        map (uncurry (euSegment faint (ssVeryThin ss * 0.90))) [(pa,pb),(pb,pe),(pe,pa)]
        ++ map (euDashed faint (ssVeryThin ss * 0.70) [2.0,2.2] p) [pa,pb,pe]
      -- Layer 2: orthogonal coaxial axes l, l' and right-angle symbol at M
      axisItems =
        [ euDashed pine (ssThin ss * 0.95) [4.5, 2.8] (xMin + padX * 0.45, snd ptM) (xMax - padX * 0.45, snd ptM)
        , euDashed pine (ssThin ss * 0.95) [4.5, 2.8] (fst ptM, yMin + padY * 1.35) (fst ptM, yMax - padY * 0.4)
        , euRightAngle pine (ssVeryThin ss * 1.25) 5.5 (xMax - padX * 0.45, snd ptM) ptM (fst ptM, yMax - padY * 0.4)
        ]

      -- Layer 3: dashed amber circle on diameter O4-O8 through P', Q', R', M
      proof5Items =
        [ EuCircle cProof5 rProof5 Nothing (Just (dashedStroke amber (ssThin ss * 0.95) [3.5, 2.5]))
        ]

      -- Layer 4: two orthogonal 4-circle coaxial pencils
      pencil1Items = [euCircle cobalt  (ssThin ss * 1.25) c r | (c, r) <- pen1]
      pencil2Items = [euCircle carmine (ssThin ss * 1.25) c r | (c, r) <- pen2]

      quadLines = map (uncurry (euSegment ink (ssSemiThick ss * 1.20))) (sides d)
      quadPts = map (euPoint 1.55 ink) (vertices d)
      cenPts = map (euHollowPoint 1.45 ink) (concatMap quartetPoints (bisectors d))
      secPts = map (euHollowPoint 1.15 indigo) (secondary d)
      midPts = map (euPoint 1.45 amber) (midpoints d)
      o1Pts = map (euPoint 1.35 cobalt . fst) pen1
      o2Pts = map (euPoint 1.35 carmine . fst) pen2
      mPtItem = [euPoint 2.15 pine ptM]
      autoLbls = euAutoLabels 0.50 ink labels

      yLeg  = yMin + padY * 0.88
      yTit  = yMin + padY * 0.30
      xMid  = 0.5 * (xMin + xMax)
      legDx = 0.22 * xSpan
      legendItems =
        [ euPoint 1.8 cobalt  (xMid - 1.65 * legDx, yLeg)
        , euLabel PosRight 0.50 cobalt  (xMid - 1.62 * legDx, yLeg) "\\text{Pencil } l\\,(O_1\\text{--}O_4)"
        , euPoint 1.8 carmine (xMid - 0.58 * legDx, yLeg)
        , euLabel PosRight 0.50 carmine (xMid - 0.55 * legDx, yLeg) "\\text{Pencil } l'\\,(O_5\\text{--}O_8)"
        , euPoint 1.8 indigo  (xMid + 0.50 * legDx, yLeg)
        , euLabel PosRight 0.50 indigo  (xMid + 0.53 * legDx, yLeg) "P_1\\text{--}S_4\\text{ (16 pts)}"
        , euPoint 1.8 amber   (xMid + 1.38 * legDx, yLeg)
        , euLabel PosRight 0.50 amber   (xMid + 1.41 * legDx, yLeg) "\\odot(O_4 O_8): P',Q',R',M"
        ]

      axisLabels =
        [ euLabel PosAbove 0.62 pine (xMax - padX * 0.55, snd ptM) "l"
        , euLabel PosRight 0.62 pine (fst ptM, yMax - padY * 0.55) "l'"
        , euCenterLabel 0.64 ink (xMid, yTit)
            "\\text{Complete Quadrilateral with 32 Points on Two Orthogonal Pencils of Circles}"
        ] ++ legendItems

      items = concatMap exTri (bisectors d) ++ axisItems ++ proof5Items
           ++ pencil1Items ++ pencil2Items ++ quadLines
           ++ o1Pts ++ o2Pts ++ secPts ++ midPts ++ cenPts ++ quadPts ++ mPtItem
           ++ autoLbls ++ axisLabels
  renderEuclid (euclidScene fig (xMin,xMax,yMin,yMax) (C.Viewport vpW vpH) items)
