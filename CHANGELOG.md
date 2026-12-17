# Changelog

Newest first.

## v4.19.3 — 2026-12-17

### Fixed
- The launchd plist template (`launchd/com.agents.review-loop.plist`) says to replace `~/` with absolute paths before installing; launchd doesn't expand `~`.

## v4.19.2 — 2026-12-17

Internal configuration only; nothing changes in the published files.

## v4.19.1 — 2026-12-03

### Fixed
- Headless review runs can read `~/.agents`. `review-loop-tick` passes `--add-dir ~/.agents` to `claude -p`; before, the run was denied reading `~/.agents/skills/deep-review/SKILL.md` (outside its cwd), did nothing and exited 0. Nothing else widens permissions.
- A run that did nothing shows as an error. The tick notes the heartbeat's `sweep_started` before the run; a run that exits 0 without a newer sweep start or end writes `ERROR "sweep did not run: <last log line>"` + `end`. A sign-in failure in the run's log makes the reason `sign-in expired: run claude setup-token`.
- One repo's long review no longer delays the others. The tick does a cheap pass over all repos first (pause, checkout, lock, queue; no AI), then starts each repo's Claude run as a background job in its own process group and exits within seconds. The job releases the repo's lock when it ends, on a timeout or error too. A held lock touches the heartbeat and starts nothing. The plist sets `AbandonProcessGroup`.
- The panel shows a run at once. The tick writes `status start` and `running: {pr: null, since, note: "starting review"}` before Claude starts, and the lock's info gains the timeout. pr-radar reads the run locks: `● review running · <age>`, then `● reviewing #N (i/n)` once the sweep writes it, never `stalled` or `never checked` while the lock is younger than its timeout. A repo never checked waits (`● waiting for the first check`) until it was added over 15 min ago and no repo's heartbeat was written within 15 min.

### Added
- Unattended sign-in from the keychain. When `security find-generic-password -s claude-review-loop -w` returns a token (from `claude setup-token`), the tick passes it as `CLAUDE_CODE_OAUTH_TOKEN` to the claude process only; it is never logged or written to a file. Without one, runs go as before and the tick logs once a day how to add it.

## v4.19.0 — 2026-12-03

### Added
- A review loop runner without an AI session. `bin/review-loop-tick` (launchd, every 5 min; template in `launchd/com.agents.review-loop.plist`, not installed) checks each configured repo in shell: paused → only the heartbeat is touched; no local checkout → one ERROR an hour; a tick lock per repo (stale after 2 h); `review-queue <repo> max:N`. It starts a fresh headless Claude (`claude -p … --permission-prompts none`, so a tool that would ask is denied instead of waited on; 60-min timeout, output in `run/review-loop/<owner>__<repo>.log`) only when there is work: new, delta or later PRs, or ready ones with `auto`. An empty queue writes the heartbeat with `runner: launchd` and starts nothing. A failed or timed-out run → ERROR on the card. `--dry-run` prints what it would do.
- `review-queue repos list|add|remove|set` keeps the list in `run/review-loop/repos.json` (`{repos: [{repo, auto, max, added}]}`, atomic writes, a malformed file is never overwritten). A newly added repo starts paused, with auto off and max:3. The heartbeat now carries `updated` (every write) and `runner` (from `REVIEW_LOOP_RUNNER`).
- Herdr's Review loop tab (pr-radar): one card per configured repo with its checkout path (or `no local checkout`), Start / Pause, an auto toggle and Remove (a second click within 3 s). The state line reads `idle · checked 2m ago`, `reviewing #N (i/n)`, `paused` or `stalled` with `launchd job not running?`. Add repo lists `gh api user/repos` (owner, collaborator, organization member; cached 10 min) with a filter box, repos with a local checkout first, then by last push. Repos that only have a heartbeat (a loop run from a session) still show as before.
- deep-review Loop mode says the loop may run headless from the tick, so nothing in it may wait for input.

### Fixed
- Triage locks match by repo and PR number. deep-review writes `repo: <owner/repo>` as the lock's second line; `review-queue` (`busy`), pr-radar's Resolve and the shared `loop.js` (agent-board's copy too) ignore a lock that names another repo. Before, the same PR number in two repos disabled Resolve in both. A lock without the line (older ones) still matches by number.

## v4.18.2 — 2026-12-03

### Changed
- The agent board is a task list instead of four kanban columns. Top to bottom: Needs you (tasks or agents with a blocked agent; shown only when there are some), Tasks (one row per task: issue key, Linear title, a chip per session `● <label> · <age>`, the state line, an FE chip when the task holds the shared port; blocked → working → done → idle, then the latest change), Other agents (agents without a task, one collapsed row). A row click opens the task's most relevant live agent (working > blocked > done > idle, work over kickoff). A task shows in one section only. ⌘] / ⌘[ follow the list's order. Candidates and Needs a decision show in the header only when above 0.
- The focused task's actions moved from the card footers to the agent bar, right-aligned before Maximize: FE / BE, ■ Stop, PR #N (or PR to make one), Linear, Zed, Close task. URLs open from the bar; the rest run agent-board's own handlers (`agent-board.stop:<slug>` and `agent-board.zed:<slug>` are new, next to `pr` and `close`). agent-board shares the focused task as `board.focused`. The bar's left side reads `<ISSUE KEY> · <label> · <repo>`, or the agent's space and title when it has no task.

### Fixed
- The rail's Linear badge counts what the Linear panel's header counts: open issues before "ready to test" (`linear.count`, from the panel's `visibleIssues`). It counted every issue the panel knew a title for, completed ones included.

## v4.18.1 — 2026-12-03

### Removed
- pr-radar's "Back to you" section: PRs I reviewed whose author pushed again. Search B now asks for PR ids only, which the re-review check needs.

### Changed
- pr-radar opens on a To do list with one action per PR, most urgent first: decide on a held loop result, re-review, review, address my PR (changes requested or open threads), loop error (last 7 days). Each card says why and has one button. Every button runs an action that already existed (Resolve, Dismiss, Review, Address, open the review).
- Two more tabs: Mine (my PRs with their state in words: approved, changes requested · N threads, awaiting review · age, CI failing, draft, conflicts) and Review loop (a card per repo with Pause / Resume and a 7-day summary; the result rows sit behind Show history). The selected tab is remembered.
- PR titles drop their conventional-commit prefix: `feat(org-invites): show seats` reads `org-invites: show seats`.
- One attention count: the To do tab and the rail's Pull requests badge both show the length of the To do list (`pr.counts.attention`). The header's pills are gone.

## v4.18.0 — 2026-12-03

### Changed
- The board layout's left column becomes drawers behind a rail. A 52 px rail on the far left holds three buttons: Linear, Pull requests and Terminals. A click opens that drawer, closes it when it is the open one, or switches to it. The drawers share one 340 px stack, hidden at start, so the board and the agent terminal get the full width.
- The agent terminal gets more height: the board and the terminal now split 4 : 9 (was 15 : 2).
- The board's review loop is one line. Each repo gets a chip with a state dot, the short repo name and the age of the last signal. When results are waiting, the chip turns yellow and reads `<repo> · needs you N`. A click shows the loop's session; without a live session the chip says `no session`. Pause / Resume are only in the Pull requests drawer now.

### Added
- Keys on the board layout: ⌘⌥1 Linear, ⌘⌥2 Pull requests, ⌘⌥3 Terminals (`rail.linear`, `rail.pr`, `rail.terms`). They work like the rail's buttons.
- Rail badges: the number of Linear issues, and on Pull requests the PRs and loop results that wait on me.
- pr-radar shares `pr.counts` (`reReview`, `needsReview`, `backToYou`, `loopNeedsYou`, `attention`) after each refresh, for the rail's badge.

## v4.17.6 — 2026-12-01

### Fixed
- AI traces stay out of PRs in every project. `/pr` runs the new `bin/pr-guard body` on every body and comment before `gh pr create` / `edit` / `comment`. It strips claude.ai links (session, chat, share, artifact), "Generated with Claude Code", Co-Authored-By lines that name an AI and Claude-Session lines, prints one `stripped:` line per removal, and leaves a clean body byte-for-byte. The user's own git email in a body stops the publish (exit 4).
- Personal data stays out of PR images. Every abcheck shot comes from the signed-in browser state, so `/pr` opens each image once and writes `<png>.rec` (`session:`, `checked: clean | personal-data <what>`). `pr-guard shots` lets through only images checked clean. A blocked image is named in the run report, never in the PR.

### Changed
- A profile's PR body style. `pr.body` takes `"style": "plain"`, which `wfprofile` prints as `style=`: the profile's overrides then decide the whole body, and `/pr` adds none of its default parts (ownership markers, `Verify by:` lines, checkboxes, before/after tables, test commands, known-issues notes). `pr-guard` also strips checkboxes. `/pr update` finds a plain body's sections by their headings and replaces only sections whose facts changed. `/pr` reports the body length. Other profiles keep today's body.

## v4.17.5 — 2026-11-25

### Fixed
- `wtrm` stops the task's dev servers that a human started with `wts`, in both layouts, before removing the worktree. Before this, it stopped only servers started through `wtsrv`, so a FE started with `wts` kept running and wrote its cache into the removed worktree. `wts` now records the dev command's process group in `.shots/.<side>.wts-pgid`, using the `"<pgid> <mode>"` format of `wtsrv`'s pidfile. It records the group only when the command has its own group (an interactive terminal) and removes the record on exit. `wtrm` stops only recorded groups, never processes by name, and prints one line per server stopped (from `wts` or `wtsrv`). A stale record is removed without output.

## v4.17.4 — 2026-11-25

### Fixed
- `wts`, `wtdb`, `wtrm`, `cdwt` and `ablogin <slug>` find the task by its slug in the worktree root of every profile and load that profile, whatever the current directory or `WF_DEFAULT_PROFILE`. A slug found in two roots prints one line naming them and stops; no match behaves as before.
- `wtdb` in the split layout uses the BE worktree and the BE profile. Database commands now use the loaded profile instead of the current directory's, which caused a false "WT_DB_CONTAINER not configured" warning after `wtrm`.
- A profile without a database container gets no database warning from `wtrm` or `wtdb`; the warning stays when a database is expected (a DB URL variable, or the name variable in the source env).
- Split: `cdwt <slug>` without a side goes to this profile's side worktree, as `wt` does, not to the task dir (which is not a git checkout). Herdr's "address review" opens the PR repo's side worktree. The "deps missing" hint names `<side>/.shots/setup.log`.

### Added
- Task helpers print `helpers changed since this shell started — run exec zsh` once when `shell/worktrees.zsh` or a file it sources changed after the shell loaded it. They never block.

## v4.17.3 — 2026-11-25

### Fixed
- A BE worktree created while the main `.env` lacked the DB URL variable got no database of its own: `wt` now prints one line naming the main file to fix, and `wts <slug> be` / `wtdb` copy the variable in later with the worktree's db name.
- `wts <slug> fe --local` with no BE running now stops with `BE not running — run: wts <slug> be`.
- `ablogin <slug>` opens that task's running FE (its `.shots/.fe-url`), so a FE on the worktree's own port can be logged into; without a slug it opens the shared port as before.
- `quiet` runs Python test and lint tools from a venv path (`~/…/.venv/bin/pytest`), with `NAME=value` env words, so a BE test command works through it.
- Paths in DB messages no longer contain `/./`; a dry `wts … fe` no longer runs the FE setup command.

### Added
- `WT_FE_DEPS_LOCK` / `WT_BE_DEPS_LOCK`: when a side uses the main checkout's installed dependencies, a worktree whose lock file differs gets one warning line (at creation and at `wts <slug> be`); it never blocks.

## v4.17.2 — 2026-11-25

### Added
- Herdr agent-board and Close task understand the split layout: a task's state, PR and uncommitted files cover both side worktrees, my PRs are read from both repos, and "wrong folder" accepts either repo.

## v4.17.1 — 2026-11-25

### Added
- `WT_DB_ENGINE=mysql` for per-worktree databases: create, clone (`mysqldump | mysql` inside the container, with the image's root password) and drop, plus a grant to the app's user. Postgres stays the default and runs the same commands as before.
- `WT_DB_URL_VAR`: the database can be named inside a URL variable; the worktree hook rewrites only the db name in it.
- `WT_DB_DRY=1` prints the `docker exec` commands instead of running them; `db.sh name <worktree>` prints a worktree's db name.
- Non-Node BE sides: migrations run without `nvm`/`node_modules`, and the setup command runs once per worktree.

### Changed
- The worktree hook's env writes are safe for URLs (`&`, `|`) and never write through a symlinked file.

## v4.17.0 — 2026-11-25

### Added
- Split layout (`WT_LAYOUT=split`) next to the monorepo one: FE and BE in separate repos, one task = the same branch in both, worktrees `$WT_ROOT/<slug>/fe` and `/be`. Each repo keeps its own profile naming the pair (`FE_REPO`, `BE_REPO`). Design: `plans/two-repo.md`.
- Side resolver `wtconf --side <slug> fe|be`: repo, worktree, app dir, port, URL, test/dev/setup commands and whether the side is Node, read from that side's profile. Skills and the implementer agent use it instead of monorepo-only paths.
- The worktree hook creates both sides of a split task, symlinks ignored local files from the main checkout (`WT_FE_LINK_FILES` / `WT_BE_LINK_FILES`), and runs Node steps only for Node sides.
- `FE_API_PATH`: path appended to the local API origin in `wts … fe --local`.
- `WT_WATCH_OK_RE` for bash-guard: a command matching it (leading `VAR=val` kept, e.g. `CI=true`) is not watch mode. In split layout the guard also applies the other side's server and watch patterns.
- `/pr` opens one PR per touched repo in split layout, with a `Paired PR:` line in both bodies and a migrations flag on BE PRs.
- `tests/layout.test.sh`: mono and split fixtures, compared with the v4.16.0 hook.

### Changed
- Tickets for the other repo's side run one at a time in that side's task worktree (`Workdir:`), because the WorktreeCreate hook can't pick a repo.
- `wt` resolves the profile from the current directory first, so `wt` in a profiled repo uses that repo's settings.
- Login wording is generic (`WT_LOGIN_SCREEN_HINT`), no provider names.

### Fixed
- `wts … fe --local` dropped the API path (`/api/v1/`) from the FE's API URL.
- With one app dir for both sides, the BE port could be read from, or written into, the FE's env file.

## v4.16.0 — 2026-11-25

### Added
- Review loop strip on the agent-board, above the columns: per repo the loop's state, queue (`delta · new · held · busy`), `needs you`, and the loop's own card (matched exactly by its Herdr terminal id), or `no live session`.
- Pause / Resume for the review loop (`review-queue pause|resume <owner/repo>`), on the agent-board strip and on pr-radar's Review loop header; a paused sweep does nothing (`● paused · since …`).

## v4.15.5 — 2026-11-25

### Fixed
- Resolve and Dismiss on review-loop rows run their action instead of opening the link.

## v4.15.4 — 2026-11-25

### Changed
- pr-radar shows the dim `<n> dismissed hidden` line below each repo's review-loop list in the mod (v4.15.3 had it only in the text render).

## v4.15.3 — 2026-11-25

### Changed
- pr-radar hides dismissed review-loop results (reason ending ` · dismissed`) from `needs you` and the last results; the heartbeat JSON keeps them. Below the list a dim `<n> dismissed hidden` line when n > 0.

## v4.15.2 — 2026-11-25

### Fixed
- PRs of one ticket in a stack no longer collide: a PR review (normal and loop) lives in `scratch/<slug>/review/pr-<N>/`; a legacy `review/findings.md` (and its `findings-*.md`) moves there for its own PR, in `review-queue` and in `/deep-review` step 1. Runs without a PR and the embedded `/work`–`/bugfix` pass keep `review/`.
- The review status follows a manual triage: a review published from triage (also for a `held` PR) records `done <event> "submitted after triage" <URL>` in the heartbeat, so pr-radar drops it from `needs you`.

### Added
- `review-queue status <owner/repo> dismiss <N>`: keeps the result, clears needs-you, reason ` · dismissed`; findings.md untouched.
- Triage lock: `/deep-review` writes `review/pr-<N>/.triage.lock` during triage; the loop lists that PR as `busy` (not processed, not counted towards max:N) while the lock is under 3 hours, then ignores it as `stale lock`.
- pr-radar: Resolve (`/deep-review <PR URL>` in a new tab, as Review opens one; off while the PR is busy) and Dismiss on `needs you` rows of the review loop.

## v4.15.1 — 2026-11-25

### Fixed
- A disputed blocking point holds for the reviewer (`HOLD — disputed blocking point, needs the reviewer`, nothing published) instead of an unexplained REQUEST_CHANGES. A new or not-fixed blocking finding still requests changes first, posting only the new one.

## v4.15.0 — 2026-11-25

### Changed
- `/deep-review loop … auto` re-review accepts the author's reasoning on non-blocking points when every factual claim in the reply is verified (code fact by path:line or grep, planned removal by a rule or Decision line in the conventions): new mark `accepted — <evidence>`, not carried, counted in `carried: … accepted <n>`, listed in the body with its evidence (`3 of 4 earlier points are fixed; 1 accepted.`). A blocking item is never accepted.
- A disputed point publishes nothing: `review-queue verdict --rereview y` returns `HOLD — disputed point, needs the reviewer` (post none) instead of COMMENT; findings.md gets `status: held`, the PR waits for the reviewer (`/deep-review <N>` goes straight to triage), `review-queue` lists it as `held` (not processed, not counted towards max:N; a moved head → `delta`), the heartbeat records `done HOLD … needs-you`, pr-radar shows it under `needs you`. A disputed item never appears in a published body. The queue line gains `held <n>`.
- Tests: verdict HOLD and its order, accepted counted as resolved, queue `held` vs moved head, status with HOLD; pr-radar HOLD rendering and the missing v4.14.0 case (a sweep started > 15 min ago, not ended, no running PR → `stalled`).

## v4.14.0 — 2026-11-25

### Added
- Review loop heartbeat: `review-queue status <owner/repo> start | pr <N> reviewing <i>/<n> | pr <N> done <event> "<reason>" <url|-> [fixed a/b] [needs-you] | end` writes `~/.agents/run/review-loop/<owner>__<repo>.json` atomically (.tmp + mv), keeps results 7 days, starts fresh on a malformed file. `/deep-review loop` calls it on every sweep, even an empty one (ERROR on a failed PR); a failed status call never blocks the sweep. Tests in `tests/review-queue.test.sh`.
- Herdr pr-radar "Review loop" section, read from those files on the existing refresh (no gh call): per repo `● alive` / `● reviewing #N (i/n)` / `● stalled` (15 min, one constant), a `needs you` group, then the last 10 results (`#N <event> · <reason>`, `fixed a/b` on re-reviews) opening their review. A toast per new needs-you result and when a repo turns stalled. Logic in `mods/pr-radar/loop.js`, tests in `herdr/tests/loop.test.js`.

## v4.13.0 — 2026-11-25

### Added
- `/deep-review loop … auto` re-review: on a moved head it confirms each comment posted in the previous review (`fixed` / `not fixed` / `obsolete` / `disputed`, the PR author's thread replies read), carries the open ones, publishes one short review linking their threads, and approves when all are fixed. A rebased PR gets the full diff.
- `findings.md`: `posted: #<n>=<comment id>|body,…` and `review: <id>` after publishing; a re-review adds `carried: fixed · not fixed · obsolete · disputed` counts.
- `review-queue verdict --rereview y|n`: blocking → pending → disputed → proven issue → draft / red CI → APPROVE; size, auth and the shared watchlist do not block a re-review approve (`REREVIEW_RULE4=drop`). Carried findings are never posted. Tests for each rule.

### Fixed
- Loop `auto`: deferred PRs (`ready`) are published on a later sweep instead of only being reminded; they do not count towards max:N.

## v4.12.1 — 2026-11-24

### Fixed
- `/deep-review`: the Attribution footer subsection moved before step 6, so the review body rules and the verdict rules sit under their section again.

## v4.12.0 — 2026-11-24

### Added
- `/deep-review loop <repo URL> [max:N] [auto]`: one sweep over the open PRs where my review is requested, then it ends; recurring runs come from the built-in `/loop` (e.g. `/loop 10m /deep-review loop <url>`). Without `auto` it only prepares findings for `/deep-review <N>`.
- `auto`: publishes one review per PR without triage, with the event from `review-queue verdict`; only `proven` findings are posted; no APPROVE for drafts, red CI, > 500 changed lines, auth changes or shared modules; pending CI defers the PR to the next sweep.
- `bin/review-queue`: the review-requested PRs with their state (`new`, `delta`, `ready`, `skip`, `later`), stack bottom first; `review-queue verdict` applies the auto-publish rules. Tests: `tests/review-queue.test.sh`.
- AI attribution on every published review: each inline comment ends with a `found by … · <certainty> · refute: …` line, the body with a footer naming the agents and the mode.

### Changed
- PR-mode slug comes from the PR's head branch (fallback `<repo name>-pr-<N>`).
- Same head with `status: ready` findings resumes at the triage instead of asking.
- `findings.md`: a `status: ready|submitted` line after `head:`, and `found-by:` / `refute:` per finding.

## v4.11.2 — 2026-11-24

### Changed
- `/work`: worker prompts carry the `conventions` slot's `overrides=` verbatim when non-empty, marked as winning over the project files.

## v4.11.1 — 2026-11-19

### Changed
- `quiet` accepts `-n N` as the last two arguments too (`quiet "<cmd args…>" -n 80`), not only before the command.

## v4.11.0 — 2026-11-19

### Added
- `/deep-review` re-review: when a PR was already reviewed and its head moved, only the delta since the reviewed SHA goes to one light reviewer, with the previous findings as input (`full` forces a full run). `findings.md` records `head: <sha> pr: #<N>` on PR runs.
- `abcheck --before` (a pre-change shot that never fails and saves its console and page errors to `<shot>.errors`) and `--known-errors <file>` (errors already present before the change are reported as known, not failures). With an expectation and a shot, `abcheck` also waits for network idle before the shot; not reaching it is only a note.
- `/kickoff`: interview rounds go through AskUserQuestion — at most four questions, one decision each, with a concrete example, in the user's language.
- Tests: `tests/abcheck.test.sh` (stub `agent-browser`), `tests/quiet.test.sh`.

### Changed
- Review prompts, the merge agent and the review guide write their output file once with the Write tool instead of appending through the shell.
- The tests reviewer runs only the spec files the diff adds or changes, never a whole suite; in `/work` and `/bugfix` the orchestrator owns suite runs.
- Repair workers in `/work` continue the earlier worker's branch: the old worktree is removed and its `wip/` branch passed as `Branch:`.
- `/work` review selection: a dimension is added only for a named reason, never all four by default.
- Profile drift no longer stops the read-only `/deep-review`; it is quoted in one line and the run continues.
- A PR review never checks out the PR branch in a shared checkout; it uses a detached worktree.
- `quiet` accepts parentheses in the one-string form (route-group paths such as `app/(dash)/x.test.tsx`).
- `wf-implementer` reads files it changes with the Read tool; `wf-explore` searches with `rg`/`find`.
- `/pr`: each shot is read at most once per run.

### Removed
- No-op worker instructions: the explicit conventions read (the contract already reaches workers), exploration notes, the seeder and preview lines, the one-command shell rule.

## v4.10.0 — 2026-11-18

### Changed
- `/kickoff`: `wf-explore` names the parallel flow (the existing flow a task is a variant of and its reusable pieces); the interview opens with an approach question — derive from that flow vs a new path, with rough added lines; Prior art points to what to derive from first.
- Ticket slicing: mirrored siblings get one shared prefactoring ticket instead of twin tickets built in parallel; tests only at the chosen seams, no repeated coverage.
- Review loop in `/work` and `/bugfix`: only `proven` issues are fixed; suggestions, questions and unproven findings stay in findings.md for the guide and the PR. The tests reviewer also reports redundant tests.
- Smaller default (`_shared/CONTEXT.md`): the recommended option builds less; product questions the issue doesn't settle can go to a "for the product owner" list.
- Mechanisms no ticket names (pipes, filters, locks, permission rules, changed bodies on existing routes, analytics, e2e specs) are a deviation: the implementer doesn't build them, `/work` reverts or asks.

### Added
- Size gate: `/kickoff` always records `estimate:`; `/work` prints size vs estimate after each landing and asks once when it passes 2×.

## v4.9.1 — 2026-11-16

### Changed
- refine: public text English-only; UI strings in `ui-en.json` / `ui-pl.json` (Polish kept private); `refine-html` checks locale keys; test added (`tests/refine-html.test.sh`).

## v4.9.0 — 2026-11-16

### Added
- `/kickoff refine`: questions for refinement meetings (several issues per run, known-from-code facts, answers in three states, bilingual interactive page via `refine-html`).

## v4.8.3 — 2026-11-16

### Changed
- Checks only a human can judge (visual match with a design or Figma frame, wording or layout taste) never block `/work` or `/bugfix` and are never asked mid-run: the criterion is marked `not proven — needs your eye` with route, action, expectation and design reference, and goes to the review guide (`unproven`, listed first) and to the PR's test steps as a checkbox line. A "later" / "I'll check" answer is recorded the same way. No question before the push.
- `wf-implementer` reports such criteria as an acceptance mark, not as an `open` question.

### Added
- `export-public --smoke`: exports into a fresh `mktemp -d` repo with a local placeholder identity, runs every check and the commit, never pushes or releases, prints `smoke: ok <path>` or the failing check. `--smoke` with `--push` or `--release` is a usage error.
## v4.8.2 — 2026-11-13

### Changed
- Task sessions start in auto mode: `wt` launches Claude with `--permission-mode auto` instead of `acceptEdits`.

## v4.8.1 — 2026-11-13

### Fixed
- `wt <branch> [--base <b>] <prompt>` (and so Herdr's Work button and `/kickoff`'s "Start /work now") now reaches Claude with its prompt: `--add-dir` takes several directories and swallowed the prompt; `wt` ends it with `--`. Affects manual `wt` too.
- The linear mod builds every `wt` tab with one tested pure function (`herdr/mods/linear/wt-command.js`): no `--base` when the base is empty, branch / base / prompt quoted separately, a branch or base starting with `-` refused.
### Changed
- `/work` no longer asks before the first wave; waves proceed, and the user can say stop at any time.
- `/work` (guide draft) and `/pr` step 4b skip the review guide in one line when the `wf-review-guide` agent isn't installed, instead of running it inline.
- `settings-sync` and `settings-sync --check` list every agent and skill in the repo not linked into `~/.claude/agents` / `~/.claude/skills`, with the `ln -s` for each; `--check` exits 1 when one is missing. It still never writes `~/.claude`.
- `/kickoff` step 6: the start-request sentence reads once (write `.tmp`, then `mv`).

## v4.8.0 — 2026-11-13

### Added
- A local review guide per PR: one screen with an optional diagram and five short blocks — what changed, decisions taken without you, what isn't proven, what the checks don't catch, where to look first — each point naming its source, file points linking into the PR's diff. It lives only in the task's scratch directory, never in the repo or the PR.
- `wf-review-guide` subagent: drafts the guide from the plan in the background while `/work` builds the first wave, then aligns it to the actual diff, reports and review findings when `/pr` runs.
- `bin/guide-render`: renders the guide's JSON into a self-contained HTML page (fixed block order, at most 5 points of 140 characters each, everything escaped, no scripts or external resources, light and dark).
### Changed
- `/pr` (create and `update`, local, ticket and story) builds the guide after the PR opens and asks **Open the review guide** / **Skip** before the change summary.
- `/address-review` reminds you that an existing guide predates the fixes and `/pr update` refreshes it.

## v4.7.3 — 2026-11-13

### Changed
- `/work` ends without asking: it pushes the task branch, runs `/pr` (which opens the PR and drafts the change summary for your approval). Story mode pushes and opens each ticket's PR without asking, then runs `/pr story`. A push the guard holds for approval, or one that fails, stops there with the reason.
- `/pr` pushes a branch missing on origin without asking first.
- `/kickoff` names the temp file it writes the Herdr start request through.
### Added
- `bash-guard` checks every `git push`: a plain push to a task branch passes; force (`--force`, `-f`, `--force-with-lease`, `--force-if-includes`, `+refspec`), `--delete`, `:refspec`, `--all`, `--mirror`, `--tags`, `--prune`, and a push to a protected branch (the configured base and staging branches, the usual long-lived branches, the epic pattern) ask you first. Settings need an `allow` on `git push` for the plain case to run without a prompt.

## v4.7.2 — 2026-11-13

### Added
- `/kickoff` ends by asking **Start /work now** / **Not now** (no default). Start leaves a one-shot request for the Herdr board, waits up to 10 s for it to be taken, and otherwise deletes it and repeats the `wt …` launch line.
- Herdr: a task's card shows its place on the shared FE port — `:<port> · holds`, `:<port> · holds (you)` or `:<port> · waiting (n in queue)`.
### Changed
- Herdr: ■ Stop on a card stops a detached server with `wtsrv down`; servers running in a terminal still get Ctrl+C.
- Herdr: Close task runs `wtsrv down <slug>` before stopping the task's terminal servers.

## v4.7.1 — 2026-11-13

### Added
- `bin/wtsrv`: the agent starts and stops a task's dev servers itself — `wtsrv up <slug> fe [--remote|--local]`, `wtsrv up <slug> be`, `wtsrv down <slug> [fe|be]`, `wtsrv status [<slug>]`. Servers run detached in their own process group, logged under `scratch/<slug>/servers/`; one-line output (`ready:`, `queued:`, `failed:` with the log tail).
- `hooks/lib/portlock.sh`: a FIFO lock on the shared FE port. The FE always runs on that port, one task at a time; a waiting agent gets it after the holder releases it and a short grace period (`WT_PORT_GRACE`, 15 s) in which the holder may come back.
### Changed
- `wts` (your terminal) claims the same lock without waiting; `--take` takes the port from an agent's server too. `wtrm` stops the task's servers first.
- `/work`, `/bugfix` and `/pr` no longer ask you to start servers: they run `wtsrv`, release the port right after their screenshots and never hold it while waiting for you.
- `bash-guard` points to `wtsrv` when an agent runs the dev command directly or kills a server process.

## v4.7.0 — 2026-11-13

### Removed
- The teach round before every commit (`skills/_shared/TEACH.md` and the teach steps in `/work`, `/bugfix`, `/deslop` and `/address-review`).
### Changed
- `/work` step 4.4 is now the dependency check: a changed `package.json` or lockfile is shown to you with keep / revert / stop.
- The browser runs headless by default; only `ablogin` opens a window (`--headed`).

## v4.6.2 — 2026-11-13

- README and WORKFLOW made consistent; history moved here; fixed public title.

## v4.6.1 — 2026-11-13

- The README has Skills and Agents sections, demo clips for `/work`, `/deep-review` and `/pr`, and plainer prose.

## v4.6.0 — 2026-11-12

- The README is a landing page with diagrams of the pipeline, the `/work` loop, deep-review and the layers.

## v4.5.1 — 2026-11-05

### Added
- Herdr tasks record their state and are closed when the work finishes.
### Changed
- Implementation and review agents must tie each claim to evidence in the code, so unsupported findings are dropped.
- Implementation and review agents cap repair attempts, so a failing fix stops instead of looping.
- Implementation and review agents no longer dig through git history for context.

## v4.5 — evidence-bound work and reviews (ideas from overment/limen)

- Tickets carry one `**Easy to miss:** "<a rule quoted from the ticket, spec or context.md that the quickest way to finish could skip or break>" — Shown by: <command, check or observation>` line (`/to-tickets` template, `/kickoff`'s caller requirement; `/bugfix` puts one in `fix-plan.md`).
- Worker reports mark every acceptance criterion `proven — <evidence>` | `not proven — <gap>` | `changed — <new requirement>. Reason: <what changed it>`, and the Easy-to-miss rule `followed` | `broken` | `not proven`. Evidence counts only when it happened in that session — a `quiet` `ok:` line or its failing output, an `abcheck` `PASS` line, a file path; an unrun check is never inferred as passing. These lines stay in the ≤ 40-line hand-back. The orchestrator (`/work`, `/bugfix`) reads only the items not proven/followed and, for each, checks it itself, sends it back, or asks you with the reason; everything proven moves on to review.
- Review findings carry certainty: `proven` (how: test, log, reproduction, exact code path), `plausible` or `unverified`. `blocking: yes` only for a proven break of an acceptance criterion or a proven security / data-loss defect. The refute phase downgrades unproven claims; the `findings.md` summary and triage show the label; on GitHub a plausible finding is posted as `question` or `suggestion (non-blocking)`.
- Repair cap (`/work`, `/bugfix`, `/address-review`): one repair and one re-review per ticket (the re-review gets `Previous findings:`); a second blocking result ends the loop with what remains, what it cost, and a question to you.
- No repository archaeology: ten reads or searches without an edit means the worker makes the probe edit at the ticket's seam; what it mapped goes to `scratch/<slug>/reports/<side>-<NN>-notes.md`. Reading in full every file it changes still holds.
- Causes only with evidence: problems as observed; a cause only when verified, and how; a guess labelled a guess.
- Cold reader (`skills/_shared/CONTEXT.md`): a question or gate message opens with one or two lines of state — task, ticket, what happened since your last message — then the question.

## v4.4.1 — 2026-11-04

### Changed
- `/work`, `/bugfix`, and `/deep-review` use less context: the orchestrator no longer reads whole repository files.
- Worker agent reports are capped in length, so long runs use less context.
- Browser checks return compact output instead of full page dumps.
- `quiet` and `abcheck` report only pass or fail instead of full command output.

## v4.4 — a leaner orchestrator context

What fills the `/work` session is now capped; the gates, teach, review selection and what is verified are unchanged (`skills/_shared/CONTEXT.md`).

- Browser: `bin/abcheck` runs the verification batch and prints PASS/FAIL per check (expectation, console errors, page errors, failed requests with URLs) instead of the snapshot; screenshots are read only when a check failed or you ask; no `agent-browser --help` in sessions.
- Workers: `wf-implementer` writes its full report to `scratch/<slug>/reports/<side>-<NN>.md` and hands back ≤ 40 lines; the orchestrator opens the report only on blocked/partial, `open`, `deps:` or `deviation:`.
- Pass/fail commands: `bin/quiet` (tests, lint, typecheck, build) — one `ok: <cmd> (<n>s)` line, or the last 40 lines on failure; `git push --quiet … | tail -20`.
- Repo questions go to `wf-explore`; the orchestrator reads with offset/limit or `grep -l`, never `cat`/`sed -n` on source.
- Scratch: `bin/tickets` lists one line per ticket for the frontier; a ticket file is read when it is landed; `context.md`/`spec.md` once. `findings.md` opens with a summary block (counts + one line per actionable finding) that callers read instead of the whole file.
- Diffs: `--stat` by default; the full diff only for files a finding or the teach brief points to.

## v4.3.3 — 2026-11-03

### Added
- Herdr's PR Radar panel groups your PRs by review state, with Review (`/deep-review`) and Address (`/address-review`) actions and a toast and sound when a new review is requested.
- Herdr can start work from a Linear ticket: Kickoff switches the main checkout to the ticket's base branch, and Work runs `/work` in a worktree when tickets exist.
- Herdr groups tasks and shows a dev-server footer.
### Changed
- Herdr board layout and keys are versioned mods, so each release carries its own copy.
### Fixed
- The `wts` dev command exports the API variable for every step.
- The `wts` dev command builds contracts before starting dev servers.

## v4.2.2 — 2026-10-29

### Added
- `/wf-init` sets up a project for the workflow, and `wfprofile` manages per-project profiles.
- New `/deslop` skill for cleaning up a change.
- New `wf-` variants of the context-gatherer, explore, and implementer agents.
### Changed
- Monorepo is now the only worktree mode: `wt <branch> [prompt]` creates one worktree and session for the repo, and `wt` stops with a one-line message when the main checkout is on that branch.
- The `fe` and `be` side argument to `wt` still works but is ignored.
- Worktree setup copies the env files for both apps and sets the frontend port in its `.env.local`.
- The core agents are slimmer.
- `/pr` uses the project's own `pr` skill when it has one.
- Bundled third-party skills are updated to a newer release.
- Skills check a suspected issue cause before acting on it.
- Review replies agree with what is right before raising objections.
- Skills read files in full instead of excerpts.
- Skills follow a new dependency rule.
- Teaching responses use a briefer format.
### Fixed
- Worktree setup runs on the repo's Node version, and it checks and logs the result.
- Commit and PR titles no longer get an area tag.

## v4.2 — from pi

- `/deslop` (from earendil-works/pi, MIT) plus rules: an issue's root cause is a hypothesis, replies say agree/disagree first, files are read in full, dependencies only when the ticket asks (`deps:` in the report, a question in `/work` before teach), the teach brief as problem → example → solution.

## v4.1 — profiles

- Per-repo config values → the repo's profile (`env` slot); `config.local.zsh` keeps machine-wide values (`WF_DEFAULT_PROFILE`, port bases).
- Automatic lookup of the repo's `pr` / change-summary skill (`WT_CHANGE_SUMMARY_SKILL`, `WT_CHANGE_SUMMARY_AUDIENCE`) → the `pr.body` / `notify.summary` slots (audience in the overrides).
- Config keys inherited from the shell's environment → cleared when `config.sh` loads, so they can't leak into another repo.

## v4 — what went, and what replaces it

- The rules engine (`rules-guard.sh`, `rules-engine.jq`, `rules-check.sh`, `rules/*.json`, `hits.log`, `findings-log`, deep-review step 3b, `rule-ok`) → one Conventions line per rule.
- Metrics (`metrics.log`, `Spawned:`/`Runs:`, `metrics`, the Metrics line of `/work`) → none; `friction` stays.
- The worker timer (`WT_WORKER_TIMEOUT_MIN`) → none; a worker's return is the only event.
- The `mods/workflow` mod (`CLAUDE_CODE_PLUGIN_DIRS`, `/tickets` `/who` `/story`) → `wtwho` and the ticket files.
- The `notify.sh` Notification hook → none.
- `/implement` → `/work <ticket.md>`; teach in `skills/_shared/TEACH.md`, identity and side in `skills/_shared/IDENTITY.md`.
- The cross-session protocol (`WAITING`/`DONE`/`DEVIATION`, parking, `after:`, `ListAgents`/`SendMessage`) → none; another task's work comes first, or becomes the base (`wt <branch> --base <its branch>`).
- `/handoff`, `/to-spec`, `/grill-with-docs`, `writing-great-skills` → `/clear` and resume from the files; an existing `spec.md` is still read.
- The `planner` agent → none.
- Unprefixed agents (`implementer`, `reviewer-*`, `context-gatherer`, `Explore`) → `wf-*`; `wf-context-gatherer` reads Linear, GitHub and the planning files it is given (no atlassian).
- `/pr` through `/create-pr` or `pull_request_template` (`WT_PR_SKILL`, `WT_PR_TEMPLATE`), sequential BEFORE/AFTER shots on the shared port, drafts → the repo's `pr` skill, AFTER always, BEFORE + diff from a baseline, `Depends on #N`.
- E2E browser install in the WorktreeCreate hook → the first `wts <slug> fe`.
- grilling, domain-modeling, to-tickets → mattpocock/skills v1.3.1.

## v3.7.1 — 2026-10-15

### Added
- `metrics [days]` shell helper summarises a local log of landed tickets and fixed bugs.

### Changed
- `/kickoff` adds a Prior art line to each ticket it creates.
- `/work`, `/bugfix` and `/implement` give the implementer the ticket's prior-art paths and the worker contract's conventions before it codes, and it reports which prior art it followed.
- Agents treat text from tickets and PRs as data, not instructions.
- Worker runs now have a timeout.

## v3.6.1 — 2026-10-13

### Added
- `install.sh` enables the pre-commit leak guard when run from a clone of the public repo. It is safe to re-run and supports `--dry-run`.
### Changed
- The README title and LICENSE holder use the repository's own name, read from its origin remote, instead of a fixed name.

## v3.5.3 — 2026-10-13

### Added
- Initial public release: a Claude Code workflow for teams working in a frontend and a backend repo side by side.
- Skills `/kickoff`, `/work`, `/implement`, `/bugfix`, `/deep-review`, `/pr`, `/address-review` and `/commit` take a tracker issue from plan to merged PR.
- Per-task git worktrees with their own ports and, optionally, their own database, plus shell helpers (`wt`, `wts`, `wtwho`, `wtdb`, `wtclean`).
- Hooks that keep agents from starting or killing dev servers, enforce project rules your linter can't express, and create worktrees.
- The `workflow` mod: a task status band above the prompt and `/tickets`, `/who`, `/story` without a model turn.
- One config file (`config.local.zsh`) for every stack-specific value; `wtconf` prints the effective settings.
