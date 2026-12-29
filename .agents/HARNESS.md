# Working agreement

## Human decisions and agent reviews

Marek is the sole human in the loop for the OpenAI Responses API, client
and demo. He is the only human maintainer. There are currently no other
human contributors or delegated approvals.

**What Marek decides.** Record his decisions, their scope and the agreed
stopping point on the owning issue. Ask him before accepting a new
requirement, changing the agreed scope or risk, or exceeding the authority
already granted. Starting or resuming a paused milestone, merging a PR,
running hosted checks and publishing a package each need his authorization.
For example, if the request ends at a draft PR, stop there even if CI and
both reviews pass.

**What agents record.** Within the agreed scope, agents can implement,
test and prepare the requested handoff autonomously. Record the base and
head SHAs, relevant dependency pins, commands, results and remaining gaps
in the PR. Link the owning issue so readers can trace the work to Marek's
decision.

Independent agent reviews provide technical evidence. Only Marek can give
human approval. Where the [reviewer brief](agents/haskell-reviewer.md)
requires both contract and failure reviews, use distinct reviewers on the
same candidate and pins. Record each reviewer's identity, role, verdict,
evidence and unresolved findings separately in the PR. Recheck affected
evidence when the revision or pins change. Follow the
[working agreement](workflow-v1.md) for integration and handoff.

**Future delegation.** When a contributor joins, record their name and
role here. Marek retains approval authority unless he explicitly delegates
it. Record any delegation on the owning issue with the date, person,
repositories, decisions covered, limits and decisions reserved to Marek.
Summarize it here with a link to the decision. Record later changes or
withdrawals in both places.

## Requirements and project history

Read [present](present.md) before changing behavior. It holds the effective product,
compatibility, tooling and release requirements, known limitations and accepted
work awaiting delivery. Update it when any of those change.

Consult relevant [future requirements](../docs/developer/requirements/future.md)
when choosing a design. They describe the general direction and are outside the
current task scope. Flag conflicts and follow the accepted scope. Implementation
of future work requires separate authorization. The [scrapbook](../docs/developer/requirements/scrapbook.md)
is optional and agents may ignore it.

Move an idea into future when its beneficiary, intended change and observable
result are clear. Move a requirement into present when the maintainer accepts it.
Mark pending delivery explicitly.

Use [past](past.md) to understand and record consequential decisions, reasons,
outcomes and corrections in terms a contributor can understand offline. Preserve
earlier observations when recording a reversal. Include technical evidence where
it explains the result.

At handoff, distinguish the owner decision, integration on main, behavior verified
at a revision and availability on a publication channel. Each answers a different
question. Record the outcome and update the affected present claims and
[user guidance](../docs/user/README.md). Keep detailed acceptance checks in the
ticket and hand off any open decisions.
