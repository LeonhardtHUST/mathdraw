-- Pure structural handles identify declarations in an extensible scene.
module MathDraw.Lab.Internal.GeoModel where

import Data.List (isSuffixOf, nub)
import qualified MathDraw.Core as C
import MathDraw.Lab.Internal.Numeric (finite)

-- Sharing the reversed declaration prefix keeps allocation constant-space per handle.
data Binding = Free | Fixed | Sampled [Double] deriving (Eq, Ord, Show)
data Variable = Point | Circle | Scalar deriving (Eq, Ord, Show)
data Declaration = Declaration !Int Variable Binding (Maybe String) [Double] deriving (Eq, Ord, Show)
type Scope = [Declaration]
data Slot = Slot { slotIndex :: !Int, slotScope :: Scope } deriving (Eq, Ord, Show)
newtype PtVar = PtVar Slot deriving (Eq, Ord, Show)
newtype CircVar = CircVar Slot deriving (Eq, Ord, Show)
newtype ScalarVar = ScalarVar Slot deriving (Eq, Ord, Show)

data GeoExpr
  = ExprConst Double
  | ExprScalar ScalarVar
  | ExprDist PtVar PtVar
  | ExprAngle PtVar PtVar PtVar
  | ExprArea PtVar PtVar PtVar
  | ExprRadius CircVar
  | ExprAdd GeoExpr GeoExpr
  | ExprSub GeoExpr GeoExpr
  | ExprMul GeoExpr GeoExpr
  | ExprDiv GeoExpr GeoExpr
  deriving (Show, Eq)

data Constraint
  = CFixPoint PtVar C.Pt2
  | CFixCircle CircVar C.Pt2 Double
  | CFixCircleCenter CircVar C.Pt2
  | CFixScalar ScalarVar Double
  | CDistEq PtVar PtVar Double
  | CEqualDist PtVar PtVar PtVar PtVar
  | CRatioEq PtVar PtVar PtVar PtVar Double
  | CMidpoint PtVar PtVar PtVar
  | CCollinear PtVar PtVar PtVar
  | CParallel PtVar PtVar PtVar PtVar
  | CPerpendicular PtVar PtVar PtVar PtVar
  | CConcyclic PtVar PtVar PtVar PtVar
  | CAngleEq PtVar PtVar PtVar PtVar PtVar PtVar
  | CAngleVal PtVar PtVar PtVar Double
  | CConvex [PtVar] Double
  | CCongruentTri (PtVar, PtVar, PtVar) (PtVar, PtVar, PtVar)
  | CSimilarTri (PtVar, PtVar, PtVar) (PtVar, PtVar, PtVar)
  | COnCircle PtVar CircVar
  | CTangentLineSigned CircVar PtVar PtVar Double
  | CTangentExt CircVar CircVar
  | CTangentInt CircVar CircVar
  | CInDisk PtVar CircVar Double
  | CInTriangle PtVar PtVar PtVar PtVar Double
  | COnSegment PtVar PtVar PtVar Double
  | CEqualExpr GeoExpr GeoExpr
  | CPositiveRadius CircVar Double
  | CPositiveArea PtVar PtVar PtVar Double
  | CDistMin PtVar PtVar Double
  | Distinct PtVar PtVar
  | NonCollinear PtVar PtVar PtVar
  | NonZero GeoExpr
  | Positive GeoExpr
  | NonNegative GeoExpr
  deriving (Show, Eq)

-- An absolute coordinate pin precludes a change of reference frame.
coordinatePins :: Constraint -> [(Int, Double)]
coordinatePins con =
  let pair i (x,y) = [(i,x),(i+1,y)]
  in case con of
    CFixPoint (PtVar k) xy -> pair (slotIndex k) xy
    CFixCircle (CircVar k) xy r -> pair (slotIndex k) xy ++ [(slotIndex k+2,r)]
    CFixCircleCenter (CircVar k) xy -> pair (slotIndex k) xy
    _ -> []

fixedValues :: Constraint -> [(Int, Double)]
fixedValues (CFixScalar (ScalarVar k) x) = [(slotIndex k,x)]
fixedValues con = coordinatePins con

-- These preconditions are part of the relation for both evaluation and proof.
domainConditions :: Constraint -> [Constraint]
domainConditions con =
  let proper (a,b,c) = NonCollinear a b c
      radius = Positive . ExprRadius
  in case con of
    NonCollinear a b c -> [Distinct a b, Distinct b c, Distinct c a]
    CPositiveArea a b c _ -> [NonCollinear a b c]
    CConcyclic a b c d -> [NonCollinear a b c, Distinct a d, Distinct b d, Distinct c d]
    CInTriangle _ a b c _ -> [NonCollinear a b c]
    COnSegment _ a b _ -> [Distinct a b]
    CPositiveRadius c _ -> [radius c]
    CCongruentTri abc def -> [proper abc, proper def]
    CSimilarTri abc def -> [proper abc, proper def]
    CTangentLineSigned c a b _ -> [radius c, Distinct a b]
    CTangentExt c d -> [radius c, radius d]
    CTangentInt c d -> [Positive (ExprSub (ExprRadius c) (ExprRadius d)), radius d]
    _ -> []

data GeometricStep = GeometricStep
  { gsName        :: String
  , gsConstraints :: [Constraint]
  } deriving (Show, Eq)

data UnconstrainedParam
  = UncPoint PtVar (Double, Double, Double, Double)
  | UncScalar ScalarVar (Double, Double)
  deriving (Show, Eq)

data SceneSpec = SceneSpec
  { ssNumScalars    :: Int
  , ssScope         :: Scope
  , ssInitial       :: [Double]
  , ssConstraints   :: [Constraint]
  , ssAssumptions   :: [Constraint]
  , ssSteps         :: [GeometricStep]
  , ssPointNames    :: [(String, PtVar)]
  , ssCircleNames   :: [(String, CircVar)]
  , ssUnconstrained :: [UnconstrainedParam]
  } deriving (Show, Eq)

type GeometricScene = SceneSpec

emptyScene :: SceneSpec
emptyScene = SceneSpec 0 [] [] [] [] [] [] [] []

-- A derived scene keeps the caller's premises separate from construction steps.
assuming :: [Constraint] -> SceneSpec -> SceneSpec
assuming cs sc = sc { ssAssumptions = ssAssumptions sc ++ cs }

sceneConditions :: SceneSpec -> [Constraint]
sceneConditions sc = ssConstraints sc ++ ssAssumptions sc

declare :: Variable -> Binding -> Maybe String -> [Double] -> SceneSpec -> (Slot, SceneSpec)
declare kind binding name hints sc =
  let start = ssNumScalars sc
      scope = Declaration start kind binding name hints : ssScope sc
  in (Slot start scope, sc { ssNumScalars = start + length hints, ssScope = scope
                           , ssInitial = ssInitial sc ++ hints })

point :: Binding -> Maybe String -> C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)
point binding name (x,y) sc =
  let (key,s) = declare Point binding name [x,y] sc
      pv = PtVar key
  in (pv, s { ssPointNames = ssPointNames s ++ [(n,pv) | Just n <- [name]] })

addFreePoint :: C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)
addFreePoint p = point Free Nothing p

addFreePointNamed :: String -> C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)
addFreePointNamed n p = point Free (Just n) p

fixedPoint :: Maybe String -> C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)
fixedPoint name p sc =
  let (v,s) = point Fixed name p sc
  in (v,addConstraint (CFixPoint v p) s)

addFixedPoint :: C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)
addFixedPoint = fixedPoint Nothing

addFixedPointNamed :: String -> C.Pt2 -> SceneSpec -> (PtVar, SceneSpec)
addFixedPointNamed = fixedPoint . Just

addUnconstrainedPoint :: String -> (Double,Double,Double,Double) -> SceneSpec -> (PtVar,SceneSpec)
addUnconstrainedPoint name box@(x0,x1,y0,y1) sc =
  let center = (0.5*x0+0.5*x1,0.5*y0+0.5*y1)
      (v,s) = point (Sampled [x0,x1,y0,y1]) (Just name) center sc
  in (v, s {ssUnconstrained = ssUnconstrained s ++ [UncPoint v box]})

circle :: Binding -> Maybe String -> C.Pt2 -> Double -> SceneSpec -> (CircVar,SceneSpec)
circle binding name (x,y) r sc =
  let (key,s) = declare Circle binding name [x,y,r] sc
      cv = CircVar key
  in (cv, s {ssCircleNames = ssCircleNames s ++ [(n,cv) | Just n <- [name]]})

addFreeCircle :: C.Pt2 -> Double -> SceneSpec -> (CircVar,SceneSpec)
addFreeCircle = circle Free Nothing

addFreeCircleNamed :: String -> C.Pt2 -> Double -> SceneSpec -> (CircVar,SceneSpec)
addFreeCircleNamed = circle Free . Just

addFixedCircle :: C.Pt2 -> Double -> SceneSpec -> (CircVar,SceneSpec)
addFixedCircle p r sc =
  let (v,s) = circle Fixed Nothing p r sc
  in (v,addConstraint (CFixCircle v p r) s)

addFreeScalar :: Double -> SceneSpec -> (ScalarVar,SceneSpec)
addFreeScalar value sc =
  let (key,s) = declare Scalar Free Nothing [value] sc
  in (ScalarVar key,s)

addUnconstrainedScalar :: String -> (Double,Double) -> SceneSpec -> (ScalarVar,SceneSpec)
addUnconstrainedScalar name range@(lo,hi) sc =
  let (key,s) = declare Scalar (Sampled [lo,hi]) (Just name) [0.5*lo+0.5*hi] sc
      v = ScalarVar key
  in (v, s {ssUnconstrained = ssUnconstrained s ++ [UncScalar v range]})

addConstraint :: Constraint -> SceneSpec -> SceneSpec
addConstraint c sc = sc { ssConstraints = ssConstraints sc ++ [c] }

addConstraints :: [Constraint] -> SceneSpec -> SceneSpec
addConstraints cs sc = sc { ssConstraints = ssConstraints sc ++ cs }

addStep :: String -> [Constraint] -> SceneSpec -> SceneSpec
addStep nm cs sc =
  sc { ssConstraints = ssConstraints sc ++ cs
     , ssSteps       = ssSteps sc ++ [GeometricStep nm cs]
     }

sceneSteps :: SceneSpec -> [GeometricStep]
sceneSteps = ssSteps

scenePointNames :: SceneSpec -> [(String, PtVar)]
scenePointNames = ssPointNames

sceneCircleNames :: SceneSpec -> [(String, CircVar)]
sceneCircleNames = ssCircleNames

validateSlot :: Scope -> Slot -> Either String ()
validateSlot scope ref
  | slotScope ref `isSuffixOf` scope = Right ()
  | otherwise = Left "Variable does not belong to this scene"

finiteValues :: [Double] -> Either String ()
finiteValues xs
  | all finite xs = Right ()
  | otherwise = Left "Non-finite geometry value"

validateExpr :: Scope -> GeoExpr -> Either String ()
validateExpr scope expr =
  let both a b = validateExpr scope a >> validateExpr scope b
      points vs = mapM_ (\(PtVar k) -> validateSlot scope k) vs
  in case expr of
    ExprConst v -> finiteValues [v]
    ExprScalar (ScalarVar k) -> validateSlot scope k
    ExprRadius (CircVar k) -> validateSlot scope k
    ExprDist a b -> points [a,b]
    ExprAngle a v b -> points [a,v,b]
    ExprArea a b c -> points [a,b,c]
    ExprAdd a b -> both a b
    ExprSub a b -> both a b
    ExprMul a b -> both a b
    ExprDiv a b -> both a b

validateConstraint :: Scope -> Constraint -> Either String ()
validateConstraint scope con =
  let pts vs = mapM_ (\(PtVar k) -> validateSlot scope k) vs
      circ (CircVar k) = validateSlot scope k
      pair a b = circ a >> circ b
      number x = finiteValues [x]
      distance d = if d < 0 then Left "Negative length or ratio" else number d
  in case con of
    CFixPoint p (x,y) -> pts [p] >> finiteValues [x,y]
    CFixCircle c (x,y) r -> circ c >> finiteValues [x,y] >> distance r
    CFixCircleCenter c (x,y) -> circ c >> finiteValues [x,y]
    CFixScalar (ScalarVar k) x -> validateSlot scope k >> number x
    CDistEq a b d -> pts [a,b] >> distance d
    CEqualDist a b c d -> pts [a,b,c,d]
    CRatioEq a b c d r -> pts [a,b,c,d] >> distance r
    CMidpoint m a b -> pts [m,a,b]
    CCollinear a b c -> pts [a,b,c]
    CParallel a b c d -> pts [a,b,c,d]
    CPerpendicular a b c d -> pts [a,b,c,d]
    CConcyclic a b c d -> pts [a,b,c,d]
    CAngleEq a b c d e f -> pts [a,b,c,d,e,f]
    CAngleVal a b c t -> pts [a,b,c] >> number t
    CConvex ps m | length (nub ps) < 3 || length (nub ps) /= length ps -> Left "Invalid polygon vertices"
                 | otherwise -> pts ps >> number m
    CCongruentTri (a,b,c) (d,e,f) -> pts [a,b,c,d,e,f]
    CSimilarTri (a,b,c) (d,e,f) -> pts [a,b,c,d,e,f]
    COnCircle p c -> pts [p] >> circ c
    CTangentLineSigned c a b r -> circ c >> pts [a,b] >>
      if abs r == 1 then pure () else Left "Expected tangency orientation +1 or -1"
    CTangentExt a b -> pair a b
    CTangentInt a b -> pair a b
    CInDisk p c m -> pts [p] >> circ c >> number m
    CInTriangle p a b c m -> pts [p,a,b,c] >> number m
    COnSegment p a b m -> pts [p,a,b] >> number m
    CEqualExpr a b -> validateExpr scope a >> validateExpr scope b
    CPositiveRadius c m -> circ c >> number m
    CPositiveArea a b c m -> pts [a,b,c] >> number m
    CDistMin a b d -> pts [a,b] >> distance d
    Distinct a b -> pts [a,b]
    NonCollinear a b c -> pts [a,b,c]
    NonZero expr -> validateExpr scope expr
    Positive expr -> validateExpr scope expr
    NonNegative expr -> validateExpr scope expr

validateScene :: SceneSpec -> Either String ()
validateScene sc = do
  let unique names = length (nub names) == length names
      validRange (UncPoint _ (l,r,b,t)) = l <= r && b <= t
      validRange (UncScalar _ (l,r)) = l <= r
  finiteValues (ssInitial sc)
  finiteValues [x | Declaration _ _ (Sampled limits) _ _ <- ssScope sc, x <- limits]
  if unique (map fst (ssPointNames sc)) && unique (map fst (ssCircleNames sc))
    then pure ()
    else Left "Duplicate geometry variable name"
  if all validRange (ssUnconstrained sc) then pure () else Left "Invalid sampling range"
  mapM_ (validateConstraint (ssScope sc)) (sceneConditions sc)
  let pins = nub (concatMap fixedValues (sceneConditions sc))
  if unique (map fst pins) then pure () else Left "Conflicting fixed values"
