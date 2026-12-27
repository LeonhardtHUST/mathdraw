-- T4PhageDemo.hs
-- Molecular-illustration style 3D Bacteriophage T4 anatomy diagram:
--   * Prolate icosahedral capsid (5-fold symmetry, gp23 hexamer rosettes,
--     gp24 pentamer vertices, protruding sky-blue Hoc spikes)
--   * Cutaway aperture on the front-right capsid wall revealing tightly
--     coiled golden/coral double-stranded DNA (dsDNA) inside the dark cavity
--   * Neck, collar ring & 6 drooping fibritin whiskers
--   * 21-ring 6-fold helical contractile tail sheath (gp18)
--   * Hexagonal violet-purple baseplate, 6 tail pins & central crimson gp5 spike
--   * 6 articulated knee-jointed long tail fibers (proximal gp34 lavender,
--     distal gp36-gp37 rose-pink)
--   * Bilingual Chinese/English anatomical callouts & metrically projected 100 nm scale bar
module Main (main, renderPreview) where

import Data.List (foldl')
import DemoMesh
import DemoText
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Viewport, Camera & Shared Geometry Constants (1 world unit = 10 nm)
--------------------------------------------------------------------------------

vpW, vpH :: Double
vpW = 680.0
vpH = 520.0

-- Slightly elevated front-3/4 scientific illustration camera
camEyePos :: Pt3
camEyePos = (4.5, -53.5, 16.5)

camTargetPos :: Pt3
camTargetPos = (0.2, 0.0, 8.9)

camFov :: Double
camFov = 31.5

-- Prolate capsid center & half-axes (total height ~115 nm, width ~85 nm)
headCenterZ :: Double
headCenterZ = 15.6

headRadXY, headRadZ :: Double
headRadXY = 4.25
headRadZ  = 5.65

--------------------------------------------------------------------------------
-- 2. Goodsell / PDB Molecular Illustration Shading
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

-- Goodsell-inspired molecular shading: crisp top-left key, soft fill, subtle dark
-- silhouette edge darkening (ambient occlusion look), and gentle specular bead sheen.
shadeMolecule :: (Double, Double, Double) -> Double -> Pt3 -> Vec3 -> (Double, Double, Double)
shadeMolecule baseCol ao p n =
  let v     = vUnit (vSub camEyePos p)
      lKey  = vUnit (-0.42, -0.64, 0.64)
      lFill = vUnit ( 0.65, -0.35, 0.45)
      hVec  = vUnit (vAdd lKey v)

      ndKey  = max 0.0 (vDot n lKey)
      ndFill = max 0.0 (vDot n lFill)
      ndv    = max 0.0 (vDot n v)
      spec   = 0.34 * (max 0.0 (vDot n hVec) ** 14.0)

      -- Soft cel-like wrap + subtle dark Goodsell outline rim on grazing angles
      rimDark = 0.72 + 0.28 * (ndv ** 0.45)
      shadowC = scaleRgb 0.34 baseCol
      litFac  = clamp01 (0.28 + 0.64 * (ndKey ** 0.75) + 0.22 * ndFill)
      col0    = lerpRgb shadowC baseCol litFac
      col1    = scaleRgb (ao * rimDark) col0
      (r, g, b) = col1
  in (clamp01 (r + spec), clamp01 (g + spec), clamp01 (b + spec))

--------------------------------------------------------------------------------
-- 3. Mesh Accumulator & Fast Low-Poly Molecular Bead (20-Tri Icosahedron)
--------------------------------------------------------------------------------

-- Unit icosahedron (12 vertices, 20 faces) for crisp molecular protein globules
icoVerts :: [Vec3]
icoVerts =
  let phi = (1.0 + sqrt 5.0) / 2.0
      raw =
        [ (-1,  phi, 0), ( 1,  phi, 0), (-1, -phi, 0), ( 1, -phi, 0)
        , ( 0, -1,  phi), ( 0,  1,  phi), ( 0, -1, -phi), ( 0,  1, -phi)
        , ( phi, 0, -1), ( phi, 0,  1), (-phi, 0, -1), (-phi, 0,  1)
        ]
  in map vUnit raw

icoFaces :: [[Int]]
icoFaces =
  [ [0,11,5], [0,5,1], [0,1,7], [0,7,10], [0,10,11]
  , [1,5,9], [5,11,4], [11,10,2], [10,7,6], [7,1,8]
  , [3,9,4], [3,4,2], [3,2,6], [3,6,8], [3,8,9]
  , [4,9,5], [2,4,11], [6,2,10], [8,6,7], [9,8,1]
  ]

addBead :: Pt3 -> Double -> (Double, Double, Double) -> Double -> MeshChunk -> MeshChunk
addBead center rad col ao acc =
  let baseIx = mcCount acc
      vs = [ vAdd center (vScale rad n) | n <- icoVerts ]
      cs = [ shadeMolecule col ao p n   | (p, n) <- zip vs icoVerts ]
      fs = [ map (+ baseIx) tri         | tri <- icoFaces ]
  in addChunk vs cs fs acc

-- Oriented ellipsoidal protein subunit (for gp18 sheath & Hoc spikes)
addEllipsoid :: Pt3 -> Vec3 -> Vec3 -> Vec3 -> (Double, Double, Double) -> (Double, Double, Double) -> Double -> MeshChunk -> MeshChunk
addEllipsoid center axU axV axW (ru, rv, rw) col ao acc =
  let baseIx = mcCount acc
      mkPt (x, y, z) =
        let p = vAdd center (vAdd (vScale (ru * x) axU) (vAdd (vScale (rv * y) axV) (vScale (rw * z) axW)))
            n = vUnit (vAdd (vScale (x / max 1e-4 ru) axU) (vAdd (vScale (y / max 1e-4 rv) axV) (vScale (z / max 1e-4 rw) axW)))
        in (p, shadeMolecule col ao p n)
      pcs = map mkPt icoVerts
      fs  = [ map (+ baseIx) tri | tri <- icoFaces ]
  in addChunk (map fst pcs) (map snd pcs) fs acc

-- Build an orthonormal tangent frame around a unit normal n
tangentFrame :: Vec3 -> (Vec3, Vec3)
tangentFrame n@(_, _, nz) =
  let ref = if abs nz < 0.9 then (0.0, 0.0, 1.0) else (1.0, 0.0, 0.0)
      u   = vUnit (vCross n ref)
      v   = vUnit (vCross n u)
  in (u, v)

--------------------------------------------------------------------------------
-- 4. Prolate Icosahedral Capsid (gp23 Hexamers, gp24 Pentamers, Hoc Spikes + Cutaway)
--------------------------------------------------------------------------------

-- Canonical 5-fold-Z icosahedron vertices & faces
zIcoVerts :: [Vec3]
zIcoVerts =
  let lat = atan 0.5
      c   = cos lat
      s   = sin lat
      topRing = [ (c * cos a, c * sin a,  s) | k <- [0 .. 4 :: Int], let a = 2.0 * pi * fromIntegral k / 5.0 ]
      botRing = [ (c * cos a, c * sin a, -s) | k <- [0 .. 4 :: Int], let a = 2.0 * pi * (fromIntegral k + 0.5) / 5.0 ]
  in [(0.0, 0.0, 1.0)] ++ topRing ++ botRing ++ [(0.0, 0.0, -1.0)]

zIcoFaces :: [(Int, Int, Int)]
zIcoFaces =
  let topCap = [ (0, 1 + k, 1 + ((k + 1) `mod` 5)) | k <- [0 .. 4] ]
      midUp  = [ (1 + k, 6 + k, 1 + ((k + 1) `mod` 5)) | k <- [0 .. 4] ]
      midDn  = [ (6 + k, 6 + ((k + 1) `mod` 5), 1 + ((k + 1) `mod` 5)) | k <- [0 .. 4] ]
      botCap = [ (11, 6 + ((k + 1) `mod` 5), 6 + k) | k <- [0 .. 4] ]
  in topCap ++ midUp ++ midDn ++ botCap

-- Map unit sphere direction d -> prolate T4 capsid surface point & outward normal
prolatePointAndNormal :: Vec3 -> (Pt3, Vec3)
prolatePointAndNormal (dx, dy, dz) =
  let -- Slight faceted icosahedral fullness + prolate vertical stretch
      rxy = headRadXY * (1.0 + 0.035 * (1.0 - dz * dz))
      p   = (rxy * dx, rxy * dy, headCenterZ + headRadZ * dz)
      n   = vUnit (dx / rxy, dy / rxy, dz / headRadZ)
  in (p, n)

-- Cutaway aperture on front-right capsid wall (facing camera at (4, -44, 14.5))
inCutaway :: Pt3 -> Bool
inCutaway (x, y, z) =
  let -- Elliptical window centered on the front-right face of the capsid
      cx = 1.65
      cy = -3.85
      cz = headCenterZ + 0.25
      -- Project offset onto tangent plane around front-right
      dx = (x - cx) / 2.65
      dz = (z - cz) / 3.45
  in y < -1.2 && (dx * dx + dz * dz < 1.0) && (abs (y - cy) < 3.6)

-- Deduplicate geodesic subdivision sites on the unit sphere
dedupDirs :: Double -> [(Vec3, Bool)] -> [(Vec3, Bool)]
dedupDirs eps = foldl' ins []
  where
    ins acc (d, isPent) =
      if any (\(q, _) -> vNorm (vSub d q) < eps) acc
        then acc
        else (d, isPent) : acc

-- Frequency-4 geodesic subdivision of the 5-fold-Z icosahedron (162 sites: 12 pentamers + 150 hexamers)
capsidSites :: [(Vec3, Bool)]
capsidSites =
  let freq = 4 :: Int
      raw  =
        [ let u = fromIntegral i / fromIntegral freq
              v = fromIntegral j / fromIntegral freq
              w = 1.0 - u - v
              pa = zIcoVerts !! a
              pb = zIcoVerts !! b
              pc = zIcoVerts !! c
              d  = vUnit (vAdd (vScale w pa) (vAdd (vScale u pb) (vScale v pc)))
              isPent = (i == 0 && j == 0) || (i == freq && j == 0) || (i == 0 && j == freq)
          in (d, isPent)
        | (a, b, c) <- zIcoFaces
        , i <- [0 .. freq]
        , j <- [0 .. freq - i]
        ]
  in dedupDirs 0.06 raw

-- Build outer capsomere rosettes (gp23 hexamers + Hoc spikes + gp24 pentamers)
buildCapsid :: Draw Mesh3D
buildCapsid =
  let cHexOuter = (0.07, 0.20, 0.48)  -- Deep cobalt-navy gp23 ring
      cHexInner = (0.16, 0.38, 0.72)  -- Mid-blue inner petals
      cHocSpike = (0.46, 0.80, 0.98)  -- Bright sky-blue Hoc protrusion
      cPentamer = (0.34, 0.44, 0.86)  -- Luminous periwinkle-violet gp24 pentamer

      addSite acc (d@(_, _, dz), isPent) =
        let (p, n) = prolatePointAndNormal d
        in if dz < -0.92 || inCutaway p  -- leave bottom portal open for neck + front-right cutaway
             then acc
             else
               let (u, v) = tangentFrame n
               in if isPent
                    then
                      -- 5-fold gp24 pentamer rosette
                      let ring =
                            [ vAdd p (vAdd (vScale (0.34 * cos a) u) (vScale (0.34 * sin a) v))
                            | k <- [0 .. 4 :: Int]
                            , let a = 2.0 * pi * fromIntegral k / 5.0
                            ]
                          acc1 = foldl' (\c q -> addBead q 0.30 cPentamer 0.96 c) acc ring
                      in addBead (vAdd p (vScale 0.20 n)) 0.28 (0.52, 0.62, 0.96) 1.0 acc1
                    else
                      -- 6-fold gp23 hexamer rosette + protruding sky-blue Hoc spike!
                      let ring =
                            [ vAdd p (vAdd (vScale (0.39 * cos a) u) (vScale (0.39 * sin a) v))
                            | k <- [0 .. 5 :: Int]
                            , let a = 2.0 * pi * fromIntegral k / 6.0
                            ]
                          acc1 = foldl' (\c (k, q) ->
                                   let col = if even k then cHexOuter else cHexInner
                                   in addBead q 0.30 col 0.92 c
                                 ) acc (zip ([0 ..] :: [Int]) ring)
                          hocBase = vAdd p (vScale 0.30 n)
                          hocTip  = vAdd p (vScale 0.62 n)
                          acc2 = addBead hocBase 0.22 cHexInner 0.95 acc1
                      in addEllipsoid hocTip u v n (0.20, 0.20, 0.28) cHocSpike 1.0 acc2

      chunk = foldl' addSite emptyChunk capsidSites
  in finalizeChunk chunk

-- Double-layer capsid backing shell:
--   * Outer cobalt-navy backing (scale 0.97, outward normals) seals gaps between hexamer rosettes
--   * Inner dark cavity lining (scale 0.85, inward normals) gives wall thickness behind the dsDNA
buildCapsidLining :: Draw Mesh3D
buildCapsidLining =
  let nLon = 40 :: Int
      nLat = 24 :: Int
      addShell scaleFac flipNorm baseCol ao acc =
        let baseIx = mcCount acc
            pts =
              [ let phi = -0.46 * pi + 0.92 * pi * fromIntegral il / fromIntegral nLat
                    th  = 2.0 * pi * fromIntegral j / fromIntegral nLon
                    d   = (cos phi * cos th, cos phi * sin th, sin phi)
                    (p0, n0) = prolatePointAndNormal d
                    p   = vAdd (0.0, 0.0, headCenterZ) (vScale scaleFac (vSub p0 (0.0, 0.0, headCenterZ)))
                    nS  = if flipNorm then vScale (-1.0) n0 else n0
                in (p, shadeMolecule baseCol ao p nS)
              | il <- [0 .. nLat]
              , j  <- [0 .. nLon - 1]
              ]
            vs = map fst pts
            cs = map snd pts
            idx il j = il * nLon + (j `mod` nLon)
            fs = concat
              [ let a = idx il j
                    b = idx il (j + 1)
                    c = idx (il + 1) (j + 1)
                    d = idx (il + 1) j
                    pMid = vScale 0.25 (vAdd (vs !! a) (vAdd (vs !! b) (vAdd (vs !! c) (vs !! d))))
                    pOut = vAdd (0.0, 0.0, headCenterZ) (vScale (1.0 / scaleFac) (vSub pMid (0.0, 0.0, headCenterZ)))
                    tris = if flipNorm
                             then [[baseIx + a, baseIx + c, baseIx + b], [baseIx + a, baseIx + d, baseIx + c]]
                             else [[baseIx + a, baseIx + b, baseIx + c], [baseIx + a, baseIx + c, baseIx + d]]
                in if inCutaway pOut then [] else tris
              | il <- [0 .. nLat - 1]
              , j  <- [0 .. nLon - 1]
              ]
        in addChunk vs cs fs acc
      cOuter = addShell 0.97 False (0.05, 0.14, 0.36) 0.85 emptyChunk
      cBoth  = addShell 0.85 True  (0.035, 0.07, 0.18) 0.72 cOuter
  in finalizeChunk cBoth

--------------------------------------------------------------------------------
-- 5. Coiled Double-Stranded DNA (dsDNA) Genome Inside Capsid Cavity
--------------------------------------------------------------------------------

addTubeSegment :: [(Pt3, (Double, Double, Double))] -> Double -> Int -> MeshChunk -> MeshChunk
addTubeSegment samples rad nRing acc
  | length samples < 2 = acc
  | otherwise =
      let pts    = map fst samples
          cols   = map snd samples
          nPts   = length pts
          baseIx = mcCount acc
          tangs  =
            let t0 = vUnit (vSub (pts !! 1) (head pts))
                tm = zipWith (\a b -> vUnit (vSub b a)) pts (drop 2 pts)
                tn = vUnit (vSub (last pts) (pts !! (nPts - 2)))
            in t0 : tm ++ [tn]
          initF t0 =
            let (u, v) = tangentFrame t0
            in (t0, u, v)
          stepF (_, uPrev, _) t1 =
            let uProj = vSub uPrev (vScale (vDot uPrev t1) t1)
                uLen  = vNorm uProj
                u1    = if uLen > 1e-6 then vScale (1.0 / uLen) uProj else fst (tangentFrame t1)
                v1    = vUnit (vCross t1 u1)
            in (t1, u1, v1)
          frames = case tangs of
            []      -> []
            t0 : ts -> scanl stepF (initF t0) ts
          angs = [2.0 * pi * fromIntegral j / fromIntegral nRing | j <- [0 .. nRing - 1]]
          allV = concat
            [ [ let nDir = vUnit (vAdd (vScale (cos a) u) (vScale (sin a) v))
                    pos  = vAdd p (vScale rad nDir)
                in (pos, shadeMolecule col 1.0 pos nDir)
              | a <- angs ]
            | (p, col, (_, u, v)) <- zip3 pts cols frames
            ]
          fs = concat
            [ [ face
              | j <- [0 .. nRing - 1]
              , let jN = (j + 1) `mod` nRing
                    r0 = baseIx + i * nRing
                    r1 = baseIx + (i + 1) * nRing
              , face <- [[r0 + j, r1 + jN, r1 + j], [r0 + j, r0 + jN, r1 + jN]]
              ]
            | i <- [0 .. nPts - 2]
            ]
      in addChunk (map fst allV) (map snd allV) fs acc

buildDnaCoil :: Draw Mesh3D
buildDnaCoil =
  let -- Coaxial solenoid spool of tightly wound dsDNA inside the capsid cavity
      nSteps  = 220 :: Int
      nTurns  = 8.5 :: Double
      cStrandA = (0.98, 0.74, 0.24)  -- Luminous golden-amber DNA backbone A
      cStrandB = (0.96, 0.44, 0.32)  -- Warm coral-orange DNA backbone B
      spoolPt phase i =
        let t    = fromIntegral i / fromIntegral nSteps
            zRel = -3.35 + 6.70 * t
            -- Ellipsoidal envelope strictly inside capsid cavity
            env  = sqrt (max 0.05 (1.0 - (zRel / 4.25) ** 2))
            rMaj = 2.65 * env
            th   = 2.0 * pi * nTurns * t
            -- Secondary helical twist of the double strand around the solenoid axis
            tw   = 10.0 * th + phase
            rTw  = 0.19
            rLoc = rMaj + rTw * cos tw
            zLoc = headCenterZ + zRel + rTw * sin tw
        in (rLoc * cos th, rLoc * sin th, zLoc)
      strandA = [(spoolPt 0.0 i, cStrandA) | i <- [0 .. nSteps]]
      strandB = [(spoolPt pi  i, cStrandB) | i <- [0 .. nSteps]]
      chunk = addTubeSegment strandB 0.15 6 (addTubeSegment strandA 0.15 6 emptyChunk)
  in finalizeChunk chunk

--------------------------------------------------------------------------------
-- 6. Neck, Collar, 6 Whiskers, Helical Tail Sheath, Baseplate & 6 Long Tail Fibers
--------------------------------------------------------------------------------

type RgbTriple = (Double, Double, Double)
type Fiber = ([(Pt3, Double, RgbTriple, Double)], [(Pt3, RgbTriple)], [(Pt3, RgbTriple)])

fiberGeom :: Int -> Fiber
fiberGeom k =
      -- E. 6 Articulated Long Tail Fibers (gp34 proximal lavender -> gp36/37 distal rose-pink)
  let cProx = (0.64, 0.40, 0.84)  -- Lavender-violet proximal segment (gp34)
      cKnee = (0.78, 0.36, 0.72)  -- Knee joint (gp35)
      cDist = (0.86, 0.38, 0.58)  -- Rose-pink distal segment (gp36-37)
      cTip  = (0.94, 0.54, 0.70)  -- Receptor-binding tip

      phi   = 2.0 * pi * fromIntegral k / 6.0 + 0.04
      pRoot = (1.75 * cos phi, 1.75 * sin phi,  0.65)
      pKnee = (6.40 * cos phi, 6.40 * sin phi,  0.25)
      -- Distal segment bends downward and slightly outward in plane
      phi2  = phi + 0.04
      pTip  = (11.6 * cos phi2, 11.6 * sin phi2, -1.65)
      lerp3 a b t = vAdd a (vScale t (vSub b a))
      proxTube =
        [ (lerp3 pRoot pKnee (fromIntegral i / 8.0), cProx)
        | i <- [0 .. 8 :: Int] ]
      distTube =
        [ let t = fromIntegral i / 10.0
          in (lerp3 pKnee pTip t, lerpRgb cDist cTip (t ** 1.4))
        | i <- [0 .. 10 :: Int] ]
      proxBs =
        [ let t = fromIntegral i / 12.0
              p = lerp3 pRoot pKnee t
              r = 0.26 + 0.05 * sin (fromIntegral i * 1.9)
          in (p, r, cProx, 0.96)
        | i <- [0 .. 12 :: Int] ]
      kneeB = [(pKnee, 0.35, cKnee, 1.0)]
      distBs =
        [ let t = fromIntegral i / 14.0
              p = lerp3 pKnee pTip t
              r = (0.28 - 0.14 * t) + 0.04 * sin (fromIntegral i * 2.1)
              col = lerpRgb cDist cTip (t ** 1.4)
          in (p, r, col, 0.96)
        | i <- [1 .. 14 :: Int] ]
  in (proxBs ++ kneeB ++ distBs, proxTube, distTube)

buildTailAssembly :: Draw Mesh3D
buildTailAssembly =
  let -- A. Neck & Collar (z = 9.5 .. 10.3)
      cNeck   = (0.28, 0.24, 0.68)  -- Deep indigo-violet neck
      cCollar = (0.14, 0.34, 0.64)  -- Cobalt collar & whiskers
      neckBeads =
        [ ( (1.05 * cos a, 1.05 * sin a, 9.85), 0.34, cNeck, 0.90 )
        | k <- [0 .. 11 :: Int], let a = 2.0 * pi * fromIntegral k / 12.0 ]
      collarBeads =
        [ ( (1.58 * cos a, 1.58 * sin a, 10.18), 0.30, cCollar, 0.95 )
        | k <- [0 .. 11 :: Int], let a = 2.0 * pi * fromIntegral k / 12.0 ]

      -- B. 6 Drooping Fibritin Whiskers curving outward and down from collar
      whiskerPts k =
        let a0 = 2.0 * pi * fromIntegral k / 6.0 + 0.32
        in [ let t  = fromIntegral i / 10.0
                 a  = a0 + 0.18 * sin (pi * t)
                 r  = 1.55 + 1.45 * (t ** 0.72)
                 z  = 10.15 - 2.95 * (t ** 1.75) + 0.35 * sin (pi * t)
             in ((r * cos a, r * sin a, z), cCollar)
           | i <- [0 .. 10 :: Int] ]

      -- C. 21-Ring 6-Fold Helical Contractile Tail Sheath (gp18, z = 1.4 .. 9.5)
      cSheathA = (0.30, 0.54, 0.88)
      cSheathB = (0.42, 0.66, 0.96)
      sheathBeads =
        [ let tRing = fromIntegral ir / 20.0
              zRing = 1.45 + 8.05 * tRing
              -- Authentic T4 gp18 helical twist (~17.2 deg per ring)
              twist = fromIntegral ir * (17.2 * pi / 180.0)
              a     = twist + 2.0 * pi * fromIntegral k / 6.0
              rSub  = 1.02 + 0.06 * sin (fromIntegral ir * 1.1)
              col   = lerpRgb cSheathA cSheathB (0.35 + 0.65 * (0.5 + 0.5 * cos (a - 0.6)))
          in ((rSub * cos a, rSub * sin a, zRing), 0.44, col, 0.92)
        | ir <- [0 .. 20 :: Int]
        , k  <- [0 .. 5  :: Int]
        ]

      -- D. Hexagonal Baseplate (z = -0.3 .. 1.35) + 6 Tail Pins + Central gp5 Spike
      cBaseTop  = (0.46, 0.24, 0.74)
      cBaseMid  = (0.52, 0.18, 0.76)
      cBaseBot  = (0.38, 0.12, 0.64)
      cSpikeRed = (0.82, 0.16, 0.38)
      baseplateBeads =
        -- Upper collar of baseplate
        [ ((1.35 * cos a, 1.35 * sin a, 1.15), 0.42, cBaseTop, 0.92)
        | k <- [0 .. 5 :: Int], let a = 2.0 * pi * fromIntegral k / 6.0 ] ++
        -- 6 main hexagonal wedges
        [ ((1.75 * cos a, 1.75 * sin a, 0.55), 0.52, cBaseMid, 0.94)
        | k <- [0 .. 5 :: Int], let a = 2.0 * pi * fromIntegral k / 6.0 + 0.42 ] ++
        -- 6 intermediate bridge globules
        [ ((1.42 * cos a, 1.42 * sin a, 0.35), 0.44, cBaseBot, 0.88)
        | k <- [0 .. 5 :: Int], let a = 2.0 * pi * fromIntegral k / 6.0 + 0.42 + pi / 6.0 ] ++
        -- 6 downward short tail pins
        [ ((1.60 * cos a, 1.60 * sin a, -0.25), 0.30, cBaseBot, 0.90)
        | k <- [0 .. 5 :: Int], let a = 2.0 * pi * fromIntegral k / 6.0 + 0.42 ] ++
        -- Central crimson cell-puncturing needle (gp5 hub)
        [ ((0.0, 0.0,  0.15), 0.42, cSpikeRed, 0.95)
        , ((0.0, 0.0, -0.45), 0.30, cSpikeRed, 0.98)
        , ((0.0, 0.0, -0.92), 0.18, cSpikeRed, 1.00)
        ]

      fibers   = map fiberGeom [0 .. 5 :: Int]
      allBeads = neckBeads ++ collarBeads ++ sheathBeads ++ baseplateBeads
                 ++ concatMap (\(bs, _, _) -> bs) fibers
      chunk0 = foldl' (\acc (p, r, col, ao) -> addBead p r col ao acc) emptyChunk allBeads
      chunk1 = foldl' (\acc k -> addTubeSegment (whiskerPts k) 0.14 6 acc) chunk0 [0 .. 5 :: Int]
      chunk2 = foldl' (\acc (_, pTube, dTube) ->
                 addTubeSegment dTube 0.15 6 (addTubeSegment pTube 0.18 6 acc)
               ) chunk1 fibers
  in finalizeChunk chunk2

--------------------------------------------------------------------------------
-- 7. Bilingual Scientific Annotation Overlay & Metrically Exact 100 nm Scale Bar
--------------------------------------------------------------------------------

project3D :: Pt3 -> Pt2
project3D p =
  let fwd    = vUnit (vSub camTargetPos camEyePos)
      right  = vUnit (vCross fwd (0.0, 0.0, 1.0))
      up     = vUnit (vCross right fwd)
      rel    = vSub p camEyePos
      xc     = vDot rel right
      yc     = vDot rel up
      zc     = vDot rel fwd
      f      = 1.0 / tan (0.5 * camFov * pi / 180.0)
      aspect = vpW / vpH
      ndcX   = (xc / zc) * (f / aspect)
      ndcY   = (yc / zc) * f
      sx     = 0.5 * vpW * (1.0 + ndcX)
      sy     = 0.5 * vpH * (1.0 + ndcY)
  in (sx, sy)

lineCmds :: Pt2 -> Pt2 -> [PathCmd]
lineCmds a b = [MoveTo a, LineTo b]

polyCmds :: [Pt2] -> [PathCmd]
polyCmds []       = []
polyCmds (p : ps) = MoveTo p : map LineTo ps

rectCmds :: Double -> Double -> Double -> Double -> [PathCmd]
rectCmds x y w h =
  [ MoveTo (x, y), LineTo (x + w, y), LineTo (x + w, y + h), LineTo (x, y + h), ClosePath ]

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

buildAnatomyOverlay :: Fonts -> Draw Overlay2DLayer
buildAnatomyOverlay fonts = do
  let inkTitle  = rgb  0.10 0.14 0.22
      inkSub    = rgb  0.34 0.40 0.50
      inkLine   = rgba 0.18 0.24 0.34 0.78
      inkFrame  = rgba 0.66 0.72 0.80 0.75
      inkAccent = rgb  0.14 0.36 0.68
      inkDna    = rgb  0.80 0.42 0.12

      stFrame  = strokeSolid inkFrame  0.70
      stLeader = strokeSolid inkLine   0.65
      stScale  = strokeSolid inkTitle  1.40

      border = pathItem (rectCmds 14.0 14.0 (vpW - 28.0) (vpH - 28.0)) Nothing (Just stFrame)

      -- 6 anatomical callouts: (anchor3D, elbow2D, textLeftX, labelY, isRightSide, cnLabel, enLabel, col)
      callouts :: [(Pt3, Pt2, Double, Bool, String, String, Color)]
      callouts =
        [ ( (-3.9, -1.2, 18.2), (185.0, 412.0),  34.0, False
          , "衣壳头部 (gp23 / gp24 / Hoc)"
          , "Prolate Icosahedral Capsid", inkAccent )
        , ( ( 1.8, -2.5, 16.0), (470.0, 386.0), 480.0, True
          , "双链 DNA 基因组 (剖面)"
          , "Coiled dsDNA Genome (Cutaway)", inkDna )
        , ( (-2.2, -1.0,  9.8), (185.0, 290.0),  34.0, False
          , "颈环与颈须"
          , "Collar & Fibritin Whiskers", inkTitle )
        , ( ( 1.2, -1.0,  6.2), (470.0, 240.0), 480.0, True
          , "螺旋收缩尾鞘 (gp18)"
          , "Helical Contractile Tail Sheath", inkTitle )
        , ( (-1.5, -1.2,  0.4), (185.0, 152.0),  34.0, False
          , "六角基板与尾刺"
          , "Hexagonal Baseplate & gp5 Spike", inkTitle )
        , ( ( 8.74,  0.65, -0.60), (496.0, 168.0), 504.0, True
          , "长尾丝 (gp34 - gp37)"
          , "Articulated Long Tail Fibers (x6)", inkTitle )
        ]

      mkLeaderPaths (p3, elbow@(ex, ey), tx, isRight, _, _, col) =
        let p2  = project3D p3
            end = if isRight then (tx - 6.0, ey) else (ex - 16.0, ey)
        in [ pathItem (polyCmds [p2, elbow, end]) Nothing (Just stLeader)
           , pathItem (circleCmds p2 2.1 14) (Just col) Nothing
           ]
      leaderPaths = concatMap mkLeaderPaths callouts

  calloutStamps <- fmap concat $ mapM (\(_, (_, ey), tx, isRight, cn, en, col) -> do
      let xPos = if isRight then tx else tx
      s1 <- stampSpec (specHan fonts 9.2) xPos (ey + 2.5) col cn
      s2 <- stampSpec (specLatn fonts 7.2) xPos (ey - 8.5) inkSub en
      pure [s1, s2]
    ) callouts

  -- Top-left academic header
  hdrEn <- stampSpec (specLatn fonts 13.0) 30.0 478.0 inkTitle "BACTERIOPHAGE T4"
  hdrCn <- stampSpec (specHan fonts 8.8) 30.0 463.0 inkSub   "T4 噬菌体分子结构解剖图  |  含衣壳剖面 dsDNA"

  -- Metrically exact 100 nm scale bar (10.0 world units projected at the phage's depth plane)
  let (_, yA) = project3D (0.0, 0.0,  2.0)
      (_, yB) = project3D (0.0, 0.0, 12.0)
      len100  = abs (yB - yA)
      sbX1    = vpW - 34.0
      sbX0    = sbX1 - len100
      sbY     = 40.0
      scalePaths =
        [ pathItem (lineCmds (sbX0, sbY) (sbX1, sbY)) Nothing (Just stScale)
        , pathItem (lineCmds (sbX0, sbY - 4.0) (sbX0, sbY + 4.0)) Nothing (Just stScale)
        , pathItem (lineCmds (sbX1, sbY - 4.0) (sbX1, sbY + 4.0)) Nothing (Just stScale)
        ]
  sbLbl <- stampSpec (specLatn fonts 8.5) (0.5 * (sbX0 + sbX1) - 18.0) (sbY + 6.5) inkTitle "100 nm"
  ftLbl <- stampSpec (specLatn fonts 7.0) 30.0 28.0 inkSub "PROCEDURAL MOLECULAR MODEL  |  MATHDRAW VECTOR 3D"

  let allPaths  = border : leaderPaths ++ scalePaths
      allStamps = hdrEn : hdrCn : sbLbl : ftLbl : calloutStamps
  pure (overlayFromNodes (map OverlayPath allPaths ++ allStamps))

--------------------------------------------------------------------------------
-- 8. Scene Assembly
--------------------------------------------------------------------------------

buildScene :: Fonts -> Draw Box2D
buildScene fonts = do
  capsidMesh <- buildCapsid
  liningMesh <- buildCapsidLining
  dnaMesh    <- buildDnaCoil
  tailMesh   <- buildTailAssembly
  overlay    <- buildAnatomyOverlay fonts

  let molMat = defaultMaterial
        { matBaseColor      = rgb 1.0 1.0 1.0
        , matBackColor      = Nothing
        , matSpecular       = 0.14
        , matShininess      = 32.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      -- Fine Goodsell-style molecular ink silhouette
      molSil = SilhouetteSpec
        { visibleOutline = Just (strokeSolid (rgba 0.06 0.10 0.18 0.52) 0.30)
        , hiddenOutline  = Nothing
        }
      dnaSil = SilhouetteSpec
        { visibleOutline = Just (strokeSolid (rgba 0.36 0.16 0.04 0.55) 0.28)
        , hiddenOutline  = Nothing
        }

      cam = defaultCamera
        { camEye    = camEyePos
        , camTarget = camTargetPos
        , camFovDeg = camFov
        }
      lit = LightingSpec (-0.42, -0.64, 0.64) 0.94 0.06
      ren = defaultRender { bgColor = Just (rgb 0.985 0.988 0.994) }
      vw  = defaultView { viewCamera = cam, viewLighting = lit, viewRender = ren }

      scene = mconcat
        [ meshNode liningMesh molMat noSilhouette
        , meshNode dnaMesh    molMat dnaSil
        , meshNode capsidMesh molMat molSil
        , meshNode tailMesh   molMat molSil
        , overlayNode overlay
        ]

  renderScene vw (Viewport vpW vpH) scene

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  fonts <- loadFonts
  runMathDrawDefault (buildScene fonts >>= pdf "review/t4_phage_anatomy.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
