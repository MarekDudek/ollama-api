module PromptMissing where

import Ollama.Native.Contracts (LegacyEmbeddingsRequest (..), Model)

request :: Model -> LegacyEmbeddingsRequest
request model = LegacyEmbeddingsRequest
  { legacyEmbeddingsModel = model
  , legacyEmbeddingsRunner = Nothing
  , legacyEmbeddingsKeepAlive = Nothing
  , legacyEmbeddingsOptions = Nothing
  }
