-- The stills and the movie are exported from the same projected frames.
module Main (main) where

import BoxTransformShowcase (compactFrame, frameAt, sampleCount, sampleFps)
import Control.Monad (void, when)
import qualified MathDraw.Core as C
import MathDraw.Lab.Runner (defaultMdvaSpec, runAnimHtml)
import System.Directory (createDirectoryIfMissing)
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  (dir,name,finish) <- case args of
    ["sample"] -> pure ("review/box-transform","sample",C.transformBox compactFrame)
    [] -> pure ("review/box-transform","turn",C.transformBox compactFrame)
    ["reference"] -> pure ("target/transform-box/reference","original",pure)
    _ -> die "Usage: BoxTransformAnimation [sample|reference]"
  createDirectoryIfMissing True dir
  let root = dir ++ "/" ++ name
      spec = (defaultMdvaSpec sampleFps)
        { C.mdvaCoordScale=16, C.mdvaGopSize=sampleCount, C.mdvaPredictivePaths=True }
      render i = do
        frame <- frameAt i >>= finish
        when (i `elem` [0,5,15]) $ do
          let file = root ++ "_frame" ++ show i
          void (C.shipoutPdf (file ++ ".pdf") (C.PdfSpec C.PdfPreferEmbedded Nothing) frame)
          C.shipoutSvg (file ++ ".svg") C.defaultSvgSpec frame
        pure frame
  report <- runAnimHtml (root ++ ".html") (Just "One turn around a trefoil") spec sampleCount render
  print report
