{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

-- A deliberately small vertical slice proving the package boundary.
-- No IO, HTTP client, credentials, streaming or filesystem is owned here.
module Ollama.Delete
  ( DeleteRequest
  , mkDeleteRequest
  , deleteModelName
  , deleteMethod
  , deletePath
  , deleteContentType
  , deleteSuccessStatus
  , encodeDeleteRequest
  , DeleteResponseError (..)
  , decodeDeleteSuccessBody
  ) where

import Data.Aeson (encode, object, (.=))
import qualified Data.ByteString as BS (null)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Text (Text)
import Ollama.Model (Model, mkModel, modelText)
import Prelude (Either (Left, Right), Eq, Int, Maybe, Show, fmap, not, otherwise, (.))

newtype DeleteRequest = DeleteRequest Model
  deriving (Eq, Show)

-- The actual native model validator rejects only blank/whitespace names;
-- it preserves the spelling rather than trimming or normalizing the input.
mkDeleteRequest :: Text -> Maybe DeleteRequest
mkDeleteRequest = fmap DeleteRequest . mkModel

deleteModelName :: DeleteRequest -> Text
deleteModelName (DeleteRequest value) = modelText value

deleteMethod :: ByteString
deleteMethod = "DELETE"

deletePath :: ByteString
deletePath = "/api/delete"

deleteContentType :: ByteString
deleteContentType = "application/json"

deleteSuccessStatus :: Int
deleteSuccessStatus = 200

encodeDeleteRequest :: DeleteRequest -> LBS.ByteString
encodeDeleteRequest (DeleteRequest name) = encode (object ["model" .= modelText name])

data DeleteResponseError = UnexpectedDeleteBody
  deriving (Eq, Show)

-- The client admits only the declared successful HTTP status before calling
-- this pure body decoder. Error HTTP statuses belong to the executor.
decodeDeleteSuccessBody :: ByteString -> Either DeleteResponseError ()
decodeDeleteSuccessBody body
  | not (BS.null body) = Left UnexpectedDeleteBody
  | otherwise = Right ()
