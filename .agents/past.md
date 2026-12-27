# Decisions

The bootstrap splits protocol, transport and demonstration into independently buildable Stack packages. Git pins identify sibling dependencies before the first Hackage release.

Issue #72 uses repository-scoped ZeroShot submissions with an idempotency key and a persistent ledger. Qualification uses local Git remotes and a fake runner to exercise dependency handoff and interruption before any SDK workload.

For issue #5 the first disposable qualification exposed an ambiguous reviewer assignment: both sessions evaluated the public contract and a seeded missing-input bug passed. Separate role-specific input fields and instructions fixed it. With the revised profile, only the all-pass fixture advanced; a pending Hspec example and each isolated reviewer rejection blocked the first downstream submission.
