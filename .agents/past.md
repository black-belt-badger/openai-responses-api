# Decisions

The bootstrap splits protocol, transport and demonstration into independently buildable Stack packages. Git pins identify sibling dependencies before the first Hackage release.

Issue #72 uses repository-scoped ZeroShot submissions with an idempotency key and a persistent ledger. Qualification uses local Git remotes and a fake runner to exercise dependency handoff and interruption before any SDK workload.

For issue #5 the first disposable qualification exposed an ambiguous reviewer assignment: both sessions evaluated the public contract and a seeded missing-input bug passed. Separate role-specific input fields and instructions fixed it. With the revised profile, only the all-pass fixture advanced; a pending Hspec example and each isolated reviewer rejection blocked the first downstream submission.

The disposable exercise omitted native PR finalization. On #75, ZeroShot 17.6.2 finished with delivery_unconfirmed and no receipt despite publishing a branch. The extended success record mixed certification results into the native PR output. Successful local PR runs instead had identical canonical terminal and metadata records. The repair separates delivery from certification and retains that failed run as a rejection. A live read of Ariadne #42 confirmed its native delivery and fetched ancestry. The archive test step passed 36 examples there. These checks did not run the independent reviewers.

An offline replay deleted a destination between the last check and the atomic push. Git recreated it and the launcher released the next stage. The launcher now checks the old IDs from the push connection in a pre-push hook. Recovery also rechecks the target and native profile before reusing a saved submission, and records subsequent unconfirmed PRs separately from the original #75 mapping.

In a disposable replay, the first unconfirmed client delivery left both numbered tips at the attempt base. Rejection incorrectly required them to match the failed PR because the stage had no preserved PR. Only the original synchronized #75 ledger needs that exception. The client replay now rejects once and retries from the base while leaving the failed PR untouched.
