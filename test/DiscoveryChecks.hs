{-# LANGUAGE OverloadedStrings #-}

-- These synthetic checks also run against the installed source distribution.
module DiscoveryChecks (discoveryChecks) where

import Control.Monad (forM_, unless)
import qualified Data.ByteString.Char8 as BS
import Ollama.Native.Contracts
import Ollama.Native.Operations
import Ollama.Reply (fixedMember)

discoveryChecks :: [(String, IO ())]
discoveryChecks =
  [ ("retains ordered inventory entries and independent metadata", inventory)
  , ("accepts the full Word64 size range and drops invalid sizes", sizes)
  , ("keeps independent Show facts and checks capability and thinking types", showFacts)
  , ("preserves exact Show request identity and effective manifest selection", manifestSelection)
  , ("applies discovery statuses, body rules and provider errors", responses)
  , ("keeps required response structure and duplicate-key validation", requiredStructure)
  , ("retains the independent strict Tags and Show checks", strictCompatibility)
  ]

inventory :: IO ()
inventory = do
  forM_ [ConfiguredServer, OllamaCloud] $ \destination ->
    equal "Tags request identity" (singleRequest (prepareTags destination))
      (singleRequest (prepareTagsDiscovery destination))
  decode <- body (prepareTagsDiscovery OllamaCloud)
  let wire = " { \"models\":[{\"name\":\" Fixture:Q4 \",\"model\":\"Source:Q4\",\"size\":\"large\","
        <> "\"digest\":\"sha256:fixture\",\"modified_at\":\"2026-01-02T03:04:05Z\","
        <> "\"remote_model\":false,\"remote_host\":\"https://example.test\","
        <> "\"details\":{\"parent_model\":\"Base\",\"format\":\"gguf\",\"family\":\"fixture\","
        <> "\"families\":[false],\"parameter_size\":\"7B\",\"quantization_level\":7}},"
        <> "{\"name\":\"Fixture:q4\",\"size\":42,\"details\":false,\"remote_model\":\"Source:Q4\",\"remote_host\":[]},"
        <> "{\"name\":\" Fixture:Q4 \",\"model\":null,\"digest\":null,\"modified_at\":null,"
        <> "\"details\":null,\"remote_model\":null,\"remote_host\":null},"
        <> "{\"name\":null,\"details\":{\"family\":null}},{}]} "
      unknown = DiscoveryUnknown
      entry name = TagDiscovery name Nothing Nothing Nothing Nothing Nothing unknown unknown
  result <- checked (interpretBody decode wire)
  equal "inventory entries"
    [ (entry (Just " Fixture:Q4 "))
        { tagDiscoveryModel = Just "Source:Q4", tagDiscoveryDigest = Just "sha256:fixture"
        , tagDiscoveryModifiedAt = Just "2026-01-02T03:04:05Z"
        , tagDiscoveryDetails = Just (ModelDetails (Just "Base") (Just "gguf") (Just "fixture") Nothing (Just "7B") Nothing)
        , tagDiscoveryRemoteModel = DiscoveryMalformed, tagDiscoveryRemoteHost = DiscoveryPresent "https://example.test"
        }
    , (entry (Just "Fixture:q4"))
        { tagDiscoverySize = Just 42, tagDiscoveryRemoteModel = DiscoveryPresent "Source:Q4"
        , tagDiscoveryRemoteHost = DiscoveryMalformed
        }
    , entry (Just " Fixture:Q4 ")
    , (entry Nothing) {tagDiscoveryDetails = Just emptyDetails}
    , entry Nothing
    ] (replyValue result)
  equal "inventory wire bytes" wire (replyBytes result)
  equal "empty inventory" (Right []) (replyValue <$> interpretBody decode "{\"models\":[]}")

sizes :: IO ()
sizes = do
  decode <- body (prepareTagsDiscovery ConfiguredServer)
  forM_ [ ("0", Just 0), ("9223372036854775808", Just 9223372036854775808)
        , ("18446744073709551615", Just maxBound), ("18446744073709551616", Nothing)
        , ("-1", Nothing), ("1.5", Nothing), ("\"1\"", Nothing), ("true", Nothing), ("null", Nothing)
        ] $ \(wire, expected) ->
    equal ("size " ++ BS.unpack wire) (Right [expected]) $
      map tagDiscoverySize . replyValue <$> interpretBody decode ("{\"models\":[{\"size\":" <> wire <> "}]}")

showFacts :: IO ()
showFacts = do
  input <- showInput
  decode <- body (prepareShowDiscovery input)
  let withIgnored marker = " {\"details\":{\"family\":\"fixture\",\"parameter_size\":false,"
        <> "\"quantization_level\":\"Q4\",\"families\":[\"fixture\",\"other\"]},"
        <> "\"capabilities\":[\"completion\",\"thinking\"],\"thinking\":{\"values\":[false,\"high\"],\"default\":7},"
        <> "\"remote_model\":\"Source:Q4\",\"remote_host\":{},\"model_info\":" <> marker <> "} "
      wire = withIgnored "false"
      unknown = DiscoveryUnknown
      emptyDescription = ShowDiscoveryDescription Nothing unknown unknown unknown unknown
      projected = emptyDescription
        { showDiscoveryDetails = Just (emptyDetails
            {modelFamily = Just "fixture", quantizationLevel = Just "Q4", modelFamilies = Just ["fixture", "other"]})
        , showDiscoveryRemoteModel = DiscoveryPresent "Source:Q4"
        , showDiscoveryRemoteHost = DiscoveryMalformed
        , showDiscoveryCapabilities = DiscoveryPresent ["completion", "thinking"]
        , showDiscoveryThinking = DiscoveryPresent
            (DiscoveryThinking (DiscoveryPresent [ThinkingToggle False, ThinkingLevel "high"]) DiscoveryMalformed)
        }
  result <- checked (interpretBody decode wire)
  other <- checked (interpretBody decode (withIgnored "true"))
  equal "independent Show facts" (ShowDiscoveryModel projected) (replyValue result)
  equal "Show wire bytes" wire (replyBytes result)
  equal "ignored metadata projection" (replyValue result) (replyValue other)
  unless (replyDocument result /= replyDocument other) (fail "ignored metadata missing from wire document")
  let fixed = replyFields result
  equal "unprojected model_info" Nothing (fixedMember fixed "model_info")
  equal "fixed thinking values" True
    ((fixedMember fixed "thinking" >>= flip fixedMember "values") /= Nothing)

  forM_ [ ("{\"capabilities\":[\"completion\",7],\"thinking\":{\"values\":[true,{}],\"default\":\"high\"},"
              <> "\"details\":{\"family\":false,\"parameter_size\":\"7B\",\"quantization_level\":null},"
              <> "\"remote_host\":null,\"remote_model\":[]}",
            emptyDescription
              { showDiscoveryDetails = Just (emptyDetails {parameterSize = Just "7B"})
              , showDiscoveryRemoteModel = DiscoveryMalformed
              , showDiscoveryCapabilities = DiscoveryMalformed
              , showDiscoveryThinking = DiscoveryPresent
                  (DiscoveryThinking DiscoveryMalformed (DiscoveryPresent (ThinkingLevel "high")))
              })
        , ("{\"capabilities\":\"completion\",\"details\":[],\"thinking\":true}",
            emptyDescription {showDiscoveryCapabilities = DiscoveryMalformed, showDiscoveryThinking = DiscoveryMalformed})
        , ("{\"capabilities\":[\"completion\",null],\"thinking\":{\"values\":null,\"default\":null}}",
            emptyDescription {showDiscoveryCapabilities = DiscoveryMalformed,
              showDiscoveryThinking = DiscoveryPresent (DiscoveryThinking unknown unknown)})
        , ("{\"capabilities\":[],\"thinking\":{\"values\":[],\"default\":false}}",
            emptyDescription {showDiscoveryCapabilities = DiscoveryPresent [], showDiscoveryThinking =
              DiscoveryPresent (DiscoveryThinking (DiscoveryPresent []) (DiscoveryPresent (ThinkingToggle False)))})
        , ("{\"capabilities\":null,\"details\":null,\"thinking\":null,\"remote_model\":null,\"remote_host\":null}",
            emptyDescription)
        , ("{}", emptyDescription)
        ] $ \(raw, expected) ->
    equal (BS.unpack raw) (Right (ShowDiscoveryModel expected)) (replyValue <$> interpretBody decode raw)

manifestSelection :: IO ()
manifestSelection = do
  input <- showInput
  let operation = prepareShowDiscovery input
      (request, requestBody) = singleRequest operation
  equal "Show request identity" (singleRequest (prepareShow input)) (request, requestBody)
  equal "Show request target" ("POST", "/api/show", "", Just "application/json", ConfiguredServer, ConfiguredByExecutor)
    (requestMethod request, requestPath request, requestQuery request, requestContentType request,
      requestDestination request, requestIdentity request)
  equal "full manifest reference" (JSONBytes "{\"model\":\"registry.example.test:5000/Team/Fixture:Q4\",\"verbose\":false}")
    requestBody
  options <- checked (validateObject "{ \"num_ctx\":-0.00E+02 }")
  let runner = input {showSelection = SelectRunner "mlx", showVerbose = True,
        showSystemOverride = Just "override", showOptions = Just options}
      allManifests = input {showSelection = AllManifests}
  equal "runner request with options" (singleRequest (prepareShow runner)) (singleRequest (prepareShowDiscovery runner))
  equal "all-manifests request" (singleRequest (prepareShow allManifests)) (singleRequest (prepareShowDiscovery allManifests))
  runnerBody <- body (prepareShowDiscovery runner)
  runnerResult <- checked (interpretBody runnerBody "{\"capabilities\":[\"completion\"]}")
  case replyValue runnerResult of
    ShowDiscoveryModel description -> equal "selected runner capabilities" (DiscoveryPresent ["completion"])
      (showDiscoveryCapabilities description)
    result -> fail (show result)
  manifestsBody <- body (prepareShowDiscovery allManifests)
  manifests <- checked (interpretBody manifestsBody
    ("{\"manifests\":[{\"runner\":\"mlx\",\"details\":{\"family\":\"first\",\"parameter_size\":false}},"
      <> "{\"runner\":7,\"capabilities\":[\"embedding\"]}]}"))
  case replyValue manifests of
    ShowDiscoveryAllManifests [first, second] -> do
      equal "runner identities" [Just "mlx", Nothing] (map showDiscoveryRunner [first, second])
      equal "first family" (Just "first") (showDiscoveryDetails (showDiscoveryDescription first) >>= modelFamily)
      equal "second capabilities" (DiscoveryPresent ["embedding"])
        (showDiscoveryCapabilities (showDiscoveryDescription second))
    result -> fail (show result)
  cloud <- fixtureShowInput (mkModel "registry.example.test/Team/Fixture:Q4-cloud")
  let proxied = cloud {showSelection = AllManifests}
  equal "proxied request identity" (singleRequest (prepareShow proxied)) (singleRequest (prepareShowDiscovery proxied))
  proxiedBody <- body (prepareShowDiscovery proxied)
  cloudResult <- checked (interpretBody proxiedBody "{\"remote_model\":\"fixture-cloud\"}")
  case replyValue cloudResult of
    ShowDiscoveryModel description -> equal "proxied cloud marker" (DiscoveryPresent "fixture-cloud")
      (showDiscoveryRemoteModel description)
    result -> fail (show result)

responses :: IO ()
responses = do
  input <- showInput
  statuses (prepareTagsDiscovery ConfiguredServer) "{\"models\":[]}"
  statuses (prepareShowDiscovery input) "{}"
  where
    statuses :: (Eq a, Show a) => PreparedSingle a -> BS.ByteString -> IO ()
    statuses operation success = do
      forM_ [200, 201, 202, 204, 299] $ \status -> do
        decode <- checked (singleResponse operation status)
        equal "empty successful response" (Left MissingBody) (interpretBody decode "")
        equal "provider on 2xx" (Left (ProviderError "denied")) $
          interpretBody decode "{\"error\":\"denied\",\"models\":null}"
        malformed decode "{\"error\":null}"
        malformed decode " \r\n"
      forM_ [200, 201, 202, 299] $ \status -> do
        decode <- checked (singleResponse operation status)
        _ <- checked (interpretBody decode success)
        pure ()
      forM_ [199, 300, 404, 500] $ \status ->
        equal "unexpected status" (Left (UnexpectedStatus status)) (() <$ singleResponse operation status)

requiredStructure :: IO ()
requiredStructure = do
  input <- showInput
  tags <- body (prepareTagsDiscovery ConfiguredServer)
  shown <- body (prepareShowDiscovery input)
  manifests <- body (prepareShowDiscovery (input {showSelection = AllManifests}))
  mapM_ (malformed tags)
    [ "{}", "{\"models\":null}", "{\"models\":{}}", "{\"models\":[{},false]}"
    , "{\"models\":[],\"models\":[]}", "{\"models\":[{\"details\":{\"family\":1,\"family\":2}}]}"
    ]
  mapM_ (malformed shown) ["null", "[]", "{\"unprojected\":{\"x\":1,\"x\":2}}"]
  mapM_ (malformed manifests) ["{}", "{\"manifests\":null}", "{\"manifests\":{}}", "{\"manifests\":[null]}"]
  equal "empty manifest list" (Right (ShowDiscoveryAllManifests [])) $
    replyValue <$> interpretBody manifests "{\"manifests\":[]}"

strictCompatibility :: IO ()
strictCompatibility = do
  input <- showInput
  let tags = prepareTags ConfiguredServer
      shown = prepareShow input
  equal "strict Tags status" (Left (UnexpectedStatus 201)) (() <$ singleResponse tags 201)
  equal "strict Show status" (Left (UnexpectedStatus 201)) (() <$ singleResponse shown 201)
  tagsBody <- body tags
  showBody <- body shown
  mapM_ (malformed tagsBody)
    [ "{\"models\":[{\"size\":null}]}", "{\"models\":[{\"size\":\"42\"}]}"
    , "{\"models\":[{\"size\":9223372036854775808}]}", "{\"models\":[{\"details\":{\"family\":false}}]}"
    , "{\"models\":[{\"remote_host\":[]}]}"
    ]
  mapM_ (malformed showBody)
    [ "{\"details\":{\"quantization_level\":7}}", "{\"capabilities\":[\"completion\",0]}"
    , "{\"capabilities\":null}", "{\"remote_model\":false}", "{\"thinking\":true}"
    ]
  equal "strict provider error" (Left (ProviderError "denied")) (interpretBody showBody "{\"error\":\"denied\"}")

emptyDetails :: ModelDetails
emptyDetails = ModelDetails Nothing Nothing Nothing Nothing Nothing Nothing

showInput :: IO ShowInput
showInput = fixtureShowInput (mkModel "registry.example.test:5000/Team/Fixture:Q4")

fixtureShowInput :: Maybe Model -> IO ShowInput
fixtureShowInput = maybe (fail "invalid fixture reference") (pure . flip defaultShowInput False)

body :: PreparedSingle a -> IO (SingleBody a)
body operation = checked (singleResponse operation 200)

malformed :: Show a => SingleBody a -> BS.ByteString -> IO ()
malformed decode wire = case interpretBody decode wire of
  Left (MalformedResponse _) -> pure ()
  actual -> fail ("expected malformed response for " ++ BS.unpack wire ++ ", got " ++ show actual)

checked :: Show e => Either e a -> IO a
checked = either (fail . show) pure

equal :: (Eq a, Show a) => String -> a -> a -> IO ()
equal label expected actual = unless (actual == expected) $
  fail (label ++ ": expected " ++ show expected ++ ", got " ++ show actual)
