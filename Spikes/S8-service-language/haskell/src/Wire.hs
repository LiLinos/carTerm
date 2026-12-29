-- | What goes over the socket (PROTOCOL.md).
module Wire
    ( Ask (..), Tell (..), Listed (..), Size (..), TermId, Frame (..), Source
    , source, readFrame, frame, bytesFrame, limit
    ) where

import Data.Aeson hiding (Error)
import Data.Aeson.Types (Parser)
import Data.Bits (shiftL, shiftR, (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as B
import Data.IORef
import Data.Int (Int64)
import Data.Map.Strict (Map)
import Data.Text (Text)
import Data.Word (Word16, Word32)
import Network.Socket (Socket)
import Network.Socket.ByteString (recv)

type TermId = Word32

limit :: Int
limit = 1024 * 1024

data Size = Size { cols :: Word16, rows :: Word16 } deriving (Eq)

data Ask
    = Open { n :: Int64, size :: Size, argv :: [Text], cwd :: Maybe Text, env :: Map Text Text }
    | Attach TermId Size
    | Want TermId Size
    | Detach TermId
    | Close TermId
    | List

instance FromJSON Ask where
    parseJSON = withObject "a message" $ \o -> do
        let term = o .: "term"
            size = Size <$> (o .: "cols" >>= cells) <*> (o .: "rows" >>= cells)
        o .: "t" >>= \case
            "open" -> Open <$> o .: "n" <*> size <*> o .: "argv" <*> o .:? "cwd" <*> o .:? "env" .!= mempty
            "attach" -> Attach <$> term <*> size
            "want" -> Want <$> term <*> size
            "detach" -> Detach <$> term
            "close" -> Close <$> term
            "list" -> pure List
            other -> fail ("no such message: " <> show (other :: Text))
      where
        cells :: Word16 -> Parser Word16
        cells k | k >= 1 && k <= 2000 = pure k
                | otherwise = fail "a size of 1 to 2000"

data Tell
    = Hello
    | Opened Int64 TermId
    | Failed Int64 Text
    | Attached { term :: TermId, size :: Size, mine :: Bool, from :: Int }
    | Resized { term :: TermId, size :: Size, mine :: Bool }
    | Skipped { term :: TermId, from :: Int }
    | Exit { term :: TermId, status :: Int }
    | Listing [Listed]
    | Error Text

data Listed = Listed { term :: TermId, size :: Size, clients :: Int }

instance ToJSON Listed where
    toJSON (Listed t (Size c r) k) = object ["term" .= t, "cols" .= c, "rows" .= r, "clients" .= k]

instance ToJSON Tell where
    toJSON = \case
        Hello -> message "hello" ["version" .= (1 :: Int)]
        Opened k t -> message "opened" ["n" .= k, "term" .= t]
        Failed k why -> message "failed" ["n" .= k, "why" .= why]
        Attached t (Size c r) m f -> message "attached" ["term" .= t, "cols" .= c, "rows" .= r, "mine" .= m, "from" .= f]
        Resized t (Size c r) m -> message "size" ["term" .= t, "cols" .= c, "rows" .= r, "mine" .= m]
        Skipped t f -> message "skipped" ["term" .= t, "from" .= f]
        Exit t s -> message "exit" ["term" .= t, "status" .= s]
        Listing l -> message "list" ["terms" .= l]
        Error why -> message "error" ["why" .= why]
      where message t fields = object (("t" .= (t :: Text)) : fields)

data Frame = Json ByteString | Bytes TermId ByteString

-- | A socket, and what has been read from it too early.
data Source = Source Socket (IORef ByteString)

source :: Socket -> IO Source
source s = Source s <$> newIORef B.empty

exactly :: Source -> Int -> IO (Maybe ByteString)
exactly (Source s early) k = readIORef early >>= \b -> go [b] (B.length b)
  where
    go parts have
        | have >= k = do
            let (now, later) = B.splitAt k (B.concat (reverse parts))
            writeIORef early later
            pure (Just now)
        | otherwise = recv s 65536 >>= \b -> if B.null b then pure Nothing else go (b : parts) (have + B.length b)

-- | The next frame; Nothing: the client has gone, or does not keep to the protocol.
readFrame :: Source -> IO (Maybe Frame)
readFrame s = exactly s 4 >>= \case
    Just h | k <- number h, k >= 1, k <= limit -> exactly s 1 >>= \case
        Just "\0" -> fmap Json <$> exactly s (k - 1)
        Just "\1" | k >= 5 -> do
            t <- exactly s 4
            b <- exactly s (k - 5)
            pure (Bytes . fromIntegral . number <$> t <*> b)
        _ -> pure Nothing
    _ -> pure Nothing
  where number = B.foldl' (\a b -> a `shiftL` 8 .|. fromIntegral b) (0 :: Int)

number32 :: Int -> ByteString
number32 k = B.pack [fromIntegral (k `shiftR` i) | i <- [24, 16, 8, 0]]

frame :: ByteString -> [ByteString]
frame j = [number32 (B.length j + 1) <> "\0", j]

bytesFrame :: TermId -> ByteString -> [ByteString]
bytesFrame t b = [number32 (B.length b + 5) <> "\1" <> number32 (fromIntegral t), b]
