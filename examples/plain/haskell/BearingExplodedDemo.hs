-- BearingExplodedDemo.hs
-- Industrial-grade technical exploded-view drawing of an ISO 608 Deep Groove
-- Ball Bearing (OD 22.0 x ID 8.0 x W 7.0 mm, Z = 7 balls, 2-piece stamped brass
-- ribbon cage), matching the exact dimensions and metallic finish of
-- deep-groove-ball-bearing.glb.
module Main (main, renderPreview) where

import Data.List (foldl')
import DemoMesh
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Geometry Constants (ISO 608 Bearing, mm, matching GLB)
--------------------------------------------------------------------------------

vpW, vpH :: Double
vpW = 680.0
vpH = 440.0

-- Camera: 3/4 mechanical engineering exploded view along X-axis
camEyePos :: Pt3
camEyePos = (46.0, -96.0, 38.0)

camTargetPos :: Pt3
camTargetPos = (0.5, 0.0, -3.2)

camFov :: Double
camFov = 23.0

-- Axial explosion stations along X (mm)
xOuter, xCageA, xBalls, xCageB, xInner :: Double
xOuter = -22.0
xCageA = -11.0
xBalls =   0.0
xCageB =  11.0
xInner =  22.0

-- Bearing dimensions (mm)
rPitch, rBall :: Double
rPitch = 7.500
rBall  = 1.984

nBalls :: Int
nBalls = 7

ballPhase :: Double
ballPhase = 0.24

--------------------------------------------------------------------------------
-- 2. Studio Metallic Environment Reflection Map (Chrome Steel & Satin Brass)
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

scaleRgb :: Double -> (Double, Double, Double) -> (Double, Double, Double)
scaleRgb s (r, g, b) = (clamp01 (r * s), clamp01 (g * s), clamp01 (b * s))

mulRgb :: (Double, Double, Double) -> (Double, Double, Double) -> (Double, Double, Double)
mulRgb (r0, g0, b0) (r1, g1, b1) = (clamp01 (r0 * r1), clamp01 (g0 * g1), clamp01 (b0 * b1))

addRgb :: (Double, Double, Double) -> (Double, Double, Double) -> (Double, Double, Double)
addRgb (r0, g0, b0) (r1, g1, b1) = (clamp01 (r0 + r1), clamp01 (g0 + g1), clamp01 (b0 + b1))

reflectVec :: Pt3 -> Vec3 -> Vec3
reflectVec p n =
  let v   = vUnit (vSub camEyePos p)
      ndv = vDot n v
  in vUnit (vSub (vScale (2.0 * ndv) n) v)

-- High-contrast studio softbox environment (scalar luminance + subtle cool/warm tint).
-- Real metals get their unmistakable sheen from razor-sharp overhead softbox strips
-- next to a dark studio horizon band.
studioEnv :: Double -> Vec3 -> (Double, Double, Double)
studioEnv sharp r@(_, _, rz) =
  let -- Primary overhead studio softbox
      lTop   = vUnit (0.30, -0.52, 0.80)
      -- Secondary front-left fill strip
      lFill  = vUnit (-0.68, -0.42, 0.60)
      -- Cool rim strip from upper-right-back
      lRim   = vUnit (0.65, 0.58, 0.48)
      -- Subtle low floor card
      lFloor = vUnit (0.10, -0.45, -0.88)

      dTop   = max 0.0 (vDot r lTop)
      dFill  = max 0.0 (vDot r lFill)
      dRim   = max 0.0 (vDot r lRim)
      dFloor = max 0.0 (vDot r lFloor)

      -- Dark horizon band (rz near 0) vs upper dome vs lower studio floor
      horizonDark = 0.06 + 0.16 * clamp01 ((abs rz - 0.12) / 0.45)
      skyGrad     = if rz > 0.0
                      then lerp 0.08 0.42 (clamp01 (rz ** 0.75))
                      else lerp 0.05 0.18 (clamp01 ((-rz) ** 0.85))
      baseEnv     = max horizonDark skyGrad

      pMain = 8.0 + 16.0 * sharp
      pWide = 2.6 + 2.4 * sharp
      sTop  = 1.15 * (dTop ** pMain) + 0.46 * (dTop ** pWide)
      sFill = 0.58 * (dFill ** (pMain * 0.75)) + 0.24 * (dFill ** pWide)
      sRim  = 0.52 * (dRim ** (pMain * 0.85))
      sFlr  = 0.22 * (dFloor ** 3.2)

      lum   = baseEnv + sTop + sFill + sRim + sFlr
      cool  = (0.94, 0.97, 1.00)
      warm  = (1.00, 0.97, 0.92)
      tint  = lerpRgb cool warm (clamp01 (0.35 + 0.45 * dFill))
  in scaleRgb lum tint

-- 1. Machined dark chrome steel for Outer & Inner rings
--    zone: 0 = satin exterior/bore, 1 = brushed flat side face, 2 = mirror chamfer/raceway
shadeRingSteel :: Int -> Pt3 -> Vec3 -> (Double, Double, Double)
shadeRingSteel zone p n =
  let v    = vUnit (vSub camEyePos p)
      r    = reflectVec p n
      ndv  = max 0.0 (vDot n v)
      fres = (1.0 - ndv) ** 3.0
  in case zone of
       1 -> -- Flat annular side face: dark brushed satin steel with subtle radial anisotropy
            let (_, py, pz) = p
                ang   = atan2 pz py
                aniso = 0.5 + 0.5 * cos (2.0 * ang - 0.85)
                env   = studioEnv 0.25 r
                base  = lerpRgb (0.16, 0.175, 0.195) (0.34, 0.36, 0.39) (0.35 + 0.65 * aniso)
                spec  = scaleRgb (0.30 + 0.35 * fres) env
            in addRgb base spec
       2 -> -- 45-deg chamfers & concave deep-groove raceway: bright mirror chrome!
            let env   = studioEnv 0.88 r
                albedo = (0.76, 0.79, 0.84)
                cRefl  = mulRgb albedo env
                lKey   = vUnit (0.32, -0.52, 0.79)
                spec   = 0.95 * (max 0.0 (vDot r lKey) ** 16.0)
                cRim   = scaleRgb (0.28 * fres) (0.85, 0.92, 1.00)
            in addRgb (addRgb cRefl cRim) (spec, spec, spec)
       _ -> -- Outer / bore cylindrical wall: smooth dark machined steel with clear axial highlight
            let env    = studioEnv 0.55 r
                albedo = (0.32, 0.345, 0.38)
                cRefl  = mulRgb albedo env
                cAmb   = (0.055, 0.060, 0.068)
                cRim   = scaleRgb (0.24 * fres) (0.70, 0.76, 0.84)
            in addRgb (addRgb cAmb cRefl) cRim

-- 2. Mirror-polished bearing balls (high-contrast chrome spheres matching 1000051222.jpg)
shadeBallSteel :: Pt3 -> Vec3 -> (Double, Double, Double)
shadeBallSteel p n =
  let v      = vUnit (vSub camEyePos p)
      r      = reflectVec p n
      ndv    = max 0.0 (vDot n v)
      fres   = (1.0 - ndv) ** 2.6
      env    = studioEnv 0.95 r
      albedo = (0.68, 0.71, 0.75)
      cRefl  = mulRgb albedo env
      lSoft1 = vUnit (0.24, -0.56, 0.79)
      lSoft2 = vUnit (-0.52, -0.48, 0.70)
      spot1  = 1.10 * (max 0.0 (vDot r lSoft1) ** 22.0)
      spot2  = 0.48 * (max 0.0 (vDot r lSoft2) ** 12.0)
      cRim   = scaleRgb (0.32 * fres) (0.82, 0.88, 0.96)
      cDark  = (0.045, 0.050, 0.058)
  in addRgb (addRgb (addRgb cDark cRefl) cRim) (spot1 + spot2, spot1 + spot2, spot1 + spot2)

-- 3. Stamped satin brass / burnished gold wave cage (matching 1000051222.jpg)
shadeBrassCage :: Pt3 -> Vec3 -> (Double, Double, Double)
shadeBrassCage p n =
  let v      = vUnit (vSub camEyePos p)
      r      = reflectVec p n
      ndv    = max 0.0 (vDot n v)
      fres   = (1.0 - ndv) ** 2.4
      env    = studioEnv 0.72 r
      -- Rich brass base & warm champagne highlights
      goldAl = (0.94, 0.70, 0.27)
      bronze = (0.14, 0.085, 0.022)
      champ  = (1.00, 0.94, 0.74)
      cRefl  = mulRgb goldAl env
      lKey   = vUnit (0.30, -0.52, 0.80)
      lFill  = vUnit (-0.65, -0.40, 0.64)
      sp1    = 0.85 * (max 0.0 (vDot r lKey) ** 14.0)
      sp2    = 0.42 * (max 0.0 (vDot r lFill) ** 8.0)
      cSpec  = scaleRgb (sp1 + sp2) champ
      cRim   = scaleRgb (0.34 * fres) (0.98, 0.82, 0.46)
  in addRgb (addRgb (addRgb bronze cRefl) cRim) cSpec

--------------------------------------------------------------------------------
-- 3. Mesh Accumulator with Per-Corner Vertex Colors
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- 4. Revolution Ring Builder with Split Normals (Outer & Inner Bearing Rings)
--------------------------------------------------------------------------------

-- A revolution segment is a strip of (xLocal, r, nx, nr, shadeZone) samples
-- revolved around the X axis at station xCenter.
addRevolveStrip
  :: Double                                  -- xCenter
  -> Int                                     -- nTheta
  -> [(Double, Double, Double, Double, Int)] -- (xLocal, r, nx, nr, zone)
  -> MeshChunk
  -> MeshChunk
addRevolveStrip xCenter nTheta strip acc
  | length strip < 2 = acc
  | otherwise =
      let nRow   = length strip
          baseIx = mcCount acc
          thetas = [2.0 * pi * fromIntegral j / fromIntegral nTheta | j <- [0 .. nTheta - 1]]
          rowData (xl, r, nx, nr, zone) =
            [ let c = cos th
                  s = sin th
                  p = (xCenter + xl, r * c, r * s)
                  n = vUnit (nx, nr * c, nr * s)
              in (p, shadeRingSteel zone p n)
            | th <- thetas
            ]
          allV = concatMap rowData strip
          vs   = map fst allV
          cs   = map snd allV
          fs   = concat
            [ [ face
              | j <- [0 .. nTheta - 1]
              , let jNext = (j + 1) `mod` nTheta
                    r0    = baseIx + i * nTheta
                    r1    = baseIx + (i + 1) * nTheta
                    a0    = r0 + j
                    a1    = r0 + jNext
                    b0    = r1 + j
                    b1    = r1 + jNext
              , face <- [[a0, a1, b1], [a0, b1, b0]]
              ]
            | i <- [0 .. nRow - 2]
            ]
      in addChunk vs cs fs acc

-- Build a 2-point flat/conical revolution strip with exact outward normal
flatStrip :: (Double, Double) -> (Double, Double) -> Int -> [(Double, Double, Double, Double, Int)]
flatStrip (x0, r0) (x1, r1) zone =
  let dx = x1 - x0
      dr = r1 - r0
      -- Outward normal for CCW profile in (x, r) plane: (dr, -dx)
      len = max 1e-9 (sqrt (dx * dx + dr * dr))
      nx  = dr / len
      nr  = -dx / len
  in [(x0, r0, nx, nr, zone), (x1, r1, nx, nr, zone)]

-- Outer Ring (OD = 22.0, bore shoulder = 18.1, width = 7.0, raceway max r = 9.545)
buildOuterRing :: Double -> Draw Mesh3D
buildOuterRing xCenter =
  let -- Raceway circular arc centered at (0, rPitch = 7.5), radius rGroove = 2.045
      -- Angle from -asin(1.5/2.045) to +asin(1.5/2.045)
      rGroove = 2.045
      phiMax  = asin (1.50 / rGroove)
      nArc    = 14 :: Int
      -- Traverse from x = +1.5 down to x = -1.5 so outward normal points INWARD (-r)
      racewayStrip =
        [ let t   = fromIntegral k / fromIntegral nArc
              phi = phiMax - 2.0 * phiMax * t
              xl  = rGroove * sin phi
              r   = rPitch + rGroove * cos phi
              -- Normal points toward groove center (0, rPitch)
              nx  = -sin phi
              nr  = -cos phi
          in (xl, r, nx, nr, 2)
        | k <- [0 .. nArc]
        ]
      strips =
        [ flatStrip (-3.1, 11.00) ( 3.1, 11.00) 0   -- outer cylinder
        , flatStrip ( 3.1, 11.00) ( 3.5, 10.60) 2   -- +X outer chamfer
        , flatStrip ( 3.5, 10.60) ( 3.5,  9.20) 1   -- +X flat side face
        , flatStrip ( 3.5,  9.20) ( 1.5,  9.05) 0   -- +X inner shoulder
        , racewayStrip                              -- concave deep-groove raceway
        , flatStrip (-1.5,  9.05) (-3.5,  9.20) 0   -- -X inner shoulder
        , flatStrip (-3.5,  9.20) (-3.5, 10.60) 1   -- -X flat side face
        , flatStrip (-3.5, 10.60) (-3.1, 11.00) 2   -- -X outer chamfer
        ]
      chunk = foldl' (\acc st -> addRevolveStrip xCenter 72 st acc) emptyChunk strips
  in finalizeChunk chunk

-- Inner Ring (bore = 8.0, outer shoulder = 12.1, width = 7.0, raceway min r = 5.455)
buildInnerRing :: Double -> Draw Mesh3D
buildInnerRing xCenter =
  let rGroove = 2.045
      phiMax  = asin (1.50 / rGroove)
      nArc    = 14 :: Int
      -- Traverse from x = -1.5 to x = +1.5 so outward normal points OUTWARD (+r toward groove center)
      racewayStrip =
        [ let t   = fromIntegral k / fromIntegral nArc
              phi = -phiMax + 2.0 * phiMax * t
              xl  = rGroove * sin phi
              r   = rPitch - rGroove * cos phi
              -- Normal points toward groove center (0, rPitch)
              nx  = -sin phi
              nr  =  cos phi
          in (xl, r, nx, nr, 2)
        | k <- [0 .. nArc]
        ]
      strips =
        [ flatStrip (-3.5, 6.05) (-1.5, 6.05) 0   -- -X outer shoulder
        , racewayStrip                            -- outer deep-groove raceway
        , flatStrip ( 1.5, 6.05) ( 3.5, 6.05) 0   -- +X outer shoulder
        , flatStrip ( 3.5, 6.05) ( 3.5, 4.40) 1   -- +X flat side face
        , flatStrip ( 3.5, 4.40) ( 3.1, 4.00) 2   -- +X bore chamfer
        , flatStrip ( 3.1, 4.00) (-3.1, 4.00) 0   -- bore cylinder
        , flatStrip (-3.1, 4.00) (-3.5, 4.40) 2   -- -X bore chamfer
        , flatStrip (-3.5, 4.40) (-3.5, 6.05) 1   -- -X flat side face
        ]
      chunk = foldl' (\acc st -> addRevolveStrip xCenter 72 st acc) emptyChunk strips
  in finalizeChunk chunk

--------------------------------------------------------------------------------
-- 5. 7x Mirror-Chrome Bearing Balls
--------------------------------------------------------------------------------

addSphere :: Pt3 -> Double -> Int -> Int -> MeshChunk -> MeshChunk
addSphere center@(cx, cy, cz) rad nLon nLat acc =
  let baseIx = mcCount acc
      -- Poles + intermediate latitude rings
      northP = (cx, cy, cz + rad)
      southP = (cx, cy, cz - rad)
      northC = shadeBallSteel northP (0.0, 0.0, 1.0)
      southC = shadeBallSteel southP (0.0, 0.0, -1.0)
      ringPts =
        [ let phi = 0.5 * pi - pi * fromIntegral il / fromIntegral nLat
              cp  = cos phi
              sp  = sin phi
              th  = 2.0 * pi * fromIntegral j / fromIntegral nLon
              n   = (cp * cos th, cp * sin th, sp)
              p   = vAdd center (vScale rad n)
          in (p, shadeBallSteel p n)
        | il <- [1 .. nLat - 1]
        , j  <- [0 .. nLon - 1]
        ]
      vs = northP : map fst ringPts ++ [southP]
      cs = northC : map snd ringPts ++ [southC]
      nIdx = baseIx
      sIdx = baseIx + 1 + (nLat - 1) * nLon
      ringIdx il j = baseIx + 1 + (il - 1) * nLon + (j `mod` nLon)

      topCap =
        [ [nIdx, ringIdx 1 j, ringIdx 1 (j + 1)]
        | j <- [0 .. nLon - 1]
        ]
      midQuads =
        concat
          [ [ [ringIdx il j, ringIdx (il + 1) j, ringIdx (il + 1) (j + 1)]
            , [ringIdx il j, ringIdx (il + 1) (j + 1), ringIdx il (j + 1)]
            ]
          | il <- [1 .. nLat - 2]
          , j  <- [0 .. nLon - 1]
          ]
      botCap =
        [ [sIdx, ringIdx (nLat - 1) (j + 1), ringIdx (nLat - 1) j]
        | j <- [0 .. nLon - 1]
        ]
  in addChunk vs cs (topCap ++ midQuads ++ botCap) acc

buildBalls :: Double -> Draw Mesh3D
buildBalls xCenter =
  let centers =
        [ let th = ballPhase + 2.0 * pi * fromIntegral k / fromIntegral nBalls
          in (xCenter, rPitch * cos th, rPitch * sin th)
        | k <- [0 .. nBalls - 1]
        ]
      chunk = foldl' (\acc c -> addSphere c rBall 30 16 acc) emptyChunk centers
  in finalizeChunk chunk

--------------------------------------------------------------------------------
-- 6. 2-Piece Stamped Brass Wave/Ribbon Cage Halves (Exact GLB Dimensions)
--------------------------------------------------------------------------------

-- Smooth C1 pocket arch height h(theta) matching GLB:
--   flat bridge at h = 0.02 mm, arched pocket dome rising to h = 2.40 mm (outer 2.77 mm).
cageProfile :: Double -> (Double, Double)
cageProfile th =
  let sector = 2.0 * pi / fromIntegral nBalls
      -- Signed angular offset from nearest ball center in [-sector/2, +sector/2]
      u      = (th - ballPhase) / sector
      dNorm  = (u - fromIntegral (round u :: Int)) * sector
      arcS   = rPitch * abs dNorm
      sHalf  = 2.18  -- pocket half-chord along pitch circle (mm)
      hBase  = 0.02
      hAmp   = 2.38
  in if arcS >= sHalf
       then (hBase, 0.0)
       else
         let q     = arcS / sHalf
             -- Smooth dome curve with crisp shoulder transition matching stamped wave cage
             core  = max 0.0 (1.0 - q * q)
             h     = hBase + hAmp * (core ** 0.62)
             -- Numerical derivative dh/dtheta for accurate smooth ribbon normals
             eps   = 1.0e-4
             q2    = min 1.0 ((arcS + rPitch * eps) / sHalf)
             h2    = hBase + hAmp * ((max 0.0 (1.0 - q2 * q2)) ** 0.62)
             sgn   = if dNorm >= 0.0 then 1.0 else -1.0
             dhDth = sgn * (h2 - h) / eps
         in (h, dhDth)

-- Build one watertight stamped brass wave cage half (signDir = -1 for Cage A, +1 for Cage B)
buildCageHalf :: Double -> Double -> Draw Mesh3D
buildCageHalf xCenter signDir =
  let rIn    = 6.75
      rOut   = 8.25
      thick  = 0.36
      nSegs  = 168 :: Int  -- 24 segments per pocket x 7 pockets
      thetas = [2.0 * pi * fromIntegral j / fromIntegral nSegs | j <- [0 .. nSegs - 1]]

      -- Helper to add a closed ribbon strip of 2 parallel rails with per-vertex normals
      addRibbonFace :: [(Pt3, Vec3)] -> [(Pt3, Vec3)] -> Bool -> MeshChunk -> MeshChunk
      addRibbonFace rail0 rail1 flipW acc =
        let baseIx = mcCount acc
            n      = length rail0
            vs     = map fst rail0 ++ map fst rail1
            cs     = [shadeBrassCage p nm | (p, nm) <- rail0]
                  ++ [shadeBrassCage p nm | (p, nm) <- rail1]
            fs     = concat
              [ let jNext = (j + 1) `mod` n
                    a0    = baseIx + j
                    a1    = baseIx + jNext
                    b0    = baseIx + n + j
                    b1    = baseIx + n + jNext
                in if flipW
                     then [[a0, b1, a1], [a0, b0, b1]]
                     else [[a0, a1, b1], [a0, b1, b0]]
              | j <- [0 .. n - 1]
              ]
        in addChunk vs cs fs acc

      -- Compute 4 rails (inner-back, outer-back, inner-front, outer-front)
      -- where "front" is in direction signDir * X (outer dome surface)
      -- and "back" is facing the parting plane
      mkPt r xOff th = (xCenter + signDir * xOff, r * cos th, r * sin th)

      -- Normal on the undulating axial face: tangent along theta is (signDir*dh, -r*sin, r*cos)
      -- radial tangent is (0, cos, sin); cross product gives exact surface normal!
      archNormal :: Double -> Double -> Double -> Double -> Vec3
      archNormal r th dhDth faceSign =
        let tTh = (signDir * dhDth, -r * sin th, r * cos th)
            tR  = (0.0, cos th, sin th)
            raw = vCross tR tTh
            -- Orient so raw.x has sign (faceSign * signDir)
            (rx, _, _) = raw
            needFlip = rx * (faceSign * signDir) < 0.0
        in vUnit (if needFlip then vScale (-1.0) raw else raw)

      frontIn  = [ let (h, dh) = cageProfile th
                   in (mkPt rIn  (h + thick) th, archNormal rIn  th dh  1.0)
                 | th <- thetas ]
      frontOut = [ let (h, dh) = cageProfile th
                   in (mkPt rOut (h + thick) th, archNormal rOut th dh  1.0)
                 | th <- thetas ]
      backIn   = [ let (h, dh) = cageProfile th
                   in (mkPt rIn  h           th, archNormal rIn  th dh (-1.0))
                 | th <- thetas ]
      backOut  = [ let (h, dh) = cageProfile th
                   in (mkPt rOut h           th, archNormal rOut th dh (-1.0))
                 | th <- thetas ]

      -- Radial side walls (split normals pointing strictly -r on inner wall, +r on outer wall)
      outerWallA = [ let (h, _) = cageProfile th
                     in (mkPt rOut h           th, (0.0, cos th, sin th))
                   | th <- thetas ]
      outerWallB = [ let (h, _) = cageProfile th
                     in (mkPt rOut (h + thick) th, (0.0, cos th, sin th))
                   | th <- thetas ]
      innerWallA = [ let (h, _) = cageProfile th
                     in (mkPt rIn  h           th, (0.0, -cos th, -sin th))
                   | th <- thetas ]
      innerWallB = [ let (h, _) = cageProfile th
                     in (mkPt rIn  (h + thick) th, (0.0, -cos th, -sin th))
                   | th <- thetas ]

      flipSign = signDir < 0.0
      chunk =
        addRibbonFace frontIn    frontOut   flipSign
        . addRibbonFace backIn   backOut    (not flipSign)
        . addRibbonFace outerWallA outerWallB flipSign
        . addRibbonFace innerWallA innerWallB (not flipSign)
        $ emptyChunk
  in finalizeChunk chunk

--------------------------------------------------------------------------------
-- 7. 3D->2D Exact Perspective Projection & Industrial Blueprint Overlay
--------------------------------------------------------------------------------

project3D :: Pt3 -> Pt2
project3D p =
  let fwd   = vUnit (vSub camTargetPos camEyePos)
      right = vUnit (vCross fwd (0.0, 0.0, 1.0))
      up    = vUnit (vCross right fwd)
      rel   = vSub p camEyePos
      xc    = vDot rel right
      yc    = vDot rel up
      zc    = vDot rel fwd
      f     = 1.0 / tan (0.5 * camFov * pi / 180.0)
      aspect = vpW / vpH
      ndcX  = (xc / zc) * (f / aspect)
      ndcY  = (yc / zc) * f
      sx    = 0.5 * vpW * (1.0 + ndcX)
      sy    = 0.5 * vpH * (1.0 + ndcY)
  in (sx, sy)

rectCmds :: Double -> Double -> Double -> Double -> [PathCmd]
rectCmds x y w h =
  [ MoveTo (x, y), LineTo (x + w, y), LineTo (x + w, y + h), LineTo (x, y + h), ClosePath ]

lineCmds :: Pt2 -> Pt2 -> [PathCmd]
lineCmds a b = [MoveTo a, LineTo b]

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

scaledW :: Double -> Asset2D -> Double
scaledW targetH a =
  let (aw, ah) = assetSizePt a
  in targetH * aw / max 1.0e-3 ah

stampAt :: Double -> Double -> Double -> Color -> String -> Draw OverlayNode
stampAt x y h col txt = do
  a <- assetText (defaultTextSpec { textSizePt = h }) col txt
  pure (OverlayStamp (StampedAsset2D x y (scaledW h a) h a (Just col)))

stampCentered :: Double -> Double -> Double -> Color -> String -> Draw OverlayNode
stampCentered cx cy h col txt = do
  a <- assetText (defaultTextSpec { textSizePt = h }) col txt
  let w = scaledW h a
  pure (OverlayStamp (StampedAsset2D (cx - 0.5 * w) (cy - 0.5 * h) w h a (Just col)))

billOfMaterials :: Color -> Color -> Color -> Color -> StrokeStyle -> StrokeStyle -> Draw ([Path2DItem], [OverlayNode])
billOfMaterials inkBright inkMuted inkGold inkBgCard stTable stInner = do
  -- 6. Bottom-Right BOM & Title Block
  let tx0 = 374.0
      ty0 = 26.0
      tw  = 280.0
      th  = 104.0
      rowH = 13.5
      -- Column x positions: ITEM | PART NAME | MATERIAL | QTY
      c1 = tx0 + 26.0
      c2 = tx0 + 126.0
      c3 = tx0 + 246.0
      bomBox =
        [ pathItem (rectCmds tx0 ty0 tw th) (Just inkBgCard) (Just stTable)
        , pathItem (lineCmds (tx0, ty0 + 20.0) (tx0 + tw, ty0 + 20.0)) Nothing (Just stTable)
        , pathItem (lineCmds (tx0, ty0 + th - 16.0) (tx0 + tw, ty0 + th - 16.0)) Nothing (Just stTable)
        ] ++
        [ pathItem (lineCmds (tx0, ty0 + 20.0 + rowH * fromIntegral k)
                             (tx0 + tw, ty0 + 20.0 + rowH * fromIntegral k))
                   Nothing (Just stInner)
        | k <- [1 .. 4 :: Int] ] ++
        [ pathItem (lineCmds (cx, ty0 + 20.0) (cx, ty0 + th)) Nothing (Just stInner)
        | cx <- [c1, c2, c3] ]

  bomH1 <- stampAt (tx0 + 5.0) (ty0 + th - 12.0) 6.4 inkGold "NO"
  bomH2 <- stampAt (c1  + 6.0) (ty0 + th - 12.0) 6.4 inkGold "COMPONENT"
  bomH3 <- stampAt (c2  + 6.0) (ty0 + th - 12.0) 6.4 inkGold "MATERIAL / FINISH"
  bomH4 <- stampAt (c3  + 6.0) (ty0 + th - 12.0) 6.4 inkGold "QTY"

  let bomRows :: [(Int, String, String, String, String)]
      bomRows =
        [ (4, "1", "OUTER RING",  "GCr15 Chrome Steel", "1")
        , (3, "2", "CAGE HALF A", "H62 Stamped Brass",  "1")
        , (2, "3", "STEEL BALLS", "GCr15 Mirror Steel", "7")
        , (1, "4", "CAGE HALF B", "H62 Stamped Brass",  "1")
        , (0, "5", "INNER RING",  "GCr15 Chrome Steel", "1")
        ]
  bomTexts <- fmap concat $ mapM (\(rowIdx, nStr, nameStr, matStr, qtyStr) -> do
      let ry = ty0 + 23.5 + rowH * fromIntegral rowIdx
      t1 <- stampAt (tx0 + 9.0) ry 6.4 inkBright nStr
      t2 <- stampAt (c1  + 6.0) ry 6.4 inkBright nameStr
      t3 <- stampAt (c2  + 6.0) ry 6.2 inkMuted  matStr
      t4 <- stampAt (c3  + 11.0) ry 6.4 inkBright qtyStr
      pure [t1, t2, t3, t4]
    ) bomRows

  metaL <- stampAt (tx0 + 6.0) (ty0 + 6.5) 6.5 inkBright "DWG NO. MD-608-EXP   |   SCALE 12:1   |   UNIT: mm"
  metaR <- stampAt (tx0 + 220.0) (ty0 + 6.5) 6.5 inkGold "MATHDRAW"

  pure (bomBox, [bomH1, bomH2, bomH3, bomH4, metaL, metaR] ++ bomTexts)

buildBlueprintOverlay :: Draw Overlay2DLayer
buildBlueprintOverlay = do
  let inkFrame   = rgba 0.56 0.64 0.74 0.72
      inkSubtle  = rgba 0.42 0.50 0.60 0.40
      inkAxis    = rgba 0.94 0.48 0.32 0.78
      inkGuide   = rgba 0.55 0.74 0.92 0.42
      inkLeader  = rgba 0.84 0.89 0.96 0.88
      inkBright  = rgb  0.94 0.96 0.99
      inkMuted   = rgb  0.62 0.68 0.76
      inkGold    = rgb  0.94 0.76 0.36
      inkBgCard  = rgba 0.10 0.115 0.14 0.86

      stOuter  = strokeSolid inkFrame  0.85
      stInner  = strokeSolid inkSubtle 0.45
      stTable  = strokeSolid inkFrame  0.55
      stAxis   = (strokeSolid inkAxis 0.72) { strokeDash = [10.0, 3.5, 2.0, 3.5] }
      stGuide  = strokeDashed inkGuide 0.48 4.0 3.0
      stLeader = strokeSolid inkLeader 0.65

      -- 1. ISO Engineering Drawing Double Border & Zone Ticks
      mOut = 12.0
      mIn  = 16.0
      framePaths =
        [ pathItem (rectCmds mOut mOut (vpW - 2 * mOut) (vpH - 2 * mOut)) Nothing (Just stOuter)
        , pathItem (rectCmds mIn  mIn  (vpW - 2 * mIn)  (vpH - 2 * mIn))  Nothing (Just stInner)
        ] ++
        [ pathItem (lineCmds (x, mOut) (x, mIn)) Nothing (Just stInner)
        | x <- [170.0, 340.0, 510.0] ] ++
        [ pathItem (lineCmds (x, vpH - mIn) (x, vpH - mOut)) Nothing (Just stInner)
        | x <- [170.0, 340.0, 510.0] ] ++
        [ pathItem (lineCmds (mOut, y) (mIn, y)) Nothing (Just stInner)
        | y <- [146.0, 294.0] ] ++
        [ pathItem (lineCmds (vpW - mIn, y) (vpW - mOut, y)) Nothing (Just stInner)
        | y <- [146.0, 294.0] ]

      -- 2. Projected 3D Centerline Axis & Pitch-Circle Assembly Guides
      axisPath =
        pathItem (lineCmds (project3D (-30.0, 0.0, 0.0)) (project3D (30.0, 0.0, 0.0)))
                 Nothing (Just stAxis)
      guideTop =
        pathItem (lineCmds (project3D (xOuter, 0.0, rPitch)) (project3D (xInner, 0.0, rPitch)))
                 Nothing (Just stGuide)
      guideBot =
        pathItem (lineCmds (project3D (xOuter, 0.0, -rPitch)) (project3D (xInner, 0.0, -rPitch)))
                 Nothing (Just stGuide)

      -- 3. ISO Balloon Callouts (1..5) anchored to exact 3D part points
      callouts :: [(String, Pt3, Pt2, Pt2)]
      callouts =
        [ ("1", (xOuter - 0.5,  0.0,  10.9), (112.0, 348.0), ( 92.0, 348.0))
        , ("2", (xCageA,        0.0,   8.2), (222.0, 348.0), (202.0, 348.0))
        , ("3", (xBalls,       -1.2,   9.2), (344.0, 348.0), (344.0, 348.0))
        , ("4", (xCageB,        0.0,   8.2), (464.0, 348.0), (484.0, 348.0))
        , ("5", (xInner + 0.5,  0.0,   6.0), (574.0, 348.0), (594.0, 348.0))
        ]
      mkBalloonPaths (_, p3, elbow, bCenter) =
        let p2 = project3D p3
        in [ pathItem (polyCmds [p2, elbow, bCenter]) Nothing (Just stLeader)
           , pathItem (circleCmds p2 1.8 12) (Just inkBright) Nothing
           , pathItem (circleCmds bCenter 9.5 24) (Just inkBgCard) (Just stLeader)
           ]
      balloonPaths = concatMap mkBalloonPaths callouts

  balloonTexts <- mapM (\(num, _, _, (bx, by)) -> stampCentered bx by 8.2 inkBright num) callouts

  -- 4. Top-Left Technical Header
  hdr1 <- stampAt 28.0 398.0 12.0 inkBright "ISO 608 DEEP GROOVE BALL BEARING"
  hdr2 <- stampAt 28.0 384.0  7.4 inkMuted  "EXPLODED ASSEMBLY  |  OD 22.0 x ID 8.0 x W 7.0 mm  |  Z = 7 STEEL BALLS"
  let hdrLine = pathItem (lineCmds (28.0, 378.0) (332.0, 378.0)) Nothing (Just stInner)

  -- 5. Bottom-Left Engineering Spec Card
  let bx0 = 26.0
      by0 = 26.0
      bw  = 198.0
      bh  = 64.0
      specBox =
        [ pathItem (rectCmds bx0 by0 bw bh) (Just inkBgCard) (Just stTable)
        , pathItem (lineCmds (bx0, by0 + 48.0) (bx0 + bw, by0 + 48.0)) Nothing (Just stInner)
        ]
  spTitle <- stampAt (bx0 + 7.0) (by0 + 52.5) 6.8 inkGold  "BEARING GEOMETRY (REF: GLB)"
  spRow1  <- stampAt (bx0 + 7.0) (by0 + 36.0) 6.5 inkMuted "Pitch Diameter (Dp):    15.00 mm"
  spRow2  <- stampAt (bx0 + 7.0) (by0 + 23.0) 6.5 inkMuted "Ball Diameter (Dw):      3.969 mm (x7)"
  spRow3  <- stampAt (bx0 + 7.0) (by0 + 10.0) 6.5 inkMuted "Raceway Conformity:      R 2.045 mm (103%)"

  (bomBox, stamps) <- billOfMaterials inkBright inkMuted inkGold inkBgCard stTable stInner
  let allPaths = framePaths ++ [axisPath, guideTop, guideBot, hdrLine]
                 ++ balloonPaths ++ specBox ++ bomBox
      allStamps = balloonTexts
                  ++ [hdr1, hdr2, spTitle, spRow1, spRow2, spRow3] ++ stamps

  pure (overlayFromNodes (map OverlayPath allPaths ++ allStamps))

--------------------------------------------------------------------------------
-- 8. Scene Assembly
--------------------------------------------------------------------------------

buildScene :: Draw Box2D
buildScene = do
  outerMesh <- buildOuterRing xOuter
  cageAMesh <- buildCageHalf  xCageA (-1.0)
  ballsMesh <- buildBalls     xBalls
  cageBMesh <- buildCageHalf  xCageB   1.0
  innerMesh <- buildInnerRing xInner
  overlay   <- buildBlueprintOverlay

  let -- High ambient pass-through preserves our analytical studio MatCap reflections
      metalMat = defaultMaterial
        { matBaseColor      = rgb 1.0 1.0 1.0
        , matBackColor      = Nothing
        , matSpecular       = 0.18
        , matShininess      = 64.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      -- Crisp subtle CAD silhouettes on rings & cages for industrial blueprint readability
      steelSil = SilhouetteSpec
        { visibleOutline = Just (strokeSolid (rgba 0.04 0.05 0.07 0.72) 0.42)
        , hiddenOutline  = Nothing
        }
      brassSil = SilhouetteSpec
        { visibleOutline = Just (strokeSolid (rgba 0.12 0.07 0.02 0.65) 0.36)
        , hiddenOutline  = Nothing
        }
      cam = defaultCamera
        { camEye    = camEyePos
        , camTarget = camTargetPos
        , camFovDeg = camFov
        }
      lit = LightingSpec (0.30, -0.52, 0.80) 0.94 0.06
      ren = defaultRender { bgColor = Just (rgb 0.082 0.088 0.102) }
      vw  = defaultView { viewCamera = cam, viewLighting = lit, viewRender = ren }

      scene = mconcat
        [ meshNode outerMesh metalMat steelSil
        , meshNode cageAMesh metalMat brassSil
        , meshNode ballsMesh metalMat noSilhouette
        , meshNode cageBMesh metalMat brassSil
        , meshNode innerMesh metalMat steelSil
        , overlayNode overlay
        ]

  renderScene vw (Viewport vpW vpH) scene

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  runMathDrawDefault (buildScene >>= pdf "review/bearing_608_exploded.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
