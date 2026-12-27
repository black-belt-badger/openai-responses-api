{-# LANGUAGE OverloadedStrings #-}
module WireSpec (spec) where

import Data.Aeson
import qualified Data.Text as T
import OpenAI.Responses.API
import Test.Hspec
import Test.QuickCheck

spec :: Spec
spec = do
  it "encodes model and input strings" $ property $ \m i ->
    let modelName = T.pack m
        prompt = T.pack i
    in decode (encode (TextRequest modelName prompt)) == Just (object ["model" .= modelName, "input" .= prompt])
  it "extracts ordered text alongside non-text output" $
    eitherDecode "{\"id\":\"r\",\"output\":[{\"type\":\"reasoning\"},{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"one\"},{\"type\":\"refusal\"},{\"type\":\"output_text\",\"text\":\"two\"}]}]}" `shouldBe` Right (TextResponse "r" ["one","two"])
