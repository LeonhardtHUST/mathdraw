-- IO session runner and PDF/SVG/MDVA/HTML shipout helpers (not re-exported from MathDraw.Lab).
-- Distinguishes connection/IO exceptions from DrawError and preserves downstream RPC codes.
module MathDraw.Lab.Runner
  ( daemonSocketFromEnv
  , mathdrawBinFromEnv
  , defaultMdvaSpec
  , exportFigure
  , exportFigureBoth
  , runFigure
  , wrapMdvaHtml
  , exportAnimMdva
  , exportAnimMdvaPar
  , exportAnimMdvaParWith
  , exportAnimHtml
  , exportAnimHtmlPar
  , exportAnimHtmlParWith
  , runAnimHtml
  , runAnimHtmlPar
  , runAnimHtmlParWith
  ) where

import Control.Concurrent (getNumCapabilities, modifyMVar, newMVar)
import Control.Exception (IOException, mask, onException, try)
import Control.Monad (void)
import Data.Char (toLower)
import Data.List (isPrefixOf, isSuffixOf)
import Data.Word (Word64)
import qualified MathDraw.Core as C
import MathDraw.Lab.Base (Figure)
import MathDraw.Lab.Internal.Workers (runWorkers)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..), exitFailure)
import System.IO (hPutStrLn, stderr)
import System.Process (readProcessWithExitCode)

daemonSocketFromEnv :: IO FilePath
daemonSocketFromEnv = do
  mSock <- lookupEnv "MATHDRAW_SOCKET"
  pure (maybe "/tmp/mathdraw-daemon.sock" id mSock)

mathdrawBinFromEnv :: IO FilePath
mathdrawBinFromEnv = do
  mBin <- lookupEnv "MATHDRAW_BIN"
  pure (maybe "mathdraw" id mBin)

-- Sensible default MDVA v1.1 specification for Lab animations:
-- I32_PLANAR_DELTA (scale 128.0), Loop playback, VectorOnly policy, white page background.
defaultMdvaSpec :: Int -> C.MdvaSpec
defaultMdvaSpec fps = C.MdvaSpec
  { C.mdvaFpsNum       = max 1 fps
  , C.mdvaFpsDen       = 1
  , C.mdvaCoordMode    = C.CoordI32PlanarDelta
  , C.mdvaCoordScale   = 128.0
  , C.mdvaPlaybackMode = C.PlaybackLoop
  , C.mdvaExportPolicy = C.PolicyVectorOnly
  , C.mdvaBackground      = C.Color 1.0 1.0 1.0 1.0
  , C.mdvaGopSize         = 0
  , C.mdvaPredictivePaths = False
  }

exportFigure :: FilePath -> FilePath -> Figure -> IO (Either C.DrawError ())
exportFigure sockPath outPath fig =
  C.runMathDraw sockPath $
    C.withScope C.ReleaseAll $ do
      box <- fig
      let name = map toLower outPath
      if ".svg" `isSuffixOf` name then C.shipoutSvg outPath C.defaultSvgSpec box
      else if ".pdf" `isSuffixOf` name then void (C.shipoutPdf outPath (C.PdfSpec C.PdfPreferEmbedded Nothing) box)
      else C.drawError (C.DrawError "LAB_FORMAT" "Expected a .pdf or .svg destination")

exportFigureBoth :: FilePath -> FilePath -> FilePath -> Figure -> IO (Either C.DrawError ())
exportFigureBoth sockPath pdfPath svgPath fig =
  C.runMathDraw sockPath $
    C.withScope C.ReleaseAll $ do
      box <- fig
      void (C.shipoutPdf pdfPath (C.PdfSpec C.PdfPreferEmbedded Nothing) box)
      C.shipoutSvg svgPath C.defaultSvgSpec box

-- Wraps an existing .mdva file into a standalone offline HTML player via `mathdraw wrap-html`.
wrapMdvaHtml :: FilePath -> FilePath -> Maybe String -> IO (Either C.DrawError ())
wrapMdvaHtml mdvaPath htmlPath mTitle = do
  bin <- mathdrawBinFromEnv
  let titleArgs = case mTitle of
        Nothing    -> []
        Just title -> ["--title", title]
      args = ["wrap-html", mdvaPath, htmlPath] ++ titleArgs
  res <- try (readProcessWithExitCode bin args "")
  case res of
    Left ioErr ->
      pure (Left (C.DrawError "WRAP_HTML_IO" (show (ioErr :: IOException))))
    Right (ExitSuccess, _, _) ->
      pure (Right ())
    Right (ExitFailure code, out, err) ->
      let detail = if null err then out else err
      in pure (Left (C.DrawError "WRAP_HTML_FAILED"
            ("mathdraw wrap-html exited with " ++ show code ++ ": " ++ detail)))

-- Streams N frames sequentially to an MDVA v1.1 container over a daemon session.
exportAnimMdva
  :: FilePath
  -> FilePath
  -> C.MdvaSpec
  -> Int
  -> (Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportAnimMdva sockPath mdvaPath spec frameCount frameAt =
  exportFrames 1 sockPath mdvaPath spec frameCount (pure ()) (const frameAt)

-- One frame allocator, scope policy and transaction for all worker counts.
exportFrames
  :: Int -> FilePath -> FilePath -> C.MdvaSpec -> Int
  -> C.Draw a -> (a -> Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportFrames count sock path spec frames initDraw frameAt =
  C.withSession sock $ \coord -> mask $ \restore -> do
    next <- newMVar 0
    let claim = modifyMVar next $ \i ->
          pure (i+1, if i < frames then Just i else Nothing)
        render animId = do
          let worker = runWorker animId claim initDraw frameAt
          pushed <- if count == 1 then worker coord
                    else runWorkers count (C.withSession sock worker)
          case pushed of
            Left err -> pure (Left err)
            Right () -> C.runInSession coord (C.finishAnim animId)
    begun <- C.runInSession coord (C.beginAnim path spec frames)
    case begun of
      Left err -> pure (Left err)
      Right animId -> do
        let abort = void (C.runInSession coord (C.abortAnim animId))
        result <- restore (render animId) `onException` abort
        either (const abort) (const (pure ())) result
        pure result

runWorker
  :: Word64 -> IO (Maybe Int) -> C.Draw a -> (a -> Int -> Figure)
  -> C.Session -> IO (Either C.DrawError ())
runWorker animId claim initDraw frameAt session =
  C.runInSession session initDraw >>= either (pure . Left) loop
  where
    loop state = do
      job <- claim
      case job of
        Nothing -> pure (Right ())
        Just k -> do
          let push = frameAt state k >>= C.pushAnimFrame animId k
          result <- C.runInSession session (C.withScope C.ReleaseAll push)
          either (pure . Left) (const (loop state)) result

exportAnimMdvaParWith
  :: FilePath -> FilePath -> C.MdvaSpec -> Int
  -> C.Draw a -> (a -> Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportAnimMdvaParWith sock path spec frames initDraw frameAt = do
  caps <- getNumCapabilities
  exportFrames (max 1 (min frames caps)) sock path spec frames initDraw frameAt

-- Streams N frames in parallel across persistent daemon worker sessions.
exportAnimMdvaPar
  :: FilePath
  -> FilePath
  -> C.MdvaSpec
  -> Int
  -> (Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportAnimMdvaPar sockPath mdvaPath spec frameCount frameAt =
  exportAnimMdvaParWith sockPath mdvaPath spec frameCount (pure ()) (\() k -> frameAt k)

companionMdvaPath :: FilePath -> FilePath
companionMdvaPath htmlPath
  | ".html" `isSuffixOf` htmlPath = take (length htmlPath - 5) htmlPath ++ ".mdva"
  | ".htm"  `isSuffixOf` htmlPath = take (length htmlPath - 4) htmlPath ++ ".mdva"
  | otherwise                     = htmlPath ++ ".mdva"

-- Streams N frames to a companion .mdva file, then wraps it into a standalone offline HTML file.
exportAnimHtml
  :: FilePath
  -> FilePath
  -> Maybe String
  -> C.MdvaSpec
  -> Int
  -> (Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportAnimHtml sockPath htmlPath mTitle spec frameCount frameAt =
  withHtml htmlPath mTitle (\path -> exportAnimMdva sockPath path spec frameCount frameAt)

withHtml :: FilePath -> Maybe String
         -> (FilePath -> IO (Either C.DrawError C.AnimReport))
         -> IO (Either C.DrawError C.AnimReport)
withHtml htmlPath title render = do
  let mdvaPath = companionMdvaPath htmlPath
  result <- render mdvaPath
  case result of
    Left err -> pure (Left err)
    Right report -> fmap (report <$) (wrapMdvaHtml mdvaPath htmlPath title)

exportAnimHtmlParWith
  :: FilePath
  -> FilePath
  -> Maybe String
  -> C.MdvaSpec
  -> Int
  -> C.Draw a
  -> (a -> Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportAnimHtmlParWith sockPath htmlPath mTitle spec frameCount initDraw frameAt =
  withHtml htmlPath mTitle (\path -> exportAnimMdvaParWith sockPath path spec frameCount initDraw frameAt)

exportAnimHtmlPar
  :: FilePath
  -> FilePath
  -> Maybe String
  -> C.MdvaSpec
  -> Int
  -> (Int -> Figure)
  -> IO (Either C.DrawError C.AnimReport)
exportAnimHtmlPar sockPath htmlPath mTitle spec frameCount frameAt =
  exportAnimHtmlParWith sockPath htmlPath mTitle spec frameCount (pure ()) (\() k -> frameAt k)

reportDrawError :: FilePath -> Either IOException (Either C.DrawError a) -> IO a
reportDrawError sock ioRes = case ioRes of
  Left ioErr -> do
    hPutStrLn stderr ("MathDraw.Lab connection/IO error on socket " ++ sock ++ ": " ++ show ioErr)
    exitFailure
  Right (Right val) -> pure val
  Right (Left (C.DrawError code msg)) -> do
    if "LAB_" `isPrefixOf` code || "INVALID_" `isPrefixOf` code
      then hPutStrLn stderr ("MathDraw.Lab validation error [" ++ code ++ "]: " ++ msg)
      else hPutStrLn stderr ("MathDraw.Lab RPC error [" ++ code ++ "] (execution phase, exact operator location unknown): " ++ msg)
    exitFailure

runFigure :: FilePath -> Maybe FilePath -> Figure -> IO ()
runFigure outPath mSvgPath fig = do
  sock <- daemonSocketFromEnv
  ioRes <- try $ case mSvgPath of
    Nothing      -> exportFigure sock outPath fig
    Just svgPath -> exportFigureBoth sock outPath svgPath fig
  reportDrawError sock ioRes

runAnimHtml :: FilePath -> Maybe String -> C.MdvaSpec -> Int -> (Int -> Figure) -> IO C.AnimReport
runAnimHtml htmlPath mTitle spec frameCount frameAt = do
  sock <- daemonSocketFromEnv
  ioRes <- try (exportAnimHtml sock htmlPath mTitle spec frameCount frameAt)
  reportDrawError sock ioRes

runAnimHtmlPar :: FilePath -> Maybe String -> C.MdvaSpec -> Int -> (Int -> Figure) -> IO C.AnimReport
runAnimHtmlPar htmlPath mTitle spec frameCount frameAt = do
  sock <- daemonSocketFromEnv
  ioRes <- try (exportAnimHtmlPar sock htmlPath mTitle spec frameCount frameAt)
  reportDrawError sock ioRes

runAnimHtmlParWith
  :: FilePath
  -> Maybe String
  -> C.MdvaSpec
  -> Int
  -> C.Draw a
  -> (a -> Int -> Figure)
  -> IO C.AnimReport
runAnimHtmlParWith htmlPath mTitle spec frameCount initDraw frameAt = do
  sock <- daemonSocketFromEnv
  ioRes <- try (exportAnimHtmlParWith sock htmlPath mTitle spec frameCount initDraw frameAt)
  reportDrawError sock ioRes
