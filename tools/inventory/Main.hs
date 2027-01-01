module Main (main) where

import Control.Monad (unless)
import Inventory
import Snapshot (snapshot, sourceChanges)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hPutStrLn, stderr)

load :: FilePath -> IO [Row]
load file = either die pure . parse =<< readFile file

requireClean :: [String] -> IO ()
requireClean problems = unless (null problems) $ do
  mapM_ (hPutStrLn stderr) problems
  die (show (length problems) ++ " inventory findings")

main :: IO ()
main = do
  args <- getArgs
  baseline <- load "catalog.tsv"
  requireClean (validate baseline)
  case args of
    ["summary"] -> mapM_ putStrLn (summary baseline)
    ["compare",file] -> do
      current <- load file
      requireClean (compareRows baseline current)
      mapM_ putStrLn (summary current)
    ["snapshot",dir] -> do
      current <- snapshot dir baseline
      putStr (render current)
      changes <- sourceChanges dir
      requireClean (changes ++ compareRows baseline current)
    _ -> die "usage: inventory summary | compare FILE | snapshot DIRECTORY"
