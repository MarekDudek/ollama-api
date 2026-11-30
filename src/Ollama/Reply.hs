{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Reply
  ( Reply, replyBytes, replyValue, replyDocument, replyFields
  , FixedFields (..), fixedMember
  , ReplyDecoder, decodeReply, optional, nonnegative
  , WireTime (..), utcTime, parseWireTime
  ) where

import Prelude
  ( Either (Left, Right), Eq, Maybe (Just, Nothing), Show, String, elem, fail, lookup, maybe
  , otherwise, pure, traverse, ($), (.), (<>), (>=), (<$>)
  )

import Data.Aeson (FromJSON (parseJSON), Key, Object, Value, withObject, withText, (.:))
import qualified Data.Aeson.KeyMap as KeyMap (lookup, member)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text (stripSuffix, unpack)
import Data.Time (UTCTime, ZonedTime, zonedTimeToUTC)
import Data.Time.Format.ISO8601 (iso8601ParseM)
import Ollama.Internal.ExactJSON (decodeExact)

data Reply a = Reply ByteString a Value FixedFields
  deriving (Eq, Show)

replyBytes :: Reply a -> ByteString
replyBytes (Reply bytes _ _ _) = bytes

replyValue :: Reply a -> a
replyValue (Reply _ value _ _) = value

replyDocument :: Reply a -> Value
replyDocument (Reply _ _ document _) = document

replyFields :: Reply a -> FixedFields
replyFields (Reply _ _ _ fields) = fields

type ReplyDecoder a = ByteString -> Either String (Either Text (Reply a))

-- Fixed members at each object position. Arrays use the schema of their items.
data FixedFields = FixedFields [Key] [(Key, FixedFields)]
  deriving (Eq, Show)

fixedMember :: FixedFields -> Key -> Maybe FixedFields
fixedMember (FixedFields keys nested) key
  | key `elem` keys = Just (FixedFields [] [])
  | otherwise = lookup key nested

decodeReply :: FixedFields -> (Object -> Parser a) -> ReplyDecoder a
decodeReply fixedFields parseBody bytes = do
  document <- decodeExact bytes
  parseEither (withObject "Ollama response" (parse document)) document
  where
    parse document fields
      | KeyMap.member "error" fields = Left <$> fields .: "error"
      | otherwise = Right . (\value -> Reply bytes value document fixedFields) <$> parseBody fields

-- A present field must have its documented type, including nested objects.
optional :: FromJSON a => Object -> Key -> Parser (Maybe a)
optional fields key = traverse parseJSON (KeyMap.lookup key fields)

nonnegative :: Int64 -> Parser Int64
nonnegative value
  | value >= 0 = pure value
  | otherwise = fail "expected a nonnegative integer"

-- Retain the provider's spelling alongside the instant used for time math.
data WireTime = WireTime Text UTCTime
  deriving (Eq, Show)

instance FromJSON WireTime where
  parseJSON = withText "UTC timestamp" $ \text -> do
    let utc = maybe text (<> "Z") (Text.stripSuffix "+00:00" text)
    instant <- iso8601ParseM (Text.unpack utc)
    pure (WireTime text instant)

-- The local server may report its expiry in its local time zone.
parseWireTime :: Text -> Parser WireTime
parseWireTime text =
  case iso8601ParseM (Text.unpack text) of
    Just instant -> pure (WireTime text instant)
    Nothing -> do
      zoned <- iso8601ParseM (Text.unpack text) :: Parser ZonedTime
      pure (WireTime text (zonedTimeToUTC zoned))

utcTime :: WireTime -> UTCTime
utcTime (WireTime _ instant) = instant
