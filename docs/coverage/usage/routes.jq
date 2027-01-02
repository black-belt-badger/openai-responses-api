.components.schemas as $schemas
| def resolve: .["$ref"] | split("/") | last | $schemas[.];
  .paths | to_entries[]
| select(.key | test("^/organization/(usage/|costs$)"))
| .key as $route
| .value.get
| ([.parameters[] | select(.name == "group_by") | .schema
    | .. | objects | (.enum // (select(has("$ref")) | resolve | .enum))]
   | add) as $groups
| (.responses["200"].content["application/json"].schema | resolve
   | .properties.data.items | resolve | .properties.results.items
   | (.oneOf[]? // select(has("$ref"))) | resolve
   | select(.properties.object | (.const // .enum[0]) ==
       ($route | ltrimstr("/") | gsub("/"; ".") | sub("_search_calls$"; "_searches") | . + ".result"))) as $result
| [$route, ($groups | join(",")), ($result.properties | keys | join(","))]
| @tsv
