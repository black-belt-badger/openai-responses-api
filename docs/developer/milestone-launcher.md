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
