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
    eitherDecode "{\"id\":\"r\",\"output\":[{\"type\":\"reasoning\"},{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"one\"},{\"type\":\"future_kind\"},{\"type\":\"output_text\",\"text\":\"two\"}]}]}" `shouldBe` Right (TextResponse "r" ["one","two"])
  it "preserves refusals alongside text" $
    eitherDecode "{\"id\":\"r\",\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"a\"},{\"type\":\"refusal\",\"refusal\":\"declined\"}]}]}" `shouldBe`
      Right (Response "r" Completed [Answer "a", Refusal "declined"])
  it "keeps partial text and the reason for an incomplete response" $
    eitherDecode "{\"id\":\"r\",\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"max_output_tokens\"},\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"partial\"}]}]}" `shouldBe`
      Right (Response "r" (Incomplete (Just "max_output_tokens")) [Answer "partial"])
  it "preserves a failed response's service error" $
    eitherDecode "{\"id\":\"r\",\"status\":\"failed\",\"error\":{\"code\":\"server_error\",\"message\":\"failed upstream\"},\"output\":[]}" `shouldBe`
      Right (Response "r" (Failed (Just (ServiceError (Just "server_error") "failed upstream"))) [])
  it "prevents the text-only projection from reporting refused or partial output as success" $ do
    let rejected r = case completedText r of Left _ -> True; Right _ -> False
    Response "r" Completed [Refusal "declined"] `shouldSatisfy` rejected
    Response "r" (Incomplete Nothing) [Answer "part"] `shouldSatisfy` rejected
