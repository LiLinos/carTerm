-- | A small carTerm service in Haskell, to compare it with one in Rust (docs/spikes/S8-report.md).
module Main (main) where

import Control.Concurrent
import Control.Exception
import Control.Monad
import Data.ByteString qualified as B
import Data.ByteString.Builder (hPutBuilder)
import Data.ByteString.Char8 qualified as C
import Network.Socket
import Numeric (readHex)
import Service
import System.Directory
import System.Environment
import System.Exit
import System.IO
import System.Posix.Files (setFileCreationMask)
import System.Posix.Signals
import Tmux

main :: IO ()
main = getArgs >>= \case
    ["--tmux"] -> tmuxEvents
    [path] -> run path
    _ -> die "usage: service <socket> | --tmux"

run :: FilePath -> IO ()
run path = do
    let address = SockAddrUnix path
        new = socket AF_UNIX Stream defaultProtocol
    listens <- bracket new close $ \s -> try (connect s address)
    case listens of
        Right () -> die "another service listens there"
        Left (_ :: IOException) -> removePathForcibly path
    done <- newEmptyMVar
    forM_ [sigTERM, sigINT] $ \s -> installHandler s (Catch (void (tryPutMVar done ()))) Nothing
    all' <- newService
    usual <- setFileCreationMask 0o177
    s <- new
    withFdSocket s setCloseOnExecIfNeeded
    bind s address
    _ <- setFileCreationMask usual
    listen s 128
    _ <- forkIO $ forever $ try (mask_ (accept s >>= \(c, _) -> withFdSocket c setCloseOnExecIfNeeded >> forkFinally (serve all' c) (const (close c)))) >>= \case
        Right _ -> pure ()
        -- No descriptor left, perhaps.
        Left (_ :: IOException) -> threadDelay 100000
    takeMVar done
    endAll all'
    removePathForcibly path
    exitSuccess

tmuxEvents :: IO ()
tmuxEvents = do
    hSetBinaryMode stdout True
    hSetBuffering stdout (BlockBuffering Nothing)
    foldM_ step parser . C.lines =<< B.getContents
  where
    step p l
        | B.null l = parser <$ C.putStrLn ""
        | otherwise = do
            let (p', events) = feed p (unhex l)
            forM_ events $ \e -> hPutBuilder stdout (render e <> "\n")
            pure p'
    unhex l = B.pack [b | i <- [0, 2 .. B.length l - 1], (b, _) <- readHex (C.unpack (B.take 2 (B.drop i l)))]
