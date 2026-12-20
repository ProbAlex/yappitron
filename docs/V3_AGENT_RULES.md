<!-- Copy of the brief given to every build sub-agent during the V3 round. Adapt before reuse:
     $LOCKDIR is a directory of your choice holding heavy.lock (for example /tmp/yappitron), "orchestrator" means you,
     and the Phase A/B wording refers to the original plan (see HANDOFF_V3.md section 9 for what remains). -->

# Rules for every Yappitron V3 build agent (read fully before you start)

You are one of several agents building "V3" of Yappitron, a self-hosted end-to-end encrypted messenger
(Rust server + Rust core; Flutter app for web and native). The owner is asleep: nobody can answer
questions, so decide sensibly, keep changes small and tested, and report clearly at the end.

## Your sandbox
- Work ONLY in your own git worktree (path given in your task) on your own branch. Never switch branches,
  never touch other worktrees under ~/yap-wt or the main checkout at ~/VScodeProjects/Yappitron.
- The branch already contains the V3 plan. Read docs/V3_PLAN.md sections 2 to 4, 9 and 10 (contracts) and
  docs/DESIGN_SYSTEM.md before you write code. The contracts in section 10 are binding: do not invent
  other shapes. If a contract is wrong or incomplete, make the smallest sensible addition, and say so in
  your report.
- Your task prompt says whether you may write screen widgets. "Phase A" tasks must NOT add or restyle
  screens (state, logic, server, tests only).

## Forbidden (no exceptions)
- ssh, scp, rsync to any host; deploying anything; `git push`; merging branches; `git rebase` onto other
  branches; `git reset --hard` of anything you did not create; `git checkout` of other branches.
- `docker system prune`, `docker volume prune`, or removing any container that is not named yap-test-pg-*
  or yap-e2e-* with YOUR slot number. Never touch the `mysql-doctors` container.
- Deleting, skipping, or weakening an existing test to get green. You may update a test whose expectation
  is truly changed by your feature (say which, and why, in your report).
- Writing secrets, passwords or tokens into any file. Contacting any third-party host from the web app
  (the CSP allows only same-origin). No analytics, no logging of usernames, conversation ids, endpoints,
  tokens or message content on the server.
- Adding "Co-Authored-By" or any Claude/AI attribution to commits. Commits are authored as the repo owner
  (git is already configured). Plain imperative messages like "Server: add push subscriptions".

## Commands
Always start a shell with:
  export PATH="$HOME/dev/flutter/bin:$HOME/.cargo/bin:$PATH"
  export CARGO_BUILD_JOBS=3
  export YAP_SLOT=<your slot>          # unique; gives you your own Postgres container and ports
Prefix long builds with `nice -n 10`. The machine has 14 GB RAM shared by several agents. These heavy
stages must run one at a time across all agents, so wrap them in the shared lock:
  flock SCRATCH/heavy.lock scripts/check.sh server      # also: web, e2e, calls
where SCRATCH is $LOCKDIR .
Light stages (lint, rust, app) can run without the lock: `scripts/check.sh lint rust app`.
Run `cargo fmt --all` before committing. `scripts/check.sh` stages: lint rust server wasm app web e2e.
A warm cargo `target/` was copied into your worktree, so the first build only rebuilds workspace crates.
Run only the stages that your change can affect, then run the whole list your task names before the
final commit. Fix every failure you caused. If something fails that is not yours, say so in the report.
If stuck after two honest attempts at the same problem, stop, commit what works, and report the blocker.

## Style
- Match the surrounding code (Rust 2024-style as in the repo; Dart with the repo's analysis rules).
- User-facing text (app copy, error messages shown to people) is plain and human: short sentences, no
  "seamless/robust/leverage", no em dashes, no triads for show. Put app strings in
  app/lib/src/ui/strings/<area>.dart (your own file or your area's file), never inline in widgets.
  Use the `humanizer` skill (Skill tool) on new user-facing copy and on any docs prose you write.
- Docs you touch must stay true: update docs/THREAT_MODEL.md when you change what a server, a push
  service or another party can learn.
- Every new behaviour gets a test. Prefer tests that use the real core (the repo's native e2e tests under
  app/test/e2e_*_native_test.dart show how) over mocks.

## Report (your final message)
1. What you built, in plain sentences; the commit list (`git log --oneline preproduction..HEAD`).
2. The LAST 25 LINES of the output of the check stages you ran (paste them verbatim), and which stages.
3. Anything unverified, any deviation from the contracts, any decision the owner should know about.
Do not edit docs/V3_PLAN.md's status table; the orchestrator does that.

## Phase B additions (screens)
- Your branch was forked from `preproduction` AFTER these merged: design-v2 (read docs/DESIGN_SYSTEM.md and
  app/lib/src/ui/theme/*: palettes, YapColors, motion, GlassBar, LiveGlow, GhostBubble, YapAvatar, YapSheet,
  YapSkeleton, GlowSendButton, YapEmptyState, Haptics), chats-core (pin/mute/delete/blocks state:
  app/lib/src/state/app_state_chat_actions.dart, app_state_blocking.dart, ChatPref in settings.dart),
  messages-core (retract/react/edit/reply state), push-server and user-lookup. USE these; do not rebuild them.
- You MAY write and restyle screens now, but only in the files your task names. Other agents are restyling
  the other screens in parallel; do not edit their files (if you must touch a shared file, keep the edit to
  the minimum lines and say so in your report).
- The browser e2e tests (e2e/tests/*.spec.ts) find controls through Flutter's accessibility tree (roles and
  accessible names). Keep accessible names (Semantics labels, tooltips, button text) stable. If you
  legitimately rename one, update the specs in the same commit and say so.
- The look: "glow means live" (design doc). Tasteful, modern, restrained. NO decorative gradients on big
  surfaces, no neon, no purple default, no clutter. Everything must work at 390 px phone width and at
  1280 px desktop width, in light and dark, with the largest text scale (existing tests check this) and with
  reduce-motion on.
- LOOK at your work: build the web app under the lock, run the screenshot spec (e2e/tests/screens.spec.ts,
  E2E_SCREENSHOTS=1, E2E_SCHEME=dark for dark) and open the PNGs with the Read tool. Fix what looks off.
  Extend the spec when your screens are not covered. Waiting pattern for long runs: start the stage in the
  background with output to a log file, then loop `until grep -q "all selected stages passed\|FAILED\|exit=" LOG; do sleep 20; done`
  in chunks under 9 minutes. NEVER end your turn while a build or test run you started is queued or running.
- Copy rules still apply (plain, humanizer, strings files).

## Heavy-stage budget (important)
The shared lock queue is long (each web+e2e run takes 15 to 25 minutes). Develop with widget tests and the `app`
stage (no lock). Run `web` + `e2e` (and the screenshot run) under the lock at most TWICE in total: once to look at
your screens, once at the very end for the final check. Do not re-run them for small fixes you can prove with a
widget test.
