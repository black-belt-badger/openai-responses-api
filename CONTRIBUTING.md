# Contributing

Before editing for a GitHub issue, use its Development section or `gh issue develop` to create or reuse a linked branch containing the issue number. Open a pull request against main.
After the PR opens, verify its head branch and linked issue with
`gh pr view --json headRefName,headRefOid,closingIssuesReferences`.
GitHub moves the Development link from the branch to the PR at that point.
See [GitHub’s issue branch documentation](https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/creating-a-branch-for-an-issue).

## Local verification

Edit package.yaml and regenerate the Cabal file with Stack. Run `stack test` and `bash .agents/commands/check-patch.sh`. Name Hspec modules *Spec.hs and export spec. Tests run offline after dependencies have been installed.

Stack enables the Cabal `strict` flag. See the [API source release
checks](docs/developer/api-source-release.md) for unpacked archive verification.

## Agree on scope and record evidence

Use the [Haskell working agreement v1](.agents/workflow-v1.md) and the
[Haskell reviewer brief](.agents/agents/haskell-reviewer.md). Record the caller,
expected behavior, counterexample, affected packages and stopping point in the
owning issue. Before editing, reconcile existing PRs, worktrees, active jobs and
CI attempts. Keep the remote, issue, target branch, base SHA, linked working
branch and exact checkout path in your local record.

## Exercise the Responses caller and negative control

From the repository root with Stack 3.11.1, GHC 9.10.3 and the locked dependencies
installed, run the package checks above and then:

```sh
stack exec -- runghc -Wall -Werror -package=openai-responses-api docs/user/Example.hs
stack test --test-arguments='--match "never reports success for a delta followed by a truncated final payload"'
```

[Example.hs](docs/user/Example.hs) uses `fixture-model`, the prompt
`Look up the opening time`, and the typed `lookup` function with an empty
parameter object and `strict: false`. It prints the HTTP create body and the
WebSocket create event. A synthetic reply carries response `resp_A` and
function call `call_C` through the two continuation builders with output
`09:00`. Both continuation payloads must preserve those IDs.

[CandidateBoundarySpec](test/CandidateBoundarySpec.hs) feeds a text delta with
sequence number 1 and text `part` to the stable SSE decoder. The decoded
event has no terminal outcome. The same test removes the final byte from a
synthetic completion and requires stable and beta SSE and WebSocket decoders to
reject it, with no successful outcome. The negative control passes when the
bad input is rejected. Read the adjacent complete-payload case for the positive
assertion. These checks cover the API package's typed builders, wire decoding
and outcome projection. Client transport and EOF handling, demo integration
and hosted interoperability require their own evidence. See the
[Responses coverage guide](docs/developer/responses-coverage.md) for the
additional offline snapshot checks for #40.

## Recover a milestone delivery

For [#5](https://github.com/black-belt-badger/openai-responses-api/issues/5),
follow the [launcher operator contract](docs/developer/milestone-launcher.md).
After an interrupted delivery, reconcile the private ledger with provider run
status, advertised branch SHA, native PR delivery, tests and review evidence
before resuming. Keep the original config bytes and state directory. A known
run ID is observed again on restart. If a submission reply was lost, follow
the journaled intent and the launcher's original idempotency key. Hold a fresh
submission while the outcome is unknown. A repeated invocation with matching
acceptance reuses the recorded result. Stale SHAs or pins and missing delivery,
tests or review evidence block advancement. The operator contract documents
the offline `interrupt`, `recovery` and `handoff` scenarios.

## Leave a reconstructable PR

Use one ordinary change per family for independent reconstruction. From the
issue and PR, a maintainer should be able to identify the accepted scope, base
and head SHAs, diff, fixtures, commands, results, review roles, dependency pins
and evidence gaps. Link to evidence accessible to that maintainer and include
a shareable summary when a receipt or transcript is private. Check closing
references and keep outstanding acceptance visible on the issue or open parent.

Before an authorized merge, record the combined Git tree and recheck both
SHAs. After integration, match the landed SHA, tree and expected parents to
the PR, confirm target reachability and inspect later changes for reversals.
Verify each applicable push workflow by event, SHA and attempt. Leave one dated
PR handoff covering verified behavior, checks, downstream coverage, release
availability, gaps and next owner. Package publication and live-service checks
each require a separate decision and evidence.

## Offline inventory

Use the [inventory guide](tools/inventory/README.md) to compare dated API references and run the offline drift controls.
