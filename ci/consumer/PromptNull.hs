module PromptNull where

import Ollama.Native.Contracts (LegacyEmbeddingsRequest (LegacyEmbeddingsRequest), Model)

request :: Model -> LegacyEmbeddingsRequest
request model = LegacyEmbeddingsRequest model Nothing Nothing Nothing Nothing
