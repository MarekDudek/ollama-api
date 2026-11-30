{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Web
  ( searchEndpoint, fetchEndpoint
  , SearchRequest
  , FetchRequest
  , SearchResult (..)
  , FetchResult (..)
  , mkSearchRequest
  , mkFetchRequest
  , encodeSearch
  , encodeFetch
  , decodeSearch
  , decodeFetch
  ) where

import Prelude
  ( Bool (False), Either (Left, Right), Eq, Maybe (Just), Show, String, elem, map, maybe, not, null
  , otherwise, ($), (<=), (++), (<$>), (<*>)
  )

import Data.Aeson (FromJSON (parseJSON), encode, object, withObject, (.:), (.:?), (.=))
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Int (Int64)
import Data.Char (toLower)
import Data.Text (Text)
import qualified Data.Text as Text (null, strip, unpack)
import Ollama.JSON (optionalField)
import Ollama.Reply (FixedFields (..), ReplyDecoder, decodeReply)
import Network.URI (URI (uriAuthority, uriScheme), URIAuth (uriRegName, uriUserInfo), parseURI)
import Ollama.Internal.JSONEndpoint (JSONEndpoint, postJSON)

searchEndpoint, fetchEndpoint :: JSONEndpoint
searchEndpoint = postJSON "/api/web_search"
fetchEndpoint = postJSON "/api/web_fetch"

data SearchRequest = SearchRequest Text (Maybe Int64)
  deriving (Eq, Show)

newtype FetchRequest = FetchRequest Text
  deriving (Eq, Show)

mkSearchRequest :: Text -> Maybe Int64 -> Either String SearchRequest
mkSearchRequest query count
  | Text.null (Text.strip query) = Left "--query requires a nonblank search query"
  | maybe False (<= 0) count = Left "--max-results requires a positive count"
  | otherwise = Right (SearchRequest query count)

mkFetchRequest :: Text -> Either String FetchRequest
mkFetchRequest url
  | Just uri <- parseURI (Text.unpack url)
  , map toLower (uriScheme uri) `elem` ["http:", "https:"]
  , Just authority <- uriAuthority uri
  , not (null (uriRegName authority)), null (uriUserInfo authority) = Right (FetchRequest url)
  | otherwise = Left "--url requires an absolute HTTP or HTTPS URL without user information"

encodeSearch :: SearchRequest -> LBS.ByteString
encodeSearch (SearchRequest query count) =
  encode (object (["query" .= query] ++ optionalField "max_results" count))

encodeFetch :: FetchRequest -> LBS.ByteString
encodeFetch (FetchRequest url) = encode (object ["url" .= url])

data SearchResult = SearchResult (Maybe Text) (Maybe Text) (Maybe Text)
  deriving (Eq, Show)

instance FromJSON SearchResult where
  parseJSON = withObject "web search result" $ \fields ->
    SearchResult <$> fields .:? "title" <*> fields .:? "url" <*> fields .:? "content"

data FetchResult = FetchResult (Maybe Text) (Maybe Text) (Maybe [Text])
  deriving (Eq, Show)

decodeSearch :: ReplyDecoder [SearchResult]
decodeSearch = decodeReply (FixedFields [] [("results", FixedFields ["title", "url", "content"] [])])
  (.: "results")

decodeFetch :: ReplyDecoder FetchResult
decodeFetch = decodeReply (FixedFields ["title", "content", "links"] []) $ \fields ->
  FetchResult <$> fields .:? "title" <*> fields .:? "content" <*> fields .:? "links"
