{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (forM_)
import Data.Aeson (Value, eitherDecode, encode, object, (.=))
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as Char8
import Data.Char (chr)
import Data.Either (isLeft)
import qualified Data.ByteString.Lazy as LBS
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Text.Encoding (decodeUtf8)
import Data.Text.Encoding (encodeUtf8)
import qualified Ollama.Account as Account
import Ollama.BlobDigest
import Ollama.Chat
import Ollama.Delete
import qualified Ollama.Embed as Embed
import Ollama.Endpoint
import Ollama.Generate
import Ollama.GenerationFields (KeepAlive (..), Logprobs (..), RequestFormat (..), ResponseMetadata (..))
import qualified Ollama.Image as Image
import Ollama.JSON (validateObject)
import Ollama.Model (mkModel)
import qualified Ollama.Models as Models
import qualified Ollama.Native as Native
import Ollama.Reply (replyBytes, replyValue)
import qualified Ollama.SystemOne as SystemOne
import qualified Ollama.Web as Web
import Test.Hspec
import Test.Hspec.QuickCheck (modifyArgs)
import qualified Test.QuickCheck as QC
import Test.QuickCheck.Random (mkQCGen)

main :: IO ()
main = hspec $ describe "pure Ollama wire contracts" $ do
  it "pins exact HTTP method, path and media type" $ do
    deleteMethod `shouldBe` "DELETE"
    deletePath `shouldBe` "/api/delete"
    deleteContentType `shouldBe` "application/json"
    deleteSuccessStatus `shouldBe` 200
  it "rejects empty or blank model names without IO" $ do
    mkDeleteRequest "" `shouldBe` Nothing
    mkDeleteRequest " \t\n" `shouldBe` Nothing
  it "preserves the submitted model spelling and exact JSON object" $ do
    let supplied = " private/model:latest " :: Text
    case mkDeleteRequest supplied of
      Nothing -> expectationFailure "valid model unexpectedly rejected"
      Just request -> do
        deleteModelName request `shouldBe` supplied
        let body = encodeDeleteRequest request
        body `shouldBe` "{\"model\":\" private/model:latest \"}"
        (eitherDecode body :: Either String Value) `shouldBe` Right (object ["model" .= supplied])
  it "encodes UTF-8 model names with quotes, backslashes and control characters" $ do
    let supplied = "模型 🌱 \"segment\"\\sub\n\t" :: Text
        expected = LBS.fromStrict (encodeUtf8 "{\"model\":\"模型 🌱 \\\"segment\\\"\\\\sub\\n\\t\"}")
    case mkDeleteRequest supplied of
      Nothing -> expectationFailure "valid model unexpectedly rejected"
      Just request -> do
        deleteModelName request `shouldBe` supplied
        encodeDeleteRequest request `shouldBe` expected
  it "accepts only an empty body after transport accepts the status" $ do
    decodeDeleteSuccessBody "" `shouldBe` Right ()
    decodeDeleteSuccessBody "{\"status\":\"success\"}" `shouldBe` Left UnexpectedDeleteBody

  generateSpec
  chatSpec
  nativeSpec

  describe "pure blob digest syntax" $ do
    it "accepts and canonicalizes 64 hex digits" $ do
      let upper = "sha256:" <> LBS.toStrict (LBS.replicate 64 65)
      -- ASCII A, preserving exactly 64 canonical lower-case digits.
      case parseBlobDigest (decodeUtf8 upper) of
        Left problem -> expectationFailure problem
        Right digest -> blobDigestText digest `shouldBe` ("sha256:" <> Text.replicate 64 "a")
    it "rejects malformed length, prefix, characters and surrounding whitespace" $ do
      let valid = Text.replicate 64 "a"
      mapM_ (\candidate -> parseBlobDigest candidate `shouldBe`
        Left "expected sha256: followed by 64 hexadecimal digits")
        ["", "sha256:", "SHA256:" <> valid, "sha256:" <> Text.replicate 63 "a",
         "sha256:" <> Text.replicate 65 "a", "sha256:" <> Text.replicate 63 "a" <> "g",
         " sha256:" <> valid, "sha256:" <> valid <> " "]

    it "matches the frozen pre-extraction ASCII SHA-256 parser across deterministic adversarial inputs" $ do
      let valid = Text.replicate 64 "a"
          upper = Text.replicate 64 "F"
          mixed = Text.concat (concat (replicate 32 ["a", "F"]))
          success = ["sha256:" <> valid, "sha256:" <> upper, "sha256:" <> mixed,
                     "sha256:" <> Text.replicate 64 "0", "sha256:" <> Text.replicate 64 "9",
                     "sha256:" <> Text.replicate 64 "A", "sha256:" <> Text.replicate 64 "f"]
          failures = ["", "sha256:", "SHA256:" <> valid, "sha256:" <> Text.replicate 63 "a",
                      "sha256:" <> Text.replicate 65 "a", "sha256:" <> valid <> " ",
                      " sha256:" <> valid, "sha256:" <> Text.replicate 63 "a" <> "g",
                      "sha256:" <> Text.replicate 63 "a" <> "\NUL",
                      "sha256:" <> Text.replicate 63 "a" <> "９",
                      "sha256:" <> Text.replicate 63 "a" <> "𝟡",
                      "sha256:" <> Text.replicate 63 "a" <> "é",
                      "sha256:" <> Text.replicate 63 "a" <> "١"]
          -- Every ASCII value in the first position and every position
          -- of a bad-character mutation, including embedded NUL.
          mutations =
            [ "sha256:" <> Text.singleton (chr c) <> Text.replicate 63 "a"
            | c <- [0..127] ] ++
            [ "sha256:" <> Text.replicate n "a" <> "g" <> Text.replicate (63 - n) "a"
            | n <- [0..63] ]
          corpus = success ++ failures ++ mutations
      mapM_ (\candidate -> do
        let actual = fmap blobDigestText (parseBlobDigest candidate)
            expected = originalBlobDigest candidate
        actual `shouldBe` expected) corpus
      all (not . isLeft . originalBlobDigest) success `shouldBe` True
      all (isLeft . originalBlobDigest) failures `shouldBe` True

-- Frozen blob-digest compatibility oracle for the legacy API.
-- Keep it independent of the implementation under test; any intended grammar
-- changes must be reviewed as a separate behavior change.
originalBlobDigest :: Text -> Either String Text
originalBlobDigest text
  | Just hex <- Text.stripPrefix "sha256:" text
  , Text.length hex == 64
  , Text.all isHex hex = Right ("sha256:" <> Text.toLower hex)
  | otherwise = Left "expected sha256: followed by 64 hexadecimal digits"
  where
    isHex c = ('0' <= c && c <= '9') || ('a' <= c && c <= 'f') || ('A' <= c && c <= 'F')

generateSpec :: Spec
generateSpec = describe "Ollama.Generate" $ do
  it "pins the request method, path, media type and only successful status" $
    (generateMethod, generatePath, generateContentType, generateSuccessStatus)
      `shouldBe` ("POST", "/api/generate", "application/json", 200)

  it "preserves raw object bytes, explicit switches and integer request fields" $ do
    model <- maybe (fail "fixture model") pure (mkModel " m ")
    let rawObject = "{ \"large\":1e18446744073709551617, \"zero\":-0.00E+09 }"
    validated <- either fail pure (validateObject (" \r\n" <> rawObject <> "\t"))
    let request = (mkGenerateRequest model "p" "omitted" False)
          { requestRaw = Just True
          , requestThink = Just False
          , requestFormat = Just (SchemaFormat validated)
          , requestKeepAlive = Just UnloadImmediately
          , requestOptions = Just validated
          , requestLogprobs = Just (Logprobs (Just 18446744073709551617))
          }
    encodeGenerateRequest request `shouldBe`
      ("{\"model\":\" m \",\"prompt\":\"p\",\"stream\":false,\"think\":false,\"raw\":true,\"format\":"
        <> LBS.fromStrict rawObject <> ",\"keep_alive\":0,\"options\":"
        <> LBS.fromStrict rawObject <> ",\"logprobs\":true,\"top_logprobs\":18446744073709551617}")

  it "checks numeric work before duplicate keys and schema, even for ignored fields" $ do
    let record = "{\"done\":true,\"done\":false,\"unknown\":1e" <> Char8.replicate 65 '0' <> "}"
    decodeGenerateResponse record `shouldBe` Left "JSON exponent digit limit exceeded (64)"
    decodeGenerateResponse "{\"done\":true,\"\\u0064one\":false,\"response\":0}"
      `shouldBe` Left "duplicate JSON key: \"done\""

  it "distinguishes provider errors from mixed and malformed records" $ do
    decodeGenerateResponse "{\"error\":\"fixture failure\",\"ignored\":1}"
      `shouldBe` Right (ProviderError "fixture failure")
    decodeGenerateResponse "{\"error\":\"fixture failure\",\"done\":null}"
      `shouldBe` Left "Error in $: Ollama error object contains generation fields"
    decodeGenerateResponse "{\"response\":\"\",\"done\":true,\"thinking\":null}" `shouldSatisfy` isLeft

  it "projects out-of-range optional numbers while retaining terminal evidence" $ do
    let record = "{\"response\":\"ok\",\"done\":true,\"eval_count\":1e18446744073709551617,"
          <> "\"prompt_eval_count\":0e18446744073709551617}"
    details <- either fail (either (fail . Text.unpack) pure) (decodeDetailedResponse True True record)
    (responseMetadata details >>= evalCount) `shouldBe` Nothing
    (responseMetadata details >>= promptEvalCount) `shouldBe` Just 0
    validateGenerateCompletion (Just (responseChunk details)) `shouldBe` Right ()

  it "requires a decoded done bit, including when text is empty or a progress record has a reason" $ do
    validateGenerateCompletion Nothing `shouldBe` Left GenerateIncomplete
    completionOf "{\"response\":\"partial\",\"done\":false,\"done_reason\":\"stop\"}"
      `shouldBe` Right (Left GenerateIncomplete)
    completionOf "{\"response\":\"\",\"done\":true,\"done_reason\":\"\"}"
      `shouldBe` Right (Right ())

  let replay args = args { QC.replay = Just (mkQCGen 10201, 0), QC.maxSuccess = 200
                         , QC.maxSize = 40, QC.maxShrinks = 200 }
  modifyArgs replay $
    it "uses only the decoded done bit for completion across valid record contents" $
      QC.property $ \done rendered thought reason ->
        let record = LBS.toStrict $ encode $ object
              (["response" .= Text.pack rendered, "done" .= done]
                ++ maybe [] (\value -> ["thinking" .= Text.pack value]) thought
                ++ maybe [] (\value -> ["done_reason" .= Text.pack value]) reason)
            expected = if done then Right () else Left GenerateIncomplete
         in completionOf record QC.=== Right expected

completionOf :: ByteString -> Either String (Either GenerateIncomplete ())
completionOf record = do
  result <- decodeGenerateResponse record
  case result of
    ProviderError problem -> Left (Text.unpack problem)
    Generated chunk -> Right (validateGenerateCompletion (Just chunk))

chatSpec :: Spec
chatSpec = describe "Ollama.Chat" $ do
  it "pins the request method, path, media type and only successful status" $
    (chatMethod, chatPath, chatContentType, chatSuccessStatus)
      `shouldBe` ("POST", "/api/chat", "application/json", 200)

  it "encodes ordered messages and preserves UTF-8, images and original JSON numbers" $ do
    model <- maybe (fail "fixture model") pure (mkModel " m ")
    let raw = "{ \"wide\":1e18446744073709551617, \"zero\":-0.00E+09 }"
    checked <- either fail pure (validateObject (" \r\n" <> raw <> "\t"))
    let request = (mkChatRequest model
          [SystemMessage "", UserMessage "λ" ["AP8="], AssistantMessage "\ESC", UserMessage "next" []] False)
          { chatThink = Just False
          , chatFormat = Just (SchemaFormat checked)
          , chatKeepAlive = Just KeepIndefinitely
          , chatOptions = Just checked
          , chatLogprobs = Just (Logprobs (Just 18446744073709551617))
          }
    encodeChatRequest request `shouldBe`
      (LBS.fromStrict (encodeUtf8
        ("{\"model\":\" m \",\"messages\":[{\"role\":\"system\",\"content\":\"\"},"
          <> "{\"role\":\"user\",\"content\":\"λ\",\"images\":[\"AP8=\"]},"
          <> "{\"role\":\"assistant\",\"content\":\"\\u001b\"},{\"role\":\"user\",\"content\":\"next\"}],"
          <> "\"stream\":false,\"think\":false,\"format\":"))
        <> LBS.fromStrict raw <> ",\"keep_alive\":-1,\"options\":" <> LBS.fromStrict raw
        <> ",\"logprobs\":true,\"top_logprobs\":18446744073709551617}")

  it "checks numeric work before duplicate keys, and duplicate keys before the Chat schema" $ do
    let record = "{\"done\":true,\"done\":false,\"ignored\":1e" <> Char8.replicate 65 '0' <> "}"
    decodeChatResponse False False record `shouldBe` Left "JSON exponent digit limit exceeded (64)"
    decodeChatResponse False False "{\"message\":{\"role\":0,\"\\u0072ole\":\"assistant\"},\"done\":true}"
      `shouldBe` Left "duplicate JSON key: \"role\""

  it "distinguishes provider errors, mixed records, invalid roles and unexpected tool calls" $ do
    let decode = decodeChatResponse False False
    decode "{\"error\":\"fixture failure\"}" `shouldBe` Right (ChatProviderError "fixture failure")
    decode "{\"error\":\"fixture failure\",\"message\":null}"
      `shouldBe` Left "Error in $: Ollama error object contains chat fields"
    decode "{\"message\":{\"role\":\"user\",\"tool_calls\":[{}]},\"done\":true}"
      `shouldBe` Left "Error in $: Unexpected Ollama tool calls"
    decode "{\"message\":{\"role\":\"user\",\"tool_calls\":[]},\"done\":true}"
      `shouldBe` Left "Error in $: Expected Ollama assistant message"
    mapM_ (\message -> decode ("{\"message\":" <> message <> ",\"done\":true}") `shouldSatisfy` isLeft)
      [ "{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":null}"
      , "{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":{}}"
      , "{\"role\":\"assistant\",\"content\":\"\",\"thinking\":null}"
      ]

  it "requires a done bit, permits empty terminal content and only projects metrics at completion" $ do
    let message = "{\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[]}"
        numeric = ",\"eval_count\":1e18446744073709551617,\"prompt_eval_count\":0e18446744073709551617}"
        decode bytes = either fail pure (decodeChatResponse False True bytes)
    progress <- decode (message <> ",\"done\":false,\"done_reason\":\"stop\"" <> numeric)
    terminal <- decode (message <> ",\"done\":true" <> numeric)
    validateChatCompletion Nothing `shouldBe` Left ChatIncomplete
    case (progress, terminal) of
      (ChatReply partial, ChatReply final) -> do
        validateChatCompletion (Just partial) `shouldBe` Left ChatIncomplete
        validateChatCompletion (Just final) `shouldBe` Right ()
        chatResponseMetadata partial `shouldBe` Nothing
        (chatResponseMetadata final >>= evalCount) `shouldBe` Nothing
        (chatResponseMetadata final >>= promptEvalCount) `shouldBe` Just 0
      _ -> expectationFailure "expected Chat replies"


nativeSpec :: Spec
nativeSpec = describe "remaining native contracts as a standalone package" $ do
  it "pins every shared endpoint's method, path, content type and accepted status" $ do
    let endpoints =
          [ (generateEndpoint, "POST", "/api/generate")
          , (SystemOne.systemOneEndpoint, "POST", "/v1/systemone")
          , (Embed.embedEndpoint, "POST", "/api/embed")
          , (Models.modelsEndpoint, "GET", "/api/tags")
          , (Models.runningEndpoint, "GET", "/api/ps")
          , (Models.showEndpoint, "POST", "/api/show")
          , (Account.usageEndpoint, "GET", "/api/usage")
          , (Account.balanceEndpoint, "GET", "/api/balance")
          , (Native.versionEndpoint, "GET", "/api/version")
          , (Native.copyEndpoint, "POST", "/api/copy")
          , (Native.createEndpoint, "POST", "/api/create")
          , (Native.transferEndpoint Native.Pull, "POST", "/api/pull")
          , (Native.transferEndpoint Native.Push, "POST", "/api/push")
          , (Web.searchEndpoint, "POST", "/api/web_search")
          , (Web.fetchEndpoint, "POST", "/api/web_fetch")
          ]
    forM_ endpoints $ \(endpoint, method, path) ->
      (endpointMethod endpoint, endpointPath endpoint, endpointContentType endpoint, endpointSuccessStatus endpoint)
        `shouldBe` (method, path, "application/json", 200)
    (cloudScheme cloudOrigin, cloudHost cloudOrigin, cloudPort cloudOrigin, cloudAuthorization)
      `shouldBe` ("https", "ollama.com", 443, BearerRequired)
    blobCheckMethod `shouldBe` "HEAD"
    blobUploadMethod `shouldBe` "POST"
    blobContentType `shouldBe` "application/octet-stream"
    blobPresenceStatuses `shouldBe` [(200, BlobPresent), (404, BlobAbsent)]
    blobUploadStatuses `shouldBe` [(200, BlobExisting), (201, BlobCreated)]
    decodeBlobSuccessBody "" `shouldBe` Right ()
    decodeBlobSuccessBody "{}" `shouldBe` Left UnexpectedBlobBody

  it "binds the wire upload path to canonical references in both create maps" $ do
    model <- maybe (fail "invalid fixture model") pure (mkModel " fixture ")
    let input = "sha256:" <> Text.replicate 32 "Ab"
        reference = encodeUtf8 input
        config = "{\"files\":{\"file\":\"" <> reference <> "\"},"
              <> "\"parameters\":{\"number\":-0.00E+067},\"draft_files\":{\"draft\":\"" <> reference <> "\"}}"
    digest <- either fail pure (parseBlobDigest input)
    create <- either fail pure (Native.parseCreateConfig config)
    let canonical = encodeUtf8 (blobDigestText digest)
    blobPath digest `shouldBe` "/api/blobs/" <> canonical
    LBS.toStrict (Native.encodeCreate model Nothing create) `shouldBe`
      ("{\"model\":\" fixture \",\"files\":{\"file\":\"" <> canonical <> "\"},"
        <> "\"parameters\":{\"number\":-0.00E+067},\"draft_files\":{\"draft\":\"" <> canonical <> "\"}}")

  it "keeps lifecycle terminal evidence and exact/error JSON separate" $ do
    let success = " { \"status\" : \"success\", \"unknown\": -0.0e+2 } "
        malformed = ["{\"error\":42}", "{\"status\":\"success\",\"status\":\"working\"}",
          "{\"status\":\"success\",\"huge\":1e99999999999999999999}",
          "{\"status\":\"\255\"}"]
    fmap (fmap (\result -> (Native.completeProgress (replyValue result), replyBytes result)))
      (Native.decodeProgress success) `shouldBe` Right (Right (True, success))
    fmap (fmap (Native.completeProgress . replyValue))
      (Native.decodeProgress "{\"status\":\"working\"}") `shouldBe` Right (Right False)
    Native.decodeProgress "{\"error\":\"provider\"}" `shouldBe` Right (Left "provider")
    forM_ malformed $ \bytes -> Native.decodeProgress bytes `shouldSatisfy` isLeft
    Native.decodeCopy "" `shouldBe` Right (Right Nothing)
    Native.decodeCopy " " `shouldSatisfy` isLeft

  it "interprets one singular image across records and rejects missing or repeated images" $ do
    let progress = Image.ImageProgress Nothing Nothing
        partial = Image.ImageFrame False progress (Just "image")
        terminal = Image.ImageFrame True progress Nothing
        extra = Image.ImageFrame True progress (Just "extra")
    Image.gatherImage Nothing partial `shouldBe` Right (Just "image")
    Image.completeImage (Just "image") terminal `shouldBe` Right "image"
    Image.completeImage Nothing terminal `shouldBe` Left Image.MissingImage
    Image.completeImage Nothing partial `shouldBe` Left Image.MissingImage
    Image.completeImage (Just "image") extra `shouldBe` Left Image.MultipleImages

  let imageLimit = 16 * 1024 * 1024
      atLimit = BS.replicate imageLimit 97
      invalidImages = [BS.empty, BS.snoc atLimit 97]

  it "checks accumulated bytes at the image assembly boundary" $ do
    terminal <- either fail (either (fail . Text.unpack) (pure . replyValue))
      (Image.decodeImageFrame "{\"done\":true}")
    let gather bytes = fmap (fmap BS.length) (Image.gatherImage (Just bytes) terminal)
        complete bytes = fmap BS.length (Image.completeImage (Just bytes) terminal)
    map gather invalidImages `shouldBe` replicate 2 (Left Image.MissingImage)
    map complete invalidImages `shouldBe` replicate 2 (Left Image.MissingImage)
    gather atLimit `shouldBe` Right (Just imageLimit)
    complete atLimit `shouldBe` Right imageLimit

  it "checks caller-constructed frame bytes at the image assembly boundary" $ do
    let frame done bytes = Image.ImageFrame done (Image.ImageProgress Nothing Nothing) (Just bytes)
        gather bytes = fmap (fmap BS.length) (Image.gatherImage Nothing (frame False bytes))
        complete bytes = fmap BS.length (Image.completeImage Nothing (frame True bytes))
    map gather invalidImages `shouldBe` replicate 2 (Left Image.MissingImage)
    map complete invalidImages `shouldBe` replicate 2 (Left Image.MissingImage)
    gather atLimit `shouldBe` Right (Just imageLimit)
    complete atLimit `shouldBe` Right imageLimit

  it "validates embedding dimensions and preserves valid request bytes" $ do
    model <- maybe (fail "invalid fixture model") pure (mkModel "fixture")
    let encodeDimensions dimensions = Embed.encodeEmbed <$>
          Embed.mkEmbedRequest model (Embed.SingleInput "input") True dimensions Nothing Nothing
    forM_ [0, -1, minBound] $ \dimensions ->
      encodeDimensions (Just dimensions) `shouldBe` Left "embedding dimensions must be positive"
    encodeDimensions Nothing `shouldBe`
      Right "{\"model\":\"fixture\",\"input\":\"input\",\"truncate\":true}"
    encodeDimensions (Just 1) `shouldBe`
      Right "{\"model\":\"fixture\",\"input\":\"input\",\"truncate\":true,\"dimensions\":1}"
    encodeDimensions (Just maxBound) `shouldBe`
      Right "{\"model\":\"fixture\",\"input\":\"input\",\"truncate\":true,\"dimensions\":9223372036854775807}"

  it "serializes all usage range and scope combinations with the exact ordered query" $
    forM_ [(Account.Hours24, "24h"), (Account.Days7, "7d"), (Account.Days30, "30d")] $ \(range, r) ->
      forM_ [(Account.Self, "self"), (Account.Team, "team")] $ \(scope, who) ->
        forM_ [(False, ""), (True, "&group_by=model")] $ \(grouped, suffix) ->
          Account.encodeUsageQuery (Account.UsageQuery range scope grouped)
            `shouldBe` "?range=" <> r <> "&scope=" <> who <> suffix
