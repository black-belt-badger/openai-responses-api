{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, eitherDecodeStrict')
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B
import OpenAI.Batch.JSONL (CustomId(..), InputRow(..), decodeInputs, encodeInputs)
import qualified OpenAI.Responses as R
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath ((</>))

main :: IO ()
main = do
  args <- getArgs
  case args of
    [sourcePath, goldenPath, scratch] -> replay sourcePath goldenPath scratch
    _ -> die "usage: replay SOURCE GOLDEN SCRATCH"

replay :: FilePath -> FilePath -> FilePath -> IO ()
replay sourcePath goldenPath scratch = do
  source <- BS.readFile sourcePath
  golden <- BS.readFile goldenPath
  roundTrip <- require "decode/encode" (decodeInputs source >>= encodeInputs)
  typed <- require "typed encode" $ encodeInputs
    [ InputRow (CustomId "blue") (R.textCreate "fixture" "blue?")
    , InputRow (CustomId "green") (R.textCreate "fixture" "green?")
    ]
  compareBytes golden True "decode-encode.jsonl" roundTrip
  compareBytes golden True "typed-encode.jsonl" typed

  case B.split '\n' golden of
    [blue, green, end] | not (BS.null blue || BS.null green) && BS.null end -> do
      compareBytes golden False "reordered-keys.jsonl" source
      compareBytes golden False "missing-final-lf.jsonl" (blue <> "\n" <> green)
      compareBytes golden False "swapped-rows.jsonl" (B.unlines [green, blue])
    _ -> die "expected two LF-terminated encoder rows"

  sourceValues <- require "source JSON" (values source)
  goldenValues <- require "encoder JSON" (values golden)
  unless (sourceValues == goldenValues) $
    die "key-order control changed ordered JSON values"
  putStrLn "Reordered keys preserve ordered JSON values, including POST /v1/responses."
  where
    compareBytes expected shouldMatch name bytes = do
      BS.writeFile (scratch </> name) bytes
      unless ((bytes == expected) == shouldMatch) $
        die (name ++ ": unexpected exact comparison result")
      putStrLn (name ++ if shouldMatch then ": exact match" else ": exact comparison rejected mutation")

values :: BS.ByteString -> Either String [Value]
values = traverse eitherDecodeStrict' . B.lines

require :: Show e => String -> Either e a -> IO a
require label = either (die . ((label ++ ": ") ++) . show) pure
