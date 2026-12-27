# Current state

TextRequest encodes text prompts. Response preserves status, failure details, ordered text, refusals and function calls. TextResponse remains a projection for completed text. Stack tests use synthetic data.

The repository also owns the cross-repository milestone launcher. Its dry-run suite uses only local disposable Git remotes and a fake ZeroShot command. See the [launcher contract](../docs/developer/milestone-launcher.md).

The dedicated responses-reviewed-v1 profile adds post-delivery tests and two independent reviewer verdicts. For this profile the launcher exports receipts from native terminal data. See the operator guide for disposable qualification.
