# Current state

TextRequest encodes text prompts. Response preserves status, failure details, ordered text, refusals and function calls. TextResponse remains a projection for completed text. Stack tests use synthetic data.

The repository also owns the cross-repository milestone launcher. Its dry-run suite uses only local disposable Git remotes and a fake ZeroShot command. See the [launcher contract](../docs/developer/milestone-launcher.md).

Pending delivery for #5, the launcher checks the main upstream and canonical responses-reviewed-v1 PR profile on every submission, including recovery. It checks GitHub and fetched history, then uses responses-certify-v1 for immutable tests and two independent reviewer verdicts. Only a certified revision may advance the numbered branch and preserved repair PR from their verified tips. Explicit rejection preserves the original synchronized #75 mapping and records new unconfirmed PRs as evidence only, even on a stage's first attempt. The operator guide covers recovery and the real PR probe. SDK execution and full provider qualification remain separate operator actions.

The pending #76 repair stages the probe's fetch repository before use. The launcher and probe check any existing receipt, record the validated terminal and evidence together, then publish the receipt. They restore a missing receipt byte for byte from the ledger only after the native status matches. When a legacy ledger has only the terminal, they recover evidence from the matching receipt or reconstruct it from that terminal. An unfinished legacy attempt without either copy of the evidence can recover an invalid terminal from the same certification run.

The pending repair for the #77 rejection reads reports through files or standard input in the launcher and probe. Repair tasks identify the base, candidate and PR. They select the authoritative reports in the ledger by attempt key and delivery run ID, even if the exported receipt is missing or has changed. Existing attempts retain their inputs, submission keys and pins.

Pending delivery after the #78 review, the launcher and PR probe require a nonblank string part ID matching the current part before accepting any terminal. They record a verified delivery terminal and receipt together. Replay checks both records and fills a missing legacy receipt only on a matching success. A later failure cannot replace that success.

Pending delivery after the #79 review, both commands require a nonblank reason and no success output or delivery receipt for a run failure. A malformed pending certification failure can recover on a validated reply for that run under the existing evidence guards.

Pending delivery after the #80 review, the launcher uses the same native failure checks for recording and explicit rejection across all delivery graph and runtime reasons. New failure records pin the current part ID. Rejection requires a matching PR with verified ancestry or a successful GitHub check that the managed head has no PR. A closed, unmerged PR counts only as failure evidence. A merge blocks recovery. The attempt stays charged. Only the original synchronized run `01a2b8c6-9411-7323-a5ba-15a1de505a99` for `black-belt-badger/openai-responses-api#75` can establish a repair mapping.
