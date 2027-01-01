{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Control.Monad (forM, forM_, unless, when)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy.Char8 as Lazy
import Data.List (isPrefixOf, sort)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Haddock
import Network.URI (URI (..), parseURIReference, unEscapeString, uriRegName)
import System.Directory
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath
import System.IO.Temp (withTempDirectory)
import Text.HTML.TagSoup (Tag (..), canonicalizeTags, parseTags)

packages :: [FilePath]
packages = ["openai-batch-api", "openai-batch-client", "openai-responses-api", "openai-responses-client"]

-- Relative keys are rooted in the staged tree. Absolute keys are read-only
-- dependency files, checked against the explicit roots before opening.
type Corpus = Map FilePath Page
type Target = (FilePath, Text)
type Edges = Map Text [Position]

data Change = Change Text Target Int

resolve :: FilePath -> Text -> Either String (Maybe Target)
resolve page href = case parseURIReference (T.unpack href) of
  Just u | uriScheme u `elem` ["http:", "https:"], Just a <- uriAuthority u
         , not (null (uriRegName a)) -> Right Nothing
  Just u | null (uriQuery u), uriFragment u /= "#" -> do
    let path = unEscapeString (uriPath u)
        fragment = T.pack (unEscapeString (drop 1 (uriFragment u)))
        file = takeFileName path
        pkg = takeFileName (takeDirectory path)
    unless (all (`notElem` ['\0','\\']) path && file `notElem` [".",".."]) bad
    target <- case uriScheme u of
      "file:" | "file:///" `T.isPrefixOf` href, isAbsolute path -> Right path
      "" | uriAuthority u == Nothing, null path -> Right page
         | uriAuthority u == Nothing, path == file -> Right (takeDirectory page </> file)
         | uriAuthority u == Nothing, pkg `elem` packages
         , path == ".." </> pkg </> file -> Right (pkg </> file)
      _ -> bad
    pure (Just (target, fragment))
  _ -> bad
  where
    bad = Left ("unsupported href " ++ show href)

edges :: Page -> Edges
edges page = Map.fromListWith (++) [(h,[pos]) | (pos,h) <- links page]

-- Follow only the declared graph of the specific public module. A missing
-- export, a cycle or two distinct destinations gives no usable proof.
definitions :: Corpus -> Text -> Set FilePath -> FilePath -> Either String (Set FilePath)
definitions docs frag seen path = do
  when (Set.member path seen) $ Left "cyclic module exports"
  page <- maybe (Left ("missing module " ++ path)) Right (Map.lookup path docs)
  let children = [takeDirectory path </> T.unpack name | name <- Set.toList (exports page)]
      here = [path | Set.member frag (definedTypes page)]
  when (Set.member frag (targets page) && null here) $ Left "unproven definition"
  nested <- traverse (definitions docs frag (Set.insert path seen)) children
  pure (Set.unions (Set.fromList here : nested))

repair :: Corpus -> FilePath -> Page -> Text -> [Position] -> Target -> Either String Change
repair docs page info href positions (original, frag) = do
  replacement <- case () of
    _ | original == page, "v:" `T.isPrefixOf` frag -> do
          urls <- traverse (\pos -> maybe (Left "missing or ambiguous instance") Right
                                  (Map.lookup pos (methods info))) positions
          url <- unique (Set.fromList urls)
          pure (url <> "#" <> frag)
      | original == "openai-responses-api/OpenAI-Responses-Types.html"
      , takeDirectory page /= takeDirectory original, "t:" `T.isPrefixOf` frag -> do
          dest <- unique =<< definitions docs frag Set.empty original
          pure ("../" <> T.pack dest <> "#" <> frag)
      | otherwise -> Left "unsupported missing fragment"
  resolved <- resolve page replacement
  case resolved of
    Just target@(dest, exact)
      | exact == frag, Just doc <- Map.lookup dest docs, Set.member frag (targets doc)
      , not ("v:" `T.isPrefixOf` frag) || isAbsolute dest ->
        Right (Change replacement target (length positions))
    _ -> Left ("unverified replacement for " ++ show href)
  where
    unique candidates = case Set.toList candidates of
      [one] -> Right one
      _ -> Left "missing or ambiguous destination"

checkPage :: Corpus -> FilePath -> Page -> Either String (Int, Int, Map Text Change)
checkPage docs path page = do
  checked <- forM (Map.toAscList (edges page)) $ \(href, positions) -> do
    let context reason = Left (T.unpack href ++ ": " ++ reason)
    link <- either context Right (resolve path href)
    case link of
      Nothing -> pure (0,0,[])
      Just target@(file, frag) -> case Map.lookup file docs of
        Nothing -> context "missing file"
        Just doc -> do
          changes <- if T.null frag || Set.member frag (targets doc)
            then pure []
            else do
              change <- either context Right (repair docs path page href positions target)
              pure [(href,change)]
          pure (1,length positions,changes)
  pure (sum [n | (n,_,_) <- checked], sum [n | (_,n,_) <- checked],
        Map.fromList (concat [xs | (_,_,xs) <- checked]))

-- Compare every parsed token after splicing, including text, other attributes,
-- remote URLs and previously valid local links, in their original order.
render :: Page -> Map Text Change -> Text -> Either String Text
render page changes source = do
  let edits = Map.fromList
        [(pos,(h,new)) | (pos,h) <- links page, Just (Change new _ _) <- [Map.lookup h changes]]
      expected (TagOpen name attrs) = TagOpen name (map replace attrs)
      expected tag = tag
      replace ("href", h) | Just (Change new _ _) <- Map.lookup h changes = ("href", new)
      replace attr = attr
      tokens = canonicalizeTags . parseTags
  result <- rewrite source edits
  unless (map expected (tokens source) == tokens result) $ Left "unexplained HTML change"
  pure result

inside :: FilePath -> FilePath -> Bool
inside root path = addTrailingPathSeparator root `isPrefixOf` addTrailingPathSeparator path

readDependency :: [FilePath] -> FilePath -> IO Page
readDependency roots path = do
  actual <- canonicalizePath path
  unless (actual == path && any (\root -> inside root actual) roots) $
    die ("unknown dependency path: " ++ path)
  exists <- doesFileExist actual
  unless exists $ die ("missing dependency: " ++ path)
  ids <- if takeExtension path == ".html"
    then do
      bytes <- B.readFile actual
      either (die . ((path ++ ": ") ++)) pure (dependencyAnchors (UTF8.decodeUtf8 bytes))
    else pure Set.empty
  evaluate (force (Page ids [] Map.empty Set.empty Set.empty))

readInput :: FilePath -> IO (Map FilePath B.ByteString)
readInput root = do
  names <- sort <$> listDirectory root
  unless (names == packages) $ die "expected exactly the four package directories"
  files <- forM names $ \pkg -> do
    rejectSymlink (root </> pkg)
    namesIn <- sort <$> listDirectory (root </> pkg)
    unless ("index.html" `elem` namesIn) $ die ("missing index in " ++ pkg)
    forM namesIn $ \name -> do
      let key = pkg </> name
          path = root </> key
      rejectSymlink path
      regular <- doesFileExist path
      unless regular $ die ("unsupported input entry: " ++ key)
      bytes <- B.readFile path
      pure (key,bytes)
  pure (Map.fromList (concat files))
  where
    rejectSymlink path = do
      linked <- pathIsSymbolicLink path
      when linked $ die ("unsupported symlink: " ++ path)

stage :: FilePath -> FilePath -> [FilePath] -> IO Value
stage root out roots = do
  files <- readInput root
  pages <- Map.traverseWithKey (\path bytes ->
    if takeExtension path == ".html"
      then either (die . ((path ++ ": ") ++)) (evaluate . force) (parsePage (UTF8.decodeUtf8 bytes))
      else pure (Page Set.empty [] Map.empty Set.empty Set.empty)) files
  let dependencies = Set.fromList
        [file | (page,info) <- Map.toList pages, h <- Map.keys (edges info)
              , Right (Just (file,_)) <- [resolve page h], isAbsolute file]
  deps <- traverse (readDependency roots) (Map.fromSet id dependencies)
  let docs = Map.union pages deps
  plans <- Map.traverseWithKey (\page info ->
    either (die . ((page ++ ": ") ++)) pure (checkPage docs page info)) pages
  forM_ packages (createDirectory . (out </>))
  forM_ (Map.toList plans) $ \(page,(_,_,changes)) -> do
    bytes <- maybe (die "missing input") pure (Map.lookup page files)
    info <- maybe (die "missing page") pure (Map.lookup page pages)
    result <- if Map.null changes then pure bytes else
      either die (pure . UTF8.encodeUtf8) (render info changes (UTF8.decodeUtf8 bytes))
    B.writeFile (out </> page) result
    written <- B.readFile (out </> page)
    unless (written == result) $ die ("write mismatch: " ++ page)
  unchanged <- readInput root
  unless (unchanged == files) $ die "input changed during staging"
  let mappings =
        [object ["package" .= takeDirectory page, "page" .= takeFileName page,
                 "href" .= href, "replacement" .= new, "target" .= dest,
                 "fragment" .= frag, "occurrences" .= n]
        | (page,(_,_,changes)) <- Map.toAscList plans
        , (href, Change new (dest,frag) n) <- Map.toAscList changes]
  pure (object ["checked_local_href_edges" .= sum [n | (n,_,_) <- Map.elems plans],
                "local_href_occurrences" .= sum [n | (_,n,_) <- Map.elems plans],
                "mappings" .= mappings])

main :: IO ()
main = do
  args <- getArgs
  case args of
    input : destination : dependencies@(_:_) -> do
      root <- canonicalizePath input
      out <- makeAbsolute destination
      parent <- canonicalizePath (takeDirectory out)
      roots <- mapM canonicalizePath dependencies
      forM_ roots $ \path -> do
        exists <- doesDirectoryExist path
        unless (exists && not (inside root path || inside path root)) $
          die ("invalid or overlapping dependency root: " ++ path)
      when (any (\path -> inside path parent) (root:roots)) $ die "output overlaps inputs"
      exists <- doesPathExist out
      when exists $ die "destination must be absent"
      report <- withTempDirectory parent ".haddock" $ \tmp -> do
        let fresh = tmp </> "staged"
        createDirectory fresh
        result <- stage root fresh roots
        renameDirectory fresh out
        pure result
      Lazy.putStrLn (encode report)
    _ -> die "usage: repair INPUT NEW_DESTINATION DEPENDENCY_ROOT [DEPENDENCY_ROOT ...]"
