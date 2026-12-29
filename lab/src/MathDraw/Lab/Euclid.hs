-- 2D synthetic Euclidean geometry DSL over MathDraw.Core and FigureTheme.
-- Provides checked triangle centers, line/circle intersections, compass-and-straightedge
-- marks, circle clipping (in/out), and TeX math labels styled via FigureTheme.
module MathDraw.Lab.Euclid
  ( -- * Pure 2D Euclidean Constructions
    dist2
  , midpoint2
  , lerp2
  , unit2
  , perp2
  , projectOntoLine
  , reflectOverLine
  , parallelThrough
  , squareFromEdge
  , ConstructionError (..), CircleHit (..), Geodesic (..), chordEnds
  , interLL
  , interLC
  , interLCNextTo
  , interLCOther
  , invertPoint
  , invertCircle
  , poincareGeodesic
    -- * Triangle Centers & Special Triangles
  , Triangle, centroid
  , circumcenter
  , orthocenter
  , eulerCenter
  , incenter
  , lemoinePoint
  , excenters
  , medialTriangle
  , incentralTriangle
  , symmedianTriangle
  , spiekerCenter
  , ninePointCircle
  , excircle
    -- * Themed 2D Euclidean Drawing Canvas
  , LabelPos (..)
  , EuclidItem (..)
  , EuclidScene (..)
  , euclidScene
  , euSegment
  , euDashed
  , euPolygon
  , euFillPolygon
  , euFillEvenOdd
  , euCircle
  , euFillCircle
  , euPoincarePoly
  , euSemicircle
  , euLineInCircle
  , euClipCircleIn
  , euClipCircleOut
  , euPoint
  , euHollowPoint
  , euRightAngle
  , euSegmentMark
  , euLabel
  , euCenterLabel
  , euAutoLabel
  , euAutoLabels
  , renderEuclid
  ) where

import Control.Monad (unless)
import qualified MathDraw.Core as C
import MathDraw.Lab.Internal.Numeric (finite, validSpan, distance2)
import MathDraw.Lab.Base (Figure, labResult, labError, dashedStroke, rgba, strokeOf)
import MathDraw.Lab.Internal.LabelPlacer
import MathDraw.Lab.Theme

-- ============================================================================
-- Pure 2D Vector & Synthetic Geometry Constructions
-- ============================================================================

dist2 :: C.Pt2 -> C.Pt2 -> Double
dist2 = distance2

midpoint2 :: C.Pt2 -> C.Pt2 -> C.Pt2
midpoint2 (x1, y1) (x2, y2) = (x1/2 + x2/2, y1/2 + y2/2)

lerp2 :: Double -> C.Pt2 -> C.Pt2 -> C.Pt2
lerp2 t (x1, y1) (x2, y2) = (x1 + t * (x2 - x1), y1 + t * (y2 - y1))

unit2 :: C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
unit2 a b = do
  p <- exact a
  q <- exact b
  unless (p /= q) (Left DegenerateLine)
  let (x,y) = offset q p
      m = max (abs x) (abs y)
      u = fromRational (x/m)
      v = fromRational (y/m)
      len = sqrt (u*u + v*v)
  pure (u/len,v/len)

perp2 :: (Double, Double) -> (Double, Double)
perp2 (ux, uy) = (-uy, ux)

parallelThrough :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2
parallelThrough (px, py) (ax, ay) (bx, by) = (px + (bx - ax), py + (by - ay))

-- Construct counter-clockwise square vertices (C, D) on edge A -> B.
squareFromEdge :: C.Pt2 -> C.Pt2 -> (C.Pt2, C.Pt2)
squareFromEdge (ax, ay) (bx, by) =
  let dx = bx - ax
      dy = by - ay
      c  = (bx - dy, by + dx)
      d  = (ax - dy, ay + dx)
  in (c, d)

data ConstructionError
  = InvalidCoordinates | DegenerateLine | ParallelLines | CoincidentLines
  | NoIntersection | NoSecondIntersection | UnrepresentableResult
  | InvalidRadius | DegenerateTriangle | InversionPole | LineImage | OutsideUnitDisk
  deriving (Eq,Show)

data CircleHit = Tangent C.Pt2 | Secant C.Pt2 C.Pt2 deriving (Eq,Show)

type ExactPoint = (Rational,Rational)

exact :: C.Pt2 -> Either ConstructionError ExactPoint
exact (x,y)
  | finite x && finite y = Right (toRational x,toRational y)
  | otherwise = Left InvalidCoordinates

offset :: ExactPoint -> ExactPoint -> ExactPoint
offset (x,y) (a,b) = (x-a,y-b)

det :: ExactPoint -> ExactPoint -> Rational
det (a,b) (x,y) = a*y-b*x

checkedPoint :: C.Pt2 -> Either ConstructionError C.Pt2
checkedPoint p@(x,y)
  | finite x && finite y = Right p
  | otherwise = Left UnrepresentableResult

-- Classify with exact determinants of the supplied binary coordinates.
interLL :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
interLL a b c d = do
  p@(x,y) <- exact a
  q <- exact b
  u <- exact c
  v <- exact d
  let dir@(dx,dy) = offset q p
      other = offset v u
      denom = det dir other
      num = det (offset u p) other
      t = num / denom
  if p == q || u == v then Left DegenerateLine
  else if denom == 0 then Left (if num == 0 then CoincidentLines else ParallelLines)
  else roundPoint (x+t*dx,y+t*dy)

-- Project the centre first. The sign of the discriminant is exact even
-- near tangency. The two endpoints are ordered along the directed line.
interLC :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> Either ConstructionError CircleHit
interLC a b center radius
  | not (finite radius) || radius < 0 = Left InvalidRadius
  | a == b = Left DegenerateLine
  | otherwise = do
      p <- exact a
      q <- exact b
      o <- exact center
      foot <- project o p q
      let dir = offset q p
          len2 = normSquared dir
          cross = det dir (offset o p)
          r = toRational radius
          disc = r*r*len2-cross*cross
      case compare disc 0 of
        LT -> Left NoIntersection
        EQ -> Tangent <$> roundPoint foot
        GT -> secant foot dir (disc/(len2*len2))

-- Scale the square before conversion. A representable displacement can
-- have a square outside the binary64 exponent range.
root :: Rational -> Double
root q
  | q == 0 = 0
  | isInfinite x = scaleFloat 512 (root (q/factor))
  | x == 0 || isDenormalized x = scaleFloat (-512) (root (q*factor))
  | otherwise = sqrt x
  where
    x = fromRational q
    factor = 2 ^ (1024 :: Int)

secant :: ExactPoint -> ExactPoint -> Rational -> Either ConstructionError CircleHit
secant (x,y) (dx,dy) factor = do
  let component z d
        | z*d < 0 = fromRational ((z*z-q)/(z-toRational shift))
        | otherwise = fromRational z + shift
        where
          q = d*d*factor
          shift = fromRational (signum d) * root q
      endpoint s = checkedPoint (component x (s*dx),component y (s*dy))
  p <- endpoint (-1)
  q <- endpoint 1
  if p == q then Left UnrepresentableResult else Right (Secant p q)

chordEnds :: CircleHit -> Either ConstructionError (C.Pt2,C.Pt2)
chordEnds (Tangent _) = Left NoSecondIntersection
chordEnds (Secant a b) = Right (a,b)

-- Compare squared distances before rounding their common large offset.
nearer :: ExactPoint -> C.Pt2 -> C.Pt2 -> Bool
nearer (x,y) p q = squared p <= squared q
  where
    squared (u,v) = let a = x-toRational u; b = y-toRational v in a*a + b*b

interLCNextTo :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> Either ConstructionError C.Pt2
interLCNextTo ref a b c r = do
  reference <- exact ref
  hit <- interLC a b c r
  pure $ case hit of
    Tangent p -> p
    Secant p q -> if nearer reference p q then p else q

interLCOther :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> Either ConstructionError C.Pt2
interLCOther ref a b c r = do
  reference <- exact ref
  (p,q) <- interLC a b c r >>= chordEnds
  pure (if nearer reference p q then q else p)

-- All rank and domain tests use the exact binary input. The constructed
-- coordinates are rounded only when a point is returned to the caller.
normSquared :: ExactPoint -> Rational
normSquared (x,y) = x*x+y*y

roundPoint :: ExactPoint -> Either ConstructionError C.Pt2
roundPoint (x,y) = checkedPoint (fromRational x,fromRational y)

project :: ExactPoint -> ExactPoint -> ExactPoint -> Either ConstructionError ExactPoint
project p a@(x,y) b
  | a == b = Left DegenerateLine
  | otherwise =
      let dir@(dx,dy) = offset b a
          (u,v) = offset p a
          t = (dx*u+dy*v)/normSquared dir
      in Right (x+t*dx,y+t*dy)

projectOntoLine :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
projectOntoLine p a b = do
  foot <- project <$> exact p <*> exact a <*> exact b
  foot >>= roundPoint

reflectOverLine :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
reflectOverLine p a b = do
  pt@(x,y) <- exact p
  start <- exact a
  end <- exact b
  (u,v) <- project pt start end
  roundPoint (2*u-x,2*v-y)

-- Scale the displacement by the inversion factor. A source circle
-- through the pole has a line as its image, so no circle can be returned.
inversion :: C.Pt2 -> Double -> C.Pt2 -> Double -> Either ConstructionError (C.Pt2,Double)
inversion pole r center radius = do
  o@(x,y) <- exact pole
  p <- exact center
  let delta@(dx,dy) = offset p o
      den = normSquared delta - toRational radius * toRational radius
      scale = toRational r * toRational r / den
  unless (finite r && r > 0 && finite radius && radius >= 0) (Left InvalidRadius)
  unless (den /= 0) (Left (if radius == 0 then InversionPole else LineImage))
  c <- roundPoint (x+scale*dx,y+scale*dy)
  let imageRadius = fromRational (abs scale * toRational radius)
  unless (finite imageRadius && (radius == 0 || imageRadius > 0)) (Left UnrepresentableResult)
  pure (c,imageRadius)

invertPoint :: C.Pt2 -> Double -> C.Pt2 -> Either ConstructionError C.Pt2
invertPoint pole r p = fst <$> inversion pole r p 0

invertCircle :: C.Pt2 -> Double -> (C.Pt2, Double) -> Either ConstructionError (C.Pt2,Double)
invertCircle pole r (c,radius) = inversion pole r c radius

data Geodesic = Diameter | OrthogonalCircle C.Pt2 Double deriving (Eq,Show)

poincareGeodesic :: C.Pt2 -> C.Pt2 -> Either ConstructionError Geodesic
poincareGeodesic a b = do
  p@(x1,y1) <- exact a
  q@(x2,y2) <- exact b
  unless (normSquared p < 1 && normSquared q < 1) (Left OutsideUnitDisk)
  unless (p /= q) (Left DegenerateLine)
  let d = 2 * det p q
      n1 = normSquared p + 1
      n2 = normSquared q + 1
      center = ((y2*n1-y1*n2)/d,(x1*n2-x2*n1)/d)
  if d == 0 then pure Diameter
  else do
    c <- roundPoint center
    let radius = root (normSquared (offset p center))
    unless (finite radius && radius > 0) (Left UnrepresentableResult)
    pure (OrthogonalCircle c radius)

-- Triangle centers and special triangles.
type Triangle = (C.Pt2,C.Pt2,C.Pt2)

triangle :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError (ExactPoint,ExactPoint,ExactPoint)
triangle a b c = do
  p <- exact a
  q <- exact b
  r <- exact c
  unless (det (offset q p) (offset r p) /= 0) (Left DegenerateTriangle)
  pure (p,q,r)

-- Work with side lengths relative to the longest edge. In particular,
-- never replace the denominator of an excenter by a fixed distance.
weightedCenter :: (Rational,Rational,Rational) -> (ExactPoint,ExactPoint,ExactPoint)
               -> Either ConstructionError C.Pt2
weightedCenter (u,v,w) ((x,y),(a,b),(p,q)) =
  let s = u+v+w
  in if s <= 0 then Left UnrepresentableResult
     else roundPoint ((u*x+v*a+w*p)/s,(u*y+v*b+w*q)/s)

triangleWeights :: (ExactPoint,ExactPoint,ExactPoint) -> (Rational,Rational,Rational)
triangleWeights (a,b,c) =
  (normSquared (offset b c),normSquared (offset c a),normSquared (offset a b))

sideWeights :: (ExactPoint,ExactPoint,ExactPoint) -> (Rational,Rational,Rational)
sideWeights tri =
  let (a,b,c) = triangleWeights tri
      longest = max a (max b c)
      weight s = toRational (root (s/longest))
  in (weight a,weight b,weight c)

centroid :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2
centroid (x,y) (a,b) (p,q) = (x/3+a/3+p/3,y/3+b/3+q/3)

incenter :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
incenter a b c = do
  tri <- triangle a b c
  weightedCenter (sideWeights tri) tri

lemoinePoint :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
lemoinePoint a b c = do
  tri <- triangle a b c
  weightedCenter (triangleWeights tri) tri

circumcenterExact :: (ExactPoint,ExactPoint,ExactPoint) -> ExactPoint
circumcenterExact (a@(x,y),b,c) =
  let u@(p,q) = offset b a
      v@(m,n) = offset c a
      d = 2*det u v
  in (x+(n*normSquared u-q*normSquared v)/d,y+(p*normSquared v-m*normSquared u)/d)

circumcenter :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
circumcenter a b c = triangle a b c >>= roundPoint . circumcenterExact

orthocenterExact :: (ExactPoint,ExactPoint,ExactPoint) -> ExactPoint
orthocenterExact t@((a,b),(c,d),(e,f)) =
  let (x,y) = circumcenterExact t in (a+c+e-2*x,b+d+f-2*y)

orthocenter :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
orthocenter a b c = triangle a b c >>= roundPoint . orthocenterExact

eulerCenter :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
eulerCenter a b c = do
  tri <- triangle a b c
  let (x,y) = circumcenterExact tri
      (u,v) = orthocenterExact tri
  roundPoint ((x+u)/2,(y+v)/2)

excenters :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError Triangle
excenters a b c = do
  tri <- triangle a b c
  let (u,v,w) = sideWeights tri
      center weights = weightedCenter weights tri
  (,,) <$> center (-u,v,w) <*> center (u,-v,w) <*> center (u,v,-w)

medialTriangle :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Triangle
medialTriangle a b c = (midpoint2 b c,midpoint2 c a,midpoint2 a b)

cevianFeet :: C.Pt2 -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError Triangle
cevianFeet p a b c = (,,) <$> interLL a p b c <*> interLL b p c a <*> interLL c p a b

incentralTriangle :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError Triangle
incentralTriangle a b c = incenter a b c >>= \p -> cevianFeet p a b c

symmedianTriangle :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError Triangle
symmedianTriangle a b c = lemoinePoint a b c >>= \p -> cevianFeet p a b c

spiekerCenter :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError C.Pt2
spiekerCenter a b c =
  let (ma,mb,mc) = medialTriangle a b c in incenter ma mb mc

circleThrough :: C.Pt2 -> C.Pt2 -> Either ConstructionError (C.Pt2,Double)
circleThrough center point =
  let r = dist2 center point
  in if finite r && r > 0 then Right (center,r) else Left UnrepresentableResult

ninePointCircle :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError (C.Pt2,Double)
ninePointCircle a b c = eulerCenter a b c >>= flip circleThrough (midpoint2 b c)

excircle :: C.Pt2 -> C.Pt2 -> C.Pt2 -> Either ConstructionError (C.Pt2,Double)
excircle a b c = do
  (ja,_,_) <- excenters a b c
  projectOntoLine ja b c >>= circleThrough ja

-- ============================================================================
-- Themed 2D Euclidean Drawing Canvas
-- ============================================================================

data LabelPos
  = PosAbove | PosBelow | PosLeft | PosRight
  | PosAboveLeft | PosAboveRight | PosBelowLeft | PosBelowRight
  deriving (Show, Eq)

data EuclidItem
  = EuSegment C.Pt2 C.Pt2 C.StrokeStyle
  | EuPolygon [C.Pt2] (Maybe C.Color) (Maybe C.StrokeStyle)
  | EuCircle C.Pt2 Double (Maybe C.Color) (Maybe C.StrokeStyle)
  | EuSemicircle C.Pt2 C.Pt2 C.StrokeStyle
  | EuClipped C.Pt2 Double Bool [EuclidItem]  -- center, radius, isOut, children
  | EuFillEvenOdd C.Color [EuclidItem]        -- compound even-odd fill
  | EuPoint C.Pt2 Double C.Color Bool         -- center, radiusPt, color, hollow
  | EuPolygonMark [C.Pt2] C.Color             -- solid annotation in world coordinates
  | EuRightAngle C.Pt2 C.Pt2 C.Pt2 Double C.StrokeStyle
  | EuSegmentMark C.Pt2 C.Pt2 Double C.StrokeStyle
  | EuPoincarePoly [C.Pt2] (Maybe C.Color) (Maybe C.StrokeStyle)
  | EuLabel C.Pt2 LabelPos Double C.Color String
  | EuCenterLabel C.Pt2 Double C.Color String
  | EuAutoLabel C.Pt2 Double C.Color String

data EuclidScene = EuclidScene
  { esTheme    :: FigureTheme
  , esBounds   :: (Double, Double, Double, Double) -- (xMin, xMax, yMin, yMax)
  , esViewport :: C.Viewport
  , esPadding  :: Double
  , esItems    :: [EuclidItem]
  }

euclidScene :: FigureTheme -> (Double, Double, Double, Double) -> C.Viewport -> [EuclidItem] -> EuclidScene
euclidScene th bnds vp items = EuclidScene th bnds vp 16.0 items

euSegment :: C.Color -> Double -> C.Pt2 -> C.Pt2 -> EuclidItem
euSegment col w a b = EuSegment a b (strokeOf col w)

euDashed :: C.Color -> Double -> [Double] -> C.Pt2 -> C.Pt2 -> EuclidItem
euDashed col w pat a b = EuSegment a b (dashedStroke col w pat)

euPolygon :: C.Color -> Double -> [C.Pt2] -> EuclidItem
euPolygon col w pts = EuPolygon pts Nothing (Just (strokeOf col w))

euFillPolygon :: C.Color -> [C.Pt2] -> EuclidItem
euFillPolygon col pts = EuPolygon pts (Just col) Nothing

euFillEvenOdd :: C.Color -> [EuclidItem] -> EuclidItem
euFillEvenOdd = EuFillEvenOdd

euCircle :: C.Color -> Double -> C.Pt2 -> Double -> EuclidItem
euCircle col w c r = EuCircle c r Nothing (Just (strokeOf col w))

euFillCircle :: C.Color -> C.Color -> Double -> C.Pt2 -> Double -> EuclidItem
euFillCircle fillCol strokeCol w c r = EuCircle c r (Just fillCol) (Just (strokeOf strokeCol w))

euPoincarePoly :: Maybe C.Color -> Maybe C.StrokeStyle -> [C.Pt2] -> EuclidItem
euPoincarePoly mFill mSt pts = EuPoincarePoly pts mFill mSt

euSemicircle :: C.Color -> Double -> C.Pt2 -> C.Pt2 -> EuclidItem
euSemicircle col w center startPt = EuSemicircle center startPt (strokeOf col w)

euLineInCircle :: C.Color -> Double -> C.Pt2 -> C.Pt2 -> C.Pt2 -> Double -> Either ConstructionError EuclidItem
euLineInCircle col w p1 p2 c r = do
  (q1,q2) <- interLC p1 p2 c r >>= chordEnds
  pure (EuSegment q1 q2 (strokeOf col w))

euClipCircleIn :: C.Pt2 -> Double -> [EuclidItem] -> EuclidItem
euClipCircleIn c r = EuClipped c r False

euClipCircleOut :: C.Pt2 -> Double -> [EuclidItem] -> EuclidItem
euClipCircleOut c r = EuClipped c r True

euPoint :: Double -> C.Color -> C.Pt2 -> EuclidItem
euPoint rPt col p = EuPoint p rPt col False

euHollowPoint :: Double -> C.Color -> C.Pt2 -> EuclidItem
euHollowPoint rPt col p = EuPoint p rPt col True

euRightAngle :: C.Color -> Double -> Double -> C.Pt2 -> C.Pt2 -> C.Pt2 -> EuclidItem
euRightAngle col w sizePt a vertex b = EuRightAngle a vertex b sizePt (strokeOf col w)

euSegmentMark :: C.Color -> Double -> Double -> C.Pt2 -> C.Pt2 -> EuclidItem
euSegmentMark col w halfLenPt a b = EuSegmentMark a b halfLenPt (strokeOf col w)

euLabel :: LabelPos -> Double -> C.Color -> C.Pt2 -> String -> EuclidItem
euLabel pos sc col pt tex = EuLabel pt pos sc col tex

euCenterLabel :: Double -> C.Color -> C.Pt2 -> String -> EuclidItem
euCenterLabel sc col pt tex = EuCenterLabel pt sc col tex

euAutoLabel :: Double -> C.Color -> C.Pt2 -> String -> EuclidItem
euAutoLabel sc col pt tex = EuAutoLabel pt sc col tex

euAutoLabels :: Double -> C.Color -> [(C.Pt2, String)] -> [EuclidItem]
euAutoLabels sc col = map (\(pt, tex) -> EuAutoLabel pt sc col tex)

-- Smooth 4-arc cubic Bezier circle path.
circleCmds :: C.Pt2 -> Double -> [C.PathCmd]
circleCmds (cx, cy) r =
  let k = 0.5522847498307936 * r
  in [ C.MoveTo (cx + r, cy)
     , C.CubicTo (cx + r, cy + k) (cx + k, cy + r) (cx, cy + r)
     , C.CubicTo (cx - k, cy + r) (cx - r, cy + k) (cx - r, cy)
     , C.CubicTo (cx - r, cy - k) (cx - k, cy - r) (cx, cy - r)
     , C.CubicTo (cx + k, cy - r) (cx + r, cy - k) (cx + r, cy)
     , C.ClosePath
     ]

-- Smooth counter-clockwise semicircle from startPt around center (180 degrees).
semicircleCmds :: C.Pt2 -> C.Pt2 -> [C.PathCmd]
semicircleCmds (cx, cy) (sx, sy) =
  let dx = sx - cx
      dy = sy - cy
      r  = sqrt (dx * dx + dy * dy)
      a0 = atan2 dy dx
      arc90 ang =
        let a1 = ang + 0.5 * pi
            k  = 0.5522847498307936 * r
            c0 = cos ang; s0 = sin ang
            c1 = cos a1;  s1 = sin a1
        in C.CubicTo
             (cx + r * c0 - k * s0, cy + r * s0 + k * c0)
             (cx + r * c1 + k * s1, cy + r * s1 - k * c1)
             (cx + r * c1,          cy + r * s1)
  in [C.MoveTo (sx, sy), arc90 a0, arc90 (a0 + 0.5 * pi)]

polygonCmds :: [C.Pt2] -> [C.PathCmd]
polygonCmds []       = []
polygonCmds (p : ps) = C.MoveTo p : map C.LineTo ps ++ [C.ClosePath]

-- Smooth cubic Bezier circular arc from angle a0 to a1 around center (cx, cy).
arcSegmentCmds :: C.Pt2 -> Double -> Double -> Double -> [C.PathCmd]
arcSegmentCmds (cx, cy) r a0 a1 =
  let delta0 = a1 - a0
      delta  = atan2 (sin delta0) (cos delta0)
      nSegs  = max 1 (ceiling (abs delta / (0.5 * pi)) :: Int)
      step   = delta / fromIntegral nSegs
      k      = (4.0 / 3.0) * tan (0.25 * step)
      mkSeg i =
        let t0 = a0 + fromIntegral i * step
            t1 = t0 + step
            c0 = cos t0; s0 = sin t0
            c1 = cos t1; s1 = sin t1
        in C.CubicTo
             (cx + r * (c0 - k * s0), cy + r * (s0 + k * c0))
             (cx + r * (c1 + k * s1), cy + r * (s1 - k * c1))
             (cx + r * c1,            cy + r * s1)
  in [mkSeg i | i <- [0 .. nSegs - 1]]

poincarePolyCmds :: Double -> (C.Pt2 -> C.Pt2) -> [C.Pt2] -> Either ConstructionError [C.PathCmd]
poincarePolyCmds _ _ [] = pure []
poincarePolyCmds uScale toScr pts@(p0 : _) = do
  let edges = zip pts (drop 1 pts ++ [p0])
      edgeCmd (a,b) = do
        curve <- poincareGeodesic a b
        pure $ case curve of
          Diameter -> [C.LineTo (toScr b)]
          OrthogonalCircle c r ->
            let sc@(cx,cy) = toScr c
                angle p = let (x,y) = toScr p in atan2 (y-cy) (x-cx)
            in arcSegmentCmds sc (r*uScale) (angle a) (angle b)
  commands <- concat <$> mapM edgeCmd edges
  pure (C.MoveTo (toScr p0) : commands ++ [C.ClosePath])

ensureMath :: String -> String
ensureMath s = case s of
  ('$' : _) -> s
  _         -> "$" ++ s ++ "$"

labelOffset :: LabelPos -> Double -> Double -> Double -> (Double, Double)
labelOffset pos w h pad = case pos of
  PosAbove      -> (-0.5 * w,  pad)
  PosBelow      -> (-0.5 * w, -h - pad)
  PosLeft       -> (-w - pad, -0.5 * h)
  PosRight      -> (pad,      -0.5 * h)
  PosAboveLeft  -> (-w - pad * 0.8,  pad * 0.8)
  PosAboveRight -> (pad * 0.8,       pad * 0.8)
  PosBelowLeft  -> (-w - pad * 0.8, -h - pad * 0.8)
  PosBelowRight -> (pad * 0.8,      -h - pad * 0.8)

renderEuclid :: EuclidScene -> Figure
renderEuclid sc = do
  let th = esTheme sc
      vp@(C.Viewport vw vh) = esViewport sc
      (x0, x1, y0, y1) = esBounds sc
      pad = esPadding sc
      scaleX = (vw - 2.0 * pad) / (x1 - x0)
      scaleY = (vh - 2.0 * pad) / (y1 - y0)
      uScale = min scaleX scaleY
      usedW = (x1 - x0) * uScale
      usedH = (y1 - y0) * uScale
      ox = 0.5 * (vw - usedW) - x0 * uScale
      oy = 0.5 * (vh - usedH) - y0 * uScale
      toScr (x, y) = (ox + x * uScale, oy + y * uScale)
      bg = C.OverlayPath $ C.Path2DItem
             (polygonCmds [(0, 0), (vw, 0), (vw, vh), (0, vh)])
             (Just (fpBackground (ftPalette th))) C.FillNonZero Nothing
  unless (validSpan x0 x1 && validSpan y0 y1 && all finite [vw,vh,pad,uScale,ox,oy] && uScale > 0 && pad >= 0)
    (labError "LAB_EUCLID" "Invalid canvas or coordinate range")
  nodes <- emitScope vw vh uScale toScr (esItems sc)
  C.renderOverlay vp (C.Overlay2DLayer Nothing C.FillNonZero 1.0 (bg:nodes))

emitScope :: Double -> Double -> Double -> (C.Pt2 -> C.Pt2) -> [EuclidItem] -> C.Draw [C.OverlayNode]
emitScope vw vh uScale toScr items = do
  let (regular,specs) = partitionAutoItems items
  shapes <- mapM (emitItem vw vh uScale toScr) regular
  labels <- emitAutoLabels vw vh uScale toScr regular specs
  pure (shapes ++ labels)

emitItem :: Double -> Double -> Double -> (C.Pt2 -> C.Pt2) -> EuclidItem -> C.Draw C.OverlayNode
emitItem vw vh uScale toScr item = case item of
  EuSegment a b st ->
    pure $ C.OverlayPath $ C.Path2DItem [C.MoveTo (toScr a), C.LineTo (toScr b)] Nothing C.FillNonZero (Just st)
  EuPolygon pts mFill mSt ->
    polygon pts mFill mSt
  EuPolygonMark pts col ->
    polygon pts (Just col) Nothing
  EuCircle c r mFill mSt ->
    pure $ C.OverlayPath $ C.Path2DItem (circleCmds (toScr c) (r * uScale)) mFill C.FillNonZero mSt
  EuSemicircle c s st ->
    pure $ C.OverlayPath $ C.Path2DItem (semicircleCmds (toScr c) (toScr s)) Nothing C.FillNonZero (Just st)
  EuFillEvenOdd col kids -> do
    let subpath kid = case kid of
          EuPolygon pts _ _ | length pts >= 3 -> pure (polygonCmds (map toScr pts))
          EuCircle c r _ _ -> pure (circleCmds (toScr c) (r*uScale))
          EuSemicircle c start _ -> pure (semicircleCmds (toScr c) (toScr start) ++ [C.ClosePath])
          _ -> labError "LAB_EVEN_ODD" "Expected a polygon, circle or semicircle boundary"
    cmds <- concat <$> mapM subpath kids
    pure $ C.OverlayPath $ C.Path2DItem cmds (Just col) C.FillEvenOdd Nothing
  EuClipped c r isOut children -> do
    childNodes <- emitScope vw vh uScale toScr children
    let circ = circleCmds (toScr c) (r * uScale)
        clipPath = if isOut
                     then polygonCmds [(0, 0), (vw, 0), (vw, vh), (0, vh)] ++ circ
                     else circ
        rule = if isOut then C.FillEvenOdd else C.FillNonZero
    pure $ C.OverlayGroup (C.Overlay2DLayer (Just clipPath) rule 1.0 childNodes)
  EuPoint p rPt col hollow ->
    let fillCol = if hollow then Just (rgba 1.0 1.0 1.0 1.0) else Just col
        st      = if hollow then Just (strokeOf col 0.55) else Nothing
    in pure $ C.OverlayPath $ C.Path2DItem (circleCmds (toScr p) rPt) fillCol C.FillNonZero st
  EuRightAngle a v b sz st -> do
    let vs@(vx,vy) = toScr v
    (u1x,u1y) <- labResult (unit2 vs (toScr a))
    (u2x,u2y) <- labResult (unit2 vs (toScr b))
    let p1 = (vx + sz * u1x, vy + sz * u1y)
        p2 = (vx + sz * (u1x + u2x), vy + sz * (u1y + u2y))
        p3 = (vx + sz * u2x, vy + sz * u2y)
    pure $ C.OverlayPath $ C.Path2DItem [C.MoveTo p1, C.LineTo p2, C.LineTo p3] Nothing C.FillNonZero (Just st)
  EuSegmentMark a b halfLen st -> do
    let sa = toScr a
        sb = toScr b
        (mx, my) = midpoint2 sa sb
    (nx,ny) <- perp2 <$> labResult (unit2 sa sb)
    pure $ C.OverlayPath $ C.Path2DItem
         [C.MoveTo (mx - halfLen * nx, my - halfLen * ny), C.LineTo (mx + halfLen * nx, my + halfLen * ny)]
         Nothing C.FillNonZero (Just st)
  EuPoincarePoly pts mFill mSt -> do
    cmds <- labResult (poincarePolyCmds uScale toScr pts)
    pure $ C.OverlayPath $ C.Path2DItem cmds mFill C.FillNonZero mSt
  EuLabel p pos sc col tex -> do
    a <- C.assetFormula C.FormulaLaTeX (ensureMath tex)
    let (w0, h0) = C.assetSizePt a
        (w, h) = (w0 * sc, h0 * sc)
        (sx, sy) = toScr p
        (dx, dy) = labelOffset pos w h 3.2
    pure $ C.OverlayStamp (C.StampedAsset2D (sx + dx) (sy + dy) w h a (Just col))
  EuCenterLabel p sc col tex -> do
    a <- C.assetFormula C.FormulaLaTeX (ensureMath tex)
    let (w0, h0) = C.assetSizePt a
        (w, h) = (w0 * sc, h0 * sc)
        (sx, sy) = toScr p
    pure $ C.OverlayStamp (C.StampedAsset2D (sx - 0.5 * w) (sy - 0.5 * h) w h a (Just col))
  EuAutoLabel {} -> labError "LAB_LABEL" "Automatic label outside layout scope"
  where
    polygon pts mFill mSt =
      pure $ C.OverlayPath $ C.Path2DItem (polygonCmds (map toScr pts)) mFill C.FillNonZero mSt

partitionAutoItems :: [EuclidItem] -> ([EuclidItem], [(C.Pt2, Double, C.Color, String)])
partitionAutoItems [] = ([], [])
partitionAutoItems (it : rest) =
  let (regs, autos) = partitionAutoItems rest
  in case it of
       EuAutoLabel p sc col tex -> (regs, (p, sc, col, tex) : autos)
       _                        -> (it : regs, autos)

itemObstacles :: Double -> (C.Pt2 -> C.Pt2) -> EuclidItem -> [Obstacle]
itemObstacles uScale toScr item = case item of
  EuSegment a b _ -> [ObsSegment (toScr a) (toScr b)]
  EuPolygon pts _ (Just _) ->
    let spts = map toScr pts
    in [ObsSegment a b | (a, b) <- zip spts (drop 1 spts ++ take 1 spts)]
  EuCircle c r _ (Just _) -> [ObsCircle (toScr c) (r * uScale)]
  EuSemicircle c s _      -> [ObsCircle (toScr c) (dist2 (toScr c) (toScr s))]
  EuPoint p rPt _ _       -> [ObsPoint (toScr p) rPt]
  EuClipped _ _ _ ch      -> concatMap (itemObstacles uScale toScr) ch
  _                       -> []

emitAutoLabels
  :: Double -> Double -> Double -> (C.Pt2 -> C.Pt2)
  -> [EuclidItem] -> [(C.Pt2, Double, C.Color, String)]
  -> C.Draw [C.OverlayNode]
emitAutoLabels _ _ _ _ _ [] = pure []
emitAutoLabels vw vh uScale toScr regItems specs = do
  let obs = concatMap (itemObstacles uScale toScr) regItems
  measured <- mapM (\(p, sc, col, tex) -> do
    a <- C.assetFormula C.FormulaLaTeX (ensureMath tex)
    let (w0, h0) = C.assetSizePt a
    pure (LabelReq (toScr p) (w0 * sc) (h0 * sc), a, col)) specs
  let reqs   = [r | (r, _, _) <- measured]
      placed = placeLabels vw vh obs reqs
      leaderSt = strokeOf (rgba 0.45 0.48 0.52 0.55) 0.35
      toNodes ((_, a, col), PlacedLabel (Box x0 y0 x1 y1) _ mLead) =
        let stamp = C.OverlayStamp (C.StampedAsset2D x0 y0 (x1 - x0) (y1 - y0) a (Just col))
        in case mLead of
             Nothing       -> [stamp]
             Just (p1, p2) ->
               [ C.OverlayPath (C.Path2DItem [C.MoveTo p1, C.LineTo p2] Nothing C.FillNonZero (Just leaderSt))
               , stamp ]
  pure (concatMap toNodes (zip measured placed))
