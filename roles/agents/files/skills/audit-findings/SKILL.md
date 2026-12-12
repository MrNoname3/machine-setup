---
name: audit-findings
description: How to work through a review, audit or analysis report finding by finding, so each claim ends up proved rather than merely plausible. Read it when applying a list of findings, acting on a code review, fixing what a static analyser or security report turned up, or auditing code yourself. One finding per commit; a test that genuinely fails without the fix, verified by taking the fix back out; a finding that collapses under investigation retracted in writing instead of patched over; and no code changed for a corner nobody can reach.
---

# Working through an audit report

**One finding, one commit, on a single branch.** The report stays readable from
the history afterwards, and every claim in it is either proved or withdrawn.
Before each commit, run whatever guard that change needs — the repo says which.

## The test has to fail without the fix

A test written alongside a fix usually passes either way, because it was written
while looking at the fixed code. That proves nothing.

**Verify it.** Take the fix back out, run the test, watch it fail, put the fix
back:

```bash
git stash push -- <the files the fix touches>   # still uncommitted
<run the test>          # must FAIL, and for the stated reason
git stash pop

git checkout HEAD~1 -- <those files>            # already committed
<run the test>          # must FAIL, and for the stated reason
git checkout HEAD -- <those files>
```

Use git rather than copying files aside: a fix spanning several files comes
back whole, and nothing else you edited meanwhile is lost.

Check the failure message says what you expect. A test that fails for an
unrelated reason — a missing symbol, a changed signature — is still not
evidence.

This catches more than weak assertions. It catches tests that never reach the
code at all: a new class can be fully tested while nothing calls it, and every
one of those tests passes with the call site removed.

**If no failing test is possible** — an unreachable branch, a platform this
build never targets, a race you cannot force — say so explicitly and say why.
An unstated gap reads as coverage.

## A finding that collapses

If a finding turns out to be wrong while you are working on it: **retract it in
writing and explain why it was wrong. Do not fix it.** Changing code for a
dubious corner leaves a diff nobody can justify later, and it hides that the
report was imperfect.

Likewise, if the fix needs a larger diff than the finding implied — a
refactor, a suppression, an interface change — say so rather than reaching for
whatever makes the warning go away quietly.

## Verify the claims, do not inherit them

A report's reasoning is a starting point, not a fact. Where a finding cites a
standard, a specification clause or an API contract, **read the source**. Quoted
rule numbers are wrong often enough to be worth the minute it takes, and a fix
built on a misread clause is a fix in the wrong place.

The same applies to findings from other agents or tools: check before you act.

## Conformance findings

Where a finding is "the standard says MUST, and this does something else", the
strict reading is the **default proposal**, even when the permissive path is
obviously cheaper and the deviation was a deliberate decision in an earlier
commit.

"It never happens in practice" is not enough to justify departing from a MUST:
the exception then needs a comment, and a commented exception costs more than
the uniform rule. Neither is "a previous commit already settled this" — that is
the decision being revisited, not an argument against revisiting it.

**Ask rather than decide.** Put the conforming behaviour as the recommendation
and let the owner take the cheaper path knowingly. Where conformance genuinely
is not worth it — validating something the system cannot produce, say — raise
that separately, with the reason, instead of quietly folding it into the same
judgement.

## Dead-code findings

"X is never called, delete it" is two different findings wearing one shirt, and
they deserve opposite answers:

- **An unused public API in a library.** Usually deliberate. A library aims to
  be a complete, coherent thing rather than a stub trimmed to today's call
  sites, and a driver missing half its operations is unfinished even if nothing
  calls them yet. On a linker that drops unreferenced sections they cost
  nothing in the image either.
- **A degenerate mechanism in the application.** A real finding: something
  wired up but never driven, a branch nothing can reach, configurability that
  is read but never written. That is a half-built feature, not a complete one.

Establish which you are looking at, and **confirm the project's policy rather
than assuming it** — some codebases do prune their libraries. Getting this
backwards produces either a diff that removes deliberate work or a report that
misses a genuinely unfinished feature.

## Performance findings

**Never compare maxima** — that is the noisiest statistic there is, and a single
outlier on either side reverses the conclusion.

Several runs per side, the same method both times, no instrumentation that only
one side carries. Prefer an end-to-end wall-clock measurement over a profiler
for a claim about the whole system. If a regression claim does not survive this,
withdraw it.

## Stale documentation

When a finding is "this comment or doc is out of date", replace it with text
that **cannot go stale**: name the constant or describe the field, rather than
repeating its current value or listing the steps it currently takes.

## Reporting back

Say what you examined and cleared, not only what you changed. A report that
lists three fixes tells the reader nothing about the boundary; one that also
names the areas checked and found sound, and the findings considered and
rejected with the reason, is reviewable.

Where you claim something is verified, say how.
