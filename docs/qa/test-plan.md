> Runner: Scripts/qa.sh fast|full. Plan IDs ↔ tests are checked strictly (a test ID not in the plan, or a
> plan ID with no test and not DEFERRED, fails the run).
> Release gate: qa.sh full green, every P0 GUARD passes, every open P0 XFAIL named in the release notes; before the release that ships PD-1 and PD-2: one `NTFYBAR_LIVE_TEST=1 swift test --filter Live` run (owner), a pre-release check, not a merge blocker.

# NtfyBar: stream delivery QA test plan
- Baseline: branch qa/trial @ 744eb2d, v1.13.0 (269 Swift Testing + 45 XCTest green). Evidence: forensics (classes S1–S5, G1–G9) of this QA run, code read of `Engine.swift` (receive, advanceCursor, reconnectAll, pathChanged), `Stream/NtfyStream.swift`, `Stream/StreamEvent.swift` (StreamURL), `Dispatch/Dispatcher.swift`, `History/HistoryStore.swift`, `Config/ConfigStore.swift`, `Tests/NtfyBarCoreTests/{Support,EngineStreamTests,DispatcherTests,PopupContentTests}.swift`.
- Amendment 1 (2026-12-12): the owner decided PD-1 and PD-2 (§4). Batch B4 adds R-07, R-08, M-03, M-04 and one plain assert in D-04.
- Amendment 2 (2026-12-27): the bell's panel, message actions, Undo, mute, topics in the panel and Settings Cancel (1.15.3 plus the unreleased changes; the intent is CHANGELOG `[Unreleased]` and the README). Batch B5 adds Q-01–Q-03, K-01–K-04, U-01, U-02, V-01, V-02, T-02 and PD-3. Code read: `RecentPanel.swift`, `MessageActions.swift`, `EffectPerformer.swift`, `Notifier.swift`, `TopicsTab.swift`, `HistoryWindow.swift`, `Dispatch/Dispatcher.swift`, `Dispatch/Effect.swift`, `History/HistoryStore.swift`, `Engine.swift`.

## 0. How to read

| Label | Meaning |
|---|---|
| GUARD | Correct today, must stay. |
| XFAIL-C | Fails today, bug confirmed by field evidence. **This plan has none: forensics confirmed no bug class** (no crash reports, no bug issues, no app error lines in the retained log). Every bug scenario below is XFAIL-S. |
| XFAIL-S | Expected to fail, suspected from the code (file:line given); the first run confirms. Passing on first run → becomes GUARD. |
| DECISION | Asserts the recommended default of an open product decision (PD-n). Where that default differs from today, the assert sits in `knownBug("<ID>", "PD-n open")` so the run stays green until the PD is decided; the fix that implements the decision removes the wrapper. |
| DEFERRED | Planned, no test yet. |

Timing words:
- **cursor**: `lastEventTime` per server: the newest ntfy message time (server clock, unix s) safely stored, held at or below a message whose insert failed until the next connect. Sent as `since=<cursor>` on every connect. ntfy's `since` is inclusive (messages with time ≥ since), the repo's own assumption (`EngineStreamTests.swift:80`); with no `since`, the server sends no cached messages.
- **catch-up**: a message whose time is older than the server's `open` event time of that connection (`StreamURL.isCatchUp`, `StreamEvent.swift:94`).
- **reconnect throttle**: calls to `Engine.reconnectAll` within 1 s of the last reconnect collapse into one trailing reconnect at the end of that second.
- `t0` = now − 1000 s (server time), as in `EngineStreamTests`: older times are purged at once by the 30-day retention.
- Test timing (all `it` scenarios): watchdog 0.05 s, backoff 0.05–0.2 s, catch-up flush debounce 0.2 s (same as `EngineStreamTests.engine`). No scenario here is `it-slow`.

## 1. Model

**Actors**
- `NtfyStream` (one per server, `@MainActor`): one long GET `/{topics}/json?since=<cursor>`; reconnects with backoff; watchdog cancels a silent connection (90 s, up to 300 s); 401/403/3xx stop the stream (sticky `isTerminal`, cleared at the next `open`); `reconnectNow` retries it at most 5 times per 10 min (`terminalRetries`).
- `Engine` (`@MainActor`): `Engine.receive` = history insert → advance cursor unless the insert failed → dedupe (only `.inserted` continues) → purge by retention → own-echo check → dispatch. `reconnectAll` (throttled), `pathChanged` (first update skipped, then reconnect on satisfied).
- `HistoryStore` (SQLite): primary key (topic_id, id) is the ONLY dedupe. `insert` → `.inserted | .duplicate | .failed` (step error → `.failed`, `HistoryStore.swift:205-209`).
- `Dispatcher`: catch-up with `processMissed` off → no effects, counted; `flushCatchUp` emits one `.summaryNotification` per topic, only for topics that notify or pop up (`Dispatcher.swift:53-56,75-80`).
- Server: simulated by `StubProtocol` (scripted per connection attempt).

**State (who writes / reads / clears)**
| State | Path | Writer | Reader | Cleared by | Redirectable |
|---|---|---|---|---|---|
| cursor (memory) | `NtfyStream.lastEventTime` | `Engine.advanceCursor` | `connectOnce` (`since=`) | `holdCursor` lowers it to a failed message's time (F-1); otherwise max only | n/a |
| cursor (disk) | `state.json` → `lastEventTime[serverId]` | `saveStateSoon` (5 s debounce), `saveState`, `stop` | Engine init | — | yes, `ConfigStore(directory:)` |
| history | `history.sqlite` table `messages` | `receive`, purge, `clearHistory` | dedupe, UI | retention purge, `clearHistory` | yes, `store.historyURL` |
| config / rules | `config.json`, `rules.json` | `update`, `updateRules`, file watcher | Engine | — | yes |
| attachments | `~/Downloads/NtfyBar` (`AttachmentFile.swift:11-13`) | app (effect performer) | — | — | **no** — scenarios here never perform attachment effects |
| command cwd | home dir (`CommandRunner.swift:70`) | app | — | — | **no** — scenarios never run commands |
| app settings | `UserDefaults.standard` (UsageData, Welcome) | app target | — | — | **no** — scenarios stay in `NtfyBarCore` |

`ConfigStore()` without a directory falls back to `NTFYBAR_CONFIG_DIR`, else the real Application Support folder: every scenario passes `ConfigStore(directory: sandbox)`; `Scripts/qa.sh` also points `NTFYBAR_CONFIG_DIR` into the sandbox as a safety net.

**Transitions that matter**
- live message → stored → cursor = max(cursor, time) → effects.
- failed insert → cursor held at or below the failed message until the next connect → refetched by that `since=`.
- reconnect → `since=<cursor>` → server replays time ≥ cursor → `.duplicate` for what history still has; anything history no longer has (cleared, purged) is `.inserted` again (suspect, D-04).
- network change / wake → `reconnectAll` → each stream reconnects at once; one stopped by 401/403/3xx tries once, at most 5 times per 10 min (PD-2); a second call inside 1 s collapses into one trailing reconnect at the end of that second (F-2, R-02).

**Invariants (what the scenarios defend)**
1. Every message the server accepted ends up in history exactly once, unless the user cleared it.
2. The cursor never passes a message that is not stored.
3. A message the user already got (or cleared) never fires effects again.
4. After the last network change, every non-terminal stream has a connection opened after that change.
5. A topic with an effect never loses a message silently. A message at most 5 min old runs as live, unless it was delivered before (at or before the cursor) or its topic was just added or re-enabled (PD-1).

**Panel, mute and Undo (amendment 2)**
| State | Where | Writer | Reader | Redirectable |
|---|---|---|---|---|
| history, `deleted` ids | `history.sqlite` | engine actions from the panel and History | panel, History, bell count (`historyChanges` tells the views to reload) | yes, `ConfigStore(directory:)` |
| `mutedUntil`, `inPanel` | `config.json` per topic | panel and History menus, Settings | Dispatcher, panel, bell count | yes |
| panel filter | `UserDefaults` `recentPanelFilter` | `RecentList` | `RecentList` | yes, `RecentList(model:defaults:)` |
| undo offer | memory (`UndoOffer`, 10 s, one at a time) | bulk mark, delete | panel and History Undo bar | n/a |
| clipboard | `NSPasteboard.general` | `EffectPerformer.copy`, `copyFile` | the user | **no** (H8) |
| notifications | `UNUserNotificationCenter` | `Notifier.post` | the user | **no** (H9); the test runner has a bundle id, so `Notifier.isAvailable` is true there |

`Engine.update` (and so `mute`) opens the streams even when `start()` was never called (`Engine.applyStreams`): app tests use a server that cannot resolve (`https://qa.invalid`).

6. Panel and History show the same stored messages with the same read state.
7. A muted topic shows no notification or popup, plays no sound and opens no browser window; its messages are stored and its commands run.
8. A message of a removed topic does not come back.

## 2. Scenario catalogue

### 2.0 Already covered (do not duplicate)
| Existing test | Guards |
|---|---|
| `EngineStreamTests.receivesLiveMessageAndNotifies` | live message → history + notify; first-ever connect has no `since` |
| `EngineStreamTests.reconnectAsksSinceLastMessageAndDedupes` | reconnect asks `since=<cursor>`, replay deduped, catch-up → one summary, cursor persisted |
| `EngineStreamTests.sinceSurvivesRestartAndCatchUpIgnoresLocalClock` | cursor from state.json; catch-up uses server time only |
| `EngineStreamTests.failedInsertDoesNotAdvanceTheCursor` | ONE failed insert alone keeps the cursor (closed DB; replay not checked) |
| `EngineStreamTests.duplicateDeliveryProducesNoSecondEffect` | same id twice → one effect |
| `EngineStreamTests.keepaliveTimeoutReconnects`, `steadyMessagesKeepTheWatchdogQuiet` | watchdog trips on silence, not on steady messages |
| `EngineStreamTests.authFailureStopsReconnecting`, `redirectIsNotFollowedAndRetriedOnlyOnReconnectAll`, `configEditRebuildsStreamAndClearsAuthFailure` | 401/403/3xx stop the stream; one retry per `reconnectAll`, at most 5 per 10 min per stream, no loop; cleared by a config edit |
| `EngineStreamTests.reconnectNowCutsABackoffSleepShort`, `backoffResetsAfterEachOpenEvent` | `reconnectAll` cuts a backoff sleep; backoff growth/reset |
| `EngineStreamTests.addingATopicReconnectsWithSince`, `replacingATopicWithTheSameNameRebuildsTheStream`, `sameTopicNameOnTwoServersStaysSeparate` | stream rebuild on config change keeps the cursor; per-server separation |
| `DispatcherTests.processMissedTreatsCatchUpAsLive`, `processMissedReplayIsFloodGuarded` | `processMissed` on → catch-up runs as live, flood-guarded |
| `PopupContentTests.exactlyOneProminentButton` | forensics G9 (sender action never the Return button, even as the only action) — **already covered; forensics missed it** |
| `PublishTests` (own echo, `watchdogLimit`), `AutoReloadTests` (invalid config kept) | loop guard, watchdog cap (forensics S4), bad JSON kept |
| `DispatcherTests.mutedTopic` | muted topic: the topic plan's alerts go, copy and command stay, alerts back after expiry, no while-away notice |
| `ConfigTests.muteAndPanel_defaultsAndRoundTrip` | `mutedUntil` (also `.distantFuture`) and `inPanel` defaults and JSON round trip |
| `HistoryStoreTests` (`hiddenTopicsAreLeftOutUnlessChosen`, `deletedStaysDeletedAndUndoBringsItBack`, bulk mark and unmark) | hidden topics in queries, delete survives a replay, restore keeps the read state |
| `RecentPanelTests` | click routing, bell menu, filter remembered, paging, open row kept, Mark All Read / a day, arrows, delete moves the cursor, bulk undo and its expiry, mute times (UTC), card menu, a topic left out of the panel |
| `SettingsWindowTests` | Cancel and Escape drop a new topic, server or rule (also while typing); an unsaved edit outlives a look at another page |

Not planned (no hermetic core test, or below the cap): G3 hotkey suspension, G4 support-card counting of output banners, G5 editor default display (app-target views/`UserDefaults.standard`); S4 watchdog limit growth (by design); S5 missing default-level reconnect/catch-up log lines (suggestion for the fixer, not a test). Manual checks: G6–G8 and a live check of the 2026-11-01 incident (VPN up/down while a clipboard push is in flight).

### D — Delivery and cursor (history, `since`)

#### D-01 | P0 | it | GUARD | A message whose insert failed once is fetched again and stored on the next connection
- Given: state.json cursor = t0−10 for the server; a SQLite trigger makes the insert of id `qa-a` fail (H4); the server sends `open(t0)`, `qa-a` (t0+1), then ends the connection.
- When: the stream reconnects; before the server answers, the test drops the trigger; the server (honouring `since`, H3) replays `qa-a`, then a live sentinel `qa-z` (t0+30).
- Then: request 2 has `since` ≤ t0+1; after `qa-z` is stored, `qa-a` is in history exactly once (`history.count()` == 2).
- HARNESS checks (outside any knownBug): with the trigger in place, `engine.history.insert(<message qa-a>)` returns `.failed` (`XCTFail("HARNESS: trigger did not fail the insert")` otherwise).
- Evidence: the comment in `Engine.receive` (cursor moves only after a stored message); existing test covers the cursor only, never the replay. Proves H3 + H4 and that a `@MainActor` QACase subclass compiles in Swift 6 mode.

#### D-02 | P0 | it | GUARD | A failed message is refetched even when a later one stores fine (the cursor does not jump past it)
- Given: cursor = t0−10; trigger fails id `qa-a` only; server sends `open(t0)`, `qa-a` (t0+1, fails), `qa-b` (t0+5, stores), then ends.
- When: the stream reconnects; the test drops the trigger before the server answers; the server replays everything with time ≥ `since`, then the live sentinel `qa-z` (t0+30).
- Then: request 2 has `since` ≤ t0+1; once `qa-z` is stored, `qa-a` is in history; `qa-b` produced exactly one notify.
- Was: `advanceCursor(t0+5)` after `qa-b` (`Engine.advanceCursor`, `NtfyStream.advanceCursor` takes the max) → `since=t0+5` → the server never resent `qa-a`: lost for good, no error beyond one log line. Fixed in F-1 (cursor hold).
- HARNESS (outside knownBug): once request 2 arrives, `qa-a` is absent from history and `qa-b` is present (else the trigger did not bite and the test would read as "fixed").
- Evidence: lead suspicion, confirmed by code read (before F-1, `receive` returned on `.failed` without recording it). A and B are in different seconds on purpose (inclusive `since` would hide the bug). The `since` and `qa-a stored` asserts are plain (knownBug removed in F-1).

#### D-03 | P2 | it | GUARD | With no cursor yet, a failed insert is refetched (the next connect asks a `since`)
- Given: empty state.json (first-ever connect, or a lost/reset state file); trigger fails id `qa-a`; server sends `open(t0)`, `qa-a` (t0+1), ends.
- When: reconnect; trigger dropped before the server answers; server honours `since` (no `since` → no cached messages), then sends the live sentinel `qa-z`.
- Then: request 2 carries `since` ≤ t0+1; after `qa-z`, `qa-a` is in history.
- HARNESS (outside knownBug): once request 2 arrives, `qa-a` is absent from history.
- Was: cursor stayed nil → `StreamURL.make(since: nil)` (`StreamURL.make`) → no `since` → `qa-a` never came back. Fixed in F-1 (cursor hold).
- Evidence: `Engine.receive` (before F-1: no record of the failed time), `NtfyStream.lastEventTime` ("nil = first-ever connect"). Same fix area as D-02.

#### D-05 | P1 | it | GUARD | The cursor hold ends after the refetch: the next connect asks since = the last stored message
- Given: D-02 shape (cursor t0−10, `qa-a` fails, `qa-b` stores); the server heals, replays, sends `qa-z` (t0+30), ends; request 3 is answered with `open(t0+40)`.
- When: the stream reconnects twice.
- Then: request 3 has `since` == t0+30; after `saveState()` the saved cursor == t0+30.
- Evidence: catches a hold that is never cleared (endless replays); covers `cursorHeld = false` in `connectOnce`.

#### D-06 | P0 | it | GUARD | The saved cursor never passes a message whose insert failed
- Given: D-02 shape; `qa-b` (t0+5) stored after `qa-a` (t0+1) failed.
- When: `saveState()` is called before the trigger is dropped.
- Then: saved cursor == t0−10 (not t0+5).
- Evidence: covers the `Engine.advanceCursor` change (persist the stream's cursor, not the message time).

#### D-07 | P2 | it | GUARD | A config edit that rebuilds the stream keeps the held cursor (no cursor yet, failed insert)
- Given: no cursor; `qa-a` fails; connection 0 stays open (no `.end`), nothing stores.
- When: the test adds a second topic (`applyStreams` rebuilds the stream).
- Then: request 2 is for the rebuilt stream (path has the second topic) and carries `since` ≤ t0+1.
- Evidence: covers `applyStreams` reading `streams[serverId]?.lastEventTime`; fails with that hunk reverted.

#### D-04 | P2 | it | XFAIL-S | A message the user cleared from History comes back (and counts as missed) on the next reconnect
- Given: default topic (notifies); attempt 0 = `open(t0)`, `qa-m` (t0), then an `.until` gate; the test waits for `qa-m`'s notify, calls `clearHistory(topicId: nil)`, releases the gate, and the connection ends.
- When: the stream reconnects with `since=t0`; attempt 1 = `open(t0+20)`, `qa-m` (t0, replayed: time ≥ since), live sentinel `qa-z` (t0+20).
- HARNESS (outside knownBug): `history.count() == 0` right after the clear.
- Then: after `qa-z` is stored and the catch-up flush (0.3 s) passes: `qa-m` is not in history and no `.summaryNotification` was emitted.
- Then (amendment 1, B4), OUTSIDE the knownBug: `XCTAssertEqual(log.notified.filter { $0 == "qa-m" }.count, 1)`. The replayed `qa-m` sits on `since` (time == cursor), so it must never run live again. Passes today and after F-4 (the live window applies only to messages strictly newer than the connection's `since`); red only under a window without the since rule.
- Today: dedupe lives only in history (`HistoryStore.swift:13-15`), so the cleared `qa-m` inserts as new → back in History plus a false "1 message while away" notice. It never runs live again: a message at or before the reconnect's `since` is always catch-up (F-4); with `processMissed` on it would re-run copy/command. The same path re-delivers a message removed by the retention purge when several share the cursor's second.
- Evidence: `Engine.receive` (insert, then `isCatchUp`), `Dispatcher.swift:53-56`. knownBug wraps the two Then asserts; `qa-m`'s first notify stays outside.

### R — Reconnect on network change and wake

#### R-01 | P1 | it | GUARD | A burst of network-change/wake calls never causes a reconnect storm
- Given: one server, connection stays open (stub never ends it), stream `.connected`, 1 request so far.
- When: `reconnectAll()` is called 5 times, the injected `QAClock` (H3) advanced 0.1 s before each call (all inside 1 s of engine time, whatever the machine load).
- Then: 2.5 s (real) later the server has seen at least 2 and at most 3 requests (one burst → at most one immediate and one trailing reconnect).
- Evidence: the throttle in `Engine.reconnectAll` exists to collapse wake + path-change bursts; this bounds any R-02 fix. Proves `QAClock` and the open-connection stub pattern used by R-02/R-03. HARNESS: request 1 arrived and the stream is `.connected` before the first call.

#### R-02 | P1 | it | GUARD | A second network change within 1 s still reconnects (trailing), so the stream does not stay on the connection opened before it
- Given: engine on the injected `QAClock`; one server, connections stay open, `.connected`, 1 request.
- When: `reconnectAll()`; once request 2 arrives (HARNESS: it must, else `XCTFail("HARNESS: first reconnect missing")`), the clock advances 0.1 s and `reconnectAll()` runs again (e.g. VPN interface up right after Wi-Fi). Engine time, not wall time, decides the throttle, so a slow machine cannot turn the test green.
- Then: within 3 s a third request arrives (a connection opened after the last change), and a second burst after it (clock +0.1 s, `reconnectAll()`) gets its own trailing reconnect: a 4th request within 3 s.
- Was: fixed by F-2 (trailing reconnect). Before the fix the second call returned at the throttle guard and was never replayed; only the watchdog (90–300 s, and only if that route goes silent) moves the stream. Matches the shape of the 2026-11-01 incident (new task on the wrong interface), not proven to be its cause (forensics S3).
- Evidence: correctness, not a product choice: the throttle's purpose is to collapse a burst, and "coalesce to a trailing reconnect" keeps that while honouring the last change (R-01 bounds it). Was knownBug; now a plain assert.

#### R-05 | P1 | it | GUARD | A single network change or wake reconnects exactly once (no trailing reconnect)
- Given: engine on `QAClock`; one server, connection stays open, `.connected`, 1 request.
- When: `reconnectAll()` is called once; 1.5 s (real) pass.
- Then: the server has seen exactly 2 requests.
- Evidence: negative test for the "not throttled, no trailing" branch of F-2; R-03 waits only 300 ms and R-01 allows 3, so an always-trailing fix would pass both.

#### R-06 | P1 | it | GUARD | A direct reconnect after the 1 s window cancels a pending trailing reconnect
- Given: as R-05; `reconnectAll()` called and request 2 arrived (HARNESS).
- When: clock +0.1 s and `reconnectAll()` (throttled, schedules the trailing one); clock +1.5 s and `reconnectAll()` (direct, request 3) with no wait between; 1.5 s (real) pass.
- Then: exactly 3 requests (4 if the direct call leaves the trailing task alive).
- Evidence: covers `trailingReconnect?.cancel()` in `reconnectStreams`.

#### R-03 | P1 | it | GUARD | Path monitor: the first update is ignored, a later satisfied one reconnects, an unsatisfied one does not
- Given: real clock (only one call can reach `reconnectAll`, and `lastReconnectAll` starts at `distantPast`, so the throttle cannot interfere); connections stay open; 1 request; `pathChanged` callable (H5).
- When: `pathChanged(satisfied: true)` (first update) → `pathChanged(satisfied: false)` → `pathChanged(satisfied: true)`.
- Then: exactly 2 requests in total, checked once request 2 arrives and again 300 ms later (a reconnect on the first or the unsatisfied update would make 3).
- Evidence: `Engine.pathChanged`, untested (forensics S3).

#### R-04 | P1 | it | GUARD | A transient 401 recovers on the next wake or network change (PD-2)
- Given: attempt 0 answers 401; later attempts answer 200 + `open`.
- When: state is `.authFailed(401)`, then `reconnectAll()` is called once.
- Then: request 2 arrives and the stream reaches `.connected`; no further requests without a new event (no retry loop).
- Was: terminal; `reconnectNow` returned early, so only a config edit or relaunch recovered (forensics S2); wrapped in `knownBug`. F-5 (PD-2 = B) lets a stopped stream retry on a wake or network change and edits the "no retries, not even on wake/network change" asserts in `EngineStreamTests.authFailureStopsReconnecting` and `redirectIsNotFollowedAndRetriedOnlyOnReconnectAll` (renamed).

#### R-07 | P1 | it | GUARD | A stream stopped by 401 retries at most 5 times per 10 minutes on wake or network change (PD-2 retry budget)
- Status when built: XFAIL-S, asserts in `knownBug`; F-5 removed the wrapper.
- Given: engine on `QAClock` (H3); the server answers every attempt with 401; request 1 arrived and the stream is `.authFailed(401)` (HARNESS).
- When: six times: clock +2 s, then `reconnectAll()` (each call more than 1 s after the last: a direct reconnect, never a trailing one). After each call, a bounded wait (about 0.5 s; no HARNESS assert, today nothing arrives) until requests == calls so far + 1 AND the state is `.authFailed(401)` again. Waiting for `.authFailed` alone is not enough: right after the call the state is still the old `.authFailed`, and a next call that meets `.connecting` bypasses the budget. Record per call whether a new request arrived.
- Then: sent == `[true, true, true, true, true, false]`; 0.5 s (real) after call 6, requests == 6 (1 initial + 5 retries; a fix without a budget gives 7). Then clock +600 s (safe despite H3's small-step rule: a 401 stream has no open connection, so no watchdog runs) and one more `reconnectAll()`: request 7 arrives (the budget is 5 per 10 min, not 5 for ever). The final state stays `.authFailed(401)`.
- Was: `NtfyStream.reconnectNow` returned early on a terminal stream: 1 request in total. F-5 lets it retry within `RateLimiter(limit: 5, window: 600)`.
- Evidence: PD-2 decision (retry budget, `terminalRetries = RateLimiter(limit: 5, window: 600)` per stream): ntfy's per-IP auth-failure limit answers 429 to every client behind that address once used up, so one retry per network flap could cut off the user's other devices. No harness task: the stream's `now` is the engine's injected clock (`Engine.swift:500`), and `RateLimiter.allow(_:at:)` (`Publish/Publisher.swift:28-43`) takes that time; F-5 adds the limiter.

#### R-07b | P1 | it | GUARD | A wake or network change during a slow 401 retry still uses the retry budget
- Given: engine on `QAClock`; every request answers `[.delay(0.5), .status(401), .end]`; request 1 arrived and the stream is `.authFailed(401)` (HARNESS).
- When: six times: clock +2 s, `reconnectAll()`. After calls 1-5 wait only until the request count rises to k+1 (the retry is in flight and the state is `.connecting`, 0.5 s before its 401); never wait for `.authFailed`, which is still the old state right after the call.
- Then: after call 6 and 0.3 s (real), requests == 6 (1 initial + 5 budgeted retries); the stream then ends in `.authFailed(401)`.
- Evidence: negative test of the sticky `isTerminal` flag (set when the server stops the stream, cleared at the next `open`). With a computed `isTerminal` (true only in `.authFailed`/`.redirected`), call 2 meets `.connecting`, skips the budget and every later call goes through: 7 requests. Same for a retry that dies on a 5xx, a transport error or ntfy's own 429.

#### R-08 | P2 | it | GUARD | The retry budget never limits a healthy stream: every wake or network change reconnects it
- Status when built: GUARD (true today).
- Given: engine on `QAClock`; every attempt answers 200 + `open` and stays open; request 1 arrived and the stream is `.connected` (HARNESS).
- When: seven times: clock +2 s, `reconnectAll()`, then wait until request k+1 arrives and the state is `.connected`.
- Then: 8 requests in total, still 8 after 0.5 s (real).
- Evidence: the PD-2 budget applies only to a stopped stream (`if isTerminal && !terminalRetries.allow(…)` in `NtfyStream.reconnectNow`). A budget on every reconnect would leave a healthy stream on a dead connection after the 5th network change in 10 min, until the watchdog trips (90–300 s). R-01, R-02, R-05 and R-06 never call more than 5 times, so they would not catch it.

### M — Messages missed during a reconnect gap (catch-up, `processMissed` off)

#### R-09 | P1 | it | GUARD | A stream that recovered from a 401 is a normal stream again: later wakes and network changes are not budgeted
- Given: engine on `QAClock`; attempt 0 answers 401, every later attempt 200 + `open` and stays open; `.authFailed(401)` reached (HARNESS).
- When: clock +2 s, `reconnectAll()` -> request 2 and `.connected` (HARNESS). Then seven times: clock +2 s, `reconnectAll()`, wait for request k+2 and `.connected`.
- Then: every one of the seven sends a request; 9 requests in total.
- Evidence: negative test of the clear at `open` (`isTerminal = false` in `NtfyStream.read`). Without it the recovered stream still counts as stopped: reconnects 5-7 send nothing and the total is 6, so a healthy stream waits for the watchdog again. R-07/R-07b/R-08 never recover first.

#### M-01 | P0 | it | GUARD | A topic whose only effect is the clipboard still tells the user about messages it missed (PD-1)
- Given: topic with `alerts` keys "1"…"5" all set explicitly to `AlertBand(show: .nothing)` (a missing key defaults to a notification), `copyToClipboard = true`, `processMissed = false`; cursor t0 in state.json.
- When: the server sends `open(t0+700)`, then `qa-m` (t0+100, i.e. 600 s before `open`: outside the 300 s window).
- Then: after the 0.2 s catch-up flush: exactly one `.summaryNotification(topicId:, label:, count: 1)` for the topic; no `.copy` effect for `qa-m` (outside knownBug: holds today and after); `qa-m` is in history.
- Was: `flushCatchUp` dropped topics that neither notify nor pop up (`Dispatcher.swift:79`) → no effect at all; the message was only in History (forensics S1). F-4 widens the notice to copy, download and a non-blank command (`actsOnMessages`).

#### M-02 | P1 | it | GUARD | A message at most 5 min (300 s) older than a reconnect is handled as live; one 301 s older is not (PD-1 grace window)
- Given: same clipboard-only topic, cursor t0.
- When: the server sends `open(t0+400)`, then `qa-o` (t0+99: 301 s before `open`), then `qa-g` (t0+100: exactly 300 s). Both are newer than `since` = t0.
- Then: exactly one `.copy("<qa-g body>")` effect; `log.summaries == [1]` (only `qa-o`); `qa-g` stored with `isCatchUp == false`, `qa-o` with `true`.
- Was: every message older than `open` was catch-up (`StreamEvent.swift:94-96`) → no effects → the push the sender saw accepted (HTTP 200) was never copied: the incident symptom for single messages (forensics S1). F-4 adds the 300 s window (`liveGraceSec`); the 300/301 pair pins both edges.

#### M-03 | P1 | it | GUARD | A topic with no effect at all stays silent about messages it missed (no "while away" notice)
- Status when built: GUARD (true today; the negative of M-01 once F-4 widens the notice rule).
- Given: topic with `alerts` "1"…"5" all `AlertBand(show: .nothing)`, `copyToClipboard` false, `downloadAttachments` false, `command = CommandSettings(command: "   ")` (whitespace only), `processMissed` false; cursor t0.
- When: the server sends `open(t0+700)`, then `qa-s` (t0+100: 600 s before `open`, catch-up under any PD-1 window).
- Then: `qa-s` is in history (HARNESS); 0.7 s later `log.summaries` is empty and `log.all` is empty.
- Evidence: `Dispatcher.flushCatchUp` (`Dispatcher.swift:79`) keeps notify/popup topics only; F-4 widens it to copy, download and a non-blank command, with the same trim check as `plan()` (`Dispatcher.swift:107`). A widened rule that forgets the trim, or counts every topic, turns this red.

#### M-04 | P1 | it | GUARD | A newly added topic gets its cached messages as missed (notice only) on its first connection; from the next connection on, the 5-minute live window applies (PD-1)
- Status when built: XFAIL-S, half (b) in `knownBug`; F-4 removed the wrapper.
- Given: cursor t0 (state.json); topic A (default); attempt 0 = `open(t0+50)`, stays open, no messages; `.connected` (HARNESS). Topic B, added later: default alerts (notifies), `copyToClipboard = true`, `processMissed` false. Do not reuse the clipboard-only topic: it gets no summary today, so (a) would be red.
- When (a): `engine.update` adds topic B (`applyStreams` rebuilds the stream: request 2 has B in its path and `since=t0`, HARNESS). Attempt 1 = `open(t0+100)`, `qa-b1` on B (t0+90: 10 s before `open`, strictly newer than `since`), then an `.until` gate, then `.end`.
- Then (a), plain asserts, before the gate is released: `qa-b1` stored; 0.7 s later `log.notified` has no `qa-b1`, `log.copies` is empty, `log.summaries == [1]`.
- When (b): the test releases the gate (attempt 1 ends after its `open`); the stream reconnects with `since=t0+90`; attempt 2 = `open(t0+200)`, the replay of `qa-b1` (time ≥ since, deduped), then `qa-b2` on B (t0+190: 10 s before `open`, strictly newer than `since`); stays open.
- Then (b): after `qa-b2` is stored (HARNESS) and 0.7 s: `qa-b2` notified exactly once and `log.copies == ["qa-b2 body"]`.
- Was: every message older than `open` was catch-up (`StreamEvent.swift:94-96`): (a) held; (b) was counted in a second summary. F-4: `liveWindow` flag on a stream rebuilt by a config edit, cleared once a connection that got `open` has ended.
- Evidence: PD-1 decision (a new or re-enabled topic gets catch-up only; the flag is cleared once a connection that got `open` has ended). (a) guards the flag: without it F-4's window runs `qa-b1` live (10 s < 300 s, and `qa-b1` > `since`, so the since rule does not mask it). (b) catches a flag that is never cleared: every edited topic would lose the live window until relaunch. A re-enabled topic takes the same `applyStreams` path: not tested separately. A stream built by `start()` keeps the window on its first connection: M-02 covers that. Accepted edge: a first rebuilt connection cut right after `open` but before the new topic's backlog fully arrived lets the rest of that backlog run live on the next connection.

### T — Topics and rules

#### T-01 | P1 | unit | GUARD | Removing a topic switches off a rule limited to only that topic instead of widening it to every topic
- Given: rules r1 `topicIds [X]`, r2 `[X, Y]`, r3 `[]` (any topic), r4 `[Y]`, all enabled.
- When: topic X is removed through the extracted core function (H6).
- Then: r1 enabled = false (topicIds empty); r2 enabled, topicIds [Y]; r3 and r4 unchanged.
- Evidence: forensics G1 (fixed in 1.4.0, no test); logic lives in the SwiftUI view (`TopicsTab.swift:48-58`); an empty `topicIds` means "any topic" (`RuleEngine.swift:29`), so a regression silently widens the rule.

### P — Popups (app target)

#### P-01 | P1 | it | DEFERRED | The last popup item leaving closes the panel without emptying the feed (no crash on `lead`)
- Evidence: forensics G2 (fixed in 1.12.0, no test). `lead = items[items.count - 1]` (`PopupPanel.swift:72`) traps on an empty feed; guard at `PopupPanel.swift:260`. Lives in the app target's static `active` panels (real `NSPanel`s): no hermetic core test. Deferred until the drop decision is moved into a pure function; manual check meanwhile (dismiss the only popup, then the last row of a block).

### Q — Muted topics

What a muted topic may and may not do, and when the mute ends.

#### Q-01 | P0 | it | GUARD | A muted topic's command output posts no notification
- Status when built: XFAIL-S.
- Given: a topic muted until turned back on; a rule with Run command (`printf qa-output`, Copy what it prints, notification title `qa {output}`); private pasteboard (H8), notification sink (H9).
- When: a message of the topic goes through `engine.dispatcher.handle` and the effects through `EffectPerformer.perform`; the test waits until the private pasteboard holds `qa-output`.
- HARNESS (outside knownBug): the same flow on an unmuted topic posts exactly one notification titled `qa qa-output`; in the muted flow the command ran (the pasteboard is filled).
- Then: the muted flow posted no notification (sink empty); the output is still copied.
- Was: the output notification was posted for a muted topic; `EffectPerformer` now checks the mute when the command's result arrives.
- Evidence: `Dispatcher.swift:70`, `Effect.swift:37`, `EffectPerformer.swift:56-60`; CHANGELOG `[Unreleased]`: "no notifications, popups or sounds from it ... its commands still run". The "Command failed" alert is PD-3 and is not asserted.
- Discriminates: muted with a command that has an output notification (a fix that drops the whole command effect loses the copy; a check at dispatch only still posts).

#### Q-02 | P0 | it | GUARD | A muted topic is quiet for the plan and for rules, while its messages are still stored, copied and handed to the command
- Status when built: GUARD.
- Given: a stubbed server (`makeQAEngine`); topic muted until turned back on, `copyToClipboard`, a command; rules adding a popup, a sound (`builtin.playSound`) and Open click URL (`builtin.openClick`).
- When: the server sends 8 live messages with a click URL in one burst.
- Then: 8 messages in history, all unread; 8 copy and 8 command effects; no notify, popup, summary popup, flood notice, sound or open-URL effect.
- And: after `engine.mute(topic, until: nil)` the next live message produces a notify.
- Evidence: `Dispatcher.swift:56-72` (rules add effects, the flood guard adds notices, the mute filter comes last).
- Discriminates: rule-added sound and URL (a mute that filters only the topic plan lets them through); a burst of 8 (a flood notice added after the mute filter would show).

#### Q-03 | P1 | unit | GUARD | Until Tomorrow means 8:00 local on the next calendar day, the words say which day, and a mute survives a relaunch
- Status when built: GUARD.
- Given: a Gregorian calendar in `Europe/Berlin`; two topics in a sandbox config.
- When: `MuteTime.tomorrow.until` is asked at 2026-03-28 23:59, 2026-03-29 00:01 and 2026-10-24 23:59 local; `MuteTime.words` at 23:30 (current calendar) for now+20 min and now+1 h; one topic is muted `.distantFuture` and one until a whole second tomorrow, then a second `Engine` opens the same directory.
- Then: 2026-03-29 06:00Z, 2026-03-30 06:00Z and 2026-10-25 07:00Z.
- And: now+20 min has no weekday, now+1 h names tomorrow's weekday; after the relaunch both topics are muted, the dates are equal and the first still reads "until you turn it back on".
- Evidence: `MessageActions.swift:58-88`. Today `MuteTime.tomorrow` at 00:01 is 32 h ahead (next calendar day, not the coming morning); this records it.
- Discriminates: the two DST days (midnight plus 8 h gives 9:00 or 7:00); 23:59 against 00:01 (a "next 8:00" rule gives the same day); now+1 h across midnight (a "within 24 h" rule omits the weekday).

### K — Panel keys and closing

The keys the panel answers to, and closing it.

#### K-01 | P0 | it | GUARD | The real Backspace and forward Delete keys delete the selected message
- Status when built: XFAIL-S.
- Given: the panel hosted off screen (H10) with 4 old messages; the cursor on one of them.
- When: real `keyDown` events are sent, each on a fresh selected message: Backspace (keyCode 51, `\u{7F}`), forward Delete (keyCode 117, `\u{F728}`, function flag), Backspace with Caps Lock on.
- HARNESS (outside knownBug): first `r` (keyCode 15) toggles the selected message's read state, so key events reach the list.
- Then: each key removes exactly the selected message from the history and offers Undo.
- Was: none of the three keys deleted; the panel now listens for U+007F too and ignores a press only for Command, Control, Option or Shift.
- Evidence: `RecentPanel.swift:359-360`; README: "Delete deletes it". The first run decides which of the three keys fail.
- First run (B5): all three fail. Controls: `r` works, and so do U+0008 and a forward Delete without the function flag, which no hardware key sends.
- Discriminates: the characters and flags a hardware keyboard sends (calling `list.delete` or sending U+0008 would pass with a dead key).

#### K-02 | P0 | it | GUARD | Arrows, Space, Return, C and R work from the keyboard
- Status when built: GUARD.
- Given: the panel hosted off screen (H10), 3 old unread messages without links; private pasteboard (H8).
- When: real `keyDown` events: down, down, up; Space, Space; Return; `c`; `r`, `r`; Caps Lock + `R`; Command+Backspace.
- Then: the cursor is on the first, second, then first card; Space opens (and reads) it and closes it again; Return opens it (no link); `c` puts its body on the private pasteboard; `r` makes it unread, then read; Caps Lock + `R` makes it unread and deletes nothing; Command+Backspace deletes nothing.
- Evidence: `RecentPanel.swift:342-367`. No message carries a link, so Return never reaches the browser.
- Discriminates: down, down, up (a handler that only moves down ends on card 3); Return on a message without a link (a handler for links only leaves it closed); Caps Lock + `R` (a key added to the handler but not to the switch falls into delete); Command+Backspace (a handler that ignores no modifier).

#### K-03 | P1 | it | GUARD | Marking read under the Unread filter moves the cursor to the next card, not back to the top
- Status when built: XFAIL-S.
- Given: the panel hosted off screen (H10), Unread filter, 4 unread messages; the cursor on the second card.
- When: `r` is pressed; then, in a second run, `r` with the cursor on the last card.
- HARNESS (outside knownBug): the pressed message is read and no longer listed.
- Then: the cursor is on the card that was below it (for the last card: the one above).
- Was: the cursor was cleared, so the next arrow jumped to the top; `reload()` now moves it to the next listed card, or the one above, for R and Delete alike.
- Evidence: `RecentList.reload`, `RecentPanel.swift` `onKeyPress` (`r`).
- Discriminates: cursor on the second of 4 cards (a jump to the top or nil differs from the next card).

#### K-04 | P0 | manual | DEFERRED | A click outside the panel, or Escape, closes it
- Status when built: GUARD. Manual, so the header stays DEFERRED (the runner wants a test for any other status).
- Given: the built app, run by the owner; the panel open from the bell. No headless form: it needs a shown popover and real clicks.
- When: click the desktop; reopen and click another app's window; reopen and click another menu-bar item; reopen and press Escape without clicking inside.
- Then: the panel closes each time.
- Evidence: `StatusItem.watchForClose` (`StatusItem.swift`), popover behaviour `.transient`.

### U — Undo

What the ten-second Undo takes back.

#### U-01 | P1 | it | XFAIL-S | Undo never brings back a message of a topic that was removed meanwhile
- Status when built: XFAIL-S.
- Given: one unread message in each of two topics; the first is deleted (Undo offered).
- When: within 10 s the topic is removed as Settings does it (`engine.update` removes it, `engine.clearHistory(topicId:)`), then `undo.undo()`.
- Then: the history has no message of the removed topic and it is not counted on the bell.
- And (outside knownBug): deleting the other topic's message and undoing it still brings it back.
- Today: `Engine.restore` inserts without checking that the topic exists; nothing purges a removed topic's rows, so it stays on the bell.
- Evidence: `Engine.swift:392-395`, `HistoryStore.swift:126-129`, `TopicsTab.removeSelected`. History > Clear within the 10 s is not asserted.
- Discriminates: a removed topic against a kept one (a fix that just disables Undo fails the second half).

#### U-02 | P0 | it | GUARD | Undo takes back exactly the last action, once, and only while it is offered
- Status when built: GUARD.
- Given: topic A with 3 unread and 1 read message, topic B with 1 unread.
- When: Mark Read on the filter "topic A"; a new message arrives in A; Undo. Then Mark Read on A again, delete B's message, Undo, Undo. Then with `undo.seconds` = 0.05: delete a message, wait for the offer to go, Undo.
- Then: after the first Undo the 3 are unread again, the previously read one stays read, the new one stays unread, B is untouched.
- And: the second round's Undo brings back only B's message (A stays read); the next Undo does nothing; after expiry the message stays deleted.
- Evidence: `MessageActions.swift:8-47`, `HistoryStore.markRead(matching:)` returns the rows it changed.
- Discriminates: a previously read message in A (an Undo that re-runs the filter makes it unread); two actions in a row (a stack of undos restores both).

### V — Panel and History

The panel and the History window show one history.

#### V-01 | P0 | it | GUARD | What is deleted, marked or undone in History shows in the panel, and the other way round
- Status when built: GUARD.
- Given: the panel hosted off screen (H10) with 3 unread messages; History's card menu built by `MessageMenu.make(..., inPanel: false)`.
- When: History's menu runs Delete from History, then Undo, then Mark Read; then the panel's `list.delete`; the run loop turns after each step, with no `reload()` call from the test.
- Then: after every step the panel's ids and read flags equal those of `engine.history.recent(limit: 200)` (History's query), `historyChanges` went up, and the bell count equals the unread cards.
- Evidence: CHANGELOG `[Unreleased]`: "in the panel and in History"; `RecentPanel.swift:191`, `HistoryWindow.swift` (`onChange(of: engine.historyChanges)`).
- Discriminates: no manual reload (an action that changes the store without `historyChanges` leaves the panel stale).

#### V-02 | P0 | unit | GUARD | A topic left out of the panel still alerts and stays in History
- Status when built: GUARD.
- Given: two topics with the default plan, one with `inPanel = false`; one message stored in each.
- When: each goes through `engine.dispatcher.handle`; History's query, the panel list and both unread counts are read.
- Then: both give the same kinds of effects (a notify); History lists both as unread; the panel lists only the other one and `panelUnread` counts 1 of `unreadCount` 2.
- Evidence: CHANGELOG `[Unreleased]`: "its popups and its messages in History stay"; `Engine.hiddenInPanel`.
- Discriminates: the same plan on a left-out and a listed topic (treating `inPanel` like mute, or hiding it from History, differs).

#### T-02 | P2 | it | GUARD | Saving a topic in Settings keeps a mute and a panel choice made while the editor was open
- Status when built: GUARD.
- Given: the Topics page off screen (the `SettingsWindowTests` key-window way) with the editor of one topic open.
- When: the topic is muted `.distantFuture` and set `inPanel = false` elsewhere; the draft label is changed; Return (the Save button's default action) is sent to the window.
- HARNESS (outside knownBug): the stored label is the new one, so Save ran. If Return cannot press Save off screen, the scenario stays DEFERRED.
- Then: the stored topic is still muted and still left out of the panel.
- Evidence: `TopicsTab.swift:429-435`.
- Discriminates: changes made after the editor took its draft (a save that writes the draft whole undoes both).

## 3. Harness (smallest first)

| # | Piece | Where | Notes |
|---|---|---|---|
| H1 | `QACase.swift` | `Tests/NtfyBarCoreTests/QACase.swift` | Copied from the plugin template. Scenario classes: `final class <Area>QATests: QACase`, test methods `@MainActor func test_D01_…() async throws` (`@MainActor` on the class works in Swift 6 mode). `knownBug` takes a synchronous closure: `await eventually {…}` runs outside it, its Bool is asserted inside. |
| H2 | `Scripts/qa.sh` CONFIG | `Scripts/qa.sh` | Already done: scrubs `NTFYBAR_*`, `RENDER_*`, `LIVE_DEMO`; `NTFYBAR_CONFIG_DIR="$QA_SANDBOX/cfg"` safety net. `LiveTests` stay off (gated on the scrubbed `NTFYBAR_LIVE_TEST`). |
| H3 | `QASupport.swift` (test file, no app change) | `Tests/NtfyBarCoreTests/QASupport.swift` | (a) `makeQAEngine(dir:host:topic:topicId:cursor:now:configure:)` = the `EngineStreamTests.engine` pattern as a free `@MainActor` function: `ConfigStore(directory: dir)` (always the test's `sandbox`), optional `state.json` cursor seeded via `store.saveState`, fast timing (watchdog 0.05, backoff 0.05/0.2, catch-up 0.2), returns the engine plus an `EffectLog` class collecting `onEffects` (`notified` ids, `copies`, `summaries`). (b) `since(_ request:) -> Int64?` parsed from the URL query. (c) `replay(_ request:, _ messages: [(id, time)])` → the `.line`s with time ≥ since, none when there is no `since` (the ntfy contract the scenarios rely on). (d) `QAClock` (`@unchecked Sendable`, lock-protected `Date`, `advance(by:)`) passed as `now:`; keep every step far below the keepalive timeout or the watchdog trips. Use `uniqueHost()` per test; `Flag` (in `NtfyBarCore`, `@testable`) for `.until` gates; index request arrays with `[safe:]`. |
| H4 | `HistoryFault` (test file) | `QASupport.swift` | Opens `store.historyURL` with its own `sqlite3` connection (`import SQLite3`) AFTER the engine exists; `failInserts(id:)` runs `CREATE TRIGGER qa_fail BEFORE INSERT ON messages WHEN NEW.id = '<id>' BEGIN SELECT RAISE(ABORT, 'qa'); END`; `heal()` runs `DROP TRIGGER qa_fail`; close the connection after each call, before releasing any `.until` gate (no lock contention can fake a `.failed`). Verified on a scratch DB: `INSERT OR IGNORE` still errors on `RAISE(ABORT)`, and `HistoryStore.each` reports a step error as `.failed` (`HistoryStore.swift:205-209`). D-01 asserts it once with a `HARNESS:` message. |
| H5 | `pathChanged` reachable from tests | `Engine.pathChanged` | One-word app change: `private func pathChanged` → `func pathChanged` (internal; tests use `@testable`). No behaviour change. |
| H6 | Topic-removal rule update in core | new `static func` next to `Rule`/`RulesFile` in `NtfyBarCore`, called from `TopicsTab.removeSelected` | Move the 4-line loop (`TopicsTab.swift:52-57`) verbatim into e.g. `RulesFile.detachTopic(_ id: UUID, from rules: inout [Rule])`; the view calls it inside `engine.updateRules`. No behaviour change. |
| H7 | App-target QA support | `Tests/NtfyBarAppTests/QACase.swift` (copy), `QAPanelSupport.swift` (new) | `AppModel(engine:)` on `ConfigStore(directory: sandbox)`, server `https://qa.invalid` (never the default ntfy.sh: `update` and `mute` open streams), a throwaway `UserDefaults` suite, engine never started. Message times are old (no support card). |
| H8 | Private pasteboard | `EffectPerformer` | `var pasteboard: NSPasteboard = .general`, used by `copy` and `copyFile`; tests set `NSPasteboard.withUniqueName()` and release it. No behaviour change. |
| H9 | Notification sink | `Notifier` | `var sink: ((NotificationText) -> Void)?`, checked first in both `post` methods (a message post passes `text ?? NotificationText.message`), returns before `UNUserNotificationCenter`. Every app test that can post sets it. No behaviour change. |
| H10 | Panel off screen | `QAPanelSupport.swift` | The `SettingsWindowTests` way: a window that says it is key and is never ordered front, `NSHostingView(RecentPanelView(list:))`, post `didBecomeKey`, turn the run loop, `window.sendEvent` real `NSEvent` key events. A key that must work is the positive control. |
| H11 | Command without user shell files | Q-01 test | `setenv("ZDOTDIR", sandbox)` for the test, restored after; the command is `printf` only. |

## 4. Product decisions

| PD | Question | Options | Recommended default (tests assert this) | Scenarios |
|----|----------|---------|------------------------------------------|-----------|
| PD-1 | A message reaches the server while NtfyBar is reconnecting, on a topic with "process missed" off. What does the user get? | A: today: History only; a "N messages while away" notice only if the topic notifies or pops up. B: every topic with any effect (clipboard, command, attachment) gets the notice. C: B, plus messages at most 5 min (300 s) older than the reconnect run as live (copy, rules, command). | Decided: C, 5-minute (300 s) window, since rule, new/re-enabled topic catch-up only (owner, 2026-12-12) | M-01 (B part), M-02 (C part), M-03, M-04, D-04 (since rule) |
| PD-2 | A stream stopped by 401/403 or a redirect: when does it try again? | A: today: only after a settings edit or relaunch. B: also once on every wake / network change (no loop). C: B plus once every 15 min. | Decided: B with a retry budget of 5 per 10 min per stream (owner, 2026-12-12) | R-04, R-07, R-08 |
| PD-3 | A muted topic's command fails: does the "Command failed" alert show? | A: today: it shows. B: muted topics are silent about failures too (the log still has them). | A: today (no field data) | none asserts it (Q-01 leaves it out) |

## 5. Batches

Each batch = one local commit. `qa.sh` runs the plan↔test coverage check on every run, `--filter` included: a plan ID without a test is listed as `missing` and fails the run. B1–B5 are in.

| Batch | IDs | Files | Harness | Expected first run |
|---|---|---|---|---|
| B1 | D-01, R-01 | `Tests/NtfyBarCoreTests/QASupport.swift` (new), `DeliveryQATests.swift` (new), `ReconnectQATests.swift` (new) | H1, H2 (done), H3, H4 | 2 PASS. A `HARNESS:` failure = stop and fix the harness. |
| B2 | D-02, D-03, D-04, R-02, R-03 | `DeliveryQATests.swift`, `ReconnectQATests.swift`; `Engine.swift` (H5 only) | H5 | R-03 PASS; D-02, D-03, D-04, R-02 XFAIL (4 deterministic red candidates). Suggested fix groups: F-1 cursor vs failed inserts (D-02, D-03), F-2 trailing reconnect (R-02, bounded by R-01); D-04 after the maintainer sees it (fix may touch dedupe beyond history). |
| B3 | M-01, M-02, R-04, T-01 (P-01 stays DEFERRED) | `MissedQATests.swift` (new), `ReconnectQATests.swift`, `TopicsQATests.swift` (new); `TopicsTab.swift` + core rules file (H6) | H6 | T-01 PASS; M-01, M-02, R-04 XFAIL under `PD-n open` until the PD is decided. Not on the first fix batch's path. |
| B4 | R-07, R-08, M-03, M-04; D-04 gets one plain assert (no new ID, stays XFAIL-S) | `ReconnectQATests.swift`, `MissedQATests.swift`, `DeliveryQATests.swift` | none: `QAClock`, `makeQAEngine(now:configure:)`, `replay`, `Flag` and `Engine.update` suffice; no Sources change | M-03, R-08 PASS (header GUARD); R-07, M-04 XFAIL (header XFAIL-S); D-04 stays XFAIL, its new assert passes. Built before the fixers: F-5 (R-04, R-07), then F-4 (M-01, M-02, M-04). |
| B5 | Q-01, Q-02, Q-03, K-01, K-02, K-03, K-04 (manual, no test), U-01, U-02, V-01, V-02, T-02 | `Tests/NtfyBarAppTests/` `QACase.swift`, `QAPanelSupport.swift`, `MuteQATests.swift`, `PanelKeysQATests.swift`, `UndoQATests.swift`, `PanelHistoryQATests.swift`; `Tests/NtfyBarCoreTests/QuietQATests.swift` (Q-02); `EffectPerformer.swift` (H8), `Notifier.swift` (H9) | H7–H11 | Q-02, Q-03, K-02, U-02, V-01, V-02, T-02 PASS; Q-01, K-01, K-03, U-01 XFAIL. |

Totals: 35 scenarios — GUARD 28 (D-01, D-02, D-03, D-05, D-06, D-07, R-01, R-02, R-03, R-04, R-05, R-06, R-07, R-07b, R-08, R-09, M-01, M-02, M-03, M-04, T-01, Q-02, Q-03, K-02, U-02, V-01, V-02, T-02), XFAIL-S 5 (D-04, Q-01, K-01, K-03, U-01), DECISION 0, DEFERRED 2 (P-01; K-04, manual), XFAIL-C 0. P0: D-01, D-02, D-06, M-01, Q-01, Q-02, K-01, K-02, K-04, U-02, V-01, V-02; P1: D-05, R-01–R-07, R-07b, R-09, M-02, M-03, M-04, T-01, P-01, Q-03, K-03, U-01; P2: D-03, D-04, D-07, R-08, T-02.
