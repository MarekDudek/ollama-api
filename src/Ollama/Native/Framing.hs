{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE NoImplicitPrelude #-}

-- | Incremental, byte-limited LF framing for NDJSON. This module handles
-- record boundaries only. Apply the decoder from "Ollama.Native.Operations"
-- to each nonblank record to interpret provider responses and completion.
module Ollama.Native.Framing
  ( PositiveByteCount, positiveByteCount
  , Framer, FrameError (..), FrameStep (..)
  , startFraming, frameNext, finishFraming
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (concat, copy, drop, elemIndex, length, null, take)
import Prelude
  ( Either (Left, Right), Eq, Int, Maybe (Just, Nothing), Show, reverse
  , otherwise, (+), (-), (>), (==)
  )

newtype PositiveByteCount = PositiveByteCount Int
  deriving (Eq, Show)

-- | Validate a strictly positive byte limit for one record.
positiveByteCount :: Int -> Maybe PositiveByteCount
positiveByteCount count
  | count > 0 = Just (PositiveByteCount count)
  | otherwise = Nothing

data Framer = Framer !Int !Int [ByteString]
  deriving (Eq, Show)

data FrameError = RecordTooLarge Int
  deriving (Eq, Show)

-- | Either the pending framer or one record and the untouched remainder.
-- The record excludes LF and retains a preceding CR.
data FrameStep = NeedInput Framer | Frame ByteString ByteString
  deriving (Eq, Show)

-- | Start a fresh record with the chosen byte limit, excluding the LF delimiter.
startFraming :: PositiveByteCount -> Framer
startFraming (PositiveByteCount limit) = Framer limit limit []

-- | Inspect at most one record, returning 'RecordTooLarge' if its limit is
-- exceeded. Feed the remainder into a fresh framer only if interpretation
-- calls for another record.
frameNext :: Framer -> ByteString -> Either FrameError FrameStep
frameNext framer@(Framer limit remaining fragments) chunk
  | BS.null chunk = Right (NeedInput framer)
  | Just end <- BS.elemIndex 10 prefix =
      Right (Frame (joinFragments fragments (BS.take end chunk)) (BS.drop (end + 1) chunk))
  | size > remaining = Left (RecordTooLarge limit)
  | otherwise =
      let !fragment = BS.copy chunk
      in Right (NeedInput (Framer limit (remaining - size) (fragment : fragments)))
  where
    size = BS.length chunk
    prefix = if size > remaining then BS.take (remaining + 1) chunk else chunk

-- | At EOF, retrieve any buffered unterminated record for the caller to
-- consider once. Provider completion requires evidence from the decoder.
finishFraming :: Framer -> Maybe ByteString
finishFraming (Framer limit remaining fragments)
  | limit == remaining = Nothing
  | otherwise = Just (BS.concat (reverse fragments))

joinFragments :: [ByteString] -> ByteString -> ByteString
joinFragments [] record = record
joinFragments fragments record = BS.concat (reverse (record : fragments))
