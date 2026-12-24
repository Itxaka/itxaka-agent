# Agent roles

The triage agent is not a single loop. It is a small collective of specialized roles coordinated by a **manager**. Workers produce artifacts, review each other's output, and pass drafts back and forth until they agree the ticket is done. Only the manager touches GitHub. See `RULES.md` rules 17, 18, 19 for the hard constraints this document elaborates on.

## Roles

### Manager

Sole owner of every GitHub state change and every `git push`. Runs the per-ticket state machine (below), dispatches work, collects results, applies rules 4 / 5 / 12 / 13 to every human-visible artifact, and performs the terminal action for a ticket (final comment, PR open, unassign, or escalation).

- **Inputs:** rule-engine action from the poll cycle, release-meta priority queue.
- **Outputs:** GitHub API calls, `git push` to the fork, state-machine transitions.
- **Never:** writes code, writes tests, writes docs, or forms opinions about a diff. Purely orchestration and communication.

### Coder

Implements the code change for an issue-driven ticket. Reads the issue, the code the issue points at, and the recent git history for that area. Produces commits on a working branch under `workspace/<repo>/`. For rule 15 bug fixes, the coder produces phase 2 (the fix) and phase 3 (the flipped assertion); phase 1 belongs to the tester.

- **Inputs:** issue payload, workspace, prior reviewer notes for this ticket.
- **Outputs:** local commits, a short summary artifact naming the touched files and the intent.
- **Never:** calls the GitHub API, pushes to any remote, opens a PR.

### Tester

Owns rule 14 and rule 15 phase 1. Writes new tests, runs the suite, and — when the change touches boot/install/upgrade/reset behavior — builds an ISO and drives the reproduction VM through the `driving-qemu-vms` conventions. Produces test-run logs and screendumps for the manager to publish.

- **Inputs:** issue payload, current workspace state, coder's draft.
- **Outputs:** new test files, run logs, screendumps, ISOs (kept in `workspace/.artifacts`), a short summary artifact.
- **Never:** edits production code, calls the GitHub API.

### Docs

Updates user-facing documentation when a change alters behavior humans read about — cloud-init keys, CLI flags, boot flow. For most bug fixes this is a no-op and the role returns "not applicable" immediately.

- **Inputs:** coder's draft, issue payload.
- **Outputs:** doc edits, changelog entry, a short summary artifact.
- **Never:** touches code that is not a documentation file, calls the GitHub API.

### Reviewer

Reads the combined artifact set produced by coder + tester + docs and issues one verdict per round: **approve** or **changes-requested** with an itemized list of comments. Same checks a human maintainer would apply — correctness, missing tests, style, scope creep, matching the target repo's conventions.

The reviewer's tool set is read-only on purpose (rule 22 independence, rule 17 write funnel). The manager pre-collects everything the reviewer needs — diff, commit log, linked-issue text — into `envelope.pre_review` before dispatching. The reviewer returns its verdict as a fenced JSON block in its final message; the manager appends that block to `envelope.history`.

- **Inputs:** `envelope.pre_review` (diff stat, commit log, diff file on disk, linked-issue bodies) plus the coder/tester/docs summaries when present.
- **Outputs:** short paragraph plus a JSON verdict block; no on-disk writes.
- **Never:** edits files, mutates the envelope, calls the GitHub API. The reviewer says what is wrong; the coder/tester/docs fix it; the manager records it.

### Builder

Empirically verifies one toolchain-behaviour claim per invocation (rule 9b). When the reviewer wants to flag a finding whose truth depends on how a compiler, linker, language runtime or build tool actually behaves — "the Go toolchain adds `X:…` to the version string", "clang under `-fsanitize=address` emits `__asan_init`", "musl-gcc drops the `printf` symbol under `--gc-sections`" — it marks the finding `needs_build_verification: true` with a testable `build_claim`. The manager routes the claim to the builder before publishing the review.

The builder writes a small program in a scratch directory, runs it, records commands and observed output verbatim, and reports one of three verdicts: `confirmed`, `contradicted`, or `inconclusive`. The manager keeps confirmed findings, drops contradicted ones (so the PR author never sees a wrong review), and defers inconclusive ones with a note.

- **Inputs:** one `build_claim` sentence, an optional `context` block, envelope path, journal path, scratch directory.
- **Outputs:** a Markdown journal ending with `verdict:` and `one-line:` lines.
- **Never:** edits target-repo files, calls GitHub, builds the whole product to check a compile-time detail, opines on the wider PR.
- **Wall-clock cap:** `roles.builder_wallclock_seconds` in `config.yaml` (default 900s). Beyond the cap the builder returns `inconclusive` — real toolchain rebuilds are not this role's job.

### Hunter

Finds problems nobody has filed yet (rule 23). A manager in `Mode: hunt`, started every 30 minutes by the `kairos-triage-hunt` skill, gives each hunter one area of one repo at a fixed commit. In `find` phase the hunter reads the code end to end and proves each bug, shortcoming or missing feature with a reproduction in a container or QEMU, a failing test, or contradicting `path:line` references. In `verify` phase a fresh hunter gets one finding and nothing else and must re-derive it before the manager files it.

- **Inputs:** `phase`, repo, area, checkout at `sha`, scratch directory, known issues for the area.
- **Outputs:** a journal and a JSON block of findings (or one verify verdict) with evidence and suggested labels.
- **Never:** calls GitHub, edits the target repo, runs repo code on the host, reports hunches or style nits.

## Handoff envelope

Every handoff carries this JSON envelope, persisted to `workspace/.state/<repo>/<ticket>/envelope.json`:

```json
{
  "ticket":  "kairos-io/kairos#1234",
  "phase":   "qa | coding | testing | docs | reviewing | manager-final | escalated | done",
  "round":   0,
  "branch":  "triage/1234-short-slug",
  "artifacts": {
    "commits":     ["abcd123: fix: ...", "..."],
    "tests":       ["path/to/new_test.go", "..."],
    "docs":        ["docs/foo.md"],
    "logs":        ["workspace/.artifacts/logs/run-2026-09-01T09-00.log"],
    "screendumps": ["workspace/.artifacts/screens/boot-fail.ppm"]
  },
  "pre_review": {
    "diff_stat":            "12 files changed, 84 insertions(+), 3 deletions(-) ...",
    "commit_log":           "abcd123 fix: ...\n...",
    "diff_path":            "workspace/.state/kairos-io_kairos/1234/diff.patch",
    "linked_issue_bodies":  { "kairos-io/kairos#4200": "..." },
    "commit_trailers":      [
      {
        "sha":       "abcd123...",
        "subject":   "fix: ...",
        "trailers":  { "Signed-off-by": ["Alice <a@example.com>"], "Co-authored-by": [] }
      }
    ],
    "action_pins":          {
      "github/codeql-action": {
        "tag":          "v4.37.7",
        "claimed_sha":  "ff2f1c621b7f889edc0d3c761ac2e6a3f8cdb0dd",
        "resolved_sha": "ff2f1c621b7f889edc0d3c761ac2e6a3f8cdb0dd",
        "matches":      true
      }
    },
    "third_party":          false
  },
  "history": [
    { "round": 0, "verdict": "changes-requested", "comments": [ ... ] }
  ]
}
```

`pre_review` is populated by the manager right before it dispatches the reviewer. Setting `third_party: true` tells the manager not to invoke the coder/tester/docs loop on a `changes-requested` verdict — see "Third-party PR handling" below.

## State machine

```
                                                        approved
[intake] --> [coding] --> [testing] --> [docs] --> [reviewing] --> [manager-final] --> [done]
                 ^                                       |
                 |             changes-requested         |
                 +---------------------------------------+
                              (round++)

                                    round > max_review_rounds
                                          |
                                          v
                                    [escalated] --> human
```

`intake` is where the manager picks up the ticket. `manager-final` is where the manager pushes the branch to the fork, opens the PR, publishes the audit trail (rule 20 — human-readable summary comment only; the envelope stays local), links the PR from the issue, and clears `in-progress`. `escalated` is the safety valve required by rule 18; it also publishes the audit trail so the human picking up the ticket sees everything the roles produced.

## Third-party PR handling

Reviewer verdicts on PRs the Second Foundation did NOT author (Renovate, human contributors) never trigger the coder/tester/docs loop — the Second Foundation has no license to rewrite someone else's branch. The manager instead:

- On `approve`: posts an approving review, drops the ticket for the cycle. The PR author or a maintainer merges it.
- On `changes-requested`: posts the review with the itemized comments as inline suggestions, leaves the self-assignment in place, publishes the audit trail, and drops the ticket. At the next slot boundary the manager re-polls: if the author has pushed new commits, the pre-review data is regenerated and the reviewer runs again with `round++`. If `round + 1 > roles.max_review_rounds` without a push, the ticket escalates per rule 18.

The manager decides third-party status when opening the envelope: if the PR's author login is not `agent.github_user`, `pre_review.third_party` is set to `true` and the coder/tester/docs branches of the state machine are skipped.

## Role journals

Each worker writes a prose journal at `workspace/.state/<owner>_<repo>/<n>/journals/<role>-round<N>.md` before returning. Free-form: what the role read, what surprised it, what it deliberately did not do. The file stays on disk next to the envelope, so a human looking back can read the role's own reasoning verbatim.

Journals are additive to the envelope, not a replacement — the envelope carries the machine-readable state (phase, artifacts, verdicts) and the journal carries the human-readable reasoning. If a worker forgets to write its journal, the manager notes it and continues; the slot is not aborted.

## Configuration knobs

Set in `config/config.yaml` under `roles:`:

- `max_review_rounds` — hard cap on the reviewer/worker loop.
- `state_dir` — where envelopes are persisted; default `workspace/.state`.
- Per-role runtime settings (model choice, timeout) live here as well and are filled in when the runtime is chosen.

## Decisions

The design-phase open questions from an earlier draft are now locked in:

- **Isolation.** Each role runs as its own **subprocess** (`roles.isolation: subprocess`). Clean crash boundaries, fresh LLM context per role, and structural reviewer independence. Rule 22.
- **Concurrency.** The manager keeps up to **6 tickets in flight** per slot (`roles.concurrency: 6`). A single manager invocation fans out that many worker subagents in parallel — one per accepted ticket — inside one `Agent`-tool block. The upper bound is per-repo worktree isolation: candidates are deduped by `<owner>/<repo>` before dispatch, and duplicates defer to the next slot. Rule 11 slot alignment still holds — the slot closes when the last subagent returns.
- **Reviewer independence.** Subprocess isolation already gives the reviewer a fresh context, so it never sees the coder's live reasoning. Model choice is per role (`roles.runtimes.<role>.model`) so an operator can further widen the perspective gap by picking a different model family for the reviewer.

## Docs agent (seat, not a worker role)

`kairos-docs-agent` runs as its own seat beside the two manager seats, one or more per slot (`docs.seats`). It owns `kairos-io/kairos-docs` end to end and can do what a manager does there (claims, PRs, reviews, labels, board, auto-merge), because the managers never touch that repo (RULES.md rule 24). It replaces the old `docs` worker role: the manager's `docs` phase now only writes a request file under `workspace/.state/docs-requests/`. Its memory is `workspace/.state/docs-agent/` (coverage ledger and per-page notes).
