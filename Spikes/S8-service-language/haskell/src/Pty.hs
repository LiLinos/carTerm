{-# LANGUAGE CApiFFI #-}
-- | A program on a pseudo-terminal of its own.
module Pty (Pty, start, withBoth, resize, hangUp, finish) where

import Control.Concurrent
import Control.Exception
import Control.Monad
import Data.ByteString (ByteString)
import Data.ByteString qualified as B
import Data.ByteString.Unsafe (unsafeUseAsCStringLen)
import Data.Map.Strict qualified as Map
import Foreign hiding (void)
import Foreign.C
import GHC.IO.Exception (IOException (..))
import System.Exit
import System.IO.Unsafe (unsafePerformIO)
import System.Posix.Env.ByteString (getEnvironment)
import System.Posix.IO.ByteString
import System.Posix.Process.ByteString
import System.Posix.Signals (signalProcess, signalProcessGroup, sigHUP)
import System.Posix.Types
import Wire (Size (..))

foreign import capi safe "carterm_pty.h carterm_pty_spawn" c_spawn
    :: CString -> Ptr CString -> Ptr CString -> CString -> CUShort -> CUShort -> CUShort -> CUShort -> Ptr CInt -> Ptr CPid -> IO CInt
foreign import capi unsafe "carterm_pty.h carterm_pty_resize" c_resize :: CInt -> CUShort -> CUShort -> CUShort -> CUShort -> IO CInt
foreign import capi safe "sys/wait.h waitid" c_waitid :: CInt -> CPid -> Ptr () -> CInt -> IO CInt
foreign import capi "sys/wait.h value P_PID" p_PID :: CInt
foreign import capi "sys/wait.h value WEXITED" w_EXITED :: CInt
foreign import capi "sys/wait.h value WNOWAIT" w_NOWAIT :: CInt

-- | The descriptor and the process number are used by others only while the MVar says so:
-- after that both may be somebody else's.
data Pty = Pty { master :: Fd, pid :: ProcessID, open :: MVar Bool }

-- | Between a terminal's being made and its being marked as not to be inherited, no other
-- program may start.
starting :: MVar ()
starting = unsafePerformIO (newMVar ())
{-# NOINLINE starting #-}

start :: [ByteString] -> Maybe ByteString -> [(ByteString, ByteString)] -> Size -> IO Pty
start argv cwd more (Size c r) = do
    when (null argv) $ ioError (userError "no program")
    env <- Map.union (Map.fromList more) . Map.insert "TERM" "xterm-256color" . Map.fromList <$> getEnvironment
    let vars = [k <> "=" <> v | (k, v) <- Map.toList env]
    when (any (B.elem 0) (argv <> vars <> foldMap pure cwd)) $ ioError (userError "a zero byte in it")
    withList argv $ \args -> withList vars $ \envp -> maybe ($ nullPtr) B.useAsCString cwd $ \dir ->
        alloca $ \fd -> alloca $ \p -> withMVar starting $ \_ -> mask_ $ do
            path <- peek args
            throwErrnoIfMinus1_ "start" (c_spawn path args envp dir (CUShort c) (CUShort r) 0 0 fd p)
            m <- Fd <$> peek fd
            setFdOption m CloseOnExec True
            setFdOption m NonBlockingRead True
            Pty m <$> peek p <*> newMVar True
  where
    withList :: [ByteString] -> (Ptr CString -> IO a) -> IO a
    withList l f = foldr (\s next ps -> B.useAsCString s (next . (: ps))) (\ps -> withArray0 nullPtr (reverse ps) f) l []

-- | Reads what the program writes and writes what it is to read, until it has closed the terminal.
withBoth :: Pty -> (IO (Maybe ByteString) -> (ByteString -> IO ()) -> IO a) -> IO a
withBoth Pty {..} f = allocaBytes room $ \buffer -> f (get buffer) put
  where
    room = 65536
    get buffer = do
        threadWaitRead master
        try (fdReadBuf master buffer (fromIntegral room)) >>= \case
            Right 0 -> pure Nothing
            Right k -> Just <$> B.packCStringLen (castPtr buffer, fromIntegral k)
            Left e | again e -> get buffer
                   | otherwise -> pure Nothing
    put b | B.null b = pure ()
          | otherwise = try (unsafeUseAsCStringLen b (\(p, k) -> fdWriteBuf master (castPtr p) (fromIntegral k))) >>= \case
            Right k -> put (B.drop (fromIntegral k) b)
            Left e | again e -> threadWaitWrite master >> put b
                   | otherwise -> pure ()
    again e = fmap Errno (ioe_errno e) `elem` [Just eAGAIN, Just eINTR]

resize :: Pty -> Size -> IO ()
resize Pty {..} (Size c r) = withMVar open $ \o -> when o $ void (c_resize (fromIntegral master) (CUShort c) (CUShort r) 0 0)

hangUp :: Pty -> IO ()
hangUp Pty {..} = withMVar open $ \o -> when o $
    -- One that has only just started has no group yet.
    signalProcessGroup sigHUP pid `catch` \(_ :: IOException) -> signalProcess sigHUP pid `catch` \(_ :: IOException) -> pure ()

-- | Waits until the program has ended, and closes the terminal: its exit status.
finish :: Pty -> IO Int
finish Pty {..} = do
    allocaBytes 256 $ \info -> throwErrnoIfMinus1Retry_ "wait" (c_waitid p_PID pid info (w_EXITED .|. w_NOWAIT))
    modifyMVar open $ \_ -> do
        s <- getProcessStatus True False pid
        closeFd master
        pure (False, case s of
            Just (Exited ExitSuccess) -> 0
            Just (Exited (ExitFailure k)) -> k
            Just (Terminated sig _) -> 128 + fromIntegral sig
            _ -> -1)
