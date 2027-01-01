{-# LANGUAGE LambdaCase #-}

-- The binary interface schema is pinned to GHC 9.10.3.
module Main (main) where

import Control.Monad (filterM, unless)
import Control.Monad.IO.Class (liftIO)
import Data.Char (ord)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (intercalate, sort)
import Data.Maybe (fromMaybe)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import GHC (getSessionDynFlags, runGhc)
import GHC.Core (IsOrphan (..))
import GHC.Data.FastString (mkFastString, unpackFS)
import GHC.Driver.Session (targetProfile)
import GHC.Iface.Binary
import GHC.Iface.Syntax
import GHC.Platform.Profile (Profile)
import GHC.Types.Avail
import GHC.Types.Basic (DefMethSpec (..))
import GHC.Types.FieldLabel
import GHC.Types.Name
import GHC.Types.Var (VarBndr (..))
import GHC.Types.Name.Cache
import GHC.Unit.Module.Deps
import GHC.Unit.Module.ModIface
import GHC.Unit.Types
import GHC.Utils.Outputable
import Numeric (showHex)
import System.Directory (doesFileExist)
import System.Environment (getArgs)
import System.FilePath ((</>), (<.>))
import qualified GHC.Unit.Module as Module

type Key = (String, String)
type Registry = Map.Map String (String, [FilePath])

data Reader = Reader
  { registry :: Registry
  , profile :: Profile
  , nameCache :: NameCache
  , interfaces :: IORef (Map.Map Key ModIface)
  }

main :: IO ()
main = getArgs >>= \case
  [libdir, registrations, roots] -> do
    units <- mapM parseUnit . lines =<< readFile registrations
    targets <- mapM parseRoot . lines =<< readFile roots
    unless (not (null targets) && length units == Map.size (Map.fromList units)) $
      fail "empty roots or ambiguous registrations"
    runGhc (Just libdir) $ do
      flags <- getSessionDynFlags
      liftIO $ do
        cache <- initNameCache 'a' []
        loaded <- newIORef Map.empty
        let reader = Reader (Map.fromList units) (targetProfile flags) cache loaded
        mapM_ (inventory reader) targets
  _ -> fail "expected libdir, registration TSV and root TSV"
  where
    parseUnit row = case splitTabs row of
      uid : label : dirs -> pure (uid, (label, dirs))
      _ -> fail "invalid registration row"
    parseRoot row = case splitTabs row of
      [uid, mdl] -> pure (uid, mdl)
      _ -> fail "invalid root row"

splitTabs :: String -> [String]
splitTabs row = case break (== '\t') row of
  (field, []) -> [field]
  (field, _ : rest) -> field : splitTabs rest

moduleKey :: Module -> Key
moduleKey mdl = (unitString (moduleUnit mdl), Module.moduleNameString (moduleName mdl))

labelFor :: Reader -> String -> String
labelFor reader uid = case Map.lookup uid (registry reader) of
  Just (label, _) -> label
  Nothing -> error ("unregistered interface unit " ++ uid)

scope :: Reader -> Key -> [String]
scope reader (uid, mdl) = [labelFor reader uid, mdl]

identity :: Reader -> Name -> [String]
identity reader name = case nameModule_maybe name of
  Just mdl -> scope reader (moduleKey mdl) ++ [namespace, occNameString occ]
  Nothing -> error "interface identity has no defining module"
  where
    occ = nameOccName name
    ns = occNameSpace occ
    namespace
      | isFieldNameSpace ns = "field"
      | isDataConNameSpace ns = "constructor"
      | isTcClsNameSpace ns = "type"
      | isVarNameSpace ns = "value"
      | otherwise = error "unrecognized exported namespace"

render :: Reader -> SDoc -> String
render reader = showSDocOneLine defaultSDocContext
  { sdocStyle = mkUserStyle qualification AllTheWay
  , sdocUnitIdForUser = text . labelFor reader . unpackFS
  , sdocPrintExplicitKinds = True
  , sdocPrintExplicitForalls = True
  , sdocPrintExplicitRuntimeReps = True
  , sdocPrintExplicitCoercions = True
  , sdocPrintEqualityRelations = True
  , sdocSuppressUniques = True
  }
  where
    qualification = alwaysQualify
      { queryQualifyName = \_ _ -> NameNotInScope2
      , queryQualifyModule = const True
      }

loadIface :: Reader -> Key -> IO ModIface
loadIface reader key@(uid, mdl) = do
  cached <- readIORef (interfaces reader)
  case Map.lookup key cached of
    Just iface -> pure iface
    Nothing -> do
      (_, dirs) <- maybe (fail ("missing unit " ++ uid)) pure (Map.lookup uid (registry reader))
      let relative = map (\c -> if c == '.' then '/' else c) mdl <.> "hi"
      found <- filterM doesFileExist [dir </> relative | dir <- dirs]
      path <- exactly ("registered interface for " ++ show key) found
      iface <- readBinIface (profile reader) (nameCache reader) CheckHiWay QuietBinIFace path
      unless (moduleKey (mi_module iface) == key && mi_sig_of iface == Nothing) $
        fail ("unexpected interface identity in " ++ path)
      modifyIORef' (interfaces reader) (Map.insert key iface)
      pure iface

exactly :: String -> [a] -> IO a
exactly _ [value] = pure value
exactly description values = fail (description ++ ": expected one match, got " ++ show (length values))

reachable :: Reader -> Key -> IO [ModIface]
reachable reader root = walk Set.empty [root]
  where
    walk _ [] = pure []
    walk seen (key@(_, mdl) : rest)
      | Set.member key seen = walk seen rest
      -- This wired-in pseudo-module has no binary interface.
      | mdl == "GHC.Prim" && fst key == "ghc-prim" = walk seen rest
      | otherwise = do
          iface <- loadIface reader key
          let deps = mi_deps iface
              direct = [(unitIdString unit, Module.moduleNameString (gwib_mod mdlName))
                       | (unit, mdlName) <- Set.toList (dep_direct_mods deps)]
              used = concatMap usageModules (mi_usages iface)
              extras = map moduleKey (dep_orphs deps ++ dep_finsts deps)
          more <- walk (Set.insert key seen) (direct ++ used ++ extras ++ rest)
          pure (iface : more)
    usageModules = \case
      UsagePackageModule mdl _ _ -> [moduleKey mdl]
      UsageHomeModule mdl uid _ _ _ _ -> [(unitIdString uid, Module.moduleNameString mdl)]
      UsageHomeModuleInterface mdl uid _ -> [(unitIdString uid, Module.moduleNameString mdl)]
      UsageFile {} -> []
      UsageMergedRequirement {} -> error "unsupported merged requirement in dependency scope"

inventory :: Reader -> Key -> IO ()
inventory reader root = do
  iface <- loadIface reader root
  emit ("module" : scope reader root) []
  let visible = Set.fromList (concatMap availNames (mi_exports iface))
  mapM_ (export reader root visible) (mi_exports iface)
  closure <- reachable reader root
  mapM_ (instances reader root) closure
  let complete = Set.fromList
        [maybe ["unrestricted"] (("restricted" :) . identity reader . ifaceTyConName) ty
          ++ concat (sort (map (identity reader) members))
        | dependency <- closure
        , IfaceCompleteMatch members ty <- mi_complete_matches dependency]
  mapM_ (\key -> emit ("complete" : scope reader root ++ key) []) (Set.toAscList complete)

decls :: ModIface -> [IfaceDecl]
decls = map snd . mi_decls

export :: Reader -> Key -> Set.Set Name -> AvailInfo -> IO ()
export reader root visible available = do
  let (parent, names) = case available of
        Avail name -> (name, [name])
        AvailTC name children -> (name, children)
      origin = moduleKey (nameModule parent)
  unless (not (null names)) (fail "empty interface export group")
  iface <- loadIface reader origin
  declaration <- exactly ("export declaration " ++ show (identity reader parent)) $
    [decl | decl <- concatMap includingAssociated (decls iface), ifName decl == parent]
  mapM_ (one iface declaration parent) names
  where
    one iface declaration parent name = do
      let format = render reader
          owner = identity reader parent
          base = "export" : scope reader root ++ identity reader name
          fixity = [format (ppr f) | (occ, f) <- mi_fixities iface, occ == nameOccName name]
      (form, signature) <- if name == parent
        then pure $ case declaration of
          IfaceId {ifType = ty, ifIdDetails = details} ->
            (case details of IfRecSelId {} -> "selector"; _ -> "value", format (pprIfaceType (canonicalType ty)))
          decl@IfaceData {ifCons = cons} ->
            (dataForm cons, shape reader decl {ifCons = IfAbstractTyCon})
          decl@IfaceClass {ifBody = body} ->
            ("class", shape reader decl {ifBody = classHeader body})
          decl@IfaceSynonym {} -> ("synonym", shape reader decl)
          decl@IfaceFamily {} -> ("family", shape reader decl)
          decl@IfacePatSyn {ifPatBuilder = builder} ->
            ("pattern", (maybe "match only: " (const "match and build: ") builder) ++ shape reader decl)
          IfaceAxiom {} -> error "axiom unexpectedly exported as a source name"
        else subordinate reader visible iface declaration name
      emit base (owner ++ [form, signature] ++ fixity)

-- Use lexical binder depth, retaining visibility, multiplicity and kinds.
canonicalType :: IfaceType -> IfaceType
canonicalType ty
  | hasCoercion ty = ty
  | otherwise = go (0 :: Int) [] ty
  where
    hasCoercion = \case
      IfaceCastTy {} -> True
      IfaceCoercionTy {} -> True
      IfaceAppTy fun arguments -> hasCoercion fun || inArgs arguments
      IfaceFunTy _ mult from to -> any hasCoercion [mult, from, to]
      IfaceForAllTy (Bndr binder _) body ->
        hasCoercion body || case binder of
          IfaceTvBndr (_, kind) -> hasCoercion kind
          IfaceIdBndr (mult, _, kind) -> any hasCoercion [mult, kind]
      IfaceTyConApp _ arguments -> inArgs arguments
      IfaceTupleTy _ _ arguments -> inArgs arguments
      _ -> False
    inArgs IA_Nil = False
    inArgs (IA_Arg arg _ rest) = hasCoercion arg || inArgs rest
    go depth env current =
      let walk = go depth env
          args IA_Nil = IA_Nil
          args (IA_Arg arg visibility rest) = IA_Arg (walk arg) visibility (args rest)
      in case current of
        IfaceTyVar name -> IfaceTyVar (fromMaybe name (lookup name env))
        IfaceAppTy fun arguments -> IfaceAppTy (walk fun) (args arguments)
        IfaceFunTy flag mult from to -> IfaceFunTy flag (walk mult) (walk from) (walk to)
        IfaceForAllTy (Bndr binder visibility) body ->
          let fresh = mkFastString ("$api" ++ show depth)
              (old, renamed) = case binder of
                IfaceTvBndr (name, kind) -> (name, IfaceTvBndr (fresh, walk kind))
                IfaceIdBndr (mult, name, kind) -> (name, IfaceIdBndr (walk mult, fresh, walk kind))
          in IfaceForAllTy (Bndr renamed visibility) (go (depth + 1) ((old, fresh) : env) body)
        IfaceTyConApp con arguments -> IfaceTyConApp con (args arguments)
        IfaceTupleTy sort' promotion arguments -> IfaceTupleTy sort' promotion (args arguments)
        -- Coercion-bearing signatures retain their original binders as a unit.
        _ -> current

shape :: Reader -> IfaceDecl -> String
shape reader = render reader . pprIfaceDecl (ShowSub ShowIface ShowForAllMust)

includingAssociated :: IfaceDecl -> [IfaceDecl]
includingAssociated decl@IfaceClass {ifBody = IfConcreteClass {ifATs = ats}} =
  decl : [associated | IfaceAT associated _ <- ats]
includingAssociated decl = [decl]

classHeader :: IfaceClassBody -> IfaceClassBody
classHeader body@IfConcreteClass {} = body {ifATs = [], ifSigs = []}
classHeader IfAbstractClass = IfAbstractClass

dataForm :: IfaceConDecls -> String
dataForm = \case
  IfAbstractTyCon -> "abstract"
  IfDataTyCon {} -> "data"
  IfNewTyCon {} -> "newtype"

subordinate :: Reader -> Set.Set Name -> ModIface -> IfaceDecl -> Name -> IO (String, String)
subordinate reader visible iface declaration name = exactly description $ case declaration of
  decl@IfaceData {ifCons = cons} ->
    [("constructor", shape reader decl {ifCons = keep con}
        ++ show [(index, format (ppr (flLabel field)))
                | (index, field) <- zip [0 :: Int ..] (ifConFields con)
                , Set.member (flSelector field) visible])
    | con <- constructors cons, ifConName con == name]
    ++ [(fieldForm field, selector field)
       | field <- uniqueFields (constructors cons), flSelector field == name]
    where
      keep con =
        let positional = con {ifConFields = []}
        in case cons of
          IfDataTyCon info _ -> IfDataTyCon info [positional]
          _ -> IfNewTyCon positional
  IfacePatSyn {ifFieldLabels = fields} ->
    [(fieldForm field, selector field) | field <- fields, flSelector field == name]
  IfaceClass {ifBody = IfConcreteClass {ifATs = ats, ifSigs = sigs}} ->
    [("associated-type", format (ppr at)) | at@(IfaceAT decl _) <- ats, ifName decl == name]
    ++ [("method", format (ppr (IfaceClassOp methodName (canonicalType ty) (fmap canonicalDefault def))))
       | IfaceClassOp methodName ty def <- sigs, methodName == name]
  _ -> []
  where
    description = "subordinate export " ++ show (identity reader name)
    format = render reader
    canonicalDefault VanillaDM = VanillaDM
    canonicalDefault (GenericDM ty) = GenericDM (canonicalType ty)
    fieldForm field = case flHasFieldSelector field of
      FieldSelectors -> "selector"
      NoFieldSelectors -> "field"
    selector field = case [ty | IfaceId sel ty IfRecSelId {} _ <- decls iface, sel == flSelector field] of
      [ty] -> format (ppr (flLabel field) <+> dcolon <+> pprIfaceType ty)
      [] | flHasFieldSelector field == NoFieldSelectors -> format (ppr (flLabel field))
      _ -> error ("missing or ambiguous record selector declaration: " ++ show (identity reader name))
    constructors = \case
      IfAbstractTyCon -> []
      IfDataTyCon _ cons -> cons
      IfNewTyCon con -> [con]
    uniqueFields = Map.elems . Map.fromList . map (\field -> (flSelector field, field))
      . concatMap ifConFields

instances :: Reader -> Key -> ModIface -> IO ()
instances reader root iface = do
  mapM_ classInstance (mi_insts iface)
  mapM_ familyInstance (mi_fam_insts iface)
  where
    origin = scope reader (moduleKey (mi_module iface))
    format = render reader
    classInstance inst = do
      ty <- exactly "instance dictionary signature"
        [ty | IfaceId name ty IfDFunId _ <- decls iface, name == ifDFun inst]
      let key = "instance" : scope reader root ++ origin ++ identity reader (ifInstCls inst)
      emit (key ++ [format (pprIfaceType (canonicalType ty))])
        [format (ppr (ifOFlag inst)), orphan (ifInstOrph inst)]
    familyInstance inst = do
      axiom <- exactly "family instance axiom"
        [decl | decl@IfaceAxiom {} <- decls iface, ifName decl == ifFamInstAxiom inst]
      let key = "family-instance" : scope reader root ++ origin ++ identity reader (ifFamInstFam inst)
          branch b =
            [ format (pprIfaceBndrs (map IfaceTvBndr (ifaxbTyVars b ++ ifaxbEtaTyVars b)))
            , format (pprIfaceBndrs (map IfaceIdBndr (ifaxbCoVars b)))
            , format (ppr (ifaxbRoles b))
            , format (ppr (ifaxbLHS b))
            , format (pprIfaceType (ifaxbRHS b))
            ]
      emit (key ++ concatMap branch (ifAxBranches axiom)) [orphan (ifFamInstOrph inst)]
    orphan IsOrphan = "orphan"
    orphan NotOrphan {} = "non-orphan"

emit :: [String] -> [String] -> IO ()
emit key value = putStrLn ("[" ++ array key ++ "," ++ array value ++ "]")
  where
    array fields = "[" ++ intercalate "," (map string fields) ++ "]"
    string field = "\"" ++ concatMap escape field ++ "\""
    escape '"' = "\\\""
    escape '\\' = "\\\\"
    escape c | ord c < 32 = let hex = showHex (ord c) "" in "\\u" ++ replicate (4 - length hex) '0' ++ hex
    escape c = [c]
