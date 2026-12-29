-- | tmux control mode: what the server says, line by line (TmuxProtocol.swift).
module Tmux (Event (..), Parser, parser, feed, render) where

import Control.Applicative ((<|>))
import Control.Monad (guard)
import Data.Bits (shiftL, (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as B
import Data.ByteString.Builder
import Data.ByteString.Char8 qualified as C
import Data.Maybe (fromMaybe)
import Data.Word (Word8)

-- | Texts are UTF-8 with what was not replaced.
data Event
    = Output Int ByteString
    | Block { ok :: Bool, own :: Bool, answer :: [ByteString] }
    | Layout Int ByteString ByteString
    | Windows
    | Renamed Int ByteString
    | Pane Int Int
    | Window Int
    | Session Int ByteString
    | SessionRenamed ByteString
    | Paused Int
    | Subscription ByteString (Maybe Int) ByteString
    | Exit (Maybe ByteString)
    | Other ByteString

-- | The line that has not ended yet; inside `%begin` its number, whether the command was this
-- client's, and the lines so far, the last one first.
data Parser = Parser [ByteString] (Maybe (ByteString, Bool, [ByteString]))

parser :: Parser
parser = Parser [] Nothing

feed :: Parser -> ByteString -> (Parser, [Event])
feed (Parser partial block) bytes = case C.elemIndex '\n' bytes of
    Nothing -> (Parser (bytes : partial) block, [])
    Just i ->
        let whole = B.concat (reverse (B.take i bytes : partial))
            (block', event) = line block (fromMaybe whole (B.stripSuffix "\r" whole))
            (p, events) = feed (Parser [] block') (B.drop (i + 1) bytes)
         in (p, maybe id (:) event events)

type Open = Maybe (ByteString, Bool, [ByteString])

line :: Open -> ByteString -> (Open, Maybe Event)
line Nothing raw
    | Just r <- B.stripPrefix "%output %" raw = (Nothing, output False r)
    | Just r <- B.stripPrefix "%extended-output %" raw = (Nothing, output True r)
line block raw = case block of
    Just (number, own, ls)
        -- The end must name the same command: a captured screen may itself contain such a line.
        | end || "%error " `B.isPrefixOf` text, _ : _ : k : _ <- words' text, k == number ->
            (Nothing, Just (Block end own (reverse ls)))
        | otherwise -> (Just (number, own, text : ls), Nothing)
      where end = "%end " `B.isPrefixOf` text
    Nothing
        | "%begin" : _ : number : rest <- parts ->
            (Just (number, maybe True odd (listToMaybe' rest >>= int), []), Nothing)
        | "%" `B.isPrefixOf` text -> (Nothing, notice text parts <|> Just (Other text))
        | B.null text -> (Nothing, Nothing)
        | otherwise -> (Nothing, Just (Other text))
  where
    text = repaired raw
    parts = splitAtMost 4 text

-- | What is not UTF-8 is replaced as Swift does it: as much as could begin a character by one
-- U+FFFD (the text package puts one for each byte).
repaired :: ByteString -> ByteString
repaired b
    | B.isValidUtf8 b = b
    | otherwise = B.concat (go b)
  where
    go s = case B.uncons s of
        Nothing -> []
        Just (c, rest) ->
            let (more, second) = if
                    | c < 0x80 -> (0, any')
                    | c >= 0xC2 && c <= 0xDF -> (1, any')
                    | c == 0xE0 -> (2, between 0xA0 0xBF)
                    | c == 0xED -> (2, between 0x80 0x9F)
                    | c >= 0xE1 && c <= 0xEF -> (2, any')
                    | c == 0xF0 -> (3, between 0x90 0xBF)
                    | c >= 0xF1 && c <= 0xF3 -> (3, any')
                    | c == 0xF4 -> (3, between 0x80 0x8F)
                    | otherwise -> (-1, any')
                found = length (takeWhile id (zipWith ($) (second : repeat any') (B.unpack (B.take more rest))))
                (this, next) = B.splitAt (1 + found) s
             in (if found == more then this else "\xEF\xBF\xBD") : go next
    any' = between 0x80 0xBF
    between :: Word8 -> Word8 -> Word8 -> Bool
    between x y c = c >= x && c <= y

notice :: ByteString -> [ByteString] -> Maybe Event
notice text = \case
    "%layout-change" : w : layout : rest -> do
        w' <- sigil "@" w
        pure (Layout w' layout (case rest of { [] -> layout; r : _ -> C.takeWhile (/= ' ') r }))
    k : _ | k `elem` ["%window-add", "%window-close", "%unlinked-window-add", "%unlinked-window-close"] -> Just Windows
    k : w : _ | k `elem` ["%window-renamed", "%unlinked-window-renamed"] -> (`Renamed` third) <$> sigil "@" w
    "%window-pane-changed" : w : p : _ -> Pane <$> sigil "@" w <*> sigil "%" p
    "%session-window-changed" : _ : w : _ -> Window <$> sigil "@" w
    "%session-changed" : s : _ -> (`Session` third) <$> sigil "$" s
    "%session-renamed" : _ -> Just (SessionRenamed (B.drop (B.length "%session-renamed ") text))
    "%pause" : p : _ -> Paused <$> sigil "%" p
    "%subscription-changed" : _ -> do
        let (before, value) = B.breakSubstring " : " text
            ws = words' before
        guard (not (B.null value))
        pure (Subscription (case ws of { _ : name : _ -> name; _ -> "" }) (sigil "%" (last ws)) (B.drop 3 value))
    "%exit" : rest -> Just (Exit (B.drop (B.length "%exit ") text <$ listToMaybe' rest))
    _ -> Nothing
  where third = case splitAtMost 3 text of { [_, _, r] -> r; _ -> "" }

-- | `<pane> <data>`, or with pause-after `<pane> <age> … : <data>`.
output :: Bool -> ByteString -> Maybe Event
output extended r = do
    (pane, rest) <- C.readInt r
    guard (C.all (`elem` ['0' .. '9']) (B.take 1 r))
    body <- B.stripPrefix " " rest
    Output pane . unescape <$> if extended then B.stripPrefix " : " (snd (B.breakSubstring " : " body)) else Just body

-- | `\ooo` back to the byte; everything else as it is.
unescape :: ByteString -> ByteString
unescape b = B.concat (go b)
  where
    go s | B.null rest = [plain]
         | Just [x, y, z] <- mapM octal (B.unpack three), B.length three == 3 =
            plain : B.singleton (x `shiftL` 6 .|. y `shiftL` 3 .|. z) : go (B.drop 4 rest)
         | otherwise = plain : "\\" : go (B.drop 1 rest)
      where (plain, rest) = C.break (== '\\') s
            three = B.take 3 (B.drop 1 rest)
    octal :: Word8 -> Maybe Word8
    octal c = if c >= 0x30 && c <= 0x37 then Just (c - 0x30) else Nothing

sigil :: ByteString -> ByteString -> Maybe Int
sigil s b = B.stripPrefix s b >>= int

int :: ByteString -> Maybe Int
int b = case C.readInt b of { Just (i, "") -> Just i; _ -> Nothing }

words' :: ByteString -> [ByteString]
words' = filter (not . B.null) . C.split ' '

splitAtMost :: Int -> ByteString -> [ByteString]
splitAtMost 1 b = [b]
splitAtMost k b = case C.break (== ' ') b of
    (a, r) | B.null r -> [a]
           | otherwise -> a : splitAtMost (k - 1) (B.drop 1 r)

listToMaybe' :: [a] -> Maybe a
listToMaybe' = foldr (const . Just) Nothing

render :: Event -> Builder
render = \case
    Output p d -> l ["output", intDec p, h d]
    Block o w a -> l (["block", if o then "ok" else "error", if w then "own" else "other", intDec (length a)] <> map h a)
    Layout w a b -> l ["layout", intDec w, h a, h b]
    Windows -> "windows"
    Renamed w a -> l ["renamed", intDec w, h a]
    Pane w p -> l ["pane", intDec w, intDec p]
    Window w -> l ["window", intDec w]
    Session i a -> l ["session", intDec i, h a]
    SessionRenamed a -> l ["session-renamed", h a]
    Paused p -> l ["paused", intDec p]
    Subscription a p v -> l ["subscription", h a, maybe "-" intDec p, h v]
    Exit r -> l ("exit" : foldMap (pure . h) r)
    Other a -> l ["other", h a]
  where
    l = foldr1 (\a b -> a <> " " <> b)
    h b = if B.null b then "-" else byteStringHex b
