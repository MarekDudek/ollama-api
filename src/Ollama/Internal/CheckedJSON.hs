{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.CheckedJSON
  ( validateDocument, decodeChecked, checkStructure, scanNumbers, jsonSpace
  ) where

import Prelude
  ( Bool (False), Char, Either (Left, Right), Int, Maybe (Nothing, Just), String
  , fmap, maxBound, not, otherwise, pure, quot, reverse, show, snd
  , (&&), (.), ($), (||), (==), (/=), (>), (>=), (<=), (+), (-), (*), (++)
  )
import Data.Aeson (Object, Value (Object), eitherDecodeStrict')
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens
  ( Tokens (TkLit, TkText, TkNumber, TkArrayOpen, TkRecordOpen, TkErr)
  , TkArray (TkItem, TkArrayEnd, TkArrayErr), TkRecord (TkPair, TkRecordEnd, TkRecordErr)
  )
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (concat, drop, empty, length, take)
import qualified Data.ByteString.Char8 as Char8 (all, dropWhile, pack, takeWhile, uncons)
import qualified Data.Aeson.KeyMap as KeyMap (KeyMap, empty, insert, member)

-- Check the original document before the caller applies its root shape rule.
validateDocument :: ByteString -> Either String (Tokens ByteString String)
validateDocument input = do
  _ <- scanNumbers False input
  let tokens = bsToTokens input
  rest <- checkStructure tokens
  if Char8.all jsonSpace rest
    then Right tokens
    else Left "trailing data after JSON document"

-- Decode the original record for the response schema. Only optional metadata
-- uses a separate projection when Aeson's Int exponent cannot hold a number.
decodeChecked :: Bool -> ByteString -> Either String (Value, Maybe Object)
decodeChecked useNumbers input = do
  projection <- scanNumbers useNumbers input
  _ <- checkStructure (bsToTokens input)
  value <- eitherDecodeStrict' input
  metadata <- case projection of
    Nothing -> Right Nothing
    Just bytes -> do
      projected <- eitherDecodeStrict' bytes
      case projected of
        Object fields -> Right (Just fields)
        _ -> Right Nothing
  pure (value, metadata)

-- The four whitespace characters admitted by the JSON grammar.
jsonSpace :: Char -> Bool
jsonSpace char = char == ' ' || char == '\t' || char == '\n' || char == '\r'

-- Check one value's structure and return its suffix. Run the lexical number
-- guard first when the tokens come from unchecked input.
checkStructure :: Tokens ByteString String -> Either String ByteString
checkStructure = fmap snd . uniqueKeys 0 maxJsonValues

-- Count raw digits, including leading exponent zeros. Beyond the small
-- integer range, accumulating decimal digits can repeatedly touch all of
-- the coefficient/exponent's limbs. Charge more for longer runs and share
-- the work budget across every number in the document.
maxCoefficientDigits, maxExponentDigits, maxNumericWork :: Int
maxCoefficientDigits = 512
maxExponentDigits = 64
maxNumericWork = 4 * 1024 * 1024

-- This lexical pass runs before even the strict Number field in Aeson's
-- tokens can be forced. Aeson still checks grammar on the original bytes.
-- Collect replacements only for the optional metadata view, and only when
-- a bounded exponent is too wide for Scientific. Exact zero stays zero.
scanNumbers :: Bool -> ByteString -> Either String (Maybe ByteString)
scanNumbers useNumbers input = scan maxNumericWork [] input input
  where
    maxExponent = Char8.pack (show (maxBound - BS.length input - 1))
    work digits = digits * ((digits + 15) `quot` 16)

    scan !remaining chunks pending unscanned =
      let rest = Char8.dropWhile (\c -> c /= '"' && c /= '-' && not (digit c)) unscanned
       in case Char8.uncons rest of
            Nothing -> Right $ case chunks of
              [] -> Nothing
              _ -> Just (BS.concat (reverse (pending : chunks)))
            Just ('"', body) -> scan remaining chunks pending (skipString body)
            Just _ -> do
              (whole, afterWhole) <- digitsWithin maxCoefficientDigits coefficientLimit (skipSign (== '-') rest)
              (fraction, afterFraction) <- case Char8.uncons afterWhole of
                Just ('.', body) -> digitsWithin (maxCoefficientDigits - BS.length whole) coefficientLimit body
                _ -> Right (BS.empty, afterWhole)
              (exponentBytes, after) <- case Char8.uncons afterFraction of
                Just (c, body) | c == 'e' || c == 'E' ->
                  digitsWithin maxExponentDigits exponentLimit (skipSign (\sign -> sign == '+' || sign == '-') body)
                _ -> Right (BS.empty, afterFraction)
              let coefficientDigits = BS.length whole + BS.length fraction
                  exponentDigits = BS.length exponentBytes
                  cost = work coefficientDigits + work exponentDigits
              if cost > remaining
                then exceeded "numeric work" maxNumericWork
                else if useNumbers && tooWide exponentBytes
                  then let prefix = BS.take (BS.length pending - BS.length rest) pending
                           replacement = if Char8.all (== '0') whole && Char8.all (== '0') fraction
                             then "0" else "null"
                        in scan (remaining - cost) (replacement : prefix : chunks) after after
                  else scan (remaining - cost) chunks pending after

    -- Only look one digit past the remaining allowance, even for a run
    -- of several million digits. Advance by the accepted run length.
    digitsWithin allowance failure bytes
      | count > allowance = failure
      | otherwise = Right (digits, BS.drop count bytes)
      where
        digits = Char8.takeWhile digit (BS.take (allowance + 1) bytes)
        count = BS.length digits

    coefficientLimit = exceeded "coefficient digit" maxCoefficientDigits
    exponentLimit = exceeded "exponent digit" maxExponentDigits

    tooWide exponentBytes =
      let significant = Char8.dropWhile (== '0') exponentBytes
       in (BS.length significant, significant) > (BS.length maxExponent, maxExponent)

    exceeded name limit = Left ("JSON " ++ name ++ " limit exceeded (" ++ show limit ++ ")")

    skipSign signed bytes = case Char8.uncons bytes of
      Just (first, rest) | signed first -> rest
      _ -> bytes

    skipString body =
      case Char8.uncons (Char8.dropWhile (\c -> c /= '"' && c /= '\\') body) of
        Just ('\\', escaped) -> skipString (BS.drop 1 escaped)
        Just (_, after) -> after
        Nothing -> BS.empty

    digit c = c >= '0' && c <= '9'

-- A root container has depth one. Every JSON value, including a container,
-- spends one unit; object keys and closing delimiters spend none.
maxJsonDepth, maxJsonValues :: Int
maxJsonDepth = 64
maxJsonValues = 262144

-- Inspect decoded keys and bound structural work before building a Value.
-- Carry the remaining budget across siblings, including ignored metadata.
uniqueKeys :: Int -> Int -> Tokens k String -> Either String (Int, k)
uniqueKeys !depth !remaining tokens
  | remaining <= 0 = Left ("JSON value limit exceeded (" ++ show maxJsonValues ++ ")")
  | otherwise = case tokens of
      TkLit _ rest -> Right (remaining - 1, rest)
      TkText _ rest -> Right (remaining - 1, rest)
      TkNumber _ rest -> Right (remaining - 1, rest)
      TkArrayOpen items
        | depth >= maxJsonDepth -> Left ("JSON depth limit exceeded (" ++ show maxJsonDepth ++ ")")
        | otherwise -> uniqueArray (depth + 1) (remaining - 1) items
      TkRecordOpen fields
        | depth >= maxJsonDepth -> Left ("JSON depth limit exceeded (" ++ show maxJsonDepth ++ ")")
        | otherwise -> uniqueRecord (depth + 1) (remaining - 1) KeyMap.empty fields
      TkErr message -> Left message

uniqueArray :: Int -> Int -> TkArray k String -> Either String (Int, k)
uniqueArray !depth !remaining items = case items of
  TkItem value -> do
    (left, rest) <- uniqueKeys depth remaining value
    uniqueArray depth left rest
  TkArrayEnd rest -> Right (remaining, rest)
  TkArrayErr message -> Left message

uniqueRecord :: Int -> Int -> KeyMap.KeyMap () -> TkRecord k String -> Either String (Int, k)
uniqueRecord !depth !remaining !seen fields = case fields of
  TkPair key value
    | KeyMap.member key seen -> Left ("duplicate JSON key: " ++ show key)
    | otherwise -> do
        (left, rest) <- uniqueKeys depth remaining value
        uniqueRecord depth left (KeyMap.insert key () seen) rest
  TkRecordEnd rest -> Right (remaining, rest)
  TkRecordErr message -> Left message
