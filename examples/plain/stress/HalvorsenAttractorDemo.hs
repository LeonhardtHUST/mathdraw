-- HalvorsenAttractorDemo.hs
-- Pure Haskell2010 MathDraw.Plain stress test:
--   * Halvorsen's cyclically symmetric chaotic attractor (a = 1.4):
--       dx/dt = -a*x - 4*y - 4*z - y^2
--       dy/dt = -a*y - 4*z - 4*x - z^2
--       dz/dt = -a*z - 4*x - 4*y - x^2
--     integrated via 4th-order Runge-Kutta (RK4) with arc-length-adaptive
--     sampling for smooth curvature on high-speed outer wing arcs.
--   * 24-trajectory glossy 3D streamline bundle combining:
--       - 15 central unstable-manifold trajectories seeded on C3-symmetric
--         rings around the invariant diagonal x = y = z (c0 = -2.1, -4.2, -6.0),
--         spiraling out of the central equilibrium vortex and chaotically
--         diverging into the three sweeping lobes.
--       - 9 warmed-up attractor-manifold trajectories enriching the braided
--         outer wings.
--   * Collision-free 3D minimum-clearance relaxation (dMin = 2.6 * tubeRad)
--     with 8-sided Bishop-framed tubes merged into a single unified Mesh3D
--     (zero manual splitting/grouping, zero manual backface culling, full
--     self-occlusion and depth ordering are handled by the visibility kernel).
--   * High-contrast studio reflection-vector (MatCap) glossy ceramic/metallic
--     shading mapped to instantaneous phase-space speed ||v|| and per-orbit
--     tint across a glacial pearl-white / ice-cyan / periwinkle / indigo palette.
--   * Analytical Poincare section Sigma: x + y + z = -9.0 (perpendicular to the
--     (1,1,1) viewing axis) rendered as exact perspective-projected piercing
--     markers (champagne gold for upward crossings ds/dt > 0, luminous cyan for
--     downward crossings ds/dt < 0).
module HalvorsenAttractorDemo (buildScene) where

import Data.List (foldl')
import MathDraw.Plain

--------------------------------------------------------------------------------
-- 1. Halvorsen Chaotic Attractor ODE & Arc-Length-Adaptive RK4 Integrator
--------------------------------------------------------------------------------

aParam :: Double
aParam = 1.4

halvorsenVel :: Pt3 -> Vec3
halvorsenVel (x, y, z) =
  ( -aParam * x - 4.0 * y - 4.0 * z - y * y
  , -aParam * y - 4.0 * z - 4.0 * x - z * z
  , -aParam * z - 4.0 * x - 4.0 * y - x * x
  )

rk4Step :: Double -> Pt3 -> Pt3
rk4Step dt p =
  let k1 = halvorsenVel p
      k2 = halvorsenVel (vAdd p (vScale (0.5 * dt) k1))
      k3 = halvorsenVel (vAdd p (vScale (0.5 * dt) k2))
      k4 = halvorsenVel (vAdd p (vScale dt k3))
      comb = vAdd (vAdd k1 (vScale 2.0 k2)) (vAdd (vScale 2.0 k3) k4)
  in vAdd p (vScale (dt / 6.0) comb)

iterateN :: Int -> (a -> a) -> a -> a
iterateN n f = go n
  where
    go k x
      | k <= 0    = x
      | otherwise = let x' = f x in x' `seq` go (k - 1) x'

integrateArcAdaptive :: Double -> Int -> Int -> Double -> Pt3 -> [(Pt3, Double)]
integrateArcAdaptive dt warmSteps targetSamples dsTarget p0 =
  let pWarm = iterateN warmSteps (rk4Step dt) p0
      vWarm = vNorm (halvorsenVel pWarm)
      go :: Int -> Int -> Pt3 -> Pt3 -> [(Pt3, Double)] -> [(Pt3, Double)]
      go 0 _ _ _ acc = reverse acc
      go _ 0 _ _ acc = reverse acc
      go remSamples maxSteps pLast pCurr acc =
        let pNext = rk4Step dt pCurr
            dist  = vNorm (vSub pNext pLast)
        in if dist >= dsTarget
             then
               let spd = vNorm (halvorsenVel pNext)
               in go (remSamples - 1) (maxSteps - 1) pNext pNext ((pNext, spd) : acc)
             else
               go remSamples (maxSteps - 1) pLast pNext acc
  in (pWarm, vWarm) : go targetSamples 28000 pWarm pWarm []

cyclicSeeds :: Pt3 -> [Pt3]
cyclicSeeds (x, y, z) = [(x, y, z), (y, z, x), (z, x, y)]

-- Seed a ring of n C3-symmetric points around (c0, c0, c0) perpendicular to (1,1,1)
diagonalRingSeeds :: Double -> Double -> Double -> Int -> Int -> Double -> [(Int, Int, Double, Pt3)]
diagonalRingSeeds c0 r0 phase0 n keep tintBase =
  let e1 = vUnit (-1.0,  1.0,  0.0)
      e2 = vUnit (-1.0, -1.0,  2.0)
      center = (c0, c0, c0)
  in [ let th   = phase0 + 2.0 * pi * fromIntegral k / fromIntegral n
           off  = vAdd (vScale (r0 * cos th) e1) (vScale (r0 * sin th) e2)
           tint = clamp01 (tintBase + 0.72 * (fromIntegral (k `mod` 3) / 2.0))
       in (0, keep, tint, vAdd center off)
     | k <- [0 .. n - 1]
     ]

-- 24 trajectories total:
--   * 15 central unstable-manifold trajectories spiraling out of the central
--     (1,1,1) equilibrium vortex and fanning into all 3 wings
--   * 9 warmed-up attractor-manifold trajectories filling the outer braids
orbitSpecs :: [(Int, Int, Double, Pt3)]
orbitSpecs =
  let -- Tight inner central spiral ring (6 trajectories)
      ringInner = diagonalRingSeeds (-2.1) 0.36 0.10 6 225 0.12
      -- Mid central vortex ring (6 trajectories)
      ringMid   = diagonalRingSeeds (-4.2) 0.62 0.42 6 225 0.24
      -- Deeper central funnel ring (3 trajectories)
      ringDeep  = diagonalRingSeeds (-6.0) 0.90 0.75 3 225 0.08
      -- 3 warmed-up outer-wing bases x 3 cyclic perms = 9 trajectories
      outerBases :: [(Int, Int, Double, Pt3)]
      outerBases =
        [ (760,  215, 0.06, (-1.48, -1.51,  2.04))
        , (1040, 215, 0.46, (-1.53, -1.55,  1.99))
        , (1320, 215, 0.86, (-1.40, -1.60,  2.10))
        ]
      expand (warm, keep, tint, basePt) =
        [ (warm, keep, clamp01 (tint + 0.05 * fromIntegral cIdx), seedP)
        | (cIdx, seedP) <- zip ([0 .. 2] :: [Int]) (cyclicSeeds basePt)
        ]
  in ringInner ++ ringMid ++ ringDeep ++ concatMap expand outerBases

--------------------------------------------------------------------------------
-- 2. Collision-Free 3D Minimum-Clearance Relaxation (Eliminates Coaxial Overlap)
--------------------------------------------------------------------------------

smoothPolyline :: [Pt3] -> [Pt3]
smoothPolyline pts
  | length pts < 3 = pts
  | otherwise =
      let mid = zipWith3 (\a b c -> vScale 0.25 a `vAdd` vScale 0.50 b `vAdd` vScale 0.25 c)
                         pts (drop 1 pts) (drop 2 pts)
      in head pts : mid ++ [last pts]

relaxOnce :: Double -> [[(Pt3, Double)]] -> [[(Pt3, Double)]]
relaxOnce dMin orbits =
  let indexed :: [(Int, Int, Pt3, Double)]
      indexed =
        [ (oi, piIdx, p, spd)
        | (oi, samps) <- zip [0 ..] orbits
        , (piIdx, (p, spd)) <- zip [0 ..] samps
        ]
      dMin2 = dMin * dMin
      repelPt (oi, piIdx, p@(px, py, pz), spd) =
        let (dx, dy, dz) =
              foldl' (\(ax, ay, az) (oj, pjIdx, (qx, qy, qz), _) ->
                if oi == oj && abs (piIdx - pjIdx) < 10
                  then (ax, ay, az)
                  else
                    let rx = px - qx
                        ry = py - qy
                        rz = pz - qz
                    in if abs rx >= dMin || abs ry >= dMin || abs rz >= dMin
                         then (ax, ay, az)
                         else
                           let d2 = rx * rx + ry * ry + rz * rz
                           in if d2 < dMin2
                                then
                                  let d    = sqrt (max 1e-8 d2)
                                      push = 0.45 * (dMin - d) / d
                                      (ux, uy, uz) =
                                        if d2 < 1e-8
                                          then (0.577, 0.577, 0.577)
                                          else (rx * push, ry * push, rz * push)
                                  in (ax + ux, ay + uy, az + uz)
                                else (ax, ay, az)
                ) (0.0, 0.0, 0.0) indexed
            disp    = (dx, dy, dz)
            dispLen = vNorm disp
            maxStep = 0.42 * dMin
            stepV   = if dispLen > maxStep then vScale (maxStep / dispLen) disp else disp
        in (vAdd p stepV, spd)

      updated =
        [ let samps' = [ repelPt (oi, piIdx, p, spd)
                       | (piIdx, (p, spd)) <- zip [0 ..] samps
                       ]
              smPts  = smoothPolyline (map fst samps')
          in zip smPts (map snd samps')
        | (oi, samps) <- zip [0 ..] orbits
        ]
  in updated

relaxOrbits :: Int -> Double -> [[(Pt3, Double)]] -> [[(Pt3, Double)]]
relaxOrbits nIters dMin = iterateN nIters (relaxOnce dMin)

--------------------------------------------------------------------------------
-- 3. Camera Along (1, 1, 1) Axis & High-Contrast Studio Glossy MatCap Shading
--------------------------------------------------------------------------------

centroidPos :: Pt3
centroidPos = (-3.0, -3.0, -3.0)

camEyePos :: Pt3
camEyePos = (28.8, 29.4, 28.4)

camFov :: Double
camFov = 27.5

vpSize :: Double
vpSize = 440.0

clamp01 :: Double -> Double
clamp01 x
  | x < 0.0   = 0.0
  | x > 1.0   = 1.0
  | otherwise = x

lerpRgb :: (Double, Double, Double) -> (Double, Double, Double) -> Double -> (Double, Double, Double)
lerpRgb (r0, g0, b0) (r1, g1, b1) t =
  (r0 + (r1 - r0) * t, g0 + (g1 - g0) * t, b0 + (b1 - b0) * t)

reflectDir :: Pt3 -> Vec3 -> Vec3
reflectDir p n =
  let v   = vUnit (vSub camEyePos p)
      ndv = vDot n v
  in vUnit (vSub (vScale (2.0 * ndv) n) v)

baseTubeAlbedo :: Double -> Double -> (Double, Double, Double)
baseTubeAlbedo speedNorm orbitTint =
  let u = clamp01 (0.56 * speedNorm + 0.44 * orbitTint)
      cObsidian   = (0.05, 0.06, 0.18)
      cRoyalBlue  = (0.26, 0.27, 0.72)
      cPeriwinkle = (0.56, 0.66, 0.94)
      cIceCyan    = (0.83, 0.95, 0.99)
      cPearl      = (0.99, 1.00, 1.00)
  in if u < 0.20
       then lerpRgb cObsidian cRoyalBlue (u / 0.20)
     else if u < 0.44
       then lerpRgb cRoyalBlue cPeriwinkle ((u - 0.20) / 0.24)
     else if u < 0.72
       then lerpRgb cPeriwinkle cIceCyan ((u - 0.44) / 0.28)
     else
       lerpRgb cIceCyan cPearl ((u - 0.72) / 0.28)

glossyTubeRgb :: Double -> Double -> Pt3 -> Vec3 -> (Double, Double, Double)
glossyTubeRgb speedNorm orbitTint p n =
  let r     = reflectDir p n
      v     = vUnit (vSub camEyePos p)
      lKey  = vUnit (0.48, 0.68, 0.55)
      lFill = vUnit (0.72, 0.30, -0.62)
      lRim  = vUnit (-0.50, 0.62, 0.60)

      ndKey  = max 0.0 (vDot n lKey)
      ndFill = max 0.0 (vDot n lFill)
      rKey   = max 0.0 (vDot r lKey)
      rRim   = max 0.0 (vDot r lRim)
      fres   = (1.0 - max 0.0 (vDot n v)) ** 2.0

      albedo = baseTubeAlbedo speedNorm orbitTint
      cDark  = (0.03, 0.04, 0.10)
      cSpec  = (1.00, 1.00, 1.00)
      cRim   = (0.82, 0.94, 1.00)

      diffFactor = clamp01 (0.24 + 0.82 * (ndKey ** 0.65) + 0.30 * ndFill)
      litBase    = lerpRgb cDark albedo diffFactor

      specSharp = 0.95 * (rKey ** 10.0)
      specBroad = 0.34 * (rKey ** 2.8)
      rimGlow   = 0.44 * fres + 0.36 * (rRim ** 4.0)

      col1 = lerpRgb litBase cRim (clamp01 (0.48 * rimGlow))
      col2 = lerpRgb col1 cSpec (clamp01 (specSharp + specBroad))

      diagPos  = vDot (vSub p centroidPos) (vUnit (1.0, 1.0, 1.0))
      depthCue = clamp01 (0.84 + 0.22 * ((diagPos + 10.0) / 20.0))
      (cr, cg, cb) = col2
  in (clamp01 (cr * depthCue), clamp01 (cg * depthCue), clamp01 (cb * depthCue))

--------------------------------------------------------------------------------
-- 4. Mesh Builder: Single Unified 8-Sided Bishop-Framed Glossy Tubes
--------------------------------------------------------------------------------

data MeshChunk = MeshChunk ![[Pt3]] ![[(Double, Double, Double)]] ![[[Int]]] !Int

mcCount :: MeshChunk -> Int
mcCount (MeshChunk _ _ _ n) = n

emptyChunk :: MeshChunk
emptyChunk = MeshChunk [] [] [] 0

addChunk :: [Pt3] -> [(Double, Double, Double)] -> [[Int]] -> MeshChunk -> MeshChunk
addChunk vs cs fs (MeshChunk vss css fss n) =
  MeshChunk (vs : vss) (cs : css) (fs : fss) (n + length vs)

data IdxTree a = Leaf a | Node Int (IdxTree a) (IdxTree a)

buildTree :: [a] -> IdxTree a
buildTree xs = go (length xs) xs
  where
    go _ [x] = Leaf x
    go n ys  =
      let mid = n `div` 2
          (ls, rs) = splitAt mid ys
      in Node mid (go mid ls) (go (n - mid) rs)

lookupTree :: IdxTree a -> Int -> a
lookupTree (Leaf x) _ = x
lookupTree (Node mid l r) i
  | i < mid   = lookupTree l i
  | otherwise = lookupTree r (i - mid)

finalizeChunks :: MeshChunk -> Draw Mesh3D
finalizeChunks (MeshChunk vss css fss _) = do
  let verts = concat (reverse vss)
      cols  = concat (reverse css)
      faces = concat (reverse fss)
      colTree = buildTree cols
      cornerCols = [ lookupTree colTree i | tri <- faces, i <- tri ]
  mRaw <- meshPolyhedron verts faces
  meshSetVertexColors cornerCols mRaw

initFrame :: Vec3 -> (Vec3, Vec3, Vec3)
initFrame t0 =
  let t = vUnit t0
      (_, _, tz) = t
      ref = if abs tz < 0.9 then (0.0, 0.0, 1.0) else (1.0, 0.0, 0.0)
      u = vUnit (vCross t ref)
      v = vUnit (vCross t u)
  in (t, u, v)

transportFrame :: Vec3 -> Vec3 -> Vec3 -> (Vec3, Vec3, Vec3)
transportFrame _ uPrev tCurr =
  let t1    = vUnit tCurr
      uProj = vSub uPrev (vScale (vDot uPrev t1) t1)
      uLen  = vNorm uProj
      u1    = if uLen > 1e-6 then vScale (1.0 / uLen) uProj else snd3 (initFrame t1)
      v1    = vUnit (vCross t1 u1)
  in (t1, u1, v1)
  where
    snd3 (_, b, _) = b

polylineTangents :: [Pt3] -> [Vec3]
polylineTangents pts =
  case pts of
    []  -> []
    [_] -> [(1.0, 0.0, 0.0)]
    _   ->
      let firstT = vUnit (vSub (pts !! 1) (head pts))
          midTs  = zipWith (\pPrev pNext -> vUnit (vSub pNext pPrev)) pts (drop 2 pts)
          lastT  = vUnit (vSub (last pts) (pts !! (length pts - 2)))
      in firstT : midTs ++ [lastT]

addStreamTube
  :: Int        -- ring sides
  -> Double     -- base radius
  -> Double     -- orbit tint in [0, 1]
  -> Double     -- max speed
  -> [(Pt3, Double)]
  -> MeshChunk
  -> MeshChunk
addStreamTube nRing baseRad orbitTint vScaleMax samples acc
  | length samples < 2 = acc
  | otherwise =
      let pts    = map fst samples
          spds   = map snd samples
          tangs  = polylineTangents pts
          nPts   = length pts
          baseIx = mcCount acc

          frames :: [(Vec3, Vec3, Vec3)]
          frames =
            case tangs of
              []      -> []
              t0 : ts ->
                let f0 = initFrame t0
                    step (tPrev, uPrev, _) tCurr = transportFrame tPrev uPrev tCurr
                in scanl step f0 ts

          angles = [2.0 * pi * fromIntegral j / fromIntegral nRing | j <- [0 .. nRing - 1]]

          ringVertices :: Int -> (Pt3, Double, (Vec3, Vec3, Vec3)) -> [(Pt3, (Double, Double, Double))]
          ringVertices i (p, spd, (_, u, v)) =
            let endTaper =
                  let dEnd = min i (nPts - 1 - i)
                  in if dEnd < 4 then 0.45 + 0.55 * (fromIntegral dEnd / 4.0) else 1.0
                spdNorm = clamp01 ((spd / vScaleMax) ** 0.62)
                -- Slightly finer tubes near slow central vortex, fuller on outer wings
                rad     = baseRad * endTaper * (0.76 + 0.34 * spdNorm)
            in [ let nDir = vUnit (vAdd (vScale (cos a) u) (vScale (sin a) v))
                     pos  = vAdd p (vScale rad nDir)
                     col  = glossyTubeRgb spdNorm orbitTint pos nDir
                 in (pos, col)
               | a <- angles
               ]

          ringRows    = zipWith ringVertices [0 ..] (zip3 pts spds frames)
          allRingData = concat ringRows
          newVerts    = map fst allRingData
          newCols     = map snd allRingData

          quadFaces =
            concat
              [ [ face
                | j <- [0 .. nRing - 1]
                , let jNext = (j + 1) `mod` nRing
                      r0    = baseIx + i * nRing
                      r1    = baseIx + (i + 1) * nRing
                      a0    = r0 + j
                      a1    = r0 + jNext
                      b0    = r1 + j
                      b1    = r1 + jNext
                , face <- [[a0, b1, b0], [a0, a1, b1]]
                ]
              | i <- [0 .. nPts - 2]
              ]
      in addChunk newVerts newCols quadFaces acc

--------------------------------------------------------------------------------
-- 5. Analytical Poincare Section (Sigma: x + y + z = -9.0) & Exact Projection
--------------------------------------------------------------------------------

planeVal :: Pt3 -> Double
planeVal (x, y, z) = x + y + z + 9.0

extractPoincareCrossings :: [(Pt3, Double)] -> [(Pt3, Bool)]
extractPoincareCrossings samples =
  let pts = map fst samples
      go (p0 : p1 : rest) =
        let s0 = planeVal p0
            s1 = planeVal p1
        in if (s0 < 0.0 && s1 >= 0.0) || (s0 > 0.0 && s1 <= 0.0)
             then
               let t      = s0 / (s0 - s1)
                   pCross = vAdd p0 (vScale t (vSub p1 p0))
                   isUp   = s1 > s0
               in (pCross, isUp) : go (p1 : rest)
             else go (p1 : rest)
      go _ = []
  in go pts

projectToOverlay :: Pt3 -> Pt2
projectToOverlay p =
  let fwd   = vUnit (vSub centroidPos camEyePos)
      right = vUnit (vCross fwd (0.0, 0.0, 1.0))
      up    = vUnit (vCross right fwd)
      rel   = vSub p camEyePos
      xc    = vDot rel right
      yc    = vDot rel up
      zc    = vDot rel fwd
      f     = 1.0 / tan (0.5 * camFov * pi / 180.0)
      ndcX  = (xc / zc) * f
      ndcY  = (yc / zc) * f
      sx    = 0.5 * vpSize * (1.0 + ndcX)
      sy    = 0.5 * vpSize * (1.0 + ndcY)
  in (sx, sy)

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

poincareOverlay :: [(Pt3, Bool)] -> Overlay2DLayer
poincareOverlay crossings =
  let goldStroke = strokeSolid (rgba 0.99 0.82 0.36 0.90) 0.78
      goldFill   = rgba 1.00 0.96 0.76 0.95
      cyanStroke = strokeSolid (rgba 0.45 0.94 1.00 0.90) 0.78
      cyanFill   = rgba 0.90 0.99 1.00 0.95
      mkMarker (p3, isUp) =
        let p2 = projectToOverlay p3
            (cOut, cIn) = if isUp then (goldStroke, goldFill) else (cyanStroke, cyanFill)
            outerRing = pathItem (circleCmds p2 2.40 18) Nothing (Just cOut)
            innerDot  = pathItem (circleCmds p2 1.05 12) (Just cIn) Nothing
        in [outerRing, innerDot]
  in overlayFromPaths (concatMap mkMarker crossings)

--------------------------------------------------------------------------------
-- 6. Scene Assembly
--------------------------------------------------------------------------------

buildScene :: Draw Box2D
buildScene = do
  let tubeRad = 0.092
      tints   = [tint | (_, _, tint, _) <- orbitSpecs]
      rawOrbits =
        [ integrateArcAdaptive 0.004 warm keep 0.36 seedPt
        | (warm, keep, _, seedPt) <- orbitSpecs
        ]
      -- Light minimum-clearance relaxation prevents coaxial tube interpenetration
      orbits    = zip tints (relaxOrbits 10 (2.6 * tubeRad) rawOrbits)
      allSpeeds = [spd | (_, samps) <- orbits, (_, spd) <- samps]
      vMax      = max 1.0 (maximum allSpeeds)

      -- 1. Single unified Mesh3D containing all 24 trajectories:
      --    zero manual splitting/grouping, zero manual backface culling.
      --    All self-occlusion and depth ordering is handled natively by the kernel.
      unifiedChunk =
        foldl' (\acc (tint, samps) -> addStreamTube 8 tubeRad tint vMax samps acc) emptyChunk orbits

      -- 2. Analytical Poincare crossings on Sigma: x + y + z = -9.0
      rawCrossings = concat [take 4 (extractPoincareCrossings samps) | (_, samps) <- orbits]
      thinCrossings = foldl' (\kept (pc, up) ->
        if any (\(q, _) -> vNorm (vSub pc q) < 1.25) kept
          then kept
          else (pc, up) : kept
        ) [] rawCrossings

  tubeMesh <- finalizeChunks unifiedChunk

  let tubeMat = defaultMaterial
        { matBaseColor      = rgb 1.0 1.0 1.0
        , matBackColor      = Nothing
        , matSpecular       = 0.42
        , matShininess      = 48.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      cam = defaultCamera
        { camEye    = camEyePos
        , camTarget = centroidPos
        , camFovDeg = camFov
        }
      lit = LightingSpec (0.48, 0.68, 0.55) 0.88 0.12
      ren = defaultRender { bgColor = Just (rgb 0.085 0.090 0.098) }
      vw  = defaultView { viewCamera = cam, viewLighting = lit, viewRender = ren }
      scene = mconcat
        [ meshNode tubeMesh tubeMat noSilhouette
        , overlayNode (poincareOverlay thinCrossings)
        ]

  renderScene vw (Viewport vpSize vpSize) scene
