# openai-responses-api

Wire types for text requests and response text extraction. A community project from Black Belt Badger.

Build and run the offline suite with `stack test` (Stack 3.11.1, GHC 9.10.3).

Related packages: [client](https://github.com/black-belt-badger/openai-responses-client), [demo](https://github.com/black-belt-badger/openai-responses-demo). See [contributor guidance](CONTRIBUTING.md).

Decode a Responses body as `Response` to inspect its `outcome` and ordered `output`. A message can contain both `Answer` and `Refusal` parts. An `Incomplete` outcome retains its optional reason and any partial output. A `Failed` outcome retains the service error. A `ToolCall` carries the call ID, function name and JSON argument string. `completedText` projects a successfully finished response into the original text interface and reports refusals and unfinished responses as errors.

The [milestone launcher](docs/developer/milestone-launcher.md) coordinates the three SDK repositories. Run `tools/milestone/dry-run` for its offline qualification.
