{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import Data.Text (Text)
import Ollama.Native.Contracts
  ( ChatFinal (..), ChatPart (chatContent), Destination (ConfiguredServer)
  , Metrics (evalCount), RequestIdentity (ConfiguredByExecutor), ServerVersion (..)
  , chatInput, defaultChatOptions, mkModel, replyValue, userMessage
  )
import Ollama.Native.Framing
  ( FrameStep (..), finishFraming, frameNext, positiveByteCount, startFraming )
import Ollama.Native.Operations
  ( BodyBytes (..), Record (..), interpretBody, prepareChatStream, prepareVersion, requestDestination
  , requestIdentity, requestMethod, requestPath, singleRequest, singleResponse
  , streamRequest, streamResponse
  )
import System.Exit (die)

main :: IO ()
main = do
  (version, chat) <- either die pure demo
  print version
  print chat

demo :: Either String (ServerVersion, Text)
demo = do
  model <- maybe (Left "Expected a nonempty model name") Right (mkModel "fixture")
  limit <- maybe (Left "Expected a positive frame limit") Right (positiveByteCount 128)
  let input = chatInput model [userMessage "Say hello"] defaultChatOptions
      chat = prepareChatStream ConfiguredServer input
      (chatHead, chatBody) = streamRequest chat
      (versionHead, versionBody) = singleRequest prepareVersion
      receivedStatus = 200
  expect "Chat request" ("POST", "/api/chat", ConfiguredServer, ConfiguredByExecutor)
    (requestMethod chatHead, requestPath chatHead, requestDestination chatHead, requestIdentity chatHead)
  expect "Chat body"
    (JSONBytes ("{\"model\":\"fixture\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello\"}],"
      <> "\"stream\":true}")) chatBody
  expect "Version request" ("GET", "/api/version", NoBody)
    (requestMethod versionHead, requestPath versionHead, versionBody)

  decode <- checked "Chat HTTP status" (streamResponse chat receivedStatus)
  let fresh = startFraming limit
      -- This fixture supplies one chunk and then EOF. Continue with the
      -- remainder only when the preceding record allows it.
      readChat content chunk = do
        step <- checked "Chat framing" (frameNext fresh chunk)
        case step of
          Frame raw rest -> readRecord content raw (\next -> readChat next rest)
          NeedInput pending -> case finishFraming pending of
            Nothing -> Left "Premature EOF"
            Just raw -> readRecord content raw (const (Left "Premature EOF"))
      readRecord content raw continue
        | BS.all (\byte -> byte == 32 || byte == 9 || byte == 10 || byte == 13) raw =
            continue content
        | otherwise = do
            record <- checked "Chat response" (decode raw)
            case record of
              Progress part -> continue (content <> chatContent part)
              -- Append the final delta exactly once. The remaining bytes
              -- can contain an invalid or oversized next record.
              Terminal final ->
                Right (content <> chatContent (finalMessage final), evalCount (chatMetrics final))
      progress = "{\"message\":{\"role\":\"assistant\",\"content\":\"Hel\"},\"done\":false}"
      terminal = "{\"message\":{\"role\":\"assistant\",\"content\":\"lo!\"},\"done\":true,\"eval_count\":2}"
  (content, count) <- readChat "" (progress <> "\n\r\n" <> terminal <> "\n" <> BS.replicate 129 120)
  expect "Chat completion" ("Hello!", Just 2) (content, count)
  expect "Terminal record at EOF" (Right ("Hello!", Just 2)) (readChat "" (progress <> "\n" <> terminal))
  expect "Progress record followed by EOF" (Left "Premature EOF") (readChat "" (progress <> "\n"))

  rule <- checked "Version HTTP status" (singleResponse prepareVersion receivedStatus)
  version <- replyValue <$> checked "Version response" (interpretBody rule versionFixture)
  expect "Version result" (ServerVersion "0.1.2") version
  pure (version, content)

versionFixture :: ByteString
versionFixture = "{\"version\":\"0.1.2\"}"

checked :: Show e => String -> Either e a -> Either String a
checked label result = case result of
  Left problem -> Left (label ++ ": " ++ show problem)
  Right value -> Right value

expect :: (Eq a, Show a) => String -> a -> a -> Either String ()
expect label expected actual
  | expected == actual = Right ()
  | otherwise = Left (label ++ ": expected " ++ show expected ++ ", got " ++ show actual)
