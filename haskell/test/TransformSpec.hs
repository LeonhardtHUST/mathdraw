module TransformSpec (testFrameBudget, testTransform) where

import Control.Monad (unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.List (isInfixOf)
import MathDraw.Plain
import MathDraw.Wire.MsgPack (MpVal (..), checkEncodedSize, encodeMp)

ensure :: String -> Bool -> IO ()
ensure msg ok = unless ok (fail ("transformBox: " ++ msg))

testFrameBudget :: IO ()
testFrameBudget = do
  let row = MpMap [("word", MpStr "画"), ("width", MpFloat 0.4), ("n", MpInt (-3))]
      exact x = do
        let n = fromIntegral (B.length (encodeMp x))
        ensure "exact frame size" (checkEncodedSize n x == Right ())
        ensure "short frame" (either (const True) (const False) (checkEncodedSize (n-1) x))
  mapM_ exact [MpArr (replicate 16 row), MpArr (replicate 65536 MpNil), MpBin (B.pack [1..200])]
  ensure "finite work for an infinite replacement"
    (either (const True) (const False) (checkEncodedSize 2048 (MpArr (repeat row))))

glass :: Draw Box2D
glass = do
  let vertices = [(x,y,1) | y <- [-1,1], x <- [-1,1]]
      normals = replicate 4 (0,0,1)
      cam = CameraSpec (0,0,6) (0,0,0) 35 (Just 2) Nothing Nothing
      view = defaultView { viewCamera = cam }
      redPen = StrokeStyle (rgb 1 0 0) 2 [7,3] JoinRound CapRound 4
      material = defaultMaterial { matBaseColor = rgba 0 1 0 0.5, matSpecular = 0 }
      line y = seg3d redPen (Just (InScene redPen)) (-1.6,y,0) (1.6,y,0)
  grid <- meshParamSurface (ParamGridSpec 2 2 (0,1) (0,1) vertices normals False False)
  let scene = meshNode grid material (SilhouetteSpec Nothing Nothing) <> line 0.3 <> line (-0.3)
  panel <- renderScene view (Viewport 180 140) scene
  pure (hcat [panel, strutX 8, panel])

target :: Selection
target = allOf [atPanel [2], fromNode (CurveAt 1), roles [CurveRole], hiddenInScene, formIs StrokeForm]

blue :: PaintView -> Either DrawError Edit
blue v = case viewPath v of
  Just item | Just pen <- pathStroke item, viewSource v == CurveAt 1, viewPanel v == [2],
              viewRole v == CurveRole, viewPen v == InScenePen, viewPhase v == 0,
              fst (viewArc v) > 0, viewStart v == JoinEnd, viewEnd v == JoinEnd,
              viewBand v == Nothing, strokeDash pen == [7,3] ->
    Right (Replace [item { pathStroke = Just pen { strokeColor = rgb 0 0 1 } }])
  _ -> Left (DrawError "BAD_TARGET" (show v))

checkFailure :: Session -> Box2D -> (String, BoxTransform) -> IO ()
checkFailure session box (code, program) = do
  result <- runInSession session (transformBox program box)
  case result of
    Left (DrawError key reason) -> do
      ensure (code ++ " got " ++ key ++ " " ++ reason) (key == code)
      when (code == "EXPECTED") (ensure "source in error" ("panel [2] CurveAt 1" `isInfixOf` reason))
    Right _ -> fail ("expected transform failure " ++ code)

testTransform :: FilePath -> FilePath -> IO ()
testTransform sock dir = do
  let path name = dir ++ "/transform-" ++ name ++ ".svg"
      change = rewrite target blue
      bad = rewrite (allOf [fromNode (CurveAt 1), hiddenPen]) $ \v ->
        if viewPanel v == [2] then Left (DrawError "EXPECTED" "stop") else Right (Replace [])
      huge = rewrite target $ \_ -> Right (Replace (repeat (Path2DItem [MoveTo (1,2),LineTo (1,3)]
              Nothing FillNonZero (Just (StrokeStyle (rgb 1 0 0) 1 [] JoinRound CapRound 4)))))
      failCases =
        [ ("EXPECTED", bad)
        , ("TRANSFORM_CALLBACK_ERROR", rewrite target (\_ -> error "pen failed"))
        , ("TRANSFORM_BUDGET_EXCEEDED", withTransformBudget 65536 huge)
        , ("TRANSFORM_BUDGET_EXCEEDED", withTransformBudget 0 change <> withTransformBudget 65536 change)
        , ("INVALID_TRANSFORM_INPUT", rewrite (formIs MeshForm) (const (Right Keep)))
        ]
  result <- withSession sock $ \session -> do
    original <- runInSession session glass
    case original of
      Left e -> pure (Left e)
      Right box -> do
        mapM_ (checkFailure session box) failCases
        runInSession session $ do
          shipoutSvg (path "input") defaultSvgSpec box
          transformBox (withTransformBudget 0 mempty) box >>= shipoutSvg (path "identity") defaultSvgSpec
          let edits = rewrite (anyOf []) (\_ -> error "empty match") <> change
              inspect v | Just item <- viewPath v, Just pen <- pathStroke item,
                          strokeColor pen == rgb 0 0 1, not (null (viewDerived v)) = Right Keep
                        | otherwise = Left (DrawError "STALE" (show v))
          changed <- transformBox (withTransformBudget 65536 (edits <> rewrite target inspect)) box
          shipoutSvg (path "right") defaultSvgSpec changed
          _ <- shipoutPdf (dir ++ "/transform-right.pdf") (PdfSpec PdfOutlines Nothing) changed
          transformBox edits box >>= transformBox (rewrite target inspect) >>= shipoutSvg (path "twice") defaultSvgSpec
          shipoutSvg (path "again") defaultSvgSpec box
  ensure (show result) (result == Right ())
  input <- B.readFile (path "input")
  out <- B.readFile (path "right")
  let same x name = B.readFile (path name) >>= ensure name . (== x)
      needle = BC.pack "#0000ff"
      (before,after) = B.breakSubstring needle out
  mapM_ (same input) ["identity","again"]
  same out "twice"
  ensure "exactly one changed hidden span" (not (B.null after) && B.length before > B.length out `div` 2
    && not (needle `B.isInfixOf` B.drop 1 after) && not (needle `B.isInfixOf` input))
