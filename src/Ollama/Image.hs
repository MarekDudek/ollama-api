{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Image
  ( ImageRequest
  , ImageOptions (..)
  , ImageProgress (..)
  , ImageFrame (..)
  , mkImageRequest
  , encodeImageRequest
  , decodeImageFrame
  , decodeImageBytes
  , imageStreaming
  , ImageAssemblyError (..)
  , gatherImage
  , completeImage
  ) where

import Prelude
  ( Bool (False), Either (Left, Right), Eq, Int, Maybe (Nothing, Just), Show, String, any, div, either, fail
  , maybe, not, otherwise, pure, toInteger, traverse, ($), (.), (<=), (>), (||), (&&), (++), (==), (/=)
  , (+), (*), (<$>), (=<<), (>>=)
  )

import Control.Monad (when)
import Data.Aeson (encode, object, (.:?), (.=))
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (length, null)
import qualified Data.ByteString.Base64 as Base64 (decode)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Int (Int64)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import qualified Data.Text as Text (length, null, strip)
import Data.Text.Encoding (encodeUtf8)
import Ollama.JSON (optionalField)
import Ollama.Reply (FixedFields (..), ReplyDecoder, decodeReply, nonnegative)
import Ollama.Model (Model, modelText)

data ImageOptions = ImageOptions (Maybe Int64) (Maybe Int64) (Maybe Int64)
  deriving (Eq, Show)

data ImageRequest = ImageRequest Model Text (Maybe Bool) ImageOptions
  deriving (Eq, Show)

mkImageRequest :: Model -> Text -> Maybe Bool -> ImageOptions -> Either String ImageRequest
mkImageRequest model prompt streaming options@(ImageOptions width height steps)
  | Text.null (Text.strip prompt) = Left "--prompt requires a nonblank prompt"
  | any (maybe False (<= 0)) [width, height, steps] = Left "image options must be positive integers"
  | otherwise = Right (ImageRequest model prompt streaming options)

encodeImageRequest :: ImageRequest -> LBS.ByteString
encodeImageRequest (ImageRequest model prompt streaming (ImageOptions width height steps)) =
  encode $ object $ ["model" .= modelText model, "prompt" .= prompt] ++ optionalField "stream" streaming
    ++ optionalField "width" width ++ optionalField "height" height ++ optionalField "steps" steps

data ImageProgress = ImageProgress (Maybe Int64) (Maybe Int64)
  deriving (Eq, Show)

data ImageFrame = ImageFrame
  { imageDone :: Bool
  , imageProgress :: ImageProgress
  , frameImage :: Maybe ByteString
  }
  deriving (Eq, Show)

decodeImageFrame :: ReplyDecoder ImageFrame
decodeImageFrame = decodeReply (FixedFields ["done", "completed", "total", "image"] []) $ \fields -> do
  done <- fromMaybe False <$> fields .:? "done"
  completed <- traverse nonnegative =<< fields .:? "completed"
  total <- traverse nonnegative =<< fields .:? "total"
  encoded <- fields .:? "image"
  image <- traverse (either fail pure . decodeImageBytes imageBytes) encoded
  when (not done && completed == Nothing && total == Nothing && image == Nothing) $
    fail "missing image progress or completion"
  pure (ImageFrame done (ImageProgress completed total) image)

decodeImageBytes :: Int -> Text -> Either String ByteString
decodeImageBytes limit text
  | limit <= 0 || Text.null text = Left "missing generated image"
  | toInteger (Text.length text) > encodedBound = Left "generated image exceeds the size limit"
  | otherwise = do
      let encoded = encodeUtf8 text
      when (toInteger (BS.length encoded) > encodedBound) (Left "generated image exceeds the size limit")
      bytes <- Base64.decode encoded
      if validImageBytes limit bytes
        then Right bytes
        else Left "generated image exceeds the size limit"
  where
    encodedBound = 4 * ((toInteger limit + 2) `div` 3)

validImageBytes :: Int -> ByteString -> Bool
validImageBytes limit bytes = not (BS.null bytes) && BS.length bytes <= limit

imageBytes :: Int
imageBytes = 16 * 1024 * 1024

imageStreaming :: ImageRequest -> Bool
imageStreaming (ImageRequest _ _ streaming _) = streaming /= Just False

data ImageAssemblyError = MultipleImages | MissingImage
  deriving (Eq, Show)

-- Retain at most one usable image, including when a caller supplies the bytes.
gatherImage :: Maybe ByteString -> ImageFrame -> Either ImageAssemblyError (Maybe ByteString)
gatherImage prior frame
  | any (maybe False (not . validImageBytes imageBytes)) [prior, incoming] = Left MissingImage
  | otherwise = case (prior, incoming) of
      (Just _, Just _) -> Left MultipleImages
      (Nothing, Just bytes) -> Right (Just bytes)
      (_, Nothing) -> Right prior
  where
    incoming = frameImage frame

completeImage :: Maybe ByteString -> ImageFrame -> Either ImageAssemblyError ByteString
completeImage prior final
  | imageDone final = gatherImage prior final >>= maybe (Left MissingImage) Right
  | otherwise = Left MissingImage
