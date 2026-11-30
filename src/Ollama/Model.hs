{-# LANGUAGE NoImplicitPrelude #-}

module Ollama.Model (Model, mkModel, modelText) where

import Data.Char (isSpace)
import Data.Text (Text)
import qualified Data.Text as Text (all)
import Prelude (Eq, Maybe (Just, Nothing), Show, otherwise)

newtype Model = Model Text
  deriving (Eq, Show)

-- Preserve spelling; only wholly empty or whitespace-only names are invalid.
mkModel :: Text -> Maybe Model
mkModel value
  | Text.all isSpace value = Nothing
  | otherwise = Just (Model value)

modelText :: Model -> Text
modelText (Model value) = value
