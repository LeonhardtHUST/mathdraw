-- tkz-euclide / tkz-elements style showcase over MathDraw.Lab.Euclid & FigureTheme:
--   1. apolloniusSpieker: Apollonius circle, excircles, nine-point circle, Spieker & Lemoine centers
--   2. rosetteClip:       Circle-clipped rosette (OverlayGroup in/out clipping)
--   3. symmedianIncenter: Symmedian (L), Incenter (I), and Centroid (G) cevians with hollow markers
module EuclidShowcase
  ( figure
  , apolloniusSpieker, apolloniusWith
  , rosetteClip
  , symmedianIncenter
  ) where

import qualified MathDraw.Core as C
import MathDraw.Lab

-- ============================================================================
-- Figure 1: Apollonius / Spieker / Excircle / Nine-Point Circle Construction
-- ============================================================================

apolloniusSpieker :: Figure
apolloniusSpieker = apolloniusWith euLabel

data Apollonius = Apollonius
  { referenceTriangle :: Triangle
  , triangleCenters :: (C.Pt2,C.Pt2,C.Pt2,C.Pt2)
  , excircleCenters :: Triangle
  , projections :: (Triangle,Triangle)
  , chordPoints :: (Triangle,Triangle)
  , contactPoints :: (Triangle,Triangle)
  , auxiliaryPoints :: Triangle
  , mainCircle :: (C.Pt2,Double)
  , auxiliaryCircles :: [(C.Pt2,Double)]
  }

constructApollonius :: Either ConstructionError Apollonius
constructApollonius = do
  let ptA = (0.0, 0.0)
      ptB = (6.0, 0.0)
      ptC = (0.8, 4.0)

  ptN <- eulerCenter ptA ptB ptC
  ptO <- circumcenter ptA ptB ptC
  ptK <- lemoinePoint ptA ptB ptC
  (ptJa, ptJb, ptJc) <- excenters ptA ptB ptC
  let ptMc = midpoint2 ptA ptB
  ptSp <- spiekerCenter ptA ptB ptC

  -- Excenter projections onto sides (Y on BC, Z on AC, X on AB)
  ptXa <- projectOntoLine ptJa ptA ptB
  ptZa <- projectOntoLine ptJa ptA ptC
  ptXb <- projectOntoLine ptJb ptA ptB
  ptYb <- projectOntoLine ptJb ptB ptC
  ptYc <- projectOntoLine ptJc ptB ptC
  ptZc <- projectOntoLine ptJc ptA ptC

  -- Parallels & reflections
  let ptXc = parallelThrough ptZa ptA ptB
      ptYa = parallelThrough ptZc ptB ptC
  ptC' <- interLL ptZa ptXc ptC ptB
  ptA' <- interLL ptZc ptYa ptA ptB
  ptQ <- interLL ptK ptO ptN ptSp
  ptAb <- reflectOverLine ptC' ptJa ptJc
  ptCb <- reflectOverLine ptA' ptJa ptJc
  let rQ = dist2 ptQ ptCb
      chord a b = interLC a b ptQ rQ >>= chordEnds
  ptBa <- interLCNextTo ptA' ptA ptB ptQ rQ
  (ca,ac) <- chord ptA ptC
  ptBc <- interLCNextTo ptC' ptB ptC' ptQ rQ
  ptF'a <- interLCNextTo ptJa ptJa ptQ ptQ rQ
  ptF'b <- interLCNextTo ptJb ptJb ptQ ptQ rQ
  ptF'c <- interLCNextTo ptJc ptJc ptQ ptQ rQ
  let (ptCa,ptAc) = if snd ca <= snd ac then (ca,ac) else (ac,ca)
  (ptEa, rEa) <- excircle ptA ptB ptC
  (ptEb, rEb) <- excircle ptB ptC ptA
  (ptEc, rEc) <- excircle ptC ptA ptB
  (ptE,  rE) <- ninePointCircle ptA ptB ptC

  ptFa <- interLCOther ptF'a ptSp ptF'a ptJa rEa
  ptFb <- interLCOther ptF'b ptSp ptF'b ptJb rEb
  ptFc <- interLCOther ptF'c ptSp ptF'c ptJc rEc
  (p1,p2) <- chord ptMc ptSp
  let ptA'' = if snd p1 >= snd p2 then p1 else p2
  pure Apollonius
    { referenceTriangle = (ptA,ptB,ptC)
    , triangleCenters = (ptK,ptN,ptO,ptSp)
    , excircleCenters = (ptJa,ptJb,ptJc)
    , projections = ((ptXa,ptXb,ptYb),(ptYc,ptZa,ptZc))
    , chordPoints = ((ptAb,ptBc,ptCa),(ptAc,ptBa,ptCb))
    , contactPoints = ((ptFa,ptFb,ptFc),(ptF'a,ptF'b,ptF'c))
    , auxiliaryPoints = (ptA',ptC',ptA'')
    , mainCircle = (ptQ,rQ)
    , auxiliaryCircles = [(ptE,rE),(ptEa,rEa),(ptEb,rEb),(ptEc,rEc)]
    }

apolloniusWith :: (LabelPos -> Double -> C.Color -> C.Pt2 -> String -> EuclidItem) -> Figure
apolloniusWith label = do
  diagram <- labResult constructApollonius
  let fig = ptFigure themeTextbook
      ss = ftStrokeScale fig
      (ptA,ptB,ptC) = referenceTriangle diagram
      ptMc = midpoint2 ptA ptB
      (ptK,ptN,ptO,ptSp) = triangleCenters diagram
      (ptJa,ptJb,ptJc) = excircleCenters diagram
      ((ptXa,ptXb,ptYb),(ptYc,ptZa,ptZc)) = projections diagram
      ((ptAb,ptBc,ptCa),(ptAc,ptBa,ptCb)) = chordPoints diagram
      ((ptFa,ptFb,ptFc),(ptF'a,ptF'b,ptF'c)) = contactPoints diagram
      (ptA',ptC',ptA'') = auxiliaryPoints diagram
      (ptQ,rQ) = mainCircle diagram
      -- Palette tuned to tkz-euclide aesthetics over FigureTheme stroke ladder
      tealInk    = rgba 0.08 0.45 0.48 1.0
      circleGray = rgba 0.62 0.62 0.64 1.0
      redCol     = rgba 0.85 0.22 0.22 1.0
      redLight   = rgba 0.90 0.36 0.36 1.0
      orangeCol  = rgba 0.88 0.52 0.14 1.0
      darkRed    = rgba 0.52 0.14 0.14 1.0
      darkGreen  = rgba 0.18 0.48 0.20 1.0
      limeGreen  = rgba 0.32 0.78 0.32 1.0
      inkCol     = fpInk (ftPalette fig)
      thinW      = ssThin ss * 0.90
      fineW      = ssVeryThin ss * 1.35
      dashPat    = [3.2, 2.2]

      allCircles = map (uncurry (euCircle circleGray fineW)) (mainCircle diagram : auxiliaryCircles diagram)

      dashedTeal = map (uncurry (euDashed tealInk fineW dashPat))
        [ (ptA, ptA'), (ptC, ptC'), (ptA', ptZc), (ptZa, ptC')
        , (ptB, ptCb), (ptB, ptAb), (ptA, ptCa), (ptC, ptAc)
        , (ptJa, ptXa), (ptJb, ptYb), (ptJc, ptZc)
        ]

  clippedLines <- labResult $ sequence
        [ euLineInCircle orangeCol fineW ptK ptO ptQ rQ
        , euLineInCircle darkRed   fineW ptN ptSp ptQ rQ
        ]

  let coloredSegs =
        [ euPolygon tealInk thinW [ptA, ptB, ptC]
        , euSegment tealInk fineW ptFc ptF'c
        , euSegment tealInk fineW ptFb ptF'b
        , euSegment tealInk fineW ptFa ptF'a
        , euSegment darkGreen fineW ptMc ptN
        , euSegment darkGreen fineW ptMc ptA''
        , euSegment darkGreen fineW ptA'' ptQ
        ]
        ++ map (uncurry (euDashed redLight fineW dashPat))
             [ (ptAc, ptAb), (ptCa, ptCb), (ptBa, ptBc)
             , (ptJa, ptJc), (ptA', ptCb), (ptC', ptAb)
             ]
        ++ map (uncurry (euSegment redCol fineW))
             [ (ptCb, ptAb), (ptBc, ptAc), (ptBa, ptCa), (ptA', ptC') ]
        ++ map (uncurry (euSegmentMark redCol fineW 3.2))
             [ (ptCb, ptAb), (ptBc, ptAc), (ptBa, ptCa) ]
        ++ [ euRightAngle inkCol fineW 4.0 ptJc ptZc ptA
           , euRightAngle inkCol fineW 4.0 ptJa ptXa ptB
           , euRightAngle inkCol fineW 4.0 ptJb ptYb ptC
           ]
        ++ map (uncurry (euDashed limeGreen fineW dashPat))
             [ (ptA, ptF'a), (ptB, ptF'b), (ptC, ptF'c) ]

      pts = map (euPoint 1.15 inkCol)
        [ ptA, ptB, ptC, ptK, ptJa, ptJb, ptJc, ptQ, ptN, ptO, ptSp, ptMc
        , ptXa, ptXb, ptYb, ptYc, ptZa, ptZc
        , ptA', ptC', ptA'', ptAb, ptCb, ptBc, ptCa, ptAc, ptBa
        , ptFa, ptFb, ptFc, ptF'a, ptF'b, ptF'c
        ]

      lbl pos = label pos 0.56 tealInk
      labels =
        [ lbl PosBelow ptJa "J_a", lbl PosBelow ptJb "J_b", lbl PosBelow ptJc "J_c"
        , lbl PosBelow ptQ  "Q",   lbl PosBelow ptXa "X_a", lbl PosBelow ptXb "X_b"
        , lbl PosBelow ptZa "Z_a", lbl PosBelow ptZc "Z_c", lbl PosBelow ptAb "A_b"
        , lbl PosBelow ptCb "C_b", lbl PosBelow ptBc "B_c", lbl PosBelow ptCa "C_a"
        , lbl PosBelow ptAc "A_c", lbl PosBelow ptBa "B_a", lbl PosBelow ptF'b "F'_b"
        , lbl PosAbove ptO  "O",   lbl PosAbove ptK  "K",   lbl PosAbove ptF'a "F'_a"
        , lbl PosAbove ptFa "F_a", lbl PosAbove ptA'' "A''"
        , lbl PosBelow ptB  "B",   lbl PosBelow ptF'c "F'_c", lbl PosBelow ptYc "Y_c"
        , lbl PosBelow ptN  "N",   lbl PosBelow ptSp "S_p", lbl PosBelow ptFc "F_c"
        , lbl PosBelow ptMc "M_c"
        , lbl PosLeft  ptA' "A'",  lbl PosLeft  ptC' "C'",  lbl PosLeft  ptFb "F_b"
        , lbl PosRight ptC  "C"
        , lbl PosBelowRight ptA "A"
        , lbl PosAboveRight ptYb "Y_b"
        ]

      -- Fit bounding box tightly around the Apollonius circle + A', C'
      (qx, qy) = ptQ
      bnds = (qx - rQ - 1.4, qx + rQ + 1.0, qy - rQ - 1.0, qy + rQ + 1.0)
      items = allCircles ++ dashedTeal ++ clippedLines ++ coloredSegs ++ pts ++ labels
  renderEuclid (euclidScene fig bnds (C.Viewport 340.0 320.0) items)

-- ============================================================================
-- Figure 2: Circle-Clipped Rosette (OverlayGroup in/out clipping)
-- ============================================================================

rosetteClip :: Figure
rosetteClip =
  let fig = ptFigure themeTextbook
      ss  = ftStrokeScale fig
      ptA = (0.0, 0.0)
      ptB = (6.0, 0.0)
      (ptC, ptD) = squareFromEdge ptA ptB
      ptM = midpoint2 ptA ptB
      ptN = midpoint2 ptA ptD
      ptO = midpoint2 ptB ptC
      ptP = midpoint2 ptC ptD

      tealFill = rgba 0.14 0.56 0.56 0.22
      tealEdge = rgba 0.16 0.56 0.56 0.85
      arcGray  = rgba 0.55 0.58 0.60 0.85
      fineW    = ssThin ss * 0.90

      semis =
        [ euSemicircle arcGray fineW ptM ptB
        , euSemicircle arcGray fineW ptN ptA
        , euSemicircle arcGray fineW ptO ptC
        , euSemicircle arcGray fineW ptP ptD
        ]
      squares =
        [ euPolygon tealEdge fineW [ptA, ptB, ptC, ptD]
        , euPolygon tealEdge fineW [ptM, ptN, ptP, ptO]
        ]
      items = euFillEvenOdd tealFill (squares ++ semis) : semis ++ squares
  in renderEuclid (euclidScene fig (0.0, 6.0, 0.0, 6.0) (C.Viewport 220.0 220.0) items)

-- ============================================================================
-- Figure 3: Symmedian (L), Incenter (I), Centroid (G) (tkz-elements style)
-- ============================================================================

symmedianIncenter :: Figure
symmedianIncenter = do
  let fig = ptFigure themeTextbook
      ss  = ftStrokeScale fig
      ptA = (0.0, 0.0)
      ptB = (6.0, 0.0)
      ptC = (2.4, 1.8)

  ptL <- labResult (lemoinePoint ptA ptB ptC)
  ptI <- labResult (incenter ptA ptB ptC)
  let ptG = centroid ptA ptB ptC
  (ptLa,ptLb,ptLc) <- labResult (symmedianTriangle ptA ptB ptC)
  (ptIa,ptIb,ptIc) <- labResult (incentralTriangle ptA ptB ptC)
  let (ptMa,ptMb,ptMc) = medialTriangle ptA ptB ptC

      tealInk = rgba 0.05 0.44 0.44 1.0
      edgeCol = rgba 0.48 0.66 0.66 0.85
      skyBlue = rgba 0.38 0.74 0.96 0.90
      coral   = rgba 0.92 0.44 0.44 0.85
      leafGrn = rgba 0.42 0.84 0.36 0.90
      fineW   = ssThin ss * 0.90

      items =
        [ euPolygon edgeCol fineW [ptA, ptB, ptC]
        , euSegment skyBlue fineW ptA ptLa
        , euSegment skyBlue fineW ptB ptLb
        , euSegment skyBlue fineW ptC ptLc
        , euDashed  coral   fineW [3.5, 2.5] ptA ptIa
        , euDashed  coral   fineW [3.5, 2.5] ptB ptIb
        , euDashed  coral   fineW [3.5, 2.5] ptC ptIc
        , euSegment leafGrn fineW ptA ptMa
        , euSegment leafGrn fineW ptB ptMb
        , euSegment leafGrn fineW ptC ptMc
        ]
        ++ map (euHollowPoint 1.8 tealInk)
             [ptA, ptB, ptC, ptL, ptI, ptG, ptLa, ptLb, ptLc, ptIa, ptIb, ptIc, ptMa, ptMb, ptMc]
        ++ [ euLabel PosBelow     0.78 tealInk ptA  "A"
           , euLabel PosBelow     0.78 tealInk ptB  "B"
           , euLabel PosAbove     0.78 tealInk ptC  "C"
           , euLabel PosBelow     0.75 tealInk ptL  "L"
           , euLabel PosBelow     0.75 tealInk ptI  "I"
           , euLabel PosBelow     0.75 tealInk ptG  "G"
           , euLabel PosAboveRight 0.72 tealInk ptLa "L_a"
           , euLabel PosAboveRight 0.72 tealInk ptIa "I_a"
           , euLabel PosAboveRight 0.72 tealInk ptMa "M_a"
           , euLabel PosAboveLeft 0.72 tealInk ptLb "L_b"
           , euLabel PosAboveLeft 0.72 tealInk ptIb "I_b"
           , euLabel PosLeft      0.72 tealInk ptMb "M_b"
           , euLabel PosBelow     0.72 tealInk ptLc "L_c"
           , euLabel PosBelow     0.72 tealInk ptIc "I_c"
           , euLabel PosBelow     0.72 tealInk ptMc "M_c"
           ]
  renderEuclid (euclidScene fig (-0.4, 6.4, -0.45, 2.25) (C.Viewport 280.0 160.0) items)

figure :: Figure
figure =
  hstackSepM 18.0
    [ apolloniusSpieker
    , vstackSepM 16.0 [rosetteClip, symmedianIncenter]
    ]
