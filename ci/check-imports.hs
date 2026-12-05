{-# LANGUAGE PatternSynonyms #-}

module Main (main) where

import Control.Monad (forM_, unless)
import Control.Monad.IO.Class (liftIO)
import GHC (getSessionDynFlags, moduleNameString, runGhc)
import GHC.Data.FastString (mkFastString)
import GHC.Data.StringBuffer (hGetStringBuffer)
import GHC.Driver.Config.Parser (initParserOpts)
import GHC.Driver.Session (DynFlags, Language (Haskell2010), lang_set, parseDynamicFilePragma)
import GHC.Hs
  ( GhcPs, HsDecl (AnnD, ForD, SpliceD), HsModule (hsmodDecls, hsmodImports)
  , IE (IEThingAbs, IEThingAll, IEThingWith, IEVar), IEWildcard (NoIEWildcard)
  , ImportDecl (..), ImportListInterpretation (Exactly), IsBootInterface (NotBoot)
  , LIE, LIEWrappedName, ieWrappedName
  )
import GHC.Parser (parseModule)
import GHC.Parser.Header (getOptions)
import GHC.Parser.Lexer (P (unP), getPsErrorMessages, initParserState, pattern POk)
import GHC.Types.Error (isEmptyMessages)
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.PkgQual (RawPkgQual (NoRawPkgQual))
import GHC.Types.SrcLoc (mkRealSrcLoc, unLoc)
import System.Environment (getArgs)
import System.Exit (die)

-- Only names used by the pure library are allowed. A child is written
-- Parent.child, and Parent(..) is reserved for the reviewed in-package types.
allowedImports :: [(String, String)]
allowedImports =
  [ ("Control.Monad", "unless when")
  , ("Data.Aeson",
      ".: .:! .:? .= Encoding FromJSON FromJSON.parseJSON Key Object ToJSON ToJSON.toEncoding \
      \Value Value.Array Value.Bool Value.Null Value.Object Value.String eitherDecodeStrict' encode object toEncoding \
      \withArray withObject withText")
  , ("Data.Aeson.Decoding.ByteString", "bsToTokens")
  , ("Data.Aeson.Decoding.Tokens",
      "Number Number.NumDecimal Number.NumInteger Number.NumScientific \
      \TkArray TkArray.TkArrayEnd TkArray.TkArrayErr TkArray.TkItem \
      \TkRecord TkRecord.TkPair TkRecord.TkRecordEnd TkRecord.TkRecordErr \
      \Tokens Tokens.TkArrayOpen Tokens.TkErr Tokens.TkLit Tokens.TkNumber Tokens.TkRecordOpen Tokens.TkText")
  , ("Data.Aeson.Encoding", "Encoding Series encodingToLazyByteString list pair pairs unsafeToEncoding")
  , ("Data.Aeson.Key", "Key fromText toText")
  , ("Data.Aeson.KeyMap",
      "KeyMap elems empty fromList insert keys lookup mapMaybe member null size toAscList toList traverseWithKey")
  , ("Data.Aeson.Types", "<?> JSONPathElement JSONPathElement.Key Pair Parser parseEither parseJSON parseMaybe")
  , ("Data.ByteString", "ByteString concat copy drop dropEnd elemIndex empty isPrefixOf length null take")
  , ("Data.ByteString.Base64", "decode encode")
  , ("Data.ByteString.Builder", "byteString")
  , ("Data.ByteString.Char8", "all dropWhile dropWhileEnd pack readInt64 takeWhile uncons")
  , ("Data.ByteString.Lazy", "ByteString drop fromStrict length take toStrict")
  , ("Data.Char", "isHexDigit isSpace toLower")
  , ("Data.Fixed", "mod'")
  , ("Data.Foldable", "foldl' traverse_")
  , ("Data.Int", "Int64")
  , ("Data.List.NonEmpty", "NonEmpty length toList")
  , ("Data.Maybe", "fromMaybe mapMaybe")
  , ("Data.Scientific", "Scientific base10Exponent coefficient normalize toBoundedInteger toRealFloat")
  , ("Data.Text",
      "Text all append breakOn breakOnEnd drop dropAround filter isInfixOf isPrefixOf isSuffixOf length null \
      \pack span splitOn strip stripPrefix stripSuffix take toCaseFold toLower unpack")
  , ("Data.Text.Encoding", "decodeUtf8 decodeUtf8' encodeUtf8")
  , ("Data.Time",
      "LocalTime LocalTime.localTimeOfDay NominalDiffTime TimeOfDay TimeOfDay.todSec UTCTime ZonedTime \
      \ZonedTime.ZonedTime addDays diffUTCTime localTimeToUTC toGregorian utc utctDay utctDayTime zonedTimeToUTC")
  , ("Data.Time.Format.ISO8601",
      "calendarFormat iso8601ParseM localTimeFormat parseFormatExtension timeOfDayFormat withUTCDesignator zonedTimeFormat")
  , ("Data.Word", "Word8 Word64")
  , ("Network.URI", "URI URI.uriAuthority URI.uriScheme URIAuth URIAuth.uriRegName URIAuth.uriUserInfo parseURI")
  , ("Numeric.Natural", "Natural")
  , ("Ollama.Account",
      "Balance Balance(..) Included(..) LegacyLimit(..) Period(..) Usage Usage(..) UsageBucket(..) UsageMetrics(..) \
      \UsageQuery UsageQuery(..) UsageRange(..) UsageScope(..) UsageSummary(..) balanceEndpoint decodeBalance \
      \decodeUsage encodeUsageQuery usageEndpoint")
  , ("Ollama.BlobDigest",
      "BlobDigest BlobPresence BlobPresence(..) BlobUpload BlobUpload(..) blobCheckMethod blobContentType \
      \blobDigestText blobPath blobPresenceStatuses blobUploadMethod blobUploadStatuses parseBlobDigest")
  , ("Ollama.Chat", "chatEndpoint")
  , ("Ollama.Delete",
      "DeleteRequest deleteContentType deleteMethod deletePath deleteSuccessStatus encodeDeleteRequest mkDeleteRequest")
  , ("Ollama.Embed", "embedEndpoint legacyEmbeddingsEndpoint")
  , ("Ollama.Generate", "generateEndpoint")
  , ("Ollama.GenerationFields",
      "KeepAlive KeepAlive(..) Logprob Logprob(..) Logprobs Logprobs(..) RequestFormat RequestFormat(..) \
      \ResponseMetadata TokenProbability TokenProbability(..) field formatField keepAliveField \
      \optional optionsField parseLogprobs parseMetadata probabilityFields")
  , ("Ollama.Internal.CheckedJSON", "checkStructure decodeChecked jsonSpace scanNumbers validateDocument")
  , ("Ollama.Internal.ExactJSON", "JSONStep(..) decodeExact rewriteExactObject validateWireValues")
  , ("Ollama.Internal.JSONEndpoint",
      "JSONEndpoint endpointContentType endpointMethod endpointPath endpointSuccessStatus getJSON postJSON")
  , ("Ollama.Internal.NativeDecision",
      "NativeSystemOneRequest NativeSystemOneReply(..) NativeSystemOneAnswer(..) nativeSystemOneRequest nativeSystemOneFromRequest \
      \decodeNativeSystemOne encodeNativeSystemOne")
  , ("Ollama.Internal.NativeInference",
      "decodeChat decodeChatReply decodeGenerate decodeGenerateReply encodeChat encodeGenerate")
  , ("Ollama.Internal.NativeModels",
      "DiscoveryField(..) DiscoveryThinking(..) ShowDescription(..) ShowDetails(..) \
      \ShowDiscoveryDescription(..) ShowDiscoveryManifest(..) ShowDiscoveryResult(..) ShowInput(..) \
      \ShowManifest(..) ShowManifestDescription(..) ShowManifestsResult(..) ShowResult(..) ShowSelection(..) \
      \TagDiscovery(..) ThinkingMode(..) decodeShowDiscovery decodeShowResult decodeTagsDiscovery defaultShowInput encodeShowInput \
      \NativeTag(..) NativeRunningModel(..) decodeNativeTags decodeNativePS")
  , ("Ollama.JSON", "CheckedObject jsonSpace objectEncoding optionalField optionalValue validateObject")
  , ("Ollama.Model", "Model mkModel modelText")
  , ("Ollama.Models",
      "AvailableModel AvailableModel(..) ModelDetails ModelDetails(..) RunningModel RunningModel(..) decodeModels decodeRunning modelsEndpoint \
      \runningEndpoint showEndpoint")
  , ("Ollama.Native",
      "CopyRequest(..) CopyStatus(..) CreateConfig Progress Progress.progressStatus Progress.progressDigest \
      \Progress.progressTotal Progress.progressCompleted ServerVersion(..) Transfer Transfer.Pull Transfer.Push \
      \completeProgress copyEndpoint createEndpoint decodeCopy decodeProgress decodeVersion encodeCopy encodeCreate \
      \encodeTransfer parseCreateConfig transferEndpoint versionEndpoint")
  , ("Ollama.Native.Contracts",
      "BlobDigest BlobPresence BlobUpload ChatFinal ChatFinal(..) ChatInput ChatOptions ChatOptions(..) ChatPart ChatPart(..) \
      \Destination Destination(..) EmbedInput EmbedInput(..) EmbedItem EmbedItem(..) EmbedMetrics EmbedMetrics(..) \
      \EmbedOptions EmbedOptions(..) EmbedRequest EmbedTarget EmbedTarget(..) Embeddings Embeddings(..) \
      \GenerateFinal GenerateFinal(..) GenerateInput GenerateOptions GenerateOptions(..) GeneratePart GeneratePart(..) \
      \InferenceOptions InferenceOptions(..) InferenceOptions.inferenceLogprobs InputError InputError(..) Logprob Logprob(..) \
      \InferenceControls InferenceControls(..) InferenceReply(..) defaultInferenceControls NonEmptyText \
      \NativeError(..) NativeGenerateFinal(..) NativeTag NativeRunningModel NativeSystemOneRequest NativeSystemOneReply \
      \NativeToolDefinition NativeToolDefinition(..) NativeToolFunction(..) \
      \LegacyEmbeddings(..) LegacyEmbeddingsRequest(..) \
      \MediaItem Message Message(..) Metrics Metrics(..) ProtocolError ProtocolError(..) Reply Role Role(..) \
      \TextInputs TextInputs(..) ThinkSetting ThinkSetting(..) TokenProbability TokenProbability(..) ToolCall ToolCall(..) \
      \ToolDefinition ToolDefinition(..) ToolResultRef ToolResultRef(..) UnexpectedStatus UnexpectedStatus(..) \
      \chatInputFields embedRequestFields generateInputFields mediaItemFields modelText nonEmptyTextValue \
      \AvailableModel Balance CopyRequest CopyStatus CreateConfig DeleteRequest FetchRequest FetchResult Model \
      \Progress PullInput(..) PushInput(..) RequestIdentity(..) RunningModel SearchRequest SearchResult \
      \ServerVersion ShowDiscoveryResult ShowInput ShowResult SystemOneRequest SystemOneResponse TagDiscovery Usage UsageQuery \
      \CloudStatus CloudStatus.CloudStatus ServerReadiness ServerReadiness.ServerReadiness ServerStatus ServerStatus.ServerStatus \
      \EncodedKeyError(..) ModelRecommendation(..) ModelRecommendations(..) RecommendationThinking(..) UserResponse(..)")
  , ("Ollama.Reply",
      "FixedFields(..) Reply ReplyDecoder WireTime decodeReply nonnegative optional parseWireTime \
      \replyBytes replyDocument replyFields replyValue utcTime")
  , ("Ollama.SystemOne",
      "Answer(..) Media Question(..) Questions State SystemOneKeepAlive SystemOneRequest SystemOneResponse SystemOneResponse(..) \
      \Usage(..) decodeSystemOneResponse encodeMedia encodeSystemOneRequest mkState mkSystemOneRequest parseKeepAlive parseQuestions \
      \parseStateJSON questionDefinitions systemOneEndpoint")
  , ("Ollama.Web",
      "FetchRequest FetchResult(..) SearchRequest SearchResult(..) decodeFetch decodeSearch encodeFetch encodeSearch \
      \fetchEndpoint mkFetchRequest mkSearchRequest searchEndpoint")
  , ("Prelude",
      "$ && * + ++ - . /= < <$ <$> <*> <= <> =<< == > >= >>= ^ || \
      \Bool Bool.False Bool.True Char Double Either Either.Left Either.Right Eq Int Integer Maybe Maybe.Just Maybe.Nothing \
      \Ordering Ordering.LT Show String abs all any compare const div dropWhile either elem fail fmap foldMap \
      \fromInteger id isInfinite length lookup map mapM_ max maxBound maybe mempty mod not null otherwise pure quot \
      \realToFrac reverse show snd toInteger traverse")
  , ("Text.Read", "readMaybe")
  ]

main :: IO ()
main = do
  args <- getArgs
  case args of
    libdir : paths@(_ : _) -> runGhc (Just libdir) $ do
      flags <- getSessionDynFlags
      liftIO (mapM_ (checkSource (lang_set flags (Just Haskell2010))) paths)
    _ -> die "Usage: check-imports GHC_LIBDIR FILE..."

checkSource :: DynFlags -> FilePath -> IO ()
checkSource baseFlags path = do
  source <- hGetStringBuffer path
  let reject message = die (path ++ ": " ++ message)
      (headerErrors, options) = getOptions (initParserOpts baseFlags) source path
      flags = map unLoc options
  unless (isEmptyMessages headerErrors) (reject "invalid module header")
  forM_ flags $ \flag ->
    unless (flag `elem` ["-XNoImplicitPrelude", "-XBangPatterns", "-XOverloadedStrings"])
      (reject ("unexpected source option " ++ flag))
  unless ("-XNoImplicitPrelude" `elem` flags) (reject "implicit Prelude")
  (fileFlags, _, _) <- parseDynamicFilePragma baseFlags options
  let location = mkRealSrcLoc (mkFastString path) 1 1
      state = initParserState (initParserOpts fileFlags) source location
  case unP parseModule state of
    POk parsed ast | isEmptyMessages (getPsErrorMessages parsed) -> do
      let hsModule = unLoc ast
      mapM_ (checkImport path . unLoc) (hsmodImports hsModule)
      forM_ (hsmodDecls hsModule) $ \declaration -> case unLoc declaration of
        ForD {} -> reject "foreign declaration"
        AnnD {} -> reject "annotation pragma"
        SpliceD {} -> reject "top-level splice"
        _ -> pure ()
    _ -> reject "invalid Haskell module"

checkImport :: FilePath -> ImportDecl GhcPs -> IO ()
checkImport path declaration = do
  let name = moduleNameString (unLoc (ideclName declaration))
      reject message = die (path ++ ": import " ++ name ++ ": " ++ message)
  case lookup name allowedImports of
    Nothing -> reject "module is outside the pure import allowlist"
    Just allowed -> case (ideclPkgQual declaration, ideclImportList declaration) of
      (NoRawPkgQual, Just (Exactly, items))
        | ideclSource declaration == NotBoot && not (ideclSafe declaration) ->
            let allowedNames = words allowed
            in forM_ (unLoc items) $ \item -> case importNames item of
                 Just names -> forM_ names $ \imported ->
                   unless (imported `elem` allowedNames)
                     (reject ("name is outside the pure import allowlist: " ++ imported))
                 Nothing -> reject "unsupported import item"
      _ -> reject "expected an explicit import list without package, source, or safe qualifiers"

importNames :: LIE GhcPs -> Maybe [String]
importNames item = case unLoc item of
  IEVar _ name _ -> Just [occurrence name]
  IEThingAbs _ name _ -> Just [occurrence name]
  IEThingAll _ name _ -> Just [occurrence name ++ "(..)"]
  IEThingWith _ name NoIEWildcard children _ ->
    let parent = occurrence name
    in Just (parent : [parent ++ "." ++ occurrence child | child <- children])
  _ -> Nothing
  where
    occurrence :: LIEWrappedName GhcPs -> String
    occurrence = occNameString . rdrNameOcc . ieWrappedName . unLoc
