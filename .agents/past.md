# Decisions

The bootstrap splits protocol, transport and demonstration into independently buildable Stack packages. Git pins identify sibling dependencies before the first Hackage release.

Issue #72 uses repository-scoped ZeroShot submissions with an idempotency key and a persistent ledger. Qualification uses local Git remotes and a fake runner to exercise dependency handoff and interruption before any SDK workload.
