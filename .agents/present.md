# Current state

TextRequest encodes text prompts. Response preserves status, failure details, ordered text, refusals and function calls. TextResponse remains a projection for completed text. Stack tests use synthetic data.

The repository also owns the cross-repository milestone launcher. Its dry-run suite uses only local disposable Git remotes and a fake ZeroShot command. See the [launcher contract](../docs/developer/milestone-launcher.md).

Pending delivery for #5, the launcher checks the main upstream and canonical responses-reviewed-v1 PR profile on every submission, including recovery. It checks GitHub and fetched history, then uses responses-certify-v1 for immutable tests and two independent reviewer verdicts. Only a certified revision may advance the numbered branch and preserved repair PR from their verified tips. Explicit rejection preserves the original synchronized #75 mapping and records new unconfirmed PRs as evidence only, even on a stage's first attempt. The operator guide covers recovery and the real PR probe. SDK execution and full provider qualification remain separate operator actions.
