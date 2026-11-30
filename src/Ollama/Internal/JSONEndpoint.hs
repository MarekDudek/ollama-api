{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.JSONEndpoint
  ( JSONEndpoint, getJSON, postJSON
  , endpointMethod, endpointPath, endpointContentType, endpointSuccessStatus
  ) where

import Data.ByteString (ByteString)
import Prelude (Eq, Int, Show)

data JSONEndpoint = JSONEndpoint ByteString ByteString ByteString Int
  deriving (Eq, Show)

endpointMethod :: JSONEndpoint -> ByteString
endpointMethod (JSONEndpoint method _ _ _) = method

endpointPath :: JSONEndpoint -> ByteString
endpointPath (JSONEndpoint _ path _ _) = path

endpointContentType :: JSONEndpoint -> ByteString
endpointContentType (JSONEndpoint _ _ contentType _) = contentType

endpointSuccessStatus :: JSONEndpoint -> Int
endpointSuccessStatus (JSONEndpoint _ _ _ status) = status

getJSON, postJSON :: ByteString -> JSONEndpoint
getJSON path = JSONEndpoint "GET" path "application/json" 200
postJSON path = JSONEndpoint "POST" path "application/json" 200
