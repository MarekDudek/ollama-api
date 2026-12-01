{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (bracket_)
import Control.Monad (forM_)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as Char8
import qualified Data.ByteString.Lazy as LBS
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text.Encoding as Text (decodeUtf8, encodeUtf8)
import DiscoveryChecks (discoveryChecks)
import GHC.Conc (disableAllocationLimit, enableAllocationLimit, setAllocationCounter)
import Ollama.Native.Contracts
import Ollama.Native.Framing
import Ollama.Native.Operations
import Ollama.Reply (fixedMember)
import Test.Hspec

main :: IO ()
main = hspec $ do
  describe "prepared inference" $ do
    it "binds exact bytes, destination, status and single/stream mode for both endpoints" $ do
      model <- fixtureModel
      let chat = chatInput model [userMessage "Say hello"] defaultChatOptions
          generate = generateInput model "Say hello" "" defaultGenerateOptions
          chatSingle = prepareChat ConfiguredServer chat
          chatStream = prepareChatStream OllamaCloud chat
          generateSingle = prepareGenerate OllamaCloud generate
          generateStream = prepareGenerateStream ConfiguredServer generate
          chatPrefix = "{\"model\":\"fixture\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello\"}],\"stream\":"
          genPrefix = "{\"model\":\"fixture\",\"prompt\":\"Say hello\",\"system\":\"\",\"stream\":"
      checkJSON (singleRequest chatSingle) ConfiguredServer "/api/chat" (JSONBytes (chatPrefix <> "false}"))
      checkJSON (streamRequest chatStream) OllamaCloud "/api/chat" (JSONBytes (chatPrefix <> "true}"))
      checkJSON (singleRequest generateSingle) OllamaCloud "/api/generate" (JSONBytes (genPrefix <> "false}"))
      checkJSON (streamRequest generateStream) ConfiguredServer "/api/generate" (JSONBytes (genPrefix <> "true}"))

      (const () <$> singleResponse generateSingle 404) `shouldBe` Left (UnexpectedStatus 404)
      (const () <$> streamResponse chatStream 201) `shouldBe` Left (UnexpectedStatus 201)

      chatBody <- right (singleResponse chatSingle 200)
      completedChat <- right (interpretBody chatBody "{\"message\":{\"role\":\"assistant\",\"content\":\"Hello!\"},\"done\":true,\"eval_count\":2}")
      (chatContent (finalMessage completedChat), evalCount (chatMetrics completedChat)) `shouldBe` ("Hello!", Just 2)

      generateBody <- right (singleResponse generateSingle 200)
      completedGenerate <- right (interpretBody generateBody "{\"response\":\"Hello!\",\"done\":true,\"total_duration\":17}")
      (generateContent (finalOutput completedGenerate), totalDuration (generateMetrics completedGenerate))
        `shouldBe` ("Hello!", Just 17)

      decodeChatRecord <- right (streamResponse chatStream 200)
      case (decodeChatRecord "{\"message\":{\"role\":\"assistant\",\"content\":\"Hel\"},\"done\":false}",
            decodeChatRecord "{\"message\":{\"role\":\"assistant\",\"content\":\"lo!\"},\"done\":true,\"eval_count\":2}") of
        (Right (Progress part), Right (Terminal final)) -> do
          chatRole part `shouldBe` Assistant
          chatContent part <> chatContent (finalMessage final) `shouldBe` "Hello!"
          evalCount (chatMetrics final) `shouldBe` Just 2
        _ -> expectationFailure "expected chat progress and completion"

    it "encodes options, image inputs, thinking choices and ordered tool history" $ do
      model <- fixtureModel
      level <- just (nonEmptyText "high")
      name <- just (nonEmptyText "lookup")
      schema <- right (validateObject "{ \"type\":\"object\" }")
      params <- right (validateObject "{\"type\":\"object\",\"properties\":{}}")
      arguments <- right (validateObject "{\"z\":-0.0, \"a\":2}")
      let user = (userMessage "image") {messageImages = ["\NUL"]}
          assistant = Message Assistant "" (Just "reason") [] [ToolCall (Just "call-1") (Just 0) "lookup" arguments] Nothing
          tool = Message Tool "result" Nothing [] [] (Just (ToolResultRef (Just "lookup") (Just "call-1")))
          options = InferenceOptions (Just (ThinkAt level)) (Just (SchemaFormat schema)) (Just UnloadImmediately)
            (Just params) (Just (Logprobs (Just 2)))
          chat = chatInput model [user, assistant, tool] (ChatOptions options [ToolDefinition name (Just "Find") params])
      snd (streamRequest (prepareChatStream ConfiguredServer chat)) `shouldBe` JSONBytes
        ("{\"model\":\"fixture\",\"messages\":[{\"role\":\"user\",\"content\":\"image\",\"images\":[\"AA==\"]},"
          <> "{\"role\":\"assistant\",\"content\":\"\",\"thinking\":\"reason\",\"tool_calls\":[{\"id\":\"call-1\","
          <> "\"function\":{\"index\":0,\"name\":\"lookup\",\"arguments\":{\"z\":-0.0, \"a\":2}}}]},"
          <> "{\"role\":\"tool\",\"content\":\"result\",\"tool_name\":\"lookup\",\"tool_call_id\":\"call-1\"}],"
          <> "\"stream\":true,\"think\":\"high\",\"format\":{ \"type\":\"object\" },\"keep_alive\":0,"
          <> "\"options\":{\"type\":\"object\",\"properties\":{}},\"logprobs\":true,\"top_logprobs\":2,"
          <> "\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"lookup\",\"description\":\"Find\","
          <> "\"parameters\":{\"type\":\"object\",\"properties\":{}}}}]}")
      let generate thinking = prepareGenerate ConfiguredServer $ generateInput model "p" "unused" $
            GenerateOptions (defaultInferenceOptions {inferenceThinking = Just thinking})
              (Just "suffix") (Just True) ["\SOH"]
          genPrefix = "{\"model\":\"fixture\",\"prompt\":\"p\",\"suffix\":\"suffix\",\"images\":[\"AQ==\"],\"think\":"
          genSuffix = ",\"stream\":false,\"raw\":true}"
      snd (singleRequest (generate UseModelDefault)) `shouldBe` JSONBytes (genPrefix <> "null" <> genSuffix)
      snd (singleRequest (generate (ThinkEnabled False))) `shouldBe` JSONBytes (genPrefix <> "false" <> genSuffix)
      nonEmptyText "" `shouldBe` Nothing

    it "preserves terminal tool calls, arguments, thinking, logprobs and metrics" $ do
      model <- fixtureModel
      let defaulted = defaultInferenceOptions {inferenceLogprobs = Just (Logprobs (Just 1))}
          input = chatInput model [] (ChatOptions defaulted [])
          response = "{\"message\":{\"role\":\"assistant\",\"content\":\"end\",\"thinking\":\"why\","
            <> "\"tool_calls\":[{\"id\":\"call-1\",\"function\":{\"index\":4,\"name\":\"lookup\","
            <> "\"argu\\u006dents\":{ \"z\":-0.00E+01, \"a\":{\"n\":1} }}}]},\"done\":true,\"done_reason\":\"stop\","
            <> "\"prompt_eval_cached_count\":3,\"logprobs\":[{\"token\":\"end\",\"logprob\":-0.25,"
            <> "\"bytes\":[101,110,100],\"top_logprobs\":[{\"token\":\"else\",\"logprob\":-1}]}]}"
      decode <- right (streamResponse (prepareChatStream ConfiguredServer input) 200)
      event <- right (decode response)
      case event of
        Progress _ -> expectationFailure "expected terminal chat"
        Terminal final -> do
          let part = finalMessage final
          (chatContent part, chatThinking part) `shouldBe` ("end", Just "why")
          (doneReason (chatMetrics final), promptEvalCachedCount (chatMetrics final)) `shouldBe` (Just "stop", Just 3)
          chatLogprobs part `shouldBe` [Logprob (TokenProbability "end" (-0.25) (Just [101,110,100]))
            [TokenProbability "else" (-1) Nothing]]
          case chatToolCalls part of
            [call] -> do
              (toolCallId call, toolCallIndex call, toolCallName call) `shouldBe` (Just "call-1", Just 4, "lookup")
              let history = Message Assistant "" Nothing [] [call] Nothing
              snd (singleRequest (prepareChat ConfiguredServer (chatInput model [history] defaultChatOptions)))
                `shouldBe` JSONBytes
                  ("{\"model\":\"fixture\",\"messages\":[{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":["
                   <> "{\"id\":\"call-1\",\"function\":{\"index\":4,\"name\":\"lookup\","
                   <> "\"arguments\":{ \"z\":-0.00E+01, \"a\":{\"n\":1} }}}]}],\"stream\":false}")
            _ -> expectationFailure "expected one decoded call"

      let genInput = generateInput model "p" "" (defaultGenerateOptions {generateInferenceOptions = defaulted})
      genBody <- right (singleResponse (prepareGenerate ConfiguredServer genInput) 200)
      genFinal <- right (interpretBody genBody $ "{\"response\":\"\",\"thinking\":\"plan\",\"done\":true,"
        <> "\"tool_calls\":[{\"function\":{\"name\":\"lookup\",\"arguments\":{}}}],"
        <> "\"logprobs\":[{\"token\":\"token\",\"logprob\":0}]}")
      generateThinking (finalOutput genFinal) `shouldBe` Just "plan"
      map toolCallName (generateToolCalls (finalOutput genFinal)) `shouldBe` ["lookup"]
      map (tokenText . generatedToken) (generateLogprobs (finalOutput genFinal)) `shouldBe` ["token"]

    it "distinguishes incomplete, missing, malformed, mixed and provider failures" $ do
      model <- fixtureModel
      body <- right (singleResponse (prepareGenerate ConfiguredServer (generateInput model "p" "" defaultGenerateOptions)) 200)
      let decode = fmap (const ()) . interpretBody body
      decode "{\"response\":\"Hel\",\"done\":false}" `shouldBe` Left IncompleteSingle
      decode "" `shouldBe` Left MissingBody
      decode " \r\t" `shouldSatisfy` malformed
      decode "{\"error\":\"model stopped\",\"unknown_metadata\":1}" `shouldBe` Left (ProviderError "model stopped")
      mapM_ (\bytes -> decode bytes `shouldSatisfy` malformed)
        [ "{\"error\":\"bad\",\"eval_count\":1}", "{\"error\":\"bad\",\"done\":true}", "{\"error\":1}"
        , "{\"response\":\"ok\"}", "{\"response\":1,\"done\":true}", "{\"done\":true,\"done\":false}"
        , "{\"done\":true,\"tool_calls\":[{\"function\":{\"name\":\"f\",\"arguments\":[]}}]}"
        ]
      chatBody <- right (singleResponse (prepareChat ConfiguredServer (chatInput model [] defaultChatOptions)) 200)
      (chatContent . finalMessage <$> interpretBody chatBody "{\"done\":true}") `shouldBe` Right ""
      let optional = OptionalBody False (\bytes -> if bytes == "{}" then Right True else Left (MalformedResponse "fixture"))
      interpretBody optional "" `shouldBe` Right False
      interpretBody optional "{}" `shouldBe` Right True
      interpretBody optional " " `shouldSatisfy` malformed

  describe "prepared Generate contract" $ do
    it "orders request fields by convention and preserves either order of checked options" $ do
      model <- fixtureModel
      schema <- right (validateObject "{ \"type\":\"object\" }")
      forM_ ["{\"seed\":42,\"temperature\":0.8}", "{\"temperature\":0.8,\"seed\":42}"] $ \optionBytes -> do
        options <- right (validateObject (LBS.toStrict optionBytes))
        let inference = InferenceOptions (Just (ThinkEnabled False)) (Just (SchemaFormat schema))
              (Just (KeepAliveString "5m")) (Just options) (Just (Logprobs (Just 2)))
            input = generateInput model "p" "s" (GenerateOptions inference (Just "tail") (Just False) ["\NUL"])
            expected mode = JSONBytes $
              "{\"model\":\"fixture\",\"prompt\":\"p\",\"suffix\":\"tail\",\"images\":[\"AA==\"],\"system\":\"s\",\"think\":false"
              <> ",\"stream\":" <> mode <> ",\"raw\":false,\"format\":{ \"type\":\"object\" },\"keep_alive\":\"5m\""
              <> ",\"options\":" <> optionBytes <> ",\"logprobs\":true,\"top_logprobs\":2}"
        snd (singleRequest (prepareGenerate ConfiguredServer input)) `shouldBe` expected "false"
        snd (streamRequest (prepareGenerateStream ConfiguredServer input)) `shouldBe` expected "true"

    it "validates present metrics in single and streamed replies and projects them at completion" $ do
      model <- fixtureModel
      let input = generateInput model "p" "" defaultGenerateOptions
          timestamp = "2023-08-04T08:52:19.385406455-07:00"
          createdAtMember time = "\"created_at\":\"" <> Text.encodeUtf8 time <> "\""
          metrics = "\"model\":\"fixture\"," <> createdAtMember timestamp <> ",\"done_reason\":\"stop\","
            <> "\"total_duration\":17,\"load_duration\":0,\"prompt_eval_count\":8,\"prompt_eval_cached_count\":3,"
            <> "\"prompt_eval_duration\":10,\"eval_count\":2,\"eval_duration\":4"
      body <- right (singleResponse (prepareGenerate ConfiguredServer input) 200)
      stream <- right (streamResponse (prepareGenerateStream ConfiguredServer input) 200)
      let single = interpretBody body
          record done member = "{\"response\":\"text\",\"done\":" <> done <> "," <> member <> "}"
          terminal = "{" <> metrics <> ",\"done\":true,\"response\":\"end\"}"
          expected = Metrics (Just "fixture") (Just timestamp) (Just "stop") (Just 17) (Just 0)
            (Just 8) (Just 3) (Just 10) (Just 2) (Just 4)
          absent = Metrics Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing
      (generateMetrics <$> single terminal) `shouldBe` Right expected
      (generateMetrics <$> single "{\"response\":\"end\",\"done\":true}") `shouldBe` Right absent
      forM_ [ timestamp, "2024-01-01T01:01:01Z", "2024-01-01T01:01:01+23:59", "2024-01-01T01:01:01-07"
            , "20230804T155219Z", "20230804T085219-0700", "20230804T085219,385406455-0700"
            , "2024-01-01T24:00:00.0000000000000Z", "20240101T240000,0000000000000-0700"
            , "2016-12-31T23:59:60Z", "2016-12-31T16:59:60-07", "20170101T054460,5000000000001+0545"
            ] $ \time -> do
        let reply = record "true" (createdAtMember time)
        (inferenceCreatedAt . generateMetrics <$> single reply) `shouldBe` Right (Just time)
        case stream reply of
          Right (Terminal final) -> inferenceCreatedAt (generateMetrics final) `shouldBe` Just time
          _ -> expectationFailure "expected completion with a valid timestamp"
        case stream (record "false" (createdAtMember time)) of
          Right (Progress part) -> generateContent part `shouldBe` "text"
          _ -> expectationFailure "expected progress with a valid timestamp"
      case stream "{\"eval_count\":2,\"done\":false,\"response\":\"delta\"}" of
        Right (Progress part) -> generateContent part `shouldBe` "delta"
        _ -> expectationFailure "expected progress with valid metrics"
      forM_ [ "\"total_duration\" : -1", "\"load_duration\" : 1.5", "\"prompt_eval_count\" : \"2\""
            , "\"prompt_eval_cached_count\" : -1", "\"prompt_eval_duration\" : null", "\"eval_count\" : true"
            , "\"eval_duration\" : 9223372036854775808", "\"model\" : 3", createdAtMember "yesterday"
            , createdAtMember "2024-01-01T01:01:01+99:99", createdAtMember "2024-01-01T01:01:01-24:00"
            , createdAtMember "2024-01-01T01:01:01+00:60", createdAtMember "2024-01-01T01:01:01+24"
            , createdAtMember "20230804T085219-2400", createdAtMember "20230804T085219+0060"
            , createdAtMember "20230804T085219-24", createdAtMember "20230230T085219Z"
            , createdAtMember "2024-01-01T24:00:00.0000000000001Z"
            , createdAtMember "20240101T240000,0000000000001-0700"
            , createdAtMember "2024-01-01T01:01:60Z", createdAtMember "2024-01-01T12:34:60Z"
            , createdAtMember "2016-12-31T23:59:60-07", createdAtMember "20170101T054560+0545"
            , createdAtMember "2016-12-30T23:59:60Z"
            ] $ \member -> do
        (() <$ single (record "true" member)) `shouldSatisfy` malformed
        (() <$ stream (record "true" member)) `shouldSatisfy` malformed
        (() <$ stream (record "false" member)) `shouldSatisfy` malformed

    it "bounds allocations for long fractional seconds and preserves the wire timestamp" $ do
      model <- fixtureModel
      policy <- just (positiveByteCount (64 * 1024))
      let input = generateInput model "p" "" defaultGenerateOptions
          fraction = "2023-08-04T08:52:19." <> Char8.replicate 16000 '9'
          timestamp = fraction <> "-07:00"
          endOfDay = "20240101T240000," <> Char8.replicate 16000 '0'
          record done time = "{\"response\":\"text\",\"done\":" <> done <> ",\"created_at\":\"" <> time <> "\"}"
          completion = inferenceCreatedAt . generateMetrics
      body <- right (singleResponse (prepareGenerate ConfiguredServer input) 200)
      stream <- right (streamResponse (prepareGenerateStream ConfiguredServer input) 200)
      let drive = interpretStream policy stream generateContent
            (\final -> Completed (maybe "" id (completion final)) Nothing) False
          line done time = record done time <> "\n"
          framedMalformed result = case result of
            ([], Left (ProtocolFailure (MalformedResponse _))) -> True
            _ -> False
      -- A per-thread allocation budget catches quadratic parsing independently of CI speed.
      bracket_ (setAllocationCounter (64 * 1024 * 1024) >> enableAllocationLimit) disableAllocationLimit $ do
        forM_ [timestamp, endOfDay <> "-0700"] $ \valid -> do
          let expected = Text.decodeUtf8 valid
          (completion <$> interpretBody body (record "true" valid)) `shouldBe` Right (Just expected)
          drive [line "false" valid <> line "true" valid]
            `shouldBe` (["text"], Right (Completed expected Nothing))
        forM_ [fraction <> "x-07:00", fraction <> "+00:60", endOfDay <> "1-0700"] $ \invalid -> do
          (() <$ interpretBody body (record "true" invalid)) `shouldSatisfy` malformed
          drive [line "false" invalid] `shouldSatisfy` framedMalformed
          drive [line "true" invalid] `shouldSatisfy` framedMalformed

    it "rejects malformed requested logprobs without projecting unsolicited logprobs" $ do
      model <- fixtureModel
      let requested = defaultInferenceOptions {inferenceLogprobs = Just (Logprobs (Just 2))}
          input inference = generateInput model "p" "" (defaultGenerateOptions {generateInferenceOptions = inference})
          single inference = singleResponse (prepareGenerate ConfiguredServer (input inference)) 200
          stream inference = streamResponse (prepareGenerateStream ConfiguredServer (input inference)) 200
      requestedBody <- right (single requested)
      defaultBody <- right (single defaultInferenceOptions)
      requestedRecord <- right (stream requested)
      defaultRecord <- right (stream defaultInferenceOptions)
      let singleLogs body = fmap (generateLogprobs . finalOutput) . interpretBody body
          streamLogs record = fmap (\event -> case event of
            Progress part -> generateLogprobs part
            Terminal final -> generateLogprobs (finalOutput final)) . record
          terminal value = "{\"response\":\"end\",\"done\":true,\"logprobs\":" <> value <> "}"
          progress value = "{\"response\":\"\",\"done\":false,\"logprobs\":" <> value <> "}"
          valid = "[{\"token\":\"delta\",\"logprob\":-0.25,\"bytes\":[0,255],"
            <> "\"top_logprobs\":[{\"token\":\"other\",\"logprob\":-1}]},{\"token\":\"\",\"logprob\":0}]"
          logs = [Logprob (TokenProbability "delta" (-0.25) (Just [0,255])) [TokenProbability "other" (-1) Nothing]
                 , Logprob (TokenProbability "" 0 Nothing) []]
      singleLogs requestedBody (terminal valid) `shouldBe` Right logs
      streamLogs requestedRecord (progress valid) `shouldBe` Right logs
      streamLogs requestedRecord (terminal valid) `shouldBe` Right logs
      singleLogs requestedBody "{\"response\":\"\",\"done\":true}" `shouldBe` Right []
      streamLogs requestedRecord (terminal "[]") `shouldBe` Right []
      singleLogs defaultBody (terminal valid) `shouldBe` Right []
      forM_ [ "null", "{}", "[null]", "[{\"logprob\":-1}]", "[{\"token\":\"x\"}]"
            , "[{\"token\":\"x\",\"logprob\":\"-1\"}]", "[{\"token\":\"x\",\"logprob\":0.1}]"
            , "[{\"token\":\"x\",\"logprob\":-1e400}]", "[{\"token\":\"x\",\"logprob\":0,\"bytes\":[256]}]"
            , "[{\"token\":\"x\",\"logprob\":0,\"bytes\":null}]"
            , "[{\"token\":\"x\",\"logprob\":0,\"top_logprobs\":null}]"
            , "[{\"token\":\"x\",\"logprob\":0,\"top_logprobs\":[{\"token\":\"ok\",\"logprob\":0},{\"token\":\"bad\"}]}]"
            ] $ \value -> do
        singleLogs requestedBody (terminal value) `shouldSatisfy` malformed
        streamLogs requestedRecord (progress value) `shouldSatisfy` malformed
        singleLogs defaultBody (terminal value) `shouldBe` Right []
        streamLogs defaultRecord (progress value) `shouldBe` Right []
      singleLogs defaultBody (terminal "[{\"token\":\"x\",\"token\":\"y\",\"logprob\":0}]") `shouldSatisfy` malformed

    it "handles explicit empty terminal text and retains compatibility for omitted terminal text" $ do
      model <- fixtureModel
      let operation prompt inference = prepareGenerate ConfiguredServer $
            generateInput model prompt "" (defaultGenerateOptions {generateInferenceOptions = inference})
          completion final = (generateContent (finalOutput final), doneReason (generateMetrics final))
          load = operation "" defaultInferenceOptions
          unload = operation "" (defaultInferenceOptions {inferenceKeepAlive = Just UnloadImmediately})
          loadReply = "{\"done_reason\":\"load\",\"done\":true,\"response\":\"\"}"
      snd (singleRequest load) `shouldBe` JSONBytes
        "{\"model\":\"fixture\",\"prompt\":\"\",\"system\":\"\",\"stream\":false}"
      snd (singleRequest unload) `shouldBe` JSONBytes
        "{\"model\":\"fixture\",\"prompt\":\"\",\"system\":\"\",\"stream\":false,\"keep_alive\":0}"
      loadBody <- right (singleResponse load 200)
      unloadBody <- right (singleResponse unload 200)
      (completion <$> interpretBody loadBody loadReply) `shouldBe` Right ("", Just "load")
      (completion <$> interpretBody unloadBody "{\"response\":\"\",\"done\":true,\"done_reason\":\"unload\"}")
        `shouldBe` Right ("", Just "unload")
      (completion <$> interpretBody loadBody "{\"done\":true,\"done_reason\":\"load\"}") `shouldBe` Right ("", Just "load")
      let input = generateInput model "p" "" defaultGenerateOptions
      record <- right (streamResponse (prepareGenerateStream ConfiguredServer input) 200)
      forM_ ["{\"response\":\"\",\"done\":true}", "{\"done\":true}"] $ \bytes -> do
        event <- right (record bytes)
        case event of
          Terminal final -> completion final `shouldBe` ("", Nothing)
          Progress _ -> expectationFailure "expected terminal Generate record"
      forM_ ["{\"response\":null,\"done\":true}", "{\"done\":false}"] $ \bytes ->
        (() <$ record bytes) `shouldSatisfy` malformed
      (() <$ interpretBody loadBody "{\"response\":null,\"done\":true}") `shouldSatisfy` malformed

    it "accepts provider error context and rejects contradictory Generate fields" $ do
      model <- fixtureModel
      let input = generateInput model "p" "" defaultGenerateOptions
      body <- right (singleResponse (prepareGenerate ConfiguredServer input) 200)
      stream <- right (streamResponse (prepareGenerateStream ConfiguredServer input) 200)
      let single bytes = () <$ interpretBody body bytes
          record bytes = () <$ stream bytes
          errorReply = "{\"error\":\"model stopped\",\"model\":\"fixture\",\"created_at\":\"2023-08-04T15:52:19Z\",\"status\":500,\"trace_id\":\"trace\"}"
      forM_ [single, record] $ \decode -> do
        decode errorReply `shouldBe` Left (ProviderError "model stopped")
        forM_ ["\"done\":false", "\"done_reason\":\"stop\"", "\"response\":\"\"", "\"thinking\":\"plan\""
              , "\"context\":[]", "\"tool_calls\":[]", "\"eval_count\":0", "\"logprobs\":[]"] $ \member ->
          decode ("{\"error\":\"model stopped\"," <> member <> "}") `shouldSatisfy` malformed

    it "uses done to classify Generate records and preserves unknown terminal reasons" $ do
      model <- fixtureModel
      let input = generateInput model "p" "" defaultGenerateOptions
          progress = "{\"done_reason\":\"future\",\"done\":false,\"response\":\"delta\"}"
          terminal = "{\"response\":\"\",\"done\":true,\"done_reason\":\"future\"}"
      body <- right (singleResponse (prepareGenerate ConfiguredServer input) 200)
      stream <- right (streamResponse (prepareGenerateStream ConfiguredServer input) 200)
      (() <$ interpretBody body progress) `shouldBe` Left IncompleteSingle
      (doneReason . generateMetrics <$> interpretBody body terminal) `shouldBe` Right (Just "future")
      case (stream progress, stream terminal) of
        (Right (Progress part), Right (Terminal final)) -> do
          generateContent part `shouldBe` "delta"
          doneReason (generateMetrics final) `shouldBe` Just "future"
        _ -> expectationFailure "expected progress and terminal Generate records"
      (() <$ stream "{\"response\":\"delta\",\"done\":false,\"done_reason\":1}") `shouldSatisfy` malformed
      (() <$ stream "{\"response\":\"delta\",\"done\":false,\"done_reason\":null}") `shouldSatisfy` malformed

  describe "bounded framing and offline interpretation" $ do
    it "handles exact limits, CRLF, empty records and split tails" $ do
      positiveByteCount 0 `shouldBe` Nothing
      positiveByteCount (-1) `shouldBe` Nothing
      policy <- just (positiveByteCount 4)
      let start = startFraming policy
      finishFraming start `shouldBe` Nothing
      frameNext start "\nrest" `shouldBe` Right (Frame "" "rest")
      partial <- needInput (frameNext start "ab")
      frameNext partial "" `shouldBe` Right (NeedInput partial)
      frameNext partial "c\r\ninvalid trailing data" `shouldBe` Right (Frame "abc\r" "invalid trailing data")
      exact <- needInput (frameNext partial "cd")
      finishFraming exact `shouldBe` Just "abcd"
      frameNext exact "\n" `shouldBe` Right (Frame "abcd" "")
      frameNext exact "e\n" `shouldBe` Left (RecordTooLarge 4)
      frameNext start "abcde\n" `shouldBe` Left (RecordTooLarge 4)

    it "applies protocol completion, EOF and caller stop before buffering trailing records" $ do
      model <- fixtureModel
      policy <- just (positiveByteCount 96)
      let progress = "{\"response\":\"Hel\",\"done\":false}\n"
          terminal = "{\"response\":\"lo!\",\"done\":true,\"total_duration\":17}"
          completed = (["Hel"], Right (Completed "lo!" (Just 17)))
          input = generateInput model "Say hello" "" defaultGenerateOptions
      decode <- right (streamResponse (prepareGenerateStream ConfiguredServer input) 200)
      let drive = interpretStream policy decode generateContent
            (\final -> Completed (generateContent (finalOutput final)) (totalDuration (generateMetrics final)))
      drive False [progress <> terminal <> "\n" <> Char8.replicate 200 'x', error "read after terminal"]
        `shouldBe` completed
      drive False [" \r\n" <> progress <> "{\"response\":\"l", "o!\",\"done\":true,\"total_duration\":17}"]
        `shouldBe` completed
      drive True [progress <> Char8.replicate 200 'x', error "read after stop"]
        `shouldBe` (["Hel"], Right CallerStopped)
      drive False [progress <> "{\"error\":\"model stopped\"}\n", error "read after error"]
        `shouldBe` (["Hel"], Left (ProtocolFailure (ProviderError "model stopped")))
      drive False [progress] `shouldBe` (["Hel"], Left PrematureEOF)
      drive False [BS.init progress] `shouldBe` (["Hel"], Left PrematureEOF)
      drive False [progress <> " \t"] `shouldBe` (["Hel"], Left PrematureEOF)
      drive False [progress <> "{"] `shouldSatisfy` \result -> case result of
        (["Hel"], Left (ProtocolFailure (MalformedResponse _))) -> True
        _ -> False
      drive False [progress <> Char8.replicate 97 'x'] `shouldBe` (["Hel"], Left (FramingFailure (RecordTooLarge 96)))

  describe "prepared embeddings" $ do
    it "binds count to exact text bytes, keeps blank batch slots and retains the exact reply" $ do
      model <- fixtureModel
      hello <- just (nonEmptyText "hello")
      scalar <- right (embedInput model (TextInput (TextOne hello)) defaultEmbedOptions >>= prepareEmbed (PortableEmbed OllamaCloud))
      checkJSON (singleRequest scalar) OllamaCloud "/api/embed" (JSONBytes "{\"model\":\"fixture\",\"input\":\"hello\"}")
      batch <- right (embedInput model (TextInput (TextBatch ("hello" :| [""])))
        (defaultEmbedOptions {embedTruncate = Just False, embedDimensions = Just 1}) >>= prepareEmbed (PortableEmbed ConfiguredServer))
      checkJSON (singleRequest batch) ConfiguredServer "/api/embed"
        (JSONBytes "{\"model\":\"fixture\",\"input\":[\"hello\",\"\"],\"truncate\":false,\"dimensions\":1}")
      scalarBody <- right (singleResponse scalar 200)
      batchBody <- right (singleResponse batch 200)
      let raw = " { \"embeddings\": [[0.25],[-0.5]], \"total_duration\":17, \"future\":true }\r\n"
          one = "{\"embeddings\":[[0.25,-0.5]]}"
      oneReply <- right (interpretBody scalarBody one)
      vectorWidth (replyValue oneReply) `shouldBe` Just 2
      reply <- right (interpretBody batchBody raw)
      vectors (replyValue reply) `shouldBe` [[0.25],[-0.5]]
      embeddingTotalDuration (embeddingMetrics (replyValue reply)) `shouldBe` Just 17
      replyBytes reply `shouldBe` raw
      interpretBody scalarBody raw `shouldBe` Left (EmbeddingCardinality 1 2)
      interpretBody batchBody one `shouldBe` Left (EmbeddingCardinality 2 1)
      interpretBody batchBody "{\"embeddings\":[[]]}" `shouldBe` Left (EmbeddingCardinality 2 1)
      interpretBody batchBody "{\"embeddings\":[[1],[]]}" `shouldBe` Left (EmptyEmbeddingVector 1)
      interpretBody batchBody "{\"embeddings\":[[1],[2,3]]}" `shouldBe` Left (InconsistentEmbeddingWidth 1 1 2)
      interpretBody batchBody "{\"embeddings\":[[1],\"x\"]}" `shouldSatisfy` malformed
      interpretBody batchBody "{\"error\":\"runner failed\"}" `shouldBe` Left (ProviderError "runner failed")
      interpretBody batchBody "{\"error\":\"runner failed\",\"embeddings\":[]}" `shouldSatisfy` malformed

    it "permits media and an explicit zero-item batch only under the pinned local profile" $ do
      model <- fixtureModel
      let local = LocalEmbedExtensions
          portable = PortableEmbed ConfiguredServer
          request input = embedInput model input defaultEmbedOptions
      (const () <$> mediaItem (Just "") (Just "") Nothing) `shouldBe` Left EmptyMediaItem
      item <- right (mediaItem (Just "q") (Just "\NUL") (Just "\SOH"))
      mixed <- right (request (MediaBatch (EmbedText "q" :| [EmbedMedia item])))
      (const () <$> prepareEmbed portable mixed) `shouldBe` Left (UnsupportedEmbedInput portable)
      prepared <- right (prepareEmbed local mixed)
      checkJSON (singleRequest prepared) ConfiguredServer "/api/embed"
        (JSONBytes "{\"model\":\"fixture\",\"input\":[\"q\",{\"text\":\"q\",\"image\":\"AA==\",\"audio\":\"AQ==\"}]}")
      mixedBody <- right (singleResponse prepared 200)
      fmap (vectors . replyValue) (interpretBody mixedBody "{\"embeddings\":[[0.25],[-0.5]]}") `shouldBe` Right [[0.25],[-0.5]]
      singleMedia <- right (request (MediaOne item) >>= prepareEmbed local)
      snd (singleRequest singleMedia) `shouldBe` JSONBytes
        "{\"model\":\"fixture\",\"input\":{\"text\":\"q\",\"image\":\"AA==\",\"audio\":\"AQ==\"}}"
      zero <- right (request EmptyBatch)
      (const () <$> prepareEmbed (PortableEmbed OllamaCloud) zero) `shouldBe` Left (UnsupportedEmbedInput (PortableEmbed OllamaCloud))
      empty <- right (prepareEmbed local zero)
      snd (singleRequest empty) `shouldBe` JSONBytes "{\"model\":\"fixture\",\"input\":[]}"
      emptyBody <- right (singleResponse empty 200)
      emptyReply <- right (interpretBody emptyBody "{\"model\":\"fixture\",\"embeddings\":[]}")
      (vectors (replyValue emptyReply), vectorWidth (replyValue emptyReply)) `shouldBe` ([], Nothing)
      interpretBody emptyBody "{\"embeddings\":[[]]}" `shouldBe` Left (EmbeddingCardinality 0 1)
      (const () <$> embedInput model EmptyBatch (defaultEmbedOptions {embedDimensions = Just 0}))
        `shouldBe` Left (NonPositiveDimensions 0)

  describe "prepared legacy embeddings" $ do
    it "encodes exactly one explicit prompt with the pinned field order and omission rules" $ do
      model <- fixtureModel
      options <- right (validateObject "{ \"temperature\":0.0, \"seed\":3 }")
      emptyOptions <- right (validateObject "{}")
      let request = LegacyEmbeddingsRequest model (Just "variant") "" Nothing Nothing
          plain = request {legacyEmbeddingsRunner = Nothing}
          check input = checkJSON (singleRequest (prepareLegacyEmbeddings input))
            ConfiguredServer "/api/embeddings" . JSONBytes
      check plain "{\"model\":\"fixture\",\"prompt\":\"\",\"options\":null}"
      check (plain {legacyEmbeddingsRunner = Just "", legacyEmbeddingsOptions = Just emptyOptions})
        "{\"model\":\"fixture\",\"prompt\":\"\",\"options\":{}}"
      check (request {legacyEmbeddingsPrompt = "a\nb", legacyEmbeddingsKeepAlive = Just (KeepAliveString "5m"),
                      legacyEmbeddingsOptions = Just options})
        ("{\"model\":\"fixture\",\"runner\":\"variant\",\"prompt\":\"a\\nb\",\"keep_alive\":\"5m\","
          <> "\"options\":{ \"temperature\":0.0, \"seed\":3 }}")
      check (plain {legacyEmbeddingsKeepAlive = Just UnloadImmediately})
        "{\"model\":\"fixture\",\"prompt\":\"\",\"keep_alive\":0,\"options\":null}"
      check (plain {legacyEmbeddingsKeepAlive = Just KeepIndefinitely})
        "{\"model\":\"fixture\",\"prompt\":\"\",\"keep_alive\":-1,\"options\":null}"

    it "retains an ordered float64 vector and exact bytes, including the empty local reply" $ do
      model <- fixtureModel
      let prepare prompt = prepareLegacyEmbeddings (LegacyEmbeddingsRequest model Nothing prompt Nothing Nothing)
          raw = " { \"embedding\":[0.25,-0.5,16777217,1.7976931348623157e308,5e-324,1e-1000000], \"future\":true }\n"
      body <- right (singleResponse (prepare "sample") 200)
      reply <- right (interpretBody body raw)
      legacyEmbedding (replyValue reply) `shouldBe`
        [0.25, -0.5, 16777217, 1.7976931348623157e308, encodeFloat 1 (-1074), 0]
      replyBytes reply `shouldBe` raw
      loadBody <- right (singleResponse (prepare "") 200)
      (legacyEmbedding . replyValue <$> interpretBody loadBody "{\"embedding\":[]}") `shouldBe` Right []
      (legacyEmbedding . replyValue <$> interpretBody body "{\"embedding\":[]}") `shouldBe` Right []

    it "preserves the sign of float64 zeros and keeps the original response bytes" $ do
      model <- fixtureModel
      let prepared = prepareLegacyEmbeddings (LegacyEmbeddingsRequest model Nothing "sample" Nothing Nothing)
          raw = " { \"future\":{\"embedding\":[0]}, \"emb\\u0065dding\" : "
            <> "[ -0 , 0, -0.0, -0e20, -0E-3, -0.00E+01, -1e-1000000, 1 ] }\n"
      body <- right (singleResponse prepared 200)
      reply <- right (interpretBody body raw)
      let values = legacyEmbedding (replyValue reply)
      values `shouldBe` [0, 0, 0, 0, 0, 0, 0, 1]
      map isNegativeZero values `shouldBe` [True, False, True, True, True, True, True, False]
      replyBytes reply `shouldBe` raw

    it "requires a JSON body at status 200 and rejects invalid envelopes and components" $ do
      model <- fixtureModel
      let prepared = prepareLegacyEmbeddings (LegacyEmbeddingsRequest model Nothing "sample" Nothing Nothing)
      forM_ [201, 204, 400, 404, 500] $ \status ->
        (() <$ singleResponse prepared status) `shouldBe` Left (UnexpectedStatus status)
      body <- right (singleResponse prepared 200)
      interpretBody body "" `shouldBe` Left MissingBody
      interpretBody body "{\"error\":\"runner failed\"}" `shouldBe` Left (ProviderError "runner failed")
      forM_
        [ " ", "[]", "{}", "{\"embeddings\":[[1]]}", "{\"embedding\":null}", "{\"embedding\":1}"
        , "{\"embedding\":{}}", "{\"embedding\":[[1]]}", "{\"embedding\":[1,\"2\"]}", "{\"embedding\":[null]}"
        , "{\"embedding\":[true]}", "{\"embedding\":[NaN]}", "{\"embedding\":[Infinity]}"
        , "{\"embedding\":[1,1.7976931348623159e308]}", "{\"embedding\":[-1e1000000]}"
        , "{\"embedding\":[1e9223372036854775808]}", "{\"embedding\":[],\"emb\\u0065dding\":[]}"
        , "{\"embedding\":[],\"future\":{\"x\":1,\"x\":2}}", "{\"embedding\":[]}{}"
        , "{\"error\":null}", "{\"error\":\"runner failed\",\"embedding\":[]}"
        , "{\"embedding\":null,\"error\":\"runner failed\"}", "{\"error\":\"a\",\"error\":\"b\"}"
        ] $ \invalid -> interpretBody body invalid `shouldSatisfy` malformed

  describe "prepared blobs" $
    it "binds the canonical path, status and empty-body rule without an upload source" $ do
      digest <- right (parseBlobDigest "sha256:BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
      let headOp = prepareBlobHead digest
          upload = prepareBlobUpload digest
          (headRequest, body) = singleRequest headOp
          (uploadHead, uploadDigest) = uploadRequest upload
          path = "/api/blobs/sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
      (requestMethod headRequest, requestPath headRequest, requestQuery headRequest,
        requestDestination headRequest, requestContentType headRequest, body)
        `shouldBe` ("HEAD", path, "", ConfiguredServer, Nothing, NoBody)
      (requestMethod uploadHead, requestPath uploadHead, requestQuery uploadHead,
        requestDestination uploadHead, requestContentType uploadHead, uploadDigest)
        `shouldBe` ("POST", path, "", ConfiguredServer, Just "application/octet-stream", digest)
      present <- right (singleResponse headOp 200)
      absent <- right (singleResponse headOp 404)
      existing <- right (uploadResponse upload 200)
      created <- right (uploadResponse upload 201)
      interpretBody present "" `shouldBe` Right BlobPresent
      interpretBody absent "" `shouldBe` Right BlobAbsent
      interpretBody absent "{}" `shouldBe` Left UnexpectedBody
      interpretBody existing "" `shouldBe` Right BlobExisting
      interpretBody created "" `shouldBe` Right BlobCreated
      interpretBody created "{}" `shouldBe` Left UnexpectedBody
      interpretBody created " \r\n" `shouldBe` Left UnexpectedBody
      (const () <$> uploadResponse upload 404) `shouldBe` Left (UnexpectedStatus 404)

  describe "prepared server readiness" $ do
    forM_ [("/", prepareRootHead, "Ollama is running"),
           ("/api/version", prepareVersionHead, "{\"version\":\"0.40.19\"}"),
           ("/api/tags", prepareTagsHead, "{\"models\":[]}")]
      $ \(path, operation, getBody) -> it ("requires zero delivered bytes for HEAD " <> Char8.unpack path) $ do
        checkBodyless (singleRequest operation) "HEAD" ConfiguredServer ConfiguredByExecutor path ""
        checkOnly200 operation
        body <- right (singleResponse operation 200)
        case body of
          RequireEmpty () -> pure ()
          _ -> expectationFailure "expected RequireEmpty"
        interpretBody body "" `shouldBe` Right ()
        forM_ [getBody, "{\"error\":\"unavailable\"}", " \r\n"] $ \raw ->
          interpretBody body raw `shouldBe` Left UnexpectedBody

    it "requires the exact upstream plain text for GET /" $ do
      checkGet (singleRequest prepareRoot) ConfiguredServer ConfiguredByExecutor "/" ""
      checkOnly200 prepareRoot
      body <- right (singleResponse prepareRoot 200)
      interpretBody body "Ollama is running" `shouldBe` Right (ServerReadiness "Ollama is running")
      interpretBody body "" `shouldBe` Left MissingBody
      forM_ ["Ollama is running\n", "\"Ollama is running\"", "{\"error\":\"unavailable\"}", " ", "\xff"] $ \raw ->
        interpretBody body raw `shouldSatisfy` malformed

    it "requires typed cloud status and retains the original response bytes" $ do
      checkGet (singleRequest prepareStatus) ConfiguredServer ConfiguredByExecutor "/api/status" ""
      checkOnly200 prepareStatus
      body <- right (singleResponse prepareStatus 200)
      let raw = " { \"cloud\":{\"disabled\":true,\"source\":\"env\",\"extra\":1},\"extra\":true } "
      reply <- right (interpretBody body raw)
      replyBytes reply `shouldBe` raw
      let cloud = serverCloudStatus (replyValue reply)
      (cloudDisabled cloud, cloudSource cloud) `shouldBe` (True, "env")
      (fixedMember (replyFields reply) "cloud" >>= (\fields -> fixedMember fields "source"))
        `shouldSatisfy` (/= Nothing)
      fmap replyValue (interpretBody body "{\"cloud\":{\"disabled\":false,\"source\":\"\"}}")
        `shouldBe` Right (ServerStatus (CloudStatus False ""))
      interpretBody body "" `shouldBe` Left MissingBody
      interpretBody body "{\"error\":\"unavailable\",\"cloud\":null}"
        `shouldBe` Left (ProviderError "unavailable")
      forM_ [" ", "{", "[]", "{}", "{\"cloud\":null}", "{\"cloud\":[]}",
             "{\"cloud\":{\"source\":\"env\"}}", "{\"cloud\":{\"disabled\":true}}",
             "{\"cloud\":{\"disabled\":\"true\",\"source\":\"env\"}}",
             "{\"cloud\":{\"disabled\":false,\"source\":null}}",
             "{\"cloud\":{\"disabled\":true,\"disabled\":false,\"source\":\"env\"}}",
             "{\"error\":false,\"cloud\":{\"disabled\":false,\"source\":\"fixture\"}}"] $ \invalid ->
        interpretBody body invalid `shouldSatisfy` malformed

  describe "prepared model discovery" $ do
    it "binds bodyless GETs to the catalog, process and version results" $ do
      let localTags = prepareTags ConfiguredServer
          cloudTags = prepareTags OllamaCloud
      checkGet (singleRequest localTags) ConfiguredServer ConfiguredByExecutor "/api/tags" ""
      checkGet (singleRequest cloudTags) OllamaCloud PublicCloudCatalog "/api/tags" ""
      checkGet (singleRequest preparePS) ConfiguredServer ConfiguredByExecutor "/api/ps" ""
      checkGet (singleRequest prepareVersion) ConfiguredServer ConfiguredByExecutor "/api/version" ""
      checkOnly200 localTags
      checkOnly200 cloudTags
      checkOnly200 prepareVersion
      localTagsBody <- right (singleResponse localTags 200)
      tags <- right (singleResponse cloudTags 200)
      ps <- right (singleResponse preparePS 200)
      version <- right (singleResponse prepareVersion 200)
      let catalog = " { \"models\":[{\"name\":\"fixture\",\"remote_host\":\"https://example.com\"}]} "
      result <- right (interpretBody tags catalog)
      map availableName (replyValue result) `shouldBe` [Just "fixture"]
      replyBytes result `shouldBe` catalog
      interpretBody localTagsBody catalog `shouldBe` Right result
      forM_ [localTagsBody, tags] $ \tagsBody -> do
        interpretBody tagsBody "" `shouldBe` Left MissingBody
        interpretBody tagsBody "{}" `shouldSatisfy` malformed
      fmap (map runningContext . replyValue)
        (interpretBody ps "{\"models\":[{\"name\":\"fixture\",\"context_length\":2048}]}")
        `shouldBe` Right [Just 2048]
      fmap replyValue (interpretBody version "{\"version\":\"0.1.2\"}")
        `shouldBe` Right (ServerVersion "0.1.2")
      interpretBody version "" `shouldBe` Left MissingBody
      interpretBody version "{\"version\":1}" `shouldSatisfy` malformed

    it "selects a runner and reads the model description with manifest summaries" $ do
      model <- fixtureModel
      options <- right (validateObject "{ \"num_ctx\":-0.00E+02 }")
      let base = defaultShowInput model False
          selected = prepareShow (base {showSelection = SelectRunner "mlx", showVerbose = True,
            showSystemOverride = Just "override", showOptions = Just options})
      checkJSON (singleRequest (prepareShow base)) ConfiguredServer "/api/show"
        (JSONBytes "{\"model\":\"fixture\",\"verbose\":false}")
      checkJSON (singleRequest selected) ConfiguredServer "/api/show"
        (JSONBytes ("{\"model\":\"fixture\",\"verbose\":true,\"runner\":\"mlx\",\"system\":\"override\","
          <> "\"options\":{ \"num_ctx\":-0.00E+02 }}"))
      showBody <- right (singleResponse selected 200)
      let raw = "{\"modelfile\":\"FROM fixture\",\"system\":\"override\",\"remote_model\":\"original\","
            <> "\"remote_host\":\"https://example.com\",\"details\":{\"runner\":\"mlx\",\"context_length\":4096,"
            <> "\"embedding_length\":128},\"projector_info\":{\"width\":21},\"messages\":[{\"role\":\"user\","
            <> "\"content\":\"hello\"}],\"voices\":[\"voice\"],\"manifests\":[{\"runner\":\"mlx\","
            <> "\"digest\":\"sha256:fixture\",\"format\":\"safetensors\",\"selected\":true}],"
            <> "\"requires\":\"0.99\",\"model_info\":null,\"unexpected\":-0.0}"
      result <- right (interpretBody showBody raw)
      info <- case replyValue result of
        ShowModel description -> pure description
        other -> fail ("expected model description, got " <> show other)
      (showModelfile info, showSystem info, showRemoteModel info, showRemoteHost info)
        `shouldBe` (Just "FROM fixture", Just "override", Just "original", Just "https://example.com")
      (showDetailsRunner <$> showDetails info, showContextLength <$> showDetails info, showEmbeddingLength <$> showDetails info)
        `shouldBe` (Just (Just "mlx"), Just (Just 4096), Just (Just 128))
      (length <$> showMessages info, showVoices info, showRequires info)
        `shouldBe` (Just 1, Just ["voice"], Just "0.99")
      showManifests info `shouldBe`
        Just [ShowManifest (Just "sha256:fixture") (Just "mlx") (Just "safetensors") (Just True)]
      showProjectorInfo info `shouldSatisfy` (/= Nothing)
      showModelInfo info `shouldBe` Nothing
      replyBytes result `shouldBe` raw
      interpretBody showBody "{\"manifests\":[{\"selected\":\"yes\"}]}" `shouldSatisfy` malformed

    it "decodes full all-manifests child descriptions and their nested summaries" $ do
      model <- fixtureModel
      let operation = prepareShow ((defaultShowInput model False) {showSelection = AllManifests})
          raw = "{\"license\":\"combined license\",\"manifests\":[{\"runner\":\"mlx\","
            <> "\"modelfile\":\"FROM fixture\",\"model_info\":{\"general.architecture\":\"fixture\"},"
            <> "\"details\":{\"runner\":\"mlx\",\"context_length\":4096},\"capabilities\":[\"completion\"],"
            <> "\"manifests\":[{\"runner\":\"mlx\",\"selected\":true},{\"runner\":\"ggml\"}]},"
            <> "{\"runner\":\"ggml\",\"modelfile\":\"FROM other\",\"model_info\":null}]}"
      checkJSON (singleRequest operation) ConfiguredServer "/api/show"
        (JSONBytes "{\"model\":\"fixture\",\"verbose\":false,\"all_manifests\":true}")
      showBody <- right (singleResponse operation 200)
      result <- right (interpretBody showBody raw)
      case replyValue result of
        ShowAllManifests (ShowManifestsResult license [first, second]) -> do
          license `shouldBe` Just "combined license"
          map showChildRunner [first, second] `shouldBe` [Just "mlx", Just "ggml"]
          map (showModelfile . showChildDescription) [first, second]
            `shouldBe` [Just "FROM fixture", Just "FROM other"]
          let description = showChildDescription first
          showModelInfo description `shouldSatisfy` maybe False (not . null)
          showModelInfo (showChildDescription second) `shouldBe` Nothing
          (showDetails description >>= showContextLength) `shouldBe` Just 4096
          (showDetails description >>= showDetailsRunner) `shouldBe` Just "mlx"
          showCapabilities description `shouldBe` Just ["completion"]
          showManifests description `shouldBe` Just
            [ShowManifest Nothing (Just "mlx") Nothing (Just True), ShowManifest Nothing (Just "ggml") Nothing Nothing]
        other -> expectationFailure ("expected two manifest descriptions, got " <> show other)
      replyBytes result `shouldBe` raw
      let childFields = fixedMember (replyFields result) "manifests"
      (childFields >>= (`fixedMember` "modelfile")) `shouldSatisfy` (/= Nothing)
      (childFields >>= (`fixedMember` "manifests") >>= (`fixedMember` "selected")) `shouldSatisfy` (/= Nothing)
      fmap replyValue (interpretBody showBody "{\"manifests\":[]}")
        `shouldBe` Right (ShowAllManifests (ShowManifestsResult Nothing []))
      interpretBody showBody "{\"model_info\":{}}" `shouldSatisfy` malformed
      interpretBody showBody "{\"manifests\":[{\"details\":{\"context_length\":-1}}]}" `shouldSatisfy` malformed
      interpretBody showBody "{\"error\":\"denied\",\"manifests\":null}" `shouldBe` Left (ProviderError "denied")

    it "keeps the ordinary response for proxied cloud references" $ do
      forM_ [ "fixture:cloud", "fixture:8b-cloud", " fixture: CLOUD "
            , "fixture:cloud\x0085", "fixture:cloud\x2028", "fixture:cloud\x2029"
            ] $ \reference -> do
        model <- just (mkModel reference)
        let operation = prepareShow ((defaultShowInput model False) {showSelection = AllManifests})
        checkJSON (singleRequest operation) ConfiguredServer "/api/show" $ JSONBytes
          ("{\"model\":\"" <> LBS.fromStrict (Text.encodeUtf8 reference)
            <> "\",\"verbose\":false,\"all_manifests\":true}")
        showBody <- right (singleResponse operation 200)
        result <- right (interpretBody showBody "{\"modelfile\":\"FROM fixture\",\"model_info\":{}}")
        case replyValue result of
          ShowModel description -> showModelfile description `shouldBe` Just "FROM fixture"
          other -> expectationFailure ("expected cloud model description, got " <> show other)

  describe "opt-in prepared model discovery" $
    mapM_ (uncurry it) discoveryChecks

  describe "prepared lifecycle" $ do
    it "writes matching stream bits and keeps checked creation fragments" $ do
      model <- fixtureModel
      runner <- just (nonEmptyText "mlx")
      config <- right (parseCreateConfig "{\"parameters\":{ \"temperature\":-0.00e+2 },\"quantize\":\"q4\"}")
      parseCreateConfig "{\"adapters\":{}}" `shouldSatisfy` either (const True) (const False)
      let pull = PullInput model (Just runner) False
          push = PushInput model True
          createSuffix = ",\"parameters\":{ \"temperature\":-0.00e+2 },\"quantize\":\"q4\"}"
          progress = "{\"status\":\"successfully downloading\",\"digest\":\"sha256:wire\",\"total\":3,\"completed\":2,\"done\":true}"
          success = " { \"status\":\"success\" } "
      forM_
        [ ("/api/create", "{\"model\":\"fixture\",\"stream\":", createSuffix,
            prepareCreate model config, prepareCreateStream model config)
        , ("/api/pull", "{\"model\":\"fixture\",\"runner\":\"mlx\",\"stream\":", "}", preparePull pull, preparePullStream pull)
        , ("/api/push", "{\"insecure\":true,\"model\":\"fixture\",\"stream\":", "}", preparePush push, preparePushStream push)
        ] $ \(path, prefix, suffix, single, stream) -> do
          checkJSON (singleRequest single) ConfiguredServer path (JSONBytes (prefix <> "false" <> suffix))
          checkJSON (streamRequest stream) ConfiguredServer path (JSONBytes (prefix <> "true" <> suffix))
          (const () <$> streamResponse stream 201) `shouldBe` Left (UnexpectedStatus 201)
          body <- right (singleResponse single 200)
          interpretBody body progress `shouldBe` Left IncompleteSingle
          interpretBody body "{\"status\":\"Success\"}" `shouldBe` Left IncompleteSingle
          fmap replyBytes (interpretBody body success) `shouldBe` Right success
          interpretBody body "{\"error\":\"denied\"}" `shouldBe` Left (ProviderError "denied")
          interpretBody body "{\"status\":\"success\",\"total\":-1}" `shouldSatisfy` malformed
          decode <- right (streamResponse stream 200)
          case decode progress of
            Right (Progress reply) -> do
              let details = replyValue reply
              (progressDigest details, progressTotal details, progressCompleted details)
                `shouldBe` (Just "sha256:wire", Just 3, Just 2)
            other -> expectationFailure ("expected progress, got " <> show other)
          case decode success of
            Right (Terminal reply) -> replyBytes reply `shouldBe` success
            other -> expectationFailure ("expected terminal, got " <> show other)

    it "stops pull framing on the first terminal record or caller stop" $ do
      model <- fixtureModel
      policy <- just (positiveByteCount 64)
      decode <- right (streamResponse (preparePullStream (PullInput model Nothing False)) 200)
      let progress = "{\"status\":\"pulling\"}\n"
          terminal = "{\"status\":\"success\"}\n"
          oversized = Char8.replicate 80 'x'
          status = progressStatus . replyValue
          drive = interpretStream policy decode status (\final -> Completed (status final) Nothing)
      forM_ ["{\n", oversized] $ \trailing ->
        drive False [progress <> terminal <> trailing, error "read after terminal"]
          `shouldBe` (["pulling"], Right (Completed "success" Nothing))
      drive True [progress <> oversized, error "read after stop"] `shouldBe` (["pulling"], Right CallerStopped)
      drive False [progress, "{\"error\":\"interrupted\"}"] `shouldBe`
        (["pulling"], Left (ProtocolFailure (ProviderError "interrupted")))
      drive False [progress] `shouldBe` (["pulling"], Left PrematureEOF)
      drive False [progress <> "{\n"] `shouldSatisfy` \result -> case result of
        (["pulling"], Left (ProtocolFailure (MalformedResponse _))) -> True
        _ -> False

    it "preserves copy warnings and distinguishes copy's optional body from delete's empty body" $ do
      model <- fixtureModel
      target <- just (mkModel "target")
      delete <- prepareDelete <$> just (mkDeleteRequest "fixture")
      let copy = prepareCopy (CopyRequest model target)
          (request, bytes) = singleRequest delete
      checkJSON (singleRequest copy) ConfiguredServer "/api/copy"
        (JSONBytes "{\"destination\":\"target\",\"source\":\"fixture\"}")
      (requestMethod request, requestPath request, requestQuery request, requestDestination request,
        requestContentType request, bytes)
        `shouldBe` ("DELETE", "/api/delete", "", ConfiguredServer, Just "application/json", JSONBytes "{\"model\":\"fixture\"}")
      copied <- right (singleResponse copy 200)
      deleted <- right (singleResponse delete 200)
      interpretBody copied "" `shouldBe` Right Nothing
      fmap (fmap replyValue) (interpretBody copied "{\"status\":\"copied with a warning\"}")
        `shouldBe` Right (Just (CopyStatus "copied with a warning"))
      interpretBody copied " " `shouldSatisfy` malformed
      (const () <$> singleResponse delete 204) `shouldBe` Left (UnexpectedStatus 204)
      interpretBody deleted "" `shouldBe` Right ()
      forM_ [" \r\n", "{}"] $ \raw -> interpretBody deleted raw `shouldBe` Left UnexpectedBody

  describe "prepared services" $ do
    it "binds the System One decoder to the sent names, alternatives and score scale" $ do
      model <- fixtureModel
      state <- just (mkState "fixture state")
      let choice = "{\"type\":\"choice\",\"instructions\":\"Pick\",\"criteria\":{\"b\":null,\"a\":null}}"
          score = "{\"type\":\"score\",\"instructions\":\"Rate\",\"criteria\":[\"low\",\"high\"]}"
          questionBytes = "{\"selection\":" <> choice <> ",\"rating\":" <> score <> "}"
          request questions = mkSystemOneRequest model state questions [] Nothing
          raw = "{\"model\":\"fixture\",\"answers\":{\"selection\":{\"type\":\"choice\",\"choice\":\"a\","
            <> "\"probabilities\":{\"a\":0.75,\"b\":0.25},\"confidence\":0.5},\"rating\":{\"type\":\"score\","
            <> "\"score\":0.25,\"legend\":{\"0\":\"low\",\"1\":\"high\"},\"probabilities\":{\"0\":0.75,\"1\":0.25},"
            <> "\"confidence\":0.5}},\"usage\":{\"input_tokens\":10,\"output_tokens\":1}}"
      questions <- right (parseQuestions questionBytes)
      let local = prepareSystemOne ConfiguredServer (request questions)
          cloud = prepareSystemOne OllamaCloud (request questions)
          expected = JSONBytes ("{\"model\":\"fixture\",\"state\":\"fixture state\",\"questions\":"
            <> LBS.fromStrict questionBytes <> "}")
      checkJSON (singleRequest local) ConfiguredServer "/v1/systemone" expected
      checkJSON (singleRequest cloud) OllamaCloud "/v1/systemone" expected
      requestIdentity (fst (singleRequest cloud)) `shouldBe` DirectCloudBearer
      body <- right (singleResponse local 200)
      response <- right (interpretBody body raw)
      map fst (systemOneAnswers response) `shouldBe` ["rating", "selection"]
      forM_
        [ "{\"different\":" <> choice <> ",\"rating\":" <> score <> "}"
        , "{\"selection\":{\"type\":\"choice\",\"instructions\":\"Pick\",\"criteria\":{\"c\":null,\"a\":null}},\"rating\":" <> score <> "}"
        , "{\"selection\":" <> choice <> ",\"rating\":{\"type\":\"score\",\"instructions\":\"Rate\",\"criteria\":[\"low\",\"mid\",\"high\"]}}"
        ] $ \different -> do
          other <- right (parseQuestions different)
          otherBody <- right (singleResponse (prepareSystemOne OllamaCloud (request other)) 200)
          interpretBody otherBody raw `shouldSatisfy` malformed
      interpretBody body "{\"error\":\"unavailable\"}" `shouldBe` Left (ProviderError "unavailable")

    it "keeps usage's ordered query, account identity and requested bucket checks together" $ do
      let query = UsageQuery Days7 Team True
          local = prepareUsage ConfiguredServer query
          cloud = prepareUsage OllamaCloud query
          encoded = "range=7d&scope=team&group_by=model"
          prefix = "{\"range\":\"7d\",\"scope\":\"team\",\"granularity\":\"day\",\"group_by\":\"model\","
            <> "\"from\":\"2026-01-01T00:00:00Z\",\"until\":\"2026-01-08T12:00:00Z\","
            <> "\"totals\":{\"request_count\":0},\"buckets\":["
          days = map usageBucketFixture [1 .. 8]
          document buckets = prefix <> Char8.intercalate "," buckets <> "]}"
      checkGet (singleRequest local) ConfiguredServer SignedInServerAccount "/api/usage" encoded
      checkGet (singleRequest cloud) OllamaCloud DirectCloudBearer "/api/usage" encoded
      requestPath (fst (singleRequest local)) <> "?" <> requestQuery (fst (singleRequest local))
        `shouldBe` "/api/usage?range=7d&scope=team&group_by=model"
      body <- right (singleResponse local 200)
      let raw = document days
      reply <- right (interpretBody body raw)
      let usage = replyValue reply
      (usageRange usage, usageScope usage, usageGroupBy usage, length (usageBuckets usage))
        `shouldBe` (Days7, Team, Just "model", 8)
      replyBytes reply `shouldBe` raw
      forM_ [UsageQuery Days30 Team True, UsageQuery Days7 Self True, UsageQuery Days7 Team False] $ \other -> do
        mismatched <- right (singleResponse (prepareUsage OllamaCloud other) 200)
        interpretBody mismatched raw `shouldSatisfy` malformed
      interpretBody body (document (usageBucketFixture 2 : drop 1 days)) `shouldSatisfy` malformed
      interpretBody body (document (take 7 days)) `shouldSatisfy` malformed

    it "binds balance and both hosted web requests to their metadata and result types" $ do
      search <- prepareWebSearch <$> right (mkSearchRequest "fixture" (Just 2))
      fetch <- prepareWebFetch <$> right (mkFetchRequest "https://example.com/hello")
      let localBalance = prepareBalance ConfiguredServer
          cloudBalance = prepareBalance OllamaCloud
      checkGet (singleRequest localBalance) ConfiguredServer SignedInServerAccount "/api/balance" ""
      checkGet (singleRequest cloudBalance) OllamaCloud DirectCloudBearer "/api/balance" ""
      checkJSON (singleRequest search) OllamaCloud "/api/web_search" (JSONBytes "{\"max_results\":2,\"query\":\"fixture\"}")
      checkJSON (singleRequest fetch) OllamaCloud "/api/web_fetch" (JSONBytes "{\"url\":\"https://example.com/hello\"}")
      requestIdentity (fst (singleRequest search)) `shouldBe` DirectCloudBearer
      requestIdentity (fst (singleRequest fetch)) `shouldBe` DirectCloudBearer
      balanceBody <- right (singleResponse cloudBalance 200)
      searchBody <- right (singleResponse search 200)
      fetchBody <- right (singleResponse fetch 200)
      fmap replyValue (interpretBody balanceBody "{\"purchased\":{\"balance_usd\":2.50}}")
        `shouldBe` Right (Balance IncludedUnavailable (Just 2.5))
      fmap replyValue (interpretBody searchBody "{\"results\":[{\"title\":\"hit\"}]}")
        `shouldBe` Right [SearchResult (Just "hit") Nothing Nothing]
      fmap replyValue (interpretBody fetchBody "{\"title\":\"page\",\"links\":[]}")
        `shouldBe` Right (FetchResult (Just "page") Nothing (Just []))
      interpretBody fetchBody "{\"error\":\"denied\"}" `shouldBe` Left (ProviderError "denied")

  describe "configured-server account and experimental operations" $ do
    it "decodes the local whoami profile and redacts its failure envelopes" $ do
      checkBodyless (singleRequest prepareMe) "POST" ConfiguredServer SignedInServerAccount "/api/me" ""
      body <- right (singleResponse prepareMe 200)
      let fixtureId = "00000000-0000-0000-0000-000000000001"
          required = "{\"id\":\"" <> fixtureId <> "\",\"email\":\"fixture@example.test\",\"name\":\"fixture\""
          full = required <> ",\"bio\":\"A bio\",\"avatarurl\":\"https://example.test/avatar\","
            <> "\"firstname\":\"Test\",\"lastname\":\"Account\",\"plan\":\"pro\",\"future\":1}"
          basic = required <> ",\"plan\":\"free\"}"
      reply <- right (interpretBody body full)
      replyBytes reply `shouldBe` full
      replyValue reply `shouldBe` UserResponse (Text.decodeUtf8 fixtureId) "fixture@example.test" "fixture"
        (Just "A bio") (Just "https://example.test/avatar") (Just "Test") (Just "Account") "pro"
      fmap replyValue (interpretBody body basic) `shouldBe` Right
        (UserResponse (Text.decodeUtf8 fixtureId) "fixture@example.test" "fixture" Nothing Nothing Nothing Nothing "free")
      interpretBody body "" `shouldBe` Left MissingBody
      forM_ ["null", "{}", required <> "}", required <> ",\"plan\":\" \"}",
        required <> ",\"plan\":\"pro\",\"bio\":null}",
        "{\"id\":\"invalid\",\"email\":\"\",\"name\":\"fixture\",\"plan\":\"pro\"}"] $ \raw ->
        interpretBody body raw `shouldSatisfy` malformed
      checkLocalFailures prepareMe
        [ (401, "{\"error\":\"unauthorized\",\"signin_url\":\"https://example.test/connect?key=synthetic-secret\"}")
        , (500, "{\"error\":\"error getting authorization details\"}")
        , (503, "{\"error\":\"account unavailable\"}")
        ]

    it "prepares both session routes and requires JSON null for success" $ do
      alias <- right (prepareDisconnect "Ab0-_cdEF9")
      forM_ [("POST", "/api/signout", prepareSignout), ("DELETE", "/api/user/keys/Ab0-_cdEF9", alias)] $
        \(method, path, operation) -> do
          checkBodyless (singleRequest operation) method ConfiguredServer SignedInServerAccount path ""
          body <- right (singleResponse operation 200)
          interpretBody body " \r\nnull\t" `shouldBe` Right ()
          interpretBody body "" `shouldBe` Left MissingBody
          forM_ [" ", "{}", "[]", "true", "\"null\"", "null null", "{\"error\":null}"] $ \raw ->
            interpretBody body raw `shouldSatisfy` malformed
          checkLocalFailures operation
            [(401, "{\"error\":\"you are not currently signed in\"}"),
             (500, "{\"error\":\"there was an error signing out\"}")]
      forM_ ["", ".", "..", "a/b", "a\\b", "a?query", "a#fragment", "a%2fb", "%252F", "a=", "a+b",
        "a b", "a\r\nb", "a\NULb", "é", "Ａ"] $ \key ->
        (const () <$> prepareDisconnect key) `shouldBe` Left InvalidEncodedKey

    it "uses the same JSON payloads for the two local web proxies and direct cloud" $ do
      search <- right (mkSearchRequest "fixture" (Just 2))
      defaultSearch <- right (mkSearchRequest "fixture" Nothing)
      fetch <- right (mkFetchRequest "https://example.test/page")
      let localSearch = prepareWebSearchExperimental search
          localFetch = prepareWebFetchExperimental fetch
      checkJSON (singleRequest localSearch) ConfiguredServer "/api/experimental/web_search"
        (JSONBytes "{\"max_results\":2,\"query\":\"fixture\"}")
      checkJSON (singleRequest localFetch) ConfiguredServer "/api/experimental/web_fetch"
        (JSONBytes "{\"url\":\"https://example.test/page\"}")
      snd (singleRequest (prepareWebSearchExperimental defaultSearch)) `shouldBe` JSONBytes "{\"query\":\"fixture\"}"
      forM_ [(singleRequest localSearch, singleRequest (prepareWebSearch search)),
             (singleRequest localFetch, singleRequest (prepareWebFetch fetch))] $ \((local, bytes), (direct, directBytes)) -> do
        (requestIdentity local, requestIdentity direct, bytes) `shouldBe` (SignedInServerAccount, DirectCloudBearer, directBytes)
      searchBody <- right (singleResponse localSearch 200)
      fetchBody <- right (singleResponse localFetch 200)
      let searchReply = "{\"results\":[{\"title\":\"Hit\",\"url\":\"https://example.test/page\",\"content\":\"Snippet\"}]}"
          fetchReply = "{\"title\":\"Page\",\"content\":\"Text\",\"links\":[\"https://example.test/next\"]}"
      found <- right (interpretBody searchBody searchReply)
      fetched <- right (interpretBody fetchBody fetchReply)
      (replyBytes found, replyValue found) `shouldBe`
        (searchReply, [SearchResult (Just "Hit") (Just "https://example.test/page") (Just "Snippet")])
      (replyBytes fetched, replyValue fetched) `shouldBe`
        (fetchReply, FetchResult (Just "Page") (Just "Text") (Just ["https://example.test/next"]))
      fmap replyValue (interpretBody searchBody "{\"results\":[]}") `shouldBe` Right []
      fmap replyValue (interpretBody fetchBody "{\"title\":\"Page\",\"content\":\"Text\"}")
        `shouldBe` Right (FetchResult (Just "Page") (Just "Text") Nothing)
      interpretBody searchBody "{\"error\":\"synthetic-secret\",\"results\":[]}"
        `shouldBe` Left (ProviderError "local Ollama returned an error")
      interpretBody searchBody "{\"results\":[{\"url\":17}]}" `shouldSatisfy` malformed
      interpretBody fetchBody "{\"links\":[null]}" `shouldSatisfy` malformed
      let failures operation =
            [ (400, "{\"error\":\"missing request body\"}")
            , (403, "{\"error\":\"ollama cloud is disabled: " <> operation <> " is unavailable\"}")
            , (429, "{\"error\":\"rate limit exceeded\"}")
            , (500, "{\"error\":\"unable to construct upstream request\"}")
            , (502, "{\"error\":\"upstream error containing synthetic-secret\"}")
            ]
      checkLocalFailures localSearch
        ((401, "{\"error\":\"unauthorized\",\"signin_url\":\"https://example.test/connect?key=synthetic-secret\"}")
          : failures "web search")
      checkLocalFailures localFetch ((401, "{\"error\":\"unauthorized\"}") : failures "web fetch")

    it "decodes ordered recommendation children with their optional cache metadata" $ do
      checkGet (singleRequest prepareModelRecommendations) ConfiguredServer ConfiguredByExecutor
        "/api/experimental/model-recommendations" ""
      checkOnly200 prepareModelRecommendations
      body <- right (singleResponse prepareModelRecommendations 200)
      let required = "{\"model\":\"fixture:cloud\",\"description\":\"Remote fixture\""
          rich = required <> ",\"context_length\":262144,\"max_output_tokens\":32768,\"required_plan\":\"pro\","
            <> "\"thinking\":{\"values\":[false,\"low\",\"high\"],\"default\":\"high\"}}"
          sized = "{\"model\":\"fixture-local\",\"description\":\"Local fixture\",\"vram_bytes\":8589934592}"
          partial = "{\"model\":\"fixture-other\",\"description\":\"\",\"thinking\":{\"values\":null,\"default\":null}}"
          document entries = "{\"recommendations\":[" <> Char8.intercalate "," entries <> "]}"
          raw = document [rich, sized, partial]
      reply <- right (interpretBody body raw)
      replyBytes reply `shouldBe` raw
      recommendations (replyValue reply) `shouldBe`
        [ ModelRecommendation "fixture:cloud" "Remote fixture" (Just 262144) (Just 32768) Nothing (Just "pro")
            (Just (RecommendationThinking (Just [ThinkingToggle False, ThinkingLevel "low", ThinkingLevel "high"])
              (Just (ThinkingLevel "high"))))
        , ModelRecommendation "fixture-local" "Local fixture" Nothing Nothing (Just 8589934592) Nothing Nothing
        , ModelRecommendation "fixture-other" "" Nothing Nothing Nothing Nothing (Just (RecommendationThinking Nothing Nothing))
        ]
      fmap replyValue (interpretBody body (document [])) `shouldBe` Right (ModelRecommendations [])
      interpretBody body "" `shouldBe` Left MissingBody
      forM_ ["{\"recommendations\":null}", document ["{}"],
        document [required <> ",\"context_length\":1.25}"], document [required <> ",\"vram_bytes\":9223372036854775808}"]] $ \invalid ->
          interpretBody body invalid `shouldSatisfy` malformed
      checkLocalFailures prepareModelRecommendations []

    it "retains ordered recommendations and reply bytes when a thinking descriptor is unsupported" $ do
      body <- right (singleResponse prepareModelRecommendations 200)
      let raw = "{\n\"recommendations\":["
            <> "{\"model\":\"mixed-values\",\"description\":\"Mixed values\",\"vram_bytes\":8589934592,"
            <> "\"thinking\":{\"values\":[false,null],\"default\":false}},"
            <> "{\"model\":\"boolean\",\"description\":\"Boolean thinking\","
            <> "\"thinking\":{\"values\":[false,true],\"default\":true}},"
            <> "{\"model\":\"numeric-default\",\"description\":\"Numeric default\","
            <> "\"thinking\":{\"values\":[false],\"default\":7}}]}\n"
      reply <- right (interpretBody body raw)
      replyBytes reply `shouldBe` raw
      recommendations (replyValue reply) `shouldBe`
        [ ModelRecommendation "mixed-values" "Mixed values" Nothing Nothing (Just 8589934592) Nothing Nothing
        , ModelRecommendation "boolean" "Boolean thinking" Nothing Nothing Nothing Nothing
            (Just (RecommendationThinking (Just [ThinkingToggle False, ThinkingToggle True]) (Just (ThinkingToggle True))))
        , ModelRecommendation "numeric-default" "Numeric default" Nothing Nothing Nothing Nothing Nothing
        ]

checkLocalFailures :: (Eq a, Show a) => PreparedSingle a -> [(Int, ByteString)] -> Expectation
checkLocalFailures operation failures = do
  forM_ ((200, "{\"error\":\"synthetic-secret\",\"signin_url\":\"https://example.test/connect?key=synthetic-secret\"}") : failures) $
    \(status, raw) -> do
      body <- right (singleResponse operation status)
      interpretBody body raw `shouldBe` Left (ProviderError "local Ollama returned an error")
      forM_ ["{\"error\":false}", "{\"error\":\"a\",\"error\":\"b\"}",
        "{\"synthetic-secret\":1,\"synthetic-secret\":2}"] $ \invalid ->
          interpretBody body invalid `shouldBe` Left (MalformedResponse "invalid local Ollama response")
      if status == 200 then pure () else do
        interpretBody body "" `shouldBe` Left MissingBody
        interpretBody body "null" `shouldSatisfy` malformed
  forM_ [199, 201, 202, 204, 299, 300, 404, 418] $ \status ->
    (const () <$> singleResponse operation status) `shouldBe` Left (UnexpectedStatus status)

usageBucketFixture :: Int -> ByteString
usageBucketFixture day =
  "{\"from\":\"" <> midnight day <> "\",\"until\":\"" <> untilTime <> "\",\"request_count\":0"
    <> (if day == 8 then ",\"partial\":true}" else "}")
  where
    midnight dayNumber = "2026-01-0" <> Char8.pack (show dayNumber) <> "T00:00:00Z"
    untilTime = if day == 8 then "2026-01-08T12:00:00Z" else midnight (day + 1)

checkGet :: (RequestHead, BodyBytes) -> Destination -> RequestIdentity -> ByteString -> ByteString -> Expectation
checkGet request = checkBodyless request "GET"

checkBodyless :: (RequestHead, BodyBytes) -> ByteString -> Destination -> RequestIdentity
  -> ByteString -> ByteString -> Expectation
checkBodyless (request, body) method destination identity path query =
  (requestMethod request, requestPath request, requestQuery request, requestDestination request,
    requestIdentity request, requestContentType request, body)
    `shouldBe` (method, path, query, destination, identity, Nothing, NoBody)

checkOnly200 :: PreparedSingle a -> Expectation
checkOnly200 operation = forM_ [199, 201, 204, 299, 300, 401, 404, 500] $ \status ->
  (const () <$> singleResponse operation status) `shouldBe` Left (UnexpectedStatus status)

checkJSON :: (RequestHead, BodyBytes) -> Destination -> ByteString -> BodyBytes -> Expectation
checkJSON (request, body) destination path bytes =
  (requestMethod request, requestPath request, requestQuery request,
    requestDestination request, requestContentType request, body)
    `shouldBe` ("POST", path, "", destination, Just "application/json", bytes)

fixtureModel :: IO Model
fixtureModel = just (mkModel "fixture")

right :: Show e => Either e a -> IO a
right = either (fail . show) pure

just :: Maybe a -> IO a
just = maybe (fail "missing fixture value") pure

needInput :: Either FrameError FrameStep -> IO Framer
needInput (Right (NeedInput framer)) = pure framer
needInput result = fail ("expected a partial frame, got " <> show result)

malformed :: Either ProtocolError a -> Bool
malformed (Left (MalformedResponse _)) = True
malformed _ = False

data StreamEnd = Completed Text (Maybe Int64) | CallerStopped
  deriving (Eq, Show)

data StreamError = ProtocolFailure ProtocolError | FramingFailure FrameError | PrematureEOF
  deriving (Eq, Show)

interpretStream :: PositiveByteCount
  -> (ByteString -> Either ProtocolError (Record part final))
  -> (part -> Text) -> (final -> StreamEnd)
  -> Bool -> [ByteString]
  -> ([Text], Either StreamError StreamEnd)
interpretStream policy decode describePart describeFinal stop = readChunks [] fresh
  where
    fresh = startFraming policy
    readChunks seen framer [] =
      maybe (end seen (Left PrematureEOF)) (record seen (\next -> end next (Left PrematureEOF))) (finishFraming framer)
    readChunks seen framer (chunk : chunks) = consume seen framer chunk chunks
    consume seen framer chunk chunks = case frameNext framer chunk of
      Left problem -> end seen (Left (FramingFailure problem))
      Right (NeedInput partial) -> readChunks seen partial chunks
      Right (Frame raw rest) -> record seen (\next -> consume next fresh rest chunks) raw
    record seen next raw
      | Char8.all (`elem` (" \t\r\n" :: String)) raw = next seen
      | otherwise = case decode raw of
          Left problem -> end seen (Left (ProtocolFailure problem))
          Right (Progress part)
            | stop -> end (describePart part : seen) (Right CallerStopped)
            | otherwise -> next (describePart part : seen)
          Right (Terminal final) ->
            end seen (Right (describeFinal final))
    end seen result = (reverse seen, result)
