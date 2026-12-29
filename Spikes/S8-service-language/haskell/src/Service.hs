-- | Terminals, and the clients that look at them. What belongs together changes in one
-- transaction; what must be done outside is done by the thread that owns it.
module Service (Service, newService, serve, endAll) where

import Control.Concurrent.Async
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception
import Control.Monad
import Data.Aeson (eitherDecodeStrict, encode)
import Data.ByteString (ByteString)
import Data.ByteString qualified as B
import Data.Foldable (for_, toList)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Sequence (Seq (..), ViewL (..), (|>))
import Data.Sequence qualified as Seq
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Network.Socket (Socket)
import Network.Socket.ByteString (sendMany)
import Pty (Pty)
import Pty qualified
import Wire

data Service = Service { terms :: TVar (Map TermId Term), made :: TVar TermId, seen :: TVar Int }

newService :: IO Service
newService = Service <$> newTVarIO mempty <*> newTVarIO 0 <*> newTVarIO 0

-- hands: held while the size is changed, there and in the program, and while typing is noted.
data Term = Term { termId :: TermId, pty :: Pty, now :: TVar Now, typed :: TVar Typed, hand :: MVar () }

data Now = Now
    { kept :: Seq ByteString      -- ^ the last of what the program wrote,
    , keptSize :: Int
    , end :: Int                  -- ^ and how much it was in all
    , size :: Size
    , typist :: Maybe Int         -- ^ who typed last
    , viewers :: Map Int (Client, Size)
    }

data Typed = Typed { waitingInput :: Seq ByteString, _inputSize :: Int }

data Client = Client { clientId :: Int, outbox :: TVar Outbox }

data Outbox = Outbox
    { queue :: Seq Item
    , waiting :: Map TermId Int   -- ^ bytes of each terminal in the queue
    , messages :: Int             -- ^ and of messages
    , behind :: Set TermId        -- ^ terminals of which it gets no more until all else has gone out
    }

data Item = Message ByteString | Written TermId ByteString

keep :: Int
keep = 256 * 1024

-- What an outbox does, by itself.

tell :: Tell -> Outbox -> Outbox
tell t o = o { queue = queue o |> Message j, messages = messages o + B.length j }
  where j = B.toStrict (encode t)

written :: TermId -> ByteString -> Outbox -> Outbox
written t b o
    | Set.member t (behind o) || B.null b = o
    | n > limit = let o' = forget t o in o' { behind = Set.insert t (behind o') }
    | otherwise = o { queue = more, waiting = Map.insert t n (waiting o) }
  where
    n = Map.findWithDefault 0 t (waiting o) + B.length b
    -- A terminal gives a line at a time: small pieces go together.
    more = case queue o of
        q :|> Written u l | u == t, small l b -> q |> Written t (l <> b)
        q -> q |> Written t b

small :: ByteString -> ByteString -> Bool
small a b = B.length a + B.length b <= 1024

forget :: TermId -> Outbox -> Outbox
forget t o = o { queue = Seq.filter other (queue o), waiting = Map.delete t (waiting o), behind = Set.delete t (behind o) }
  where other = \case { Written u _ -> u /= t; Message _ -> True }

-- | Some of what is to go out.
some :: Outbox -> ([ByteString], Outbox)
some = go 0
  where
    go k o | k >= (65536 :: Int) = ([], o)
    go k o = case queue o of
        Empty -> ([], o)
        Message j :<| q -> (frame j <>) `first'` go (k + B.length j) o { queue = q, messages = messages o - B.length j }
        Written t b :<| q -> (bytesFrame t b <>) `first'` go (k + B.length b) o { queue = q, waiting = Map.adjust (subtract (B.length b)) t (waiting o) }
    first' f (a, b) = (f a, b)

to :: Client -> (Outbox -> Outbox) -> STM ()
to c = modifyTVar' (outbox c)

note :: ByteString -> Now -> Now
note b s = trim s { kept = more, keptSize = keptSize s + B.length b, end = end s + B.length b }
  where
    more = case kept s of
        q :|> l | small l b, let !b' = l <> b -> q |> b'
        q -> q |> b
    trim x = case Seq.viewl (kept x) of
        l :< q | keptSize x > keep -> trim x { kept = q, keptSize = keptSize x - B.length l }
        _ -> x

begins :: Now -> Int
begins s = end s - keptSize s

-- | A client that fell behind goes on with what is kept.
catchUp :: TermId -> Now -> Client -> STM ()
catchUp t s c = do
    o <- readTVar (outbox c)
    when (Set.member t (behind o)) $
        writeTVar (outbox c) (written t (B.concat (toList (kept s))) (tell (Skipped t (begins s)) (forget t o)))

tellSize :: TermId -> Now -> STM ()
tellSize t Now {..} = for_ (Map.toList viewers) $ \(i, (c, _)) -> to c (tell (Resized t size (typist == Just i)))

-- | One client, until it goes: when it does, or cannot be written to, or asks and does not
-- listen, all that is done for it ends.
serve :: Service -> Socket -> IO ()
serve all' s = do
    c <- atomically $ do
        i <- stateTVar (seen all') (\i -> (i, i + 1))
        Client i <$> newTVar (tell Hello (Outbox mempty mempty 0 mempty))
    src <- source s
    let listening = readFrame src >>= mapM_ (\f -> answer all' c f >>= either (atomically . to c . tell . Error) pure >> listening)
        sending = forever (atomically (next all' c) >>= sendMany s)
        deaf = atomically (readTVar (outbox c) >>= check . (> limit) . messages)
    (race_ listening (race_ sending deaf) `catch` \(_ :: IOException) -> pure ()) `finally` atomically (readTVar (terms all') >>= mapM_ (leave c))

leave :: Client -> Term -> STM ()
leave c t = modifyTVar' (now t) $ \s -> s { viewers = Map.delete (clientId c) (viewers s), typist = if typist s == Just (clientId c) then Nothing else typist s }

next :: Service -> Client -> STM [ByteString]
next all' c = do
    o <- readTVar (outbox c)
    if | not (Seq.null (queue o)) -> let (out, o') = some o in out <$ writeTVar (outbox c) o'
       | Just t <- Set.lookupMin (behind o) -> do
            Map.lookup t <$> readTVar (terms all') >>= \case
                Just term -> readTVar (now term) >>= \s -> catchUp t s c
                Nothing -> to c (forget t)
            pure []
       | otherwise -> retry

type Said = Either Text ()

find :: Service -> TermId -> STM (Either Text Term)
find all' t = maybe (Left ("no terminal " <> T.pack (show t))) Right . Map.lookup t <$> readTVar (terms all')

-- | With a terminal that there is.
on :: Service -> TermId -> (Term -> STM (Either Text a)) -> STM (Either Text a)
on all' t f = find all' t >>= either (pure . Left) f

answer :: Service -> Client -> Frame -> IO Said
answer all' c = \case
    Bytes t b -> type' all' c t b
    Json j -> case eitherDecodeStrict j of
        Left why -> pure (Left (T.pack why))
        Right a -> asked a
  where
    me = clientId c
    asked = \case
        Open {..} -> Right <$> do
            r <- try (Pty.start (map encodeUtf8 argv) (encodeUtf8 <$> cwd) [(encodeUtf8 k, encodeUtf8 v) | (k, v) <- Map.toList env] size)
            case r of
                Left e -> atomically (to c (tell (Failed n (T.pack (show (e :: IOException))))))
                Right p -> begin all' p size (to c . tell . Opened n)
        Attach t size -> atomically $ on all' t $ \Term {..} -> do
            s <- readTVar now
            writeTVar now s { viewers = Map.insert me (c, size) (viewers s) }
            to c $ written t (B.concat (toList (kept s))) . tell (Attached t (sizeOf s) (typist s == Just me) (begins s)) . (\o -> o { behind = Set.delete t (behind o) })
            pure (Right ())
        Want t size -> sized all' c t (\s -> if typist s == Just me then Just size else Nothing) (Just size)
        Detach t -> atomically $ on all' t $ \term -> Right () <$ (leave c term >> to c (forget t))
        Close t -> atomically (find all' t) >>= traverse (Pty.hangUp . pty)
        List -> Right <$> atomically (do
            l <- readTVar (terms all') >>= mapM (\t -> (\s -> Listed (termId t) (sizeOf s) (Map.size (viewers s))) <$> readTVar (now t)) . toList
            to c (tell (Listing l)))

sizeOf :: Now -> Size
sizeOf Now {..} = size

-- | Notes what size this client wants, if it says so, and gives the terminal the one that `to'` makes of it.
sized :: Service -> Client -> TermId -> (Now -> Maybe Size) -> Maybe Size -> IO Said
sized all' c t new wants = atomically (find all' t) >>= either (pure . Left) (\term -> withMVar (hand term) $ \_ -> change term)
  where
    me = clientId c
    change Term {..} = do
        r <- atomically $ do
            s <- readTVar now
            case Map.lookup me (viewers s) of
                Nothing -> pure (Left "not looking at it")
                Just (_, had) -> do
                    let s' = s { viewers = Map.insert me (c, maybe had id wants) (viewers s) }
                    case new s' of
                        Just z | z /= sizeOf s -> do
                            let s'' = withSize z s'
                            writeTVar now s''
                            tellSize t s''
                            pure (Right (Just z))
                        _ -> Right Nothing <$ writeTVar now s'
        traverse (mapM_ (Pty.resize pty)) r

withSize :: Size -> Now -> Now
withSize z Now {..} = Now { size = z, .. }

type' :: Service -> Client -> TermId -> ByteString -> IO Said
type' all' c t b = atomically (find all' t) >>= either (pure . Left) (\term -> withMVar (hand term) $ \_ -> do
    r <- atomically $ do
        s <- readTVar (now term)
        case Map.lookup me (viewers s) of
            Nothing -> pure (Left "not looking at it")
            Just (_, z)
                | typist s == Just me && sizeOf s == z -> pure (Right Nothing)
                | otherwise -> do
                    let s' = (withSize z s) { typist = Just me }
                    writeTVar (now term) s'
                    tellSize t s'
                    pure (Right (if sizeOf s == z then Nothing else Just z))
    case r of
        Left e -> pure (Left e)
        Right z -> do
            mapM_ (Pty.resize (pty term)) z
            atomically $ do
                Typed q k <- readTVar (typed term)
                if k + B.length b > limit
                    then pure (Left ("the program in terminal " <> T.pack (show t) <> " does not read"))
                    else Right () <$ writeTVar (typed term) (Typed (q |> b) (k + B.length b)))
  where me = clientId c

-- | The threads of a new terminal, until its program has ended.
begin :: Service -> Pty -> Size -> (TermId -> STM ()) -> IO ()
begin all' p size said = do
    t <- newMVar () >>= \h -> atomically $ do
        i <- stateTVar (made all') (\i -> (i + 1, i + 1))
        t <- Term i p <$> newTVar (Now mempty 0 0 size Nothing mempty) <*> newTVar (Typed mempty 0) <*> pure h
        modifyTVar' (terms all') (Map.insert i t)
        t <$ said i
    void $ async $ do
        Pty.withBoth p $ \get put -> race_ (reading t get) (writing t put)
        status <- Pty.finish p
        atomically $ do
            modifyTVar' (terms all') (Map.delete (termId t))
            s <- readTVar (now t)
            for_ (viewers s) $ \(c, _) -> catchUp (termId t) s c >> to c (tell (Exit (termId t) status))
  where
    reading t get = get >>= mapM_ (\b -> do
        atomically $ do
            modifyTVar' (now t) (note b)
            s <- readTVar (now t)
            for_ (viewers s) $ \(c, _) -> to c (written (termId t) b)
        reading t get)
    writing t put = do
        b <- atomically $ waitingInput <$> readTVar (typed t) >>= \case { b :<| _ -> pure b; Empty -> retry }
        put b
        atomically $ modifyTVar' (typed t) $ \(Typed q k) -> Typed (Seq.drop 1 q) (k - B.length b)
        writing t put

endAll :: Service -> IO ()
endAll all' = readTVarIO (terms all') >>= mapM_ (Pty.hangUp . pty)
