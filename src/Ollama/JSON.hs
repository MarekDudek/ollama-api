{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.JSON
  ( CheckedObject, validateObject, objectEncoding, jsonSpace, optionalValue, optionalField
  ) where

import Prelude (Either (Left, Right), Maybe, String, maybe, (.), (>>=))
import Data.Aeson (FromJSON (parseJSON), Key, Object, ToJSON, (.=))
import Data.Aeson.Decoding.Tokens (Tokens (TkRecordOpen))
import Data.Aeson.Encoding (Encoding, unsafeToEncoding)
import qualified Data.Aeson.KeyMap as KeyMap (lookup)
import Data.Aeson.Types (Pair, parseMaybe)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Builder as Builder (byteString)
import qualified Data.ByteString.Char8 as Char8 (dropWhile, dropWhileEnd)
import Ollama.Internal.CheckedJSON (jsonSpace, validateDocument)

newtype CheckedObject = CheckedObject ByteString

validateObject :: ByteString -> Either String CheckedObject
validateObject input = do
  tokens <- validateDocument input
  case tokens of
    TkRecordOpen _ -> Right (CheckedObject (trim input))
    _ -> Left "expected a JSON object"
  where
    trim = Char8.dropWhileEnd jsonSpace . Char8.dropWhile jsonSpace

objectEncoding :: CheckedObject -> Encoding
objectEncoding (CheckedObject bytes) = unsafeToEncoding (Builder.byteString bytes)

-- A missing key or failed FromJSON parse yields Nothing. Explicit null
-- follows the target type's FromJSON instance (e.g. Maybe accepts null).
-- Use only for best-effort optional fields, not strict schema validation.
optionalValue :: FromJSON a => Key -> Object -> Maybe a
optionalValue key fields = KeyMap.lookup key fields >>= parseMaybe parseJSON
-- Omit Nothing; encode every Just value using its ToJSON instance,
-- including values whose encoding is null, false, zero or empty.
optionalField :: ToJSON a => Key -> Maybe a -> [Pair]
optionalField name = maybe [] (\value -> [name .= value])
