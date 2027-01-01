-- Parametric surfaces with exact Dual normals, tangent planes, implicit cutters, and camera framing.
module MathDraw.Lab.Surfaces
  ( paramSurfaceDual
  , surfacePointNormal
  , CheckedDual, DifferentialError (..), FrameError (..)
  , checkedConstant, checkedDerivative, surfacePointNormalChecked
  , tangentPlanePatch
  , implicitCutter
  , fitOrthoCamera
  , Field3D, field3FromBytes, field3Bytes, field3Spec
  , sampleField3D
  , blendField3D
  , smin
  ) where

import Data.Bits (shiftL, (.|.))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as BSB
import qualified Data.ByteString.Lazy as BL
import Data.List (foldl')
import Data.Word (Word64)
import GHC.Float (castWord64ToDouble)
import GHC.Stack (HasCallStack)
import qualified MathDraw.Core as C
import MathDraw.Core.Dual (Dual)
import MathDraw.Lab.Base (labError)
import MathDraw.Lab.Internal.Numeric (checkedSize, finite, validSpan)
import MathDraw.Lab.Geometry (Shape3D, shapeFromDraw)
import MathDraw.Lab.Internal.Diagnostic
import MathDraw.Lab.Internal.Mat4
import MathDraw.Lab.Internal.CheckedDual
import MathDraw.Lab.Internal.SurfaceFrame (FrameError (..), legacyPartials, regularFrame, unitDirection)

isFinite3 :: C.Pt3 -> Bool
isFinite3 (x, y, z) = not (isNaN x || isInfinite x || isNaN y || isInfinite y || isNaN z || isInfinite z)

-- Compatibility display helper: prefer the checked API for mathematical normals.
surfacePointNormal
  :: (Dual -> Dual -> (Dual, Dual, Dual))
  -> Double
  -> Double
  -> (C.Pt3, C.Vec3)
surfacePointNormal f u v =
  let (p,n) = displaySurfaceSample f u v
  in (p,normalize3 n)

-- The grid renderer historically accepted rank loss (e.g. polar seams).
-- Keep a raw cross there; only replace a resolved regular normal by its unit
-- vector. Never use this fallback in a checked tangent frame.
displaySurfaceSample :: (Dual -> Dual -> (Dual,Dual,Dual)) -> Double -> Double -> (C.Pt3,C.Vec3)
displaySurfaceSample f u v =
  let (p,ru,rv) = legacyPartials f u v
  in case regularFrame p ru rv of
       Right (_,_,n) -> (p,n)
       Left _ -> (p,cross3 ru rv)

-- Build a parametric surface mesh with exact Dual normals.
paramSurfaceDual
  :: HasCallStack
  => (Dual -> Dual -> (Dual, Dual, Dual))
  -> (Double, Double)
  -> (Double, Double)
  -> (Int, Int)
  -> (Bool, Bool)
  -> Shape3D
paramSurfaceDual f (u0, u1) (v0, v1) (uSegs, vSegs) (uPer, vPer) = shapeFromDraw $ do
  if uSegs < 2 || vSegs < 2 || u0 >= u1 || v0 >= v1
    then failDiag (LabDiagnostic "LAB_INVALID_SURFACE" "paramSurfaceDual"
           "Surface requires uSegs >= 2, vSegs >= 2, u0 < u1, and v0 < v1"
           "provide valid domain bounds and grid counts"
           (captureOrigin "paramSurfaceDual"))
    else do
      let us = [u0 + (u1 - u0) * fromIntegral i / fromIntegral uSegs | i <- [0 .. uSegs]]
          vs = [v0 + (v1 - v0) * fromIntegral j / fromIntegral vSegs | j <- [0 .. vSegs]]
          samples = [displaySurfaceSample f u v | v <- vs, u <- us]
          pts = map fst samples
          nrms = map snd samples
      if not (all isFinite3 pts && all isFinite3 nrms)
        then failDiag (LabDiagnostic "LAB_NONFINITE_SURFACE" "paramSurfaceDual"
               "Parametric surface produced non-finite points or normals"
               "check surface domain for singularities or division by zero"
               (captureOrigin "paramSurfaceDual"))
        else C.meshParamSurface C.ParamGridSpec
               { C.paramUCount    = uSegs + 1
               , C.paramVCount    = vSegs + 1
               , C.paramURange    = (u0, u1)
               , C.paramVRange    = (v0, v1)
               , C.paramPoints    = pts
               , C.paramNormals   = nrms
               , C.paramUPeriodic = uPer
               , C.paramVPeriodic = vPer
               }

-- Build a square planar patch centered at p0 with normal nVec and half-width halfSize.
tangentPlanePatch :: HasCallStack => C.Pt3 -> C.Vec3 -> Double -> Shape3D
tangentPlanePatch p0 nVec halfSize = shapeFromDraw $ do
  case unitDirection nVec of
    Right n | isFinite3 p0 && finite halfSize && halfSize > 0 -> do
      let ref = if abs (dot3 n (0,0,1)) < 0.9 then (0,0,1) else (0,1,0)
          e1 = normalize3 (cross3 ref n)
          e2 = cross3 n e1
          mk s1 s2 = add3 p0 (add3 (scaleVec3 (s1 * halfSize) e1) (scaleVec3 (s2 * halfSize) e2))
          verts = [mk (-1) (-1), mk 1 (-1), mk 1 1, mk (-1) 1]
      C.meshPolyhedron verts [[0, 1, 2, 3]]
    _ -> failDiag (LabDiagnostic "LAB_INVALID_TANGENT_PLANE" "tangentPlanePatch"
           "Tangent plane requires finite point, non-zero normal, and positive finite halfSize"
           "supply a valid surface point and normal vector"
           (captureOrigin "tangentPlanePatch"))


-- Half-space implicit cutter: negative = { f(x,y,z) <= level }, positive = { f(x,y,z) >= level }.
-- Strictly for splitting existing solids via Core.ImplicitCutter (not a standalone isosurface mesher).
implicitCutter :: String -> Double -> Maybe Double -> C.Cutter
implicitCutter eqExpr level mCellSize =
  C.ImplicitCutter (C.ImplicitEq eqExpr) (C.ImplicitCutSpec mCellSize level (Just 1.0e-4))

-- Use the same view basis as Core. Orthographic projection reports its
-- signed depth range even for geometry behind the eye.
cameraBasis :: C.CameraSpec -> (C.Vec3,C.Vec3,C.Vec3)
cameraBasis cam =
  let forward = normalize3 (sub3 (C.camTarget cam) (C.camEye cam))
      safeUpCosMax = 0.995
      up = if abs (dot3 forward (0,0,1)) > safeUpCosMax then (0,1,0) else (0,0,1)
      right = normalize3 (cross3 forward up)
  in (right,cross3 right forward,forward)

combineMeasure :: C.SceneMeasure -> C.SceneMeasure -> C.SceneMeasure
combineMeasure a b =
  let combine f (x,y) (u,v) = (f x u,f y v)
      (a0,a1) = C.smDepthRange a
      (b0,b1) = C.smDepthRange b
  in C.SceneMeasure (combine min (C.smInkMin a) (C.smInkMin b))
                    (combine max (C.smInkMax a) (C.smInkMax b))
                    (min a0 b0,max a1 b1) (C.smBehindCamera a || C.smBehindCamera b)

fitOrthoCamera :: Double -> C.Viewport -> C.CameraSpec -> [C.Scene3D] -> C.Draw C.CameraSpec
fitOrthoCamera margin vp@(C.Viewport w h) initial scenes
  | not (all finite [w,h,margin,startHeight]) || startHeight <= 0 || margin < 0 || min width height <= 0 =
      labError "LAB_CAMERA" "Invalid orthographic viewport, height or margin"
  | otherwise = fit 0 (initial {C.camOrthoHalfHeight = Just startHeight}) startHeight
  where
    width = w-2*margin
    height = h-2*margin
    startHeight = maybe 1 id (C.camOrthoHalfHeight initial)
    fit iteration cam hh = do
      measures <- mapM (C.measureScene cam vp) scenes
      case [m | Just m <- measures] of
        [] -> pure cam
        (m:rest) -> adjust iteration cam hh (foldl' combineMeasure m rest)
    adjust iteration cam hh m
      | behind || not centered || not inside || undersized =
          if iteration >= (16 :: Int)
            then labError "LAB_CAMERA" "No centered orthographic fit within the requested margins"
            else fit (iteration+1) next nextHeight
      | otherwise = pure cam
      where
        (x0,y0) = C.smInkMin m
        (x1,y1) = C.smInkMax m
        (z0,z1) = C.smDepthRange m
        (right,up,forward) = cameraBasis cam
        behind = C.smBehindCamera m || z0 <= 0
        retreat = if behind then max 1 (z1-z0) - z0 else 0
        dx = (x0+x1-w)/2
        dy = (y0+y1-h)/2
        centered = max (abs dx) (abs dy) < 0.01
        inside = minimum [x0,y0,w-x1,h-y1] >= margin-1.0e-6
        ratio = max ((x1-x0)/width) ((y1-y0)/height)
        undersized = iteration == 0 && ratio > 0 && ratio < 0.999
        nextHeight = if ratio > 0 then hh * ratio else hh
        shift = scaleVec3 (2*hh/h) (add3 (scaleVec3 dx right) (scaleVec3 dy up))
        next = cam { C.camTarget = add3 (C.camTarget cam) shift
                   , C.camEye = sub3 (add3 (C.camEye cam) shift) (scaleVec3 retreat forward)
                   , C.camOrthoHalfHeight = Just nextHeight
                   , C.camNear = Nothing, C.camFar = Nothing }

-- Polynomial smooth minimum (Inigo Quilez) for C1-smooth CSG blending of signed distance fields.
smin :: Double -> Double -> Double -> Double
smin k a b
  | k <= 0.0  = min a b
  | otherwise =
      let h = max 0.0 (k - abs (a - b)) / k
      in min a b - h * h * k * 0.25

-- A buffer carries the precise lattice on which it was sampled.
data Field3D = Field3D C.Field3Spec BS.ByteString

field3Spec :: Field3D -> C.Field3Spec
field3Spec (Field3D spec _) = spec

field3Bytes :: Field3D -> BS.ByteString
field3Bytes (Field3D _ bytes) = bytes

fieldCount :: C.Field3Spec -> Either String Int
fieldCount (C.Field3Spec nx ny nz (x0,y0,z0) (x1,y1,z1))
  | validSpan x0 x1 && validSpan y0 y1 && validSpan z0 z1 =
      checkedSize (128*1024*1024) 8 [nx,ny,nz]
  | otherwise = Left "Invalid scalar field extent"

field3FromBytes :: C.Field3Spec -> BS.ByteString -> Either String Field3D
field3FromBytes spec bytes = do
  n <- fieldCount spec
  if BS.length bytes /= n*8 then Left "Field byte count does not match the lattice"
  else if all (finite . readDoubleLEAt bytes . (*8)) [0..n-1]
    then Right (Field3D spec bytes)
    else Left "Non-finite scalar field sample"

sampleField3D :: C.Field3Spec -> (C.Pt3 -> Double) -> Either String Field3D
sampleField3D spec@(C.Field3Spec nx ny nz (x0,y0,z0) (x1,y1,z1)) f = do
  _ <- fieldCount spec
  let axis l h n = [l + (h-l)*(fromIntegral i/fromIntegral (n-1)) | i <- [0..n-1]]
      samples = [f (x,y,z) | z <- axis z0 z1 nz, y <- axis y0 y1 ny, x <- axis x0 x1 nx]
  field3FromBytes spec (encodeSamples samples)

encodeSamples :: [Double] -> BS.ByteString
encodeSamples = BL.toStrict . BSB.toLazyByteString . foldMap BSB.doubleLE

readDoubleLEAt :: BS.ByteString -> Int -> Double
readDoubleLEAt bs i =
  let b k = fromIntegral (BS.index bs (i + k)) :: Word64
      w = b 0
        .|. (b 1 `shiftL` 8)
        .|. (b 2 `shiftL` 16)
        .|. (b 3 `shiftL` 24)
        .|. (b 4 `shiftL` 32)
        .|. (b 5 `shiftL` 40)
        .|. (b 6 `shiftL` 48)
        .|. (b 7 `shiftL` 56)
  in castWord64ToDouble w

blendField3D :: (Double -> Double -> Double) -> Field3D -> Field3D -> Either String Field3D
blendField3D combine (Field3D spec a) (Field3D other b)
  | spec /= other = Left "Scalar fields require identical dimensions and bounds"
  | otherwise = field3FromBytes spec (encodeSamples samples)
  where
    samples = [combine (readDoubleLEAt a offset) (readDoubleLEAt b offset)
              | offset <- [0,8..BS.length a - 8]]
