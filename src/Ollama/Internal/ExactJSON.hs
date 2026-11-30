{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.ExactJSON
  ( decodeExact, rewriteExactObject, JSONStep (Member, Elements), validateWireValues
  ) where

import Prelude
  ( Bool (True), Either (Left, Right), Maybe (Just, Nothing), String, otherwise, pure, (.), (-), (==), (<$>), (<$)
  )

import Data.Aeson (Key, Object, Value, eitherDecodeStrict', withObject)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens (TkArrayOpen, TkRecordOpen, TkText))
import Data.Aeson.Encoding (Encoding, encodingToLazyByteString)
import qualified Data.Aeson.Key as Key (fromText)
import qualified Data.Aeson.KeyMap as KeyMap (KeyMap, lookup, null)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (concat, drop, length, take)
import qualified Data.ByteString.Char8 as Char8 (dropWhile, dropWhileEnd, uncons)
import qualified Data.ByteString.Lazy as LBS (toStrict)
import Ollama.Internal.CheckedJSON (checkStructure, jsonSpace, scanNumbers)

-- Reject exponents that cannot safely enter Scientific before decoding the
-- original bytes. System One and native exact replies depend on this policy.
decodeExact :: ByteString -> Either String Value
decodeExact input = do
  projection <- scanNumbers True input
  case projection of
    Just _ -> Left "JSON exponent out of range"
    Nothing -> do
      _ <- checkStructure (bsToTokens input)
      eitherDecodeStrict' input

-- Replace selected top-level values and copy the other bytes from the checked
-- document. Re-encoding a Value would lose the spelling of JSON numbers.
rewriteExactObject :: (Object -> Parser (KeyMap.KeyMap Encoding)) -> ByteString -> Either String ByteString
rewriteExactObject replacements input = do
  document <- decodeExact input
  fields <- parseEither (withObject "JSON object" replacements) document
  if KeyMap.null fields
    then pure compact
    else BS.concat . ("{" :) <$> rewrite fields (BS.drop 1 compact)
  where
    compact = Char8.dropWhileEnd jsonSpace (skipSpace input)
    skipSpace = Char8.dropWhile jsonSpace
    prefix bytes rest = BS.take (BS.length bytes - BS.length rest) bytes

    rewrite fields remaining = case bsToTokens (skipSpace remaining) of
      TkText key afterKey -> do
        let valueStart = afterDelimiter afterKey
        afterValue <- checkStructure (bsToTokens valueStart)
        let valueBytes = case KeyMap.lookup (Key.fromText key) fields of
              Just replacement -> LBS.toStrict (encodingToLazyByteString replacement)
              Nothing -> prefix valueStart afterValue
        rest <- case Char8.uncons (skipSpace afterValue) of
          Just (',', next) -> (prefix afterValue next :) <$> rewrite fields next
          _ -> pure [afterValue]
        pure (prefix remaining valueStart : valueBytes : rest)
      _ -> Left "expected a JSON object key"

data JSONStep = Member (Key -> Bool) | Elements

-- Visit the original value tokens at a schema path after checking the JSON
-- document. Use this when decoding into a Value loses relevant wire syntax.
validateWireValues :: [JSONStep] -> (ByteString -> Either String ()) -> ByteString -> Either String ()
validateWireValues path validate input = () <$ visit path input
  where
    visit steps bytes = case (steps, tokens) of
      ([], _) -> do
        rest <- checkStructure tokens
        validate (BS.take (BS.length start - BS.length rest) start)
        pure rest
      (Elements : next, TkArrayOpen _) -> visitItems ']' (visit next) (BS.drop 1 start)
      (Member matches : next, TkRecordOpen _) -> visitItems '}' (visitMember matches next) (BS.drop 1 start)
      _ -> checkStructure tokens
      where
        start = Char8.dropWhile jsonSpace bytes
        tokens = bsToTokens start

    visitMember matches next bytes = case bsToTokens bytes of
      TkText key afterKey
        | matches (Key.fromText key) -> visit next (afterDelimiter afterKey)
        | otherwise -> checkStructure (bsToTokens (afterDelimiter afterKey))
      _ -> Left "expected a JSON object key"

    visitItems closing item bytes = case Char8.uncons start of
      Just (end, rest) | end == closing -> Right rest
      _ -> do
        remaining <- item start
        case Char8.uncons (Char8.dropWhile jsonSpace remaining) of
          Just (',', next) -> visitItems closing item next
          Just (end, rest) | end == closing -> Right rest
          _ -> Left "expected a JSON container delimiter"
      where
        start = Char8.dropWhile jsonSpace bytes

-- The checked document establishes the colon, commas and closing delimiters.
afterDelimiter :: ByteString -> ByteString
afterDelimiter = Char8.dropWhile jsonSpace . BS.drop 1 . Char8.dropWhile jsonSpace
