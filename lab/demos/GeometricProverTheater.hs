-- | Classical Geometry Automated Discovery & Symbolic Proof Theater:
--   4-panel gallery poster combining GeometricScene constraint solving,
--   FindGeometricConjectures discovery, and WuProver exact algebraic proofs.
--   All proof verdicts, telemetry, assumptions, and non-degeneracy conditions
--   are rendered dynamically from live ProofResult values.
module GeometricProverTheater
  ( figure
  ) where

import Data.List (intercalate)
import qualified MathDraw.Core as C
import MathDraw.Lab
import System.Directory (doesFileExist)
import System.IO.Unsafe (unsafePerformIO)

cardW, hdrH, diagH, ftrH, gapPt, posterW, bannerH :: Double
cardW   = 390.0
hdrH    = 38.0
diagH   = 214.0
ftrH    = 72.0
gapPt   = 14.0
posterW = 2.0 * cardW + gapPt
bannerH = 54.0

-- ============================================================================
-- Typography & Pure-Vector Card Chrome
-- ============================================================================

firstExisting :: [FilePath] -> FilePath -> FilePath
firstExisting cands fallback = unsafePerformIO (go cands)
  where
    go [] = pure fallback
    go (p : ps) = do
      ok <- doesFileExist p
      if ok then pure p else go ps

fontSansBold, fontSansReg, fontMono :: C.FontSpec
fontSansBold = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusSans-Bold.otf"
  , "/usr/share/fonts/noto/NotoSans-Bold.ttf"
  , "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
  ]
fontSansReg = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusSans-Regular.otf"
  , "/usr/share/fonts/noto/NotoSans-Regular.ttf"
  , "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"
  ]
fontMono = fontSpecFrom
  [ "/usr/share/fonts/opentype/urw-base35/NimbusMonoPS-Regular.otf"
  , "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
  ]

fontSpecFrom :: [FilePath] -> C.FontSpec
fontSpecFrom cands =
  let p = firstExisting cands ""
  in if null p then C.FontSpec C.BundledFont 0 [] else C.FontSpec (C.FontFile p) 0 []

textSpec :: C.FontSpec -> Double -> C.TextSpec
textSpec f sz = C.TextSpec f (C.ShapingSpec [] (Just "en") (Just "Latn") (Just C.LeftToRight)) sz

stampText :: C.FontSpec -> Double -> Double -> Double -> C.Color -> String -> C.Draw C.OverlayNode
stampText f x y sz col txt = do
  run <- C.shapeText (textSpec f sz) txt
  a   <- C.assetGlyphRun col run
  let (aw, ah) = C.assetSizePt a
  pure (C.OverlayStamp (C.StampedAsset2D x y aw ah a (Just col)))

stampTextRight :: C.FontSpec -> Double -> Double -> Double -> C.Color -> String -> C.Draw C.OverlayNode
stampTextRight f rightX y sz col txt = do
  run <- C.shapeText (textSpec f sz) txt
  a   <- C.assetGlyphRun col run
  let (aw, ah) = C.assetSizePt a
  pure (C.OverlayStamp (C.StampedAsset2D (rightX - aw) y aw ah a (Just col)))

rectCmds :: Double -> Double -> Double -> Double -> [C.PathCmd]
rectCmds x y w h =
  [ C.MoveTo (x, y), C.LineTo (x + w, y), C.LineTo (x + w, y + h), C.LineTo (x, y + h), C.ClosePath ]

renderOverlayBox :: Double -> Double -> C.Color -> [C.OverlayNode] -> Figure
renderOverlayBox w h bg nodes = do
  let ov  = C.Overlay2DLayer Nothing C.FillNonZero 1.0 nodes
      cam = C.CameraSpec (0.0, -1.0e-5, 10.0) (0.0, 0.0, 0.0) 20.0 Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just bg) Nothing
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw (C.Viewport w h) (mempty { C.sceneOverlays2d = [ov] })

-- ============================================================================
-- Live Proof Formatting (No Hardcoded Verdicts)
-- ============================================================================

statusLabel :: ProofStatus -> String
statusLabel ProofProved      = "PROVED"
statusLabel ProofConditional = "CONDITIONAL"
statusLabel ProofUnproved    = "UNPROVED"

statusColors :: ProofStatus -> (C.Color, C.Color)
statusColors ProofProved      = (rgb 0.10 0.45 0.27, rgb 0.90 0.97 0.93)
statusColors ProofConditional = (rgb 0.68 0.39 0.04, rgb 0.99 0.95 0.86)
statusColors ProofUnproved    = (rgb 0.72 0.14 0.18, rgb 0.98 0.91 0.92)

combineStatus :: [ProofResult] -> ProofStatus
combineStatus rs
  | all isProved rs = ProofProved
  | any ((== ProofUnproved) . prStatus) rs = ProofUnproved
  | otherwise = ProofConditional

ptName :: SceneSpec -> PtVar -> String
ptName sc v = maybe "?" id (lookup v [(pv, nm) | (nm, pv) <- scenePointNames sc])

formatConstraint :: SceneSpec -> Constraint -> String
formatConstraint sc con = case con of
  NonCollinear a b c -> "NonCollinear(" ++ ptName sc a ++ "," ++ ptName sc b ++ "," ++ ptName sc c ++ ")"
  Distinct a b       -> "Distinct(" ++ ptName sc a ++ "," ++ ptName sc b ++ ")"
  CCollinear a b c   -> "Collinear(" ++ ptName sc a ++ "," ++ ptName sc b ++ "," ++ ptName sc c ++ ")"
  CEqualDist a b c d -> "|" ++ ptName sc a ++ ptName sc b ++ "|=|" ++ ptName sc c ++ ptName sc d ++ "|"
  CPerpendicular a b c d -> ptName sc a ++ ptName sc b ++ " perp " ++ ptName sc c ++ ptName sc d
  _ -> show con

formatAssumptions :: SceneSpec -> [Constraint] -> String
formatAssumptions _ []  = "none"
formatAssumptions sc cs = intercalate ", " (map (formatConstraint sc) cs)

formatNonDeg :: [String] -> String
formatNonDeg [] = "none pending (all branches discharged)"
formatNonDeg xs = intercalate "; " xs

clipText :: Int -> String -> String
clipText n s = if length s <= n then s else take (n - 3) s ++ "..."

-- ============================================================================
-- Poster Masthead & Card Wrapper
-- ============================================================================

buildMasthead :: Figure
buildMasthead = do
  let navy = rgb 0.08 0.12 0.20
      gold = rgb 0.84 0.62 0.22
      wht  = rgb 0.97 0.98 0.99
      sub  = rgb 0.73 0.79 0.87
      accentBar = C.Path2DItem (rectCmds 0.0 0.0 posterW 2.5) (Just gold) C.FillNonZero Nothing
  tMain <- stampText fontSansBold 18.0 29.0 15.0 wht
             "CLASSICAL GEOMETRY  |  AUTOMATED DISCOVERY & WU SYMBOLIC PROVER"
  tSub  <- stampText fontSansReg  18.0 11.5  9.5 sub
             "Live GeometricScene solving, FindGeometricConjectures discovery, exact polynomial elimination, and non-degeneracy tracking"
  renderOverlayBox posterW bannerH navy [C.OverlayPath accentBar, tMain, tSub]

buildCardHeader :: String -> String -> ProofStatus -> Figure
buildCardHeader title subtitle st = do
  let bg = rgb 0.988 0.991 0.996
      inkT = rgb 0.10 0.14 0.24
      inkS = rgb 0.40 0.45 0.54
      (fgPill, bgPill) = statusColors st
      rule = C.Path2DItem [C.MoveTo (0.0, 0.5), C.LineTo (cardW, 0.5)]
               Nothing C.FillNonZero (Just (strokeOf (rgb 0.84 0.87 0.92) 0.8))
      topAccent = C.Path2DItem (rectCmds 0.0 (hdrH - 2.0) cardW 2.0) (Just fgPill) C.FillNonZero Nothing
      pillW = 72.0
      pillX = cardW - pillW - 10.0
      pill  = C.Path2DItem (rectCmds pillX 10.0 pillW 16.0) (Just bgPill) C.FillNonZero
                (Just (strokeOf fgPill 0.75))
  tTitle <- stampText fontSansBold 12.0 20.5 10.5 inkT title
  tSub   <- stampText fontSansReg  12.0  7.5  8.0 inkS subtitle
  tPill  <- stampTextRight fontSansBold (pillX + pillW - 7.0) 14.5 8.0 fgPill (statusLabel st)
  renderOverlayBox cardW hdrH bg [C.OverlayPath topAccent, C.OverlayPath rule, C.OverlayPath pill, tTitle, tSub, tPill]

buildCardFooter :: String -> String -> String -> String -> Figure
buildCardFooter line1 line2 line3 line4 = do
  let bg   = rgb 0.962 0.970 0.982
      ink1 = rgb 0.10 0.15 0.25
      ink2 = rgb 0.24 0.30 0.40
      ink3 = rgb 0.34 0.39 0.48
      rule = C.Path2DItem [C.MoveTo (0.0, ftrH - 0.5), C.LineTo (cardW, ftrH - 0.5)]
               Nothing C.FillNonZero (Just (strokeOf (rgb 0.84 0.87 0.92) 0.8))
      bot  = C.Path2DItem [C.MoveTo (0.0, 0.5), C.LineTo (cardW, 0.5)]
               Nothing C.FillNonZero (Just (strokeOf (rgb 0.80 0.84 0.90) 0.9))
  t1 <- stampText fontMono 10.0 53.5 7.4 ink1 (clipText 80 line1)
  t2 <- stampText fontMono 10.0 38.5 7.2 ink2 (clipText 84 line2)
  t3 <- stampText fontMono 10.0 23.5 7.0 ink3 (clipText 86 line3)
  t4 <- stampText fontMono 10.0  8.5 7.0 ink3 (clipText 86 line4)
  renderOverlayBox cardW ftrH bg [C.OverlayPath rule, C.OverlayPath bot, t1, t2, t3, t4]

wrapCard :: String -> String -> ProofStatus -> Figure -> (String, String, String, String) -> Figure
wrapCard title subtitle st diag (l1, l2, l3, l4) =
  vstackM
    [ buildCardHeader title subtitle st
    , diag
    , buildCardFooter l1 l2 l3 l4
    ]

-- ============================================================================
-- Panel 1: Euler Line & Feuerbach Nine-Point Circle
-- ============================================================================

sceneNinePoint :: (SceneSpec, (PtVar, PtVar, PtVar), (PtVar, PtVar, PtVar, PtVar, PtVar, PtVar))
sceneNinePoint =
  let (pA, s1)  = addUnconstrainedPoint "A" (0.0, 1.0, 0.0, 0.8) emptyScene
      (pB, s2)  = addUnconstrainedPoint "B" (3.8, 5.0, 0.0, 0.8) s1
      (pC, s3)  = addUnconstrainedPoint "C" (1.2, 2.8, 2.7, 3.8) s2
      (pO, s4)  = addFreePointNamed "O"  (2.3, 1.4) s3
      (pH, s5)  = addFreePointNamed "H"  (2.0, 1.8) s4
      (pN, s6)  = addFreePointNamed "N"  (2.1, 1.6) s5
      (mC, s7)  = addFreePointNamed "Mc" (2.3, 0.2) s6
      (mA, s8)  = addFreePointNamed "Ma" (3.2, 1.8) s7
      (hC, s9)  = addFreePointNamed "Hc" (2.0, 0.2) s8
      (eC, s10) = addFreePointNamed "Ec" (2.0, 2.5) s9
      sc = assuming [NonCollinear pA pB pC]
         $ addConstraints
             [ CEqualDist pO pA pO pB, CEqualDist pO pB pO pC
             , CPerpendicular pA pH pB pC, CPerpendicular pB pH pC pA
             , CMidpoint pN pO pH
             , CMidpoint mC pA pB, CMidpoint mA pB pC
             , CCollinear hC pA pB, CPerpendicular pC hC pA pB
             , CMidpoint eC pC pH
             ] s10
  in (sc, (pA, pB, pC), (pO, pH, pN, mC, hC, eC))

panelEulerNinePoint :: Figure
panelEulerNinePoint = do
  let fig = ptFigure themeTextbook
      ss  = ftStrokeScale fig
      ink = fpInk (ftPalette fig)
      cobalt  = figureAccent fig 0
      carmine = figureAccent fig 1
      pine    = figureAccent fig 2
      amber   = rgb 0.78 0.46 0.08

      -- Live discovery & proof for Euler Line
      (scE, _, (eO, eG, eH)) = sceneEulerLine
      provedE = findAndProveConjectures 7 4 scE
      eConjs  = [pc | pc <- provedE, conjKind (pcConjecture pc) == ConjCollinear "O" "G" "H"]
      prEuler = case eConjs of
                  (pc : _) -> pcProof pc
                  []       -> provePredicate scE (CCollinear eO eG eH)
      eDesc   = case eConjs of
                  (pc : _) -> formatConjecture (pcConjecture pc)
                  []       -> "Collinear(O, G, H)"

      -- Live proofs for Nine-Point Circle (altitude foot & Euler midpoint)
      (sc9, _, (_, _, pN, mC, hC, eC)) = sceneNinePoint
      prFoot = provePredicate sc9 (CEqualDist pN mC pN hC)
      prEMid = provePredicate sc9 (CEqualDist pN mC pN eC)
      st     = combineStatus [prEuler, prFoot, prEMid]

      -- Crisp acute scalene triangle for museum-grade geometry layout
      (a, b, c) = ((0.15, 0.25), (5.05, 0.25), (1.55, 3.45))
      gPt = centroid a b c
  oPt <- labResult (circumcenter a b c)
  hPt <- labResult (orthocenter a b c)
  (nPt, r9) <- labResult (ninePointCircle a b c)
  let rO = dist2 oPt a
      (ma, mb, mc) = medialTriangle a b c
      ea = midpoint2 a hPt
      eb = midpoint2 b hPt
      ec = midpoint2 c hPt
  ha <- labResult (projectOntoLine a b c)
  hb <- labResult (projectOntoLine b c a)
  hc <- labResult (projectOntoLine c a b)
  eDir <- labResult (unit2 oPt hPt)
  let e0 = (fst oPt - 0.55 * fst eDir, snd oPt - 0.55 * snd eDir)
      e1 = (fst hPt + 0.55 * fst eDir, snd hPt + 0.55 * snd eDir)
      items =
        [ euFillCircle (rgba 0.11 0.29 0.58 0.04) (rgba 0.11 0.29 0.58 0.45) (ssThin ss) oPt rO
        , euFillCircle (rgba 0.11 0.48 0.28 0.09) pine (ssSemiThick ss * 1.05) nPt r9
        , euPolygon ink (ssSemiThick ss * 1.05) [a, b, c]
        , euDashed (rgba 0.45 0.48 0.54 0.55) (ssVeryThin ss * 1.15) [2.5, 2.0] a ha
        , euDashed (rgba 0.45 0.48 0.54 0.55) (ssVeryThin ss * 1.15) [2.5, 2.0] b hb
        , euDashed (rgba 0.45 0.48 0.54 0.55) (ssVeryThin ss * 1.15) [2.5, 2.0] c hc
        , euRightAngle (rgba 0.45 0.48 0.54 0.70) (ssVeryThin ss * 1.1) 0.16 c hc a
        , euSegment carmine (ssThick ss * 1.1) e0 e1
        ]
        ++ map (euPoint 1.4 ink) [a, b, c]
        ++ map (euHollowPoint 1.5 pine)   [ma, mb, mc]
        ++ map (euHollowPoint 1.5 amber)  [ha, hb, hc]
        ++ map (euHollowPoint 1.5 cobalt) [ea, eb, ec]
        ++ [ euPoint 1.7 carmine oPt, euPoint 1.7 carmine gPt
           , euPoint 1.7 carmine hPt, euPoint 1.7 pine nPt
           , euLabel PosBelowLeft  0.70 ink a "A"
           , euLabel PosBelowRight 0.70 ink b "B"
           , euLabel PosAbove      0.70 ink c "C"
           , euLabel PosBelow      0.66 carmine oPt "O"
           , euLabel PosAboveRight 0.66 pine nPt "N"
           , euLabel PosBelowLeft  0.66 carmine gPt "G"
           , euLabel PosLeft       0.66 carmine hPt "H"
           , euLabel PosBelow      0.62 pine mc "M_c"
           , euLabel PosBelow      0.62 amber hc "H_c"
           , euLabel PosLeft       0.62 cobalt ec "E_c"
           ]
      diag = renderEuclid (euclidScene fig (-1.65, 6.85, -1.60, 4.15) (C.Viewport cardW diagH) items)
      l1 = "Euler: " ++ eDesc ++ " -> " ++ prSummary prEuler
      l2 = "9-Pt:  |NMc|=|NHc| -> " ++ prSummary prFoot
      l3 = "Stats: Euler(tri=" ++ show (prTriangularSize prEuler) ++ ",splits=" ++ show (prCaseSplits prEuler)
           ++ ")  9-Pt(tri=" ++ show (prTriangularSize prFoot) ++ ",splits=" ++ show (prCaseSplits prFoot) ++ ")"
      l4 = "Assump: " ++ formatAssumptions scE (prAssumptions prEuler)
           ++ " | NonDeg: " ++ formatNonDeg (prNonDegeneracy prEuler ++ prNonDegeneracy prFoot)
  wrapCard "01  EULER LINE & NINE-POINT CIRCLE"
           "Circumcenter O, centroid G, orthocenter H, and 9-point circle Gamma(N)"
           st diag (l1, l2, l3, l4)

-- ============================================================================
-- Panel 2: Simson-Wallace Pedal Line (Discover -> Prove Closed Loop)
-- ============================================================================

panelSimsonLine :: Figure
panelSimsonLine = do
  let fig = ptFigure themeTextbook
      ss  = ftStrokeScale fig
      ink = fpInk (ftPalette fig)
      cobalt  = figureAccent fig 0
      carmine = figureAccent fig 1
      pine    = figureAccent fig 2

      (scS, (vA, vB, vC), vP, cO, (vD, vE, vF)) = sceneSimsonLine
      proved = findAndProveConjectures 32 4 scS
      hits   = [pc | pc <- proved, conjKind (pcConjecture pc) == ConjCollinear "D" "E" "F"]
      prSim  = case hits of
                 (pc : _) -> pcProof pc
                 []       -> provePredicate scS (CCollinear vD vE vF)
      sDesc  = case hits of
                 (pc : _) -> formatConjecture (pcConjecture pc)
                 []       -> "Collinear(D, E, F)"

  sol <- labResult (randomInstance 32 defaultSolveConfig scS)
  pA  <- labResult (solvedPoint sol vA)
  pB  <- labResult (solvedPoint sol vB)
  pC  <- labResult (solvedPoint sol vC)
  pP  <- labResult (solvedPoint sol vP)
  pD  <- labResult (solvedPoint sol vD)
  pE  <- labResult (solvedPoint sol vE)
  pF  <- labResult (solvedPoint sol vF)
  (oCen, oRad) <- labResult (solvedCircle sol cO)

  sDir <- labResult (unit2 pE pF)
  let feet = [pD, pE, pF]
      -- Order the three collinear feet along their direction vector
      proj t = (fst t - fst pE) * fst sDir + (snd t - snd pE) * snd sDir
      sMin = minimum (map proj feet) - 0.55
      sMax = maximum (map proj feet) + 0.55
      s0   = (fst pE + sMin * fst sDir, snd pE + sMin * snd sDir)
      s1   = (fst pE + sMax * fst sDir, snd pE + sMax * snd sDir)
      xs   = map fst ([pA, pB, pC, pP, pD, pE, pF, s0, s1] ++ [(fst oCen - oRad, 0.0), (fst oCen + oRad, 0.0)])
      ys   = map snd ([pA, pB, pC, pP, pD, pE, pF, s0, s1] ++ [(0.0, snd oCen - oRad), (0.0, snd oCen + oRad)])
      xMin = minimum xs - 0.45
      xMax = maximum xs + 0.45
      yMin = minimum ys - 0.35
      yMax = maximum ys + 0.35
      items =
        [ euFillCircle (rgba 0.11 0.29 0.58 0.05) (rgba 0.11 0.29 0.58 0.50) (ssThin ss * 1.1) oCen oRad
        , euFillPolygon (rgba 0.11 0.29 0.58 0.06) [pA, pB, pC]
        , euPolygon ink (ssSemiThick ss * 1.05) [pA, pB, pC]
        , euDashed (rgba 0.45 0.48 0.54 0.55) (ssVeryThin ss * 1.15) [2.5, 2.0] pB pF
        , euDashed (rgba 0.45 0.48 0.54 0.55) (ssVeryThin ss * 1.15) [2.5, 2.0] pC pE
        , euDashed (rgba 0.45 0.48 0.54 0.55) (ssVeryThin ss * 1.15) [2.5, 2.0] pB pD
        , euDashed pine (ssThin ss) [3.0, 2.0] pP pD
        , euDashed pine (ssThin ss) [3.0, 2.0] pP pE
        , euDashed pine (ssThin ss) [3.0, 2.0] pP pF
        , euRightAngle pine (ssVeryThin ss * 1.15) 0.18 pP pD pB
        , euRightAngle pine (ssVeryThin ss * 1.15) 0.18 pP pE pC
        , euRightAngle pine (ssVeryThin ss * 1.15) 0.18 pP pF pA
        , euSegment carmine (ssThick ss * 1.15) s0 s1
        ]
        ++ map (euPoint 1.4 ink) [pA, pB, pC]
        ++ [ euPoint 1.9 cobalt pP ]
        ++ map (euHollowPoint 1.6 carmine) [pD, pE, pF]
        ++ [ euLabel PosBelowLeft  0.70 ink pA "A"
           , euLabel PosBelow      0.70 ink pB "B"
           , euLabel PosAbove      0.70 ink pC "C"
           , euLabel PosAboveRight 0.72 cobalt pP "P"
           , euLabel PosRight      0.66 carmine pD "D"
           , euLabel PosAboveLeft  0.66 carmine pE "E"
           , euLabel PosBelowRight 0.66 carmine pF "F"
           ]
      diag = renderEuclid (euclidScene fig (xMin, xMax, yMin, yMax) (C.Viewport cardW diagH) items)
      l1 = "Discovered: " ++ sDesc ++ " -> " ++ prSummary prSim
      l2 = "Pipeline:   FindGeometricConjectures(4 instances) -> WuProver"
      l3 = "Stats:      tri=" ++ show (prTriangularSize prSim) ++ " eqs | special-case splits="
           ++ show (prCaseSplits prSim)
      l4 = "Assump:     " ++ formatAssumptions scS (prAssumptions prSim)
           ++ " | NonDeg: " ++ formatNonDeg (prNonDegeneracy prSim)
  wrapCard "02  SIMSON-WALLACE PEDAL LINE"
           "Perpendicular feet D, E, F from any circumcircle point P are collinear"
           (prStatus prSim) diag (l1, l2, l3, l4)

-- ============================================================================
-- Panel 3: Orthocenter Reflection Theorem
-- ============================================================================

sceneOrthocenterRefl :: (SceneSpec, (PtVar, PtVar, PtVar), (PtVar, PtVar, PtVar, PtVar))
sceneOrthocenterRefl =
  let (rA, s1) = addUnconstrainedPoint "A" (0.2, 0.9, 0.1, 0.7) emptyScene
      (rB, s2) = addUnconstrainedPoint "B" (3.8, 4.9, 0.0, 0.7) s1
      (rC, s3) = addUnconstrainedPoint "C" (1.3, 2.8, 2.7, 3.8) s2
      (rO, s4) = addFreePointNamed "O"  (2.3, 1.5) s3
      (rH, s5) = addFreePointNamed "H"  (2.2, 1.8) s4
      (rF, s6) = addFreePointNamed "Hc" (2.2, 0.2) s5
      (rK, s7) = addFreePointNamed "Kc" (2.2, -1.2) s6
      sc = assuming [NonCollinear rA rB rC]
         $ addConstraints
             [ CEqualDist rO rA rO rB, CEqualDist rO rB rO rC
             , CPerpendicular rA rH rB rC, CPerpendicular rB rH rC rA
             , CCollinear rF rA rB, CPerpendicular rC rF rA rB
             , CMidpoint rF rH rK
             ] s7
  in (sc, (rA, rB, rC), (rO, rH, rF, rK))

panelOrthocenterRefl :: Figure
panelOrthocenterRefl = do
  let fig = ptFigure themeTextbook
      ss  = ftStrokeScale fig
      ink = fpInk (ftPalette fig)
      cobalt  = figureAccent fig 0
      carmine = figureAccent fig 1
      pine    = figureAccent fig 2

      (scR, (rA, _, _), (rO, _, _, rK)) = sceneOrthocenterRefl
      prRefl = provePredicate scR (CEqualDist rO rK rO rA)

      (a, b, c) = ((0.35, 0.55), (4.85, 0.55), (1.75, 3.55))
  oPt <- labResult (circumcenter a b c)
  hPt <- labResult (orthocenter a b c)
  ha  <- labResult (projectOntoLine a b c)
  hb  <- labResult (projectOntoLine b c a)
  hc  <- labResult (projectOntoLine c a b)
  ka  <- labResult (reflectOverLine hPt b c)
  kb  <- labResult (reflectOverLine hPt c a)
  kc  <- labResult (reflectOverLine hPt a b)
  let radO = dist2 oPt a
      items =
        [ euFillCircle (rgba 0.11 0.29 0.58 0.05) cobalt (ssSemiThick ss * 1.05) oPt radO
        , euFillPolygon (rgba 0.78 0.46 0.08 0.07) [ka, kb, kc]
        , euDashed (rgba 0.78 0.46 0.08 0.55) (ssThin ss) [3.0, 2.0] ka kb
        , euDashed (rgba 0.78 0.46 0.08 0.55) (ssThin ss) [3.0, 2.0] kb kc
        , euDashed (rgba 0.78 0.46 0.08 0.55) (ssThin ss) [3.0, 2.0] kc ka
        , euFillPolygon (rgba 0.11 0.29 0.58 0.06) [a, b, c]
        , euPolygon ink (ssSemiThick ss * 1.05) [a, b, c]
        , euDashed pine (ssThin ss) [2.5, 2.0] a ka
        , euDashed pine (ssThin ss) [2.5, 2.0] b kb
        , euDashed pine (ssThin ss) [2.5, 2.0] c kc
        , euSegment carmine (ssThick ss * 0.95) hPt kc
        , euRightAngle pine (ssVeryThin ss * 1.15) 0.17 c hc a
        , euRightAngle pine (ssVeryThin ss * 1.15) 0.17 a ha b
        , euRightAngle pine (ssVeryThin ss * 1.15) 0.17 b hb c
        , euSegmentMark carmine (ssThin ss) 1 hPt hc
        , euSegmentMark carmine (ssThin ss) 1 hc kc
        ]
        ++ map (euPoint 1.4 ink) [a, b, c]
        ++ [ euPoint 1.6 cobalt oPt, euPoint 1.7 carmine hPt ]
        ++ map (euHollowPoint 1.3 pine) [ha, hb, hc]
        ++ map (euHollowPoint 1.7 carmine) [ka, kb, kc]
        ++ [ euLabel PosBelowLeft  0.70 ink a "A"
           , euLabel PosBelowRight 0.70 ink b "B"
           , euLabel PosAbove      0.70 ink c "C"
           , euLabel PosRight      0.66 cobalt oPt "O"
           , euLabel PosAboveLeft  0.66 carmine hPt "H"
           , euLabel PosAboveRight 0.66 carmine ka "K_a"
           , euLabel PosLeft       0.66 carmine kb "K_b"
           , euLabel PosBelow      0.66 carmine kc "K_c"
           ]
      diag = renderEuclid (euclidScene fig (-1.60, 6.75, -1.25, 4.15) (C.Viewport cardW diagH) items)
      l1 = "Target: |O-Kc| = |O-A| -> " ++ prSummary prRefl
      l2 = "Mirror: Kc = reflect_AB(H) lies on circumcircle Omega(O)"
      l3 = "Stats:  tri=" ++ show (prTriangularSize prRefl) ++ " eqs | case splits="
           ++ show (prCaseSplits prRefl)
      l4 = "Assump: " ++ formatAssumptions scR (prAssumptions prRefl)
           ++ " | NonDeg: " ++ formatNonDeg (prNonDegeneracy prRefl)
  wrapCard "03  ORTHOCENTER REFLECTION THEOREM"
           "Reflections Ka, Kb, Kc of orthocenter H across sides lie on circumcircle"
           (prStatus prRefl) diag (l1, l2, l3, l4)

-- ============================================================================
-- Panel 4: Brahmagupta's Theorem (Conditional Elimination Showcase)
-- ============================================================================

sceneBrahmagupta :: (SceneSpec, (PtVar, PtVar, PtVar, PtVar), (PtVar, PtVar, PtVar))
sceneBrahmagupta =
  let (bO, s1) = addUnconstrainedPoint "O" (2.0, 2.5, 2.0, 2.5) emptyScene
      (bA, s2) = addUnconstrainedPoint "A" (0.2, 0.8, 0.6, 1.2) s1
      (bB, s3) = addFreePointNamed "B" (3.8, 0.8) s2
      (bC, s4) = addFreePointNamed "C" (3.5, 3.5) s3
      (bD, s5) = addFreePointNamed "D" (0.6, 3.4) s4
      (bM, s6) = addFreePointNamed "M" (2.1, 2.0) s5
      (bN, s7) = addFreePointNamed "N" (2.0, 3.45) s6
      sc = assuming [NonCollinear bA bB bC, Distinct bC bD, Distinct bA bB]
         $ addConstraints
             [ CEqualDist bO bA bO bB, CEqualDist bO bA bO bC, CEqualDist bO bA bO bD
             , CCollinear bM bA bC, CCollinear bM bB bD
             , CPerpendicular bA bC bB bD
             , CMidpoint bN bC bD
             ] s7
  in (sc, (bA, bB, bC, bD), (bO, bM, bN))

panelBrahmagupta :: Figure
panelBrahmagupta = do
  let fig = ptFigure themeTextbook
      ss  = ftStrokeScale fig
      ink = fpInk (ftPalette fig)
      cobalt  = figureAccent fig 0
      carmine = figureAccent fig 1
      pine    = figureAccent fig 2

      (scB, (bA, bB, _, _), (_, bM, bN)) = sceneBrahmagupta
      prBrah = provePredicate scB (CPerpendicular bM bN bA bB)

      -- Construct an exact cyclic orthodiagonal quad on unit circle (r = 2.0)
      oPt = (0.0, 0.0)
      rO  = 2.0
      mPt = (0.38, -0.26)
      -- Horizontal chord AC (slope tan 20 deg) & perpendicular chord BD
      ang = 0.34
      d1  = (cos ang, sin ang)
      d2  = (-sin ang, cos ang)
  hit1 <- labResult (interLC mPt (fst mPt + fst d1, snd mPt + snd d1) oPt rO)
  hit2 <- labResult (interLC mPt (fst mPt + fst d2, snd mPt + snd d2) oPt rO)
  (pA, pC) <- labResult (chordEnds hit1)
  (pB, pD) <- labResult (chordEnds hit2)
  let pN = midpoint2 pC pD
  pF <- labResult (projectOntoLine mPt pA pB)
  let items =
        [ euFillCircle (rgba 0.11 0.29 0.58 0.05) cobalt (ssSemiThick ss * 1.05) oPt rO
        , euFillPolygon (rgba 0.11 0.29 0.58 0.06) [pA, pB, pC, pD]
        , euPolygon ink (ssSemiThick ss * 1.05) [pA, pB, pC, pD]
        , euDashed pine (ssThin ss * 1.05) [3.0, 2.0] pA pC
        , euDashed pine (ssThin ss * 1.05) [3.0, 2.0] pB pD
        , euRightAngle pine (ssVeryThin ss * 1.2) 0.18 pA mPt pB
        , euSegment carmine (ssThick ss * 1.15) pN pF
        , euRightAngle carmine (ssVeryThin ss * 1.2) 0.18 mPt pF pA
        , euSegmentMark carmine (ssThin ss) 2 pC pN
        , euSegmentMark carmine (ssThin ss) 2 pN pD
        ]
        ++ map (euPoint 1.4 ink) [pA, pB, pC, pD]
        ++ [ euPoint 1.5 cobalt oPt, euPoint 1.7 pine mPt
           , euHollowPoint 1.7 carmine pN, euHollowPoint 1.7 carmine pF
           , euLabel PosBelowLeft  0.70 ink pA "A"
           , euLabel PosBelowRight 0.70 ink pB "B"
           , euLabel PosAboveRight 0.70 ink pC "C"
           , euLabel PosAboveLeft  0.70 ink pD "D"
           , euLabel PosLeft       0.64 cobalt oPt "O"
           , euLabel PosBelowRight 0.66 pine mPt "M"
           , euLabel PosAboveRight 0.66 carmine pN "N"
           , euLabel PosBelow      0.66 carmine pF "F"
           ]
      diag = renderEuclid (euclidScene fig (-3.95, 3.95, -2.35, 2.35) (C.Viewport cardW diagH) items)
      ndList = prNonDegeneracy prBrah
      nd1 = case ndList of
              (x : _) -> x
              []      -> "none"
      nd2 = case ndList of
              (_ : rest) | not (null rest) -> intercalate "; " rest
              _                            -> "none"
      l1 = "Target: MN perp AB -> " ++ show (prStatus prBrah)
           ++ " (tri=" ++ show (prTriangularSize prBrah) ++ ", splits=" ++ show (prCaseSplits prBrah) ++ ")"
      l2 = "Orig:   " ++ formatAssumptions scB (prAssumptions prBrah)
      l3 = "Elim 1: " ++ nd1
      l4 = "Elim 2: " ++ nd2
  wrapCard "04  BRAHMAGUPTA'S THEOREM"
           "Orthodiagonal cyclic quad: altitude from M to AB bisects CD at N"
           (prStatus prBrah) diag (l1, l2, l3, l4)

-- ============================================================================
-- Full Poster Assembly
-- ============================================================================

figure :: Figure
figure =
  vstackSepM gapPt
    [ buildMasthead
    , gridSepM 2 gapPt gapPt
        [ panelEulerNinePoint
        , panelSimsonLine
        , panelOrthocenterRefl
        , panelBrahmagupta
        ]
    ]
