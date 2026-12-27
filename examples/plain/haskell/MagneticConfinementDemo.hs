-- MagneticConfinementDemo.hs
-- Pure Haskell2010 procedural 3D Twisted Bean-Shaped Magnetic Confinement Plasma
-- (Stellarator / Strongly-Shaped Tokamak nested flux surfaces):
--   * 3-field-period helically twisted bean-shaped nested flux surfaces (245 deg cutaway)
--   * Glowing golden-amber core plasma (rho = 0.46) + translucent mid shell (rho = 0.72)
--   * Outer Last Closed Flux Surface (LCFS, rho = 1.00) with diverging Red-White-Blue
--     magnetic field strength / MHD perturbation heatmap (Type 4 Gouraud vertex colors)
--   * 3D integrated helical magnetic field lines (rotational transform iota = 0.86)
--   * 12 translucent metallic toroidal field (TF) coils + central support solenoid column
--   * Bilingual Chinese/English scientific callouts & |B| diverging colorbar
module Main (main, renderPreview) where

import Data.List (foldl')
import DemoMesh
import DemoText
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Viewport, Camera & Plasma Geometry Parameters
--------------------------------------------------------------------------------

vpW, vpH :: Double
vpW = 740.0
vpH = 500.0

camEyePos :: Pt3
camEyePos = (0.35, -17.8, 5.55)

camTargetPos :: Pt3
camTargetPos = (0.0, 0.0, 0.15)

camFov :: Double
camFov = 33.0

majorR :: Double
majorR = 3.15

-- Cutaway toroidal arc (leaves front 115 deg open so both bean-shaped cross-sections face camera)
phiStart, phiEnd :: Double
phiStart = -0.18 * pi
phiEnd   =  1.18 * pi

-- Field periods (N_fp = 3 gives clear helical bean-to-teardrop twist like W7-X / reference)
nFieldPeriods :: Double
nFieldPeriods = 3.0

-- Rotational transform iota = 1 / q for helical magnetic field lines
iotaVal :: Double
iotaVal = 0.86

--------------------------------------------------------------------------------
-- 2. Math, Shading & Mesh Accumulator Helpers
--------------------------------------------------------------------------------

clamp01 :: Double -> Double
clamp01 x
  | x < 0.0   = 0.0
  | x > 1.0   = 1.0
  | otherwise = x

lerp :: Double -> Double -> Double -> Double
lerp a b t = a + (b - a) * t

lerpRgb :: (Double, Double, Double) -> (Double, Double, Double) -> Double -> (Double, Double, Double)
lerpRgb (r0, g0, b0) (r1, g1, b1) t =
  (lerp r0 r1 t, lerp g0 g1 t, lerp b0 b1 t)

-- Diverging scientific colormap: Deep Cobalt Blue -> Ice Blue -> Crisp White -> Coral -> Crimson Red
divergingRWB :: Double -> (Double, Double, Double)
divergingRWB s0 =
  let s  = clamp01 s0
      c0 = (0.12, 0.24, 0.72)  -- Deep cobalt blue
      c1 = (0.34, 0.56, 0.90)  -- Mid cerulean
      c2 = (0.95, 0.96, 0.98)  -- Crisp white nodal band
      c3 = (0.90, 0.26, 0.22)  -- Vivid vermilion-red
      c4 = (0.64, 0.06, 0.12)  -- Deep crimson
  in if s < 0.25 then lerpRgb c0 c1 (s / 0.25)
     else if s < 0.50 then lerpRgb c1 c2 ((s - 0.25) / 0.25)
     else if s < 0.75 then lerpRgb c2 c3 ((s - 0.50) / 0.25)
     else lerpRgb c3 c4 ((s - 0.75) / 0.25)

tangentFrame :: Vec3 -> (Vec3, Vec3)
tangentFrame n =
  let ref = if abs (let (_, _, z) = n in z) < 0.85 then (0.0, 0.0, 1.0) else (1.0, 0.0, 0.0)
      u   = vUnit (vCross ref n)
      v   = vUnit (vCross n u)
  in (u, v)

finalizePlain :: MeshChunk -> Draw Mesh3D
finalizePlain (MeshChunk vss _ fss _) =
  meshPolyhedron (concat (reverse vss)) (concat (reverse fss))

--------------------------------------------------------------------------------
-- 3. 3D Twisted Bean-Shaped Nested Magnetic Flux Surface Parameterization
--------------------------------------------------------------------------------

-- Helical magnetic axis position (R_ax, Z_ax) at toroidal angle phi
axisRZ :: Double -> (Double, Double)
axisRZ phi =
  let rAx = majorR + 0.24 * cos (nFieldPeriods * phi)
      zAx = 0.18 * sin (nFieldPeriods * phi)
  in (rAx, zAx)

axisPt :: Double -> Pt3
axisPt phi =
  let (rAx, zAx) = axisRZ phi
  in (rAx * cos phi, rAx * sin phi, zAx)

-- Point on flux surface (rho in (0, 1], poloidal angle th, toroidal angle phi)
fluxPoint :: Double -> Double -> Double -> Pt3
fluxPoint rho th phi =
  let -- Strongly shaped bean/crescent cross-section (indented inboard, arched outboard)
      -- Smoothly modulates indentation along toroidal period for authentic 3D stellarator shape
      modB = 0.85 + 0.25 * cos (nFieldPeriods * phi)
      u0   = rho * (0.78 * cos th + 0.34 * modB * cos (2.0 * th) - 0.05 * cos (3.0 * th))
      v0   = rho * (1.28 * sin th + 0.16 * modB * sin (2.0 * th))
      -- Helical rotation of cross-section around the magnetic axis
      alpha = 0.5 * nFieldPeriods * phi + 0.25
      u     = u0 * cos alpha - v0 * sin alpha
      v     = u0 * sin alpha + v0 * cos alpha
      (rAx, zAx) = axisRZ phi
      rCyl  = rAx + u
      zCyl  = zAx + v
  in (rCyl * cos phi, rCyl * sin phi, zCyl)

fluxNormal :: Double -> Double -> Double -> Vec3
fluxNormal rho th phi =
  let e  = 0.002
      pt1 = vSub (fluxPoint rho (th + e) phi) (fluxPoint rho (th - e) phi)
      pp1 = vSub (fluxPoint rho th (phi + e)) (fluxPoint rho th (phi - e))
  in vUnit (vCross pt1 pp1)

-- Magnetic field strength / MHD helical perturbation scalar in [0, 1] on LCFS
lcfsFieldScalar :: Double -> Double -> Double
lcfsFieldScalar th phi =
  let -- Helical ripple + toroidal 1/R gradient + ballooning harmonic
      s1 = 0.52 * sin (2.0 * th - nFieldPeriods * phi + 0.4)
      s2 = 0.34 * cos (th + 0.6)
      s3 = 0.22 * cos (3.0 * th - 2.0 * nFieldPeriods * phi)
  in clamp01 (0.50 + 0.46 * (s1 + s2 + s3))

-- Smooth glossy scientific shader for colored surfaces
shadePlasma :: (Double, Double, Double) -> Pt3 -> Vec3 -> (Double, Double, Double)
shadePlasma baseCol p n0 =
  let v    = vUnit (vSub camEyePos p)
      n    = if vDot n0 v >= 0.0 then n0 else vScale (-1.0) n0
      lKey = vUnit (-0.42, -0.60, 0.68)
      lFil = vUnit ( 0.68, -0.24, -0.30)
      hVec = vUnit (vAdd lKey v)
      ndK  = max 0.0 (vDot n lKey)
      ndF  = max 0.0 (vDot n lFil)
      ndv  = max 0.0 (vDot n v)
      spec = 0.30 * (max 0.0 (vDot n hVec) ** 24.0)
      rim  = 0.14 * ((1.0 - ndv) ** 2.2)
      lit  = 0.34 + 0.64 * (ndK ** 0.82) + 0.20 * ndF
      (r, g, b) = baseCol
  in ( clamp01 (r * lit + spec + 0.65 * rim)
     , clamp01 (g * lit + spec + 0.72 * rim)
     , clamp01 (b * lit + spec + 0.82 * rim) )

-- Build a flux surface tube over [phi0, phi1] with optional custom vertex coloring
buildFluxSurface :: Double -> Double -> Double -> Int -> Int -> (Double -> Double -> (Double, Double, Double)) -> Draw Mesh3D
buildFluxSurface rho p0 p1 nPhi nTh colorFn = do
  let ptsAndCols =
        [ let phi = p0 + (p1 - p0) * (fromIntegral i / fromIntegral nPhi)
              th  = 2.0 * pi * fromIntegral j / fromIntegral nTh
              p   = fluxPoint rho th phi
              n   = fluxNormal rho th phi
              c   = shadePlasma (colorFn th phi) p n
          in (p, c)
        | i <- [0 .. nPhi]
        , j <- [0 .. nTh - 1]
        ]
      verts = map fst ptsAndCols
      cols  = map snd ptsAndCols
      idx i j = i * nTh + (j `mod` nTh)
      faces = concat
        [ [ [idx i j, idx (i + 1) j, idx (i + 1) (j + 1)]
          , [idx i j, idx (i + 1) (j + 1), idx i (j + 1)]
          ]
        | i <- [0 .. nPhi - 1]
        , j <- [0 .. nTh - 1]
        ]
  coloredMesh verts cols faces

-- Build thin annular end-cap ring at a cutaway plane phiCut between rhoIn and rhoOut
buildCutCapRing :: Double -> Double -> Double -> Int -> (Double, Double, Double) -> Draw Mesh3D
buildCutCapRing phiCut rhoIn rhoOut nTh baseCol = do
  let pts =
        [ fluxPoint rho (2.0 * pi * fromIntegral j / fromIntegral nTh) phiCut
        | rho <- [rhoIn, rhoOut]
        , j   <- [0 .. nTh - 1]
        ]
      nVec = vUnit (vSub (axisPt (phiCut + 0.01)) (axisPt (phiCut - 0.01)))
      cols = [ shadePlasma baseCol p nVec | p <- pts ]
      faces = concat
        [ let jN = (j + 1) `mod` nTh
          in [ [j, nTh + j, nTh + jN], [j, nTh + jN, jN] ]
        | j <- [0 .. nTh - 1]
        ]
  coloredMesh pts cols faces

--------------------------------------------------------------------------------
-- 4. Translucent Metallic Toroidal Field (TF) Coils & Central Support Column
--------------------------------------------------------------------------------

-- Add a closed swept rectangular-bevel coil tube around a closed 3D loop
addCoilLoop :: [Pt3] -> Double -> Double -> MeshChunk -> MeshChunk
addCoilLoop pts wRad hRad (MeshChunk vss css fss baseIx) =
  let nPts = length pts
      pAt i = pts !! (i `mod` nPts)
      tangs = [ vUnit (vSub (pAt (i + 1)) (pAt (i - 1))) | i <- [0 .. nPts - 1] ]
      -- Compute radial-outward normal relative to loop centroid for twist-free coil framing
      cent = vScale (1.0 / fromIntegral nPts) (foldl' vAdd (0.0, 0.0, 0.0) pts)
      profile :: [(Double, Double)]
      profile =
        [ ( wRad,  0.65 * hRad), ( 0.65 * wRad,  hRad)
        , (-0.65 * wRad,  hRad), (-wRad,  0.65 * hRad)
        , (-wRad, -0.65 * hRad), (-0.65 * wRad, -hRad)
        , ( 0.65 * wRad, -hRad), ( wRad, -0.65 * hRad)
        ]
      nRing = length profile
      allV = concat
        [ let rVec  = vSub p cent
              uRaw  = vSub rVec (vScale (vDot rVec t) t)
              u     = if vNorm uRaw > 1.0e-5 then vUnit uRaw else fst (tangentFrame t)
              v     = vUnit (vCross t u)
          in [ vAdd p (vAdd (vScale pu u) (vScale pv v)) | (pu, pv) <- profile ]
        | (p, t) <- zip pts tangs
        ]
      fs = concat
        [ [ face
          | j <- [0 .. nRing - 1]
          , let jN = (j + 1) `mod` nRing
                iN = (i + 1) `mod` nPts
                r0 = baseIx + i  * nRing
                r1 = baseIx + iN * nRing
          , face <- [[r0 + j, r1 + jN, r1 + j], [r0 + j, r0 + jN, r1 + jN]]
          ]
        | i <- [0 .. nPts - 1]
        ]
  in MeshChunk (allV : vss) css (fs : fss) (baseIx + length allV)

-- Build 10 translucent silver-steel D-shaped Toroidal Field coils + 2 central support columns
buildCoilsMesh :: Draw Mesh3D
buildCoilsMesh = do
  let nCoils = 10 :: Int
      nSeg   = 44 :: Int
      coilLoop k =
        let phi = 2.0 * pi * fromIntegral k / fromIntegral nCoils + 0.14
            -- Rounded Princeton-D / racetrack coil encircling the twisted plasma envelope
            ptAt s =
              let th  = 2.0 * pi * fromIntegral s / fromIntegral nSeg
                  rD  = majorR + 1.88 * cos th - 0.34 * sin th * sin th
                  zD  = 2.28 * sin th
              in (rD * cos phi, rD * sin phi, zD)
        in [ ptAt s | s <- [0 .. nSeg - 1] ]

      accCoils = foldl' (\a k -> addCoilLoop (coilLoop k) 0.11 0.15 a) emptyChunk [0 .. nCoils - 1]

      -- Central solenoid cylinder (open top/bottom, translucent steel column)
      nCyl = 24 :: Int
      rSol = 0.88
      zH   = 2.45
      baseIx = mcCount accCoils
      solVerts =
        [ (rSol * cos a, rSol * sin a, z)
        | z <- [-zH, zH]
        , j <- [0 .. nCyl - 1]
        , let a = 2.0 * pi * fromIntegral j / fromIntegral nCyl
        ]
      solFaces = concat
        [ let jN = (j + 1) `mod` nCyl
          in [ [baseIx + j, baseIx + jN, baseIx + nCyl + jN]
             , [baseIx + j, baseIx + nCyl + jN, baseIx + nCyl + j] ]
        | j <- [0 .. nCyl - 1]
        ]
      accAll = addChunk solVerts [] solFaces accCoils
  finalizePlain accAll

--------------------------------------------------------------------------------
-- 5. 3D Helical Magnetic Field Lines & Cutaway Nested Contours
--------------------------------------------------------------------------------

buildFieldLines :: Scene3D
buildFieldLines =
  let -- 18 dense helical field lines winding over the outer LCFS (rho = 1.015)
      nLines = 18 :: Int
      nStep  = 110 :: Int
      lcfsLines =
        [ [ let t   = fromIntegral s / fromIntegral nStep
                phi = phiStart + (phiEnd - phiStart) * t
                th  = th0 + iotaVal * (phi - phiStart)
            in fluxPoint 1.018 th phi
          | s <- [0 .. nStep] ]
        | k <- [0 .. nLines - 1]
        , let th0 = 2.0 * pi * fromIntegral k / fromIntegral nLines
        ]
      -- Poloidal cross-section rings along the LCFS for subtle grid structure
      polRings =
        [ [ fluxPoint 1.014 (2.0 * pi * fromIntegral s / 48.0) phi | s <- [0 .. 48 :: Int] ]
        | k <- [0 .. 12 :: Int]
        , let phi = phiStart + (phiEnd - phiStart) * (fromIntegral k / 12.0)
        ]
      -- Cutaway nested flux contours at both cut faces (phiStart and phiEnd)
      cutRings =
        [ [ fluxPoint rho (2.0 * pi * fromIntegral s / 56.0) phiCut | s <- [0 .. 56 :: Int] ]
        | phiCut <- [phiStart, phiEnd]
        , rho    <- [0.28, 0.46, 0.72, 1.00]
        ]
      -- Helical magnetic axis centerline (extending slightly into cutaway gap)
      axisCurve =
        [ axisPt (phiStart - 0.12 + (phiEnd - phiStart + 0.24) * (fromIntegral s / 100.0))
        | s <- [0 .. 100 :: Int] ]

      stField = strokeSolid (rgba 0.08 0.10 0.18 0.54) 0.40
      stPol   = strokeSolid (rgba 0.18 0.22 0.30 0.24) 0.24
      stCut   = strokeSolid (rgba 0.16 0.18 0.24 0.72) 0.55
      stAxis  = strokeSolid (rgb  0.98 0.76 0.16)      1.20
  in mconcat
       ( [ curveNode (Curve3D pts []) stField Nothing | pts <- lcfsLines ]
      ++ [ curveNode (Curve3D pts []) stPol   Nothing | pts <- polRings ]
      ++ [ curveNode (Curve3D pts []) stCut   Nothing | pts <- cutRings ]
      ++ [ curveNode (Curve3D axisCurve []) stAxis Nothing ]
       )

--------------------------------------------------------------------------------
-- 6. Bilingual Scientific Annotation Overlay & |B| Diverging Colorbar
--------------------------------------------------------------------------------

-- Exact pinhole camera projection matching MathDraw's perspective view
project3D :: Pt3 -> Pt2
project3D p =
  let fwd    = vUnit (vSub camTargetPos camEyePos)
      right  = vUnit (vCross fwd (0.0, 0.0, 1.0))
      up     = vCross right fwd
      d      = vSub p camEyePos
      xc     = vDot d right
      yc     = vDot d up
      zc     = vDot d fwd
      f      = 1.0 / tan (0.5 * camFov * pi / 180.0)
      aspect = vpW / vpH
      ndcX   = (xc / zc) * (f / aspect)
      ndcY   = (yc / zc) * f
  in (0.5 * vpW * (1.0 + ndcX), 0.5 * vpH * (1.0 + ndcY))

rectCmds :: Double -> Double -> Double -> Double -> [PathCmd]
rectCmds x y w h =
  [ MoveTo (x, y), LineTo (x + w, y), LineTo (x + w, y + h), LineTo (x, y + h), ClosePath ]

polyCmds :: [Pt2] -> [PathCmd]
polyCmds []       = []
polyCmds (p : ps) = MoveTo p : map LineTo ps

circleCmds :: Pt2 -> Double -> Int -> [PathCmd]
circleCmds (cx, cy) rad n =
  let pts =
        [ (cx + rad * cos a, cy + rad * sin a)
        | i <- [0 .. n - 1]
        , let a = 2.0 * pi * fromIntegral i / fromIntegral n
        ]
  in case pts of
       []      -> []
       p0 : ps -> MoveTo p0 : map LineTo ps ++ [ClosePath]

buildOverlay :: Fonts -> Draw Overlay2DLayer
buildOverlay fonts = do
  let inkTitle  = rgb  0.10 0.14 0.22
      inkSub    = rgb  0.34 0.40 0.50
      inkLine   = rgba 0.18 0.24 0.34 0.78
      inkFrame  = rgba 0.68 0.73 0.80 0.74
      inkCore   = rgb  0.84 0.44 0.06
      inkField  = rgb  0.74 0.16 0.18

      stFrame   = strokeSolid inkFrame 0.70
      stLeader  = strokeSolid inkLine  0.65

      border = pathItem (rectCmds 14.0 14.0 (vpW - 28.0) (vpH - 28.0)) Nothing (Just stFrame)

      -- 6 anatomical callouts with exact 3D anchors computed on the geometry
      pLCFS   = fluxPoint 1.00 0.65 (0.18 * pi)
      pCore   = fluxPoint 0.42 0.25 phiStart
      pCut    = fluxPoint 0.78 2.85 phiEnd
      pCoil   = ( (majorR + 1.88 * cos 1.25) * cos (0.14 + 0.4 * pi)
                , (majorR + 1.88 * cos 1.25) * sin (0.14 + 0.4 * pi)
                , 2.28 * sin 1.25 )
      pAxis   = (0.0, -0.88, -1.05)
      pField  = fluxPoint 1.02 1.28 (0.86 * pi)

      callouts :: [(Pt3, Pt2, Double, Bool, String, String, Color)]
      callouts =
        [ ( pField, (166.0, 382.0),  28.0, False
          , "三维螺旋磁力线 (iota = 0.86)"
          , "Helical 3D Magnetic Field Lines", inkTitle )
        , ( pCut,   (154.0, 250.0),  28.0, False
          , "嵌套磁通面剖面 (psi)"
          , "Nested Bean-Shaped Flux Surfaces", inkTitle )
        , ( pAxis,  (166.0, 118.0),  28.0, False
          , "中心螺线管与磁轴"
          , "Central Solenoid & Magnetic Axis", inkTitle )
        , ( pCoil,  (548.0, 392.0), 556.0, True
          , "半透明环向场线圈 (TF)"
          , "Translucent Toroidal Field Coils (x10)", inkTitle )
        , ( pLCFS,  (548.0, 292.0), 556.0, True
          , "最外闭合磁通面 (LCFS)"
          , "Last Closed Flux Surface (|B| Map)", inkField )
        , ( pCore,  (548.0, 178.0), 556.0, True
          , "扭转豆形芯部等离子体"
          , "Twisted Bean-Shaped Core Plasma", inkCore )
        ]

      mkLeader (p3, elbow@(ex, ey), tx, isRight, _, _, col) =
        let p2  = project3D p3
            end = if isRight then (tx - 6.0, ey) else (ex - 16.0, ey)
        in [ pathItem (polyCmds [p2, elbow, end]) Nothing (Just stLeader)
           , pathItem (circleCmds p2 2.4 16) (Just col) Nothing ]

      leaderPaths = concatMap mkLeader callouts

      -- Compact horizontal |B| diverging colorbar at bottom-right
      cbX = vpW - 196.0
      cbY = 34.0
      cbW = 160.0
      cbH = 9.0
      nSw = 32 :: Int
      cbSwatches =
        [ let t0 = fromIntegral i / fromIntegral nSw
              (r, g, b) = divergingRWB t0
              x0 = cbX + cbW * t0
              w0 = cbW / fromIntegral nSw + 0.4
          in pathItem (rectCmds x0 cbY w0 cbH) (Just (rgb r g b)) Nothing
        | i <- [0 .. nSw - 1]
        ]
      cbBorder = pathItem (rectCmds cbX cbY cbW cbH) Nothing (Just (strokeSolid inkSub 0.55))

  hdrEn <- stampSpec (specLatn fonts 14.2) 30.0 (vpH - 40.0) inkTitle "MAGNETIC CONFINEMENT PLASMA"
  hdrCn <- stampSpec (specHan fonts 9.2) 30.0 (vpH - 55.5) inkSub
             "三维扭转豆形磁通面与磁力线剖面图"

  calloutStamps <- fmap concat $ mapM (\(_, (_, ey), tx, _, cn, en, col) -> do
    sCn <- stampSpec (specHan fonts 8.4) tx (ey + 1.5) col    cn
    sEn <- stampSpec (specLatn fonts 6.6) tx (ey - 8.8) inkSub en
    pure [sCn, sEn]
    ) callouts

  cbLblL <- stampSpec (specLatn fonts 6.5) cbX              (cbY + 12.0) inkSub "LOW |B|"
  cbLblM <- stampSpec (specLatn fonts 6.5) (cbX + 0.36*cbW) (cbY + 12.0) inkTitle "|B| FIELD"
  cbLblR <- stampSpec (specLatn fonts 6.5) (cbX + cbW - 30) (cbY + 12.0) inkField "HIGH |B|"
  ftLbl  <- stampSpec (specLatn fonts 6.8) 30.0 26.0 inkSub
              "NESTED FLUX SURFACES (N_fp = 3)  |  TRANSLUCENT TF COILS  |  MATHDRAW VECTOR 3D"

  let allPaths  = border : leaderPaths ++ cbSwatches ++ [cbBorder]
      allStamps = hdrEn : hdrCn : cbLblL : cbLblM : cbLblR : ftLbl : calloutStamps
  pure (overlayFromNodes (map OverlayPath allPaths ++ allStamps))

--------------------------------------------------------------------------------
-- 7. Scene Assembly
--------------------------------------------------------------------------------

buildScene :: Fonts -> Draw Box2D
buildScene fonts = do
  -- 1. Glowing inner core plasma (rho = 0.46)
  coreMesh <- buildFluxSurface 0.46 (phiStart - 0.06) (phiEnd + 0.06) 64 36
                (\_ _ -> (0.98, 0.58, 0.10))
  -- 2. Translucent intermediate flux surface (rho = 0.72)
  midMesh  <- buildFluxSurface 0.72 (phiStart - 0.03) (phiEnd + 0.03) 68 40
                (\_ _ -> (0.96, 0.72, 0.26))
  -- 3. Outer LCFS with diverging Red-White-Blue |B| heatmap (rho = 1.00)
  lcfsMesh <- buildFluxSurface 1.00 phiStart phiEnd 84 48
                (\th phi -> divergingRWB (lcfsFieldScalar th phi))
  -- 4. Clean cutaway end-caps between mid shell & LCFS at both cut planes
  cap0 <- buildCutCapRing phiStart 0.72 1.00 44 (0.86, 0.88, 0.92)
  cap1 <- buildCutCapRing phiEnd   0.72 1.00 44 (0.86, 0.88, 0.92)
  -- 5. 10 Translucent silver-steel TF coils + central solenoid column
  coilsMesh <- buildCoilsMesh
  overlay   <- buildOverlay fonts

  let coreMat = defaultMaterial
        { matBaseColor      = rgba 1.0 1.0 1.0 0.96
        , matBackColor      = Nothing
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      midMat = defaultMaterial
        { matBaseColor      = rgba 1.0 1.0 1.0 0.34
        , matBackColor      = Just (rgba 0.96 0.64 0.18 0.34)
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      lcfsMat = defaultMaterial
        { matBaseColor      = rgba 1.0 1.0 1.0 0.94
        , matBackColor      = Just (rgba 0.36 0.42 0.52 0.94)
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      capMat = defaultMaterial
        { matBaseColor      = rgba 1.0 1.0 1.0 0.55
        , matBackColor      = Nothing
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      coilMat = defaultMaterial
        { matBaseColor      = rgba 0.52 0.56 0.62 0.28
        , matBackColor      = Just (rgba 0.44 0.48 0.54 0.28)
        , matSpecular       = 0.45
        , matShininess      = 42.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      coilSil = SilhouetteSpec
        { visibleOutline = Just (strokeSolid (rgba 0.26 0.30 0.36 0.38) 0.36)
        , hiddenOutline  = Nothing
        }

      cam = defaultCamera
        { camEye    = camEyePos
        , camTarget = camTargetPos
        , camFovDeg = camFov
        }
      lit = LightingSpec (-0.42, -0.60, 0.68) 0.92 0.08
      ren = defaultRender { bgColor = Just (rgb 0.986 0.988 0.992) }
      tun = defaultTuning
        { tunPanelBorderWidthPt       = 0.0
        , tunMaxVisibilityMemoryBytes = 1024 * 1024 * 1024
        }
      vw  = defaultView
        { viewCamera   = cam
        , viewLighting = lit
        , viewRender   = ren
        , viewTuning   = Just tun
        }

      scene = mconcat
        [ meshNode coreMesh  coreMat noSilhouette
        , meshNode midMesh   midMat  noSilhouette
        , meshNode lcfsMesh  lcfsMat noSilhouette
        , meshNode cap0      capMat  noSilhouette
        , meshNode cap1      capMat  noSilhouette
        , buildFieldLines
        , meshNode coilsMesh coilMat coilSil
        , overlayNode overlay
        ]

  renderScene vw (Viewport vpW vpH) scene

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  fonts <- loadFonts
  runMathDrawDefault (buildScene fonts >>= pdf "review/magnetic_confinement_flux.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
