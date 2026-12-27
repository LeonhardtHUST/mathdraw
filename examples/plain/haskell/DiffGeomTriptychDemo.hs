-- DiffGeomTriptychDemo.hs
-- Differential Geometry Triptych in a single pure-vector PDF (MathDraw.Plain):
--   Panel 1: Costa's Minimal Surface (exact Weierstrass-Enneper theta parameterization,
--            genus 1, 3 embedded ends clipped cleanly to a cylinder, two-sided copper/teal
--            shading + 3D parametric (u, v) isocurves)
--   Panel 2: Hopf Fibration (S^1 -> S^3 -> S^2 stereographic projection of 4 nested
--            Villarceau tori with front cutaway window and spectral rainbow fibers)
--   Panel 3: Boy's Surface (Bryant-Kusner 1987 immersion of RP^2 into R^3 with 3-fold
--            symmetry, self-intersection & triple point, iridescent pastel normal shading
--            + 3D parametric (r, theta) gridlines on obsidian-navy background)
module Main (main, renderPreview) where

import Data.Array (listArray, (!))
import Data.Complex (Complex (..), imagPart, magnitude, realPart)
import Data.List (foldl', sortOn)
import DemoMesh
import DemoText
import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

--------------------------------------------------------------------------------
-- 1. Shared Layout, Font & Math Utilities
--------------------------------------------------------------------------------

panelW, panelH :: Double
panelW = 300.0
panelH = 340.0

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

buildPanelOverlay :: Fonts -> Bool -> String -> String -> String -> Draw Overlay2DLayer
buildPanelOverlay fonts isDark enTitle cnTitle mathSub = do
  let inkTitle = if isDark then rgb 0.94 0.95 0.98 else rgb 0.10 0.14 0.22
      inkSub   = if isDark then rgba 0.72 0.78 0.88 0.88 else rgba 0.34 0.40 0.50 0.90
      inkFrame = if isDark then rgba 0.52 0.62 0.82 0.36 else rgba 0.68 0.73 0.80 0.72
      stFrame  = strokeSolid inkFrame 0.70
      border   = pathItem
        [ MoveTo (8.0, 8.0), LineTo (panelW - 8.0, 8.0)
        , LineTo (panelW - 8.0, panelH - 8.0), LineTo (8.0, panelH - 8.0), ClosePath ]
        Nothing (Just stFrame)

  tEn <- stampSpec (specLatn fonts 11.2) 18.0 (panelH - 27.0) inkTitle enTitle
  tCn <- stampSpec (specHan fonts 8.4) 18.0 (panelH - 40.5) inkSub   cnTitle
  tFt <- stampSpec (specLatn fonts 7.0) 18.0 16.0 inkSub   mathSub
  pure (overlayFromNodes [OverlayPath border, tEn, tCn, tFt])

-- Local tangent frame orthogonal to a unit vector
tangentFrame :: Vec3 -> (Vec3, Vec3)
tangentFrame n =
  let ref = if abs (let (_, _, z) = n in z) < 0.85 then (0.0, 0.0, 1.0) else (1.0, 0.0, 0.0)
      u   = vUnit (vCross ref n)
      v   = vUnit (vCross n u)
  in (u, v)

--------------------------------------------------------------------------------
-- 2. Panel 1: Costa's Minimal Surface (Exact Weierstrass-Enneper Parameterization)
--------------------------------------------------------------------------------

-- Jacobi theta_1(pi*z, q = exp(-pi)) and 1st/2nd derivatives w.r.t. u = pi*z
-- 6 terms give full IEEE-754 double precision on the square lattice Z + iZ.
theta1D :: Complex Double -> (Complex Double, Complex Double, Complex Double)
theta1D z =
  let q = exp (-pi)
      u = (pi :+ 0.0) * z
      step (t, dt, d2) n =
        let k   = fromIntegral (2 * n + 1) :: Double
            sgn = if even n then 1.0 else -1.0
            nd  = fromIntegral n + 0.5
            c   = (2.0 * sgn * (q ** (nd * nd))) :+ 0.0
            ku  = (k :+ 0.0) * u
            s   = sin ku
            co  = cos ku
            kC  = k :+ 0.0
            k2C = (k * k) :+ 0.0
        in (t + c * s, dt + c * kC * co, d2 - c * k2C * s)
  in foldl' step (0.0 :+ 0.0, 0.0 :+ 0.0, 0.0 :+ 0.0) [0 .. 5 :: Int]

weierstrassZeta :: Complex Double -> Complex Double
weierstrassZeta z =
  let (t, dt, _) = theta1D z
      piC = pi :+ 0.0
  in piC * z + piC * (dt / t)

weierstrassP :: Complex Double -> Complex Double
weierstrassP z =
  let (t, dt, d2) = theta1D z
      piC = pi :+ 0.0
  in -piC - (piC * piC) * (d2 * t - dt * dt) / (t * t)

costaE1 :: Double
costaE1 = realPart (weierstrassP (0.5 :+ 0.0))

-- Exact conformal minimal immersion of the punctured square torus
costaEval :: Double -> Double -> Maybe Pt3
costaEval u v =
  let -- Stay clear of the 3 poles at (0,0), (0.5,0), (0,0.5) mod 1
      distTor a b =
        let da = abs (a - b)
        in min da (1.0 - da)
      nearPole pu pv =
        let du = distTor u pu
            dv = distTor v pv
        in du * du + dv * dv < 0.00028
  in if nearPole 0.0 0.0 || nearPole 0.5 0.0 || nearPole 0.0 0.5
       then Nothing
       else
         let z  = u :+ v
             z0 = weierstrassZeta z
             z1 = weierstrassZeta (z - (0.5 :+ 0.0))
             z2 = weierstrassZeta (z - (0.0 :+ 0.5))
             w  = weierstrassP z
             e1C = costaE1 :+ 0.0
             c   = (pi / (2.0 * costaE1)) :+ 0.0
             piC = pi :+ 0.0
             x   = 0.5 * realPart (-z0 + piC * z + c * (z1 - z2))
             y   = 0.5 * imagPart ( z0 + piC * z + c * (z1 - z2))
             rat = magnitude ((w - e1C) / (w + e1C))
             zz  = 0.25 * sqrt (2.0 * pi) * log (max 1.0e-12 rat)
         in if isNaN x || isNaN y || isNaN zz || isInfinite x || isInfinite y || isInfinite zz
              then Nothing
              else Just (x, y, zz)

-- Preserve the chart coordinates when clipping a triangle. An isocurve
-- on the displayed mesh is a section of these same affine triangles.
data ChartVertex = ChartVertex { chartU :: Double, chartV :: Double, position3 :: Pt3 }

type Level = ChartVertex -> Double

sides :: [a] -> [(a, a)]
sides [] = []
sides ps@(a : rest) = zip ps (rest ++ [a])

-- Always interpolate from the negative end. Neighbours traversing their
-- common edge in opposite directions then produce exactly the same vertex.
cutAt :: Level -> ChartVertex -> ChartVertex -> ChartVertex
cutAt g a b =
  let t = g a / (g a - g b)
      interp f = lerp (f a) (f b) t
      p = vAdd (position3 a) (vScale t (vSub (position3 b) (position3 a)))
  in ChartVertex (interp chartU) (interp chartV) p

clipFace :: Level -> [ChartVertex] -> [ChartVertex]
clipFace g = concatMap clip . sides
  where
    clip (a,b)
      | g a < 0 && g b > 0 = [cutAt g a b]
      | g a > 0 && g b < 0 = [cutAt g b a, b]
      | g b <= 0 = [b]
      | otherwise = []

section :: [ [ChartVertex] ] -> Level -> Level -> Double -> [[Pt3]]
section patches axis along level = chains (sortOn (along . fst) segments)
  where
    g v = axis v - level
    crossAt (a,b)
      | g a < 0 && g b >= 0 = [cutAt g a b]
      | g b < 0 && g a >= 0 = [cutAt g b a]
      | otherwise = []
    segments = [ (a,b) | face <- patches
                       , [a,b] <- [sortOn along (concatMap crossAt (sides face))]
                       , along a < along b ]
    chains [] = []
    chains ((a,b) : rest) = join [position3 b, position3 a] rest
    join ps@(p : _) ((a,b) : rest)
      | p == position3 a = join (position3 b : ps) rest
    join ps rest = reverse ps : chains rest

buildCostaPanel :: Fonts -> Draw Box2D
buildCostaPanel fonts = do
  let n = 96 :: Int
      -- Offset the torus grid by half a step to miss the poles. Wrap
      -- positions only, keeping local chart coordinates across the seam.
      at i = (fromIntegral i + 0.5) / fromIntegral n
      points = listArray ((0,0), (n-1,n-1))
        [costaEval (at i) (at j) | i <- [0 .. n-1], j <- [0 .. n-1]]
      vertex i j = ChartVertex (at i) (at j) <$> points ! (i `mod` n, j `mod` n)
      radial (ChartVertex _ _ (x,y,_)) = sqrt (x*x + y*y) - 2.40
      height (ChartVertex _ _ (_,_,z)) = z
      trim = clipFace (\v -> height v - 1.75) . clipFace (\v -> -1.75 - height v) . clipFace radial
      regular (a,b) = vNorm (vSub (position3 a) (position3 b)) < 0.85
      patches =
        [ poly | i <- [0 .. n-1], j <- [0 .. n-1]
               , Just a <- [vertex i j], Just c <- [vertex (i+1) (j+1)]
               , Just b <- [vertex (i+1) j], Just d <- [vertex i (j+1)]
               , tri <- [[a,b,c], [a,c,d]], all regular (sides tri)
               , let poly = trim tri, length poly >= 3 ]
      triangles = [ [p,q,r] | a : bs <- patches, let p = position3 a
                            , (q,r) <- zip (map position3 bs) (drop 1 (map position3 bs)) ]
      faces = [ [3*k, 3*k+1, 3*k+2] | k <- [0 .. length triangles - 1] ]
  costaMesh <- meshPolyhedron (concat triangles) faces

  let levels = [(fromIntegral k + 0.5) / 16 | k <- [0 .. 15 :: Int]]
      grid = [pts | (axis, along) <- [(chartU,chartV), (chartV,chartU)]
                  , level <- levels, pts <- section patches axis along level]
      gridStroke = strokeSolid (rgba 0.14 0.12 0.10 0.52) 0.34
      gridNodes = mconcat [curveNode (Curve3D pts []) gridStroke Nothing | pts <- grid]

  overlay <- buildPanelOverlay fonts False
    "COSTA MINIMAL SURFACE"
    "Costa 极小曲面  (g = 1, 3 嵌入端)"
    "WEIERSTRASS-ENNEPER  |  TWO-SIDED COPPER / TEAL"

  let mat = defaultMaterial
        { matBaseColor      = rgb 0.84 0.54 0.24          -- Warm bronze-copper front
        , matBackColor      = Just (rgb 0.16 0.58 0.62)   -- Luminous emerald-teal back
        , matSpecular       = 0.32
        , matShininess      = 36.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      cam = defaultCamera
        { camEye    = (7.8, -9.2, 3.65)
        , camTarget = (0.0, 0.0, -0.04)
        , camFovDeg = 35.0
        }
      lit = LightingSpec (-0.45, -0.58, 0.68) 0.44 0.56
      ren = defaultRender { bgColor = Just (rgb 0.978 0.975 0.968) }
      tun = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      vw  = defaultView
        { viewCamera   = cam
        , viewLighting = lit
        , viewRender   = ren
        , viewTuning   = Just tun
        }
      scene = mconcat
        [ meshNode costaMesh mat noSilhouette
        , gridNodes
        , overlayNode overlay
        ]
  renderScene vw (Viewport panelW panelH) scene

--------------------------------------------------------------------------------
-- 3. Panel 2: Hopf Fibration (Stereographic Projection S^1 -> S^3 -> S^2)
--------------------------------------------------------------------------------

-- Smooth 5-stop rainbow spectrum
rainbowRgb :: Double -> (Double, Double, Double)
rainbowRgb t0 =
  let t  = t0 - fromIntegral (floor t0 :: Int)
      c0 = (0.28, 0.34, 0.96)  -- Cobalt-indigo
      c1 = (0.14, 0.74, 0.92)  -- Azure-cyan
      c2 = (0.22, 0.84, 0.44)  -- Emerald-mint
      c3 = (0.98, 0.74, 0.18)  -- Luminous amber
      c4 = (0.92, 0.24, 0.56)  -- Vibrant magenta-rose
  in if t < 0.20 then lerpRgb c0 c1 (t / 0.20)
     else if t < 0.40 then lerpRgb c1 c2 ((t - 0.20) / 0.20)
     else if t < 0.60 then lerpRgb c2 c3 ((t - 0.40) / 0.20)
     else if t < 0.80 then lerpRgb c3 c4 ((t - 0.60) / 0.20)
     else lerpRgb c4 c0 ((t - 0.80) / 0.20)

-- Stereographic projection of the Hopf fiber over base point (eta, phi) on S^2
hopfPoint :: Double -> Double -> Double -> Pt3
hopfPoint eta phi t =
  let ce = cos (0.5 * eta)
      se = sin (0.5 * eta)
      a  = t + 0.5 * phi
      b  = t - 0.5 * phi
      x1 = ce * cos a
      x2 = ce * sin a
      x3 = se * cos b
      x4 = se * sin b
      denom = max 0.16 (1.0 - x4)
  in (x1 / denom, x2 / denom, x3 / denom)

-- Build a closed circular tube along a Hopf fiber with baked spectral shading
addClosedTube :: [Pt3] -> Double -> Int -> (Double, Double, Double) -> Pt3 -> MeshChunk -> MeshChunk
addClosedTube pts rad nRing baseCol eyePos (MeshChunk vss css fss baseIx) =
  let nPts = length pts
      pAt i = pts !! (i `mod` nPts)
      tangs = [ vUnit (vSub (pAt (i + 1)) (pAt (i - 1))) | i <- [0 .. nPts - 1] ]
      initF t0 = let (u, v) = tangentFrame t0 in (t0, u, v)
      stepF (_, uPrev, _) t1 =
        let uProj = vSub uPrev (vScale (vDot uPrev t1) t1)
            uLen  = vNorm uProj
            u1    = if uLen > 1.0e-6 then vScale (1.0 / uLen) uProj else fst (tangentFrame t1)
            v1    = vUnit (vCross t1 u1)
        in (t1, u1, v1)
      frames = case tangs of
        []      -> []
        t0 : ts -> scanl stepF (initF t0) ts

      -- Shade each tube vertex with glossy spectral highlight
      lKey  = vUnit (-0.42, -0.58, 0.70)
      lFill = vUnit ( 0.65, -0.30, -0.35)
      shade p n =
        let v     = vUnit (vSub eyePos p)
            hVec  = vUnit (vAdd lKey v)
            ndK   = max 0.0 (vDot n lKey)
            ndF   = max 0.0 (vDot n lFill)
            spec  = 0.36 * (max 0.0 (vDot n hVec) ** 22.0)
            lit   = 0.30 + 0.66 * (ndK ** 0.82) + 0.22 * ndF
            (r, g, b) = baseCol
        in (clamp01 (r * lit + spec), clamp01 (g * lit + spec), clamp01 (b * lit + spec))

      angs = [ 2.0 * pi * fromIntegral j / fromIntegral nRing | j <- [0 .. nRing - 1] ]
      allV = concat
        [ [ let nDir = vUnit (vAdd (vScale (cos a) u) (vScale (sin a) v))
                pos  = vAdd p (vScale rad nDir)
            in (pos, shade pos nDir)
          | a <- angs ]
        | (p, (_, u, v)) <- zip pts frames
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
  in MeshChunk (map fst allV : vss) (map snd allV : css) (fs : fss) (baseIx + length allV)

buildHopfPanel :: Fonts -> Draw Box2D
buildHopfPanel fonts = do
  let eyePos = (0.45, -7.1, 2.75)
      -- 4 nested Villarceau tori with front cutaway sector exposing the nested rainbow shells
      tori :: [(Double, Int, Double, Double, Double)]
      tori =
        [ (0.32, 20, 0.066, 0.78, 0.86)  -- Innermost magenta-amber core torus
        , (0.60, 26, 0.060, 0.48, 0.78)  -- Second emerald-gold torus
        , (0.88, 30, 0.054, 0.22, 0.72)  -- Third cyan-emerald torus
        , (1.18, 34, 0.048, 0.96, 0.66)  -- Outermost cobalt-violet shell torus
        ]
      nSeg = 46 :: Int
      nRing = 7 :: Int

      addTorus acc (eta, nFib, rad, hueOff, arcFrac) =
        foldl' (\a k ->
          let u   = fromIntegral k / fromIntegral nFib
              phi = -0.15 * pi + arcFrac * 2.0 * pi * u
              pts = [ hopfPoint eta phi (2.0 * pi * fromIntegral s / fromIntegral nSeg)
                    | s <- [0 .. nSeg - 1] ]
              col = rainbowRgb (hueOff + 0.55 * u)
          in addClosedTube pts rad nRing col eyePos a
        ) acc [0 .. nFib - 1]

      meshAcc = foldl' addTorus emptyChunk tori

  hopfMesh <- finalizeChunk meshAcc

  overlay <- buildPanelOverlay fonts False
    "HOPF FIBRATION"
    "Hopf 纤维化  (S^1 -> S^3 -> S^2)"
    "STEREOGRAPHIC NESTED VILLARCEAU TORI  |  110 LINKED FIBERS"

  let mat = defaultMaterial
        { matBaseColor      = rgb 1.0 1.0 1.0
        , matBackColor      = Nothing
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      cam = defaultCamera
        { camEye    = eyePos
        , camTarget = (0.0, 0.0, -0.15)
        , camFovDeg = 37.0
        }
      lit = LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = defaultRender { bgColor = Just (rgb 0.968 0.974 0.988) }
      tun = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      vw  = defaultView
        { viewCamera   = cam
        , viewLighting = lit
        , viewRender   = ren
        , viewTuning   = Just tun
        }
      scene = mconcat
        [ meshNode hopfMesh mat noSilhouette
        , overlayNode overlay
        ]
  renderScene vw (Viewport panelW panelH) scene

--------------------------------------------------------------------------------
-- 4. Panel 3: Boy's Surface (Bryant-Kusner 1987 Immersion of RP^2 into R^3)
--------------------------------------------------------------------------------

boyEval :: Double -> Double -> Pt3
boyEval r th =
  let w  = (r * cos th) :+ (r * sin th)
      w2 = w * w
      w3 = w2 * w
      w4 = w2 * w2
      w6 = w3 * w3
      s5 = sqrt 5.0 :+ 0.0
      denom = w6 + s5 * w3 - (1.0 :+ 0.0)
      g1 = (-1.5) * imagPart (w * ((1.0 :+ 0.0) - w4) / denom)
      g2 = (-1.5) * realPart (w * ((1.0 :+ 0.0) + w4) / denom)
      g3 = imagPart (((1.0 :+ 0.0) + w6) / denom) - 0.5
      n2 = max 1.0e-9 (g1 * g1 + g2 * g2 + g3 * g3)
      -- Center vertically around 0 for balanced framing
  in (g1 / n2, g2 / n2, g3 / n2 + 0.42)

boyNormal :: Double -> Double -> Vec3
boyNormal r th =
  let er = 0.0012
      et = 0.0012
      r0 = max 0.004 (r - er)
      r1 = min 0.999 (r + er)
      pr = vSub (boyEval r1 th) (boyEval r0 th)
      pTh = vSub (boyEval r (th + et)) (boyEval r (th - et))
  in vUnit (vCross pr pTh)

-- Iridescent pastel normal-mapped shader (lavender-blue / seafoam-mint / peach-coral)
shadeBoy :: Pt3 -> Pt3 -> Vec3 -> (Double, Double, Double)
shadeBoy eyePos p n0 =
  let v    = vUnit (vSub eyePos p)
      -- Two-sided normal flip for non-orientable RP^2 immersion!
      n@(nx, ny, nz) = if vDot n0 v >= 0.0 then n0 else vScale (-1.0) n0
      lKey = vUnit (-0.42, -0.58, 0.70)
      lFil = vUnit ( 0.68, -0.25, -0.35)
      hVec = vUnit (vAdd lKey v)

      ndK  = max 0.0 (vDot n lKey)
      ndF  = max 0.0 (vDot n lFil)
      ndv  = max 0.0 (vDot n v)
      spec = 0.28 * (max 0.0 (vDot n hVec) ** 24.0)
      rim  = 0.16 * ((1.0 - ndv) ** 2.2)

      -- Pastel iridescent base driven smoothly by oriented normal
      cA = (0.40, 0.50, 0.98)  -- Vivid periwinkle-indigo
      cB = (0.42, 0.94, 0.86)  -- Luminous seafoam-cyan
      cC = (1.00, 0.66, 0.44)  -- Warm apricot-coral
      cD = (0.96, 0.44, 0.72)  -- Vibrant rose-magenta
      u1 = clamp01 (0.5 + 0.5 * nx)
      u2 = clamp01 (0.5 + 0.5 * nz)
      u3 = clamp01 (0.5 + 0.5 * ny)
      col0 = lerpRgb (lerpRgb cA cB u1) (lerpRgb cC cD u1) (1.0 - u2)
      (ar, ag, ab) = lerpRgb col0 (0.96, 0.94, 0.98) (0.18 * u3)

      lit = 0.34 + 0.62 * (ndK ** 0.80) + 0.24 * ndF
  in ( clamp01 (ar * lit + spec + 0.80 * rim)
     , clamp01 (ag * lit + spec + 0.88 * rim)
     , clamp01 (ab * lit + spec + 1.00 * rim) )

buildBoyPanel :: Fonts -> Draw Box2D
buildBoyPanel fonts = do
  let eyePos = (2.05, -4.45, 2.45)
      nRings = 11 :: Int
      nSpokes = 24 :: Int
      radialSteps = 5
      angularSteps = 4
      nR = (nRings + 1) * radialSteps
      nTh = nSpokes * angularSteps
      -- Subdivide the central annulus and each grid band independently.
      rAt i
        | i < radialSteps = lerp 0.015 0.10 (fromIntegral i / fromIntegral radialSteps)
        | otherwise = lerp 0.10 1.0 (fromIntegral (i - radialSteps) / fromIntegral (nR - radialSteps))
      thAt j = 2.0 * pi * fromIntegral j / fromIntegral nTh

      -- Antipodal points on the boundary of the parameter disk are
      -- identified in RP^2. Generate their position only once.
      idx i j = i * nTh + (j `mod` nTh)
      vertex i j = boyEval (rAt i) (thAt j)
      rim = [vertex nR j | j <- [0 .. nTh `div` 2 - 1]]
      verts = [vertex i j | i <- [0 .. nR - 1], j <- [0 .. nTh - 1]] ++ rim ++ rim
      vertices = listArray (0, (nR + 1) * nTh - 1) verts
      point i j = vertices ! idx i j
      cols = [ shadeBoy eyePos (point i j) (boyNormal (rAt i) (thAt j))
             | i <- [0 .. nR], j <- [0 .. nTh - 1] ]
      faces = concat
        [ [ [idx i j, idx (i + 1) j, idx (i + 1) (j + 1)]
          , [idx i j, idx (i + 1) (j + 1), idx i (j + 1)]
          ]
        | i <- [0 .. nR - 1]
        , j <- [0 .. nTh - 1]
        ]
  boyMesh <- coloredMesh verts cols faces

  -- Every stroke is a chain of edges of the triangles seen by HLR.
  -- The last ring is a single loop, not two coincident strokes.
  let rCurves = [ [point i j | j <- [0 .. nTh]]
                | k <- [1 .. nRings - 1], let i = (k + 1) * radialSteps ]
             ++ [[point nR j | j <- [0 .. nTh `div` 2]]]
      thCurves = [ [point i j | i <- [0 .. nR]]
                 | k <- [0 .. nSpokes - 1], let j = k * angularSteps ]
      gridStroke = strokeSolid (rgba 0.08 0.10 0.16 0.62) 0.36
      gridNodes  = mconcat [ curveNode (Curve3D pts []) gridStroke Nothing | pts <- rCurves ++ thCurves ]

  overlay <- buildPanelOverlay fonts True
    "BOY'S SURFACE"
    "Boy 曲面  (RP^2 沉浸与三重自交点)"
    "BRYANT-KUSNER IMMERSION  |  3-FOLD SYMMETRY"

  let mat = defaultMaterial
        { matBaseColor      = rgb 1.0 1.0 1.0
        , matBackColor      = Nothing
        , matSpecular       = 0.0
        , matShininess      = 1.0
        , matCreaseAngleDeg = 180.0
        , matShading        = Gouraud
        }
      cam = defaultCamera
        { camEye    = eyePos
        , camTarget = (0.0, 0.0, 0.02)
        , camFovDeg = 38.0
        }
      lit = LightingSpec (0.0, 0.0, 1.0) 1.0 0.0
      ren = defaultRender { bgColor = Just (rgb 0.032 0.038 0.062) }
      tun = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      vw  = defaultView
        { viewCamera   = cam
        , viewLighting = lit
        , viewRender   = ren
        , viewTuning   = Just tun
        }
      scene = mconcat
        [ meshNode boyMesh mat noSilhouette
        , gridNodes
        , overlayNode overlay
        ]
  renderScene vw (Viewport panelW panelH) scene

--------------------------------------------------------------------------------
-- 5. Triptych Page Assembly (3 Panels in One Pure-Vector PDF)
--------------------------------------------------------------------------------

buildScene :: Fonts -> Draw Box2D
buildScene fonts = do
  pCosta <- buildCostaPanel fonts
  pHopf  <- buildHopfPanel fonts
  pBoy   <- buildBoyPanel fonts
  pure (grid2D 12.0 12.0 [[pCosta, pHopf, pBoy]])

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  fonts <- loadFonts
  runMathDrawDefault (buildScene fonts >>= pdf "review/diff_geom_triptych.pdf") >>= either (die . show) pure

main :: IO ()
main = renderPreview
