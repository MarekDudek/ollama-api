{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Endpoint
  ( JSONEndpoint, endpointMethod, endpointPath, endpointContentType, endpointSuccessStatus
  , CloudOrigin, cloudOrigin, cloudScheme, cloudHost, cloudPort, CloudAuthorization (..), cloudAuthorization
  ) where

import Data.ByteString (ByteString)
import Ollama.Internal.JSONEndpoint
  (JSONEndpoint, endpointMethod, endpointPath, endpointContentType, endpointSuccessStatus)
import Prelude (Eq, Int, Show)

data CloudOrigin = CloudOrigin ByteString ByteString Int
  deriving (Eq, Show)

cloudScheme :: CloudOrigin -> ByteString
cloudScheme (CloudOrigin scheme _ _) = scheme

cloudHost :: CloudOrigin -> ByteString
cloudHost (CloudOrigin _ host _) = host

cloudPort :: CloudOrigin -> Int
cloudPort (CloudOrigin _ _ port) = port

cloudOrigin :: CloudOrigin
cloudOrigin = CloudOrigin "https" "ollama.com" 443

data CloudAuthorization = BearerRequired
  deriving (Eq, Show)

cloudAuthorization :: CloudAuthorization
cloudAuthorization = BearerRequired
