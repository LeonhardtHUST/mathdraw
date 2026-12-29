-- 3D Hyperbolic Paraboloid Saddle in a 27-Node Cube Lattice (Pure Vector 3D):
--   * Parametric saddle surface z = y^2 - x^2 with exact Dual normals
--   * Swept 3D tubular rim along all four parabolic boundary curves
--   * 3x3x3 cube lattice with glossy orange node spheres, wireframe web, and numeric labels
module SaddleLattice3D
  ( figure
  ) where

import qualified MathDraw.Core as C
import MathDraw.Lab

-- ============================================================================
-- Lattice Coordinates, Labels & Wireframe Connectivity
-- ============================================================================

type NodeSpec = (String, C.Pt3, C.Pt2)

-- Visible labeled lattice nodes in [-1, 1]^3 with camera at (4.35, -3.15, 0.42).
-- Second tuple is screen-space label offset in pt (dx, dy).
labeledNodes :: [NodeSpec]
labeledNodes =
  [ ("0",  ( 0.0,  0.0,  0.0), (  4.0,   7.0))
  -- Top face (z = +1)
  , ("18", (-1.0, -1.0,  1.0), (  0.0,  10.0))
  , ("20", ( 0.0, -1.0,  1.0), (  0.0,  11.0))
  , ("17", ( 1.0, -1.0,  1.0), ( 11.0,   2.0))
  , ("24", (-1.0,  0.0,  1.0), (  7.0,   1.0))
  , ("7",  ( 0.0,  0.0,  1.0), (  8.0,   2.0))
  , ("23", ( 1.0,  0.0,  1.0), (  2.0,  11.0))
  , ("2",  (-1.0,  1.0,  1.0), (  7.0,   3.0))
  , ("6",  ( 0.0,  1.0,  1.0), (  8.0,   3.0))
  , ("5",  ( 1.0,  1.0,  1.0), (  0.0,  10.0))
  -- Bottom face (z = -1)
  , ("16", (-1.0, -1.0, -1.0), (  2.0, -12.0))
  , ("14", ( 0.0, -1.0, -1.0), (-11.0,  -4.0))
  , ("15", ( 1.0, -1.0, -1.0), ( 11.0,  -3.0))
  , ("26", (-1.0,  0.0, -1.0), (  8.0,  -2.0))
  , ("11", ( 0.0,  0.0, -1.0), (  9.0,  -2.0))
  , ("22", ( 1.0,  0.0, -1.0), ( 11.0,  -5.0))
  , ("10", ( 1.0,  1.0, -1.0), (  0.0, -12.0))
  -- Middle layer face centers (z = 0) and interior markers
  , ("13", ( 0.0, -1.0,  0.0), (-14.0,  -2.0))
  , ("12", ( 1.0,  0.0,  0.0), ( 12.0,  -2.0))
  , ("3",  ( 0.0,  1.0,  0.0), (  8.0,  -5.0))
  , ("19", (-1.0,  0.0,  0.25), ( 8.0,   0.0))
  , ("25", (-0.5, -0.5, -0.5), (  8.0,  -1.0))
  ]

-- Outer cube edges, face cross/diagonal webs, and internal radial edges from origin.
wireframeEdges :: [(C.Pt3, C.Pt3)]
wireframeEdges =
  let corners = [(x, y, z) | x <- [-1, 1], y <- [-1, 1], z <- [-1, 1]]
      cubeEdges =
        [ ((-1, y, z), ( 1, y, z)) | y <- [-1, 1], z <- [-1, 1] ] ++
        [ (( x,-1, z), ( x, 1, z)) | x <- [-1, 1], z <- [-1, 1] ] ++
        [ (( x, y,-1), ( x, y, 1)) | x <- [-1, 1], y <- [-1, 1] ]
      faceCrossAndDiag =
        concat [ [ ((-1, 0, z), ( 1, 0, z))
                 , (( 0,-1, z), ( 0, 1, z))
                 , ((-1,-1, z), ( 1, 1, z))
                 , ((-1, 1, z), ( 1,-1, z))
                 ] | z <- [-1, 1] ] ++
        concat [ [ (( 0, y,-1), ( 0, y, 1))
                 , ((-1, y,-1), ( 1, y, 1))
                 , ((-1, y, 1), ( 1, y,-1))
                 ] | y <- [-1, 1] ] ++
        concat [ [ (( x, 0,-1), ( x, 0, 1))
                 , (( x,-1,-1), ( x, 1, 1))
                 , (( x,-1, 1), ( x, 1,-1))
                 ] | x <- [-1, 1] ]
      centerSpokes =
        [ ((0, 0, 0), p) | p <- corners ] ++
        [ ((0, 0, 0), ( s, 0, 0)) | s <- [-1, 1] ] ++
        [ ((0, 0, 0), ( 0, s, 0)) | s <- [-1, 1] ] ++
        [ ((0, 0, 0), ( 0, 0, s)) | s <- [-1, 1] ] ++
        [ ((0, 0, 0), ( 0, y, z)) | y <- [-1, 1], z <- [-1, 1] ] ++
        [ ((0, 0, 0), ( x, 0, z)) | x <- [-1, 1], z <- [-1, 1] ]
  in cubeEdges ++ faceCrossAndDiag ++ centerSpokes

-- ============================================================================
-- 3D Saddle Surface, Tubular Rim & Lattice Scene
-- ============================================================================

saddleSurface :: Shape3D
saddleSurface =
  paramSurfaceDual
    (\u v -> (u, v, v * v - u * u))
    (-1.0, 1.0)
    (-1.0, 1.0)
    (36, 36)
    (False, False)

rimTube :: (Double -> C.Pt3) -> Shape3D
rimTube fn = sweep (circleProfile 0.036 12) (curve3d fn (-1.0, 1.0) 36)

seg3d :: C.StrokeStyle -> (C.Pt3, C.Pt3) -> Item3D
seg3d st (a, b) = line3d st (C.Curve3D [a, b] [])

figure :: Figure
figure = do
  let cam = cameraFrom (4.35, -3.15, 0.42) (0.0, 0.0, 0.0) 34.0
      lit = C.LightingSpec (0.48, -0.52, 0.70) 0.42 0.68
      rnd = C.RenderSpec C.HiddenLine C.OpaqueOnly (Just paperWhite) Nothing
      view = C.ViewSpec cam lit rnd Nothing
      vp = C.Viewport 340.0 320.0

      saddleMat  = glossyMaterial (rgba 0.34 0.64 0.99 1.0)
      rimMat     = matteMaterial  (rgba 0.78 0.79 0.81 1.0)
      nodeMat    = glossyMaterial (rgba 0.95 0.54 0.14 1.0)
      wireStroke = strokeOf (rgba 0.08 0.09 0.11 0.92) 0.58
      noOutline  = silhouetteOutline 0.0
      rimOutline = silhouetteOutline 0.45

      rims =
        [ rimTube (\t -> ( t,  1.0, 1.0 - t * t))
        , rimTube (\t -> ( t, -1.0, 1.0 - t * t))
        , rimTube (\t -> ( 1.0,  t, t * t - 1.0))
        , rimTube (\t -> (-1.0,  t, t * t - 1.0))
        ]
      rimCaps =
        [ solid rimMat noOutline (sphereAt (x, y, 0.0) 0.037 10 8)
        | x <- [-1.0, 1.0], y <- [-1.0, 1.0]
        ]
      sphereItems =
        [ solid nodeMat noOutline (sphereAt pos 0.068 14 10)
        | (_, pos, _) <- labeledNodes
        ]
      wireItems = map (seg3d wireStroke) wireframeEdges
      lblItems  =
        [ label3d pos off (rgba 0.05 0.05 0.06 1.0) ("\\textsf{" ++ tag ++ "}")
        | (tag, pos, off) <- labeledNodes
        ]
      items =
        solid saddleMat noOutline saddleSurface
        : map (solid rimMat rimOutline) rims
        ++ rimCaps ++ sphereItems ++ wireItems ++ lblItems

  render3d view vp (scene3d items)
