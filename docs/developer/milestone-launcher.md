# Responses milestone launcher

## Offline qualification

Run `tools/milestone/dry-run` from the repository root on Linux with Bash, Git, jq, flock and coreutils. The suite sets its own fake ZeroShot executable, restricts Git transport to local files, and creates three fresh working repositories and bare remotes per scenario. The printed temporary directory retains each scenario's config, stderr, submission trace, reviewer receipts and JSON ledger.

| Scenario | Expected result |
| --- | --- |
| handoff | API, client, demo succeed in order. A second invocation reuses the result. A new upstream API SHA invalidates all three approvals. All three are rebuilt with new pins. |
| repair | A rejected API review is recorded. A new API attempt gets fresh approvals before the client starts. |
| budget | Four rejected API attempts exhaust the configured budget. Exit 2; no downstream submissions. |
| recovery | A lost submit receipt (fake exit 75) is recovered using the same submission key. A zero-exit suspended run and missing native delivery each exit 2. Restoring evidence completes the original run. |
| interrupt | Terminating the polling coordinator leaves its run ID in the ledger. Missing evidence, stale SHA or pins, identical reviewer IDs and absent tests each block advancement. With valid receipts, restart finishes without resubmission. |

## Operator contract for a future SDK run

`./run-responses-milestone CONFIG.json STATE-DIRECTORY` starts or resumes one milestone. Use a private, persistent state directory outside the checkouts. The exact config bytes are frozen by SHA-256. Keep that file and ledger together for resume. The exclusive lock allows one coordinator per ledger. Use dedicated checkouts and branches for this milestone.

Supply these JSON fields:

- `task`: the frozen milestone instructions and pinned upstream evidence from [#5](https://github.com/black-belt-badger/openai-responses-api/issues/5).
- `profile`: a reviewed local ZeroShot profile configured for PR delivery, offline acceptance and bounded model spend. It must export the independent test/reviewer receipts described below. An ordinary profile without that adapter will stop at the evidence gate.
- `maxAttempts`, `maxSeconds`, `pollSeconds`: positive integers. Attempts are per stage across all repairs. The deadline covers the whole milestone, including pauses. These limits control submissions and observation; a detached worker needs its own runtime and cost limits.
- `stages`: an object keyed by `api`, `client` and `demo`. Each has `cwd` (absolute checkout path), `repository` (owner/name), `origin` (exact remote URL), `branch` (dedicated numbered branch already linked through the issue's Development section), and `base` (full frozen commit SHA). On first entry, local and remote branch tips must equal the base and the checkout must be clean. The launcher checks out no branches, merges no PRs and never force-pushes. The delivery profile must publish the candidate to the configured branch.
- The dry run emits a complete example config under each scenario directory. Its fake paths and profile are fixture values.

The coordinator writes one immutable attempt input carrying the prior reviewed dependency SHAs and previous attempt evidence. Client and demo workers must pin those SHAs in their build manifests/lockfiles. The test gate for a real profile must verify the pins against the committed files and include the cross-repo integration suite before approving the demo. Local Git history, native PR delivery and the advertised remote branch identify the candidate.

## Evidence and recovery

The profile's trusted verifier adapter writes `STATE-DIRECTORY/evidence/RUN_ID.json` atomically, outside the implementation checkout. It obtains test results and decisions from separate verifier nodes. The coordinator validates the receipt contents; the reviewed profile is responsible for authenticating those sources. Each reviewer evaluates the exact SHA and pin set named by the receipt. Example shape:

```json
{
  "runId": "RUN_ID",
  "stage": "client",
  "sha": "FULL_CANDIDATE_SHA",
  "pins": {"api": "FULL_REVIEWED_API_SHA"},
  "tests": [{"name": "stack test and dependency-pin check", "verdict": "pass", "report": "test report reference"}],
  "reviews": [
    {"role": "contract", "reviewer": "contract-node", "verdict": "pass", "report": "contract report reference"},
    {"role": "failure", "reviewer": "failure-node", "verdict": "pass", "report": "failure-mode report reference"}
  ]
}
```

Record confirmed defects with regression evidence in the report. Use `reject` for a failed test or review. A delivered, rejected candidate returns to its stage for repair with the prior report in its new input. A native failed run, suspension, missing delivery or missing evidence makes the milestone incomplete. Inspect the ledger and provider state before resuming. Never invent receipts to unblock it.

Zero exit from the launcher means every stage has matching evidence and a currently advertised reviewed commit. Exit 2 means incomplete. Other nonzero codes indicate configuration, Git or runner errors. Restart with the identical command. A submission intent is journaled before invoking ZeroShot; retrying an ambiguous submission uses ZeroShot's original idempotency key. A known run ID is observed again. Passing a gate records approvals and acceptance together. Preserve old attempts when upstream changes invalidate downstream acceptance.

## Dedicated local profile

Run `tools/milestone/profile/install` with ZeroShot 17.6.2 or a compatible version. It derives `responses-reviewed-v1` from the saved `daedalus-default` PR profile (or the base profile named as its argument), installs the test program outside the candidate checkout and registers the dedicated profile without changing the user default. The profile uses the base profile's reviewer models and credentials. Review the base profile's limits and authorized delivery settings before a real milestone.

For this profile, the launcher supplies structured stage and pin inputs. After native delivery, the graph tests an archive of the exact delivered Git object and asks two separate, fresh verifier sessions for contract and failure-mode decisions about that revision. The test step requires Ruby with its standard YAML library, Stack, the pinned GHC toolchain and cached dependencies for offline use. It verifies sibling pins in the Stack configuration and lock, reruns Stack tests, rejects pending and empty Hspec runs and retains diagnostic output. A failed, skipped or unavailable test is a negative result. Review reports and signals are bound separately by the graph. The launcher's exporter reads the trusted CLI terminal result, checks the commit, stage, pins, both named tests and both review outputs, and atomically publishes the receipt. An existing worker-supplied receipt cannot substitute for missing native output.

### Qualifying a disposable change

Run `tools/milestone/profile/qualify` to exercise all four cases, or supply case names from `pass skipped contract failure`. Set `TMPDIR` to an appropriate scratch volume. This operator test uses real local ZeroShot reviewer sessions and a tiny disposable Haskell package. Each case takes the installed certification nodes and runtime, injects a committed disposable candidate at the post-delivery boundary and records its native status. The launcher then replays that status with a local bare remote standing in for PR delivery. Pass must accept the API revision and attempt client submission. Each negative case must record rejection and make zero client submissions. The probe intentionally stops the first downstream submission. No hosted PR, SDK task or hosted OpenAI integration test is part of qualification.

Normal CI uses `tools/milestone/profile/check-export` and the existing fake-runner suite; it does not start reviewer agents. A terminal graph success indicates that evidence collection completed. The launcher inspects the individual decisions to determine whether the candidate passed.
