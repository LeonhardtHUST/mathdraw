-- Each worker has a bracket before the next thread can be created. The
-- coordinator cannot leave this scope until all worker finalizers have run.
module MathDraw.Lab.Internal.Workers (runWorkers) where

import Control.Concurrent
import Control.Exception (SomeException, bracket, finally, throwIO, try)

runWorkers :: Int -> IO (Either e ()) -> IO (Either e ())
runWorkers count work = do
  results <- newChan
  let start = do
        done <- newEmptyMVar
        tid <- forkIOWithUnmask $ \unmask ->
          (tryWorker (unmask work) >>= writeChan results) `finally` putMVar done ()
        pure (tid,done)
      stop (tid,done) = killThread tid >> readMVar done
      launch 0 = wait count
      launch n = bracket start stop (const (launch (n-1)))
      wait 0 = pure (Right ())
      wait n = readChan results >>= either throwIO (either (pure . Left) (const (wait (n-1))))
  if count <= 0 then pure (Right ()) else launch count

tryWorker :: IO a -> IO (Either SomeException a)
tryWorker = try
