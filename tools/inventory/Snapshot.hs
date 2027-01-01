{-# LANGUAGE OverloadedStrings #-}
module Snapshot (snapshot, schemaBytes, operations, indexPages, sourceChanges) where

import Control.Monad (unless)
import Data.Aeson (Value(..), eitherDecodeFileStrict', encode)
import qualified Data.Aeson.Key as K
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString.Lazy as B
import Data.Char (toUpper)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, stripPrefix, tails)
import qualified Data.Map.Strict as M
import Data.Maybe (mapMaybe)
import qualified Data.Text as T
import Inventory
import System.Exit (ExitCode(..), die)
import System.FilePath ((</>), takeFileName)
import System.IO (hClose, hGetLine)
import System.Process (CreateProcess(..), StdStream(..), createProcess, proc, waitForProcess)

members :: Value -> [(String, Value)]
members (Object o) = [(K.toString k,v) | (k,v) <- KM.toAscList o]
members _ = []

operations :: Value -> [(Key,Value)]
operations doc =
  [(("HTTP","v1",map toUpper m,normalize p),op)
  | ("paths",ps) <- members doc, (p,methods) <- members ps, (m,op) <- members methods
  , m `elem` ["get","post","delete","put","patch","head","options","trace"]]

refs :: Value -> [String]
refs (Object o) = concatMap visit (KM.toList o)
  where
    visit ("$ref", String s) = [T.unpack s]
    visit (_,v) = refs v
refs (Array xs) = concatMap refs xs
refs _ = []

-- Include every reachable component exactly once, including recursive types.
schemaBytes :: Value -> Value -> Either String B.ByteString
schemaBytes doc op = encode . (,) op <$> walk M.empty (refs op)
  where
    walk seen [] = Right seen
    walk seen (name:rest)
      | M.member name seen = walk seen rest
      | otherwise = do
          v <- resolve name
          walk (M.insert name v seen) (refs v ++ rest)
    resolve name = case stripPrefix "#/" name of
      Nothing -> Left ("external reference " ++ name)
      Just suffix -> descend doc (T.splitOn "/" (T.pack suffix))
    descend v [] = Right v
    descend (Object o) (k:ks) =
      let part = T.replace "~0" "~" (T.replace "~1" "/" k)
      in case KM.lookup (K.fromText part) o of
        Just v -> descend v ks
        Nothing -> Left ("missing reference component " ++ T.unpack part)
    descend _ _ = Left "invalid local reference"

sha :: B.ByteString -> IO String
sha bytes = do
  (Just input,Just output,_,child) <- createProcess (proc "sha256sum" [])
    {std_in=CreatePipe,std_out=CreatePipe}
  B.hPut input bytes
  hClose input
  line <- hGetLine output
  hClose output
  status <- waitForProcess child
  unless (status == ExitSuccess) (die "sha256sum failed")
  pure (take 64 line)

after :: String -> String -> Maybe String
after marker line = case mapMaybe (stripPrefix marker) (tails line) of
  first:_ -> Just first
  [] -> Nothing

type Endpoint = (String, Maybe (String, String))

indexPages :: String -> [Endpoint]
indexPages = mapMaybe page . lines
  where
    page line = do
      suffix <- after "](https://developers.openai.com/api/reference/resources/" line
      let slug = takeWhile (/= ')') suffix
      if "/methods/" `isInfixOf` slug || any (`isSuffixOf` slug) ["events.md","websocket.md","webhooks.md"]
        then Just (slug, endpoint suffix) else Nothing
    endpoint suffix = case words (dropWhile (/= ')') suffix) of
      ["):",m,p] | "/" `isPrefixOf` p -> Just (map toUpper m,normalize p)
      _ -> Nothing

sdkPages :: String -> [Endpoint]
sdkPages input =
  [("sdk:" ++ method ++ ":" ++ route, Nothing)
  | line <- lines input, Just suffix <- [after "title=\"" line]
  , [method,route] <- [words (takeWhile (/= '"') suffix)]
  , any (\root -> root == route || (root ++ "/") `isPrefixOf` route) ["/agents","/vaults"]]

snapshot :: FilePath -> [Row] -> IO [Row]
snapshot dir baseline = do
  doc <- either die pure =<< eitherDecodeFileStrict' (dir </> "new.json")
  pages <- indexPages <$> readFile (dir </> "reference")
  sdk <- sdkPages <$> readFile (dir </> "sdk")
  let entries = operations doc
      byKey = M.fromList entries
      catalog = M.fromList [(source r,r) | r <- baseline]
      fingerprint Nothing = pure "missing"
      fingerprint (Just value) = either die sha (schemaBytes doc value)
      capture (name,route) = case M.lookup name catalog of
        Nothing -> case route of
          Nothing -> pure (Row name "-" "unresolved" "unknown" "?" "?" name "-")
          Just (m,p) -> do
            let row = Row name "-" "unresolved" "HTTP" "v1" m p "-"
            hash <- fingerprint (M.lookup (key row) byKey)
            pure row {digest=hash}
        Just known -> do
          -- Prefer an explicit index route over the reviewed fallback mapping.
          let r = case route of
                Just (m,p) -> known {verb=m,path=p}
                Nothing -> known
              op = M.lookup (key r) byKey
              status
                | evidence r == "removed" = "unresolved"
                | evidence r == "retired", Just value <- op
                , lookup "deprecated" (members value) /= Just (Bool True) = "unresolved"
                | otherwise = evidence r
          hash <- case transport r of
            "HTTP" -> fingerprint op
            "sdk" -> sha (encode name)
            _ -> sha =<< B.readFile (dir </> map flatten name)
          pure r {digest=hash, evidence=status}
  unless (length entries == M.size byKey) (die "duplicate normalized OpenAPI operation")
  observed <- traverse capture (pages ++ sdk)
  -- A reviewer marks a disappeared retired page removed in the catalog.
  -- Carry its last fingerprint only while the page remains absent.
  let present = groups source observed
      history = [r | r <- baseline, evidence r == "removed", M.notMember (source r) present]
  pure (observed ++ history)
  where
    flatten '/' = '_'
    flatten c = c

-- Even a prose-only change or an SDK addition outside the tracked namespaces
-- requires review. Never fetch a URL or run instructions from the snapshot.
sourceChanges :: FilePath -> IO [String]
sourceChanges dir = do
  entries <- map fields . lines <$> readFile "sources.tsv"
  let names = [name | [_,name,_] <- entries]
  unless (not (null names) && length names == M.size (M.fromList [(n,()) | n <- names]))
    (die "empty or duplicate source manifest")
  concat <$> traverse verify entries
  where
    verify [expected,name,url]
      | takeFileName name == name && not (null name) && "https://" `isPrefixOf` url = do
          actual <- sha =<< B.readFile (dir </> name)
          pure ["source changed " ++ name ++ " " ++ actual | expected /= actual]
    verify _ = die "invalid source manifest"
