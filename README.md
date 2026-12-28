# openai-responses-api

Typed Haskell requests, results, errors and events for the Responses API.
This Black Belt Badger community package covers the seven HTTP operations,
their beta counterparts, SSE and Responses WebSockets.

Build and run the offline suite with `stack test` (Stack 3.11.1, GHC 9.10.3).

Related packages: [client](https://github.com/black-belt-badger/openai-responses-client), [demo](https://github.com/black-belt-badger/openai-responses-demo). See [contributor guidance](CONTRIBUTING.md).

Import `OpenAI.Responses` qualified. Build a request without IO or credentials.

```haskell
{-# LANGUAGE OverloadedStrings #-}
import qualified OpenAI.Responses as R

request :: R.RequestParts
request = R.requestParts (R.Create (R.textCreate "fixture-model" "Hello"))

socket :: R.ResponsesClientEvent
socket = R.ClientCreate (R.socketCreate "fixture-model" (R.ResponsesWebSocketInputText "Hello"))
```

Run the [offline example](docs/user/Example.hs) with
`stack exec -- runghc -package=openai-responses-api docs/user/Example.hs` after
`stack test`. It builds both requests and continues a synthetic function call
using the returned response and call IDs.

See the [user guide](docs/user/README.md), [coverage and snapshot checks](docs/developer/responses-coverage.md)
and [SDK comparison](docs/developer/sdk-comparison.md).
The earlier `TextRequest`, `Response` and `completedText` interface remains in
`OpenAI.Responses.API`.

The [milestone launcher](docs/developer/milestone-launcher.md) coordinates the three SDK repositories. Run `tools/milestone/dry-run` for its offline qualification.
