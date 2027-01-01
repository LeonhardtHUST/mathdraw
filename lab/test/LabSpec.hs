-- Unit and live-daemon integration tests for MathDraw.Lab.
module Main (main) where

import NumericalContracts (runNumericalContracts)

import Regressions (runRegressions)
import Control.Exception (bracket)
import Control.Monad (unless, void)
import qualified Data.ByteString as BS
import Data.List (isInfixOf)
import qualified MathDraw.Core as C
import qualified MathDraw.Core.Dual as D
import MathDraw.Lab
import qualified MathDraw.Lab.Internal.LabelPlacer as LP
import MathDraw.Lab.Internal.Diagnostic
import MathDraw.Lab.Internal.Mat4
import MathDraw.Lab.Internal.Plot2D
import qualified MathDraw.Lab.Picture as Pic
import MathDraw.Lab.Runner (daemonSocketFromEnv, defaultMdvaSpec, exportAnimMdva, exportAnimMdvaPar, exportFigure, wrapMdvaHtml)
import System.Directory (createDirectory, doesFileExist, getTemporaryDirectory, removeDirectoryRecursive, removeFile)
import System.Exit (exitFailure)
import System.Environment (lookupEnv)
import System.IO (hClose, hPutStrLn, openTempFile, stderr)

assertEq :: (Eq a, Show a) => String -> a -> a -> IO ()
assertEq name expected actual =
  if expected == actual
    then putStrLn ("  [PASS] " ++ name)
    else do
      hPutStrLn stderr ("  [FAIL] " ++ name ++ ": expected " ++ show expected ++ ", got " ++ show actual)
      exitFailure

assertTrue :: String -> Bool -> IO ()
assertTrue name cond =
  if cond
    then putStrLn ("  [PASS] " ++ name)
    else do
      hPutStrLn stderr ("  [FAIL] " ++ name)
      exitFailure

runPurePlotTests :: IO ()
runPurePlotTests = do
  putStrLn "Running pure Plot2D tests..."
  let doms = splitDomainByBreaks (-4.0, 4.0) [-2.0, 2.0] 1.0e-3
  assertEq "splitDomainByBreaks count" 3 (length doms)
  assertEq "splitDomainByBreaks invalid" [] (splitDomainByBreaks (2.0, 2.0) [] 1.0e-3)
  let segs = sampleFunctionSegments defaultSampleConfig (\x -> 1.0 / (x * x - 4.0)) (-4.5, 4.5) [-2.0, 2.0] (Just (-3.5, 3.5))
  assertTrue "discontinuous pole produces >= 3 segments" (length segs >= 3)
  let noBridge = all (\seg -> all (\((x0, _), (x1, _)) -> not ((x0 < -2.0 && x1 > -2.0) || (x0 < 2.0 && x1 > 2.0))) (zip seg (drop 1 seg))) segs
  assertTrue "no segment crosses poles at +/-2" noBridge
  let flatRange = inferYRange [[(0.0, 5.0), (1.0, 5.0)]]
  assertTrue "constant function padded y-range" (fst flatRange < 5.0 && snd flatRange > 5.0)
  let ticks = niceTicks (-3.0, 3.0) 6
  assertTrue "niceTicks includes 0" (0.0 `elem` ticks)
  let b = PlotBounds (-1.0) 1.0 (-1.0) 1.0
      clipped = clipPolylineToRect b [(-2.0, 0.0), (2.0, 0.0)]
  assertEq "clipPolylineToRect horizontal" [[(-1.0, 0.0), (1.0, 0.0)]] clipped

runPureMat4Tests :: IO ()
runPureMat4Tests = do
  putStrLn "Running pure Mat4 & Transform3D tests..."
  let t = translate3d (1.0, 0.0, 0.0)
      r = rotate3d AxisZ (pi / 2.0)
      tr = transformMatrix (compose3d t r)
      rt = transformMatrix (compose3d r t)
      pTR = applyMat4Point tr (0.0, 0.0, 0.0)
      pRT = applyMat4Point rt (0.0, 0.0, 0.0)
  assertTrue "translate-then-rotate moves origin to (0,1,0)"
    (abs (fst3 pTR) < 1.0e-9 && abs (snd3 pTR - 1.0) < 1.0e-9)
  assertTrue "rotate-then-translate moves origin to (1,0,0)"
    (abs (fst3 pRT - 1.0) < 1.0e-9 && abs (snd3 pRT) < 1.0e-9)
  assertTrue "T*R /= R*T" (pTR /= pRT)
  let m = transformMatrix (mirror3d (1.0, 0.0, 0.0))
  assertTrue "mirror3d has negative determinant" (det3 m < -0.99)
  let pMir = applyMat4Point m (2.0, 3.0, 4.0)
  assertTrue "mirror3d reflects X" (abs (fst3 pMir + 2.0) < 1.0e-9 && abs (snd3 pMir - 3.0) < 1.0e-9)
  let (_, _, _, d) = planeZ 1.5
  assertTrue "planeZ 1.5 has d = -1.5" (abs (d + 1.5) < 1.0e-12)
  where
    fst3 (x, _, _) = x
    snd3 (_, y, _) = y

runGroup3PureTests :: IO ()
runGroup3PureTests = do
  putStrLn "Running Group 3 pure Diagnostic, Dual, Style, and Annotation tests..."
  let theme = defaultTheme2D { stLineJoin = Set C.JoinMiter, stLineCap = Set C.CapSquare, stMiterLimit = Set 20 }
      local = emptyStyle { stLineCap = Set C.CapButt }
      cleared = emptyStyle { stLineJoin = Clear, stMiterLimit = Clear }
      resolve s = rsStroke (resolveStyle theme s)
  assertEq "inherit join and override cap" (Just (C.StrokeStyle inkBlack 1.2 [] C.JoinMiter C.CapButt 20)) (resolve local)
  assertEq "clear join and limit" (Just ((strokeOf inkBlack 1.2) { C.strokeLineCap = C.CapSquare })) (resolve cleared)
  assertTrue "reject invalid limit" (case validateStyle (theme {stMiterLimit = Set 0}) of
    Left _ -> True
    Right _ -> False)

  -- 1. Two identical calls on different lines report different source line numbers.
  let origA = captureOrigin "op"
      origB = captureOrigin "op"
  assertTrue "different source lines produce distinct SourceOrigin.soLine" (soLine origA /= soLine origB)
  assertEq "same file for both origins" (soFile origA) (soFile origB)

  -- 2. Core.Dual first-order derivative matches analytical f'(x) for Work 07.
  let fDual x = D.constD 0.65 * sin (D.constD 1.2 * x) + D.constD 0.18 * x * x + D.constD 0.55
      x0 = 1.4
      dVal = D.dualDeriv (fDual (D.Dual x0 1.0))
      exact = 0.65 * 1.2 * cos (1.2 * x0) + 0.36 * x0
  assertTrue "Core.Dual matches analytical tangent slope" (abs (dVal - exact) < 1.0e-12)

  -- 3. Deterministic 3-stage annotation placement avoids colliding two labels at the same anchor.
  let fakeAsset = undefined :: C.Asset2D
      m1 = MeasuredLabel fakeAsset 40.0 14.0 inkBlack
      m2 = MeasuredLabel fakeAsset 40.0 14.0 crimsonRed
      bounds = Rect2D 0.0 0.0 240.0 180.0
      placed1 = placeLabels bounds [] [LabelSpec (100.0, 90.0) m1 8.0 False, LabelSpec (100.0, 90.0) m2 8.0 False]
      placed2 = placeLabels bounds [] [LabelSpec (100.0, 90.0) m1 8.0 False, LabelSpec (100.0, 90.0) m2 8.0 False]
  assertEq "placeLabels deterministic across repeats" (map plRect placed1) (map plRect placed2)
  case placed1 of
    [p1, p2] ->
      assertTrue "co-located labels separated with zero overlap" (rectsOverlapArea (plRect p1) (plRect p2) < 1.0e-9)
    _ -> hPutStrLn stderr "  [FAIL] unexpected label count" >> exitFailure

runLiveDaemonTests :: FilePath -> IO ()
runLiveDaemonTests sock = do
  tmp <- getTemporaryDirectory
  let reserve = do
        (name,h) <- openTempFile tmp "mathdraw-lab"
        hClose h
        removeFile name
        createDirectory name
        pure (name ++ "/")
  bracket reserve removeDirectoryRecursive $ \dir -> do
    runScopeTests sock dir
    runRigTests sock dir
    runInkTests sock dir
    runMeshAndFrameTests sock dir
    runFieldTests sock
    runPictureLiveTests sock dir

runScopeTests :: FilePath -> FilePath -> IO ()
runScopeTests sock dir = do
  putStrLn "Running live-daemon scope, error, and 3D contract tests..."
  resReleased <- C.runMathDraw sock $ do
    staleBox <- C.withScope C.ReleaseAll $
      plot sin (-1.0, 1.0) |> withViewport 120.0 90.0 |> render2d
    void (C.shipoutPdf (dir ++ "lab_stale_should_fail.pdf") (C.PdfSpec C.PdfPreferEmbedded Nothing) staleBox)
  case resReleased of
    Left _ -> putStrLn "  [PASS] untransferred ReleaseAll handle rejected outside scope"
    Right () -> hPutStrLn stderr "  [FAIL] untransferred ReleaseAll handle unexpectedly succeeded" >> exitFailure

  let nestedPdf = dir ++ "lab_test_nested.pdf"
      f1 = plot sin (-2.0, 2.0) |> withAxes |> withViewport 140.0 100.0 |> render2d
      f2 = plot cos (-2.0, 2.0) |> withAxes |> withViewport 140.0 100.0 |> render2d
  resNested <- exportFigure sock nestedPdf (gridSepM 2 8.0 8.0 [f1, f2])
  case resNested of
    Right () -> do
      exists <- doesFileExist nestedPdf
      assertTrue "nested gridSepM exported PDF" exists
      unless (not exists) (removeFile nestedPdf)
    Left err -> hPutStrLn stderr ("  [FAIL] nested gridSepM failed: " ++ show err) >> exitFailure

  resErr <- exportFigure sock (dir ++ "lab_invalid_plot.pdf") (plot sin (3.0, 1.0) |> render2d)
  case resErr of
    Left (C.DrawError code msg) -> do
      assertEq "invalid plot error code" "LAB_INVALID_PLOT2D" code
      assertTrue "invalid plot error includes LabSpec.hs location" ("LabSpec.hs:" `isInfixOf` msg)
    Right () -> hPutStrLn stderr "  [FAIL] invalid plot range unexpectedly succeeded" >> exitFailure

  -- Required 3D material rejects noFill (Clear) rather than turning transparent.
  resNoFill3D <- C.runMathDraw sock $
    resolveMaterial3D (matteMaterial steelBlue) noFill
  case resNoFill3D of
    Left (C.DrawError code _) -> assertEq "noFill rejected on 3D material" "LAB_INVALID_STYLE" code
    Right _ -> hPutStrLn stderr "  [FAIL] noFill unexpectedly allowed on 3D material" >> exitFailure

  resMirrorBool <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $ do
      let baseCyl = cylinder 0.8 (-1.0, 1.0)
          mirrored = transformShape (mirror3d (1.0, 0.0, 0.0)) baseCyl
          cutter = transformShape (translate3d (0.4, 0.0, 0.0)) (sphere 0.5)
          diffed = differenceWith defaultBoolSpec cutter mirrored
      _ <- scene3d [solid (matteMaterial steelBlue) (silhouetteOutline 0.5) diffed]
           |> render3d (defaultView (4.0, -4.0, 2.0) (0.0, 0.0, 0.0)) (C.Viewport 160.0 160.0)
      pure ()
  case resMirrorBool of
    Right () -> putStrLn "  [PASS] mirrored mesh boolean succeeds with valid orientation"
    Left err -> hPutStrLn stderr ("  [FAIL] mirrored mesh boolean failed: " ++ show err) >> exitFailure

  resMiss <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $
      withSplit defaultSplitSpec (planeCutter (planeZ 5.0)) (sphere 1.0) $ \negH posH ->
        scene3d
          [ solid (matteMaterial steelBlue) (silhouetteOutline 0.5) negH
          , solid (matteMaterial warmAmber) (silhouetteOutline 0.5) posH
          ]
          |> render3d (defaultView (4.0, -4.0, 2.0) (0.0, 0.0, 0.0)) (C.Viewport 160.0 160.0)
  case resMiss of
    Right _ -> putStrLn "  [PASS] miss-plane split honors Core empty-half contract"
    Left err -> hPutStrLn stderr ("  [FAIL] miss-plane split failed: " ++ show err) >> exitFailure

runRigTests :: FilePath -> FilePath -> IO ()
runRigTests sock dir = do
  -- MDVA v1.1 streaming export via shipoutRigMdva (PreparedRig + Timeline)
  let mdvaOut = dir ++ "lab_rig_anim_test.mdva"
  resMdva <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $ do
      rig <- prepareRig
        [ NamedSolid "orb" (sphere 0.8) (matteMaterial steelBlue) (silhouetteOutline 0.5) ]
        []
      let tl = defaultTimeline 3 1.0
          viewAt _ = defaultView (4.0, -4.0, 2.0) (0.0, 0.0, 0.0)
          vp = C.Viewport 120.0 90.0
          upsAt t = [FrameUpdate "orb" (Just (translate3d (0.5 * t, 0.0, 0.0))) Nothing]
      shipoutRigMdva mdvaOut (defaultMdvaSpec 30) rig tl viewAt vp upsAt
  case resMdva of
    Right rep -> do
      assertEq "MDVA frame count" 3 (C.animFrameCount rep)
      assertTrue "MDVA file bytes > 0" (C.animTotalFileBytes rep > 0)
      assertTrue "MDVA file exists on disk" =<< doesFileExist mdvaOut
    Left err -> hPutStrLn stderr ("  [FAIL] shipoutRigMdva failed: " ++ show err) >> exitFailure

  -- MDVA abort on mid-stream frame error preserves pre-existing target file
  let sentinelPath = dir ++ "lab_mdva_sentinel_test.mdva"
  writeFile sentinelPath "SENTINEL-KEEP"
  resAbort <- exportAnimMdva sock sentinelPath (defaultMdvaSpec 30) 3 $ \k ->
    if k == 1
      then C.drawError (C.DrawError "TEST_ABORT" "deliberate mid-stream failure")
      else plot sin (0.0, 3.14) |> render2d
  case resAbort of
    Left (C.DrawError code _) -> do
      assertEq "mid-stream abort preserves error code" "TEST_ABORT" code
      kept <- readFile sentinelPath
      assertEq "mid-stream abort preserves existing target" "SENTINEL-KEEP" kept
    Right _ -> hPutStrLn stderr "  [FAIL] mid-stream abort unexpectedly succeeded" >> exitFailure


-- A linear field with a hole, a dark island and a separate white patch.
-- The orthographic camera maps one world unit to one physical point.
inkFixture :: C.Draw C.Box2D
inkFixture = do
  let rect x y u v = [(x,y),(u,y),(u,v),(x,v)]
      strips = [rect 8 32 14 96, rect 14 32 24 56, rect 14 76 24 96, rect 24 32 88 96,
                rect 104 40 120 88, rect 132 40 152 88]
      pts = concat strips
      vertices = [(x-80,y-56,0) | (x,y) <- pts]
      faces = [[i,i+1,i+2,i+3] | i <- [0,4 .. length pts - 4]]
      gray x | x >= 132 = 1
             | x >= 104 = 0
             | otherwise = (x-8)/80
      palette = [(g,g,g) | (x,_) <- pts, let g = gray x]
      material = (matteMaterial (rgba 1 1 1 0.5)) {C.matSpecular=0, C.matTransparency=C.WholeObjectGroup}
      camera = C.CameraSpec (0,0,6) (0,0,0) 35 (Just 56) Nothing Nothing
      view = C.ViewSpec camera (C.LightingSpec (0,0,1) 1 0) defaultRender Nothing
      stampSpec = C.TextSpec (C.FontSpec C.BundledFont 0 []) (C.ShapingSpec [] Nothing Nothing Nothing) 12
      pen = dashedStroke (rgb 0.05 0.22 0.8) 1.4 [8,4]
      line = C.Path2DItem [C.MoveTo (6,14),C.LineTo (48,19),C.LineTo (105,14)] Nothing C.FillNonZero (Just pen)
      layer stamp = C.Overlay2DLayer Nothing C.FillNonZero 1 [C.OverlayPath line, C.OverlayStamp stamp]
  grid <- C.meshPolyhedron vertices faces >>= C.meshUpdateVertices vertices (Just palette)
  asset <- C.shapeText stampSpec "Ink" >>= C.assetGlyphRun inkBlack
  let (w,h) = C.assetSizePt asset
      stamp = C.StampedAsset2D 124 9 w h asset (Just inkBlack)
      node = C.MeshNode grid matIdentity material (C.SilhouetteSpec Nothing Nothing)
  C.renderScene view (C.Viewport 160 112) mempty {C.sceneMeshes=[node], C.sceneOverlays2d=[layer stamp]}

inkProgram :: Int -> C.BoxTransform
inkProgram seed =
  C.makeBands (C.roles [C.SurfaceRole]) (C.IsoBandSpec 4 1 C.ChannelLuminance 0 (C.RdoProfile 0 0 0))
  <> C.rewrite (C.formIs C.BandForm) (hatchShadow style)
  <> C.rewrite (C.allOf [C.roles [C.OverlayRole], C.formIs C.StrokeForm]) (sketchPen style)
  <> C.rewrite (C.allOf [C.roles [C.SurfaceRole,C.OverlayRole],C.formIs C.StrokeForm]) verify
  where
    style = (sketchPencil seed) {skHachureGap=4,skHachureWidth=1.25,skHachureAngle=0,skRoughness=1.2}
    verify v | C.viewRole v == C.SurfaceRole, C.viewDerived v == [0] = Right C.Keep
             | C.viewRole v == C.OverlayRole, C.viewDerived v `elem` [[0],[1]],
               Just p <- C.viewPath v, Just pen <- C.pathStroke p, C.strokeDash pen == [8,4] = Right C.Keep
             | otherwise = Left (C.DrawError "BAD_INK" (show v))

runInkTests :: FilePath -> FilePath -> IO ()
runInkTests sock tmp = do
  out <- lookupEnv "MATHDRAW_LAB_ARTIFACTS"
  let prefix = maybe tmp (++ "/") out ++ "ink"
      ext s = prefix ++ "." ++ s
      spec = (defaultMdvaSpec 10) {C.mdvaGopSize=4, C.mdvaPredictivePaths=True}
  result <- C.runMathDraw sock $ C.withScope C.ReleaseAll $ do
    raw <- inkFixture
    frames <- mapM (\k -> C.transformBox (inkProgram k) raw) [11,12,13,11]
    let ship (k,box) = C.shipoutSvg (prefix ++ show k ++ ".svg") C.defaultSvgSpec box
    mapM_ ship (zip [0 :: Int ..] frames)
    void (C.shipoutPdf (ext "pdf") (C.PdfSpec C.PdfPreferEmbedded Nothing) (head frames))
    C.shipoutMdva (ext "mdva") spec 4 (\k -> pure (frames !! k))
  report <- either (fail . show) pure result
  assertEq "projected ink frame count" 4 (C.animFrameCount report)
  wrapped <- wrapMdvaHtml (ext "mdva") (ext "html") (Just "Projected ink")
  assertEq "projected ink standalone HTML" (Right ()) wrapped
  svgs <- mapM (\k -> BS.readFile (prefix ++ show k ++ ".svg")) [0 :: Int .. 3]
  assertTrue "stroke seed changes selected ink only and repeats exactly"
    (head svgs == last svgs && head svgs /= svgs !! 1 && svgs !! 1 /= svgs !! 2)


runMeshAndFrameTests :: FilePath -> FilePath -> IO ()
runMeshAndFrameTests sock dir = do
  -- transformBox (IsoBands + ContourLines) + stackBoxes + 3-backend PDF/SVG/MDVA parity
  let tbPdf = dir ++ "lab_transform_box_test.pdf"
      tbSvg = dir ++ "lab_transform_box_test.svg"
      tbMdva = dir ++ "lab_transform_box_test.mdva"
      rdoP = C.RdoProfile 0.5 0.5 0.025
      surfaces = C.roles [C.SurfaceRole]
      isoSpec = C.makeBands surfaces (C.IsoBandSpec 12 0.9 (C.ChannelAutoPca 0.95) 1.5 rdoP)
        <> C.simplifyPaths (C.formIs C.StrokeForm) rdoP
      ink = C.StrokeStyle (C.Color 0.1 0.1 0.2 1.0) 0.7 [] C.JoinRound C.CapRound 4.0
      clSpec = C.makeContours surfaces (C.ContourSpec 6 1.0 C.ChannelLuminance ink Nothing (Just rdoP))
      mdvaCompact = (defaultMdvaSpec 30) { C.mdvaGopSize = 4, C.mdvaPredictivePaths = True }
  resTb <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $ do
      rawBox <- scene3d [ solid (matteMaterial steelBlue) (silhouetteOutline 0.5) (sphere 0.85) ]
                  |> render3d (defaultView (4.0, -4.0, 2.0) (0.0, 0.0, 0.0)) (C.Viewport 140.0 110.0)
      isoBox <- C.transformBox isoSpec rawBox
      clBox  <- C.transformBox clSpec rawBox
      stacked <- C.stackBoxes [isoBox, clBox]
      _ <- C.shipoutPdf tbPdf (C.PdfSpec C.PdfPreferEmbedded Nothing) stacked
      C.shipoutSvg tbSvg C.defaultSvgSpec stacked
      C.shipoutMdva tbMdva mdvaCompact 4 (\_ -> pure stacked)
  case resTb of
    Right rep -> do
      assertTrue "transformBox+stackBoxes PDF exists" =<< doesFileExist tbPdf
      assertTrue "transformBox+stackBoxes SVG exists" =<< doesFileExist tbSvg
      assertEq "transformBox+stackBoxes MDVA frames" 4 (C.animFrameCount rep)
      assertTrue "transformBox+stackBoxes MDVA bytes > 0" (C.animTotalFileBytes rep > 0)
    Left err -> hPutStrLn stderr ("  [FAIL] transformBox+stackBoxes failed: " ++ show err) >> exitFailure

  -- Layer 3: meshUpdateVertices topology reuse + VERTEX_COUNT_MISMATCH check
  let tetVerts0 = [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0)]
      tetVerts1 = [(0.0, 0.0, 0.0), (1.2, 0.1, 0.0), (0.0, 1.1, 0.0), (0.0, 0.0, 1.3)]
      tetFaces  = [[0, 2, 1], [0, 1, 3], [1, 2, 3], [2, 0, 3]]
      tetCols   = [(0.9, 0.2, 0.2), (0.2, 0.9, 0.2), (0.2, 0.2, 0.9), (0.9, 0.9, 0.2)]
  resUpd <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $ do
      base <- C.meshPolyhedron tetVerts0 tetFaces
      moved <- C.meshUpdateVertices tetVerts1 (Just tetCols) base
      C.meshBounds moved
  case resUpd of
    Right ((_, _, _), (mx, my, mz)) -> do
      assertTrue "meshUpdateVertices updates bounding box" (abs (mx - 1.2) < 1.0e-9 && abs (my - 1.1) < 1.0e-9 && abs (mz - 1.3) < 1.0e-9)
    Left err -> hPutStrLn stderr ("  [FAIL] meshUpdateVertices failed: " ++ show err) >> exitFailure

  resUpdErr <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $ do
      base <- C.meshPolyhedron tetVerts0 tetFaces
      C.meshUpdateVertices (take 3 tetVerts1) Nothing base
  case resUpdErr of
    Left (C.DrawError code _) -> assertEq "meshUpdateVertices rejects wrong vertex count" "VERTEX_COUNT_MISMATCH" code
    Right _ -> hPutStrLn stderr "  [FAIL] meshUpdateVertices unexpectedly accepted wrong vertex count" >> exitFailure

  -- Layer 2: exportAnimMdvaPar produces byte-for-byte identical MDVA to sequential exportAnimMdva
  let seqPath = dir ++ "lab_par_seq_test.mdva"
      parPath = dir ++ "lab_par_par_test.mdva"
      parSpec = defaultMdvaSpec 30
      parFrame k =
        let a = fromIntegral k * 0.25
        in scene3d [ solid (matteMaterial steelBlue) (silhouetteOutline 0.5) (sphere (0.7 + 0.05 * sin a)) ]
             |> render3d (defaultView (4.0 * cos a, -4.0 * sin a, 2.0) (0.0, 0.0, 0.0)) (C.Viewport 120.0 90.0)
  resSeq <- exportAnimMdva sock seqPath parSpec 6 parFrame
  resPar <- exportAnimMdvaPar sock parPath parSpec 6 parFrame
  case (resSeq, resPar) of
    (Right rSeq, Right rPar) -> do
      assertEq "parallel MDVA frame count" (C.animFrameCount rSeq) (C.animFrameCount rPar)
      assertEq "parallel MDVA byte size" (C.animTotalFileBytes rSeq) (C.animTotalFileBytes rPar)
      sameBytes <- (==) <$> BS.readFile seqPath <*> BS.readFile parPath
      assertTrue "parallel MDVA is byte-for-byte identical to sequential" sameBytes
    (Left e, _) -> hPutStrLn stderr ("  [FAIL] sequential MDVA baseline failed: " ++ show e) >> exitFailure
    (_, Left e) -> hPutStrLn stderr ("  [FAIL] parallel MDVA failed: " ++ show e) >> exitFailure

runFieldTests :: FilePath -> IO ()
runFieldTests sock = do
  -- Field3D & SDF3D: implicit extraction, signed field roundtrip, CapBox -> boolean, surface 0.0, budget guard
  let fSpec = C.Field3Spec 14 14 14 (-1.0, -1.0, -1.0) (1.0, 1.0, 1.0)
      capSpec = C.Field3Spec 14 14 14 (-0.6, -0.6, -0.6) (0.6, 0.6, 0.6)
      hugeSpec = C.Field3Spec 512 512 512 (-1.0, -1.0, -1.0) (1.0, 1.0, 1.0)
  resField3 <- C.runMathDraw sock $
    C.withScope C.ReleaseAll $ do
      sph <- C.meshFromImplicit fSpec 0.0 C.FieldOpen 2 (C.ImplicitEq "x^2 + y^2 + z^2 - 0.7^2")
      dists <- C.meshSignedDistance3D C.SdfWindingNumber sph [(0.0, 0.0, 0.0), (2.0, 0.0, 0.0)]
      gridBs <- C.meshSignedField3D C.SdfWindingNumber sph capSpec
      capped <- C.meshFromField3D capSpec 0.0 C.FieldCapBox gridBs
      cutter <- C.meshSphere (C.SphereSpec (0.4, 0.0, 0.0) 0.4 16 10)
      diffM <- C.meshBool (C.BoolSpec C.SolverAuto 60.0) C.BoolDifference capped cutter
      bnds <- C.meshBounds diffM
      pure (dists, bnds)
  case resField3 of
    Right (ds, _) -> do
      assertEq "meshSignedDistance3D count" 2 (length ds)
      assertTrue "meshSignedDistance3D interior negative" (head ds < -0.5)
      assertTrue "meshSignedDistance3D exterior positive" (ds !! 1 > 1.0)
      putStrLn "  [PASS] Field3D CapBox -> Manifold boolean & SDF3D roundtrip succeeded"
    Left err -> hPutStrLn stderr ("  [FAIL] Field3D/SDF3D integration failed: " ++ show err) >> exitFailure

  resBudget <- C.runMathDraw sock $
    C.meshFromImplicit hugeSpec 0.0 C.FieldOpen 0 (C.ImplicitEq "x^2 + y^2 + z^2 - 1")
  case resBudget of
    Left (C.DrawError code _) -> assertEq "Field3D rejects >128MiB budget client-side" "FIELD_BUDGET_EXCEEDED" code
    Right _ -> hPutStrLn stderr "  [FAIL] Field3D unexpectedly accepted 512^3 budget" >> exitFailure


runPictureLiveTests :: FilePath -> FilePath -> IO ()
runPictureLiveTests sock dir = do
  putStrLn "Running live-daemon MathDraw.Lab.Picture tests..."
  let scene = do
        Pic.surface [Pic.domain2 (-1.5, 1.5) (-1.5, 1.5), Pic.fill Pic.teal] (\x y -> 0.35 * x * y)
        Pic.plane [Pic.glass 0.45, Pic.fill Pic.skyBlue, Pic.extent 1.8] (0, 0, 0) (0, 0, 1)
        Pic.draw [Pic.red, Pic.thick, Pic.arrow] $ (0, 0, 0) Pic..-- (1.2, 0.8, 1.0)
        Pic.sphere [Pic.fill Pic.orange] (0, 0, 0.7) 0.28
        Pic.cylinder [Pic.fill Pic.blue] (0.8, -0.6, 0.0) (0.8, -0.6, 0.9) 0.14
        Pic.curve [Pic.navy, Pic.dashed, Pic.domain (0, pi), Pic.samples 36]
          (\t -> (cos t, sin t, 0.25 * sin (2 * t)))
        Pic.node (0, 0, 1.25) "$z = 0.35xy$"
        Pic.textNode [] (1.25, 0.85, 1.05) "v"
        Pic.rawShape [Pic.fill Pic.green, Pic.matte] (sphereAt (-0.8, -0.8, 0.3) 0.2 12 8)
      checkPdfOk name opts = do
        let out = dir ++ name ++ ".pdf"
        res <- exportFigure sock out (Pic.picture3d (Pic.size 220 170 : Pic.view 55 28 : opts) scene)
        case res of
          Left err -> fail ("Picture PDF " ++ name ++ " failed: " ++ show err)
          Right () -> do
            bytes <- BS.readFile out
            pure (BS.take 5 bytes == BS.pack [37, 80, 68, 70, 45] && BS.length bytes > 1500)
  okNative   <- checkPdfOk "pic_native" []
  okWash     <- checkPdfOk "pic_pen_and_wash" [Pic.penAndWash]
  okEngrave  <- checkPdfOk "pic_engraving" [Pic.engraving]
  okSketch   <- checkPdfOk "pic_sketch_only" [Pic.sketchOnly]
  okCompact  <- checkPdfOk "pic_compact_iso" [Pic.compactIso 6]
  okPost     <- checkPdfOk "pic_postprocess" [Pic.postProcess mempty]
  assertTrue "Picture PDF native valid and non-empty" okNative
  assertTrue "Picture PDF penAndWash valid and non-empty" okWash
  assertTrue "Picture PDF engraving valid and non-empty" okEngrave
  assertTrue "Picture PDF sketchOnly valid and non-empty" okSketch
  assertTrue "Picture PDF compactIso valid and non-empty" okCompact
  assertTrue "Picture PDF postProcess valid and non-empty" okPost

  let svgOut = dir ++ "pic_surface_num.svg"
      numFig = Pic.picture3d [Pic.size 200 160, Pic.view 45 25] $ do
        Pic.surfaceNum [Pic.domain2 (-1, 1) (-1, 1), Pic.fill Pic.amber] (\x y -> 0.25 * (x * x - y * y))
        Pic.nodeWith [Pic.fontSize 10, Pic.offset2d 4 4, Pic.ink] (0, 0, 0.4) "$x^2 - y^2$"
  svgRes <- exportFigure sock svgOut numFig
  case svgRes of
    Left err -> fail ("Picture SVG surfaceNum failed: " ++ show err)
    Right () -> do
      bytes <- BS.readFile svgOut
      assertTrue "Picture SVG non-empty" (BS.length bytes > 500)

  badSize <- C.runMathDraw sock (Pic.picture3d [Pic.size (-10) 100] (Pic.sphere [] (0, 0, 0) 0.5))
  assertTrue "Picture rejects negative viewport size with LAB_INVALID_PICTURE" $ case badSize of
    Left (C.DrawError "LAB_INVALID_PICTURE" msg) -> "LabSpec.hs" `isInfixOf` msg
    _ -> False

  badGlass <- C.runMathDraw sock (Pic.picture3d [Pic.size 160 120] (Pic.plane [Pic.glass 1.5] (0, 0, 0) (0, 0, 1)))
  assertTrue "Picture rejects out-of-range glass opacity with LAB_INVALID_PICTURE" $ case badGlass of
    Left (C.DrawError "LAB_INVALID_PICTURE" _) -> True
    _ -> False


  let pdf2dOut = dir ++ "pic2d_monograph.pdf"
      fig2d = Pic.picture2d
        [ Pic.size 280 205, Pic.monograph
        , Pic.xrange (-3.5, 3.5), Pic.yrange (-1.15, 1.15)
        , Pic.xticks [-3, -2, -1, 1, 2, 3], Pic.yticks [-1, -0.5, 0.5, 1]
        ] $ do
        Pic.plot [] (\x -> exp (-0.35 * x * x) * sin (3 * x))
        Pic.plot [] (\x -> exp (-0.35 * x * x))
        Pic.plot [] (\x -> negate (exp (-0.35 * x * x)))
        Pic.shade [Pic.fill Pic.blue, Pic.opacity 0.15, Pic.domain (0, 1)] (\x -> exp (-0.35 * x * x) * sin (3 * x))
        Pic.point2d [Pic.red, Pic.width 2.2] (0.0, 0.0)
        Pic.node2d (-3.48, 0.90) "$f(x) = e^{-0.35x^2}\\sin 3x$"
        Pic.node2dWith [Pic.offset2d 4 4] (1.20, 0.72) "$+e^{-0.35x^2}$"
  res2d <- exportFigure sock pdf2dOut fig2d
  case res2d of
    Left err -> fail ("Picture2D PDF failed: " ++ show err)
    Right () -> do
      bytes <- BS.readFile pdf2dOut
      assertTrue "Picture2D PDF valid header" (BS.take 5 bytes == BS.pack [37, 80, 68, 70, 45])
      assertTrue "Picture2D PDF non-empty" (BS.length bytes > 1500)

  let c2dOut = dir ++ "pic_canvas2d.pdf"
      c2dSketchOut = dir ++ "pic_canvas2d_sketch.pdf"
      c2dScene = do
        Pic.circle [Pic.dashed, Pic.gray, Pic.thin] (0, 0) 1.0
        Pic.polygon [Pic.fill Pic.teal, Pic.opacity 0.2, Pic.stroke Pic.ink] [(-0.8, -0.5), (0.8, -0.5), (0, 0.9)]
        Pic.arc [Pic.fill Pic.orange, Pic.opacity 0.25, Pic.stroke Pic.red] (0, 0) 0.35 0 60
        Pic.draw2d [Pic.red, Pic.thick, Pic.arrow] [(0, 0), (0.7, 0.6)]
        Pic.dot2d [Pic.ink, Pic.width 2.5] (0, 0)
        Pic.label2d (0.0, 1.05) "$O$"
        Pic.label2dWith [Pic.offset2d 6 0] (0.7, 0.6) "v"
  c2dRes <- exportFigure sock c2dOut (Pic.canvas2d [Pic.size 220 180] c2dScene)
  case c2dRes of
    Left err -> fail ("Canvas2D PDF failed: " ++ show err)
    Right () -> do
      bytes <- BS.readFile c2dOut
      assertTrue "Canvas2D PDF valid header" (BS.take 5 bytes == BS.pack [37, 80, 68, 70, 45])
      assertTrue "Canvas2D PDF non-empty" (BS.length bytes > 1000)
  c2dSkRes <- exportFigure sock c2dSketchOut (Pic.canvas2d [Pic.size 220 180, Pic.handDrawn] c2dScene)
  case c2dSkRes of
    Left err -> fail ("Canvas2D handDrawn PDF failed: " ++ show err)
    Right () -> do
      bytes <- BS.readFile c2dSketchOut
      assertTrue "Canvas2D handDrawn PDF non-empty" (BS.length bytes > 1500)
  badCirc <- C.runMathDraw sock (Pic.canvas2d [Pic.size 160 120] (Pic.circle [] (0, 0) (-1.0)))
  assertTrue "Canvas2D rejects non-positive circle radius with LAB_INVALID_PICTURE" $ case badCirc of
    Left (C.DrawError "LAB_INVALID_PICTURE" _) -> True
    _ -> False

  badXRange <- C.runMathDraw sock (Pic.picture2d [Pic.xrange (2.0, 1.0)] (Pic.plot [] sin))
  assertTrue "Picture2D rejects inverted xrange with LAB_INVALID_PICTURE" $ case badXRange of
    Left (C.DrawError "LAB_INVALID_PICTURE" _) -> True
    _ -> False

  badRadius <- C.runMathDraw sock (Pic.picture3d [Pic.size 160 120] (Pic.sphere [] (0, 0, 0) (-0.5)))
  assertTrue "Picture rejects non-positive sphere radius with LAB_INVALID_PICTURE" $ case badRadius of
    Left (C.DrawError "LAB_INVALID_PICTURE" _) -> True
    _ -> False

runGroup4PureTests :: IO ()
runGroup4PureTests = do
  putStrLn "=== Group 4 Mathematical Assertions (Works 10-15) ==="

  -- Work 10: Rotation field analytical circle check & step-halving convergence
  let rotF x y = (-y, x)
      bnds = ((-3.0, 3.0), (-3.0, 3.0))
      sCoarse = (defaultIntegrateSpec bnds) { intStep = 0.25, intMaxSteps = 40 }
      sFine   = (defaultIntegrateSpec bnds) { intStep = 0.125, intMaxSteps = 80 }
      (ptsC, _) = integrateRK4Dir sCoarse rotF 1.0 (1.5, 0.0)
      (ptsF, _) = integrateRK4Dir sFine   rotF 1.0 (1.5, 0.0)
      radErr pts = maximum [abs (sqrt (x*x + y*y) - 1.5) | (x, y) <- pts]
  assertTrue "rotation RK4 coarse orbit stays near r=1.5" (radErr ptsC < 5.0e-3)
  assertTrue "halving RK4 step strictly reduces radial drift" (radErr ptsF < radErr ptsC)

  -- Work 10: Equilibrium stops with StopNearZero; non-finite stops with StopNonFinite
  let (_, stopEq) = integrateRK4Dir sFine rotF 1.0 (0.0, 0.0)
      (_, stopInf) = integrateRK4Dir sFine (\_ _ -> (0.0 / 0.0, 1.0)) 1.0 (1.0, 0.0)
  assertTrue "equilibrium seed stops with StopNearZero" (stopEq == StopNearZero)
  assertTrue "NaN vector field stops with StopNonFinite" (stopInf == StopNonFinite)

  -- Work 11: Contour tangent orthogonal to gradient; zero-gradient produces zero NaN arrows
  let pot x y = sin (1.15 * x) * cos (1.15 * y) + 0.14 * (x * x - y * y)
      grad = finiteDiffGrad 1.0e-5 pot
      segs = marchingSquares ((-2.0, 2.0), (-2.0, 2.0)) (40, 40) [-0.5, 0.5] pot
      orthoErr s =
        let (x0, y0) = segStart s
            (x1, y1) = segEnd s
            tx = x1 - x0
            ty = y1 - y0
            tl = sqrt (tx*tx + ty*ty)
            mx = 0.5 * (x0 + x1)
            my = 0.5 * (y0 + y1)
            (gx, gy) = grad mx my
            gl = sqrt (gx*gx + gy*gy)
        in if tl > 1.0e-5 && gl > 0.2 then abs ((tx*gx + ty*gy) / (tl * gl)) else 0.0
      maxOrtho = maximum (0.0 : map orthoErr segs)
      arrows = sampleVectorGrid ((-1.0, 1.0), (-1.0, 1.0)) (5, 5) 0.2 (\x y -> (x, y))
      allFiniteArrows = all (\a -> not (isNaN (fst (arrowTip a)) || isNaN (snd (arrowTip a)))) arrows
  assertTrue "marchingSquares produces contour segments" (not (null segs))
  assertTrue "contour tangents orthogonal to gradient (cos < 0.08)" (maxOrtho < 0.08)
  assertTrue "sampleVectorGrid skips zero vector cleanly with zero NaNs" allFiniteArrows

  -- Work 12: Dual surface normal matches analytical normal on z = x * y
  let (p0, (nx, ny, nz)) = surfacePointNormal (\u v -> (u, v, u * v)) 0.50 0.42
      invL = 1.0 / sqrt (0.42*0.42 + 0.50*0.50 + 1.0)
      expN = (-0.42 * invL, -0.50 * invL, 1.0 * invL)
      nErr = sqrt ((nx - v3x expN)^(2::Int) + (ny - v3y expN)^(2::Int) + (nz - v3z expN)^(2::Int))
      dotU = nx * 1.0 + ny * 0.0 + nz * 0.42
      dotV = nx * 0.0 + ny * 1.0 + nz * 0.50
  assertTrue "Dual surface point matches (0.50, 0.42, 0.21)" (abs (v3z p0 - 0.21) < 1.0e-12)
  assertTrue "Dual surface normal matches analytical normal" (nErr < 1.0e-12)
  assertTrue "Dual normal orthogonal to partial tangents" (abs dotU < 1.0e-12 && abs dotV < 1.0e-12)

  -- Work 14: Torus knot seam closure & tangent continuity
  let (kp0, kt0) = torusKnotPoint 2 3 1.4 0.54 0.0
      (kp1, kt1) = torusKnotPoint 2 3 1.4 0.54 (2.0 * pi)
      seamPosErr = sqrt ((v3x kp1 - v3x kp0)^(2::Int) + (v3y kp1 - v3y kp0)^(2::Int) + (v3z kp1 - v3z kp0)^(2::Int))
      seamTanErr = sqrt ((v3x kt1 - v3x kt0)^(2::Int) + (v3y kt1 - v3y kt0)^(2::Int) + (v3z kt1 - v3z kt0)^(2::Int))
  assertTrue "torus knot closes smoothly at t=2*pi" (seamPosErr < 1.0e-12 && seamTanErr < 1.0e-12)

  -- Work 15: Dodecahedron net preserves edge lengths and hinge seams across folded/half/flat
  let (e0, h0) = verifyNetEdges dodecahedronNet 0.0
      (e5, h5) = verifyNetEdges dodecahedronNet 0.5
      (e1, h1) = verifyNetEdges dodecahedronNet 1.0
  assertTrue "dodecahedron net preserves edge lengths at t=0,0.5,1" (maximum [e0, e5, e1] < 1.0e-11)
  assertTrue "dodecahedron net preserves hinge seams at t=0,0.5,1" (maximum [h0, h5, h1] < 1.0e-11)

v3x :: (a, b, c) -> a
v3x (a, _, _) = a

v3y :: (a, b, c) -> b
v3y (_, b, _) = b

v3z :: (a, b, c) -> c
v3z (_, _, c) = c

runThemeTests :: IO ()
runThemeTests = do
  let tbChrome = resolvePlotChrome (ptChrome themeTextbook) emptyChrome
      tbGrid   = resolvePlotChrome (ptChrome themeTextbook) (gridMajor <> arrowsBoth)
      mgChrome = resolvePlotChrome (ptChrome themeMonograph) emptyChrome
      scChrome = resolvePlotChrome (ptChrome themeScientific) emptyChrome
  assertEq "themeTextbook defaults to open origin axes" AxesOriginCross (rpcAxisLayout tbChrome)
  assertEq "themeTextbook defaults to transparent tick bg" TickBgTransparent (rpcTickBackground tbChrome)
  assertEq "themeTextbook defaults to grid off" GridNone (rpcGrid tbChrome)
  assertEq "PlotChrome override enables grid and both arrows" (GridMajor, ArrowsBoth) (rpcGrid tbGrid, rpcArrows tbGrid)
  assertEq "themeMonograph uses LaTeX arrow tips" TipLatex (ftArrowTip (ptFigure themeMonograph))
  assertEq "themeMonograph defaults to transparent tick bg" TickBgTransparent (rpcTickBackground mgChrome)
  assertEq "themeScientific defaults to boxed axes" AxesBoxed (rpcAxisLayout scChrome)
  assertEq "themeMonograph primary curve is solid" [] (figureMonographDash 0)
  assertTrue "themeMonograph secondary curve is dashed" (not (null (figureMonographDash 1)))

runEuclidTests :: IO ()
runEuclidTests = do
  let a = (0.0, 0.0)
      b = (6.0, 0.0)
      c = (0.8, 4.0)
      g = centroid a b c
      construct x = either (fail . show) pure x
  o <- construct (circumcenter a b c)
  let rCircum = dist2 o a
  n <- construct (eulerCenter a b c)
  h <- construct (orthocenter a b c)
  (eCen,rNine) <- construct (ninePointCircle a b c)
  (ja,jb,jc) <- construct (excenters a b c)
  (_,rEa) <- construct (excircle a b c)
  (_,rEb) <- construct (excircle b c a)
  (_,rEc) <- construct (excircle c a b)
  sp <- construct (spiekerCenter a b c)
  k <- construct (lemoinePoint a b c)
  q <- construct (interLL k o n sp)
  assertTrue "nine-point radius equals R/2" (abs (rNine - 0.5 * rCircum) < 1.0e-11)
  assertTrue "nine-point center equals midpoint(O, H)" (dist2 eCen (midpoint2 o h) < 1.0e-11)
  assertTrue "Euler line O-G-H satisfies OG = OH/3" (dist2 g (lerp2 (1.0 / 3.0) o h) < 1.0e-11)
  assertTrue "Apollonius center Q has equal tangent reach to all 3 excircles"
    (let da = dist2 q ja + rEa
         db = dist2 q jb + rEb
         dc = dist2 q jc + rEc
     in abs (da - db) < 1.0e-9 && abs (db - dc) < 1.0e-9)
  pInv <- construct (invertPoint (0,0) 2 (4,0))
  pBack <- construct (invertPoint (0,0) 2 pInv)
  assertTrue "circle inversion maps (4,0) to (1,0) across r=2" (dist2 pInv (1.0, 0.0) < 1.0e-12)
  assertTrue "circle inversion is an involution" (dist2 pBack (4.0, 0.0) < 1.0e-12)
  geodesic <- construct (poincareGeodesic (0.4, 0.1) (-0.2, 0.5))
  case geodesic of
    Diameter -> fail "Expected a circular Poincare geodesic"
    OrthogonalCircle gc gr ->
      let d2 = dist2 gc (0.0, 0.0) ^ (2 :: Int)
      in assertTrue "Poincare geodesic circle is orthogonal to unit disk" (abs (d2 - gr * gr - 1.0) < 1.0e-11)

runGeometricSceneTests :: IO ()
runGeometricSceneTests = do
  let (vA, s1) = addFixedPoint (0.0, 0.0) emptyScene
      (vB, s2) = addFixedPoint (5.6, 0.0) s1
      (vC, s3) = addFixedPoint (1.5, 4.1) s2
      (c1, s4) = addFreeCircle (1.2, 0.9) 0.7 s3
      (c2, s5) = addFreeCircle (3.6, 0.8) 0.7 s4
      (c3, s6) = addFreeCircle (1.8, 2.5) 0.7 s5
      malfattiSpec = addConstraints
        [ CTangentLineSigned c1 vA vB 1.0, CTangentLineSigned c1 vC vA 1.0
        , CTangentLineSigned c2 vA vB 1.0, CTangentLineSigned c2 vB vC 1.0
        , CTangentLineSigned c3 vB vC 1.0, CTangentLineSigned c3 vC vA 1.0
        , CTangentExt c1 c2, CTangentExt c2 c3, CTangentExt c3 c1
        , CPositiveRadius c1 0.1, CPositiveRadius c2 0.1, CPositiveRadius c3 0.1
        ] s6
  case solveScene defaultSolveConfig malfattiSpec of
    Left err -> fail ("Malfatti solve failed: " ++ err)
    Right sol -> do
      assertTrue "Malfatti residual < 1e-10" (srMaxResidual sol < 1.0e-10)
      (o1,r1) <- either fail pure (solvedCircle sol c1)
      (o2,r2) <- either fail pure (solvedCircle sol c2)
      (o3,r3) <- either fail pure (solvedCircle sol c3)
      assertTrue "Malfatti c1-c2 externally tangent" (abs (dist2 o1 o2 - (r1 + r2)) < 1.0e-9)
      assertTrue "Malfatti c2-c3 externally tangent" (abs (dist2 o2 o3 - (r2 + r3)) < 1.0e-9)
      assertTrue "Malfatti c3-c1 externally tangent" (abs (dist2 o3 o1 - (r3 + r1)) < 1.0e-9)

  let (cOut, t1) = addFixedCircle (0.0, 0.0) 1.0 emptyScene
      (cIn,  t2) = addFreeCircle (0.28, 0.0) 0.30 t1
      addRing i sc =
        let ang = 2.0 * pi * fromIntegral (i :: Int) / 6.0
        in addFreeCircle (0.65 * cos ang, 0.65 * sin ang) 0.28 sc
      (k0, t3) = addRing 0 t2
      (k1, t4) = addRing 1 t3
      (k2, t5) = addRing 2 t4
      (k3, t6) = addRing 3 t5
      (k4, t7) = addRing 4 t6
      (k5, t8) = addRing 5 t7
      ring = [k0, k1, k2, k3, k4, k5]
      steinerSpec = addConstraints
        ( [CFixCircleCenter cIn (0.28, 0.0), CPositiveRadius cIn 0.08]
          ++ [CTangentInt cOut k | k <- ring]
          ++ [CTangentExt cIn  k | k <- ring]
          ++ [CTangentExt a b | (a, b) <- zip ring (drop 1 ring ++ [k0])]
          ++ [CPositiveRadius k 0.05 | k <- ring]
        ) t8
  case solveScene defaultSolveConfig steinerSpec of
    Left err -> fail ("Steiner 6-chain solve failed: " ++ err)
    Right sol -> do
      assertTrue "Steiner 6-chain residual < 1e-10" (srMaxResidual sol < 1.0e-10)
      (_,rIn) <- either fail pure (solvedCircle sol cIn)
      assertTrue "Steiner inner radius is positive and < 0.72" (rIn > 0.1 && rIn < 0.72)

  runConjectureTests

runConjectureTests :: IO ()
runConjectureTests = do
  let (scVar, (vA', vB', vC', vD'), (m1, m2, m3, m4)) = sceneVarignon
      varSols = randomInstances 11 4 defaultSolveConfig scVar
      varConjs = findGeometricConjectures 11 4 scVar
      areaQuad a b c d = ExprAdd (ExprArea a b c) (ExprArea a c d)
      ratioExpr = ExprDiv (areaQuad m1 m2 m3 m4) (areaQuad vA' vB' vC' vD')
  assertTrue "Varignon RandomInstance produces 4 valid instances" (length varSols == 4)
  assertTrue "Varignon GeometricSolveValues area ratio == 0.5 across all instances"
    (all (\sol -> either (const False) (\r -> abs (r - 0.5) < 1.0e-9) (geometricSolveValue sol ratioExpr)) varSols)
  assertTrue "Varignon GeometricTest confirms convex quad"
    (toPassed (geometricTest 1.0e-6 varSols (CConvex [vA', vB', vC', vD'] 0)))
  assertTrue "FindGeometricConjectures discovers M1M2 || M3M4"
    (any (\c -> conjKind c == ConjParallel "M1" "M2" "M3" "M4") varConjs)
  assertTrue "FindGeometricConjectures discovers |M1M2| = |M3M4|"
    (any (\c -> conjKind c == ConjEqualDist "M1" "M2" "M3" "M4") varConjs)

  let (scEuler, _, _) = sceneEulerLine
      eulerConjs = findGeometricConjectures 5 4 scEuler
  assertTrue "Euler scene has 3 GeometricSteps" (length (sceneSteps scEuler) == 3)
  assertTrue "FindGeometricConjectures discovers Euler line Collinear(O, G, H)"
    (any (\c -> conjKind c == ConjCollinear "O" "G" "H") eulerConjs)

  let (scSimson, _, _, _, _) = sceneSimsonLine
      simsonConjs = findGeometricConjectures 7 4 scSimson
  assertTrue "FindGeometricConjectures discovers Simson line Collinear(D, E, F)"
    (any (\c -> conjKind c == ConjCollinear "D" "E" "F") simsonConjs)

  -- Inscribed angle + concyclic + region membership test
  let (qA, u1) = addFixedPointNamed "A" (1.0, 0.0) emptyScene
      (qB, u2) = addFixedPointNamed "B" (0.0, 1.0) u1
      (qC, u3) = addFixedPointNamed "C" (-1.0, 0.0) u2
      (qD, u4) = addFreePointNamed  "D" (0.2, -0.8) u3
      (qM, u5) = addFreePointNamed  "M" (0.1, 0.2) u4
      scConc = addConstraints
        [ CConcyclic qA qB qC qD
        , CAngleVal qA qD qC (pi / 2.0)
        , CDistEq qA qD 1.2
        , CInTriangle qM qA qB qC 0.1
        ] u5
  case solveScene defaultSolveConfig scConc of
    Left err -> fail ("Concyclic/Angle/InTriangle solve failed: " ++ err)
    Right sol -> do
      assertTrue "Concyclic + AngleVal + InTriangle residual < 1e-9" (srMaxResidual sol < 1.0e-9)
      assertTrue "GeometricTest confirms Concyclic(A,B,C,D)"
        (toPassed (geometricTest 1.0e-6 [sol] (CConcyclic qA qB qC qD)))
      assertTrue "GeometricTest confirms InTriangle(M,A,B,C)"
        (toPassed (geometricTest 1.0e-6 [sol] (CInTriangle qM qA qB qC 0)))

  -- Wu's Method automated algebraic prover (Discover -> Prove closed loop)
  let varProved = findAndProveConjectures 11 4 scVar
      eulerProved = findAndProveConjectures 5 4 scEuler
      simsonProved = findAndProveConjectures 7 4 scSimson
      (_, (eA, eB, eC), _) = sceneEulerLine
  assertTrue "Wu's method proves Varignon M1M2 || M3M4 (QED)"
    (any (\pc -> conjKind (pcConjecture pc) == ConjParallel "M1" "M2" "M3" "M4" && isProved (pcProof pc)) varProved)
  assertTrue "Wu's method proves Varignon |M1M2| = |M3M4| (QED)"
    (any (\pc -> conjKind (pcConjecture pc) == ConjEqualDist "M1" "M2" "M3" "M4" && isProved (pcProof pc)) varProved)
  assertTrue "Wu's method proves Euler line Collinear(O, G, H)"
    (any (\pc -> conjKind (pcConjecture pc) == ConjCollinear "O" "G" "H" && isProved (pcProof pc)) eulerProved)
  assertTrue "Wu's method proves Simson line Collinear(D, E, F)"
    (any (\pc -> conjKind (pcConjecture pc) == ConjCollinear "D" "E" "F" && isProved (pcProof pc)) simsonProved)
  assertTrue "Wu's method rejects false statement Collinear(A, B, C)"
    (not (isProved (provePredicate scEuler (CCollinear eA eB eC))))


runAutoLabelTests :: IO ()
runAutoLabelTests = do
  -- Exact box-vs-segment and box-vs-circle distance kernels
  let b = LP.Box 10.0 10.0 20.0 20.0
  assertTrue "LP.boxSegmentDist detects intersecting chord" (LP.boxSegmentDist b (0.0, 0.0) (30.0, 30.0) == 0.0)
  assertTrue "LP.boxSegmentDist measures exact exterior distance" (abs (LP.boxSegmentDist b (25.0, 10.0) (25.0, 20.0) - 5.0) < 1.0e-9)
  assertTrue "LP.boxCircleDist detects intersecting circle perimeter" (LP.boxCircleDist b (0.0, 15.0) 15.0 == 0.0)
  assertTrue "LP.boxCircleDist measures exact exterior distance" (abs (LP.boxCircleDist b (0.0, 15.0) 5.0 - 5.0) < 1.0e-9)

  -- Stress test: 30 tightly clustered labels + crossing segments + circle => zero label-label overlap
  let obs = [ LP.ObsSegment (20.0, 150.0) (280.0, 150.0)
            , LP.ObsSegment (150.0, 20.0) (150.0, 280.0)
            , LP.ObsCircle  (150.0, 150.0) 75.0
            ]
      reqs = [ LP.LabelReq (80.0 + 18.0 * fromIntegral (i `mod` 6), 95.0 + 22.0 * fromIntegral (i `div` 6)) 12.0 8.0
             | i <- [0 .. 29 :: Int] ]
      placed = LP.placeLabels 300.0 300.0 obs reqs
      boxes  = map LP.plBox placed
      overlaps = [ LP.boxOverlapArea (boxes !! i) (boxes !! j)
                 | i <- [0 .. length boxes - 1], j <- [i + 1 .. length boxes - 1]
                 , LP.boxOverlapArea (boxes !! i) (boxes !! j) > 1.0e-6 ]
  assertTrue "placeLabels returns all 30 labels" (length placed == 30)
  assertTrue "placeLabels achieves zero label-label overlaps on 30-point dense grid" (null overlaps)

main :: IO ()
main = do
  runNumericalContracts
  runPurePlotTests
  runPureMat4Tests
  runGroup3PureTests
  runGroup4PureTests
  runThemeTests
  runEuclidTests
  runGeometricSceneTests
  runAutoLabelTests
  sock <- daemonSocketFromEnv
  runRegressions sock
  runLiveDaemonTests sock
  putStrLn "ALL LABSPEC TESTS PASSED."
