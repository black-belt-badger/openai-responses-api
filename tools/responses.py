#!/usr/bin/env python3
"""Check or regenerate the Responses wire types and inventory, entirely offline."""

import argparse
import collections
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "src/OpenAI/Responses/Internal"
INVENTORY = ROOT / "docs/developer/responses-inventory.tsv"
PIN = "b615d725c7c9044243f884e3a50c02b34f724b9b956e7e84d447df5f403ea1a3"
SOCKETS = ("ResponsesClientEvent", "ResponsesServerEvent", "ResponsesWebSocketStreamEvent")
# Independently maintained operation IDs and Haskell request constructors.
OPERATIONS = {
    "createResponse": "Create", "getResponse": "Retrieve", "deleteResponse": "Delete",
    "cancelResponse": "Cancel", "listInputItems": "ListInputs",
    "Getinputtokencounts": "CountInputTokens", "Compactconversation": "Compact",
}

# Shared schemas leading to extensible reply unions need closed request types.
REQUEST_TYPES = {
    "FileSearchTool", "Filters", "CompoundFilter",
    "ComputerAction", "ComputerActionList", "Results", "WebSearchResult",
    "ToolCallCaller", "MCPToolCallError", "ResponseTextParam", "TextResponseFormatConfiguration",
    "OutputMessageContent", "OutputTextContent", "Annotation",
    "ToolsArray", "Tool", "ReplayTool", "ConfigurationToolUpdate",
    "ReplaceToolUpdateParam", "IncrementalToolUpdateParam", "ConfigurationToolEntry",
    "ToolDefinitionEntryParam", "ToolReferenceEntryParam",
    "ConfigurationToolDefinition", "ConfigurationToolRef",
}
REPLAY_CALLS = ("ComputerToolCall", "WebSearchToolCall", "FunctionToolCall",
                "CustomToolCall", "CodeInterpreterToolCall", "MCPToolCall")
REQUEST_TOOL_FIELDS = {
    "CreateResponse", "CreateResponseProperties", "ResponsesClientEventResponseCreate",
    "CompactResponseMethodPublicBody", "AdditionalToolsItemParam", "ResponseConfigurationUpdateItemParam",
}
REQUEST_TEXT_FIELDS = {"CreateResponse", "CreateResponseProperties", "ResponsesClientEventResponseCreate", "TokenCountsBody"}


def refs(node):
    if isinstance(node, dict):
        if "$ref" in node:
            yield node["$ref"]
        for key, value in node.items():
            if not key.startswith("x-"):
                yield from refs(value)
    elif isinstance(node, list):
        for value in node:
            yield from refs(value)


def ref_name(node):
    return node["$ref"].split("/")[-1]


def choices(node):
    return node.get("anyOf", node.get("oneOf", []))


def reachable(spec, roots):
    pending = list(roots)
    seen = {}
    while pending:
        path = pending.pop()
        if path in seen:
            continue
        _, components, group, name = path.split("/")
        if components != "components" or group not in ("schemas", "responses"):
            raise ValueError(f"unmapped reference {path}")
        seen[path] = spec[components][group][name]
        pending.extend(refs(seen[path]))
    return seen


def fingerprint(node):
    return hashlib.sha256(json.dumps(node, sort_keys=True).encode()).hexdigest()[:16]


def describe(node):
    """Structural inventory independent of Haskell naming and code generation."""
    if "$ref" in node:
        return ref_name(node)
    if "const" in node:
        return quoted(node["const"])
    if "enum" in node:
        return " | ".join(node["enum"])
    parts = [describe(part) for part in node.get("allOf", [])]
    if choices(node):
        parts.append("(" + " | ".join(map(describe, choices(node))) + ")")
    if "properties" in node:
        req = node.get("required", [])
        fields = [k + ("" if k in req else "?") + ":" + describe(v)
                  for k, v in node["properties"].items()]
        fields.extend(k + ":inherited" for k in req if k not in node["properties"])
        parts.append("{" + ", ".join(fields) + "}")
    elif "items" in node:
        parts.append("[" + describe(node["items"]) + "]")
    elif isinstance(node.get("additionalProperties"), dict):
        parts.append("map " + describe(node["additionalProperties"]))
    elif not parts and "required" in node:
        parts.append("requires " + ",".join(node["required"]))
    if "not" in node:
        parts.append("except " + describe(node["not"]))
    return " & ".join(parts) or str(node.get("type", "JSON"))


def inventory(spec):
    ops = {prefix + k: label + v for k, v in OPERATIONS.items()
           for prefix, label in [("", ""), ("beta_", "Beta")]}
    rows = ["kind\tname\tHaskell\tcontract\tdigest"]
    roots = ["#/components/schemas/" + p + n for n in SOCKETS for p in ("", "Beta")]
    security = spec["components"]["securitySchemes"]["ApiKeyAuth"]
    if security != {"type": "http", "scheme": "bearer"}:
        raise ValueError("unmapped authentication scheme")
    deleted = None
    for path, methods in sorted(spec["paths"].items()):
        for verb, op in methods.items():
            if not (path.startswith("/responses") or "Responses" in op.get("tags", [])):
                continue
            name = op.get("operationId")
            if name not in ops or op.get("security", spec["security"]) != [{"ApiKeyAuth": []}]:
                raise ValueError(f"unmapped operation or auth {verb} {path}: {name}")
            roots.extend(refs(op))
            parts = [verb.upper(), path, "ApiKeyAuth"]
            for param in op.get("parameters", []):
                suffix = "" if param.get("required") else "?"
                parts.append(f'{param["in"]}:{param["name"]}{suffix}=' + describe(param["schema"]))
            for code, body in [("body", op.get("requestBody", {})), *op["responses"].items()]:
                if "$ref" in body:
                    parts.append(code + ":" + ref_name(body))
                for media, payload in body.get("content", {}).items():
                    schema = payload["schema"]
                    if "$ref" not in schema:
                        if not name.endswith("deleteResponse") or deleted not in (None, schema):
                            raise ValueError(f"unmapped inline body {name} {code}")
                        deleted = schema
                    parts.append(f"{code}:{media}=" + (ref_name(schema) if "$ref" in schema else "DeletedResponse"))
            rows.append("\t".join(["operation", name, ops.pop(name), " ".join(parts), fingerprint(op)]))
    if ops or deleted is None:
        raise ValueError(f"missing operation(s) {list(ops)} or delete result")

    schemas = {"DeletedResponse": deleted}
    for path, node in sorted(reachable(spec, roots).items()):
        name = path.split("/")[-1]
        if "/schemas/" in path:
            schemas[name] = node
        else:
            headers = ",".join(node.get("headers", {}))
            rows.append("\t".join(["response", name, "ErrorResponse", headers, fingerprint(node)]))
    return schemas, rows


def shared_types(schemas):
    # Reuse a stable type only if its entire graph (including cycles) agrees.
    shared = {n for n in schemas if n.startswith("Beta") and n[4:] in schemas
              and json.dumps(schemas[n], sort_keys=True).replace("/schemas/Beta", "/schemas/")
              == json.dumps(schemas[n[4:]], sort_keys=True)}
    while True:
        keep = {n for n in shared if all(r.split("/")[-1] in shared for r in refs(schemas[n]))}
        if keep == shared:
            return shared
        shared = keep


def pascal(text):
    return "".join(w[0].upper() + w[1:] for w in re.findall("[a-zA-Z0-9]+", text))


def lower(name):
    return re.sub(r"^[A-Z]+(?=[A-Z][a-z]|$)|^[A-Z]", lambda m: m[0].lower(), name)


def app(fun, typ):
    return fun + " " + ("(" + typ + ")" if " " in typ and not typ.startswith("[") else typ)


def quoted(text):
    return json.dumps(text, ensure_ascii=False)


def nullable(node):
    return "null" in node.get("type", []) if isinstance(node.get("type"), list) else any(
        c.get("type") == "null" for c in choices(node))


def non_null(node):
    if isinstance(node.get("type"), list):
        return {"type": "string"}
    if nullable(node):
        variants = [v for v in choices(node) if v.get("type") != "null"]
        return variants[0] if len(variants) == 1 else {"anyOf": variants}
    return node


def unwrap(node):
    if len(node.get("allOf", [])) == 1:
        return node["allOf"][0]
    return node


def bounds(low, high):
    return " ".join("Nothing" if v is None else f"(Just ({v}))" for v in (low, high))


# Patterns on record fields, including nullable branches. Conditional audio
# formats and inline video media have separate checks in Constraints.
PATTERNS = {
    "^[A-Za-z0-9_.-]+$": 'identifierField "_.-"',
    r"^(?![\s\S]*[\r\n])[a-zA-Z0-9_.-]+$": 'identifierField "_.-"',
    "^[a-zA-Z0-9_-]+$": 'identifierField "_-"',
    "^[A-Za-z0-9._~:-]+$": 'identifierField "._~:-"',
    "^tunnel_[a-z0-9]{32}$": "tunnelField",
    "^file[a-zA-Z0-9_-]*$": "fileIdField",
    "^[A-Za-z][A-Za-z0-9_-]*$": "serverLabelField",
    "Z$": "utcField False",
    "(Z|[+]00:00)$": "utcField True",
}

# These limits are specified in the descriptions at the frozen revision.
DESCRIBED_LIMITS = {
    ("FileSearchTool", "max_num_results"): {"minimum": 1, "maximum": 50},
    ("RankingOptions", "score_threshold"): {"minimum": 0, "maximum": 1},
    ("FileSearchToolCallResultsValueElement", "score"): {"minimum": 0, "maximum": 1},
    ("TextResponseFormatJsonSchema", "name"): {"maxLength": 64, "pattern": "^[a-zA-Z0-9_-]+$"},
    ("TokenCountsBody", "personality"): {"maxLength": 64},
}


def restrictions(record, prop, node):
    value = {**DESCRIBED_LIMITS.get((record.removeprefix("Request"), prop), {}), **non_null(node)}
    if "$ref" in value and ref_name(value).removeprefix("Beta") == "Metadata":
        yield f'Constraints.metadataField o "{prop}"'
    low = next((value[k] for k in ("minimum", "exclusiveMinimum", "minLength", "minItems") if k in value), None)
    high = next((value[k] for k in ("maximum", "maxLength", "maxItems") if k in value), None)
    if low is not None or high is not None:
        yield f'limits o "{prop}" {bounds(low, high)} {"exclusiveMinimum" in value}'
    if "UTF-8 bytes" in value.get("description", ""):
        yield f'Constraints.utf8Limit {value["maxLength"]} o "{prop}"'
    pattern = value.get("pattern")
    if pattern in PATTERNS:
        yield f'Constraints.{PATTERNS[pattern]} o "{prop}"'
    elif pattern and (record, prop) not in {("InputAudioUrlParam", "audio_url"),
                                            ("VideoFrameParam", "image_url"), ("VideoAudioParam", "audio_url")}:
        raise ValueError(f"unmapped pattern for {record}.{prop}: {pattern}")
    fmt = value.get("format")
    if fmt == "byte" and (record, prop) == ("ResponseContentPartBufferAppendEvent", "data"):
        yield f'Constraints.audioChunkField o "{prop}"'
    elif fmt == "uri":
        yield f'Constraints.uriField o "{prop}"'
    elif fmt not in (None, "float", "unixtime"):
        raise ValueError(f"unmapped format for {record}.{prop}: {fmt}")
    if "contains" in value:
        tag = value["contains"]["properties"]["type"]["const"]
        yield f'check (hasTag o "{prop}" ["{tag}"]) "expected {tag} in {prop}"'


class Generator:
    def __init__(self, schemas):
        self.schemas = schemas
        shared = shared_types(schemas)
        self.names = {n: pascal(n[4:] if n in shared else n) for n in schemas}
        self.names["FilePath"] = self.names["BetaFilePath"] = "FilePathAnnotation"
        self.shared = shared
        self.exports = {}
        self.source = []
        self.dependencies = collections.defaultdict(set)
        self.open_unions = set()

    def uses(self, name, typ):
        # Field types may be wrapped in lists, Maybe, Optional or NonEmpty.
        self.dependencies[name].update(re.findall(r"\b[A-Z]\w*", typ))

    def check_request_types(self):
        # Follow the generated types, not just schema refs. A shared record
        # can otherwise reintroduce a reply-only fallback several levels down.
        roots = ("CreateResponse", "TokenCountsBody", "CompactResponseMethodPublicBody", "ResponsesClientEvent")
        pending = collections.deque([[p + root] for root in roots for p in ("", "Beta")])
        seen = set()
        while pending:
            path = pending.popleft()
            name = path[-1]
            if name in seen:
                continue
            seen.add(name)
            if name in self.open_unions:
                raise ValueError("extensible union in request: " + " -> ".join(path))
            pending.extend(path + [child] for child in sorted(self.dependencies.get(name, ())))

    def emit(self, name, code, data=True):
        if name in self.exports:
            raise ValueError(f"duplicate declaration {name}")
        self.exports[name] = name + ("(..)" if data else "")
        self.source.append(code)

    def resolve(self, node):
        if "$ref" in node:
            return self.schemas[ref_name(node)]
        return node

    def flatten(self, node):
        node = self.resolve(node)
        if "allOf" not in node:
            return node
        fields = {}
        required = []
        for part in node["allOf"]:
            block = self.flatten(part)
            fields.update(block["properties"])
            required += block.get("required", [])
        return {"type": "object", "properties": fields, "required": required}

    def tags(self, node, key="type"):
        node = self.flatten(unwrap(node))
        if key not in node.get("required", []):
            return []
        prop = self.resolve(node["properties"][key])
        return [prop["const"]] if "const" in prop else prop.get("enum", [])

    def reply_tags(self, node):
        # Mixed unions can also contain strings, nested unions and objects
        # with optional (message) or nullable (item_reference) type tags.
        node = self.flatten(unwrap(node))
        if choices(node):
            return {tag for branch in choices(node) for tag in self.reply_tags(branch)}
        if node.get("type") == "string":
            return set()
        prop = non_null(self.resolve(node["properties"]["type"]))
        return {prop["const"]} if "const" in prop else set(prop["enum"])

    def generate(self, name, node, closed_variants=False):
        if name == "RequestCompoundFilter":
            # The nested and root filter unions have exactly the same tags.
            if choices(node["properties"]["filters"]["items"]) != choices(self.schemas["Filters"]):
                raise ValueError("unmapped compound filter member")
            self.record(name, node, type="CompoundFilterType", filters="[RequestFilters]")
            return
        result = self.shape(name, node, closed_variants)
        if result != name:
            self.uses(name, result)
            self.emit(name, f"type {name} = {result}", False)

    def shape(self, name, node, closed_variants=False):
        node = unwrap(node)
        if "$ref" in node:
            typ = self.names[ref_name(node)]
            return "Request" + typ if closed_variants and typ in REQUEST_TYPES else typ
        if nullable(node):
            return app("Maybe", self.shape(name + "Value", non_null(node), closed_variants))
        if "allOf" in node:
            node = self.flatten(node)
        if node.get("properties"):
            self.record(name, node, closed_variants)
            return name
        variants = choices(node)
        if variants:
            if len(variants) == 1:
                return self.shape(name, variants[0], closed_variants)
            # String unions containing unrestricted strings are open (notably models).
            if all(v.get("type") == "string" or
                   ("$ref" in v and ref_name(v).removeprefix("Beta").startswith("ModelIds"))
                   for v in variants):
                return "Text"
            self.union(name, node, closed_variants)
            return name
        if "const" in node or "enum" in node:
            self.enum(name, [node["const"]] if "const" in node else node["enum"])
            return name
        kind = node.get("type")
        if kind == "array":
            item = self.shape(name + "Element", node.get("items", {}), closed_variants)
            return app("NonEmpty", item) if node.get("minItems") == 1 else "[" + item + "]"
        if kind == "object":
            values = node.get("additionalProperties")
            if isinstance(values, dict) and values:
                entries = app("KeyMap", self.shape(name + "Entry", values, closed_variants))
                if "maxProperties" in node or "propertyNames" in node:
                    self.uses(name, entries)
                    maximum = node["maxProperties"]
                    key_limit = node["propertyNames"]["maxLength"]
                    accessor = lower(name.removesuffix("Value")) + "Entries"
                    self.emit(name, "\n".join([
                        f"newtype {name} = {name} {{ {accessor} :: {entries} }} deriving (Eq, Show)",
                        f"instance FromJSON {name} where",
                        f'  parseJSON = withObject "{name}" $ \\o -> do',
                        f"    Constraints.mapBounds {maximum} {key_limit} o",
                        f"    {name} <$> traverse parseJSON o",
                        f"instance ToJSON {name} where",
                        f"  toJSON = toJSON . {accessor}"]))
                    return name
                return entries
            return "Object"
        return {"string": "Text", "integer": "Integer", "number": "Scientific",
                "boolean": "Bool", None: "Value"}[kind]

    def enum(self, name, values):
        cases = [(name + pascal(v), quoted(v)) for v in values]
        extensible = name.removeprefix("Beta") in {
            "ResponseStatus", "ResponseIncompleteDetailsValueReason", "ResponseErrorCode"}
        constructors = [c for c, _ in cases]
        enc = [f"    {c} -> {v}" for c, v in cases]
        dec = [f"    {v} -> pure {c}" for c, v in cases]
        if extensible:
            constructors.append(name + "Unknown Text")
            enc.append(f"    {name}Unknown other -> other")
            dec.append(f"    other -> pure ({name}Unknown other)")
        else:
            dec.append(f'    _ -> fail "invalid {name}"')
        if name == "IncludeEnum":
            self.emit("includeEnumText", "\n".join(
                ["includeEnumText :: IncludeEnum -> Text", "includeEnumText x = case x of", *enc]), False)
        self.emit(name, "\n".join([
            f"data {name} = " + "\n  | ".join(constructors) + " deriving (Eq, Show)",
            f"instance ToJSON {name} where", "  toJSON x = String $ case x of", *enc,
            f"instance FromJSON {name} where",
            f'  parseJSON = withText "{name}" $ \\x -> case x of', *dec]))

    def record(self, name, node, closed_variants=False, **field_types):
        props = node["properties"].copy()
        req = set(node.get("required", []))
        base = name.removeprefix("Beta")
        checks = []
        forbidden = []
        if base in ("CreateResponse", "CreateResponseProperties", "TokenCountsBody", "ResponsesClientEventResponseCreate"):
            checks.append("Constraints.lineage o")
        if base in ("CreateResponse", "CreateResponseProperties", "ResponsesClientEventResponseCreate", "CompactResponseMethodPublicBody"):
            checks.append("Constraints.videoTools " + ("True" if name.startswith("Beta") else "False") + " o")
        if base in ("FunctionToolCallOutput", "FunctionToolCallOutputResource",
                    "CustomToolCallOutput", "CustomToolCallOutputResource"):
            field_types.setdefault("caller", "Maybe ToolCallCaller")
        if base == "ResponseConfigurationUpdateItemParam":
            checks.append("Constraints.configurationUpdate o")
        if base in ("IncrementalToolUpdateParam", "RequestIncrementalToolUpdateParam"):
            checks.append("Constraints.distinctToolChanges o")
        if base == "VideoMediaParam":
            checks.append("Constraints.increasingFrameTimes o")
        if base == "TokenCountsBody":
            checks.append("Constraints.tokenCountVideo o")
        if base in ("CreateResponse", "CreateResponseProperties"):
            checks.extend(["Constraints.streamingOptions o", "Constraints.backgroundWindow o"])
            forbidden = ["stream_id"]
        elif base == "ResponsesClientEventResponseCreate":
            forbidden = ["stream", "background", "background_options", "stream_options"]
            for k in forbidden:
                del props[k]
        if forbidden:
            checks.append(f"forbid o {quoted(forbidden)}")
        media = {
            "InputAudioUrlParam": "audioFormat o",
            "VideoMetadataCallItemParam": "videoSource o",
            "VideoReadCallItemParam": "videoSource o",
            "VideoMetadataCallOutputItemParam": "videoMetadata o",
            "VideoReadCallOutputItemParam": "videoOutput o",
            "VideoFrameParam": 'inlineMedia o "image_url"',
            "VideoAudioParam": 'inlineMedia o "audio_url"',
        }
        if "if" in node and base not in media:
            raise ValueError(f"unmapped conditional schema {name}")
        if base.startswith("ResponseAudio") and base.endswith("Event"):
            props.setdefault("response_id", {"type": "string"})
        if base == "ResponseWsErrorError":
            req.remove("param")  # Absent on the documented connection-limit error.
        if base == "Response":
            checks.append('completionSnapshot o')
            if self.names[ref_name(props["tool_choice"])] != "ToolChoiceParam":
                raise ValueError(f"unmapped tool choice in {name}")
            field_types["tool_choice"] = "ReturnedToolChoice"
        if base == "ResponseSteerFailedEventSteer":
            # The server echoes the original input even when validation failed.
            field_types["input"] = "Value"
        if name == "BetaResponseInjectEvent":
            self.union("BetaInjectToolResult", {"oneOf": self.inject_variants(props["input"]["items"])})
            field_types["input"] = "[BetaInjectToolResult]"
        if name == "BetaResponseInjectFailedEvent":
            # Only the array envelope is guaranteed for uncommitted input.
            field_types["input"] = "[Value]"
        # The snapshot's Functions request and compact result omit these.
        if base == "FunctionTool":
            req.remove("strict")
        if base == "CompactResource":
            req.remove("safety_identifier")
        if base in ("ResponseCompletedEvent", "ResponseIncompleteEvent", "ResponseFailedEvent", "ResponseQueuedEvent", "ResponseInProgressEvent"):
            status = "in_progress" if base == "ResponseInProgressEvent" else base.removeprefix("Response").removesuffix("Event").lower()
            checks.append(f'terminalStatus o "{status}"')
        if base in ("MCPApprovalResponse", "MCPApprovalResponseResource"):
            req.discard("request_id")  # Dangling sibling of approval_request_id.
            props["request_id"] = {"type": "string"}
        if req - props.keys():
            raise ValueError(f"{name} missing fields {req - props.keys()}")
        if base == "ToolAudioContent":
            checks.extend(["audioSource o", "Constraints.toolAudioUrl o"])
        if base == "ItemReferenceParam":
            checks.append("Constraints.itemReference o")
        if base in ("EasyInputMessage", "InputMessage"):
            checks.append('check (not (hasTag o "content" ["input_audio", "input_video_reference"])) "use a media input message"')
        if base == "ToolOutputWithAudio":
            # 'contains' is only used as a negative guard in Item.
            props["output"] = dict(props["output"], items={"$ref": "#/components/schemas/FunctionAndCustomToolCallOutput"})
        fields, enc, dec, params, args = [], [], [], [], []
        for key, prop in props.items():
            if key in req and "const" in prop:
                tag = quoted(prop["const"])
                checks.append(f'literal o "{key}" {tag}')
                enc.append(f'required "{key}" ({tag} :: Text)')
                continue
            checks.extend(restrictions(base, key, prop))
            suffix = pascal(key)
            field = lower(name) + suffix
            outbound = (closed_variants or (key == "tools" and base in REQUEST_TOOL_FIELDS)
                        or (key == "text" and base in REQUEST_TEXT_FIELDS))
            typ = field_types.get(key) or self.shape(name + suffix, prop, outbound)
            self.uses(name, typ)
            if key in req:
                params.append(typ)
                args.append("v" + str(len(params)))
                enc.append(f'required "{key}" ({field} x)')
                decoder = f'o .: "{key}"'
            else:
                typ = app("Optional", typ)
                args.append("Omitted")
                enc.append(f'optional "{key}" ({field} x)')
                decoder = f'field o "{key}"'
            if base == "ResponseCompletedEvent" and key == "response":
                status_field = lower(typ) + "Status"
                decoder = f"completedEventResponse (\\snapshot -> snapshot {{ {status_field} = Omitted }}) o"
            dec.append(decoder)
            fields.append(f"{field} :: {typ}")
        if base in media:
            # Check bounds before decoding large inline payloads.
            checks.append("Constraints." + media[base])
        keys = quoted(list(props))
        other = "mempty"
        if node.get("additionalProperties") is False:
            checks.append("closed o " + keys)
        else:
            field = lower(name) + "Extra"
            other = f"({field} x)"
            if forbidden:
                other = f"(extras {other} {quoted(forbidden)})"
            fields.append(f"{field} :: Object")
            dec.append(f"pure (extras o {keys})")
            args.append("mempty")
        data = f"data {name} = {name}"
        if fields:
            data += "\n  { " + "\n  , ".join(fields) + "\n  }"
        constructor = name + " <$> " + "\n      <*> ".join(dec) if dec else "pure " + name
        self.emit(name, "\n".join([
            data + " deriving (Eq, Show)",
            f"instance ToJSON {name} where",
            f'  toJSON {"x" if fields else "_"} = build {other}',
            "    [ " + "\n    , ".join(enc) + "\n    ]",
            f"instance FromJSON {name} where",
            f'  parseJSON = withObject "{name}" $ \\o -> do',
            *["    " + c for c in checks], "    " + constructor]))
        if len(params) < len(fields):
            signature = " -> ".join(params + [name])
            inputs = "".join(" v" + str(i+1) for i in range(len(params)))
            self.emit("mk" + name, f"mk{name} :: {signature}\nmk{name}{inputs} = {name} " + " ".join(args), False)

    def custom_output_param(self, prefix):
        # Item excludes ToolOutputWithAudio. Its remaining parts are exactly
        # InputContent, which is closed to unknown tags unlike returned output.
        name = prefix + "CustomToolCallOutput"
        result = self.schemas[name]
        props = result["properties"]
        text, parts = choices(props["output"])
        content = {"$ref": f"#/components/schemas/{prefix}InputContent"}
        audio = {"$ref": f"#/components/schemas/{prefix}ToolAudioContent"}
        if choices(self.resolve(parts["items"])) != [*choices(self.resolve(content)), audio]:
            raise ValueError(f"unmapped custom tool output parts in {name}")
        output = dict(props["output"], oneOf=[text, dict(parts, items=content)])
        self.record(name + "ItemParam", dict(result, properties=dict(props, output=output)))

    def inject_variants(self, items):
        # BetaInputItem also admits messages and replay. The pending-input
        # stubs identify client-owned results separately from approvals.
        ordinary, *audio = choices(items)
        if ref_name(ordinary) != "BetaInputItem" or [ref_name(v) for v in audio] != [
                "BetaResponsesFunctionCallOutputItemParam", "BetaResponsesCustomToolCallOutputItemParam"]:
            raise ValueError("unmapped injection input")
        stubs = choices(self.schemas["BetaResponseSteerRequiredInput"])
        outputs = {tag: stub["properties"] for stub in stubs
                   for tag in self.tags(stub) if tag.endswith("_output")}
        results = {tag: item for item in choices(self.schemas["BetaItem"])
                   for tag in self.tags(item) if tag in outputs}
        if results.keys() != outputs.keys():
            raise ValueError(f"unmapped client tool results: {outputs.keys() - results.keys()}")
        # A replayed server search cannot resume a client-owned call.
        search = self.resolve(results["tool_search_output"])
        results["tool_search_output"] = dict(
            search, properties=dict(search["properties"], execution=outputs["tool_search_output"]["execution"]),
            required=[*search["required"], "execution"])
        return [*results.values(), *audio]

    def returned_instruction(self, prefix, item):
        # Response.instructions reuses InputItem. Select the records whose
        # nested parts or tools need reply codecs before the ordinary inputs.
        if ref_name(item) != prefix + "InputItem":
            raise ValueError("unmapped response instruction")
        variants = {ref_name(unwrap(v)): v for v in choices(self.schemas[prefix + "Item"])}
        selected = ["OutputMessage", "InputMessage", "CustomToolCallOutput", "FunctionCallOutputItemParam",
                    "ToolSearchOutputItemParam", "AdditionalToolsItemParam", "ResponseConfigurationUpdateItemParam",
                    *REPLAY_CALLS]
        if prefix == "Beta":
            selected.append("AgentMessageItemParam")
        records = [variants[prefix + n] for n in selected]
        name = prefix + "ReturnedInstruction"
        self.union(name, {"anyOf": [*records, item]}, preserve_unknown_tags=True)
        return "[" + name + "]"

    def instruction_case(self, prefix, ctor, variant):
        source = ref_name(unwrap(variant))
        base = source.removeprefix("Beta")
        schema = self.schemas[source]
        if base in REPLAY_CALLS:
            return source, "parseJSON"
        # An unfamiliar part in one message union must never hide a malformed
        # known part from the other. The media exclusions also apply on replies.
        if base == "OutputMessage":
            inputs = sorted(self.reply_tags(self.schemas[prefix + "ReturnedInputContent"]))
            return source, f'withoutParts "content" {quoted(inputs)}'
        if base == "CustomToolCallOutput":
            guard = self.resolve(variant["not"])["properties"]["output"]["contains"]
            return source, f'withoutParts "output" {quoted(self.tags(guard))}'

        typ = ctor + "Item"
        if base == "InputMessage":
            # EasyInputMessage adds assistant and phase, permits a missing
            # tag and accepts text as well. Text stays in InputItem below.
            easy = self.schemas[prefix + "EasyInputMessage"]["properties"]
            fields = dict(schema["properties"], role=easy["role"], phase=easy["phase"])
            self.record(typ, dict(schema, properties=fields), type=source + "Type",
                        role="EasyInputMessageRole", status=source + "Status", content="[ReturnedInputContent]")
            excluded = schema["not"]["properties"]["content"]["contains"]
            outputs = self.reply_tags(self.schemas[prefix + "OutputMessageContent"])
            return typ, f'withoutParts "content" {quoted(sorted(outputs.union(self.tags(excluded))))}'
        if base in ("FunctionCallOutputItemParam", "AgentMessageItemParam"):
            # These inline part unions have different required fields from
            # returned tool outputs. Retain the input shapes for known tags.
            self.record(typ, schema)
            field = "output" if base == "FunctionCallOutputItemParam" else "content"
            return typ, f'withoutParts "{field}" ["input_audio", "input_video_reference"]'
        if base == "ResponseConfigurationUpdateItemParam":
            self.record(typ, schema, reasoning=source + "Reasoning", text=prefix + "ResponseConfigurationUpdateText")
        elif base == "ToolSearchOutputItemParam":
            self.record(typ, schema, tools="[ReturnedSearchTool]")
        else:
            self.record(typ, schema, tools="[ReplayTool]")
        return typ, "parseJSON"

    def union(self, name, node, closed_variants=False, *, preserve_unknown_tags=False):
        base = name.removeprefix("Beta")
        prefix = "Beta" if base != name else ""
        closed_variants = closed_variants or base in ("ResponseContextTool", "ToolSearchOutputTool")
        key = node.get("discriminator", {}).get("propertyName", "type")
        variants = choices(node)
        if base == "ResponseSteerInputItem":
            # ResponseSteerInput limits the message fields and makes type optional.
            # Reuse the user content codec, but reserve tool results for create.
            message = prefix + "UserMessageItemParam"
            if [ref_name(v) for v in variants] != [message, prefix + "FunctionCallOutputItemParam"]:
                raise ValueError(f"unmapped steering variant in {name}")
            props = self.schemas[message]["properties"]
            self.record(name, {
                "properties": {k: props[k] for k in ("type", "role", "content")},
                "required": ["role", "content"],
                "additionalProperties": False,
            }, content=self.names[message] + "Content")
            return
        cases, enc, dec, seqs, projections = [], [], [], [], []
        by_tag = collections.defaultdict(list)
        if base == "ResponsesServerEvent":
            # The server union spells out the stream subset again as 58 allOfs.
            stream = prefix + "ResponsesWebSocketStreamEvent"
            members = choices(self.schemas[stream]["allOf"][0])
            actual = [v["allOf"] for v in variants if "allOf" in v]
            if [x[0] for x in actual] != members or not all(
                    list(x[1]["properties"]) == ["stream_id"] for x in actual):
                raise ValueError(f"{name} disagrees with {stream}")
            variants = [v for v in variants if "allOf" not in v]
            ctor = prefix + "ServerStream"
            cases.append(f"{ctor} {stream}")
            enc.append(f"    {ctor} y -> toJSON y")
            for member in members:
                by_tag[self.tags(member)[0]].append(f"{ctor} <$> parseJSON x")

        tagged = all(self.tags(v, key) for v in variants)
        for i, variant in enumerate(variants, start=1):
            v = unwrap(variant)
            tags = self.tags(v, key)
            label = ref_name(v).removeprefix("Beta") if "$ref" in v else {
                "string": "Text", "integer": "Integer", "number": "Number",
                "boolean": "Bool", "array": "Items"}.get(v.get("type"), f"Case{i}")
            if base in ("InputParam", "ResponsesWebSocketInput") and i == 3:
                label = "MediaItems" if base == "InputParam" else "SocketItems"
            if len(tags) == 1 and base not in ("InputAudioParam", "ItemResource"):
                label = pascal(tags[0].removeprefix("response."))
            if base == "ReturnedToolChoice":
                label = label.removeprefix("ToolChoice")
            if base == "InjectToolResult" and "$ref" in v and ref_name(v).startswith("BetaResponses"):
                label += "WithAudio"
            start = {"ResponsesClientEvent": "Client", "ResponseStreamEvent": "Stream", "InjectToolResult": "Inject",
                     "ResponsesServerEvent": "Server", "ResponsesWebSocketStreamEventPayload": "Socket"}
            ctor = prefix + start.get(base, base) + pascal(label)
            if any(c.startswith(ctor + " ") for c in cases):
                ctor += str(i)
            decoder = "parseJSON"
            if base == "ResponseInstructionsValue" and v.get("type") == "array":
                typ = self.returned_instruction(prefix, v["items"])
            elif base == "ReturnedInstruction" and ref_name(v) != prefix + "InputItem":
                typ, decoder = self.instruction_case(prefix, ctor, variant)
            elif base == "Item" and ref_name(v) == prefix + "OutputMessage":
                typ = prefix + "ReplayMessage"
                self.record(typ, self.resolve(v), closed_variants=True, status=prefix + "OutputMessageStatus")
            elif base == "Item" and ref_name(v).removeprefix("Beta") in REPLAY_CALLS:
                # Close nested actions, results, errors and callers on replay.
                # Reuse the reply's enum types, which are already closed.
                source = ref_name(v)
                typ = prefix + "Replay" + source.removeprefix("Beta")
                record = self.resolve(v)
                enums = {k: source + pascal(k) for k, prop in record["properties"].items() if "enum" in prop}
                self.record(typ, record, closed_variants=True, **enums)
            else:
                option = ctor + "Param" if base == "InjectToolResult" else f"{name}Option{i}"
                typ = self.shape(option, v, closed_variants)
            if typ == "ToolSearchOutputNamespaceToolParam" and base == "ReturnedSearchTool":
                typ = "ReturnedSearchNamespace"
            if typ == "NamespaceToolParam" and base in ("Tool", "ReplayTool", "ConfigurationToolDefinition"):
                typ = "ReturnedNamespace"
            if "not" in variant and base != "ReturnedInstruction":
                if typ != prefix + "CustomToolCallOutput" or ref_name(variant["not"]) != prefix + "ToolOutputWithAudio":
                    raise ValueError(f"unmapped negative guard in {name}")
                # Generate once for Item and reuse the same request type in injection.
                if base == "Item":
                    self.custom_output_param(prefix)
                typ += "ItemParam"
            self.uses(name, typ)
            cases.append(app(ctor, typ))
            enc.append(f"    {ctor} y -> toJSON y")
            branch = self.resolve(v)
            if branch.get("type") == "string" and ("minLength" in branch or "maxLength" in branch):
                decoder = "boundedText " + bounds(branch.get("minLength"), branch.get("maxLength"))
            if branch.get("type") == "array" and ("minItems" in branch or "maxItems" in branch):
                decoder = "boundedArray " + bounds(branch.get("minItems"), branch.get("maxItems"))
            parser = f"{ctor} <$> {decoder} x"
            if typ == "MCPTool" and closed_variants:
                parser = f"Constraints.mcpEndpoint o *> ({parser})"
            dec.append(parser)
            for tag in tags:
                by_tag[tag].append(parser)
            if base == "ResponseStreamEvent":
                seqs.append(f"  {ctor} y -> Just ({lower(typ)}SequenceNumber y)")
            if base == "ResponsesWebSocketStreamEventPayload":
                projections.append(f"  {ctor} y -> {prefix}Stream{label} y")

        if tagged:
            parser = [f'  parseJSON x = withObject "{name}" (\\o -> do',
                      f'    tag <- o .: "{key}"', "    case (tag :: Text) of"]
            parser += [f'      {quoted(k)} -> ' + " <|> ".join(ps) for k, ps in by_tag.items()]
            # Requests use closed subsets. Unfamiliar replies stay inspectable.
            if closed_variants or base in ("ResponsesClientEvent", "ResponsesWebSocketStreamEventPayload", "InjectToolResult",
                        "InputContent", "InputAudioFormat",
                        "InputAudioParam", "VideoReferenceParam", "VideoInputItemParam") or "Param" in base:
                parser.append(f'      _ -> fail "unrecognized {name}") x')
            else:
                self.open_unions.add(name)
                cases.append(f"Unknown{name} Object")
                enc.append(f"    Unknown{name} o -> Object o")
                parser.append(f"      _ -> pure (Unknown{name} o)) x")
        else:
            parser = []
            if preserve_unknown_tags:
                self.open_unions.add(name)
                # Dispatch before trying the codecs. A malformed known item
                # must never become an unknown object after a parse failure.
                known = quoted(sorted(self.reply_tags(node)))
                cases.append(f"Unknown{name} Object")
                enc.append(f"    Unknown{name} o -> Object o")
                parser += ["  parseJSON x@(Object o)",
                           f"    | Just tag <- tagOf x, tag `notElem` {known} = pure (Unknown{name} o)"]
            if base in ("InputParam", "ResponsesWebSocketInput", "TokenCountsBodyInputValue"):
                parser += ["  parseJSON x = do", "    Constraints.finalCompactionTrigger x",
                           "    " + "\n      <|> ".join(dec)]
            else:
                parser.append("  parseJSON x = " + "\n    <|> ".join(dec))
        if base == "InputAudioParam":
            parser = ["  parseJSON x = do", '    withObject "audio source" audioSource x',
                      *["  " + p if i else "    " + p.split(" = ", 1)[1] for i, p in enumerate(parser)]]
        self.emit(name, "\n".join([
            "data " + name + " = " + "\n  | ".join(cases) + " deriving (Eq, Show)",
            f"instance ToJSON {name} where", "  toJSON x = case x of", *enc,
            f"instance FromJSON {name} where", *parser]))
        if seqs:
            fun = lower(prefix + "EventSequence")
            self.emit(fun, "\n".join([f"{fun} :: {name} -> Maybe Integer", f"{fun} x = case x of",
                                     *seqs, f"  Unknown{name} _ -> Nothing"]), False)
        if projections:
            fun = lower(prefix + "AsStreamEvent")
            self.emit(fun, "\n".join([f"{fun} :: {name} -> {prefix}ResponseStreamEvent",
                                     f"{fun} x = case x of", *projections]), False)

    def socket_stream(self, name, node):
        events, lane = node["allOf"]
        if list(lane["properties"]) != ["stream_id"]:
            raise ValueError("unmapped WebSocket envelope")
        self.union(name + "Payload", events)
        stem = "betaSocket" if name.startswith("Beta") else "socket"
        self.emit(name, f"""data {name} = {name}
  {{ {stem}StreamId :: Optional Text
  , {stem}Payload :: {name}Payload
  }} deriving (Eq, Show)
instance ToJSON {name} where
  toJSON ({name} lane event) = addLane lane (toJSON event)
instance FromJSON {name} where
  parseJSON = withObject "{name}" $ \\o ->
    {name} <$> field o "stream_id" <*> parseJSON (Object (extras o ["stream_id"]))""")

    def modules(self):
        # Keep each family small enough to build in ordinary CI. Assign each
        # reference closure once, in dependency order. Only the two facades
        # re-export earlier groups.
        groups = [
            ("Tools", ["Tool", "ToolChoiceParam", "ResponseContextTool", "TextResponseFormatConfiguration"]),
            ("Content", ["ReturnedInputContent", "OutputMessageContent", "FunctionAndCustomToolCallOutput",
                         "ResponseUsage", "ImageGenToolCall", "ComputerToolCall"]),
            ("Outputs", ["OutputItem"]),
            ("Inputs", ["InputParam", "ResponsesWebSocketInput"]),
            ("Resources", ["CreateResponse", "Response", "ResponseItemList", "TokenCountsBody",
                           "CompactResource", "CompactResponseMethodPublicBody", "ErrorResponse",
                           "DeletedResponse", "TokenCountsResource"]),
            ("Stable", list(SOCKETS) + ["ResponseStreamEvent"]),
            ("BetaItems", ["BetaInputParam", "BetaResponsesWebSocketInput", "BetaOutputItem"]),
            ("Beta", [n for n in self.schemas if n.startswith("Beta")]),
        ]
        files, declared, modules = {}, set(), {}
        for module, roots in groups:
            todo = list(roots)
            members = set()
            while todo:
                n = todo.pop()
                if n in declared or n in self.shared:
                    continue
                declared.add(n)
                members.add(n)
                todo.extend(r.split("/")[-1] for r in refs(self.schemas[n]))
            code = self.module(module, members, modules)
            files[OUT / (module + ".hs")] = code
            if module == "Stable":
                modules = {"Stable": set(self.exports).union(*modules.values())}
            else:
                modules[module] = set(self.exports)
        if set(self.schemas) != self.shared | declared:
            raise ValueError(f"unmapped types: {self.schemas.keys() - self.shared - declared}")
        self.check_request_types()
        return files

    def module(self, module, members, modules):
        self.source = []
        self.exports = {}
        for schema in sorted(members):
            node = self.schemas[schema]
            name = self.names[schema]
            if name.removeprefix("Beta") == "ResponsesWebSocketStreamEvent":
                self.socket_stream(name, node)
            else:
                self.generate(name, node)
                if name in REQUEST_TYPES:
                    self.generate("Request" + name, node, closed_variants=True)
                if name == "ToolChoiceParam":
                    self.union("ReturnedToolChoice", node, preserve_unknown_tags=True)
                if name == "ToolSearchOutputTool":
                    self.union("ReturnedSearchTool", node)
                if name in ("NamespaceToolParam", "ToolSearchOutputNamespaceToolParam"):
                    # Loaded functions allow dotted names. Preserve that distinction
                    # inside returned instructions, including future member tags.
                    result = "ReturnedNamespace" if name == "NamespaceToolParam" else "ReturnedSearchNamespace"
                    self.union(result + "Member", node["properties"]["tools"]["items"])
                    self.record(result, node, tools="NonEmpty " + result + "Member")
        source = "\n\n".join(self.source)
        tokens = set(re.findall(r"\w+", source))
        imports = ["import Control.Applicative ((<|>))"] if "<|>" in source else []
        imports.append("import Data.Aeson (FromJSON(..), Object, ToJSON(..), Value(..), withObject, withText, (.:))")
        for name, library in [("KeyMap", "Aeson.KeyMap"), ("NonEmpty", "List.NonEmpty"),
                              ("Scientific", "Scientific"), ("Text", "Text")]:
            if name in tokens:
                imports.append(f"import Data.{library} ({name})")
        imports.append("import OpenAI.Responses.Internal.Wire")
        if "Constraints." in source:
            imports.append("import qualified OpenAI.Responses.Internal.Constraints as Constraints")
        exports = list(self.exports.values())
        for previous, names in modules.items():
            path = "OpenAI.Responses.Internal." + previous
            reexport = module == "Stable" or (module == "Beta" and previous == "BetaItems")
            if reexport:
                exports.append("module " + path)
            if reexport or names & tokens:
                imports.append("import " + path)
        return "\n".join([
            "-- Generated by tools/responses.py. Edit the generator, then regenerate.",
            "{-# LANGUAGE OverloadedStrings #-}",
            "-- Avoid expensive specialization of hundreds of mutually dependent codecs.",
            "{-# OPTIONS_GHC -O0 #-}",
            f"module OpenAI.Responses.Internal.{module}",
            "  ( " + "\n  , ".join(exports), "  ) where", "",
            *imports, "", source, ""])

    def rows(self):
        for name, node in sorted(self.schemas.items()):
            yield "\t".join(["schema", name, self.names[name], describe(node), fingerprint(node)])


def examples(spec, generator):
    """Read example JSON as data only. Never run the example commands."""
    schemas = generator.schemas
    names = generator.names
    for path, methods in spec["paths"].items():
        if not path.startswith("/responses"):
            continue
        prefix = "Beta" if "?" in path else ""
        for op in methods.values():
            samples = op["x-oaiMeta"]["examples"]
            for sample in samples if isinstance(samples, list) else [samples]:
                label = op["operationId"] + " " + sample.get("title", "")
                if "requestBody" in op:
                    body = op["requestBody"]["content"]["application/json"]["schema"]
                    raw = sample["request"]["curl"].split("-d '", 1)[1].strip()
                    yield names[ref_name(body)], label, json.loads(raw.removesuffix("'"))
                if sample["response"].startswith("event:"):
                    for line in sample["response"].splitlines():
                        if line.startswith("data: {"):
                            yield prefix + "ResponseStreamEvent", label, json.loads(line[5:])
                else:
                    body = op["responses"]["200"]["content"]["application/json"]["schema"]
                    yield names[ref_name(body)] if "$ref" in body else "DeletedResponse", label, json.loads(sample["response"])
    for name, node in schemas.items():
        example = node.get("x-oaiMeta", {}).get("example")
        if not example:
            continue
        prefix = "Beta" if name.startswith("Beta") else ""
        value = json.loads(example)
        if name.endswith("ResponseItemList"):
            yield names[name], name, value
        for event in ("ResponseStreamEvent", "ResponsesClientEvent", "ResponsesServerEvent"):
            if "#/components/schemas/" + name in refs(schemas[prefix + event]):
                yield prefix + event, name, value
    for name, response in spec["components"]["responses"].items():
        for sample in response["content"]["application/json"].get("examples", {}).values():
            yield "ErrorResponse", name, sample["value"]


def missing_fields(generator):
    # A tag-only object must fail when *all* variants with this tag require
    # more data. This catches accidental unknown fallbacks even for schema
    # branches that lack an upstream example.
    for root in ("ResponseStreamEvent", "ResponsesServerEvent", "ResponsesClientEvent",
                 "OutputItem", "Tool", "ItemResource", "ItemField", "Annotation",
                 "OutputMessageContent", "ReturnedInputContent", "OutputContent"):
        for name in (root, "Beta" + root):
            if name in generator.shared:
                continue
            required = collections.defaultdict(list)
            for branch in choices(generator.schemas[name]):
                record = generator.flatten(branch)
                tags = generator.tags(branch)
                if not tags:
                    raise ValueError(f"unmapped discriminator in {name}")
                for tag in tags:
                    required[tag].append(set(record["required"]) - {"type"})
            for tag, fields in required.items():
                if all(fields):
                    yield name, "reject incomplete " + tag, {"type": tag}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spec", type=Path)
    parser.add_argument("--write", action="store_true", help="regenerate files instead of checking")
    parser.add_argument("--examples", action="store_true", help="exercise the built library against pinned examples")
    options = parser.parse_args()
    raw = options.spec.read_bytes()
    spec = json.loads(raw)
    schemas, rows = inventory(spec)
    generator = Generator(schemas)
    outputs = generator.modules()
    outputs[INVENTORY] = "\n".join([*rows, *generator.rows()]) + "\n"
    print(f"14 HTTP operations, {len(schemas)-1} named schemas and inline deletion result")
    failed = False
    if hashlib.sha256(raw).hexdigest() != PIN:
        print("OpenAPI does not match the pinned snapshot", file=sys.stderr)
        failed = True
    for path, content in outputs.items():
        if path.exists() and path.read_text() == content:
            continue
        if options.write and not failed:
            path.write_text(content)
        else:
            print(f"unmapped schema, operation or generated file drift: {path}", file=sys.stderr)
            failed = True
    if options.examples and not failed:
        fixtures = [(True, *x) for x in examples(spec, generator)]
        fixtures.extend((False, *x) for x in missing_fields(generator))
        return subprocess.run(
            ["stack", "exec", "--", "runghc", "-package=openai-responses-api", "tools/CheckExamples.hs"],
            cwd=ROOT, input=json.dumps(fixtures).encode()).returncode
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
