---
name: commits-and-comments
description: Where each kind of prose belongs in a code change, and the pass to run before pushing. Read it before writing a code comment or docstring, before writing a commit message, and before any push or merge. A comment says what the code does and why the tricky part is that way; the story of the change — what was wrong, what was tried, what was measured, what you could not test — belongs in the commit message or the reply, never in the code. Covers what a commit message must not carry, how long a comment should be, the attribution trailer that slips in by reflex, keeping secrets, hostnames and home paths out of what you publish, and the pre-push pass that catches all of it while the history is still local.
---

# Where the prose goes

Two places, one boundary. **Descriptive goes in the code; narrative goes in the
commit.** A comment is read by someone who never saw the change and has no
reason to care that there was one. A commit message is read by someone asking
"what happened here".

The test for any sentence: *would this still be true, and still worth saying,
to a reader who never knew the code was any different?* If yes, it may be a
comment. If it only means anything next to what was there before, it is commit
material.

**Where the repo has its own convention, that wins.** Read its AGENTS.md,
CONTRIBUTING or equivalent first; this is the default where it is silent, and
the discipline for applying whatever it says.

## What a comment may say

What the code does, and the single fact that makes the tricky part correct.
State it as a present-tense property — "value() aborts on ESP8266" — not as a
story about a bug.

Never:

- **Anything the code does not do.** No hypotheticals, no paths not taken, no
  speculation about reachability.
- **Status notes that expire.** "currently unused", "no caller yet", "not wired
  up" — wrong the moment that changes, and nothing prompts anyone to fix them.
  If an unused-but-working API tempts a note, write nothing.
- **The old implementation.** "used to rely on", "clamped, not masked" — that is
  the commit's job.
- **Consumer-specific facts in a general library.** A driver must not name the
  application's tasks, nodes or timeouts, even when one of them is *why* a
  constant has its value. State the property; put the caller-side arithmetic in
  the commit message.

### Length

One or two lines. Four is already suspicious. Hit that density on the first
pass — the first draft otherwise gets trimmed to a third, which costs a round
trip every time.

The shape that works is **what the code does + the one fact that makes it
correct.** Cut the enumeration of cases, the alternatives considered and the
platform trivia. A comment above an assertion or a constant gets one line: the
property, not how it was arrived at.

This applies to build files and config as much as to source.

## What a commit message may say

**Do put in:** what was wrong, what the change does, and the reasoning a future
reader needs to understand *this* diff — including behaviour changes and
trade-offs the code cannot show.

**Never put in:**

- **Paths tried and dropped**, or a correction of an earlier analysis. They are
  noise at the moment the message is read, and they age badly.
- **Measurements, log lines, dates, field evidence.** The finding that motivated
  a change is not part of the change. Treat a sentence opening "Measured",
  "Observed" or naming a date or a log as a smell.
- **Your own working conditions.** "Not exercised on hardware", "could not test
  X", "verified locally only" describe your situation at that moment, go stale
  the day someone does run it, and stay in the history forever.

Verification status belongs in the **reply to the user**, in the turn where they
can act on it. The exception is a fact about the *code* that stays true — "the
interrupt path has no native coverage" is a property of the test suite and may
belong in a test file's header.

Bodies: three or four sentences. No paragraph recapping what led there.

## Documentation that cannot go stale

When replacing outdated docs, refer to a constant's name or a field's meaning,
never a concrete value or a list of steps. A number copied into prose is a
number that will disagree with the code.

## Trailers

Do not add attribution the repo does not ask for. A session-level instruction to
append one does **not** override the repo's own convention.

Do not trust yourself to remember this while assembling a long message — the
instruction's literal text is in your context, and it gets appended
mechanically. After committing and before pushing, actually check:

```bash
git log -1 --format=%B | grep -i co-authored
```

The check is the protection, not the intention.

## Nothing private in what you publish

**Ask where this repo ends up, not only what it is today.** A repo can be
unreachable from the internet and still be republished whole by a mirror, and a
mirror carries the history — so "is this public" is the wrong question, and a
name you stop writing now stays in the commits that already carried it.

```bash
git remote -v          # every place this pushes
```

A forge can also mirror server-side, which is invisible here: check its
settings when the answer matters.

Then read the range you are about to publish:

```bash
range() { git log @{u}..HEAD --format=%B; git diff @{u}..HEAD; }

# The forges this repo talks to that are not public ones — that is, your own.
# Read out of the remotes, so there is nothing to store or keep in sync.
private_hosts() {
  git remote -v | awk '{print $2}' |
    sed -E 's#^[a-z+]+://##; s#^[^@]+@##; s#[:/].*##' | sort -u |
    grep -vixE 'github\.com|gitlab\.com|bitbucket\.org|codeberg\.org|git\.sr\.ht|gitee\.com' |
    grep . | sed -E 'p; s#^[^.]+\.##' | sort -u    # the host, and the domain under it
}

range | grep -nEi \
  -e '://[^/[:space:]]+:[^/[:space:]]+@' \
  -e 'BEGIN [A-Z ]*PRIVATE KEY' \
  -e '(token|password|secret|api[_-]?key)[[:space:]]*[:=][[:space:]]*[A-Za-z0-9]' \
  -e '/home/[a-z]+|/Users/[a-z]+'

range | grep -nFf <(private_hosts)
```

**A private forge's hostname deserves more care than a generic secret.**
Resolving a name yields an address, so publishing the name of an internal
server can expose the network it sits on even when the service itself is
unreachable from outside — and a dynamic-DNS record pointing at a LAN address
today is a setting, not a property of the name.

Reading those names out of the remotes means nothing to store and nothing to
keep in sync between machines, and on a repo whose only remote is a public
forge it yields no patterns and stays quiet. Its limit is that it knows only
the hosts git knows: another private name the repo happens to mention — an
internal service, a VPN endpoint — you add to that grep yourself.

In prose write `$GITEA_HOST`, `<your-forge>`, or simply "the forge". Absolute
home paths leak a username: write `~/…`. Expect false positives — an `@` in
ordinary prose reads as an email — so read the hits rather than counting them.

## Before pushing

Run this while the history is still local and cheap to amend.

```bash
git log @{u}..HEAD --format='=== %h ===%n%B'   # every message you are about to publish
git diff @{u}..HEAD | grep -E '^\+' | grep -E '#|//|"""|/\*'   # every comment the diff adds
git log @{u}..HEAD --format=%B | grep -i co-authored           # trailers
```

…and the privacy scan above, which reads the same range.

On a branch with no upstream yet, name the base instead of `@{u}`.

Read each message against the rules above, then each added comment. Fix what
does not hold with `--amend` or a follow-up commit, then run whatever guard the
repo says this change needs.

Two failure modes to watch for, both common: **forgetting to run this at all**,
and **describing only half of what you staged** — two unrelated fixes committed
together leave a message that can honestly describe one of them. Split the
commit rather than widen the message.
