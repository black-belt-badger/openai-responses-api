# Responses milestone launcher

`./run-responses-milestone CONFIG.json STATE-DIRECTORY` coordinates API, client and demo in order. It never merges a PR. Each attempt has two local ZeroShot runs.

1. `responses-reviewed-v1` implements, reviews and delivers a native PR to `main`. Its graph and runtime come unchanged from the base PR profile. On ZeroShot 17.6.2 the launcher requires the finished success output to equal `status.metadata.deliveryReceipt`. Both records must identify the same v2 ready PR, repository, target, ID, links and head SHA. The old graph added review fields to that output and finished with `delivery_unconfirmed` on [#75](https://github.com/black-belt-badger/openai-responses-api/pull/75).
2. The launcher checks the live GitHub PR and fetches its branch. It starts `responses-certify-v1` from a private checkout of that exact object. This graph has no delivery node. A script tests a Git archive of the SHA. Separate contract and failure reviewers receive distinct briefs in fresh sessions. Each writes one report and one typed verdict signal. The graph binds the delivery run ID, SHA, stage and pins directly from its input.

The coordinator and PR probe read both runs through `zeroshot status`. Each reply must identify the requested run and include a nonblank string `partId` matching `currentPartId`, even for failures. Certification requires both named tests and both verdicts to pass. Pre-existing files, worker summaries and CI status cannot approve a revision.

After checking the native delivery, live PR and fetched history, the coordinator and PR probe save the delivery terminal, receipt and source branch in one ledger update. A different terminal, a stale part or a missing or changed receipt stops replay. When the original status returns, retry with the same arguments. A legacy attempt with only the matching success terminal can then finish recording the receipt. An interrupted certification submission keeps its original key.

For certification, both commands validate the native result and check any existing receipt before recording it. They save the terminal and evidence together in one atomic ledger update, including on the first rejection. Only then do they publish `STATE-DIRECTORY/evidence/DELIVERY_RUN_ID.json`.

If publication is interrupted, retry with the same arguments. A matching replay leaves an existing receipt untouched. If the file is missing, the launcher restores it from the ledger so the bytes stay the same even when the native test results list their fields in a different order. A mismatch with the recorded terminal, evidence or file stops the run and preserves the existing records. If an older launcher already wrote conflicting records, preserve them for inspection and reconcile them against the original native status before retrying.

An older launcher could publish the receipt before saving the evidence in the ledger. On retry, both commands check fresh status against the saved terminal and fill in the missing evidence from the matching receipt. If the file is gone, they reconstruct it using the saved terminal's field order.

A failed run must be finished and carry a nonblank string reason, with no success output or delivery receipt. Both commands check this before recording a failure. The launcher applies the same checks before explicit rejection, regardless of the reason. A malformed reply leaves the attempt pending and cannot authorize rejection.

An older launcher could save an incomplete terminal, including a failure missing its reason. Retry with the same arguments. For an open attempt or an unfinished probe without a decision or evidence in the ledger or on disk, a fully validated result from the same certification run can replace the malformed terminal in one ledger update. Validated results, including rejections, and well-formed recorded failures remain binding.

## Install from the reviewed launcher checkout

Use Linux with Bash, Git, jq, coreutils, diffutils, flock, authenticated GitHub CLI access and the local ZeroShot 17.6.2 wrapper. The base profile must use native PR delivery and have separate acceptance and code agents. Check its credentials, provider policy, runtime and spend limits before authorizing any runs. The certification agents inherit those reviewer settings. Use Ruby with YAML, Stack 3.11.1, GHC 9.10.3 and cached dependencies for offline tests. Disable hosted SDK tests.

On Daedalus use Expansion for managed worktrees, campaign data and private verification scratch. Start both offline verification and installation in a Bash shell from this checkout.

```bash
set -euo pipefail
exp=/media/marek/Expansion
uuid=414069df-c1f6-4a9b-bae1-b31591264236
test "$(findmnt -rn -M "$exp" -o UUID)" = "$uuid"
test "$(findmnt -rn -M "$HOME/.local/state/zeroshot-worktrees" -o UUID)" = "$uuid"
export TMPDIR
TMPDIR=$(mktemp -d "$exp/ZeroShot/tmp/responses-gate.XXXXXXXX")
unset ZEROSHOT_BIN OPENAI_API_KEY OPENAI_RUN_LIVE
```

For offline verification, continue at [Required Hspec suites](#required-hspec-suites). After review the coordinator installs the profiles in the same environment.

```bash
tools/milestone/profile/install daedalus-default
zeroshot profile show responses-reviewed-v1
zeroshot profile show responses-certify-v1
```

The installer replaces the two named local profiles, keeps the default and installs the content-addressed test step under `${XDG_DATA_HOME:-$HOME/.local/share}/responses-milestone`. Keep the same installed profiles during a campaign. For an isolated installation test use a separate home and verify the profile list first. Setting `ZEROSHOT_STATE_DIR` alone does not isolate profiles.

After a change to `required-tests`, the coordinator must install the reviewed version before qualifying a real PR. The launcher compares the installed script with the checkout. An old qualification cannot establish that the revised step ran.

## Required Hspec suites

Prepare the compiler and a writable Stack cache for the locked snapshot and stage pins before running offline. The disposable packages use this checkout's `stack.yaml` and `stack.yaml.lock`. The API test dependencies include Hspec, hspec-core, hspec-discover and QuickCheck. To prepare them from the manifest, run `stack --system-ghc --no-install-ghc build --test --only-dependencies` during setup. The test step unsets `OPENAI_API_KEY` and `OPENAI_RUN_LIVE` and runs Stack with `--no-install-ghc` and `--only-locals` against the archived `stack.yaml`. Keep live tests disabled.

The Client and Demo suites use local HTTP servers. For an offline stage check on Daedalus, enter a private namespace with `unshare --map-current-user --keep-caps --net bash`, run `ip link set lo up` there and leave external networking disabled. The disposable qualification cases can run with loopback down.

Make the archive root a Stack project package with `packages: [.]` in `stack.yaml`. Declare every required suite in the root `package.yaml` under `tests` with its test `source-dirs`. The step uses `stack query locals` to check that the package named in this manifest resolves to the archive root. It targets each declared component as `package:test:suite`. A suite of the same name in another local package cannot substitute for a root suite.

Use the standard `hspec-discover` main, `Test.Hspec.hspec` or `Test.Hspec.Runner.hspecWith` once per suite. In the temporary archive the step adds modules under `Test.Hspec` in the first source directory of each suite. These wrap the installed runner, discovery entry point and standard example and QuickCheck functions. The step refuses to overwrite an existing module.

You can let Hpack infer the modules or list them in `other-modules` for each suite. The step resolves YAML aliases in the archived `package.yaml` and adds the runner modules to each explicit list. It keeps the suite's own entries and compiler flags, including flags shared with the library through an anchor. Suites without a list still use Hpack discovery.

Stack's `--rerun-tests` runs previously passing suites again. The certification runner uses Hspec 2.11.18 with `--ignore-dot-hspec --no-dry-run --no-rerun --no-focused-only --fail-on=focused,pending,empty --format=checks --no-color`. Hspec's `--no-rerun` prevents a previous failure report from selecting a subset. Remove focus from examples such as `fit` and resolve pending examples.

The pinned `hspec-discover` still accepts the deprecated `-optF --formatter=…` option. Its generated `hspecWithFormatter` entry point type-checks the requested formatter and passes the spec to the same certification runner as `hspec`. Certification always uses `checks` and leaves the requested formatter unevaluated.

After `evalSpec`, the runner resets extension annotations and available formatters to Hspec's defaults before parsing the options. This clears registered options and transformations such as `registerTransformation` with `filterItems`. It then clears both `configFilterPredicate` and `configSkipPredicate`. These rules apply to settings from `hspecWith` and from `modifyConfig` inside a discovered spec.

Hspec's `--fail-on=empty` detects a nonempty spec filtered down to zero. The runner requires a positive result count equal to the number of examples returned by `evalSpec`. It rejects failures and pending results, including those from cleanup hooks. Only then does it record the suite name and count. After Stack succeeds, the step requires exactly one complete record with a positive count per declared suite. Console output is diagnostic only. HTML formatting and extra summaries printed by a test do not affect the verdict.

Leave `configQuickCheckMaxSuccess` unset or supply a positive count. The runner rejects a nonpositive suite limit before execution. For the stage packages, which depend on QuickCheck directly, the step checks the effective numeric `maxSuccess` on each `prop`, `it` or `specify` property after local `modifyMaxSuccess`, `modifyArgs` and `modifyParams` changes. Zero or negative values fail the example even with `chatty = False`. A suite that depends only on Hspec can still use `prop` and `modifyMaxSuccess`. In that case the step checks the limit at the modifier. No QuickCheck console output is required.

The step ignores home and project `.hspec` files, clears `HSPEC_*` (including `HSPEC_OPTIONS`, `HSPEC_MATCH` and `HSPEC_SKIP`) and isolates Stack's user and system configuration. Remove nonempty `build.test-arguments.additional-args` and `build.skip-components` from the project's `stack.yaml` before certification. Stack can append selectors after the command line or omit an entire suite. The step rejects either setting before invoking Stack.

**Trust boundary.** The count starts with the spec that the executable test code constructs. The gate trusts that code, including spec hooks, property bodies and build logic. For example, a hook can omit examples before `evalSpec` returns, and test code can change an assertion or write a misleading record. Custom runners, manual calls to QuickCheck and code that bypasses the standard constructors are outside the supported workflow. A separate runner that only prints a successful summary leaves the required record missing and fails certification. Both independent reviewers still need to check the candidate, including changes to test discovery and behavior.

## Offline checks and disposable review cases

```bash
tools/milestone/profile/check-export
tools/milestone/dry-run
```

These CI checks use no provider or forge. The dry run restricts Git transport to local files. It retains the printed disposable repositories, generated worktrees, fake CLI and GitHub responses, ledgers and submission traces. It covers dependency invalidation, rejection and repair, exhaustion, suspension, both lost submit replies, interruption during polling and publication, mismatched terminal records, wrong PR identity even at the same SHA, and unrelated history. It also changes the upstream and profile between submission attempts, retries a first unconfirmed client delivery, recovers from consecutive unconfirmed API deliveries, and changes each destination just before Git advertises its refs.

To test the checkout's script before installation, run the disposable Hspec cases with `--offline` first. On Daedalus the following also disables networking for the whole replay.

```bash
unshare --map-current-user --net tools/milestone/profile/qualify --offline
```

Supply case names after `--offline` to run a subset. Each case commits a real Hspec package and replays its test results with simulated reviewer decisions and local Git remotes. Inspect `tests.json` and `replay-ledger.json` under the printed evidence directory. The default cases cover the following outcomes.

- `pass`, `description`, `output-summary` and `output-html` reach the client submission boundary. These cover ordinary output, an example named “accepts 0 examples, with a default”, a test printing an extra passing summary and Hspec's HTML output.
- `explicit-modules` declares `other-modules: [ProbeSpec]` and builds with `-Wall -Werror`. Both discovered examples must pass and reach Client.
- `yaml-alias` shares `[-Wall, -Werror]` between the library and test suite through `&strict` and `*strict`. Its control, `yaml-expanded`, repeats the list inline. Both declare `other-modules: [ProbeSpec]`, run both examples and reach Client.
- `discover-formatter` and `discover-formatter-failure` both use `-optF --formatter=Test.Hspec.Core.Formatters.checks`. Two passing examples reach Client. Changing the second assertion exposes one failure and stops at API.
- `focused`, `skipped`, `cleanup-pending`, `empty`, `dry-run`, `rerun`, `selectors`, `spec-config` and `stack-args` stop at API. The focused case pairs a passing `fit` with a failing `it`. The discovered hook in `spec-config` sets dry run and both selection predicates.
- `stack-package` selects a passing `check` suite in another directory and fails the root check. Changing only the package path back to `.` in `stack-package-control` exposes the failing root example. `stack-package-same-name` rejects the other directory even when both package names match. `stack-package-extra` includes both packages and reaches Client with just the passing root suite.
- `stack-skip` rejects a skipped sibling suite before the build. `stack-skip-control` runs that sibling with an empty skip list and exposes its failure.
- `runner-filter`, `runner-skip` and `runner-focused-only` expose the failing example despite the supplied runner settings. `runner-pair` passes with one run per suite. `runner-bypass` uses a separate runner for the second suite and `runner-duplicate` runs it twice. Both stop at API.
- `runner-transform` registers a filter in a discovered `SpecHook.hs`. It and `runner-transform-control` must both run two examples, report one failure and stop before Client.
- `qc-zero` and `qc-negative` reject invalid suite limits. `qc-local-zero` rejects a local zero limit. `qc-control` exposes the failing property on its first input with a limit of 100. `qc-pass` runs three inputs despite ambient zero limits and reaches Client.
- `qc-quiet-zero` and `qc-quiet-control` run the same always-failing property with `chatty = False`. The zero limit fails validation and the limit of 100 exposes the failure on the first input. Both stop at API. `qc-quiet-pass` raises the final limit to one and reaches Client with a passing property.
- `qc-args-zero` and `qc-params-negative` reject quiet properties declared with `it` and `specify` when the limit is changed through `modifyArgs` or `modifyParams`.
- Both simulated reviewers pass for every test rejection. In `contract` and `failure` the tests pass and each reviewer independently stops handoff.

**Without `--offline`, `tools/milestone/profile/qualify` starts real reviewer sessions.** The default operator run uses `pass skipped contract failure` with the installed certification profile and replays its terminal data through the same launcher fixture. Operators can also request `focused` explicitly. Both modes simulate PR delivery and cannot qualify a real PR.

## Qualify an existing real PR

Use a real successful local delivery to an open, non-draft, same-repository GitHub PR against `main`. Supply the native run ID, owner/repository, PR number, actual head branch, admitted source revision, reviewed head SHA, task file and a new private directory. The probe checks the same native records, GitHub endpoint, fetched history, production certification profile and verdicts as the coordinator. It uses the API stage with empty sibling pins for a standalone Haskell package. It never runs an implementation worker, pushes, or starts a downstream stage.

For example, the following pins identify the observed [Ariadne PR #42](https://github.com/black-belt-badger/ariadne/pull/42). From the installation shell, first check only delivery.

```bash
probe=$TMPDIR/ariadne-42
printf '%s\n' 'Review the private PostgreSQL journal evaluation against the durable stream contract in Ariadne #38. Check the public API boundary and exercise adverse recovery cases with offline checks. Do not publish, edit or call hosted services.' > "$TMPDIR/review-task"
args=(01a2af9a-6621-73d2-9aa0-5ed977667469 black-belt-badger/ariadne 42
      issue-38-postgresql-journal 8374a93185ea926e3ca6351327d4ac2c1694d2cc
      391cccd2210357526766bb5db63f09e40834cd4b "$TMPDIR/review-task" "$probe")
tools/milestone/profile/qualify-pr --check-delivery "${args[@]}"
```

Only the following command submits the independent certification. Use it when the base profile's reviewer provider is authorized. On this host the default uses OpenAI. Leave this command to the coordinator when hosted calls are excluded.

```bash
tools/milestone/profile/qualify-pr "${args[@]}"
```

Require exit zero **and** `qualified: true` from the full command. Check the two IDs and four results in `$probe/ledger.json`. A changed PR or missing native evidence stops qualification. Reuse the exact arguments and directory on interruption. The probe uses a one-day observation deadline. The delivery-only mode does not produce a qualification. The failed #75 run cannot be used as successful native evidence.

The probe prepares `fetch` with its origin before putting it in place. Retry also recovers an empty `fetch` or a pristine `git init -b probe` left by an older probe. It saves the latter under `$probe/.interrupted.*/fetch`. If initialization still fails, inspect `$probe/fetch` and its origin. Only if you confirm it is disposable probe data, move that directory aside and retry with the same arguments. Keep the ledger, inputs, certification checkout and evidence in place.

## Campaign configuration and placement

Use a private persistent state directory outside the three checkouts. Preserve the exact config bytes. A SHA-256 digest and exclusive ledger lock guard restart. Required JSON fields are

- `task` with the frozen instructions and upstream evidence from [#5](https://github.com/black-belt-badger/openai-responses-api/issues/5).
- `profile` set to `responses-reviewed-v1`. The launcher requires the paired certifier. It no longer accepts external file-only adapters.
- Positive integers `maxAttempts` per stage, `maxSeconds` for the whole campaign including pauses, and `pollSeconds`. Status queries, including the wait for EOF on their output, and polling sleeps use the time left on the recorded deadline. Expiry returns the incomplete hold (exit 2) and releases the coordinator lock. Restarting with the same ledger preserves the run ID and deadline. An expired campaign stays on hold, including replay of an accepted campaign and a first explicit rejection that needs fresh status. A detached worker also needs its own runtime and cost limits.
- `stages` keyed by `api`, `client` and `demo`. Each requires `cwd` (absolute dedicated checkout), `repository` (owner/name), `origin` (matching GitHub HTTPS or SSH URL ending in `.git`), `branch` (numbered, Development-linked) and `base` (full frozen SHA). Use a clean checkout at the advertised branch tip. Initially both must equal the base.

The numbered local branch must track `origin/main` so the managed wrapper targets main. Its **own** remote tip is checked separately. For ZeroShot 17.6.2 the generated PR head is `zeroshot/v2-` followed by the first 20 hex characters of SHA-256 of the run ID without a newline. A different branch at the same commit is rejected. GitHub must report the expected PR number, URL, open state, source and target repositories, head branch, SHA and base branch. The fetched head must descend from the attempt base.

The launcher rechecks delivery before mapping an approved head. It uses an ordinary atomic Git push to fast-forward the numbered branch and any preserved PR branch together. Keep `tools/milestone/profile/hooks/pre-push` executable. For this push only, the hook checks every advertised old SHA and proposed update against the verified destinations. An absent, changed or skipped destination blocks the entire push. The checkout's existing pre-push hook still receives the updates and can veto them. After confirming the remote tips, the launcher fast-forwards the local checkout. A restart can finish this local step after an interrupted push. The native repair PR remains open. No force push or PR merge is used.

The ledger journals immutable inputs, readable titles and separate opaque submission keys before launching. A lost reply reuses the same key, title, input and checkout. Before every delivery submission, including recovery, the launcher checks the upstream, the certifier and the delivery profile's success record and bindings against the native template. If these changed, restore the original settings and resume with the same ledger. Known IDs are observed again.

A test or reviewer rejection stays in the ledger. The repair task names the base, candidate SHA and PR. Use its jq filter on `STATE-DIRECTORY/ledger.json` to read the full reports from the previous attempt's `.evidence` field. The filter matches both the attempt key and the delivery run ID. The export at `evidence/DELIVERY_RUN_ID.json` is a copy. If it is missing or differs after a rejection, use the ledger. For a failed run without a receipt, the task identifies the failure in the ledger.

If an older launcher stopped with `Argument list too long`, resume with the same config and state directory. Existing submission keys and inputs remain valid.

Client and demo inputs carry accepted upstream SHAs. The test step checks `stack.yaml` and `stack.yaml.lock` pins and rejects missing, empty, focused, pending or failing Stack suites. Include the cross-repo integration suite in the demo tests. An upstream change invalidates downstream approvals. Exit 2 means incomplete. Other nonzero statuses can indicate a configuration, Git or CLI error.

## Recover the existing #75 campaign

Use the **new** launcher from the reviewed checkout with its adjacent `tools/milestone/profile` files. The older copy in the campaign directory predates the repair. Keep the existing config, state, inputs, reports and deadline. Do not recreate the campaign.

After installation, the following operator command verifies the recorded failure against fresh native status, checks the live PR and synchronized branch tips, records one rejection, and exits without submitting anything.

```bash
campaign=/media/marek/Expansion/ZeroShot/responses-milestones/issue5-yNMgWXaE
./run-responses-milestone --reject-failed 01a2b8c6-9411-7323-a5ba-15a1de505a99 75 \
  9f07ac8363b06aa560194ce96799b97f0839ccff "$campaign/config.json" "$campaign/state"
```

This preserves `zeroshot/v2-83803d0e1505ea1c092f` and `40-responses-sdk-api` as the API repair destinations. Only the run above for `black-belt-badger/openai-responses-api#75` can establish this mapping. It was the first API attempt, recorded before the launcher stored titles and input hashes. The failed attempt stays charged. Its reports are repair input only. Repeating the rejection is harmless.

For any other repository or run, even one with PR #75 and the same older ledger format, keep both numbered tips at the recorded base and follow the ordinary recovery steps below.

## Recover a later failure

For any failed `responses-reviewed-v1` run, inspect the recorded terminal before choosing the command. This includes `worker_failed`, `change_attempts_exhausted`, `invalid_retry_state`, `review_failed`, `delivery_failed` and runtime failures such as `delivery_unconfirmed`. A failure can occur before PR creation or after an earlier iteration published a PR.

If the run published a PR, pass `--reject-failed` the **failed run ID, its own managed PR number and its head SHA**. The launcher checks the PR on GitHub and verifies the fetched history, then records it in `failedPR` as evidence only. This also applies to a first attempt.

```bash
./run-responses-milestone --reject-failed "$run" "$pr" "$sha" "$campaign/config.json" "$campaign/state"
```

An open, non-draft PR or a closed, unmerged PR can serve as failure evidence. The managed branch must still be fetchable at that SHA and descend from the attempt base. Successful deliveries and preserved repair destinations, including the original #75, require an open, non-draft PR.

A merged PR blocks both recovery commands. Merging advances `main` and may already have integrated the failed candidate, so the frozen base and upstream pins need reassessment. Stop and reconcile the new baseline with the coordinator before starting a new campaign. Preserve the old ledger.

If the run produced no PR, use the failed run ID with the original configuration and state directory.

```bash
./run-responses-milestone --reject-failed "$run" --no-pr "$campaign/config.json" "$campaign/state"
```

The launcher queries GitHub for the exact managed head in the stage repository across all PR states and targets. Only a successful, empty result permits rejection. An existing PR (even closed), a failed query or an ambiguous response stops recovery. A branch pushed before PR creation failed stays untouched. The ledger records the checked branch in `failedWithoutPR`.

Both paths require fresh native status for the recorded run, repository, `main`, attempt base and exact failure terminal. The current part must match the part recorded with the failure. For older ledgers without a saved part ID, the fresh reply must still identify the current part. Leave the clean numbered checkout, its remote branch and any preserved PR at the attempt's starting revision. Rejection closes only that attempt and submits nothing. Repeating the same rejection leaves the ledger unchanged. The original mapping, attempt count, deadline and upstream approvals remain in place. A normal restart requires remaining budget, fresh delivery and independent certification.

For a terminal certification failure, pass `--reject-failed` the certification ID and the **delivered** PR number and SHA after the launcher has recorded the failure. The no-PR option is unavailable for certification.

Only the outer coordinator should start or resume the SDK stages. After rejecting the original #75 attempt, the next normal invocation uses the original milestone ID and the title “Haskell Responses SDK #5 — API, attempt 2” if the original budgets still allow it.

```bash
./run-responses-milestone "$campaign/config.json" "$campaign/state"
```

## Starting Demo with merged API and Client receipts

Use a fresh state directory. Set the API and Client stage bases to the landed
merge commits. Their checkout origins must match the configured repositories.
Set the Demo stage to its fresh linked branch and baseline as usual. Add this
field to the successor configuration, replacing the example ledger path.

```json
"mergedUpstreams": {
  "ledger": "/absolute/path/to/issue113-packaging/state/ledger.json",
  "sha256": "d87e5f93db4a87fde7d700de060f91723cea48210cddddd23cb0055e6cb9f6b1",
  "ciRuns": {"api": "52855074454", "client": "52856589316"}
}
```

For #113 the landed bases are API `cd2193565f5e5a65803978e956c91f1580c418f4`
and Client `58efe207657ad76342473c38de9e74227c1821f8`. The archive identifies
the original reviewed heads and native run IDs. The launcher checks both native
delivery and certification results, including the Client dependency-pin and
lockfile verdict at the reviewed tree. Each merged PR must have that exact
tree, include the reviewed head in its history, be reachable from main and
have successful push CI on the configured merge commit. Source branches may
have been deleted.

Use `./run-responses-milestone --verify-merged CONFIG.json STATE` to check and
record both receipts without submitting work. This reads GitHub and local
native statuses. The ordinary command with the same arguments revalidates the
pair and submits only Demo, with the two reviewed heads as pins. The deadline
starts when the state is created, including verification-only invocations.
Use a disposable state for an advance rehearsal. Run
`tools/milestone/dry-run --merged` for the network-free regression.

Before advancing the Demo successor branch, the launcher waits for the newest
matching `CI` workflow run on the certified head of the managed Demo PR. It
polls within the existing deadline. A completed run must succeed. If it fails,
fix or rerun CI on the same head and restart with the same configuration and
state. The launcher reuses the saved delivery and certification. It records
the successful CI run and head SHA in the accepted Demo attempt.
