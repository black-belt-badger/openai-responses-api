#!/usr/bin/env bash
set -euo pipefail

reference=${1:?Supply the pinned new.json}
directory=docs/coverage/models
fixtures="$directory/fixtures.json"
detail='/models/{model}'

git show b57471ba09de77c5231462977761e579eacef78f:tools/inventory/catalog.tsv |
  awk -F '\t' '
    $7 == "/models" || $7 == "/models/{}" {
      if ($3 != "unresolved" || $4 != "HTTP" || $5 != "v1") exit 1
      rows[$6 " " $7]++
      total++
    }
    END {
      if (total != 3 || rows["GET /models"] != 1 ||
          rows["GET /models/{}"] != 1 || rows["DELETE /models/{}"] != 1) exit 1
    }
  '

jq -e --arg detail "$detail" '
  def response($code): .responses[$code].content["application/json"].schema["$ref"];
  .paths as $paths | .components.schemas as $schemas |
  ($paths["/models"] | keys == ["get"]) and
  ($paths[$detail] | keys == ["delete", "get"]) and
  ($paths["/models"].get | response("200") == "#/components/schemas/ListModelsResponse") and
  ($paths[$detail].get |
    response("200") == "#/components/schemas/Model" and
    response("403") == "#/components/schemas/PermissionErrorResponse" and
    response("404") == "#/components/schemas/ErrorResponse") and
  ($schemas.ListModelsResponse |
    (.required | sort) == ["data", "first_id", "has_more", "last_id", "object"] and
    (.properties | keys) == ["data", "first_id", "has_more", "last_id", "object"] and
    .properties.data.items["$ref"] == "#/components/schemas/Model") and
  ($schemas.Model |
    (.required | sort) == ["created", "id", "object", "owned_by"] and
    (.properties | keys) == ["created", "id", "object", "owned_by", "shutdown_date"] and
    .properties.id.type == "string" and
    (.properties.id | has("enum") | not) and
    .properties.shutdown_date.anyOf == [{"type":"string","format":"date"},{"type":"null"}])
' "$reference" >/dev/null
echo 'PASS pinned inventory and schema'

route_check='all(.[]; .method == "GET" and (.path == "/models" or .path == $detail))'
jq -e --arg detail "$detail" "$route_check" "$fixtures" >/dev/null
if jq '.[0].method = "DELETE" | .[0].path = "/models/{model}"' "$fixtures" |
   jq -e --arg detail "$detail" "$route_check" >/dev/null; then
  echo 'FAIL discovery allowed DELETE' >&2
  exit 1
fi
echo 'PASS discovery-only routes and DELETE rejection'

jq -e --slurpfile schema "$reference" '
  def fields($name):
    . as $body | $schema[0].components.schemas[$name] as $shape |
    all($shape.required[]; . as $field | $body | has($field)) and
    all(keys[]; . as $field | $shape.properties | has($field));
  def model:
    fields("Model") and
    (.id | type == "string") and .object == "model" and
    (.created | type == "number" and floor == .) and (.owned_by | type == "string");
  def list:
    fields("ListModelsResponse") and .object == "list" and
    (.data | type == "array" and all(.[]; model)) and .has_more == false and
    .first_id == .data[0].id and .last_id == .data[-1].id;
  def scenario($case; $path; $status):
    map(select(.case == $case and .path == $path and .status == $status)) |
    if length == 1 then .[0].body else error("missing or duplicate " + $case) end;
  "/models/{model}" as $detail |
  length == 6 and
  (scenario("empty"; "/models"; 200) | list and .data == []) and
  (scenario("open-id"; "/models"; 200) |
    list and (.data | length == 1) and
    (.data[0] | .id == "fixture:unlisted-v2" and (has("shutdown_date") | not))) and
  (scenario("null-date"; $detail; 200) |
    model and .id == "fixture:unlisted-v2" and has("shutdown_date") and .shutdown_date == null) and
  (scenario("dated"; $detail; 200) | model and .shutdown_date == "2027-06-30") and
  (scenario("denied"; $detail; 403) | fields("PermissionErrorResponse") and (.error | type == "string")) and
  (scenario("inaccessible"; $detail; 404) | fields("ErrorResponse") and
    (.error | fields("Error") and (.message | type == "string") and
      (.type | type == "string") and .param == null and .code == null))
' "$fixtures" >/dev/null
echo 'PASS six discovery fixtures'
