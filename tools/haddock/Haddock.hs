{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE OverloadedStrings #-}

-- The staged Haddock 2.31 layout. Only parser-identified links are editable.
module Haddock (Page (..), Position, parsePage, dependencyAnchors, rewrite) where

import Control.DeepSeq (NFData)
import Control.Monad (guard, unless)
import Data.List (tails)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import GHC.Generics (Generic)
import Text.HTML.TagSoup
import Text.HTML.TagSoup.Tree (TagTree (..), flattenTree, tagTree, universeTree)

type Position = (Int, Int)
type Nodes = [TagTree Text]

data Page = Page
  { targets :: Set Text
  , links :: [(Position, Text)]
  , methods :: Map Position Text
  , exports :: Set Text
  , definedTypes :: Set Text
  } deriving (Generic, NFData)

-- TagSoup recovers even an opening tag cut off just after a quoted value.
-- A parser-only newline forces that EOF case through its warning path.
-- It changes neither existing positions nor the bytes used for rendering.
checkedTags :: Bool -> Text -> Either String [Tag Text]
checkedTags positions source = do
  let options = parseOptions{optTagPosition = positions, optTagWarning = True}
      tags = canonicalizeTags (parseTagsOptions options (T.snoc source '\n'))
      duplicate attrs = any repeated ["id", "name", "href", "class", "data-details-id"]
        where
          repeated key = length (filter ((== key) . fst) attrs) > 1
  case [warning | TagWarning warning <- tags] of
    warning : _ -> Left ("malformed HTML: " ++ T.unpack warning)
    [] -> pure ()
  unless (null [() | TagOpen _ attrs <- tags, duplicate attrs]) $
    Left "duplicate HTML attribute"
  pure tags

anchors :: [Tag Text] -> Set Text
anchors tags = Set.fromList
  [value | TagOpen tag attrs <- tags, (key, value) <- attrs
         , key == "id" || (tag == "a" && key == "name")]

dependencyAnchors :: Text -> Either String (Set Text)
dependencyAnchors = fmap anchors . checkedTags False

parsePage :: Text -> Either String Page
parsePage source = do
  tags <- checkedTags True source
  let nodes = universeTree (tagTree tags)
      hrefs = [h | TagOpen _ attrs <- tags, ("href", h) <- attrs]
      located = [((r,c), h) | TagPosition r c : TagOpen _ attrs : _ <- tails tags
                            , Just h <- [lookup "href" attrs]]
  unless (map snd located == hrefs && all (not . T.null) hrefs) $
    Left "empty, duplicate or unlocated href"
  unless (null [() | TagOpen "base" _ <- tags]) $ Left "unsupported base element"
  let headers = Map.fromListWith (++)
        [(key, [body]) | TagBranch "span" attrs body <- nodes, has "inst-left" attrs
                       , TagBranch "span" control _ <- body, has "instance" control
                       , Just key <- [lookup "data-details-id" control]]
      details = Map.fromListWith (+)
        [(key, 1 :: Int) | TagBranch "details" attrs _ <- nodes, Just key <- [lookup "id" attrs]]
      proofs =
        [(pos, url) | TagBranch "details" attrs body <- nodes
                    , Just key <- [lookup "id" attrs]
                    , Map.lookup key details == Just 1
                    , Just [header] <- [Map.lookup key headers]
                    , Just (cls,url) <- [classPage key header]
                    , TagBranch "div" section rows <- body, has "methods" section
                    , TagBranch "p" row children <- rows, has "src" row
                    , pos <- methodPair cls children]
  reexports <- moduleExports nodes
  pure Page
    { targets = anchors tags
    , links = located
    , methods = Map.fromList proofs
    , exports = Set.fromList reexports
    , definedTypes = Set.fromList
        [key | TagOpen "a" attrs <- tags, has "def" attrs, Just key <- [lookup "id" attrs]
             , "t:" `T.isPrefixOf` key]
    }

has :: Text -> [Attribute Text] -> Bool
has name attrs = maybe False (elem name . T.words) (lookup "class" attrs)

-- The head starts immediately after the control or the constraint arrow.
-- A constraint may corroborate this link but can never supply it.
classPage :: Text -> Nodes -> Maybe (Text, Text)
classPage key header = do
  ["i","id",_,cls,_] <- pure (T.splitOn ":" key)
  TagBranch "span" control _ : body <- pure (content header)
  guard (has "instance" control && all supported body)
  let arrow (TagLeaf (TagText t)) = "=>" `T.isInfixOf` t
      arrow _ = False
  signature <- case break arrow body of
    (_, []) -> pure body
    (_, TagLeaf (TagText t) : rest)
      | "=>" `T.isSuffixOf` T.stripEnd t, T.count "=>" t == 1
      , not (any arrow rest) -> pure rest
    _ -> Nothing
  TagBranch "a" attrs label : _ <- pure (dropWhile whitespace signature)
  guard (innerText (flattenTree label) == cls)
  href <- lookup "href" attrs
  let suffix = "#t:" <> cls
  url <- T.stripSuffix suffix href
  guard (and [other == href | TagBranch "a" link name <- body
                            , Just other <- [lookup "href" link]
                            , suffix `T.isSuffixOf` other || innerText (flattenTree name) == cls])
  pure (cls,url)
  where
    supported (TagLeaf (TagText _)) = True
    supported (TagBranch "a" _ _) = True
    supported _ = False
    whitespace (TagLeaf (TagText t)) = T.null (T.strip t)
    whitespace _ = False

content :: Nodes -> Nodes
content = filter (\node -> case node of
  TagLeaf (TagPosition _ _) -> False
  _ -> True)

-- The first and last links of one method signature must agree. Links
-- inside its argument and result types have no method provenance.
methodPair :: Text -> Nodes -> [Position]
methodPair cls children = case entries of
  (p, h, False, label) : rest
    | (q, same, True, "#") : _ <- reverse rest, same == h
    , label `elem` members cls
    , ("#v:" <> encodeName label) `T.isSuffixOf` h -> [p, q]
  _ -> []
  where
    -- A class page (notably Prelude) can document unrelated values too.
    members "Eq" = ["(==)", "(/=)"]
    members "Ord" = ["compare", "(<)", "(<=)", "(>)", "(>=)", "min", "max"]
    members "Show" = ["showsPrec", "show", "showList"]
    members "ToJSON" = ["toJSON", "toEncoding", "toJSONList", "toEncodingList", "omitField"]
    members "FromJSON" = ["parseJSON", "parseJSONList", "omittedField"]
    members _ = []
    encodeName label
      | "(" `T.isPrefixOf` label =
          T.concat ["-" <> T.pack (show (fromEnum c)) <> "-"
                   | c <- T.unpack label, c /= '(', c /= ')']
      | otherwise = label
    entries =
      [((r,c), h, has "selflink" attrs, innerText (flattenTree label))
      | TagLeaf (TagPosition r c) : TagBranch "a" attrs label : _ <- tails children
      , Just h <- [lookup "href" attrs]]

-- Only module declarations in the interface are evidence of re-export.
-- In particular, prose, the synopsis and ordinary signature links are not.
moduleExports :: Nodes -> Either String [Text]
moduleExports nodes = traverse declaration
  [children | TagBranch "div" attrs groups <- nodes, lookup "id" attrs == Just "interface"
            , TagBranch "div" group body <- groups, has "top" group
            , TagBranch "p" row children <- body, has "src" row
            , TagLeaf (TagText "module ") : _ <- [content children]]
  where
    declaration children = case content children of
      [_, TagBranch "a" link label]
        | Just href <- lookup "href" link
        , [TagLeaf (TagText name)] <- content label
        , href == T.replace "." "-" name <> ".html" -> Right href
      _ -> Left "unsupported module declaration"

-- Anchor openings in this layout start with a quoted href. Check the
-- parser position and old spelling before splicing. Never serialize HTML.
rewrite :: Text -> Map Position (Text, Text) -> Either String Text
rewrite source edits = do
  let rows = Map.fromListWith (++)
        [(r, [(c,old,new)]) | ((r,c),(old,new)) <- Map.toDescList edits]
      linesIn = T.splitOn "\n" source
      count = length linesIn
  unless (all (\r -> r > 0 && r <= count) (Map.keys rows)) $
    Left "invalid edit row"
  T.intercalate "\n" <$> sequence
    [T.concat <$> splice 1 line (Map.findWithDefault [] r rows) | (r,line) <- zip [1..] linesIn]
  where
    splice _ line [] = Right [line]
    splice start line ((col,old,new):more) = do
      let (before, tag) = T.splitAt (col - start) line
      unless (col >= start && not (T.any (== '\t') before)) $ Left "invalid edit column"
      case [prefix | prefix <- ["<a href=\"", "<a href='"]
                   , (prefix <> old <> T.takeEnd 1 prefix) `T.isPrefixOf` tag] of
        [prefix] -> do
          let consumed = T.length prefix + T.length old
          after <- splice (col + consumed) (T.drop consumed tag) more
          pure (before : prefix : new : after)
        _ -> Left ("unsupported href spelling at " ++ show col)
