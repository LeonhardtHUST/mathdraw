-- Pure-vector Particle System Gallery (zero bitmaps):
--   01 Quantum Orbital Density Cloud (Hydrogen 3d(z^2) |psi|^2 importance stippling)
--   02 Dynamical System Tracer Swarm (Lorenz attractor RK4 comet tails)
--   03 Fluid Vortex Advection Streaks (Potential flow + Magnus circulation around cylinder)
--   04 3D Solid + Particle Occlusion (Keplerian accretion ring + Cassini gap + translucent sphere)
module ParticleShowcase
  ( figure
  ) where

import Data.Bits (shiftR, xor)
import Data.List (sortOn)
import Data.Word (Word64)
import qualified MathDraw.Core as C
import MathDraw.Lab

-- ============================================================================
-- Deterministic SplitMix64 PRNG & Color Helpers
-- ============================================================================

nextSm64 :: Word64 -> (Word64, Double)
nextSm64 s =
  let s1 = s + 0x9e3779b97f4a7c15
      z1 = (s1 `xor` shiftR s1 30) * 0xbf58476d1ce4e5b9
      z2 = (z1 `xor` shiftR z1 27) * 0x94d049bb133111eb
      z3 = z2 `xor` shiftR z2 31
      u  = fromIntegral (shiftR z3 11) / 9007199254740992.0
  in (s1, u)

randStream :: Word64 -> [Double]
randStream s = let (s', u) = nextSm64 s in u : randStream s'

clamp01 :: Double -> Double
clamp01 t = max 0.0 (min 1.0 t)

lerp :: Double -> Double -> Double -> Double
lerp a b t = a + (b - a) * clamp01 t

lerpColor :: C.Color -> C.Color -> Double -> C.Color
lerpColor (C.Color r1 g1 b1 a1) (C.Color r2 g2 b2 a2) t =
  C.Color (lerp r1 r2 t) (lerp g1 g2 t) (lerp b1 b2 t) (lerp a1 a2 t)

-- ============================================================================
-- Pure-Vector Overlay Primitives & Typography (BundledFont, Zero Bitmaps)
-- ============================================================================

fontUi :: C.FontSpec
fontUi = C.FontSpec C.BundledFont 0 []

scaledW :: Double -> C.Asset2D -> Double
scaledW targetH a =
  let (aw, ah) = C.assetSizePt a
  in targetH * aw / max 1.0e-3 ah

stampText :: Double -> Double -> Double -> C.Color -> String -> C.Draw C.OverlayNode
stampText x y sz col txt = do
  let sp = C.TextSpec fontUi (C.ShapingSpec [] (Just "en") (Just "Latn") (Just C.LeftToRight)) sz
  run <- C.shapeText sp txt
  a   <- C.assetGlyphRun col run
  pure (C.OverlayStamp (C.StampedAsset2D x y (scaledW sz a) sz a (Just col)))

rectCmds :: Double -> Double -> Double -> Double -> [C.PathCmd]
rectCmds x y w h =
  [ C.MoveTo (x, y)
  , C.LineTo (x + w, y)
  , C.LineTo (x + w, y + h)
  , C.LineTo (x, y + h)
  , C.ClosePath
  ]

circleCmds :: Double -> Double -> Double -> [C.PathCmd]
circleCmds cx cy r =
  let k = r * 0.5522847498
  in [ C.MoveTo (cx + r, cy)
     , C.CubicTo (cx + r, cy + k) (cx + k, cy + r) (cx, cy + r)
     , C.CubicTo (cx - k, cy + r) (cx - r, cy + k) (cx - r, cy)
     , C.CubicTo (cx - r, cy - k) (cx - k, cy - r) (cx, cy - r)
     , C.CubicTo (cx + k, cy - r) (cx + r, cy - k) (cx + r, cy)
     , C.ClosePath
     ]

polyCmds :: [(Double, Double)] -> [C.PathCmd]
polyCmds []       = []
polyCmds (p : ps) = C.MoveTo p : map C.LineTo ps

pathNode :: [C.PathCmd] -> Maybe C.Color -> Maybe C.StrokeStyle -> C.OverlayNode
pathNode cmds mFill mStroke = C.OverlayPath (C.Path2DItem cmds mFill C.FillNonZero mStroke)

dotNode :: Double -> Double -> Double -> C.Color -> C.OverlayNode
dotNode x y r col = pathNode (circleCmds x y r) (Just col) Nothing

fillRectNode :: Double -> Double -> Double -> Double -> C.Color -> C.OverlayNode
fillRectNode x y w h col = pathNode (rectCmds x y w h) (Just col) Nothing

lineNode :: (Double, Double) -> (Double, Double) -> C.Color -> Double -> C.OverlayNode
lineNode a b col lw = pathNode (polyCmds [a, b]) Nothing (Just (strokeOf col lw))

renderOverlayBox :: Double -> Double -> C.Color -> [C.OverlayNode] -> C.Draw C.Box2D
renderOverlayBox w h bg nodes = do
  let ov  = C.Overlay2DLayer Nothing C.FillNonZero 1.0 nodes
      cam = C.CameraSpec (0.0, 0.0, 5.0) (0.0, 0.0, 0.0) 35.0 Nothing Nothing Nothing
      lit = C.LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = C.RenderSpec C.HiddenLine C.HiddenLine (Just bg) Nothing
      vw  = C.ViewSpec cam lit ren Nothing
  C.renderScene vw (C.Viewport w h) (mempty { C.sceneOverlays2d = [ov] })

-- ============================================================================
-- Panel 01: Quantum Orbital Density Cloud (Hydrogen 3d(z^2))
-- ============================================================================

sampleOrbital :: Int -> [Double] -> [(Double, Double, Double, Bool)]
sampleOrbital n0 us0 = go n0 us0 []
  where
    go 0 _ acc = acc
    go n (u1 : u2 : u3 : u4 : rest) acc =
      let x = (u1 * 2.0 - 1.0) * 16.0
          y = (u2 * 2.0 - 1.0) * 16.0
          z = (u3 * 2.0 - 1.0) * 16.0
          r2 = x * x + y * y + z * z
          r  = sqrt (max 1.0e-9 r2)
          ct = z / r
          ang = 3.0 * ct * ct - 1.0
          psi = r2 * exp (-r / 3.0) * ang
          prob = psi * psi
          pMax = 190.0
      in if u4 * pMax < prob
         then go (n - 1) rest ((x, y, z, ang >= 0.0) : acc)
         else go n rest acc
    go _ _ acc = acc

panel01Orbital :: Double -> Double -> C.Draw C.Box2D
panel01Orbital w h = do
  let bg = rgba 0.045 0.065 0.11 1.0
      pts = sampleOrbital 1800 (randStream 20260101)
      yaw = 0.42 :: Double
      pitch = 0.24 :: Double
      project (x, y, z, pos) =
        let x1 = x * cos yaw - y * sin yaw
            y1 = x * sin yaw + y * cos yaw
            z2 = z * cos pitch - y1 * sin pitch
            y2 = z * sin pitch + y1 * cos pitch
            sc = 7.6 / (1.0 + 0.018 * y2)
            px = w * 0.48 + x1 * sc
            py = h * 0.50 + z2 * sc
            depthNorm = clamp01 ((y2 + 14.0) / 28.0)
            rad = lerp 1.15 2.45 (1.0 - depthNorm)
            alpha = lerp 0.24 0.88 (1.0 - depthNorm)
            baseCol = if pos
                      then lerpColor (rgba 0.44 0.72 0.96 alpha) (rgba 0.76 0.94 1.0 alpha) (1.0 - depthNorm)
                      else lerpColor (rgba 0.78 0.48 0.18 alpha) (rgba 1.0 0.78 0.42 alpha) (1.0 - depthNorm)
        in (y2, dotNode px py rad baseCol)
      sortedDots = map snd (sortOn (negate . fst) (map project pts))
  leg1 <- stampText (w - 86.0) (h - 24.0) 8.5 (rgba 0.74 0.93 1.0 1.0) "+ lobe"
  leg2 <- stampText (w - 86.0) (h - 38.0) 8.5 (rgba 1.0 0.78 0.42 1.0) "- ring"
  cap  <- stampText 10.0 9.0 7.5 (rgba 0.62 0.68 0.78 1.0) "1,800 importance-sampled 3D vector dots (zero bitmaps)"
  renderOverlayBox w h bg (fillRectNode 0 0 w h bg : sortedDots ++ [leg1, leg2, cap])

-- ============================================================================
-- Panel 02: Dynamical System Tracer Swarm (Lorenz RK4 Comet Tails)
-- ============================================================================

lorenzStep :: Double -> (Double, Double, Double) -> (Double, Double, Double)
lorenzStep dt (x, y, z) =
  let f (a, b, c) = (10.0 * (b - a), a * (28.0 - c) - b, a * b - (8.0 / 3.0) * c)
      add3 (a, b, c) (d, e, g) = (a + d, b + e, c + g)
      mul3 s (a, b, c) = (s * a, s * b, s * c)
      k1 = f (x, y, z)
      k2 = f (add3 (x, y, z) (mul3 (0.5 * dt) k1))
      k3 = f (add3 (x, y, z) (mul3 (0.5 * dt) k2))
      k4 = f (add3 (x, y, z) (mul3 dt k3))
      inc = mul3 (dt / 6.0) (add3 k1 (add3 (mul3 2.0 k2) (add3 (mul3 2.0 k3) k4)))
  in add3 (x, y, z) inc

lorenzSpeed :: (Double, Double, Double) -> Double
lorenzSpeed (x, y, z) =
  let dx = 10.0 * (y - x)
      dy = x * (28.0 - z) - y
      dz = x * y - (8.0 / 3.0) * z
  in sqrt (dx * dx + dy * dy + dz * dz)

speedPalette :: Double -> Double -> C.Color
speedPalette t alpha
  | t < 0.35  = lerpColor (rgba 0.24 0.44 0.92 alpha) (rgba 0.16 0.76 0.88 alpha) (t / 0.35)
  | t < 0.70  = lerpColor (rgba 0.16 0.76 0.88 alpha) (rgba 0.48 0.90 0.56 alpha) ((t - 0.35) / 0.35)
  | otherwise = lerpColor (rgba 0.48 0.90 0.56 alpha) (rgba 1.00 0.84 0.28 alpha) ((t - 0.70) / 0.30)

panel02Lorenz :: Double -> Double -> C.Draw C.Box2D
panel02Lorenz w h = do
  let bg = rgba 0.045 0.065 0.11 1.0
      dt = 0.008
      warmUp = iterate (lorenzStep dt) (1.0, 1.0, 20.0)
      seeds = take 320 [warmUp !! (250 + i * 11) | i <- [0 .. 319]]
      proj (x, y, z) =
        let sx = w * 0.50 + (0.86 * x + 0.35 * y) * 5.8
            sy = h * 0.08 + (z - 2.0) * 4.45
        in (sx, sy)
      cometNodes pt =
        let trail = take 7 (iterate (lorenzStep 0.011) pt)
            pts2d = map proj trail
            spd = clamp01 ((lorenzSpeed (last trail) - 18.0) / 145.0)
            segs = zipWith3
              (\k a b ->
                let frac = fromIntegral k / 6.0
                    col  = speedPalette spd (0.14 + 0.72 * frac)
                    lw   = 0.35 + 0.95 * frac
                in lineNode a b col lw)
              [(1 :: Int) ..] pts2d (drop 1 pts2d)
            (hx, hy) = last pts2d
            headDot = dotNode hx hy 1.35 (speedPalette spd 0.96)
        in segs ++ [headDot]
      nodes = concatMap cometNodes seeds
  cap <- stampText 10.0 9.0 7.5 (rgba 0.62 0.68 0.78 1.0) "320 RK4 tracer particles + 6-seg comet tails (MDVA frame)"
  renderOverlayBox w h bg (fillRectNode 0 0 w h bg : nodes ++ [cap])

-- ============================================================================
-- Panel 03: Fluid Vortex Advection Streaks (Potential Flow + Magnus)
-- ============================================================================

fluidVel :: Double -> (Double, Double) -> (Double, Double)
fluidVel gamma (x, y) =
  let r2 = max 0.04 (x * x + y * y)
      a2 = 0.72 * 0.72
      r4 = r2 * r2
      uPot = 1.0 - a2 * (x * x - y * y) / r4
      vPot = -a2 * (2.0 * x * y) / r4
      uCirc =  gamma * y / r2
      vCirc = -gamma * x / r2
  in (uPot + uCirc, vPot + vCirc)

rk4Fluid :: Double -> Double -> (Double, Double) -> (Double, Double)
rk4Fluid gamma dt (x, y) =
  let f = fluidVel gamma
      add2 (a, b) (c, d) = (a + c, b + d)
      mul2 s (a, b) = (s * a, s * b)
      k1 = f (x, y)
      k2 = f (add2 (x, y) (mul2 (0.5 * dt) k1))
      k3 = f (add2 (x, y) (mul2 (0.5 * dt) k2))
      k4 = f (add2 (x, y) (mul2 dt k3))
  in add2 (x, y) (mul2 (dt / 6.0) (add2 k1 (add2 (mul2 2.0 k2) (add2 (mul2 2.0 k3) k4))))

flowColor :: Double -> Double -> C.Color
flowColor spd alpha
  | spd < 0.45 = lerpColor (rgba 0.09 0.50 0.70 alpha) (rgba 0.08 0.62 0.58 alpha) (spd / 0.45)
  | otherwise  = lerpColor (rgba 0.08 0.62 0.58 alpha) (rgba 0.88 0.34 0.16 alpha) ((spd - 0.45) / 0.55)

panel03Fluid :: Double -> Double -> C.Draw C.Box2D
panel03Fluid w h = do
  let bg = rgba 0.992 0.994 0.998 1.0
      gamma = 0.85
      rCyl = 0.72
      us = randStream 20260303
      takeSeeds 0 _ acc = acc
      takeSeeds n (u1 : u2 : rest) acc =
        let x = -3.1 + u1 * 6.0
            y = -1.75 + u2 * 3.5
        in if x * x + y * y > (rCyl + 0.14) * (rCyl + 0.14)
           then takeSeeds (n - 1) rest ((x, y) : acc)
           else takeSeeds n rest acc
      takeSeeds _ _ acc = acc
      seeds = takeSeeds (460 :: Int) us []
      toScreen (x, y) = (w * 0.50 + x * 52.0, h * 0.53 + y * 52.0)
      streakNodes p0 =
        let pts = take 6 (iterate (rk4Fluid gamma 0.06) p0)
            valid = takeWhile (\(x, y) -> x * x + y * y > (rCyl + 0.05) * (rCyl + 0.05)) pts
        in case valid of
             (_ : _ : _) ->
               let (vx, vy) = fluidVel gamma (last valid)
                   spd = clamp01 ((sqrt (vx * vx + vy * vy) - 0.55) / 1.35)
                   spts = map toScreen valid
                   segs = zipWith3
                     (\k a b ->
                       let f = fromIntegral k / fromIntegral (length spts)
                       in lineNode a b (flowColor spd (0.22 + 0.70 * f)) (0.45 + 0.75 * f))
                     [(1 :: Int) ..] spts (drop 1 spts)
                   (hx, hy) = last spts
               in segs ++ [dotNode hx hy 1.25 (flowColor spd 0.95)]
             _ -> []
      streaks = concatMap streakNodes seeds
      (cx, cy) = toScreen (0.0, 0.0)
      cr = rCyl * 52.0
      cylFill = pathNode (circleCmds cx cy cr) (Just (rgba 0.90 0.93 0.96 1.0)) (Just (strokeOf (rgba 0.15 0.22 0.30 1.0) 1.35))
      cylInner = pathNode (circleCmds cx cy (cr - 2.2)) Nothing (Just (strokeOf (rgba 0.74 0.80 0.86 0.8) 0.7))
      hatch = [ lineNode (cx + dx - 8.0, cy - 16.0) (cx + dx + 8.0, cy + 16.0) (rgba 0.64 0.70 0.76 0.65) 0.65
              | dx <- [-10.0, 0.0, 10.0]
              ]
  cap <- stampText 10.0 9.0 7.5 (rgba 0.38 0.43 0.50 1.0) "460 Lagrangian streak particles around cylinder (Gamma = 0.85)"
  renderOverlayBox w h bg (fillRectNode 0 0 w h bg : streaks ++ [cylFill, cylInner] ++ hatch ++ [cap])

-- ============================================================================
-- Panel 04: 3D Solid + Particle Occlusion (Keplerian Ring + Translucent Sphere)
-- ============================================================================

panel04Kepler :: Double -> Double -> C.Draw C.Box2D
panel04Kepler w h = do
  let bg = rgba 0.045 0.065 0.11 1.0
      us = randStream 20260404
      genRing 0 _ acc = acc
      genRing n (u1 : u2 : u3 : rest) acc =
        let isHalo = n <= 170
            rRaw = if isHalo
                   then 1.35 + u1 * 1.95
                   else 1.25 + u1 * 1.75
            inGap = not isHalo && rRaw > 2.02 && rRaw < 2.22
        in if inGap
           then genRing n rest acc
           else
             let ang = u2 * 2.0 * pi
                 z0 = if isHalo then (u3 - 0.5) * 1.65 else (u3 - 0.5) * 0.11
                 x = rRaw * cos ang
                 y = rRaw * sin ang
                 kind = if isHalo then 2 else if rRaw < 2.02 then 0 else 1
             in genRing (n - 1) rest ((x, y, z0, kind :: Int) : acc)
      genRing _ _ acc = acc
      particles = genRing (1050 :: Int) us []
      tilt = 0.44 :: Double
      cx = w * 0.50
      cy = h * 0.52
      sc = 46.0
      rSph = 0.78 * sc
      projP (x, y, z, kind) =
        let yRot = y * cos tilt - z * sin tilt
            zRot = y * sin tilt + z * cos tilt
            px = cx + x * sc
            py = cy + zRot * sc
            col = case kind of
              0 -> rgba 0.98 0.78 0.34 0.88
              1 -> rgba 0.48 0.76 0.96 0.82
              _ -> rgba 0.66 0.56 0.94 0.62
            rad = if kind == 2 then 0.95 else 1.25
        in (yRot, dotNode px py rad col)
      projected = map projP particles
      backDots  = map snd (sortOn fst (filter ((< 0.0) . fst) projected))
      frontDots = map snd (sortOn fst (filter ((>= 0.0) . fst) projected))
      sphereNodes =
        [ pathNode (circleCmds cx cy rSph) (Just (rgba 0.18 0.34 0.62 0.82)) (Just (strokeOf (rgba 0.72 0.88 1.0 0.92) 1.05))
        , dotNode (cx - rSph * 0.28) (cy + rSph * 0.26) (rSph * 0.44) (rgba 0.38 0.60 0.88 0.42)
        , dotNode (cx - rSph * 0.34) (cy + rSph * 0.32) (rSph * 0.20) (rgba 0.76 0.90 1.00 0.55)
        ]
  cap <- stampText 10.0 9.0 7.5 (rgba 0.62 0.68 0.78 1.0) "1,050 Keplerian ring+halo particles with 3D sphere occlusion"
  renderOverlayBox w h bg (fillRectNode 0 0 w h bg : backDots ++ sphereNodes ++ frontDots ++ [cap])

-- ============================================================================
-- Poster Assembly (Header Banner + 2x2 Grid)
-- ============================================================================

cardFrame :: Double -> Double -> C.Color -> String -> String -> String -> C.Box2D -> C.Draw C.Box2D
cardFrame w h accent title subtitle footer artBox = do
  let hdrH = 36.0
      ftrH = 22.0
  hdr <- do
    t1 <- stampText 10.0 18.0 9.5 (rgba 0.08 0.12 0.18 1.0) title
    t2 <- stampText 10.0 6.5  7.2 (rgba 0.38 0.44 0.52 1.0) subtitle
    renderOverlayBox w hdrH (rgba 0.985 0.99 0.995 1.0)
      [ fillRectNode 0 0 w hdrH (rgba 0.985 0.99 0.995 1.0)
      , fillRectNode 0 (hdrH - 3.0) w 3.0 accent
      , t1, t2
      ]
  ftr <- do
    tf <- stampText 10.0 7.5 6.8 (rgba 0.44 0.49 0.56 1.0) footer
    renderOverlayBox w ftrH (rgba 0.975 0.98 0.985 1.0)
      [ fillRectNode 0 0 w ftrH (rgba 0.975 0.98 0.985 1.0)
      , lineNode (0, ftrH) (w, ftrH) (rgba 0.86 0.88 0.91 1.0) 0.5
      , tf
      ]
  let _ = h
  pure (vstack [hdr, artBox, ftr])

figure :: Figure
figure = do
  let pageW = 822.0
      pageH = 680.0
      pad = 14.0
      gap = 14.0
      banW = pageW - 2.0 * pad
      banH = 52.0
      cardW = (banW - gap) / 2.0
      cardH = (pageH - 2.0 * pad - banH - 2.0 * gap) / 2.0
      artH  = cardH - 58.0

  banner <- do
    t1 <- stampText 14.0 27.0 14.0 (rgba 1.0 1.0 1.0 1.0) "MATHDRAW  |  PURE-VECTOR PARTICLE SYSTEM GALLERY"
    t2 <- stampText 14.0 11.0 8.0  (rgba 0.72 0.79 0.88 1.0) "Zero bitmaps: 3D density stippling, dynamical advection, fluid streaks, and 3D solid-particle occlusion"
    renderOverlayBox banW banH (rgba 0.065 0.10 0.17 1.0)
      [ fillRectNode 0 0 banW banH (rgba 0.065 0.10 0.17 1.0)
      , fillRectNode 0 0 banW 3.0  (rgba 0.08 0.72 0.65 1.0)
      , t1, t2
      ]

  a1 <- panel01Orbital cardW artH
  a2 <- panel02Lorenz  cardW artH
  a3 <- panel03Fluid   cardW artH
  a4 <- panel04Kepler  cardW artH

  c1 <- cardFrame cardW cardH (rgba 0.15 0.45 0.92 1.0)
          "01  QUANTUM ORBITAL DENSITY CLOUD"
          "Hydrogen 3d(z^2) |psi|^2 via 3D importance-sampled vector stippling"
          "Particles3D concept: depth-sorted stipple density (100% vector)" a1
  c2 <- cardFrame cardW cardH (rgba 0.08 0.72 0.65 1.0)
          "02  DYNAMICAL SYSTEM TRACER SWARM"
          "Lorenz attractor RK4 advection colored by local phase speed ||dx/dt||"
          "Deterministic per-seed trajectories: ideal for MDVA vector animation" a2
  c3 <- cardFrame cardW cardH (rgba 0.90 0.36 0.16 1.0)
          "03  FLUID VORTEX ADVECTION STREAKS"
          "Potential flow + Magnus circulation around a solid cylinder obstacle"
          "Streaklines reveal stagnation points & shear far better than arrow grids" a3
  c4 <- cardFrame cardW cardH (rgba 0.95 0.68 0.16 1.0)
          "04  3D SOLID + PARTICLE OCCLUSION"
          "Keplerian accretion ring with Cassini gap & translucent sphere depth sorting"
          "Why Core needs native Particles3D: true 3D occlusion without sphere meshes" a4

  let row1 = hstackSep gap [c1, c2]
      row2 = hstackSep gap [c3, c4]
      body = vstackSep gap [banner, row1, row2]
  pure (vstack [C.strutY pad, hstack [C.strutX pad, body, C.strutX pad], C.strutY pad])
