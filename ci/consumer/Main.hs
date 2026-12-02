{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value (Null, String), object, (.=))
import qualified Data.ByteString as BS (ByteString, null)
import qualified Data.ByteString.Char8 as Char8 (intercalate, pack)
import Data.List.NonEmpty (NonEmpty ((:|)))
import DiscoveryChecks (discoveryChecks)
import Ollama.Endpoint
  ( CloudAuthorization (BearerRequired), cloudAuthorization, cloudHost, cloudOrigin, cloudPort
  , cloudScheme, endpointContentType, endpointMethod, endpointPath, endpointSuccessStatus
  )
import Ollama.Generate
  ( GenerateRequest (requestOptions), GenerateResponse (Generated), decodeGenerateResponse
  , encodeGenerateRequest, generateEndpoint, mkGenerateRequest, validateGenerateCompletion
  )
import Ollama.JSON (validateObject)
import Ollama.Model (mkModel)
import qualified Ollama.Native.Contracts as Native
import Ollama.Native.Framing (FrameStep (Frame), frameNext, positiveByteCount, startFraming)
import qualified Ollama.Native.Operations as Ops
import Ollama.Reply (replyBytes, replyValue)
import qualified Ollama.SystemOne as SystemOne (Usage (..))
import Ollama.Web (FetchResult (FetchResult), decodeFetch, fetchEndpoint)

main :: IO ()
main = do
  expect "generate endpoint"
    (endpointMethod generateEndpoint == "POST" && endpointPath generateEndpoint == "/api/generate"
      && endpointContentType generateEndpoint == "application/json"
      && endpointSuccessStatus generateEndpoint == 200)
  expect "cloud metadata"
    (cloudScheme cloudOrigin == "https" && cloudHost cloudOrigin == "ollama.com"
      && cloudPort cloudOrigin == 443 && cloudAuthorization == BearerRequired
      && endpointPath fetchEndpoint == "/api/web_fetch")

  model <- maybe (fail "fixture model") pure (mkModel " fixture ")
  options <- either fail pure (validateObject "{ \"threshold\":-0.00E+09 }")
  let request = (mkGenerateRequest model "prompt" "" False) {requestOptions = Just options}
  expect "preserved wire encoding"
    (encodeGenerateRequest request ==
      "{\"model\":\" fixture \",\"prompt\":\"prompt\",\"system\":\"\",\"stream\":false,\"options\":{ \"threshold\":-0.00E+09 }}")
  case decodeGenerateResponse "{\"response\":\"\",\"done\":true}" of
    Right (Generated chunk) ->
      expect "terminal generate frame" (validateGenerateCompletion (Just chunk) == Right ())
    _ -> fail "expected a successful generate frame"

  let body = " { \"title\":\"fixture\", \"links\":[] } "
  reply <- either fail (either (fail . show) pure) (decodeFetch body)
  expect "reply bytes and typed projection"
    (replyBytes reply == body && replyValue reply == FetchResult (Just "fixture") Nothing (Just []))
  checkNative model
  checkPinnedFields model
  checkReadiness
  checkLocalServices
  checkOrdinary model
  mapM_ snd discoveryChecks
  putStrLn "Packaged consumer passed"

checkPinnedFields :: Native.Model -> IO ()
checkPinnedFields model = do
  runner <- maybe (fail "fixture runner") pure (Native.nonEmptyText "mlx")
  let controls = Native.defaultInferenceControls
        {Native.inferenceRunner = Just runner, Native.inferenceShift = Just False}
      input = Native.generateInput model "prompt" "" Native.defaultGenerateOptions
      operation = Ops.prepareNativeGenerate controls Nothing Nothing input
  expect "packaged opt-in inference request"
    (snd (Ops.singleRequest operation) == Ops.JSONBytes
      "{\"model\":\" fixture \",\"prompt\":\"prompt\",\"system\":\"\",\"stream\":false,\"runner\":\"mlx\",\"shift\":false}")
  body <- checked (Ops.singleResponse operation 200)
  result <- checked (Ops.interpretBody body
    "{\"done\":true,\"response\":\"hello\",\"remote_model\":\"provider\",\"remote_host\":\"https://example.test\",\"context\":[11,22]}")
  let final = Native.inferenceReplyValue result
      followUp = Ops.prepareNativeGenerateStream controls Nothing (Native.generateContext final) input
  expect "packaged opt-in inference reply"
    (Native.inferenceRemoteModel result == Just "provider"
      && Native.generateContent (Native.finalOutput (Native.nativeGenerateCompletion final)) == "hello"
      && snd (Ops.streamRequest followUp) == Ops.JSONBytes
        "{\"model\":\" fixture \",\"prompt\":\"prompt\",\"system\":\"\",\"stream\":true,\"runner\":\"mlx\",\"shift\":false,\"context\":[11,22]}")
  parameters <- checked (Native.validateObject "{}")
  let chat = Native.chatInput model [] Native.defaultChatOptions
      tools = [ Native.NativeToolDefinition "custom" Nothing
                  (Just (Native.NativeToolFunction (Just "lookup") Nothing (Just parameters)))
              , Native.NativeToolDefinition "query" Nothing Nothing
              , Native.NativeToolDefinition "query" Nothing (Just (Native.NativeToolFunction (Just "") Nothing Nothing))
              ]
  expect "packaged native Chat tool declaration"
    (snd (Ops.singleRequest (Ops.prepareNativeChat Native.defaultInferenceControls (Just tools) chat)) == Ops.JSONBytes
      ("{\"model\":\" fixture \",\"messages\":[],\"stream\":false,\"tools\":["
        <> "{\"type\":\"custom\",\"function\":{\"name\":\"lookup\",\"parameters\":{}}},"
        <> "{\"type\":\"query\"},{\"type\":\"query\",\"function\":{\"name\":\"\"}}]}"))
  let promptChat = Native.chatInput model [Native.userMessage "prompt"] Native.defaultChatOptions
      singleChat replacement = snd (Ops.singleRequest (Ops.prepareNativeChat Native.defaultInferenceControls replacement promptChat))
      streamChat replacement = snd (Ops.streamRequest (Ops.prepareNativeChatStream Native.defaultInferenceControls replacement promptChat))
      chatPrefix = "{\"model\":\" fixture \",\"messages\":[{\"role\":\"user\",\"content\":\"prompt\"}],\"stream\":"
  mapM_ (\(request, mode) -> do
      expect "packaged native Chat omits absent tools" (request Nothing == Ops.JSONBytes (chatPrefix <> mode <> "}"))
      expect "packaged native Chat sends an explicit empty tool array"
        (request (Just []) == Ops.JSONBytes (chatPrefix <> mode <> ",\"tools\":[]}")))
    [(singleChat, "false"), (streamChat, "true")]
  request <- checked (Native.nativeSystemOneRequest model "[]"
    "{\"fixture\":{\"type\":\"score\",\"instructions\":[\"test\"],\"criteria\":[null,{\"text\":\"High\"}]}}" [] Nothing)
  let nativeDecision = Ops.prepareNativeSystemOne (Just runner) request
  expect "packaged configured-server decision request"
    (Ops.requestPath (fst (Ops.singleRequest nativeDecision)) == "/v1/systemone")
  decisionBody <- checked (Ops.singleResponse nativeDecision 200)
  let scoreWire = "{\"model\":\"fixture\",\"answers\":{\"fixture\":{\"type\":\"score\",\"score\":1,"
        <> "\"legend\":{\"0\":null,\"1\":{\"text\":\"High\"}},\"probabilities\":{\"0\":0,\"1\":1},\"confidence\":1}},"
        <> "\"usage\":{\"input_tokens\":1,\"output_tokens\":0}}"
  scoreReply <- checked (Ops.interpretBody decisionBody scoreWire)
  expect "packaged JSON-valued decision score legend"
    (replyBytes scoreReply == scoreWire && Native.nativeDecisionAnswers (replyValue scoreReply) ==
      [("fixture", Native.NativeScoreAnswer 1 [Null, object ["text" .= String "High"]] [0, 1] 1)])

checkNative :: Native.Model -> IO ()
checkNative model = do
  let chat = Native.chatInput model [Native.userMessage "hello"] Native.defaultChatOptions
      stream = Ops.prepareChatStream Ops.ConfiguredServer chat
      (request, bytes) = Ops.streamRequest stream
  expect "exact request bytes for a raw relay"
    (Ops.requestMethod request == "POST" && Ops.requestPath request == "/api/chat"
      && Ops.requestQuery request == "" && Ops.requestContentType request == Just "application/json"
      && Ops.requestDestination request == Ops.ConfiguredServer
      && bytes == Ops.JSONBytes
        "{\"model\":\" fixture \",\"messages\":[{\"role\":\"user\",\"content\":\"hello\"}],\"stream\":true}")
  decode <- checked (Ops.streamResponse stream 200)
  policy <- maybe (fail "positive byte limit") pure (positiveByteCount 256)
  let fresh = startFraming policy
  frame <- checked (frameNext fresh
    ("{\"message\":{\"role\":\"assistant\",\"content\":\"hel\"},\"done\":false}\r\n"
      <> "{\"message\":{\"role\":\"assistant\",\"content\":\"lo\"},\"done\":true,\"eval_count\":2}\n"))
  case frame of
    Frame first rest -> do
      event <- checked (decode first)
      case event of
        Ops.Progress part -> do
          finalFrame <- checked (frameNext fresh rest)
          case finalFrame of
            Frame raw trailing | BS.null trailing -> do
              finalEvent <- checked (decode raw)
              case finalEvent of
                Ops.Terminal final ->
                  expect "typed progress, terminal delta and count"
                    (Native.chatContent part <> Native.chatContent (Native.finalMessage final) == "hello"
                      && Native.evalCount (Native.chatMetrics final) == Just 2)
                _ -> fail "expected terminal delta"
            _ -> fail "expected the last frame"
        _ -> fail "expected progress"
    _ -> fail "expected first frame"
  let generate = Native.generateInput model "hello" "" Native.defaultGenerateOptions
  generateBody <- checked (Ops.singleResponse (Ops.prepareGenerate Ops.OllamaCloud generate) 200)
  generated <- checked (Ops.interpretBody generateBody "{\"response\":\"hello\",\"done\":true}")
  expect "typed single completion" (Native.generateContent (Native.finalOutput generated) == "hello")

  embed <- checked
    (Native.embedInput model (Native.TextInput (Native.TextBatch ("q" :| [""]))) Native.defaultEmbedOptions
      >>= Ops.prepareEmbed (Native.PortableEmbed Ops.ConfiguredServer))
  embedBody <- checked (Ops.singleResponse embed 200)
  let rawEmbedding = " { \"embeddings\": [[1],[2]] } "
  embedded <- checked (Ops.interpretBody embedBody rawEmbedding)
  expect "batch evidence and exact reply"
    (Ops.requestPath (fst (Ops.singleRequest embed)) == "/api/embed"
      && Native.replyBytes embedded == rawEmbedding
      && Native.vectorWidth (Native.replyValue embedded) == Just 1
      && Ops.interpretBody embedBody "{\"embeddings\":[[1]]}" == Left (Native.EmbeddingCardinality 2 1))

  let legacy = Ops.prepareLegacyEmbeddings (Native.LegacyEmbeddingsRequest model Nothing "" Nothing Nothing)
      (legacyHead, legacyBytes) = Ops.singleRequest legacy
      rawLegacy = " { \"embedding\":[] } "
  legacyBody <- checked (Ops.singleResponse legacy 200)
  legacyReply <- checked (Ops.interpretBody legacyBody rawLegacy)
  expect "legacy embeddings route and explicit empty prompt and reply"
    (Ops.requestPath legacyHead == "/api/embeddings"
      && legacyBytes == Ops.JSONBytes "{\"model\":\" fixture \",\"prompt\":\"\",\"options\":null}"
      && Native.replyBytes legacyReply == rawLegacy
      && Native.legacyEmbedding (Native.replyValue legacyReply) == [])

  digest <- checked (Native.parseBlobDigest "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  absentBody <- checked (Ops.singleResponse (Ops.prepareBlobHead digest) 404)
  let upload = Ops.prepareBlobUpload digest
      (uploadHead, uploadDigest) = Ops.uploadRequest upload
  existing <- checked (Ops.uploadResponse upload 200)
  created <- checked (Ops.uploadResponse upload 201)
  expect "metadata-only blob preparation and typed status outcomes"
    (Ops.requestMethod uploadHead == "POST" && Ops.requestContentType uploadHead == Just "application/octet-stream"
      && uploadDigest == digest
      && Ops.interpretBody absentBody "" == Right Native.BlobAbsent
      && Ops.interpretBody existing "" == Right Native.BlobExisting
      && Ops.interpretBody created "" == Right Native.BlobCreated)

checkReadiness :: IO ()
checkReadiness = do
  mapM_ checkHead
    [("/", Ops.prepareRootHead), ("/api/version", Ops.prepareVersionHead), ("/api/tags", Ops.prepareTagsHead)]
  rootBody <- checked (Ops.singleResponse Ops.prepareRoot 200)
  root <- checked (Ops.interpretBody rootBody "Ollama is running")
  expect "typed root readiness" (Native.readinessText root == "Ollama is running")
  statusBody <- checked (Ops.singleResponse Ops.prepareStatus 200)
  status <- checked (Ops.interpretBody statusBody "{\"cloud\":{\"disabled\":false,\"source\":\"\"}}")
  expect "typed configured-server cloud status"
    (Native.replyValue status == Native.ServerStatus (Native.CloudStatus False ""))
  where
    checkHead (path, operation) = do
      let (request, requestBody) = Ops.singleRequest operation
      body <- checked (Ops.singleResponse operation 200)
      expect "configured-server HEAD readiness"
        (Ops.requestMethod request == "HEAD" && Ops.requestPath request == path
          && Ops.requestIdentity request == Ops.ConfiguredByExecutor && requestBody == Ops.NoBody
          && Ops.interpretBody body "" == Right ())

checkLocalServices :: IO ()
checkLocalServices = do
  let (accountHead, accountBytes) = Ops.singleRequest Ops.prepareMe
  account <- readReply Ops.prepareMe
    "{\"id\":\"00000000-0000-0000-0000-000000000001\",\"email\":\"\",\"name\":\"fixture\",\"plan\":\"free\"}"
  expect "local account request and typed identity"
    (Ops.requestPath accountHead == "/api/me" && Ops.requestIdentity accountHead == Ops.SignedInServerAccount
      && accountBytes == Ops.NoBody && Native.userName (replyValue account) == "fixture"
      && Native.userPlan (replyValue account) == "free")
  denied <- checked (Ops.singleResponse Ops.prepareMe 401)
  expect "redacted account error"
    (Ops.interpretBody denied "{\"error\":\"unauthorized\",\"signin_url\":\"https://example.test/?key=fixture\"}"
      == Left (Native.ProviderError "local Ollama returned an error"))

  alias <- checked (Ops.prepareDisconnect "fixture-0_key")
  mapM_ (\(operation, method, path) -> do
    let (request, requestBody) = Ops.singleRequest operation
    body <- checked (Ops.singleResponse operation 200)
    expect "local session request and JSON null reply"
      (Ops.requestMethod request == method && Ops.requestPath request == path
        && requestBody == Ops.NoBody && Ops.interpretBody body "null" == Right ()
        && Ops.interpretBody body "" == Left Native.MissingBody))
    [(Ops.prepareSignout, "POST", "/api/signout"), (alias, "DELETE", "/api/user/keys/fixture-0_key")]

  search <- either fail pure (Native.mkSearchRequest "fixture" Nothing)
  fetch <- either fail pure (Native.mkFetchRequest "https://example.test/page")
  let localSearch = Ops.prepareWebSearchExperimental search
      localFetch = Ops.prepareWebFetchExperimental fetch
  mapM_ (\((request, bytes), path, directBytes) -> expect "local web proxy request"
    (Ops.requestPath request == path && Ops.requestDestination request == Ops.ConfiguredServer
      && Ops.requestIdentity request == Ops.SignedInServerAccount && bytes == directBytes))
    [(Ops.singleRequest localSearch, "/api/experimental/web_search", snd (Ops.singleRequest (Ops.prepareWebSearch search))),
     (Ops.singleRequest localFetch, "/api/experimental/web_fetch", snd (Ops.singleRequest (Ops.prepareWebFetch fetch)))]
  found <- readReply localSearch "{\"results\":[{\"title\":\"Hit\",\"url\":\"https://example.test/page\",\"content\":\"Text\"}]}"
  page <- readReply localFetch "{\"title\":\"Page\",\"content\":\"Text\"}"
  expect "typed web proxy responses"
    (replyValue found == [Native.SearchResult (Just "Hit") (Just "https://example.test/page") (Just "Text")]
      && replyValue page == Native.FetchResult (Just "Page") (Just "Text") Nothing)
  recs <- readReply Ops.prepareModelRecommendations
    ("{\"recommendations\":[{\"model\":\"fixture\",\"description\":\"Fixture\",\"vram_bytes\":8589934592,"
      <> "\"thinking\":{\"values\":[true],\"default\":true}}]}")
  expect "typed recommendation child"
    (Native.recommendations (replyValue recs) ==
      [Native.ModelRecommendation "fixture" "Fixture" Nothing Nothing (Just 8589934592) Nothing
        (Just (Native.RecommendationThinking (Just [Native.ThinkingToggle True]) (Just (Native.ThinkingToggle True))))])
  where
    readReply operation raw = do
      body <- checked (Ops.singleResponse operation 200)
      checked (Ops.interpretBody body raw)

checkOrdinary :: Native.Model -> IO ()
checkOrdinary model = do
  let tags = Ops.prepareTags Ops.OllamaCloud
      (catalogHead, catalogBytes) = Ops.singleRequest tags
  tagsBody <- checked (Ops.singleResponse tags 200)
  catalog <- checked (Ops.interpretBody tagsBody "{\"models\":[{\"name\":\"fixture\"}]}")
  expect "direct-cloud catalog head and typed discovery"
    (Ops.requestMethod catalogHead == "GET" && Ops.requestPath catalogHead == "/api/tags"
      && Ops.requestDestination catalogHead == Ops.OllamaCloud && Ops.requestContentType catalogHead == Nothing
      && Ops.requestIdentity catalogHead == Ops.PublicCloudCatalog && catalogBytes == Ops.NoBody
      && map Native.availableName (Native.replyValue catalog) == [Just "fixture"])

  let allManifests = Ops.prepareShow ((Native.defaultShowInput model False) {Native.showSelection = Native.AllManifests})
  showBody <- checked (Ops.singleResponse allManifests 200)
  shown <- checked (Ops.interpretBody showBody
    "{\"manifests\":[{\"runner\":\"mlx\",\"modelfile\":\"FROM fixture\",\"capabilities\":[\"completion\"]}]}")
  case Native.replyValue shown of
    Native.ShowAllManifests result -> case Native.showManifestDescriptions result of
      [child] -> expect "typed runner and model description"
        (Native.showChildRunner child == Just "mlx"
          && Native.showModelfile (Native.showChildDescription child) == Just "FROM fixture"
          && Native.showCapabilities (Native.showChildDescription child) == Just ["completion"])
      _ -> fail "expected one manifest description"
    _ -> fail "expected all-manifests show result"

  let pull = Ops.preparePullStream (Native.PullInput model Nothing False)
      (pullHead, pullBytes) = Ops.streamRequest pull
  expect "configured-server pull request"
    (Ops.requestDestination pullHead == Ops.ConfiguredServer && Ops.requestPath pullHead == "/api/pull"
      && pullBytes == Ops.JSONBytes "{\"model\":\" fixture \",\"stream\":true}")
  decode <- checked (Ops.streamResponse pull 200)
  policy <- maybe (fail "positive pull byte limit") pure (positiveByteCount 64)
  let fresh = startFraming policy
  first <- checked (frameNext fresh
    "{\"status\":\"pulling\",\"completed\":2}\n{\"status\":\"success\"}\n{")
  case first of
    Frame raw rest -> do
      progress <- checked (decode raw)
      case progress of
        Ops.Progress reply -> expect "pull progress" (Native.progressCompleted (Native.replyValue reply) == Just 2)
        _ -> fail "expected pull progress"
      terminal <- checked (frameNext fresh rest)
      case terminal of
        Frame final "{" -> do
          outcome <- checked (decode final)
          case outcome of
            Ops.Terminal reply -> expect "pull completion" (Native.progressStatus (Native.replyValue reply) == "success")
            _ -> fail "expected pull terminal record"
        _ -> fail "expected pull completion before trailing bytes"
    _ -> fail "expected first pull frame"

  state <- maybe (fail "fixture state") pure (Native.mkState "Fixture")
  questions <- checked (Native.parseQuestions "{\"ready\":{\"type\":\"noul\",\"instructions\":\"Ready?\"}}")
  keepAlive <- checked (Native.parseKeepAlive "0030")
  expect "typed question definitions and keep-alive validation from the Native facade"
    (Native.questionDefinitions questions == [("ready", Native.NoulQuestion "Ready?" Nothing)]
      && Native.parseKeepAlive "-2" == Left "keep-alive seconds out of range")
  let decision residency = Ops.prepareSystemOne Ops.OllamaCloud (Native.mkSystemOneRequest model state questions [] residency)
      decide = decision Nothing
      (decisionHead, decisionBytes) = Ops.singleRequest decide
  expect "direct-cloud System One request"
    (Ops.requestPath decisionHead == "/v1/systemone" && Ops.requestIdentity decisionHead == Ops.DirectCloudBearer
      && decisionBytes == Ops.JSONBytes
        "{\"model\":\" fixture \",\"state\":\"Fixture\",\"questions\":{\"ready\":{\"type\":\"noul\",\"instructions\":\"Ready?\"}}}")
  expect "the parsed keep-alive reaches the System One request as seconds"
    (snd (Ops.singleRequest (decision (Just keepAlive))) == Ops.JSONBytes
        ("{\"model\":\" fixture \",\"state\":\"Fixture\",\"questions\":{\"ready\":{\"type\":\"noul\","
          <> "\"instructions\":\"Ready?\"}},\"keep_alive\":30}"))
  decisionBody <- checked (Ops.singleResponse decide 200)
  let answer name = "{\"model\":\"fixture\",\"answers\":{\"" <> name <> "\":{\"type\":\"noul\",\"noul\":0.75}},"
        <> "\"usage\":{\"input_tokens\":4,\"output_tokens\":1}}"
  decided <- checked (Ops.interpretBody decisionBody (answer "ready"))
  expect "System One binds the named question"
    (Native.systemOneAnswers decided == [("ready", Native.NoulAnswer 0.75)]
      && Native.systemOneUsage decided == SystemOne.Usage 4 1
      && isMalformed (Ops.interpretBody decisionBody (answer "other")))

  let usage = Ops.prepareUsage Ops.ConfiguredServer (Native.UsageQuery Native.Days7 Native.Self False)
      (usageHead, usageBytes) = Ops.singleRequest usage
      rawUsage = "{\"range\":\"7d\",\"scope\":\"self\",\"granularity\":\"day\","
        <> "\"from\":\"2026-02-01T00:00:00Z\",\"until\":\"2026-02-08T12:00:00Z\","
        <> "\"totals\":{\"request_count\":0},\"buckets\":[" <> Char8.intercalate "," (map bucket [1..8]) <> "]}"
  expect "local proxy identity and ordered usage query"
    (Ops.requestMethod usageHead == "GET" && Ops.requestPath usageHead == "/api/usage"
      && Ops.requestQuery usageHead == "range=7d&scope=self"
      && Ops.requestIdentity usageHead == Ops.SignedInServerAccount && usageBytes == Ops.NoBody)
  usageBody <- checked (Ops.singleResponse usage 200)
  mismatch <- checked (Ops.singleResponse
    (Ops.prepareUsage Ops.OllamaCloud (Native.UsageQuery Native.Days7 Native.Team False)) 200)
  used <- Native.replyValue <$> checked (Ops.interpretBody usageBody rawUsage)
  expect "usage decoder retains the requested scope and covered buckets"
    (Native.usageScope (used :: Native.Usage) == Native.Self
      && length (Native.usageBuckets used) == 8
      && isMalformed (Ops.interpretBody mismatch rawUsage))
  where
    bucket :: Int -> BS.ByteString
    bucket day =
      "{\"from\":\"" <> midnight day <> "\",\"until\":\"" <> untilTime <> "\",\"request_count\":0"
        <> (if day == 8 then ",\"partial\":true}" else "}")
      where
        midnight number = "2026-02-0" <> Char8.pack (show number) <> "T00:00:00Z"
        untilTime = if day == 8 then "2026-02-08T12:00:00Z" else midnight (day + 1)

isMalformed :: Either Native.ProtocolError a -> Bool
isMalformed (Left (Native.MalformedResponse _)) = True
isMalformed _ = False

checked :: Show e => Either e a -> IO a
checked = either (fail . show) pure

expect :: String -> Bool -> IO ()
expect label condition = unless condition (fail label)
