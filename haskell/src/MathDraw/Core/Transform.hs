-- Pure selectors and pen functions. One scoped transaction owns all replies.
module MathDraw.Core.Transform where

import Control.Exception (SomeAsyncException, SomeException, evaluate, fromException, tryJust)
import Control.Monad ((>=>))
import Data.Word (Word64)
import MathDraw.Core.Encode
import MathDraw.Core.Layout (Box2D (..))
import MathDraw.Core.Session (boxResources, rpcDraw, withScope)
import MathDraw.Core.Types
import MathDraw.Core.Wire (decodePathCmd, decodePoint2, decodeProfileRegion, expectArr)
import MathDraw.Wire.MsgPack

parseDiagram :: MpVal -> Either String Box2D
parseDiagram val = do
  d <- expectMap val
  kind <- lookupKey "kind" d >>= expectStr
  case kind of
    "Panel" -> Panel2D <$> (lookupKey "id" d >>= expectUInt)
                       <*> (lookupKey "width_pt" d >>= expectDouble)
                       <*> (lookupKey "height_pt" d >>= expectDouble)
    "HCat"  -> HCat2D <$> (lookupKey "items" d >>= expectArr >>= mapM parseDiagram)
    "VCat"  -> VCat2D <$> (lookupKey "items" d >>= expectArr >>= mapM parseDiagram)
    "StrutX" -> StrutX2D <$> (lookupKey "width_pt" d >>= expectDouble)
    "StrutY" -> StrutY2D <$> (lookupKey "height_pt" d >>= expectDouble)
    _ -> Left ("Unexpected diagram kind: " ++ kind)

data SourceNode = MeshAt Int | CurveAt Int | WrappedAt Int | LabelAt Int
                | MarkerAt Int | OverlayAt Int | PanelRoot
  deriving (Show, Eq)

data PaintRole = SurfaceRole | OutlineRole | EdgeRole | CurveRole | MarkerRole
               | DecalRole | LabelRole | OverlayRole | BackgroundRole | FrameRole
  deriving (Show, Eq, Enum, Bounded)

data PaintForm = MeshForm | StrokeForm | FillForm | BandForm | StampForm | RasterForm
  deriving (Show, Eq, Enum, Bounded)

data PenClass = NoPen | VisiblePen | InScenePen | AboveFillsPen
  deriving (Show, Eq, Enum, Bounded)

data Endpoint = NaturalEnd | ClosedEnd | ClippedEnd | OccludedEnd | ArrowEnd | JoinEnd
  deriving (Show, Eq, Enum, Bounded)

data BandView = BandView
  { bandLevel :: Int
  , bandLevels :: Int
  , bandRange :: (Double, Double)
  , bandColor :: Color
  , bandFillRule :: FillRule
  , bandRegions :: [ProfileRegion]
  } deriving (Show, Eq)

data Content = Path Path2DItem | Band BandView deriving (Show, Eq)

data PaintView = PaintView
  { viewSource :: SourceNode
  , viewRole :: PaintRole
  , viewPen :: PenClass
  , viewForm :: PaintForm
  , viewPanel :: [Int]
  , viewStack :: [Int]
  , viewChild :: [Int]
  , viewDerived :: [Int]
  , viewStart :: Endpoint
  , viewEnd :: Endpoint
  , viewArc :: (Double, Double)
  , viewPhase :: Double
  , viewStrokeId :: Word64
  , content :: Content
  } deriving (Show, Eq)

viewPath :: PaintView -> Maybe Path2DItem
viewPath v = case content v of
  Path p -> Just p
  Band _ -> Nothing

viewBand :: PaintView -> Maybe BandView
viewBand v = case content v of
  Band b -> Just b
  Path _ -> Nothing

data Edit = Keep | Replace [Path2DItem] deriving (Show, Eq)
type Brush = PaintView -> Either DrawError Edit
data Step = Step (Either DrawError MpVal) (Maybe Brush)
data BoxTransform = Program (Maybe Word64) [Step]
newtype Selection = Selection (Either DrawError MpVal)

instance Semigroup BoxTransform where
  Program a xs <> Program b ys = Program (minimumLimit a b) (xs ++ ys)

instance Monoid BoxTransform where
  mempty = Program Nothing []

minimumLimit :: Maybe Word64 -> Maybe Word64 -> Maybe Word64
minimumLimit Nothing b = b
minimumLimit a Nothing = a
minimumLimit (Just a) (Just b) = Just (min a b)

withTransformBudget :: Word64 -> BoxTransform -> BoxTransform
withTransformBudget n (Program cap steps) = Program (minimumLimit (Just n) cap) steps

type Fields = [(String, MpVal)]

tag :: String -> Fields -> MpVal
tag name entries = MpMap (("kind", MpStr name) : entries)

selection :: Selection -> Either DrawError MpVal
selection (Selection s) = s

combine :: String -> [Selection] -> Selection
combine name xs = Selection $ do
  items <- mapM selection xs
  pure (tag name [("items", MpArr items)])

allOf, anyOf :: [Selection] -> Selection
allOf = combine "All"
anyOf = combine "Any"

exceptFor :: Selection -> Selection
exceptFor s = Selection $ do
  item <- selection s
  pure (tag "Except" [("item", item)])

invalid :: String -> Either DrawError a
invalid = Left . DrawError "INVALID_TRANSFORM_INPUT"

indices :: String -> [Int] -> Selection
indices name xs = Selection $
  if any (< 0) xs
  then invalid (name ++ " requires nonnegative indices")
  else Right (tag name [("path", MpArr (map MpInt xs))])

atPanel, atStack, atChild :: [Int] -> Selection
atPanel = indices "Panel"
atStack = indices "Stack"
atChild = indices "Child"

fromNode :: SourceNode -> Selection
fromNode node = Selection $ do
  source <- case node of
    PanelRoot -> pure (tag "Panel" [])
    MeshAt i -> at "Mesh" i
    CurveAt i -> at "Curve" i
    WrappedAt i -> at "Wrapped" i
    LabelAt i -> at "Label" i
    MarkerAt i -> at "Marker" i
    OverlayAt i -> at "Overlay" i
  pure (tag "Node" [("node", source)])
  where
    at k i | i < 0 = invalid (k ++ " requires a nonnegative index")
           | otherwise = Right (tag k [("index", MpInt i)])

roleName :: PaintRole -> String
roleName r = case r of
  SurfaceRole -> "Surface"
  OutlineRole -> "Outline"
  EdgeRole -> "Edge"
  CurveRole -> "Curve"
  MarkerRole -> "Marker"
  DecalRole -> "Decal"
  LabelRole -> "Label"
  OverlayRole -> "Overlay"
  BackgroundRole -> "Background"
  FrameRole -> "Frame"

formName :: PaintForm -> String
formName f = case f of
  MeshForm -> "Mesh"
  StrokeForm -> "Stroke"
  FillForm -> "Fill"
  BandForm -> "Band"
  StampForm -> "Stamp"
  RasterForm -> "Raster"

penName :: PenClass -> String
penName NoPen = "None"
penName VisiblePen = "Visible"
penName InScenePen = "InScene"
penName AboveFillsPen = "AboveFills"

endName :: Endpoint -> String
endName NaturalEnd = "Natural"
endName ClosedEnd = "Closed"
endName ClippedEnd = "Clipped"
endName OccludedEnd = "Occluded"
endName ArrowEnd = "Arrow"
endName JoinEnd = "Join"

roles :: [PaintRole] -> Selection
roles rs = Selection (Right (tag "Roles" [("roles", MpArr (map (MpStr . roleName) rs))]))

formIs :: PaintForm -> Selection
formIs f = Selection (Right (tag "Form" [("form", MpStr (formName f))]))

penIs :: PenClass -> Selection
penIs p = Selection (Right (tag "Pen" [("pen", MpStr (penName p))]))

visiblePen, hiddenPen, hiddenInScene, hiddenAboveFills :: Selection
visiblePen = penIs VisiblePen
hiddenPen = anyOf [hiddenInScene, hiddenAboveFills]
hiddenInScene = penIs InScenePen
hiddenAboveFills = penIs AboveFillsPen

operation :: String -> Selection -> Fields -> Maybe Brush -> BoxTransform
operation name sel params brush = Program Nothing [Step request brush]
  where
    request = do
      s <- selection sel
      pure (tag name (("select", s) : params))

keepOnly :: Selection -> BoxTransform
keepOnly s = operation "KeepOnly" s [] Nothing

makeBands :: Selection -> IsoBandSpec -> BoxTransform
makeBands s spec
  | isoBands spec < 1 = Program Nothing [Step (invalid "bands must be positive") Nothing]
  | otherwise = operation "MakeBands" s [("spec", encBandSpec spec)] Nothing

makeContours :: Selection -> ContourSpec -> BoxTransform
makeContours s spec
  | clLevels spec < 1 = Program Nothing [Step (invalid "levels must be positive") Nothing]
  | otherwise = operation "MakeContours" s [("spec", encContourSpec spec)] Nothing

simplifyPaths :: Selection -> RdoProfile -> BoxTransform
simplifyPaths s profile = operation "SimplifyPaths" s [("profile", encRdoProfile profile)] Nothing

rewrite :: Selection -> (PaintView -> Either DrawError Edit) -> BoxTransform
rewrite s brush = operation "Rewrite" s [] (Just brush)

field :: Fields -> String -> (MpVal -> Either String a) -> Either String a
field m key parse = lookupKey key m >>= parse

int :: MpVal -> Either String Int
int val = do
  x <- expectUInt val
  if x > fromIntegral (maxBound :: Int) then Left "index out of range" else Right (fromIntegral x)

named :: (Bounded a, Enum a) => (a -> String) -> MpVal -> Either String a
named name = expectStr >=> choice [(name v, v) | v <- [minBound .. maxBound]]

choice :: [(String, a)] -> String -> Either String a
choice table key = maybe (Left ("unexpected tag " ++ key)) Right (lookup key table)

decodeSource :: MpVal -> Either String SourceNode
decodeSource val = do
  m <- expectMap val
  kind <- field m "kind" expectStr
  let nodes = [("Mesh", MeshAt), ("Curve", CurveAt), ("Wrapped", WrappedAt), ("Label", LabelAt),
               ("Marker", MarkerAt), ("Overlay", OverlayAt)]
  if kind == "Panel" then Right PanelRoot else choice nodes kind <*> field m "index" int

decodeColor :: MpVal -> Either String Color
decodeColor val = do
  m <- expectMap val
  let ch key = field m key expectDouble
  Color <$> ch "r" <*> ch "g" <*> ch "b" <*> ch "a"

decodeRule :: MpVal -> Either String FillRule
decodeRule = expectStr >=> choice [("NonZero", FillNonZero), ("EvenOdd", FillEvenOdd)]

decodeStroke :: MpVal -> Either String StrokeStyle
decodeStroke val = do
  m <- expectMap val
  let joins = [("Miter", JoinMiter), ("Round", JoinRound), ("Bevel", JoinBevel)]
      caps = [("Butt", CapButt), ("Round", CapRound), ("Square", CapSquare)]
  StrokeStyle <$> field m "color" decodeColor <*> field m "width_pt" expectDouble
              <*> field m "dash_pt" (expectArr >=> mapM expectDouble)
              <*> field m "line_join" (expectStr >=> choice joins)
              <*> field m "line_cap" (expectStr >=> choice caps)
              <*> field m "miter_limit" expectDouble

decodeContent :: MpVal -> Either String Content
decodeContent val = do
  tagged <- expectMap val
  kind <- field tagged "kind" expectStr
  m <- field tagged "data" expectMap
  let nullable _ MpNil = Right Nothing
      nullable parse raw = Just <$> parse raw
  case kind of
    "Path" -> fmap Path $ Path2DItem
      <$> field m "cmds" (expectArr >=> mapM decodePathCmd)
      <*> field m "fill" (nullable decodeColor) <*> field m "fill_rule" decodeRule
      <*> field m "stroke" (nullable decodeStroke)
    "Band" -> fmap Band $ BandView
      <$> field m "level" int <*> field m "levels" int <*> field m "range" decodePoint2
      <*> field m "color" decodeColor <*> field m "rule" decodeRule
      <*> field m "regions" (expectArr >=> mapM decodeProfileRegion)
    _ -> Left ("unexpected paint content " ++ kind)

decodeView :: MpVal -> Either String (Word64, PaintView)
decodeView val = do
  m <- expectMap val
  src <- field m "source" expectMap
  let path = expectArr >=> mapM int
  view <- PaintView <$> field src "node" decodeSource <*> field src "role" (named roleName)
           <*> field src "pen" (named penName) <*> field m "form" (named formName)
           <*> field m "panel" path <*> field m "stack" path <*> field src "child" path
           <*> field src "derived" path <*> field m "start" (named endName)
           <*> field m "end" (named endName) <*> field m "arc" decodePoint2
           <*> field m "phase" expectDouble <*> field m "stroke_id" expectUInt
           <*> field m "content" decodeContent
  ident <- field m "id" expectUInt
  pure (ident, view)

data Response = Done Box2D | Items Word64 Int [(Word64, PaintView)]

response :: Fields -> Either String Response
response m = do
  status <- field m "status" expectStr
  case status of
    "Done" -> Done <$> field m "diagram" parseDiagram
    "Items" -> Items <$> field m "token" expectUInt <*> field m "step" int
                     <*> field m "items" (expectArr >=> mapM decodeView)
    _ -> Left ("unexpected transform status " ++ status)

encodeResult :: Word64 -> Edit -> MpVal
encodeResult ident edit = MpMap [("id", MpUInt ident), ("edit", result)]
  where
    result = case edit of
      Keep -> tag "Keep" []
      Replace paths -> tag "Replace" [("paths", MpArr (map encPath2DItem paths))]

applyBrush :: Int -> Brush -> (Word64, PaintView) -> Either DrawError MpVal
applyBrush step brush (ident, view) = case brush view of
  Right edit -> Right (encodeResult ident edit)
  Left (DrawError code msg) -> Left (DrawError code (location ++ msg))
  where
    location = "operation " ++ show step ++ " panel " ++ show (viewPanel view)
      ++ " " ++ show (viewSource view) ++ " item " ++ show ident ++ ": "

-- Force the callback and all coordinates before writing a new frame. An
-- exception in a pure brush can then unwind just this lexical scope.
checkedReply :: Maybe Word64 -> Either DrawError MpVal -> Draw MpVal
checkedReply limit program = Draw $ \_ -> do
  result <- tryJust synchronous (evaluate checked)
  pure (either (Left . DrawError "TRANSFORM_CALLBACK_ERROR" . show) id result)
  where
    checked = do
      payload <- program
      let bytes = maybe frameLimit (min frameLimit) limit
      case checkEncodedSize bytes payload of
        Left msg -> Left (DrawError (if bytes < frameLimit then "TRANSFORM_BUDGET_EXCEEDED" else "RPC_LIMIT") msg)
        Right () -> Right payload
    synchronous :: SomeException -> Maybe SomeException
    synchronous e = case fromException e :: Maybe SomeAsyncException of
      Just _ -> Nothing
      Nothing -> Just e

transformBox :: BoxTransform -> Box2D -> Draw Box2D
transformBox (Program limit steps) box = case mapM request steps of
  Left err -> drawError err
  Right ops -> withScope (TransferToParent boxResources) (exchange (start ops))
  where
    request (Step value _) = value
    start ops = envelope (tag "Start"
      [("diagram", encBox2D box), ("operations", MpArr ops), ("budget", maybe MpNil MpUInt limit)])
    envelope action = MpMap [("op", MpStr "TransformBox"), ("action", action)]
    exchange payload = do
      reply <- rpcDraw payload response
      case reply of
        Done result -> pure result
        Items token step views -> case drop step steps of
          Step _ (Just brush) : _ -> checkedReply limit (resume token step views brush) >>= exchange
          _ -> drawError (DrawError "INVALID_TRANSFORM_EDIT" ("unexpected step " ++ show step))
    resume token step views brush = do
      edits <- mapM (applyBrush step brush) views
      pure (envelope (tag "Resume" [("token", MpUInt token), ("step", MpInt step), ("edits", MpArr edits)]))
