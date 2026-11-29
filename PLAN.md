# K15 GTO — Solver Plan

A GTO solver for No-Limit Hold'em in the style of PioSOLVER, GTO+ and GTO Wizard:
a headless C++ solver server (Windows and Linux) and a Flutter client (Windows and Android).

## 1. Decisions taken

| Topic | Decision |
|---|---|
| Solver scope v1 | Heads-up **postflop** solver (flop, turn, river) |
| 6-max / 9-max, 100 / 200 / 300BB | Covered by an editable **preflop range library** that pre-fills ranges, pot and stacks for the postflop solve |
| Node locking | **In v1**: fix a player's strategy at any node and re-solve around it |
| Engine language | **C++20** |
| Client | **Flutter** (one codebase, Windows + Android) |
| Local solving | **Windows only**. Android is always a remote client |
| After v1 (built, see 3.7 and M9) | Preflop solving, multiway postflop (3–9 players), PLO4: a separate Monte Carlo CFR engine (`gto::mc`) next to the exact heads-up solver; heads-up PLO4 also solves exactly |

## 2. Architecture

```
┌──────────────────────────┐        gRPC (protobuf, HTTP/2)        ┌───────────────────────────┐
│ Flutter client           │  ───────────────────────────────────▶ │ gto-server (C++)          │
│  Windows / Android       │  ◀─── streamed progress + node data ─ │  Windows / Linux          │
│                          │                                        │                           │
│  startup: Local | Remote │                                        │  API layer (gRPC)         │
└──────────┬───────────────┘                                        │  Job manager + queue      │
           │ Local mode (Windows): client starts the                │  Solution store (disk)    │
           │ bundled gto-server.exe as a child process              │  libsolver (engine)       │
           └──────────────────────────────────────────────────────▶ └───────────────────────────┘
```

**One code path for local and remote.** In local mode the Windows client launches the bundled
`gto-server.exe` on `127.0.0.1` with a random port and a one-time password, then talks to it exactly
as it would to a remote server. No FFI, no second integration to maintain, and a crash in the
solver cannot take the GUI down.

**The server owns the solve.** Solves are long-running jobs with an id. The client can disconnect
(phone goes to sleep, laptop closes) and reattach later. Solutions stay on the server and are
browsed **node by node**; the client never downloads a multi-gigabyte tree.

### Components

| Component | Contents |
|---|---|
| `libsolver` (static lib) | Cards, hand evaluator, ranges, tree builder, isomorphism, CFR, best response, save/load. No networking, fully unit-testable |
| `gto-server` (exe) | gRPC API, job queue, resource limits, solution store, auth, logging |
| `gto-cli` (exe) | Runs a solve from a JSON config. Used for benchmarks, regression tests and scripting |
| `proto/` | The API contract. Generates C++ and Dart code |
| `app/` (Flutter) | The GUI |

## 3. Solver engine

### 3.1 Algorithm
- **Discounted CFR** (Brown & Sandholm 2019, α=1.5, β=0, γ=2) with alternating updates, computed
  as vectors over all hands in a range. This is the standard for this class of solver.
- **Showdown evaluation in O(n)** per node: hands sorted by strength, prefix sums, card-removal
  correction. This is the single most important optimisation; the naive version is O(n²).
- **Suit isomorphism** on turn and river cards: equivalent runouts are solved once and mapped back
  (about a quarter less work and memory on two-tone flops and more than half on monotone ones; nothing on rainbow flops, where no two suits are alike).
- **Exploitability** from a best-response pass, reported in % of pot. Solves stop at a target
  exploitability, an iteration limit, or on user request.

### 3.2 Game tree
Input for a solve:
- Board (3, 4 or 5 cards), OOP and IP ranges (1326 weights each), starting pot, effective stack.
- Bet sizes per street and per player: % of pot, raise multipliers, all-in, geometric sizing.
- Donk bets on/off, raise cap, all-in threshold, "force all-in when remaining stack is below x%".
- Rake (% and cap).

The tree builder reports **node count and estimated memory before the solve starts**, so the
server can reject or queue a job that does not fit.

### 3.3 Performance and memory
- Flat arrays for regrets and strategy sums, one block per node, no per-node heap allocation.
- 32-bit floats, or **16-bit storage** (`SolverConfig::compress`, `--compress` in `gto-cli`):
  regrets as signed and strategy sums as unsigned 16-bit integers, each node scaled to its largest
  value. Halves the memory. Rounding is stochastic (up with the probability of the remainder),
  seeded from node and iteration so results do not depend on the thread count. Rounding to the
  nearest step stalled solves at 0.2-0.3% of the pot, because small, slowly discounted values kept
  rounding back to where they were; stochastic rounding converges like floats (0.012% against
  0.011% of the pot on `turn_srp` after 1500 iterations). Packing and unpacking are AVX2 kernels.
  Large trees solve faster this way (less memory traffic), small ones a few percent slower, so the
  server compresses when the float version would need 256 MB or more (`kCompressFromBytes`), or
  when only the 16-bit version fits its memory limit. Saved states are written as floats either
  way.
- Multithreading: every first-dealt card of a pass (flop → turn cards, or turn → river cards) is
  one task, and all of them run as a single parallel batch. Thread pool, no locks on the hot path.
- Built for AVX2 by default (`GTO_ENABLE_AVX2`); the programs refuse to start on a processor
  without it. The per-hand loops are written so that the compiler vectorises them; there are no
  hand-written SIMD kernels and no runtime dispatch yet.
- Showdowns run from running sums prepared once per board: the opponent's reach in order of
  strength, summed up once in total and once per card. Each of our hands then reads its totals
  (weaker, weaker or equal, all compatible) at precomputed positions, independently of the other
  hands. This replaced one long list of steps whose every step waited for the one before. An
  AVX2 version with eight interleaved sums and gathered reads was faster on one P-core but slower
  on all 32 threads (the E-cores are slow at gathers), so the plain version stays.
- 300BB trees grow fast because more raises fit before all-in. The raise cap, all-in threshold
  and the memory estimate are what keep these solvable; default tree presets per stack depth will
  be tuned for this.

Measured on an i9-14900K (8 fast and 16 slow cores, 32 threads), best of three, single-thread runs
pinned to a fast core:

| Spot | Before M8 | First round | Second round |
|---|---|---|---|
| `examples/turn_srp.json`, 1 thread | 7.5 s | 4.4 s | 2.9 s |
| `examples/turn_srp.json`, 32 threads | 0.78 s | 0.30 s | 0.22 s |
| `examples/flop_3bet.json`, 1 thread | 15.4 s | 9.3 s | 6.7 s |
| `examples/flop_3bet.json`, 32 threads | 1.41 s | 0.68 s | 0.58 s |
| `examples/flop_srp_wide.json` (60 iterations), 32 threads | | 9.8 s, 2.6 GB | 7.0 s, 1.3 GB (compressed) |

The second round is the showdown rewrite and, for the large spot, 16-bit storage; with floats the
large spot takes 8.4 s. The example spots are below 256 MB and run with floats.

Before the second round, single-threaded, about 60% of the time went into showdowns, 15% into
folds and 13% into computing strategies; the showdown rewrite cut that 60% to roughly a third of
a now shorter run. These figures come from temporary timing counters and from timing a run with
parts of the work skipped, not from a profiler: the Superluminal command-line tool at hand only
records captures for its GUI and needs administrator rights.

### 3.4 Correctness
1. CFR core verified on Kuhn and Leduc poker, where exact equilibria are known.
2. River-only and turn-only spots checked against hand-derivable results (e.g. polarised range vs
   bluff-catchers).
3. Full flop spots cross-checked against open-source solvers (TexasSolver, b-inary
   postflop-solver) on identical inputs: EVs and frequencies must agree within exploitability.
4. Every solve reports exploitability, so a broken change is visible immediately.

Note: both reference solvers are **AGPL**. They are used for comparison and ideas only; no code
is copied, so the project keeps its licensing options open.

### 3.5 Node locking
The user fixes one player's strategy at a decision node; the solver then finds the best strategies
for everything else (the opponent's exploit and the locked player's adjustment elsewhere).

- **Granularity:** per hand. Each combo at the node is either locked to given action frequencies
  or left free, so "lock only my flush draws to always bet" is possible. Whole-range locks are
  the special case where every combo is locked.
- **Engine:** a locked node skips the regret update for its locked combos and always plays the
  fixed frequencies; its values still propagate up and down the tree. Any number of nodes can be
  locked, for either player. Locks are stored sparsely (only locked nodes cost memory).
- **Isomorphism:** where interchangeable cards are stored once below a locked node, the lock must not
  tell those suits apart, or the merged runouts would no longer be the same situation. The engine
  makes such a lock symmetric: every hand in a group of mirrored hands gets the group's average.
  Locks on whole hand classes are symmetric already. (The original idea of un-merging the
  affected runouts was dropped: it would change the tree and rule out a warm start.)
- **Re-solve:** a new job that copies the parent's state, keeps its regrets and iteration count, and
  rebuilds the average strategy from there (the parent's average belongs to another game). The
  parent is kept, so the two can be compared.
- **Exploitability with locks:** the best response for the locked player is computed with the
  locked nodes held fixed. The reported number therefore means "distance from equilibrium of the
  locked game", and the UI labels it that way.
- **Tests:** locking a node to its already-solved strategy must leave the solution unchanged;
  locking a river bluff-catcher to always fold must drive the opponent to bluff 100% there.

### 3.6 Built for the future features
These cost little now and are expensive to retrofit:
- Hand representation is generic over hole-card count (2 for NLH, 4 for PLO4). Ranges are
  "vector of weights over a combo index", not hard-coded to 1326.
- The tree and the CFR traversal take the player count as a parameter (2 today).
- Terminal evaluation sits behind an interface, so multiway showdowns and side pots can be added.
- Storage is addressed through an interface, so abstraction (bucketed hands) can be added for
  preflop and PLO.

How this turned out: the generic hands carried PLO4 into the exact solver as planned (4-card
inclusion–exclusion in `TerminalEvaluator`). Player count, side pots and bucketed storage did
**not** go into the exact solver: its 2-player layout is what makes it fast, so they live in a
separate engine (3.7) and the heads-up NLH results and speed stay exactly as they were.

### 3.7 After v1: PLO4, the Monte Carlo engine, multiway and preflop

**PLO4 in the exact solver.** `gto/omaha.h`: combo index over C(52,4) = 270,725 combos, the
reference evaluator (exactly two hole cards and three board cards) and `OmahaBoardEvaluator`
(per board, every two-card holding with every board triple is evaluated once; a hand is then the
best of its six pairs), `OmahaRange` with a small syntax (`*`, exact combos, `AAxx`, `KQJx`,
`ds`/`ss`/`r` suffixes, `top15%`, `:weight`), and `omaha_preflop_rank()`, a fixed point-count
heuristic ranking (not equity-based) used by `topN%` and for preflop buckets. `TerminalEvaluator`
handles 4-card hands with the long inclusion–exclusion (per card, pair and triple sums plus the
identical hand), dispatched once per call so the 2-card loops are untouched. `SpotConfig::variant`
and `TreeConfig::pot_limit` (bets capped at pot size) complete it. Heads-up PLO river spots with
narrowed ranges solve in about half a second (`examples/plo_river.json`, 11k hands each); turn
spots take seconds to a minute and around 1 GB (`examples/plo_turn.json`, 15.8 s, 1.07 GB, half
with `--compress`). Wide flop spots do not fit exactly and go to the Monte Carlo engine.

**Monte Carlo engine (`gto::mc`, `engine/include/gto/mc/`).** A second, independent engine:
- `GameConfig`: Hold'em or PLO4, 2–9 players, start street with the board so far, last street
  with betting (later cards are run out), stacks, blinds/antes/dead money, per-player ranges,
  per-street sizing with per-player overrides, preflop sizing (opens in BB per seat, SB open,
  limp/complete, 3-bets as multiples in and out of position, 4-bet multiplier, squeeze per caller,
  cold-call limits, raise cap), all-in threshold, pot limit, rake with cap and no-flop-no-drop.
- N-player betting tree with side pots (multi-layer pots, ties split per layer, folded chips stay
  in the layers they reached). Paths use the same labels as the exact engine; turn and river are
  one card per entry, a flop dealt inside the tree is one three-card entry. `count_tree` sizes a
  tree without building it.
- Hand abstraction per street behind an interface: preflop Hold'em uses the 169 classes
  (lossless), preflop PLO percentiles of the preflop ranking, postflop either lossless (exact
  combo, while it fits a bucket limit) or strength buckets (EHS × EHS², cached per board; PLO via
  `OmahaBoardEvaluator` with sampled estimates).
- Storage interface (`storage.h`) with dense floats as the only implementation so far.
- External-sampling MCCFR with linear discounting, lock-free shared tables on all threads, fixed
  seed and one thread deterministic. Save/load in a versioned format through the server's zstd
  streams.
- Evaluation: Monte Carlo EVs with standard errors and an **estimated** best-response gain per
  player within the abstraction: an in-sample estimate (biased upwards, deviations only where
  significant) and a holdout estimate (tends to understate). `nash_guarantee` is true only for two
  players without rake. With 3+ players the reported "exploitability" is the mean gain of one
  player deviating alone, not a distance to a unique equilibrium, and the API (`ExploitabilityKind`),
  `gto-cli` and the app say so. Toy games and small river spots can be evaluated exactly.
- Verified: side-pot payouts by hand-built cases; Kuhn poker (2 players, −1/18; 3 players reaches
  an ε-equilibrium with exact total gain ≈ 0.003 — the value fixed at −1/48 lands on the second
  seat in our numbering, not the first as the brief assumed; to check against Szafron et al. 2013);
  a narrow heads-up river spot gives the same game value as the exact solver (2.2013 vs 2.2013,
  root frequencies within 0.06); 3-way river EVs add up to the pot; heads-up 10BB push/fold
  matches the Nash chart.
- Speed on 32 threads: heads-up river 22 M iterations/s, 3-way river 11 M/s, 3-way flop 2.7 M/s
  (13.7 M info sets, 251 MB), heads-up PLO flop with 128 buckets per street 1.2 M/s, 6-max preflop
  4.9 M/s.

**Multiway postflop** runs on it: `mc::MultiwaySpot` (board, N ranges, pot, stacks, sizing,
rake, abstraction), from `gto-cli solve` (files with `"players"` or `"engine": "mc"`), the server
(`Spot.players`, engine AUTO/EXACT/MONTE_CARLO) and the app. `examples/multiway_river_3way.json`
reaches an estimated 0.28% of the pot in 10 s; `examples/multiway_flop_3way.json` is larger.

**Preflop solver** (`mc/preflop.h`): presets for heads-up, 6-max and 9-max at 100/200/300BB
(opens 2.5 early, 2.3 BTN, 3 SB; 3-bets 3x in position and 4x out of position, wider at 300BB;
4-bet 2.3–2.5x; 5-bet all-in; no cold calls of 3-bets; 9-max allows one cold caller of an open
besides the BB), a custom mode with every sizing field, scenario export (heads-up flop lines:
single-raised, 3-bet and 4-bet pots per position pair, as 1326-combo ranges with pot and stack),
and a text library format. The **main approximation**: no postflop play — when the preflop
betting ends with two or more players the board is run out (100% equity realisation). This makes
the big blind defend very wide and undervalues suited connectors. The solved library is in
`ranges/` (6-max 9.8–13.9k decisions and 1.7–2.3 M info sets, 400 s each, estimated 0.27–0.63%;
9-max 11.4k decisions, 440 s each, 0.46–1.18%). 6-max 100BB opens: UTG 14%, HJ 17%, CO 20%, BTN
26%, SB 54%. Opening frequencies moved less than half a point between half-time and the end;
single classes near indifference still flip.

## 4. Server

### 4.1 API (gRPC)
| Service | Calls |
|---|---|
| `Server` | `GetInfo` (version, cores, RAM, limits), `Ping` |
| `Trees` | `EstimateTree` (config → nodes, memory, per-player hands, engine that would solve it, meaning of its exploitability) |
| `Jobs` | `Submit`, `List`, `Get`, `Pause`, `Resume`, `Cancel`, `Watch` (stream: iteration, exploitability, ETA) |
| `Solutions` | `GetNode` (path → actions, per-hand strategy, EV, equity, locked hands for both players), `GetRunoutReport` (per card at a deal: EV, equity, next player's actions), `ListPreflopScenarios` / `GetPreflopRanges` (preflop solves: standard lines, and 169-class ranges with pot and stacks after a line) |
| `Locks` | `Resolve` (parent job, locks, settings → new job). A solution's locks never change; they are listed on its `Job` |
| `Ranges` | Not built: the range library and saved ranges live in the client instead (see section 6), so they work the same against any server |

`GetNode` is addressed by the action path from the root (e.g. `bet33 / call / Ts / check`), which
keeps the client stateless and makes deep links and "copy line" trivial.

### 4.2 Operation
- **Auth:** optional password, sent as a bearer credential with every call. Connections are not
  encrypted; remote servers on untrusted networks go behind a VPN or SSH tunnel. Local mode binds
  to loopback only with a password generated per run.
- **Resources:** configurable RAM and thread budget. One solve at a time by default, others queue.
- **Persistence:** solutions saved in a versioned binary format, zstd-compressed (level 3,
  checksummed). Before compressing, each 1 MiB chunk is regrouped by byte position within the
  4-byte values (all first bytes, then all second bytes …), which lines up signs and exponents;
  zstd alone found almost nothing in the floats. States shrink to 53% (`flop_3bet`), 74%
  (`turn_srp`) and 91% (`flop_srp_wide` after 60 iterations, 2.1 GB): regrets of a large,
  young solve are close to noise. Saving and loading that state takes about 2 and 3 s instead of
  0.7 s. Files from before compression still load. The re-solve copy held in memory (no data
  directory) is compressed the same way. The job list survives a restart.
- **Reuse:** a submit of a spot that an existing job already answers returns that job (marked
  `reused`) instead of solving again: one that is done and reached the requested target or
  iteration count, or one queued or running with settings at least as strict. Spots match when
  they make the same game: the flop in any order, ranges by their weights with combos the board
  blocks ignored, tree defaults filled in. Re-solves under locks are never handed out, and
  `force_new` always queues a new job. Suit-isomorphic boards do not match, since browsing paths
  name the actual cards.
- **Engines:** a job runs on a `SolveEngine` (`server/src/solve_engine.h`): the exact engine
  (vector CFR over every hand, heads-up postflop NLH and PLO4, exact exploitability, locks) or the
  Monte Carlo engine (multiway, preflop, heads-up spots too large to solve exactly; estimated
  exploitability, labelled by `ExploitabilityKind`). `Spot.engine` AUTO picks exact when the
  heads-up tree fits, else Monte Carlo when that fits. Monte Carlo jobs solve in quarter-second
  chunks, measure sampled EVs and best responses every few seconds, keep no locks, and browse
  with sampled EVs (no equities). Preflop jobs number seats UTG … BTN, SB, BB like the mc engine
  and export heads-up flop scenarios as 169-class ranges (`GetPreflopRanges`). PLO nodes list at
  most 2,000 hands per player by default (the ones with the most reach);
  `GetNodeRequest.max_hands` raises that to 20,000.
- **Deployment:** single executable + config file; Windows zip/service and a Linux Docker image.

## 5. Client (Flutter)

### 5.1 Screens
1. **Connect** (startup): *Solve locally* (Windows only) or *Connect to server* (host, port,
   password, optionally remembered; shows server cores/RAM once connected).
2. **Spot setup:**
   - Game format: 6-max / 9-max, stack 100 / 200 / 300BB.
   - Preflop line picker (e.g. "BTN open, BB call" or "CO open, BTN 3-bet, CO call") → fills both
     ranges, pot and effective stack from the range library.
   - Board picker (with random and "common flops" shortcuts).
   - Tree settings with presets (simple / standard / detailed) and a live size estimate.
3. **Range editor:** 13×13 matrix, paint with weights, suit-specific combos, import/export in the
   PIO / GTO+ text format, save to library.
4. **Jobs:** queue, progress, exploitability curve, pause / resume / stop.
5. **Solution browser** (the core of the app):
   - Action line as a breadcrumb bar, plus a collapsible tree view.
   - 13×13 strategy matrix, each cell split by action frequency (the familiar look from the
     existing tools). Toggle: strategy / EV / equity / equity realisation.
   - Hand detail panel: per-combo frequencies and EV.
   - Range summary: overall action frequencies, range EV and equity for both players, hand-class
     breakdown (sets, top pair, draws …).
   - Turn/river card picker with a runout report (EV and bet frequency per card).
   - **Node locking:** "Lock this node" opens the strategy matrix in edit mode. Set frequencies
     for the whole range (sliders per action), for selected hands (paint like the range editor),
     or start from the solved strategy and adjust. Locked nodes show a lock icon in the tree and
     breadcrumb; a locks panel lists and clears them. "Re-solve" submits the job, and a compare
     view shows strategy and EV differences against the parent solution.
6. **Settings:** theme, action colours, default tree presets.

### 5.2 Layout and tech
- Desktop: multi-pane (tree | matrix | details). Phone: one pane at a time with tabs, same widgets.
- State: Riverpod. Networking: `grpc` Dart package with generated stubs. Matrix and charts drawn
  with `CustomPainter` for speed.
- Windows package bundles `gto-server.exe`; the Android package does not contain the engine.

## 6. Preflop range library

Structure: `format (6-max | 9-max) × stack (100 | 200 | 300BB) × scenario` where a scenario is a
preflop line between two players (single-raised, 3-bet, 4-bet pots per position pair). Each
scenario stores both ranges plus the resulting pot and effective stack. Stored as plain text files
so users can edit and share them.

**Where the default ranges come from.** Ranges from commercial products cannot be redistributed,
so the library generates its own in the client (`app/lib/src/range/preflop_library.dart`): hands
are ranked by the Chen formula, each seat opens the top slice of that ranking, and calling,
3-betting and 4-betting ranges are cut from it by rules of thumb, with the very top of the 4-bet
ranges spelled out per stack depth. They are **rough starting points, not solver output**, and the
app says so. Known weak spots: no mixed frequencies, opening ranges do not change with stack depth,
and the big blind's calling range is too thin in strong pairs.

**Solved ranges.** The preflop solver (3.7) produced `ranges/{6max,9max}_{100,200,300}bb.txt`
(format in `ranges/README.txt`), which the app ships as a second, selectable library; a finished
preflop job on a server can also fill a spot (`ListPreflopScenarios` / `GetPreflopRanges`). The
rule-based library stays the default for now, because the solved ranges carry the 100%-equity
approximation (no postflop play). Making the solved library the default needs postflop
realisation in the preflop solve (an equity-realisation model or a coarse postflop abstraction).

Saved ranges are kept by the client in a JSON file in its support directory, not on the server.

## 7. Repository and tooling

```
K15_GTO/
  proto/            API contract (.proto)
  engine/           libsolver (C++20) + unit tests + benchmarks
  server/           gto-server
  cli/              gto-cli
  app/              Flutter client
  ranges/           preflop range library (text)
  tests/reference/  spots with known results for regression
  docker/           Linux server image
  CMakeLists.txt, vcpkg.json
```

- Build: CMake + vcpkg (gRPC, protobuf, spdlog, zstd, GoogleTest, Google Benchmark).
- Compilers: MSVC on Windows, GCC/Clang on Linux.
- CI: build and test on both platforms, Flutter analyze/test, a benchmark job that tracks solve
  speed on fixed spots so performance regressions are caught.

## 8. Milestones

Durations are rough guesses for one focused developer, not commitments.

| # | Milestone | Done when | Rough size |
|---|---|---|---|
| M0 | Skeleton | **Done.** Repo builds on Windows; proto compiles to C++ and Dart. Linux build and CI not yet run | 1 week |
| M1 | Engine core | **Done.** Cards, evaluator, ranges, tree builder, DCFR solver with exploitability; river spots solve via `gto-cli`; Kuhn poker and a river spot with a known answer pass | 3–4 weeks |
| M2 | Full postflop | **Done, except the cross-check.** Chance nodes, so turn and flop spots solve; suit isomorphism; multithreading; Leduc poker reaches its known value; check-down EVs match brute-force equity. Still open: comparing full spots against TexasSolver / postflop-solver | 4–6 weeks |
| M3 | Server | **Done.** Jobs with a queue, pause, resume, cancel and delete; progress stream; solutions kept on disk (zstd-compressed) and browsable node by node, also while solving; size estimate; access token (later an optional password; TLS was added in M7 and removed again) | 3 weeks |
| M4 | Client MVP | **Done on Windows.** Connect screen that starts the solver on this computer or connects to a server with a password; spot setup with a live size estimate; jobs list with pause, resume, cancel, delete; solution browser with the strategy matrix, breadcrumb, card picker and per-hand details. Shipping the server with the app followed in M7 | 4–5 weeks |
| M5 | Range library | **Done.** Preflop line picker for 6-max and 9-max at 100/200/300BB (single-raised, 3-bet and 4-bet pots) that fills in ranges, pot and stacks; range editor on the 13×13 grid with weights, text import (PioSOLVER and GTO+ forms) and saved ranges; tree presets; board picker. The ranges are rule-based approximations, see section 6. Not done: editing single suit combinations on the grid (they can be typed) | 2–3 weeks |
| M6 | Node locking | **Done.** Per-hand locks in the engine; a re-solve is a new job that starts from the parent's solution with the locks in force; lock dialog (whole range or one hand class), lock list, and a comparison with the parent in the client. Not done: painting different frequencies per hand in one go, and a side-by-side compare view | 3–4 weeks |
| M7 | Android + polish | **Done in part.** Equity per hand and range; EV and equity views of the grid; runout report at deals; the app returns to the connect screen when its own solver stops; the solver ships inside the Windows app; packaging script; Android build, tested on a real device; compression of saved solutions; an app icon (a spade drawn on the range grid, `tools/make_icon.py`). Not done: an Android release signing key (release APKs are signed with the debug key), an installer (zip only), building the Docker image (written, untested) | 3–4 weeks |
| M8 | Performance | **Two rounds done.** First: single-pass showdown from steps prepared per board; flat, branch-free fold evaluation; vectorisable strategy loops; AVX2 build; all first-card deals of a pass run as one parallel batch. Second: showdowns from running sums with independent per-hand reads; 16-bit storage with stochastic rounding, chosen automatically for large trees. Not done: profiler-guided tuning, the fold and strategy loops (see section 3.3) | ongoing |

The lock hook in the CFR traversal and the un-merge support in the tree builder are designed in
during M1–M2, so M6 adds the feature without reworking the engine.

**After v1**

| # | Milestone | Status |
|---|---|---|
| M9 | PLO4, multiway, preflop (3.7) | **Done, first version.** PLO4 evaluator, ranges and exact heads-up PLO solving with pot limit; the Monte Carlo engine with N-player trees, side pots, buckets, sampled evaluation and estimated exploitability; multiway postflop and Monte Carlo PLO; preflop solver with presets and the solved 6-max/9-max library; all of it in `gto-cli`, the server (engine choice, `ExploitabilityKind`, per-player node data, preflop scenario export) and the app (game and player-count choice, preflop setup, seat-wise browsing, PLO hand list, solved library as a range source). Heads-up NLH results and speed unchanged |

Still open after M9:
- Preflop: postflop equity realisation (now 100%), so that the solved library can become the
  default; a cleaner convergence measure (the estimate uses only 9–16 samples per info set);
  PLO preflop scenarios (PLO preflop solves, but ranges are exported for Hold'em only).
- Monte Carlo engine: node locking, 16-bit storage, regret-based pruning; a short all-in raise
  reopens betting for everyone (simpler than the real rule); strength-bucket caches can grow large
  for preflop games that bet on the turn and river; per-hand equities are not reported.
- Exact engine: river spots have no chance node to split across threads, so PLO river spots run
  on one thread.
- Server/app: runout reports at a flop dealt inside a Monte Carlo tree; PLO lock editor in the
  app (the server accepts PLO locks); UI for bucket counts, per-seat bet sizes and open sizes by
  position.
- Verification: compare multiway results with another solver; confirm the 3-player Kuhn values
  against the literature.
- Aggregated reports across flop subsets (unchanged).

## 9. Main risks

| Risk | Mitigation |
|---|---|
| Solve speed far behind commercial tools | O(n) showdown and isomorphism from the start; benchmark job in CI; M8 dedicated to tuning |
| 200/300BB flop trees exceed RAM | Pre-solve estimate, raise cap and all-in threshold, 16-bit storage, tuned presets per depth |
| Subtle CFR bugs give plausible but wrong strategies | Exploitability on every solve plus cross-checks against two independent solvers |
| Default preflop ranges | Self-authored baseline + import now, own preflop solver later |
| gRPC C++ build weight on Windows | vcpkg with binary caching; API layer isolated so the transport can be swapped |
