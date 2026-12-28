# Contributing

Before editing for a GitHub issue, use its Development section or `gh issue develop` to create or reuse a linked branch containing the issue number. Open a pull request against main.
After the PR opens, verify its head branch and linked issue with
`gh pr view --json headRefName,headRefOid,closingIssuesReferences`.
GitHub moves the Development link from the branch to the PR at that point.
See [GitHub’s issue branch documentation](https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/creating-a-branch-for-an-issue).

## Local verification

Edit package.yaml and regenerate the Cabal file with Stack. Run `stack test` and `bash .agents/commands/check-patch.sh`. Name Hspec modules *Spec.hs and export spec. Tests run offline after dependencies have been installed.
