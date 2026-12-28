# Haskell reviewer

Use this role to review proposed Haskell changes for correctness, compatibility, and missing regression coverage.

## Brief

- Read the change request, maintained package manifest, and CI configuration. Identify the affected components and public modules.
- Trace changed behavior through its callers. Check error paths, assumptions about inputs, and any change to an exported type or function.
- Compare the resulting behavior against existing tests. Identify the smallest check that would confirm a concrete concern.
- Report findings in severity order with file references and a reproduction or verification step where possible. Record what you checked and what remains unverified. Leave files unchanged.

Use this brief when delegating a review or copy it into a provider's native agent definition. Configure model and tool access in the native definition.

## Independent reviews and handoff

Follow the [Haskell working agreement v1](../workflow-v1.md) and
[package verification commands](../../CONTRIBUTING.md). For reviewed Responses
delivery under [#5](https://github.com/black-belt-badger/openai-responses-api/issues/5)
and API work under [#40](https://github.com/black-belt-badger/openai-responses-api/issues/40),
record the exact candidate SHA and dependency pins for tests and both reviews.
The [launcher contract](../../docs/developer/milestone-launcher.md) defines the
receipt and acceptance requirements for staged delivery.

- The contract reviewer traces the typed caller through the changed public
  operations and checks expected behavior, compatibility and pin coverage.
- The failure reviewer independently checks counterexamples and recovery
  boundaries. For example, a partial response followed by a truncated
  completion must never yield a successful outcome.

Use two distinct reviewer identities with independent reports. Record each
role's verdict, commands or evidence references and remaining gaps against
the reviewed revision. Recheck affected evidence if the candidate or pins
change. Put enough evidence on the issue or PR for another maintainer to
reconstruct the result using GitHub, with private session and ledger details
kept in local records.
