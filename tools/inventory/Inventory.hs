module Inventory where

import Data.Char (isDigit, isHexDigit, toUpper)
import Data.List (intercalate, sort, sortOn)
import qualified Data.Map.Strict as M
import Data.Maybe (mapMaybe)

data Row = Row
  { source :: String, issue :: String, evidence :: String, transport :: String
  , version :: String, verb :: String, path :: String, digest :: String
  } deriving (Eq, Show)

type Key = (String, String, String, String)

normalize :: String -> String
normalize ('{':xs) = case break (== '}') xs of
  (_, '}':rest) -> "{}" ++ normalize rest
  _ -> '{' : xs
normalize (c:xs) = c : normalize xs
normalize [] = []

key :: Row -> Key
key r = (transport r, version r, map toUpper (verb r), normalize (path r))

fields :: String -> [String]
fields line = case break (== '\t') line of
  (x, []) -> [x]
  (x, _:rest) -> x : fields rest

header :: String
header = "source\tissue\tevidence\ttransport\tversion\tmethod\tpath\tsha256"

render :: [Row] -> String
render rows = unlines (header : map line (sortOn source rows))
  where
    line (Row s i e t v m p d) = intercalate "\t" [s,i,e,t,v,m,p,d]

parse :: String -> Either String [Row]
parse input = case lines input of
  h:rs | h == header && not (null rs) -> traverse row rs
  _ -> Left "missing catalog header or rows"
  where
    row line = case fields line of
      [s,i,e,t,v,m,p,d] | all (not . null) [s,e,t,v,m,p,d] ->
        Right (Row s i e t v m p d)
      _ -> Left ("invalid row: " ++ line)

-- These two published pages are byte-identical. No other alias is implicit.
knownAlias :: [Row] -> Bool
knownAlias rs =
  sort (map source rs) == map (prefix ++) ["list.md","retrieve.md"]
  && all (\r -> key r == ("HTTP","v1","GET","/fine_tuning/checkpoints/{}/permissions")
             && issue r == "70" && evidence r `elem` ["retired","removed"]) rs
  && M.size (M.fromList [(digest r, ()) | r <- rs, evidence r /= "removed"]) <= 1
  where prefix = "fine_tuning/subresources/checkpoints/subresources/permissions/methods/"

groups :: Ord k => (Row -> k) -> [Row] -> M.Map k [Row]
groups f rows = M.fromListWith (++) [(f r, [r]) | r <- rows]

validate :: [Row] -> [String]
validate rows =
  ["duplicate source " ++ s | (s, _:_:_) <- M.toList (groups source rows)] ++
  ["duplicate alias " ++ show k ++ " " ++ show (map source rs)
    | (k, rs@(_:_:_)) <- M.toList (groups key rows), not (knownAlias rs)] ++
  concatMap problems rows
  where
    problems r =
      ["unowned " ++ source r | null (issue r) || not (all isDigit (issue r)) || all (== '0') (issue r)] ++
      ["invalid digest " ++ source r | length (digest r) /= 64 || not (all isHexDigit (digest r))] ++
      ["invalid evidence " ++ source r | evidence r `notElem` allowed (transport r)]
    allowed "HTTP" = ["offline","retired","removed","restricted","migration","unresolved"]
    allowed "WS" = ["offline","restricted","unresolved"]
    allowed "event" = ["reference"]
    allowed "sdk" = ["sdk-only"]
    allowed "local" = ["helper"]
    allowed _ = []

compareRows :: [Row] -> [Row] -> [String]
compareRows old new = validate new ++ map ("missing " ++) missing ++ concatMap inspect new
  where
    previous = M.fromList [(source r,r) | r <- old]
    missing = M.keys (M.difference previous (groups source new))
    retired = groups key (filter ((`elem` ["retired","removed"]) . evidence) old)
    inspect r =
      ["missing operation " ++ source r | transport r == "HTTP", digest r == "missing"] ++
      ["reactivated " ++ source r | M.member (key r) retired, digest r /= "missing"
        , evidence r `notElem` ["retired","removed"]] ++
      case M.lookup (source r) previous of
        Nothing -> ["unknown " ++ source r ++ " " ++ show (key r)]
        Just p -> [label ++ " " ++ source r | (label,changed) <-
          [("route",key p /= key r), ("owner",issue p /= issue r),
           ("status",evidence p /= evidence r), ("schema/source",digest p /= digest r)], changed]

summary :: [Row] -> [String]
summary rows = ("source rows " ++ show (length rows)) :
  [t ++ " " ++ e ++ " " ++ show n | ((t,e),n) <- M.toList counts]
  where
    unique = mapMaybe firstRow (M.elems (groups key rows))
    firstRow [] = Nothing
    -- Only the permission alias can span more than one validated row.
    -- Count its retired method until the last page disappears.
    firstRow rs@(r:_) = case filter ((/= "removed") . evidence) rs of
      active:_ -> Just active
      [] -> Just r
    counts = M.fromListWith (+) [((transport r,evidence r),1 :: Int) | r <- unique]
