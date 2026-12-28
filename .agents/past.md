# Decisions

The bootstrap splits protocol, transport and demonstration into independently buildable Stack packages. Git pins identify sibling dependencies before the first Hackage release.

Issue #72 uses repository-scoped ZeroShot submissions with an idempotency key and a persistent ledger. Qualification uses local Git remotes and a fake runner to exercise dependency handoff and interruption before any SDK workload.

For issue #5 the first disposable qualification exposed an ambiguous reviewer assignment: both sessions evaluated the public contract and a seeded missing-input bug passed. Separate role-specific input fields and instructions fixed it. With the revised profile, only the all-pass fixture advanced; a pending Hspec example and each isolated reviewer rejection blocked the first downstream submission.

The disposable exercise omitted native PR finalization. On #75, ZeroShot 17.6.2 finished with delivery_unconfirmed and no receipt despite publishing a branch. The extended success record mixed certification results into the native PR output. Successful local PR runs instead had identical canonical terminal and metadata records. The repair separates delivery from certification and retains that failed run as a rejection. A live read of Ariadne #42 confirmed its native delivery and fetched ancestry. The archive test step passed 36 examples there. These checks did not run the independent reviewers.

An offline replay deleted a destination between the last check and the atomic push. Git recreated it and the launcher released the next stage. The launcher now checks the old IDs from the push connection in a pre-push hook. Recovery also rechecks the target and native profile before reusing a saved submission, and records subsequent unconfirmed PRs separately from the original #75 mapping.

In a disposable replay, the first unconfirmed client delivery left both numbered tips at the attempt base. Rejection incorrectly required them to match the failed PR because the stage had no preserved PR. Only the original synchronized #75 ledger needs that exception. The client replay now rejects once and retries from the base while leaving the failed PR untouched.

Qualification of #76 at 1e6b99f passed the contract review. The failure reviewer reproduced an interrupted probe with no origin and a changed verdict overwriting accepted evidence before the ledger check. Offline recovery tests now interrupt origin setup and replay conflicting status with and without the exported file. The launcher checks prior results before publication and records the validated terminal and evidence together.

The initial repair also protected an incomplete terminal saved by 1e6b99f before validation. An offline probe missing the failure report could never resume. Recovery now checks the saved terminal against the same receipt rules as the fresh result and requires a pending attempt with neither copy of the evidence.

Reviewers interrupted the first ledger update after a rejection receipt appeared. Losing that file let a changed verdict advance the same run. Both the probe and campaign now commit the validated pair before publishing any receipt. The offline fixtures interrupt the ledger update and receipt publication separately.

Replaying #76 with the fields of each test result in a different order passed the JSON comparison but changed the restored receipt's checksum. After validating the replay, the exporter now writes the matching ledger evidence in its original field order. The probe and campaign fixtures compare the restored bytes with the original receipt.

Interrupting 1e6b99f after publication but before the ledger recorded evidence exposed the same ordering problem on upgrade. The probe and campaign now retain the matching saved terminal and recover the original field order from the published receipt, or from the terminal if the file is gone. Offline replay restored the original #76 checksum and kept the rejection binding.

Both #77 reviewers found that a 70,000-byte rejection exceeded the Linux argument limit when the launcher passed the terminal and evidence together to jq. The disposable reproduction exited 126 twice with a 142,349-byte attempt. Passing the attempt on stdin and referring to the receipt in the repair task let that same ledger finish all three stages. Larger individual reports also need file input during certification and replay.

After the launcher closed a rejected attempt, removing or replacing its exported receipt left the retry worker without reliable findings. The repair task now includes a jq filter that selects the committed evidence by attempt key and delivery run ID. The exported receipt remains an optional copy for the worker.

The #78 failure review replayed delivery_unconfirmed after a lost certification reply. The launcher overwrote the success terminal while retaining the ready receipt, blocking both restart and explicit rejection. The offline replay now preserves both records and retries the original certification key when the matching status returns.

An offline replay also showed that two missing, empty or numeric part IDs compared equal. The launcher then saved a malformed first failure and blocked the valid success. The shared status reader now checks the part ID's type and content before comparing it with the current part.

The #79 failure reviewer reproduced two stops at ebbe676. The launcher recorded `delivery_failed` but accepted only `delivery_unconfirmed` for rejection. It also persisted a certification failure missing its reason, blocked the valid replay and allowed rejection on the malformed reply. The repair checks both observations before rejection, recovers invalid pending certification records on validated replay and checks GitHub for a published PR before allowing a no-PR rejection.

Both reviewers then reproduced a `delivery_failed` attempt blocked by a closed, unmerged PR. The absence check found it while the ready PR check excluded it. Replaying the same client failure with the PR open and closed now produces identical rejection records and preserves the API approval, branch tips and budget.

The #80 failure reviewer found that `review_failed` still stranded a charged attempt. At 5ebd531 an offline run recorded that terminal, then both rejection commands refused the identical reply because they filtered reasons. The launcher now checks the same native failure on both paths and uses the PR's role to decide whether it must remain open. Replaying the original disposable ledger with verified PR absence closed the attempt once and allowed a fresh certified retry from the same base.

An offline replay with another API PR numbered 75 showed that the old ledger format and PR number could select an unrelated repair destination. The launcher now also requires the original repository and delivery run ID. Changing either one in the replay blocked rejection at the failed head. With both numbered tips back at the recorded base, rejection recorded only failure evidence and the certified retry left the failed PR untouched.

The #81 failure reviewer showed that a passing `fit` hid a failing `it` and let the offline replay reach Client. At b54bed3 the original step reported one passing example. The revised step rejected the same archived fixture for focus and the replay stopped at API with both simulated reviewers passing. Testing also showed that Stack 3.11.1 appended a configured `--match` after the required flags. The step now isolates host configuration and rejects extra project arguments before Stack runs.

Review of that repair showed that Stack could still omit a sibling suite through `build.skip-components`. Hspec also retained programmatic match and skip predicates. The gate now rejects component exclusions and clears both predicates after Hspec reads the configuration. Each archived predicate fixture then ran two examples and exposed one failure. The runner records a separate result count for each suite so a passing sibling cannot mask a missing run. Matching complete summary lines fixed a false rejection of an example named “accepts 0 examples, with a default”.

Further #81 review exposed two passes with missing work. A registered Hspec transformation removed a failing example, and a QuickCheck success limit of zero let an always-failing property pass without an input. Resetting extension annotations before option parsing let the discovered suite expose the same failure with and without the filter. The first QuickCheck fix rejected nonpositive suite limits and a zero-test report from a local property override. With a limit of 100 the control failed on its first input. Each rejection stopped the offline replay at API with both simulated reviews passing.

The next review reproduced a false pass with `modifyMaxSuccess (const 0)` and `chatty = False`. Hspec 2.11.18 suppressed the QuickCheck success details and printed three passing examples. The runner now checks the numeric limit at the property before QuickCheck can return success. Offline replay rejected the quiet zero limit and exposed the same property's failure on the first input at 100. A quiet passing property with an effective limit of one reached Client.

The discovery wrapper initially omitted `hspecWithFormatter`, so a valid suite using `hspec-discover --formatter` failed to compile. Both generated entry points now use the certification runner. The archived suite passed both examples and the offline replay reached Client. Changing just the second assertion produced one failure and blocked Client despite both simulated approvals.

The next #81 review showed that changing the Stack package path could replace a failing root suite with a passing suite of the same name. The step now checks the resolved directory in `stack query locals` and runs the root test components explicitly. Offline replay rejected the alternate directory even with the same package name. Restoring only the package path exposed the root failure.

Matching complete console summaries still rejected passing suites that used HTML or printed another test result. Both cases passed after the step began checking one positive runner record per declared suite after Stack succeeds. Hspec can mark a result pending during cleanup after applying `--fail-on=pending` to the example. The runner also checks final item statuses before recording a run. Pending cleanup and a missing or duplicate run each blocked Client with both simulated approvals.

The #81 review also found that Hpack stopped inferring runner modules when a passing suite declared `other-modules: [ProbeSpec]`. With `-Wall -Werror`, GHC rejected the build for missing home modules. Extending the explicit list in the disposable archive let the same suite pass. An auto-discovered fixture with those flags ran both examples and reached Client in offline replay.

Sharing those compiler flags through a YAML alias produced the same Cabal metadata as spelling them out, but the manifest reader rejected the alias before Stack ran. Enabling aliases in the safe `package.yaml` loader let both forms run two passing examples and reach Client in offline replay.
