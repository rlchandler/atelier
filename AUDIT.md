# Atelier code audit

Date: 2026-09-25, revised 2026-09-26, revised again 2026-09-26 (evening). Branch `main` at `bb61ba7`. Nothing was changed; this file is findings only.

## What changed between revisions

The first revision was written against `ee3697c` with only this repository in view. The second added `/Users/ryanchandler/git/ai_teammate`, the host application, as a source of callers. This third revision covers the work both repositories did in between: nine commits here (`ee3697c..bb61ba7`) and a matching set in the host that:

- **Moved the tests home.** The 625 tests that used to live in the host now live here, behind a `test/support` repo, endpoint, router, and seed (`Bring the library's tests home`, `Give the suite a database, an endpoint, and a seed`). The library's suite went from 245 pure-function tests to **824 tests, 13 seconds, against Postgres**. The host kept about 14 files that are genuinely about the host.
- **Closed the gaps the simplification plan named.** Spend is now `config :atelier, spend:` instead of a host-implemented `Atelier.Runtime` wrapper (`Spend as config, models from the definition, middleware options from context`). A definition's `fallback_models` are now built and used, which they were stored and ignored before. `Atelier.chat_model/2` gives a host a model with no agent, closing the reason the host kept its own model constructor. `Atelier.Migration.update_definitions/2` and `repin_chains/2` let a host change a published definition from a migration instead of by hand. A middleware option can be `"{{name}}"`, filled from context by the same resolver that fills the prompt, with an undeclared placeholder blocking publish. A host's own capture middleware now runs first regardless of where it is handed over.
- **Did not touch** the one-shot gate approval, the errored-attempts bug, the percentage/scope rollout gap, the facade key-vs-id mismatch, the 24 migrations, the `agents.*` shims, `Atelier.Tests.ExUnit`, the boundary-test exemption hole, the compile-time cycle, or any of the web-layer findings. None of those files changed in this range.
- **Introduced a new class of finding.** The moved test suite is faithful — every host test arrived, none was dropped — but it is the host's suite with `AiTeammate.` renamed to `Atelier.`, not a suite rebuilt in the library's own terms. §4.6 is rewritten around what that means concretely: host vocabulary in the seed and test names, ten copies of the same setup block, tests whose names promise more than their bodies check (two of them now pin the still-open runner bugs as expected behaviour), and the same five broken `Atelier.Test` helpers, still unused, still broken.

Everything else in this document — dead code, simplification, refactoring opportunities in files that did not change — stands from the previous revision. Sections below are marked when they were re-verified against the new commits; unmarked sections were spot-checked (ten findings, all still accurate) but not re-read in full.

## Scope

Two projects were searched for callers: this repository (library, its tests, `examples/hello_agent`) and `/Users/ryanchandler/git/ai_teammate`, the only application that depends on Atelier. The host's lock file now pins a tag, `v0.2.4` (`6df7250`), one commit behind this repository's `HEAD`.

The caller landscape changed shape with the test move. There are now four tiers for any given function: called by production code (library, example, or the host's app code), called only by the library's own test suite, called only by the host's remaining tests, or called by nothing. A function in the second tier is not dead — it may be exactly the regression test a bug fix needs — but it is not proven by anything that runs in production, which is a real distinction for a library whose whole premise is "test it before you publish it."

The host still carries `docs/development/atelier_usage_review.md` and `atelier_simplification_plan.md` (dated 2026-09-25); both are now history, since the moves they proposed happened.

## How this was produced

- Mechanical checks, re-run against `bb61ba7`: `mix compile --force` (clean, `warnings_as_errors` is on), `mix format --check-formatted` (clean), `mix xref graph --format cycles --label compile-connected` (same single cycle as before), a scan for `def`/`defp` names with zero references outside their definition, a full scan of every `Atelier` facade name for callers across both repositories in all four tiers, a cross-check of every `phx-*` event name in templates against `handle_event` clauses, and a long-function scan.
- Reading: the full `git diff ee3697c..bb61ba7` for `lib/`, `mix.exs`, `README.md`, `docs/`, `CHANGELOG.md`, `config/`, read file-by-file rather than as hunks; every prior finding in a changed file checked against the new code; the entire new `test/support/` tree and every new file under `test/atelier/` read in full by a dedicated reviewer, plus the host's remaining `atelier_*` files for comparison.
- Test suite: `mix test` now runs 824 tests and 1 doctest in 13.0 seconds against a real Postgres database, 0 failures, with two classes of runtime warning (LiveView "missing form id", one unused alias) that did not exist in the 0.1-second no-database suite this replaced.
- Confidence is marked per item: **H** (verified by reading and grep), **M** (verified but a judgment call, or depends on intent), **L** (style-level or speculative).

Line numbers refer to the files as they are at `bb61ba7` unless a finding says otherwise.

---

## Headline findings

Roughly in order of payoff. Four are new or substantially changed by the recent work; they are marked. The rest are unaffected — the files they name did not change.

1. **Resolved: three of the host's own simplification-plan gaps are closed.** `Runtime.Sagents` now builds `fallback_models` instead of storing and ignoring them; `Atelier.chat_model/2` gives a host a model with no agent; `config :atelier, spend:` replaces the host-implemented `Atelier.Runtime` wrapper for "may this node spend"; a middleware option can be `"{{name}}"`, filled from context and blocked at publish time if undeclared. All four are exercised by both the new library tests and, more thinly, the host's own suite. This is genuinely finished work, not a partial move (§4.1, §4.2, diffs read in full).
2. **New: the moved test suite is faithful but untranslated.** Every one of the host's 625 tests arrived (824 total now, up from 245), and the four nonexistent-module sentinels the last revision flagged in `test_helper.exs` are gone. But the suite is the host's suite with `AiTeammate.` renamed to `Atelier.`: the seed is a frozen export of the host's own database (its prompts, its correlation field names, its Terraform tools), test files are named for host feature milestones rather than library modules, the same ten-line setup block is copied into a dozen files, and two tests now have names that promise correct behaviour while their bodies assert the still-open bugs in finding 4 below. `Atelier.Test`, the library's own helper kit for exactly this situation, is imported by two of the suite's 61 files (§4.6).
3. **The public facade is still exercised almost entirely from tests, not production.** Of 250 public names on `Atelier` (2 new since the last revision), 47 are called by production code somewhere in either repository, 140 are called only by this library's own tests, 9 only by the host's remaining tests, and 54 by nothing at all. A fuller scan than the previous revision's also found real production callers among common short names (`migrate`, `approve`, `config`, `tool`, `middleware`, `chat_model`) that an earlier substring check had missed; the corrected counts here supersede the prior revision's Appendix B (§4.1, Appendix B).
4. **Unchanged: chain gate approval is one-shot per run, not per gate — and a new test now pins it.** `Chains.Runner.gated?/2` checks `execution["approved"] != true`, and `approve/2` never resets it, so a chain with two gated steps opens the second gate on the first approval. `chains/runner_test.exs:208-239`, moved from the host, tests only a single-gate chain; no two-gate chain exists anywhere in either suite. A second moved test, `chains/runner_test.exs:360-368`, asserts `run.execution["steps"] == []` after a step errors — pinning the companion "errored attempts vanish" bug as expected behaviour under the test's own name, "a step that errors stops the chain and names itself" (§4.2, §4.6).
5. **Unchanged: percentage and scope rollouts are promised and not delivered.** `Publish` and `Activations` document 0%-publishes that "route to nobody"; `Resolver` never consults `Activations`, only `agent.active_version_id`. A 0% publish routes to everyone. The moved test `publish_test.exs:340-347`, "can publish to nobody", checks only that the `Activation` row shows `percentage: 0`; it never asserts that `Atelier.definition/1` actually routes nobody there, which it does not (§4.2).
6. **Unchanged: facade functions named for keys are wired to id filters.** `Atelier.change_requests(agent_key, …)`, `activations(agent_key)` and `activation_history(agent_key)` delegate to functions that filter on `agent_id`. A host that follows the docs silently gets `[]` (§4.2).
7. **`Atelier.Test` helpers: better used, still broken.** The library's own suite now imports and uses 20 of the 33 helpers (up from zero); 13 remain unused (down from 18). But the same five that were broken in the last revision — `approve_and_publish/2`, `force_publish/2`, `fixture/2`, `assert_calls_tool/2`, `assert_turns_at_most/2` — are still broken, in the same ways, and still not called by anything, including the 824-test suite that now exists specifically to catch this kind of thing (§4.2).
8. **Migrations should still be squashed.** Unchanged: 24 incremental versions (~1,900 lines) for a `0.1.0-dev` library the CHANGELOG says is "not published yet" (§1.6).
9. **Writes to tool contracts, fixtures and cases still have no authorization check in the library.** Unchanged: `ToolCatalogLive` and `TestingLive` never inspect the actor (§4.3).
10. **Multi-step writes without a transaction, unchanged**, in `Publish.do_publish/3`, `Chains.do_open_draft/2`, `Chains.discard_draft/2`, `Drafts.do_discard/1`, `Definitions.archive_agent/2`, `ChangeRequests.do_approve/3`, `ChangeRequests.do_open/4`, and `Bundle.Writer.write/3` when called from a running app (§4.4).
11. **Never-released deprecation shims, unchanged.** `lib/mix/tasks/agents.{pull,push,test}.ex` and `lib/atelier/tests/ex_unit.ex` each say they "stay for one release" of a package that has had none; `mix atelier.test --refresh` still calls the deprecated `agents.pull`. The boundary test's exemption still hides `tests/ex_unit.ex` from the check that is supposed to catch exactly this (§1.1, §3.4).
12. **A 60-file compile-connected cycle, unchanged.** The only compile-time edge in the library is still `Schema.Trace` calling `Atelier.Correlation.normalise!/1` at compile time (§3.1).
13. **The web layer is still fifteen copies of the same boilerplate**, with the same bugs in the copies: `put_flash` never rendered, `ToolCatalogLive` missing the prefix hook, `RunModal`'s three dead event handlers (§3.3, §4.3).

---

## 1. Dead and unused code

### 1.1 Whole files and modules

- `lib/mix/tasks/agents.pull.ex`, `agents.push.ex`, `agents.test.ex` — deprecation shims for an `agents.*` → `atelier.*` rename. No release has happened, nothing references them, and their moduledoc argues the namespace should not be occupied. The one live caller is a bug: `lib/mix/tasks/atelier.test.ex:80` runs `Mix.Task.run("agents.pull", …)`. **H**
- `lib/atelier/tests/ex_unit.ex` — `Atelier.Tests.ExUnit`, a deprecated shim for `Atelier.Test.Suite`. Zero references. Also the file that exploits the boundary-test hole in §4.5. **H**
- `lib/atelier/test/replay_only_runtime.ex` plus `Atelier.Test.install_replay_only_runtime/0` (`test.ex:206-207`) — one caller, in the host's tests. Not dead, but only that test knows it exists. **L**
- `lib/atelier/export.ex` — only `encode_bundle/2` is called by production code, with one caller (`bundle.ex:84`). `decode/1` and `changed?/2` are reachable only via `Atelier.decode_export/1` / `export_changed?/2`, which only the host's tests call. The `@header` comment at 52-55 explains stripping `"provenance"` for "older per-file exports", a format that no longer exists. Fold into `Bundle`. **M**

### 1.2 Functions with no production caller

Re-verified against `bb61ba7`. Since the test move, most of the functions below have gained a caller in the library's own suite (`test/atelier/`), which is progress — they are now covered by a test rather than by nothing. None of them has gained a caller in *production* code (this library's, the example's, or the host's `lib/`), which is the distinction that matters for "does this function do anything when the software runs." Each item below says which is now true. Items marked **dead everywhere** have neither.

Now covered only by this library's own tests (was: only by the host's tests, before the move): `Runtime.Sagents.chat_model_for/2` (now via `resolver_test.exs`), `API.public_names/0` and `test_only_modules/0` (the library's own `boundary_test.exs`), `Subject.same?/2`, `Chains.reorder/3` via `reorder_chain`, `Chains.activate/2` via `activate_chain_version`, `Chains.create_version/3`, `Runs.batch/4`, `Runs.siblings/1`, `Tools.versions/1`, `Tools.implementations/0`, `Middleware.Modules.seed/0` via `seed_middleware_contracts`, `Activations.active/1` and `history/1` via `activations`/`activation_history`, `Definitions.archive_agent/2`, `Environments.register/1`, `Tests.by_class/2`, `Tests.Cassette.record/2` and `approve/2`, `Tests.Quarantine.sweep/1` and `flapping?/2`, `Export.decode/1` and `changed?/2`, `ChangeRequests.unknown_verifications/1` and `unresolvable_steps/1`, `Test.ReplayOnlyRuntime`.

Still covered only by the host's remaining tests: `Providers.correlation_diff/1`, `correlation_field/1`, `correlation_names/1`, `indexed_correlation_fields/1` (the host's `atelier_wiring_test.exs`), `tool_declaration/1`, `tool_output/1`, `tool_output_declared?/1`, `tool_variables/1` (the host's `atelier_tool_contract_test.exs`), `unsatisfiable_context/1` (host parity test).

Library and contexts. The individual items below were written against `ee3697c`, before the test move; where an item says "facade only" or "zero callers", read that as "zero *production* callers" — most now have a caller in the library's own `test/atelier/` suite, which the tier note above covers in bulk rather than per item. Line numbers are re-verified for files that changed; unchanged files keep their original numbers.

- `Atelier.ChangeRequests.definitions_module/0` — `change_requests.ex:714`. Also the only use of `alias Atelier.Definitions` at line 42. Still zero callers anywhere, including the moved test suite. **H**
- `Atelier.Runtime.Sagents.chat_model_for/2` — `runtime/sagents.ex:275`. `@doc false`, "public only so a host can assert"; no host, test, or example does. **M**
- `Atelier.Web.Assistant.attached?/1` — `web/assistant.ex:42-43`. Still zero callers anywhere, including the moved test suite. **H**
- `Atelier.API.public_names/0` and `test_only_modules/0` — `api.ex:147-163`. The boundary test uses `public_modules/0` and reads source itself. **H**
- `Atelier.Subject.same?/2` — `subject.ex:98-101`. **H**
- `Atelier.Config.correlation/0` — `config.ex:144-146`. A `defdelegate` nothing uses; every caller goes to `Correlation.*` directly. **H**
- `Atelier.Providers.names/0` — `providers.ex:83-85`. Doc says "for the model picker"; the picker does not call it. **H**
- `Atelier.Chains.reorder/3` — `chains.ex:118-140`. Only reachable via `Atelier.reorder_chain/3`, zero callers. Superseded by `Steps.move/3` + `save_draft/3`. **H**
- `Atelier.Chains.activate/2` — `chains.ex:101-109`. Publishing sets `active_version_id` directly through `Chain.changeset` (`publish.ex:129`). Only the facade references it. **H**
- `Atelier.Chains.create_version/3` — `chains.ex:86-98`. Public with a facade delegate; only internal callers. Could be private once `reorder/3` goes. **M**
- `Atelier.Runs.batch/4` — `runs.ex:280-290`. Facade only. **H**
- `Atelier.Runs.siblings/1` — `runs.ex:360-373`. Facade only. **H**
- `Atelier.Runs.list/2` `:steps` option — `runs.ex:48-51`. No caller passes `steps: true`. **H**
- `Atelier.Tools.versions/1` (`tools.ex:51-54`) and `Atelier.Middleware.versions/1` (`middleware.ex:59-62`) — facade only. **H**
- `Atelier.Tools.implementations/0` — `tools.ex:121-122`. Facade only, which leaves the `Tools.Registry.implementations/0` callback (`tools/registry.ex:26`) with no library consumer. **H**
- `Atelier.Tools.Output.matches?/2`, `type_matches?/2`, `has_key?/2`, `safe_atom/1`, `describe/1` — `tools/output.ex:63-117`, ~55 lines. The moduledoc says "a tool experiment can assert against it"; `Tools.Invocation` never calls it. **H**
- `Atelier.Middleware.Modules.seed/0` + `insert/2` — `middleware/modules.ex:104-127`. Only via `Atelier.seed_middleware_contracts/0`, which nothing calls; `test.ex:267` seeds via `Middleware.upsert` instead. **M**
- `Atelier.Observability.mutable/0`, `disable/1` — `observability.ex:107-117`. `disable/1` has zero callers of any kind; `enable/1` appears only in its own moduledoc. **M**
- `Atelier.Activations.active/1`, `history/1`, `resolve/2` and the scope/percentage machinery (`activations.ex:28, 39, 101-150`: `scope_rank`, `applies?`, `rolled_in?`, `bucket`, `correlation_key`) — only `activate/3` has an in-library caller (`publish.ex:185`). See §4.2 for why this matters. **H**
- `Atelier.Definitions.archive_agent/2` (`definitions.ex:228`), `Atelier.Environments.register/1`, `deactivate/1` (`environments.ex:55, 75`) — facade delegates only; no screen, task, or test. **L** (legitimately host API, but unexercised)
- `Atelier.Traces.interactions/1` — `traces.ex:159-166`. Zero callers, not delegated. **H**
- `Atelier.Traces.Serializer.provider_names/0`, `provider_atom/1` — `serializer.ex:157-174`. Docs describe an allowlist for "imported experiment files"; experiments were deleted in v18. **H**
- `Atelier.Traces.Serializer.deserialize_tools/1` — `serializer.ex:82-104`. `Runtime.Sagents.rebuild/1` only calls `deserialize_messages/1`. **H**
- `Atelier.Traces.Capture.redact/1` — `capture.ex:92-93`. The middleware calls `Redactor.redact/1` directly. **H**
- `Atelier.Traces.Redactor.placeholder/0` — `redactor.ex:43-44`. **H**
- `Atelier.Traces.Collector.stats/0` — `collector.ex:58-60`. **M**
- `Atelier.Bundle.sections/0` — `bundle.ex:50-52`. **H**
- `Atelier.Tests.by_class/2` — `tests.ex:81-86`. Facade only. **M**
- `Atelier.Tests.Cassette.record/2`, `approve/2`, `outcome_shift/2` — `cassette.ex:94-186`. Reachable only via `Atelier.record_cassette/2` / `approve_cassette/2`, which no view, mix task, or production code in either project calls; the host's tests call them (12, 1). In production, therefore, `cassette_pending_review` / `cassette_pending_detail` (v8) are never set and `Runner.from_cassette`'s "held for review" branch (`tests/runner.ex:221-225`) is never taken. The feature is tested and unwired. **H** on the facts; delete-or-wire is a product call.
- `Atelier.Tests.Quarantine.sweep/1`, `flapping?/2`, `overdue/1` — `quarantine.ex:39-75`. Facade only; `mix atelier.test` never sweeps and no production code calls `sweep_quarantine`; the host's tests do (2). `overdue/1` is dead everywhere. The CHANGELOG's "flapping cases are quarantined automatically" is not true of any production code path. **H**
- `Atelier.Tests.Assertion.tool_tier?/1` (`assertion.ex:61-63`) zero callers; `kinds/1` only via an uncalled delegate; `gating?/1` used only by its own test. **M**
- `Atelier.Transfer.Client.describe/1` — `transfer/client.ex:24-26`. `transfer.ex:5-13` lists "describe" as one of four operations. **M**
- `Atelier.Test` — 33 public helpers. Since the test move, the library's own suite is the main user: `install_stub_runtime` (43 call sites), `captured_interaction` (24), `call_tool` (12), `version` (15), `make_live` (8), `flush_traces` (5), `rebuild_request` (3), `invalidator` (3), `insert_trace_event` (2), `run_stub` (2), `insert_trace` (9), `author` (8), `reviewer` (2), `viewer` (1), `draft`/`draft_with`/`propose` (1), `deliver_invalidation` (1), `install_replay_only_runtime` (1) — 20 helpers with at least one caller in this suite, most in the double digits. `assert_request/0`, one of the 13 with no caller here, is still used by the example (`examples/hello_agent`), a third codebase this table does not otherwise track. The other 12 unused ones — `seed_tools`, `seed_middleware`, `approve_and_publish`, `force_publish`, `refute_publishable`, `fixture`, `fixture_from`, `run_case`, `run_suite`, `assert_calls_tool`, `refute_calls_tool`, `assert_turns_at_most` — have no caller anywhere in either repository. Five of the 13 are broken (§4.2). **H**
- `Atelier.Test.seed_middleware/0` — `test.ex:261-272`. A weaker duplicate of `Middleware.Modules.seed/0` that probes `registry.implementations/0` on a registry whose default is now `Atelier.Middleware.Modules`. **M**
- `Atelier.Test.force_publish/2` — `test.ex:366-374`. Zero usages and broken: passes `agent.key` where `Activations.activate/3` expects an id, passes `actor_id:` which `Definitions.create_version/3` drops (`Keyword.take` at `definitions.ex:257-266`), never sets `agent.active_version_id`; the new version stays `"draft"`. **H**
- `Atelier.ChangeRequests.transition/2` (`change_requests.ex:621`), `unknown_verifications/1`, `unresolvable_steps/1`, `candidate_chain_version/1` (`398-432, 640-643`) — public, no external callers, no facade delegate. Should be `defp`. **M**
- Public-but-only-internal: `Tools.Scaffold.default_module/1`, `Tools.Modules.modules/0`, `Chains.Host.impl/0`, `Tools.Invocation.check_schema/2`, `Traces.trace_json/1`, `event_json/1`, `Tests.results/1`, `Web.Definitions.Show.model_section/1`, `tools_section/1`, `Web.Testing.RunModal.close/1`. **L**

Schema enum accessors with zero callers (`Module.fun` grepped outside `lib/atelier/schema/`): `Activation.scopes/0`, `ChainVersion.statuses/0`, `ChangeRequest.chain?/1`, `ChangeRequest.statuses/0`, `ChangeRequestEvent.types/0`, `Environment.labels/0`, `Fixture.sources/0`, `MiddlewareContract.statuses/0`, `Run.target_kinds/0`, `TestCase.chain?/1`, `TestCase.statuses/0`, `TestResult.outcomes/0`, `ToolContract.statuses/0`, `Trace.correlation_fields/0`, `TraceEvent.types/0`, `Transfer.directions/0`, `Transfer.outcomes/0`, `Version.statuses/0`, `Version.origins/0`. Most lack `@doc`/`@spec`. **H**

### 1.3 The facade

Re-scanned in full against `bb61ba7`, correcting the previous revision's counts (a substring-based first pass had missed genuine production callers among common short names like `migrate`, `approve`, `config`, `tool`, and `middleware`). Of 250 public names on `Atelier` (2 new: `chat_model`, `undeclared_middleware_variables`): 47 are called by production code somewhere in either repository; 140 are called only by this library's own test suite; 9 are called only by the host's remaining tests; 54 are called by nothing anywhere. The full lists are in Appendix B.

Individual items worth calling out:

- `Atelier.bundle([], opts)` — `atelier.ex:1297`. Identical to the general clause on 1298. **H**
- `Atelier.definition!/2` — `atelier.ex:306`. The module says at line 49 that "a `!` variant raises instead"; this one means "uncached" and `definition/2` raises too when no `:fallback` is given. `Resolver.resolve_uncached/2` (`resolver.ex:89`) also ignores `chain:` while its doc says "like `definition/2`". **M**
- `Resolver.last_known/1` — `resolver.ex:193`. A one-line alias of `cached/1`. **L**

### 1.4 Dead parameters, clauses and branches

- `Runtime.Sagents.invoke/5` — `sagents.ex:495` (was 442 before the middleware/model additions). `_args`, `_context`, `_mode` are unused; `mode` is threaded in from `function/4` for nothing. The `Map.get(stubs, to_string(name))` fallback is redundant: `name` is always a binary. **H**
- `Runtime.Sagents.seed/3` — `sagents.ex:691` (was 601). First parameter `_definition` unused. **H**
- `Runtime.Sagents.middleware_name/1` — `sagents.ex:828-831` (was 738-739). The `{module, _config}` and bare-atom clauses cannot match: `execution/5` sees middleware only after `Sagents.Agent.new` has initialised it into `%{module:, config:}` maps. **M**
- `Tools.status_for(nil)` and the `nil ->` branch — `tools.ex:235, 241`. Only called from `reconcile/0` with names from `list()`. **M**
- `Chains.Runner` `close_if(chain_run, "gated", …)` — `runner.ex:132, 503-504`. `approve/2` already sets `status: "running"` and is the only path that flips `execution["approved"]`. **M**
- `Runtime.capabilities()` `:interrupts` — `runtime.ex:102`. Declared and returned by all three runtimes; only `:modes` is ever read (`runtime.ex:128`, `runs.ex:430`). **H**
- `Middleware.implemented?/1`, `implementation/1` — `middleware.ex:87-101`. Guard `registry() == nil`, but `Config.middleware_registry/0` always defaults to `Atelier.Middleware.Modules`. **H**
- `Tests.Runner.do_run_suite/6` — `runner.ex:123-126`. `case subject.kind do :tool -> nil` cannot match: `run_suite/3` dispatches tool subjects at line 100. Likewise `evaluate_case/4`'s `TestCase.tool?/1` branch at 182. **H**
- `Tests.Budget.check/1` — `budget.ex:104`. The `paid_cases == 0` branch of `Enum.take(if estimate.paid_cases > 0, do: 4, else: 2)` is unreachable: cost is `samples × …` over paid cases, so zero paid cases means zero cost, never over cap. **M**
- `Tests.Assertion.decode_json/1` rescue — `assertion.ex:382-386`. `Jason.decode/1` returns tuples for any binary and `response_text/1` always returns a binary. **H**
- `Migration` — `migration.ex:413-417`. Both `case direction` branches compute `Enum.to_list(from..to)`. **H**
- `Transfer.Landing` — `landing.ex:103`. `clobbered?: false` is a constant; `alongside_existing?` (104) is returned but missing from the `@spec` at 38-39. **M**
- `Activations.applies?/2` — `activations.ex:121-126`. Rescues `ArgumentError` from `String.to_existing_atom(scope)` although `scope` is validated against the closed `@scopes` list. **L**
- `Atelier.Assistant` — `assistant.ex:150-162`. The `{:ok, execution}` and `{:interrupt, execution, _}` branches are identical. **L**

Web:

- `Web.Testing.RunModal` — `run_modal.ex:77-97`. `handle_event("rt_target")`, `("rt_fixture")`, `("rt_mode")` are never emitted; the form uses `phx-change="rt_change"`, which already folds all three. **H**
- `Web.Live.TraceIndexLive` — `trace_index_live.ex:107`. `{:noreply, socket} = {:noreply, socket}` is a no-op statement. **H**
- `Web.Live.DraftEditLive` — `draft_edit_live.ex:699-707`. Inside `<div :if={is_nil(@draft) and not @may_draft?}>`, the child `<p :if={@may_draft?}>` can never render. **H**
- `Web.Live.DraftEditLive` — `draft_edit_live.ex:133-141, 733`. `depth/1`, `heading/1`, `nav_id/1` and the `screen(%{live_action: :prompt})` dispatch only ever see `:prompt`; `router.ex:109` is the sole route. `page_title` at 84 and `title=` at 635 are constant. **H**
- `Web.Live.DraftEditLive` — `draft_edit_live.ex:515-521`. `apply_params/2` applies model params for the `"change"` event, but the only form emitting `"change"` (797) carries `system_prompt` alone. **M**
- `Web.Live.TestingLive` — `testing_live.ex:87-88`. `@params` is assigned and never read. **H**
- `Web.Live.TestingLive` — `testing_live.ex:767`. `nav_active(_kind, screen), do: screen` is an identity with an unused argument. **H**
- `Web.Live.ToolCatalogLive` — `tool_catalog_live.ex:110`. `@missing` is assigned and never read. Lines 56-69 and 98-105 assign the same four defaults twice. **H**
- `Web.Testing.RunsView` — `runs_view.ex:130, 180`. `attr(:promotable?, …)` is never passed. **H**
- `Web.Testing.Messages` — `messages.ex:413`. `attr(:field, …, default: "messages")` is never passed but threaded through three functions. **H**
- `Web.Assistant` — `assistant.ex:191`. `phx-hook={nil}` renders nothing; `layouts.ex:511-514` explains hooks cannot be registered. **H**
- `Web.Live.TraceShowLive` — `trace_show_live.ex:62, 73`. `actor:` assign never read; `Router.actor_from_session/1` computed twice. **H**
- `Web.Live.TransferLive` — `transfer_live.ex:41-53`. `actor:` assign never read; only `may_draft?` is used. **H**

### 1.5 Dead schema fields, enum values and format sections

- `Schema.TestCase.arguments` (`schema/test_case.ex:34-36`, added in v9). Comment says it "stays readable for cases written before that"; no reader exists. **M**
- `Schema.Environment.format_version` and `last_seen_at` (`schema/environment.ex:31-32`, v7). Cast, never written or read. **M**
- `ChangeRequestEvent` types `"reject"` and `"rebase"` (`schema/change_request_event.ex:24`); `ChangeRequest` status `"rejected"` (`schema/change_request.ex:26`, only rendered, never produced); `Version` / `ChainVersion` status `"retired"` (`version.ex:29`, `chain_version.ex:21`, no retire function exists). **M**
- Bundle `"fixtures"` section — `bundle.ex:4, 36`, `bundle/snapshot.ex`, `bundle/writer.ex:144`. Listed in `@sections` and the moduledoc; `Snapshot.take/1` never emits it and `Writer.write_section(_, "fixtures", _, _)` explicitly discards it. **H**
- `Traces.list/1` `:delegated` option — documented at `traces.ex:52-53`, not implemented at 58-68; the partial index at `migrations/v16.ex:75` is therefore never used. **H**

### 1.6 Migrations

Squash to a single version. Nobody outside this repo has run any of them: the CHANGELOG says "not published yet", v1-v14 arrived together in the rename commit (2026-09-04) and v15-v24 over the following six days, and the only consumer is `examples/hello_agent` calling `Atelier.migrate(to: 24)`. Evidence the history carries nothing worth keeping:

- v17 creates `atelier_experiments` + `runs.experiment_id`; v18 drops both. **H**
- v13:56 adds `middleware_contracts.locked`; v21 removes it. **H**
- v1:28 adds `construction_path`; v24 renames it to `origin`. `Bundle.Writer.origin_column/2` (`writer.ex:496-510`) exists only to probe `information_schema` for which name the database has, because v22 runs the writer before v24. **H**
- v14 renames every `agent_builder_*` object to `atelier_*` via a PL/pgSQL loop. `Migration.versions_table/1`, `@rename_version` (`migration.ex:448-452`) and the two-`to_regclass` `COALESCE` in `migrated_version/1` (397-402) exist only to read the version comment on either name. **H**
- v23 repairs content hashes v22 wrote before `Writer.canonical_hash/1` existed; a squashed seed produces correct hashes and v23 has nothing to do. **H**
- v9:39-49 and v15:41-62 drop and recreate the same uniqueness indexes. **H**
- v2:60 `index(:agent_builder_fixtures, [:agent_id])` is redundant with the `(agent_id, name)` unique index on the next line. **M**
- The `qualified/…` prefix helper is duplicated in v9, v10, v15, v18, v19, v23, v24 and `migration.ex` twice and `writer.ex`, in two quoting styles. **M**

A single V1 plus the assistant seed removes the four shims above, the 24-clause `module_for/1`, and ~1,900 lines.

### 1.7 Project hygiene

- **Resolved.** `test/test_helper.exs:3-6`'s four nonexistent-module sentinels (`Atelier.TestReplay`, `Atelier.TestToolRegistry`, `Atelier.TestRepo`, `Atelier.TestPubSub`) are gone. The rewritten helper starts `Atelier.TestRepo`, `Atelier.TestPubSub`, `Atelier` itself, and `Atelier.TestEndpoint` under a real supervisor and sets the sandbox to `:manual` — the modules it names now exist under `test/support/`. **H**
- **New, and correct.** `mix.exs` now sets `elixirc_paths(:test) == ["lib", "test/support"]` (and `["lib"]` otherwise), and `config/config.exs` only imports `config/test.exs` under `config_env() == :test`. Neither the test support tree nor its config reaches a host that depends on the library; `mix.exs`'s package `files:` list is unchanged and still does not include `config/`. This is the right way to give a library a self-contained test harness. **H**
- **New.** `mix precommit` (`mix.exs`'s new `aliases/0`) runs `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test` — a real pre-push gate, replacing what CI would otherwise do. There is still no CI workflow (`.github/workflows` absent), so `mix precommit` on a developer's machine is the only thing that runs it. **H**
- `mix.exs:69-72` (unchanged) — `files: ~w(lib priv …)` with the comment "priv ships because a consumer's migrations and layout live there". There is still no `priv/` directory; migrations live in `lib/atelier/migrations/`. **H**
- `mix.exs:21, 68` (unchanged) — placeholder `https://github.com/example/atelier`. **H**
- `examples/hello_agent/config/prod.exs:3-4`, `runtime.exs:3-10` (unchanged) — a prod story that cannot run: `cache_static_manifest` is set but `mix.exs` has no `assets.deploy`/`phx.digest` alias. **M**
- No credo, no dialyzer, no coverage tool, no `.tool-versions`. `warnings_as_errors` and `mix format` pass, and now `mix test` does too against a real database, but nothing runs any of it on push since there is no CI. **H**
- No `TODO`/`FIXME` and no commented-out code anywhere in `lib/` (the only "TODO" strings are `Tools.Scaffold`'s generated stub text, which is intentional). None in `test/` either.

---

## 2. Simplification

### 2.1 Repo-wide duplicated helpers

- **Stringify keys.** `Map.new(x, fn {k, v} -> {to_string(k), v} end)` appears 21 times (`chains.ex:238, 258, 371, 392`, `chains/runner.ex:545`, `tools.ex:69`, `middleware.ex:76`, `middleware/observability.ex:300`, `fixtures.ex:64-65`, …), plus five deep `stringify/1` implementations: `bundle.ex:165-174`, `bundle/snapshot.ex:327-336` (identical bar a struct guard), `migration/chain_builder.ex:234-237`, `migration.ex:319-322`, `tests.ex:300`. In `Chains.save_draft` (`chains.ex:330`), `preserve_live/1` stringifies every step and `pin_steps/1` stringifies them again. One shared helper. **H**
- **String-or-atom-key `fetch/2`.** `tools/variable.ex:146`, `tools/output.ex:119`, `tools/fulfilment.ex:130`, `runtime/sagents.ex:838` (was 748), `definition/context_variable.ex:70`, `request.ex:180`. **M**
- **`safe_atom` / `to_existing_atom`.** `providers.ex:108`, `request.ex:186`, `definition.ex:222`, `tools/output.ex:106`. **L**
- **`put_if/3` / `put_present/3` / `put_optional/3`.** `definitions.ex:210`, `request.ex:177`, `runtime/sagents.ex:386-388` and `835-836` (was 333-335/745-746; two same-shaped helpers in one module, now joined by a third, `first_present/2` at 383-384, added for the same reason). **L**
- **`describe(reason)` → string.** `runs.ex:538-539`, `tools/invocation.ex:252-253`, `middleware/observability.ex:283`. **M**
- **`resolve_input/1`** duplicated verbatim: `runs.ex:517-518` and `chains/runner.ex:517-518`. **H**
- **Errors-to-sentence.** `changeset_text` (`chain_draft_live.ex:248-252`) = `errors/1` (`tool_catalog_live.ex:376-380`) = `FixtureForm.errors/1` (`fixture_form.ex:260-264`) = `errors/1` (`surfaces/chain.ex:140-144`). And `explain/1` tables copied in `chain_index_live.ex:82-96`, `chain_show_live.ex:120-122`, `chain_draft_live.ex:235-252`. One module. **H**
- **Four recursive JSON-shape walkers** with their own struct/DateTime special-casing: `Redactor.scrub/1`, `PayloadFormatter.render/2`, `Bundle`/`Snapshot.stringify/1`, `Export.ordered/1`. **M**
- **Six hand-rolled prefix quoters** — see §1.6. **M**
- **`%{"kind" => "atelier_bundle", "format_version" => 1, …}`** built by hand at `migration.ex:126, 156, 228` and `v22.ex:39-43`, hard-coding `1` instead of `Bundle.format_version/0`. **M**

### 2.2 Duplicated logic within a slice

- `Tools.Output` copies `Tools.Variable` wholesale: `@types` (`output.ex:28` / `variable.ex:40`), `normalise_type/1` (`output.ex:125-131` / `variable.ex:164-170`), `blank_to_nil/1` (`output.ex:121-123` / `variable.ex:148-150`). **H**
- Two argument validators for one schema: `Tools.Modules.check_args/2` (`modules.ex:78-101`, returns `:ok | {:error, String}`) and `Tools.Invocation.check_schema/2` (`invocation.ex:151-175`, returns `%{valid?, errors}`); `matches_type?/2` (`invocation.ex:243-250`) mirrors `Output.type_matches?/2` with atoms instead of strings. **M**
- `Tools.Invocation.invoke/4` (`invocation.ex:182-204`): the `{:ok, value}` and `{:ok, value, _}` clauses have identical bodies; three near-identical `record` calls differ only in status/error; and line 179 calls `Config.tool_registry().invoke(...)` directly where `sagents.ex:421` and the facade go through `Tools.invoke/3`. **M**
- Error-run insert written four times in `runs.ex` (185, 383, 425-427, 433-439, 457). One `errored(base, request, reason)`. **M**
- `Runs.dispatch/6` re-implements `Runtime.supports?/1` (`runs.ex:430` vs `runtime.ex:125-130`). **M**
- `Chains.step_definition/2` (151-169) and `resolve_step/2` (178-185) duplicate the nil-pin/pinned dispatch and differ in rescue coverage (`catch :exit` only on the first). **M**
- `Chains.first_step_definition/1` (194-201) fetches `active_version/1`, then `step_definition/2` fetches it again. **M**
- `Chains.resolve_pin/1` (404-415) loads every version of the agent to find the one equal to `agent.active_version_id`; `repo().get(Version, id)` is one row. **M**
- `Runtime.Sagents.identify/3` (now 610-627) and `stamp_chain_step/2` (now 565-578) both set the four chain-step fields; `stamp_chain_step` runs last, so `identify`'s four lines are redundant. Line numbers shifted from the last revision's 551-554/496-510 because of the middleware and fallback-model additions between them; the finding itself is unaffected. **M**
- `Runner.version!/1` (`runner.ex:506`) is hit 3-4× per `advance/2` (`next_step` 490, `execute` 278, `repair_target` 333), always the same row. **M**
- `Runner.advance/2` re-writes `status: "gated"` on every poll while parked (`runner.ex:130`). **L**
- `Runner.target_opts/2` (520-525) is `Keyword.put_new(opts, :target, …)`. `approve/2` (148) wraps its actor in a fake keyword to reuse an opts-reading helper. **L**
- `Middleware.Observability.init/1` (`observability.ex:50`) merges `Ambient.get()` again after `Atelier.Observability.middleware/1` (66) already did. **L**
- `Definition.Diff.diff_text/2` and `diff_term/2` are byte-identical (`definition/diff.ex:78-82`). **H**
- `Publish.do_publish/3` chain and agent clauses (`publish.ex:114-179`) duplicate their tail: `ChangeRequests.record(…, "publish", …)` then the same `ChangeRequest.changeset(%{status: "published", …})`. Extract `mark_published/3`. **H**
- `ChangeRequests.open/3` Agent and Chain clauses are the same `cond` (138-164); `do_open` (166) repeats `attrs[:k] || attrs["k"]` three times. **M**
- `ChangeRequests.candidate_definition/1` (631) and `base_definition/1` (698) have the same body; `candidate_hash/1` (654) re-fetches the row `candidate_definition` just loaded. `blockers/2` (353-366) fetches the same Version four times and parses it four times. **M**
- `ChangeRequests.open_for_version/1` (112-117) loads every CR for the version then `Enum.find(&open?/1)`; filter in the query. **L**
- `ChangeRequests.chains_using/1` (332-343) is an N+1 (`Chains.list()` then `active_version` per chain) and uses the fully-qualified name despite the alias at line 44. **M**
- `Definitions.insert!/3` (286-290) is named `insert!` but calls `insert_or_update!` and is used for an update at 153; `starting_definition/3` (172-195) sets `name: nil, description: nil` only to overwrite both; `blank_to_nil(attrs["name"]) || key` computed twice (135, 192). **M**
- `Definition.from_map/1` (146-167) atomises keys, `Map.take`s a hand-maintained 13-key list mirroring the struct, then `new/1` atomises again and derives the same list from `__struct__/0`. **L**
- `Drafts.do_open/3` (74-89): the `{draft, true}` and `{draft, false}`-unheld branches do the same thing. **L**
- `Environments.serving?/0` (99) and `valid_inbound_key?/1` (103-108) both re-implement "binary and non-empty"; `serving?` calls `inbound_key/0` twice. **L**
- `TextDiff.walk/6` (127-131) re-converts both lists to tuples that `lcs_table/2` (108-111) already built. **L**
- `Bundle.payload("agents", %Definition{})` (`bundle.ex:134-139`) and `Snapshot.row/1` (`snapshot.ex:128-133`) are the same function. `Snapshot` 212-276 has three `Map.from_struct |> Map.take |> stringify` blocks that `Bundle.payload(_, %_{})` (155-156) already does. **M**
- `Bundle.Writer.write_section` (115-142): four near-identical reduce clauses. `remove/3` (73) reports removed keys under `written:`. **L**
- `Migration.import_definitions/2`, `import_tools/2`, `import_chains/2` (104-235) are three near-identical wrappers around `import_decoded/2`. Two different ways to find the repo at 367-372 vs 483-487. `correlation_diff/1` (69-89) and `migrated_version/1` (387-410) duplicate the prefix/repo/query/rescue scaffolding. **M**
- `Traces.upsert_trace!/2` (327, 339) calls `conflict_updates(events)` twice; each call runs `terminal_status/1` twice and `DateTime.utc_now/0`. **M**
- `traces.ex:245` `Map.new(attrs, fn {k, v} -> {k, v} end)` is `Map.new(attrs)`. **H**
- Two correlation casters: `Traces.cast/2` (95-96) uses `String.to_integer/1`, `cast_correlation/2` (457-468) uses `Integer.parse/1`. The raising one is the URL-facing one (§4.3). **M**
- `traces.ex:304`, `quarantine.ex:69`: `-days * 24 * 60 * 60, :second` → `DateTime.add(now, -days, :day)`. **L**
- `Tests.Runner`: `from_tool/1` (197-211) and the `true` branch of `from_cassette/2` (231-243) build identical maps; `not_evaluated/2` (247-259) and the nil-fixture branch of `from_provider/4` (263-272) differ only in `assertion_results`; `run_tool_suite/1` (54-80) and `do_run_suite/6` (119-154) duplicate `TestRun` assembly + insert + `store_result`. Halves the module. **H**
- `Tests.Assertion` (202-224 vs 308-324): `contains`/`matches` implemented twice for text vs tool_result. **M**
- `Tests.Cassette.record/2` (105-113) and `approve/2` (147-155) build the same recording map. **H**
- `Traces.Timeline.usage_for/2` (160-169, 138, 284-289) is O(E²) per interaction and computed twice per interaction. A single pass yields a `%{interaction_id => usage}` map. `timeline.ex:180` appends with `++` then re-sorts. **M**
- `Tests.Quarantine` (104-110) joins the raw string `"atelier_test_runs"` and casts `type(^id, :binary_id)`; siblings join schemas. **M**
- `Fixtures` 62-67, `Tests` 123-128, 147-160: three copies of "stringify attrs, merge `Subject.columns`". **L**
- `Atelier.Test.author/1` and `reviewer/1` (278-284) identical except id/name; `fixture/2` (460-472) → `Map.new(opts) |> Map.put_new`. **L**
- `Atelier.config/1` (1222-1232) re-implements dispatch `Config` already owns. **L**
- `Collector` (`collector.ex:64`) reads `Application.get_env(:atelier, :pubsub)` directly; everything else goes through `Config.pubsub!/0`. **L**

### 2.3 Web layer

- **Assistant wiring boilerplate.** Twelve LiveViews each repeat `handle_event("ai_" <> _ …)` plus two `handle_info({:atelier_assistant, …})` clauses. `Atelier.Web.Assistant.attach/3` (`assistant.ex:26`) could `attach_hook` both itself. **H**
- **Mount boilerplate.** All 15 views do `Paths.prefix(Map.fetch!(session, "atelier_path"), depth)` + `Router.actor_from_session(session)`; seven also copy a `:atelier_prefix` `handle_params` hook with a private `depth` table and the same five-line comment; the other eight do not (which is the `ToolCatalogLive` bug in §4.3). One `on_mount` in the `live_session` (`router.ex:61-64`) removes ~120 lines and the inconsistency. **H**
- **RunModal wiring ×6.** Identical `open_run_tests` handler, `rt_` delegation, and component call in `agent_show_live`, `version_show_live`, `chain_show_live`, `chain_draft_live`, `draft_edit_live`, `testing_live`. **H**
- **`ChainShowLive.load` / `ChainDraftLive.load`** (`chain_show_live.ex:62-87`, `chain_draft_live.ex:67-107`) load the same chain/subject/version/draft/open_request/cases/fixtures; `open_request/1` is copied verbatim. **M**
- **`AgentShowLive` vs `VersionShowLive`** — same mount shape, same `open_run_tests`, same `Show.summary`/`Show.definition` block. A version page is the agent page pinned to one version. **M**
- **Name-or-key logic ×3 in `layouts.ex`** — `named/2` (360), `agent_name/1` (420), `agent_display_name/1` (410-417), plus inline `(@chain && (@chain.name || @chain.key)) || @key` in six views. **M**
- **Hand-rolled forms** — `AgentNewLive.form_for/1` + manual `Map.merge` (49-102), `ToolCatalogLive` `@blank_fields` + `contract_change` re-copying every scalar (207-228), `CaseForm`/`FixtureForm` per-key `put_string`. `to_form/2` with a shared input component would unify it. **M** (deliberate design; form modules are pure and partly tested)
- `draft_edit_live.ex:838-885` — `disabled={not @may_draft? || is_nil(@draft)}` five times. `231-253` vs `376-396` — `assistant_apply({:declare_context_variable, …})` duplicates `handle_event("add_context_var")`. `286-301` nested `case` → `with`. **L-M**
- `chain_traces_live.ex:625-634` — `step_status` as six `:if` spans. `testing_live.ex:41` vs `1079` — `@page 20` vs literal `20`. **L**
- Assistant surfaces duplicate each other: `surfaces/fixture.ex:41-45` and `surfaces/case.ex:49-53` same `summary/1`; `read_fixture` defined twice (`draft.ex:113-133`, `fixture.ex:109-131`; `maybe_read_fixture/1` is unconditional despite its name); the `Context.definition` "The agent" block repeated in runs/case/fixture. **M**
- Example app: the developer actor is built three times (`plugs/actor.ex:21`, `story_live.ex:84-85`, `story_driver_live.ex:21`); `story.ex` and `story_driver.ex` both define `@chain_key "story"`; `greet_live.ex:59-66` finds a run's trace by pulling the last 20 traces and `Enum.find`-ing on `agent_id` because `Atelier.traces/1` has no `agent_id` filter — the workaround the README's Traces section exists to avoid. **M**
- README: step 5 of "five steps" restates step 1 (`README.md:38` vs `104-105`); two front doors for bundle import (`README.md:149-150` vs `docs/chains.md:130-131`). CHANGELOG has three separate `examples/hello_agent` bullets. **M**

---

## 3. Refactoring

### 3.1 Compile-time dependency cycle

`mix xref graph --format cycles --label compile-connected` reports one cycle of 60 files. The only `(compile)` edge in the entire library is `lib/atelier/schema/trace.ex:28-30`:

```elixir
@correlation :atelier
             |> Application.compile_env(:correlation, [])
             |> Atelier.Correlation.normalise!()
```

Every other edge in the cycle is a runtime or export (struct/import) edge, which is normal. Because `Schema.Trace` is export-depended-on by `Traces`, which the web layer and contexts depend on, that one line makes a change to `Correlation` recompile most of `lib/`. Options: compute the normalised fields in `Correlation` itself at compile time and have the schema read a plain list, or read the config at runtime in the schema's changeset. **H**

Top files by outgoing dependencies: `atelier.ex` (67), `api.ex` (38), `migration.ex` (30), `web/live/testing_live.ex` (29), `test.ex` (21), `change_requests.ex` (21). Top by incoming: `definition.ex` (43), `config.ex` (37), `definitions.ex` (31), `subject.ex` (25), `web/paths.ex` (21).

### 3.2 Modules doing too many jobs

- `lib/atelier.ex` (1,316 lines) — see §1.3. The moduledoc's "What you can do here" index names roughly half the functions and omits whole groups (traces, assistant, chain authoring, `create_agent`/`archive_agent`, activations, correlation, maintenance). 270 public functions carry 23 `@spec`s; no `defdelegate` has one. **M**
- `lib/atelier/web/layouts.ex` (1,115 lines) — ~480 lines are a CSS string (`styles/0`, 574 onward) and ~50 lines JS (`dictation_js/0`, 517-566). The inline-`<style>` decision is documented at 40-60 and is reasonable for an embedded library; the CSS can still live in a `.css` file read via `@external_resource` at compile time and be inlined the same way. `shell/1` (138-262) is 125 lines; `subject_subnav`/`agent_nav`/`changed_panel` are a natural `Atelier.Web.Nav`. **H**
- `lib/atelier/web/live/testing_live.ex` (1,154 lines) — 7 screens × 3 subjects. The `screen/1` clauses (784-1082) should follow `FixtureForm.fixture_form`'s precedent: case form (906-1014) into `CaseForm`, fixtures list and runs screen into their own components. `handle_event("fork")` (534-583) is 50 lines of nested `case` deciding how each subject kind forks; that belongs in `Atelier.Runs`. **H**
- `lib/atelier/web/live/tool_catalog_live.ex` — a 190-line contract form inside `render/1` (582-771). `change_request_live.ex` — 300-line render (346-648); the "What changes" card (417-533) is self-contained. **M**
- `lib/atelier/runtime/sagents.ex` (846 lines, up from 756: +fallback-model construction, +the public `chat_model/2`, +middleware placeholder resolution, +capture-first reordering) does six jobs now, still under the same `##` banners: replay, model and fallback-model construction, tool binding, middleware assembly (now including context-placeholder substitution) + capture stamping, state seeding + result shaping, and the new bare `chat_model/2` entry point. The new work followed the file's existing pattern faithfully rather than adding a seventh unrelated concern, which is worth noting given the module was already the audit's top candidate for splitting. **M**
- `lib/atelier/chains/runner.ex` (547 lines) — record bookkeeping (412-496) and input assembly (347-410) are pure functions over `execution` maps, untestable while private. Today they have zero tests. **M**
- `lib/atelier/runs.ex` (542 lines) — listing (42-125), execution (155-187, 378-483), captured baselines (204-271), fork/compare/review/siblings (300-373), and raw row helpers three other modules depend on (485-515). The `chain_runs` query family exists for one LiveView. **M**
- `lib/atelier/change_requests.ex` (717 lines) — listing, state machine, approvals, blocker computation (353-545, seven blocker kinds), review diff, accessor glue. The blocker computation is a natural `ChangeRequests.Blockers` and extracting it removes ~200 lines and the repeated `candidate/1` fetches. **M**
- `lib/atelier/test.ex` (566 lines) — runtime stubbing, trace fixtures, actors, review workflow, cases/fixtures, run assertions. Split by job. **M**
- `lib/atelier/bundle/writer.ex` (537 lines) — raw SQL, prefix handling, conflict policy, four section writers, `remove_*`, and the `origin_column` shim. After the squash the shim goes; the rest splits by section. **L-M**
- `lib/atelier/traces/collector.ex` — the write-path GenServer is also the cluster settings listener for `Atelier.Observability.set/2` (98-106). **M**

### 3.3 Web layer structure

- **DB queries inside components, per render.** `shell/1` calls `Definitions.get_agent_by_key` on every render (`layouts.ex:142`); `subject_subnav` calls `Chains.get` twice per render (337-342, 357); `agent_display_name/1` (410-417) is called from breadcrumbs in six views and per row in `trace_index_live.ex:149, 156, 199` (two queries per trace, plus one per `<option>`), re-run on every `{:atelier_trace, …}` broadcast. With the 100-trace default that is ~200 queries per render. Resolve names once in `handle_params` and pass them in. **H**
- `Web.Chains.View.annotate/1` (27-57) and `step_modal` (139-152) are domain logic with an N+1 (`get_agent_by_key` + `versions` per step) living in a web module. **M**
- `AgentIndexLive` (40-60, 142-161): `Definitions.versions(agent)` per agent, `Definition.from_map` decoded twice per agent. `ChainIndexLive` (44-59): `Chains.active_version` per chain. **M**
- `ChainTracesLive` (131-232): a ~100-line view model of a chain run built in the LiveView; belongs in `Runs`/`Chains` where it can be unit-tested. **M**
- `ChangeRequestLive.actions/3` (157-199) re-derives approve/publish/break-glass/withdraw eligibility and explicitly "mirrors `ChangeRequests.approve/3`", including the `:allow_self_approval` switch. Expose `ChangeRequests.available_actions/2`. **M**
- **Non-web code depending on web modules.** `Atelier.Assistant` (152, 159, 194), `Assistant.Context` (83, 93) and three surfaces call `Atelier.Web.Testing.Messages.text_of/1`; `Surfaces.Runs` uses `Web.Testing.RunsView`; `Surfaces.Case/Runs/Fixture` use `Web.Testing.FixtureForm.errors/1`. Those are domain helpers in the wrong namespace. **M**
- `Surfaces.Runs.propose/2` (104-120) hand-sequences `Drafts.open` → `get_agent_by_key` → `Drafts.definition` → `Drafts.update`, the same sequence `DraftEditLive` performs. A `Drafts.put_prompt/3`. **L-M**
- **Naming residue and inconsistency.** `alias Atelier.Web.Router, as: BuilderRouter` (`change_request_live.ex:41`) and the `x-agent-builder-key` header (`transfer_controller.ex:152`) are pre-rename. Event verbs mix `toggle_create`/`toggle_add`/`toggle_propose` with `start_retire`/`cancel_case_action`, `open_test_run`/`close_test_run` with `show_run`/`close_transcript`; prefixed `rt_`/`ai_`/`msg_` with unprefixed `move`/`filter`/`sort`/`select`/`create`/`close_modal` (handled with different meanings in `DraftEditLive:344` and `ChainDraftLive:175`). `flash_note` vs `rt.note`; `may_draft?` vs `draft?`. **M**

### 3.4 Boundaries and naming in the core

- **Config read outside `Config`.** `Config` claims to be "everything the library takes from its host, resolved in one place" (`config.ex:3`), but raw `Application.get_env(:atelier, …)` appears for `:allow_self_approval` (`change_requests.ex:222`, plus two copies in `change_request_live.ex:169, 186`), `:providers` (`providers.ex:47`), `:transfer_key`/`:secret_key` (`environments.ex:114, 133`), `:correlation` (`correlation.ex:73`), `:pubsub` (`observability.ex:132`, `collector.ex:64`), `:environment_label` (three places). `Config.settings/0` is therefore incomplete and `Atelier.config(:secret_key)` raises a bare `KeyError` (config.ex:186). **M-H**
- **`Atelier.Test` vs `Atelier.Tests`.** `Atelier.Test` (host helpers), `Atelier.Tests` (regression-library context), `Atelier.Tests.Runner`, `Atelier.Test.Suite` (ExUnit macro), `Atelier.Test.StubRuntime`, plus the dead `Atelier.Tests.ExUnit` in the wrong namespace. `Test.*` as "things a host's ExUnit suite uses" is coherent; `Tests` reads as its plural. Renaming the context to `Atelier.Cases` or `Atelier.Suite` ends the collision. **M**
- **Inconsistent result shapes among siblings.** `Invocation.run/1` returns a bare `Run.t()` while `run_fixture/3` returns tuples; `Runs.batch/4` drops errors into a list; `Runner.run/3` returns `{:ok, run}` even when the run failed; `Drafts.definition/1` is tagged while `Drafts.get/1`/`holder/1` return `nil`; `ChangeRequests.candidate_definition/1` tagged, `candidate_hash/1`, `review_diff/1` `nil`; `ChangeRequests.comment/3` typed `{:ok, event}` but raises via `insert!`; `Definitions.create_agent/3` returns a 3-tuple. Error shapes flowing into `Chains.Driver.on_failed/3` are strings, atoms, tuples, or exception structs depending on the path (`runner.ex:301-307`, `chains.ex:161-169, 183-185`, `driver.ex:189`). **M**
- **`Tools.Registry.declaration/1`** is a required callback (`registry.ex:53`) yet `tools.ex:192-200` guards its absence with `Config.exports?`. Either `@optional_callbacks` or drop the guard. `Chains.Host.verify/3` (`host.ex:74-84`) is a third hand-rolled "look up host module + `exports?`" beside `Tools.registry/0` and `Middleware.registry/0`. **M**
- **`Runs.run/4` mints `step_run_id` for every run** (`runs.ex:161-162`), chain step or not; `identify/3` copies it onto every trace, so the `[] -> entries` branch of `stamp_chain_step` (`sagents.ex:498`) is never taken via `Runs.run`, contradicting its comment. **M**
- Schema modules carrying domain logic (`ToolContract.variables/1` → `Tools.Variable`, `TestCase.validate_assertions` → `Tests.Assertion`, `ChainVersion.validate_steps` encoding runner semantics, four identical `subject/1` wrappers). Accepted Ecto practice; noted because asked. **L**
- **Boundary test exemption is too wide.** `test/atelier/boundary_test.exs:55` rejects paths with `String.starts_with?(&1, "lib/atelier/test")`, which also exempts `lib/atelier/tests.ex` and all of `lib/atelier/tests/**` (production code). The hole is live: `tests/ex_unit.ex:22` does `use Atelier.Test.Suite` and passes. **H**
- Test files do not mirror `lib/`: `tools_test.exs` tests `Tools.Scaffold`, `correlation_ambient_test.exs` → `correlation/ambient.ex`, `definition_diff_test.exs` → `definition/diff.ex`, `assertion_test.exs` → `tests/assertion.ex`, `traces/capture_middleware_test.exs` tests `Middleware.Observability`, `chains/steps_test.exs:85` also holds `Chains.Diff`. **M**
- Nothing ties `mix.exs` `groups_for_modules` to `Atelier.API.documented_modules/0`. In sync today; a module added to `@public` without a group lands in ExDoc's default group with no test failing. **M**

---

## 4. Improvements

### 4.1 Docs that contradict code

Facade and API surface:

- `atelier.ex:357-360` `open_draft/3`: "a second person opening a draft joins the first rather than displacing them". `Drafts.open/3` returns `{:error, {:held_by, who}}` unless `take_over: true` (`drafts.ex:52-55, 82-88`). **H**
- `atelier.ex:348` `draft_definition/1`: "or an error when there is no draft". `Drafts.definition/1` returns the live definition or a blank one (`drafts.ex:123-144`). **H**
- `atelier.ex:172-196` "The names you still have to know" ("Four you may implement", "Two structs", "One macro module") is stale against `Atelier.API.@public`: missing `Chains.Host`, `Chains.Driver`, `Correlation.Links/Ambient`, `Traces.Capture`, `Middleware.Observability`, `Assistant.Surface`, `Subject`, `Providers`, `Files`, `Test.Suite`, `Migration`. **H**
- `api.ex:20-27` "Six behaviours" then lists seven; `39-42` "Three structs" lists Definition, Actor, Subject and `Providers` (not a struct); `Atelier.Tool` and `Atelier.Files` are `@behaviour`s in `@public` and absent from the prose. `docs.internal.ex:9` says "five behaviours"; `CHANGELOG.md:77` "the sixth host behaviour". `api.ex:36-37` and `README.md:264-267` say Observability is "the shipped capture middleware a host's registry names" / "name the shipped middleware in your registry, and a trace appears"; since `42271bb` it is added to every agent whether named or not (`middleware/modules.ex:35-37`, `sagents.ex:522-535`). `middleware/observability.ex:9-11` says the same stale thing. **H**
- `README.md:82` `down_to: 0` vs `atelier.ex:18, 252` `down_to: 23`, both under fresh-install "Setting up" text. `down_to: 23` is an upgrade migration's down. **H**
- `README.md:354-380` Configuration table omits `allow_self_approval` (read at `change_requests.ex:222`, set in the example's config), `chain_host` (`config.ex:126`, documented only in `docs/chains.md:359`), `endpoint`/`live_socket_js`, `environment_label`, `req_options`, `transfer_read_only`. Row `assistant` says `[provider:, model:]`; `config.ex:136` also takes `temperature:`. **H**
- `README.md:173-174` "The other names you will ever write are …" omits eight public modules shown elsewhere in the same README. **M**
- `readme_test.exs` checks less than its moduledoc says: the config-key check compares against a hand-maintained allow-list (22-27) that contains keys the README never names and omits `allow_self_approval`; it scans only fenced `config :atelier,` blocks so the Configuration table is unchecked; the "docs call functions that exist" check (67-91) runs over `docs/*.md` only, never `README.md`; the migration-pin check (118-130) skips `examples/hello_agent/priv/repo/migrations/20260914000001_add_atelier.exs:4`, which also pins `to: 24`. **H**

Contexts:

- `publish.ex:36-38`, `activations.ex:10-16`, `atelier.ex:463-467` promise percentage/scope rollouts. See §4.2. **H**
- `change_requests.ex:133` "The draft becomes `proposed`". `do_open` never touches the Version; only `transfer/landing.ex:77` writes `"proposed"`. **H**
- `definitions.ex:7, 97`, `schema/version.ex:14` describe adoption; `definitions.ex:224` "its versions are retired one at a time". No adopt path (removed in v22) and no retire function. **H**
- `definitions.ex:27` `list_agents/1`: "newest activity first, with versions preloaded when asked"; it orders by `key` asc and never preloads. **H**
- `cache_invalidator.ex:13-18` tells hosts to add `Atelier.CacheInvalidator` to their tree; hosts add `Atelier`. `atelier.ex:241` `child_spec/1` doc says "what it starts is the cache invalidator"; it also starts `Traces.Collector` and the assistant `Task.Supervisor`. **H**
- `actor.ex:10` "Four permissions, bought separately" then lists five. **H**
- `request.ex:7` names `Atelier.Replay`, which does not exist. **M**
- `config.ex:7` lists "the LLM module" as wiring (now `providers:`); the example block (21-29) omits `runtime:`, which `missing/1` presents as required. **L-M**
- `resolver.ex:19` "Each fallback logs at error"; `fallback/3` (125-127) deliberately does not for `:no_such_agent`. **L**
- `environments.ex:37` `list/0` "Every registered peer" but filters `active == true`, while `get/1` does not; a deactivated peer is hidden from the list yet still reachable and pushable. **L-M**
- `fixtures.ex:5-9` moduledoc: "The library deliberately does not know how to read a host's captured traces … the host reads its own trace"; `from_trace/3` (105-138) reads the library's own trace tables. **H**
- `test/suite.ex:28-30` "Only assertions that can be checked without calling a provider are generated — everything the cassette can answer"; `check!/2` (76-107) never looks at a cassette. **H**
- `landing.ex:12-14` "If an agent already has an open draft or change request"; the code checks only `agent.draft_version_id` (71). **M**
- `traces.ex:52-53` documents `:delegated`; not implemented. **H**
- `serializer.ex:5` "stored in `agent_events.payload`" (table is `atelier_events`); `12-14` cites "the replay-fidelity test" (none exists); `66, 113, 164` refer to experiments. **M-H**
- `capture.ex:5-8` "exactly these three functions" — the middleware calls two of them and there is a fourth. **L**

Execution:

- `chains/runner.ex:140-141` `approve/2` doc and `docs/chains.md:195-197` say a chain with two gates needs two approvals. See §4.2. **H**
- `docs/chains.md:525-526` "every attempt per position" is false for failed attempts. See §4.2. **M-H**
- `docs/chains.md:336` says `step["name"]` is readable in `{:failed, …}`; for an already-failed run `advance/2` returns `step = %{}` (`runner.ex:123`) and `Driver.drive/3` passes `%{}` on `chain_run/1` failure (`driver.ex:188-189`). **M**
- `chains/runner.ex:8-14, 19-20` moduledoc says the between-step loop is "the host … or this module's own `run/3`"; it is now `Chains.Driver` (`driver.ex:32-37`). `runner.ex:35-36` "closed once per step — the one sanctioned exception"; it is 2-3 times per step. `runs.ex:494-496` "The one sanctioned update … Everything else is append-only"; the runner closes on every attempt, step, gate, approve and retry, and `review/2` is a second update. **M-H**
- `runtime/sagents.ex:381-384` "A named tool with no contract or no implementation is dropped"; only the no-contract case is dropped (398). See §4.2. **H**

Web and example:

- `layouts.ex:445-448` modal doc says the draft page uses two modals; it uses three (`draft_edit_live.ex:722-728`). `draft_edit_live.ex:898-900` "the standalone screens had"; none exist. `trace_show_live.ex:11-14` describes the make-fixture flow as baseline+editor; the UI now navigates to the new-fixture form (132-155); only the assistant tool does the old path. `router.ex:161-165` "anonymous … cannot approve" overstates (see §4.3). `layouts.ex:9-11` "a full green test suite proves nothing about this"; there is no LiveView suite. **M**
- `examples/hello_agent/lib/hello_agent.ex:3` "no web layer" (there are three LiveViews); lines 11-12 show `greet/2` returning a bare string; it returns `{:ok, String.t()}` and there is no `doctest`. `hello_agent_web/layouts.ex:3-4` "only for `/greet`"; `router.ex:33-36` "Our one page" immediately followed by "Our two pages" above three routes. **H**
- Changelog-narrative comments describing history rather than behaviour: `request.ex:35-39`, `change_requests.ex:459-462, 469-473`, `assertion.ex:343-345`, `sagents.ex:480-493` (14 lines on a past bug), `v10.ex:9-10`. **L**

### 4.2 Bugs and behavioural gaps

Chains and runs:

- **One-shot approval, unchanged, and now the only gate test in either suite is single-gate.** `runner.ex:495` `gated?/2` checks `execution["approved"] != true`; `approve/2` (144-152) sets it and nothing resets it. A second gated step opens on the first approval. The moved test `chains/runner_test.exs:208-239`, "a gate stops advance until approved, from either side", builds one chain with one gate; neither this suite nor the host's remaining tests build a two-gate chain to catch it. **H**
- **Errored attempts vanish, unchanged, and a moved test now names the bug as the expected outcome.** `attempt/5` (236-243) only calls `note_attempt` after `{:ok, step_run}`; an errored step run is absent from `execution["attempts"]` and `["interactions"]`, so `attempts_so_far/2` undercounts and the "attempt N" label (535-536) is wrong after a retry. `chains/runner_test.exs:360-368`, titled "a step that errors stops the chain and names itself", asserts `run.execution["steps"] == []` — which is this bug, passing under a name that reads as a feature. **M-H**
- **No concurrency guard on `advance/2`** (115-135): re-reads the run, then runs the step; `Runs.close/2` is an unconditional update. Two drivers (an Oban retry and the LiveView "advance" button, both present in the example) can execute the same step twice. A status-conditional `update_all` or advisory lock closes it. **M**
- `Runner.close/2` (498-501) does `{:ok, run} = Runs.close(...)`: a changeset failure becomes a `MatchError` after the model call has been spent, with no `{:failed, …}`. **M**
- **Unimplemented tools are bound in integration mode** (`sagents.ex:458-476`, was 391-427; unchanged logic, shifted by the fallback-model and middleware additions elsewhere in the file): only nil contracts are dropped; a contract with no implementation gets a `Function` whose body returns `{:error, :not_implemented}`, an atom where `Atelier.Tool` promises a string and LangChain expects one. **M-H**
- `Tools.Invocation.record/6` swallows every exception (`invocation.ex:229-236` `rescue _ ->`), intended for "no repo in a test". In production a constraint violation becomes an unsaved run that reads as recorded (`run.id == nil`; `tests/runner.ex:205` special-cases that). **M**
- Two `text_of` implementations disagree: `Runtime.Sagents.text_of/1` (728-736) drops `:thinking` parts and joins with `"\n"`; `Traces.Serializer.content_text/1` (233-245) keeps every part and joins with `""`. The middleware uses the Serializer's for tool results, so a trace's text and the run's can differ for the same call. **M**
- Temperature override reads two keys: `Request.params/2` (`request.ex:171-175`) records `opts[:temperature]`; `Sagents.model_attrs/5` (now line 368, was 319) applies `opts[:model_opts][:temperature]`. One is recorded but not applied, the other applied but not recorded. Unaffected by the recent changes: the same commit added a matching `first_present/2` fix for `:stream` right next to this line but left `:temperature` as-is, so the two options within the same function now disagree with each other on top of disagreeing with `Request.params/2`. **M**
- `Tests.Runner.run_suite` (125): `with {:ok, revision} <- Tests.current_revision(subject), do: revision.id` — on `{:error, changeset}` the tuple becomes `suite_revision_id`, the cast fails and `{:ok, test_run} =` at 132 raises. **M**

Publishing and change requests:

- **Percentage/scope rollouts not wired, unchanged, and a moved test's name overpromises.** `activate_and_invalidate/4` (`publish.ex:183-204`) always sets `agent.active_version_id`; `Resolver` reads only that; `Activations.resolve/2` is never called on the serve path. The moved test `publish_test.exs:340-347`, "can publish to nobody", checks only the `Activation` row's `percentage`; it never calls `Atelier.definition/1` to see who actually gets routed there, which is everyone. Either wire `Activations.resolve/2` into `Resolver.load/2` (needs a correlation map the resolver does not receive) or delete the story and the test's name with it. **H**
- **Facade key vs id.** `atelier.ex:375` `change_requests(agent_key, …)` → `ChangeRequests.list(agent_id)` (`c.agent_id == ^id`); `456, 459` `activations/activation_history(agent_key)` → filters on `a.agent_id`. The web correctly passes `agent.id`. Meanwhile `activated_version/2`, `activate/3`, `run/4` take ids while nearly everything else takes keys. **H**
- **Change requests sent back get stuck.** `request_changes/3` (262-271) transitions to `"draft"`; nothing transitions back (`transition(` is called only with `"approved"`, `"draft"`, `"withdrawn"`); `approve/3` and `blockers/2` refuse `"draft"`; the UI says "It reopens when they propose again" but `open/3` always inserts a new row. Result: duplicate requests per draft, and `open_for_version/1` (which counts `"draft"` as open) can block `Drafts.discard/2` on a request that can never proceed. **M-H**
- `Publish.break_glass/4` (59-79) records the event and flags the CR before `do_publish` can return `{:error, :not_found}`; and because `do_publish` has no status check (that lives in `blockers/2`, which break-glass bypasses), a withdrawn or already-published CR can be break-glass-published again. **M-H**
- `Publish.rollback/4` (91-107) never checks `version.agent_id == agent.id`, so a published Version of a different agent can be activated onto this one. **M**
- `ChangeRequests.blockers/2` runs ~10 queries per call (four identical Version fetches and four `from_map` parses); `change_request_live.ex:392-393` calls `status/1` per list row. **M**
- `Definition.new/1` (83-88, 222-226): a string key that is not an existing atom becomes `:__unknown__`, so the error is `{:unknown_definition_fields, [:__unknown__]}`; `definition_test.exs:28` asserts exactly that. Keep the original string. **M**
- `ContextVariable.fetch/2` (70) uses `||`, so a `boolean` variable with `default: false` reads as having no default; `Context.unsatisfiable/1` then flags it. **L-M**
- `Subject.of/1` (`subject.ex:95`) matches any row with a binary `agent_id` regardless of its `subject` column. **L**
- `Drafts.discard/2` (155-166) deletes a draft held by someone else with no `{:held_by, who}` refusal, unlike `open/3`. **L**
- `Landing` (62) creates a transferred agent with `origin: "authored"`; v24 defines `authored | imported` and a transfer is neither. **L-M**

`Atelier.Test` helpers — all five re-verified against `bb61ba7`; none was touched by the recent commits, and none is called by the 824-test suite that now exists specifically to exercise this module:

- `test.ex:353` `approve_and_publish/2` calls `Resolver.invalidate(published.agent_id || approved.agent_id)`; `Resolver.invalidate/1` keys by agent **key** (`resolver.ex:164-168`; `force_publish/2` and `make_live/2` pass `agent.key`). The invalidation is a no-op and the next `Atelier.definition/1` can serve the stale cached version. Still unused. **H**
- `test.ex:551, 559` `assert_turns_at_most/2` and `tool_calls/1` read `run.interactions`; `Schema.Run` has no such field, and `run_stub/1` (504-517) stores interactions under `execution["interactions"]`. `run_stub(interactions: …) |> assert_calls_tool("x")` raises `KeyError`. Still unused, even though `run_stub/1` itself is now used twice by the moved suite. **H**
- `test.ex:463` `fixture/2` sets `agent_id: agent_key`; `Fixture.agent_id` is `:binary_id` so the cast fails and `{:ok, fixture} =` raises. Still unused; every moved test that needs a fixture uses `Fixtures.create/2` directly instead. **H**
- `test.ex:70-71` `install_stub_runtime/1` stores owner pid and canned reply in Application env; two `async: true` tests installing stubs overwrite each other. This helper is now the suite's single most-used one (43 call sites), and every one of those tests runs `async: false` for other reasons (the shared sandbox), so the race has not surfaced yet — but nothing prevents a future async test from hitting it. **M**
- `test.ex:366-374` `force_publish/2` — see §1.2. Still unused; the moved tests that need a published version build it by hand (`version` + `make_live` + `invalidate_all`, repeated six times across the suite — see §4.6). **H**

Traces and packaging:

- `Traces.Collector` `seqs` (148-151) gains one entry per trace id and is never pruned; grows with every session on a long-running node. `seq` is process-local while uniqueness is DB-enforced (v16:97): after a Collector restart mid-trace, the next event gets `seq 0` again, `insert_event!/1` raises inside `write_batch/1`'s transaction, and `do_flush/1`'s rescue (183-192) drops the **entire batch**, other traces included. **H**
- `Redactor` (27-31) exact-match key list misses `x-api-key` (normalises to `x_api_key`, Anthropic's own header), `client_secret`, `cookie`, and any `*_api_key`; a suffix match on `_key|_secret|_token|password` closes them. `Serializer.serialize_model/1` captures `"endpoint"` (129), which some providers carry a `?key=` on; the middleware's `interaction/2` redacts `system`, `messages`, `response` but not `tools` or merged model params (`observability.ex:203-209`). **M-H**
- `Bundle.Writer.write/3` (52-61) runs many `INSERT`s with no transaction when called from a running app (`Atelier.import_bundle/2`); a mid-bundle failure leaves half written. Cases whose agent/chain key is absent are dropped silently (405-406, 453-459). `write_contract/4` (352) accepts `kind` and `provenance` columns no migration creates on either contracts table. **M-H**
- `Traces.events/1` and `export/1` (143-148, 265-278) are unbounded per trace and `Timeline.build/1` is O(E²). `Tests.latest_results/1` (288-298) loads every historical `TestResult` to keep one per case. **M**
- `traces.ex:95` `cast/2` calls `String.to_integer/1` on a filter value that "arrives from a URL as a string"; `?job_id=abc` on the trace index raises. **M-H**
- `budget.ex:43` vs `runner.ex:108`: `estimate/2` defaults `mode: :cassette`, `run_suite/3` defaults `mode: :live`. Runner passes it explicitly, so no bug today. **L**
- `v12.ex:35`, `v13.ex:50` `inputs`/`options` are `jsonb` columns holding arrays while the schemas declare `{:array, :map}`. Works; one "fix" away from breaking. **L**
- `files.ex:180` `:file.format_error/1` on a non-POSIX atom renders "unknown POSIX error". **L**
- `transfer/client.ex:106` reads `:environment_label` via `Application.get_env` bypassing `Config`. **L**

Mix tasks:

- `atelier.test.ex:80` calls the deprecated `agents.pull`. **H**
- `atelier.test.ex:139` `{:ok, definition, _} = Definitions.active_definition(key)` raises `MatchError` for an agent that has cases but no live version (`every_subject/0` includes any agent with cases). **M**
- `atelier.pull`/`push`/`test` use `OptionParser.parse` (unknown flags silently ignored) while `import`/`snapshot` use `parse!(strict:)`. A typo'd `--agnet` runs everything. **L-M**

### 4.3 Web-specific bugs and gaps

- **No authorization on writes** in `ToolCatalogLive` (never inspects the actor; `Tools.upsert/1`, `Tools.reconcile/0` take none) and `TestingLive` (`Fixtures.create/update/delete`, `Tests.create/update/retire/quarantine`, `Runs.review` take no actor and the view checks nothing). Only runs (`Runs.run` checks `:execute`), drafts, change requests and bundle import are gated. **H**
- **Stale prefix on `ToolCatalogLive` after save.** No `:atelier_prefix` hook; `save_contract` (255-256) `push_navigate`s from `/tools/:name/edit` (depth 3) to `/tools/:name` (depth 2) while the session's `atelier_path` still holds the edit URL, so every link on the show page becomes `<mount>/tools/tools/…`. Exactly the failure the other views' copied comment describes. **H** (traced, not reproduced in a browser)
- **`put_flash` never rendered.** Every view hand-rolls `flash_note`; `put_flash(:info, …)` at `chain_draft_live.ex:140` ("Draft discarded.") and `tool_catalog_live.ex:255` is never displayed because `layouts.ex` never renders `@flash`. Either render it in `shell/1` and standardise on `put_flash` (survives navigation) or delete the two calls. **H**
- `testing_live.ex:279-282` `parse_target/1`: `[kind, ref] = String.split(value, ":", parts: 2)` — a hand-edited `?target=foo` raises `MatchError` and crashes the view; `String.to_existing_atom` on the first half likewise. Same pattern at `run_modal.ex:75, 97, 104`, `trace_index_live.ex:144`. **M**
- `testing_live.ex:521-524` `{:ok, _run} = id |> Runs.get() |> Runs.review(...)`: a nil run or changeset error crashes the view. `change_request_live.ex:206-238` `Enum.find(requests, …)` can be nil if the list changed under the user. **M / L-M**
- `version_show_live.ex:27-64` wraps the whole mount, DB calls included, in `rescue ArgumentError` to catch `String.to_integer/1`; any other `ArgumentError` is masked as "No such version". Use `Integer.parse`. **M**
- `tool_catalog_live.ex:317-336` `decode_json` produces a precise error that `decode_sandbox` discards, so invalid Sandbox JSON is silently saved as `nil`. **M**
- **Unbounded lists**: `AgentShowLive` versions (185-208), `ChainShowLive` history (250-275), `ChangeRequestLive` requests (`ChangeRequests.list_for` has no limit), `TestingLive` fixtures/cases, `Runs.list/2` (no default limit while `chain_runs/1` defaults to 100). `TraceIndexLive` and `ChainTracesLive` are capped at 100 but display `length(…)` as the count with no "more", so the cap reads as the total. **M**
- **No streams; full reload on broadcast.** `trace_index_live.ex:94-96` refetches the whole list per `{:atelier_trace, …}`; `trace_show_live.ex:111-118` rebuilds the whole timeline per event. Compounded by the per-row queries in §3.3. **M**
- Accessibility: `chain_traces_live.ex:379-389` uses `<span role="button" tabindex="0" phx-click>`, which does not fire on Enter/Space; `runs_view.ex:166` renders five rating buttons labelled only `★`/`☆`. **L-M**
- `raw/1` verified safe: only `layouts.ex:83, 86` for the library's own CSS/JS. **No finding.**

### 4.4 Missing transactions

- `Publish.do_publish/3` (148-179): freeze Version (`update!`), activate (own txn), Agent update, invalidate, event insert, CR update. A failure after step 1 leaves a `"published"` Version behind an `"approved"` CR. **M-H**
- `Chains.do_open_draft/2` (304-317, insert version then update chain) and `discard_draft/2` (359-361, `delete_all` then update); `do_create/4` (262-280) does use a transaction, so it is inconsistent as well as fragile. **M**
- `Drafts.do_discard/1` (168-180), `Definitions.archive_agent/2` (236-247), `ChangeRequests.do_approve/3` (224-228), `do_open/4` (166-190). **M**
- `Bundle.Writer.write/3` from a running app (§4.2). **M-H**
- Read-then-insert `max+1` version numbering in `Chains.next_version/1` (419-422), `Tools.next_version/1` (228-233), `Middleware.next_version/1` (138-143), `Definitions.next_version_number/1` (281-284). Unique indexes exist, so a race surfaces as a constraint error; `Tools.reconcile/0` uses `update!` and `Chains.do_create` uses `insert!`, so it raises. `Runs.next_seq/1` (504-507) races the same way on `(chain_id, seq)`. **M / L-M**

### 4.5 Missing `@spec`s and small API gaps

- `Chains.Host.step_context/2`, `build_opts/2`, `verify/3`, `on_step/4` (`host.ex:66-87`); `Runs.insert/1`, `close/2`, `next_seq/1`, `target_attrs/1` (cross-module callers); `Runtime.Sagents.rebuild/1`, `text_of/1`; `Observability.put_local/2`. **L**
- `Runtime.Sagents.entry/1` (now 685-687, was 573-578) mints an atom from stored definition data via `Module.concat` before `Code.ensure_loaded?`. `Runner.current_target/1`, `mode/1` (527-533, unchanged file) use `String.to_existing_atom/1` on DB strings, safe only because each value happens to be referenced as an atom somewhere (`:captured` only at `testing_live.ex:558`). **L**
- No `:telemetry` anywhere in `lib/`; failure paths are visible only as run rows. Design choice; noted. **L**

### 4.6 Test coverage and the moved suite

Superseded almost entirely by the move; this section is a rewrite, not an update. `mix test` at the root now runs **824 tests and 1 doctest in 13.0 seconds against a real Postgres database**, 0 failures. The host's simplification plan happened: `test/support/` now holds `Atelier.TestRepo`, `Atelier.TestEndpoint`, `Atelier.TestRouter`, `DataCase`, `ConnCase`, `ObservabilityCase`, four stub tool modules, one stub middleware module, and a seed built from a frozen import of the host's own bundle. Every one of the host's 625 tests moved (`git show --stat` on the host's cleanup commit shows 9,836 lines removed; the library gained 579 net tests, the difference being ~23 genuinely new ones plus files that split or merged). The host kept about 10 `atelier_*` files, ~1,250 lines, testing things that are actually about the host: parity between what it builds and what the builder built, its four tools' contracts, its chain host, its context registry, and its wiring.

That is real, substantial progress on the headline finding from the last revision. What it did not do is translate the suite into the library's own vocabulary, and that is where the new findings are.

**The seed is a frozen export of the host's database, not a library-owned fixture.** `test/support/seed/bundle.json` (1,079 lines) is explicitly that — its own top-level metadata says `frozen_at: 2026-09-09`, "initial import, frozen from the committed baseline" — carrying 10 agents (`conversation`, `dashboard_chat`, five `infra_build:*`, two `onboarding:*`, `atelier:assistant`), 4 tools, 10 middleware contracts, and 5 cases. Its prompt text ("You are a DevOps AI assistant") is asserted verbatim in at least 13 places across 8 files (`support_test.exs:47`, `publish_test.exs:323,358,413`, `runs_test.exs:119`, `transfer_test.exs:80,159`, `screens_test.exs` six times, `assistant_test.exs:71`), so neutralising it is not a one-line change. Its correlation fields are the host's Oban integration by name — `config/test.exs:71-83` declares `oban_job_id` with an `oban_job_id IS NOT NULL` partial index, and `store_test.exs`, `capture_test.exs`, `traces_screen_test.exs` all assert on that name — even though the library has no Oban dependency and Oban means nothing to it. `resolver_test.exs:15` aliases `Atelier.Seed, as: Definitions`, preserving the host's old module name as a local alias. **H**

**The four support tools are library-neutral stubs, but the vocabulary around them is not.** `test/support/tools/{run_infracost,run_opentofu,write_terraform_file,code_scan}.ex` are genuinely thin stub implementations (declare `inputs/0`, `output/0`, a `run/2` returning a string) — not the host's real Terraform integrations — and they are load-bearing: the suite needs a tool that is fulfilled, one that is not invocable, one that writes a file, and one that is read-only, and these four supply exactly that across `tool_catalog_test.exs`, `tool_experiments_test.exs`, `runs_test.exs`, and `traces_screen_test.exs`. But three distinct behaviours need three tools, not four Terraform-flavoured ones, and the names (`run_infracost`, `run_opentofu`) only make sense with host context. `test/support/middleware/onboarding_structured.ex` is the same shape: a needed stub, host-named. **M**

**The same setup is copied roughly ten times.** "Seed, install a stub runtime, publish `conversation`, create a fixture with one user message" appears verbatim in `ci_test.exs:12-39`, `subjects_test.exs:15-32`, `runs_test.exs:18-35`, `test_suites_test.exs:11-28`, and inline six more times inside `screens_test.exs` and `publish_test.exs`. `contains_case/4` is defined twice, near-identically, in two different files. `empty_atelier!/0` is defined three times across `import_test.exs`, `snapshot_test.exs`, and `bundle_screen_test.exs`, and the three disagree about which tables count as "empty" (6 vs. 8 tables). `Atelier.invalidate_all()` plus `on_exit(&Atelier.invalidate_all/0)` is written by hand in six files' `setup` blocks even though `DataCase` and `ConnCase` already do both. Three separate `Chains.Host` stubs (`StubHost`, `VerifyingHost`, `ChainHost`) exist across three files instead of one shared one. **H**

**Two test files now assert the still-open bugs as correct behaviour, by name.** `chains/runner_test.exs:360-368`, "a step that errors stops the chain and names itself", and `publish_test.exs:340-347`, "can publish to nobody", are covered under headline findings 4 and 5 above. They are the clearest evidence that moving a test suite verbatim does not, by itself, catch a bug the suite's author didn't know to look for — the assertions passed in the host and pass here, and their names now read as documentation of intended behaviour to the next person who touches this code. **M-H**

**Other tests that pass without deciding anything:** `support_test.exs:59` asserts a builder page's HTML contains "test-viewer", "Viewer", or "view" — true of nearly any page, so the assertion cannot fail. `authoring_test.exs:143-144` accepts either of two outcomes with `or`. `assistant_test.exs:94-95` appends a sentinel to a list before pattern-matching it, so the match always succeeds regardless of what the assistant actually did (the real assertion is a separate `assert_received` two lines later). A handful of `!= []` / `!= nil` checks in `import_test.exs`, `tool_catalog_test.exs`, `test_suites_test.exs`, `snapshot_test.exs` confirm something exists without checking what it is. No test anywhere is tagged `:skip` or excluded. **M, mostly**

**Test files mirror host feature milestones, not library modules — the mapping problem the last revision flagged is larger now, not smaller.** The previously-flagged mismatches are unchanged (`tools_test.exs` tests `Tools.Scaffold`; `assertion_test.exs`, `paths_test.exs`, `correlation_ambient_test.exs`, `definition_diff_test.exs`, and `traces/capture_middleware_test.exs` are each one directory away from the module they test). New to the move: `publish_test.exs` (50 tests) covers `ChangeRequests`, `Publish`, `Activations`, `CacheInvalidator`, and `Context.Registry` at once; `runs_test.exs` covers `Runs`, `Drafts`, and `Request`; `test_suites_test.exs` covers `Tests`, `Tests.Runner`, and `Tests.Quarantine`; `ci_test.exs` covers `Tests.Cassette`, `Tests.Budget`, and `Bundle`; two files under `traces/` (`capture_test.exs` and `capture_middleware_test.exs`) both test `Middleware.Observability` and neither is the direct test for `Atelier.Traces.Capture`; and `web/screens_test.exs` is 2,907 lines and 142 tests covering 13 LiveViews, 4 controllers, and the layout module in one file. Module names inside files don't follow directory structure either (`Atelier.CITest` lives in `ci_test.exs`, `Atelier.ChainChangesTest` in `chains/changes_test.exs`). **H**

**The boundary-test hole from the last revision is unchanged and still live.** `test/atelier/boundary_test.exs:55`'s exemption prefix `"lib/atelier/test"` still matches `lib/atelier/tests/**`, hiding `lib/atelier/tests/ex_unit.ex`'s `use Atelier.Test.Suite` from the check that is supposed to catch exactly that kind of internal use of the host-facing test kit. **H**

**Everything the last revision listed as "still untested in either project" — status now:**

1. `Chains.Runner` two-gate approval, errored-attempt bookkeeping: **still untested**, and now actively pinned wrong (see above).
2. `Traces.Collector`: **partially closed.** `traces/store_test.exs:61-94` now covers sequence assignment, roll-up, and duplicate-`trace_started` dropping. Batching under load, high-water shedding, and restart-mid-trace are still untested.
3. Migrations V1-V24 up/down round trip, `Migration.migrated_version`: **still untested.** The support migration runs `up` once via the test alias; `down` is never called.
4. `Bundle.Writer` conflict paths: **closed.** `import_test.exs:132-234` now covers skip / draft / replaced / idempotent-second-draft. The missing-transaction case (§4.4) is still untested.
5. The `Atelier.Test` helpers: **partially closed** — 20 of 33 now have real coverage (was 15 across both repos combined), but the same 5 broken ones remain unused and broken.
6. `Publish.rollback/4` cross-agent version, `break_glass/4` on a withdrawn or already-published request: **still untested.**
7. `ChangeRequests.request_changes/3` round trip: **half-closed.** A moved test sends a request back and checks the UI reflects it; nothing re-proposes afterward and checks whether it reopens the same request or creates a duplicate (§4.2).
8. The example's greeting path: unaffected by this move, unchanged.

The next round of work, if there is one, is consolidation rather than coverage: a library-owned seed with neutral names (re-hashed, since `resolver_test.exs` checks the bundle's content hash byte-for-byte), a shared setup helper built on `Atelier.Test` instead of copied ten times, test files split along `lib/` module boundaries, and the five broken helpers either fixed and used or deleted. None of that is urgent — the suite runs, passes, and covers far more than it did — but it is the difference between a test suite that documents the library and one that documents what the library used to be used for.

---

## Appendix A: what the mechanical checks found

Re-run against `bb61ba7`.

- `mix compile --force` (test env): clean, `warnings_as_errors: true`. `mix.exs` now sets `elixirc_paths(:test)` to include `test/support`, which compiles cleanly alongside `lib`.
- `mix format --check-formatted`: clean.
- `mix xref graph --format cycles --label compile-connected`: still 1 cycle, still 60 files, still the same single `(compile)` edge, `schema/trace.ex → correlation.ex`. None of the changed files sit on that edge.
- Unused-def scan (names with zero references outside their definition, across lib/test/examples/docs): `ChangeRequests.definitions_module/0` and `Web.Assistant.attached?/1` are still on this list. `Runtime.Sagents.chat_model_for/2` has dropped off it — it now has a caller in `resolver_test.exs`, though still none in production code (§1.2). (`Router.__session__/2` is referenced as an MFA tuple and is live.)
- Long functions (> 60 lines, def-to-next-def heuristic): essentially unchanged from the prior revision — `layouts.ex:574 styles/0` (543), `change_request_live.ex:351 render/1` (310), `tool_catalog_live.ex:582 render/1` (194), `chain_traces_live.ex:309 render/1` (179), `draft_edit_live.ex:733 screen/1` (168), `layouts.ex:138 shell/1` (149), `v5.ex:20 up/1` (148), `chain_show_live.ex:137 render/1` (144), `transfer_live.ex:177 render/1` (141), `v15.ex:28 up/1` (128), `chains/view.ex:139 step_modal/1` (119), `run_modal.ex:316 run_modal/1` (118), plus ~25 more between 60 and 117 lines. None of the changed files (§ header) introduced a new function in this range.
- `String.to_existing_atom` on request-derived input: unchanged — `trace_index_live.ex:144`, `run_modal.ex:75, 97, 104`, `testing_live.ex:281`, `traces.ex:95` (`String.to_integer`).
- Git-tracked build output: none. `.gitignore` files are correct.
- New: `mix precommit` alias (`compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test`) passes end to end.

## Appendix B: facade names by who calls them

Re-scanned in full over this repository (`lib/`, `test/`, `examples/hello_agent/{lib,test}`, excluding `lib/atelier.ex` itself) and the host (`ai_teammate/lib`, `ai_teammate/test`) as of `bb61ba7` / host tag `v0.2.4`. This supersedes the previous revision's lists: a fuller scan found genuine production callers among common short names an earlier substring check had scored as zero (`migrate`, `approve`, `config`, `tool`, `middleware`, `chain_step`, `run_suite`, and others below).

**Called by production code somewhere in either repository (47):**
`advance_chain agent approve approve_chain assistant_baseline build_agent bundle chain chain_step chain_step_runs chain_version chat_model config decode_export definition export_bundle flush_traces format_payload import_bundle invalidate invalidate_all invocable? middleware middleware_contract migrate observability_middleware observability_setting observability_settings observability_switches prune_traces put_prompt raw_payload required_tests_pass? reset_observability response_text run run_suite set_observability start_chain tool tool_fulfilment tool_implementation tool_problems trace trace_duration_ms traces upsert_middleware`

Two of these — `chat_model` and the underlying support for placeholder-aware `middleware` — are the new functions from this round of work (§4.1).

**Called only by this library's own test suite (140), up from a library-suite count of zero before the move:**
`activate activate_chain_version activated_version activation_history activations actor actor_label actor_labels agents anonymous_actor approve_cassette approved? archive_agent assistant_definition assistant_reply assistant_session assistant_subscribe assistant_surfaces assistant_turn attach_test_run batch blast_radius blockers blocking_cases break_glass candidate_definition captured_definition case_run_mode cassette_stale? chain_draft chain_run_traces chain_versions change_request change_request_events change_request_status change_requests change_requests_for check_tool_args child_traces children compare content_hash context_variable_list create_agent create_chain create_chain_version create_fixture create_test_case current_migration_version definition_diff definition_format_version definition_from_map definition_to_map delete_fixture discard_chain_draft discard_draft draft draft_definition draft_holder envelope envelope_findings environment environment_api_key evaluate_assertion explain_budget export_changed? export_trace fixture fixture_dependents fixture_from_interaction fixture_from_trace fixtures flapping? fork integration_case? land_envelope latest_results mcp_tools middleware_names new_definition new_definition! open_chain_draft open_draft open_envelope promote_run propose publish published_definition published_version reconcile_tools record_cassette register_environment release_from_quarantine remember_actor reorder_chain request retire_test_case review review_diff rollback run_chain run_refusal run_tool_case run_tool_suite runs save_chain_draft save_draft seed_middleware_contracts siblings stale? stale_approvals suite_estimate suite_publishable? suite_revision sweep_quarantine system_prompt system_prompt_leniently test_case test_cases test_cases_by_class test_run test_runs tool_cases tool_implementations tool_versions tools trace_event trace_events trace_kinds trace_usage undeclared_middleware_variables unfulfilled_tools unimplemented_middleware unimplemented_tools update_test_case upsert_tool version versions withdraw within_budget?`

Most of these are the product's real operations (`publish`, `open_draft`, `propose`, `break_glass`, `rollback`, `create_fixture`, …). This tier is not a dead-code finding; it is the practical effect of the test move — everything that used to be exercised only from the host's tests is now exercised only from this repository's tests instead, one hop closer to the code but still not through anything that runs in production. The library's own screens still build agents and chains by calling the context modules directly, not the facade, so the facade itself remains an interface nothing production-side actually walks through end to end.

**Called only by the host's remaining tests (9):**
`correlation_diff correlation_field correlation_names indexed_correlation_fields tool_declaration tool_output tool_output_declared? tool_variables unsatisfiable_context`

**Called by nothing in either project (54) — unchanged from the previous revision, confirming these are genuinely dead rather than an artifact of where the tests live:**
`agent! approvals assertion_kinds assertion_tiers assistant_key blocking_case? can? candidate_hash capture_traces? case_classes cassette_playable? chain_runs chains child_spec comment context_variables correlation_fields correlation_href deactivate_environment definition! definition_changed? definition_middleware definition_model definition_prompt definition_tools environments identified? inbound_key invoke_tool middleware_implementation middleware_implemented? middleware_versions migrated_version modes not_invocable overdue_quarantine permissions prompt_assembled_at_runtime? put_middleware put_model put_tools quarantine_test_case record_captured_run request_changes retry_chain serving? supports? tool_implemented? trace_timeline update_environment update_fixture valid_agent_key? valid_inbound_key? validate_assertion`

`child_spec` is framework-called. `request_changes`, `retry_chain`, `update_fixture`, `quarantine_test_case`, `comment` are real operations the library's own LiveViews perform by calling the context module directly, which is why the facade name has no caller anywhere.

## Appendix C: module → dedicated test in this repository

Fully superseded by the move. `y` means a test in this repository targets the module directly; `feature` means it is covered, but only from a feature-named file that mirrors no `lib/` module (§4.6). Roughly 150 of ~187 modules now have direct or feature-file coverage here, up from ~28 before the move — but the `n` column below is the list worth reading, because it is what the move did not reach rather than what nobody has gotten to yet.

| Module | Test | Module | Test |
|---|---|---|---|
| `Atelier` (facade) | y (exercised throughout; no dedicated file) | `Chains`, `.Runner`, `.Driver`, `.Host` | y — Runner: no two-gate chain, errored attempts pinned wrong (§4.2, §4.6) |
| `Atelier.API` | partial (boundary, readme) | `Chains.Steps` / `.Diff` | y |
| `Config` | y (+ `spend_test`) | `ChangeRequests`, `Publish` | feature (`publish_test`) — rollback cross-agent, break-glass on settled, request_changes reopen: **n** |
| `Providers` | y | `Drafts` | feature (`runs_test`, `publish_test`) |
| `Definition`, `.Diff` | y | `Resolver`, `CacheInvalidator` | feature (`resolver_test`, `publish_test`) |
| `Definition.ContextVariable` | partial (`context_test`, `screens_test`) | `Definitions` | feature (`authoring_test`, `resolver_test`) |
| `Request` (+ `fill/3`) | y | `Activations` | partial — publish/rollback covered; 0% routing not asserted (§4.2) |
| `Correlation`, `.Field`, `.Ambient` | y (host field names throughout) | `Actor` / `Actors` | n / y |
| `Correlation.Links` | y (traces_screen_test stub) | `Subject`, `Environments`, `Fixtures` | feature (`subjects_test`, `transfer_test`, `runs_test`) |
| `Files` | y | `Tests`, `.Runner`, `.Quarantine` | feature (`test_suites_test`) |
| `Bundle` | y (+ `ci_test`) | `Tests.Cassette`, `.Budget` | feature (`ci_test`) |
| `Bundle.Snapshot` | feature (`snapshot_test`) | `Tests.Assertion` | y |
| `Bundle.Writer` | feature (`import_test` conflicts, `bundle_screen_test`) | `Tests.ExUnit` | **n** |
| `Export` | partial | `Test` (566 lines) | partial: 20/33 helpers used, 13 unused, 5 broken, none tested *for itself* |
| `Migration` | feature (`import_test`, `migration_update_test`, `resolver_test`) | `Test.StubRuntime` / `.ReplayOnlyRuntime` / `.Suite` | used / used once / **n** |
| `Migration.ChainBuilder` | y | `Traces` | feature (`traces/store_test`) |
| `Migrations.V1…V24`, `Migration.migrated_version` | **n** (`up` runs once at boot; `down` never called) | `Traces.Capture` | partial (`store_test` "the Collector") |
| `Middleware` | feature (`tool_catalog_test`) | `Traces.Collector` | partial — seq/roll-up/dedupe covered; batching, shedding, restart **n** |
| `Middleware.Modules` | y | `Traces.Serializer` | partial (via `rebuild_request`) |
| `Middleware.Observability` | y (two files, both under `traces/`, neither the direct one for `Traces.Capture`) | `Traces.Timeline`, `.PayloadFormatter`, `.Redactor` | y |
| `Middleware.Registry` | **n** (only via `seed_middleware_contracts`) | `Transfer`, `.Landing`, `.Validate` | feature (`transfer_test`, `authoring_test`) |
| `Context`, `.Registry` | y / y (`publish_test`) | `Transfer.Client` | **n** |
| `Observability` | y (`ObservabilityCase`, `store_test`) | `Schema.*` (23) | **n** direct; 6 changesets via `errors_on` |
| `Tools`, `.Fulfilment`, `.Invocation` | feature (`tool_catalog_test`, `tool_experiments_test`, `publish_test`) | `Web.Paths`, `Web.Testing.Messages`, `.Stubs` | y |
| `Tools.Scaffold`, `.Modules` | y (`tools_test.exs` misnamed for Scaffold; `tools/modules_test`) | 15 LiveViews | 14 of 15 via `screens_test` (142 tests), `traces_screen_test`, `assistant_screen_test`; `TransferLive` partial (upload only) |
| `Tools.Registry`, `.Output`, `.Variable` | partial (`support_test`; `tool_variables` untested here — host only) | `Web.BundleController`, `.McpController`, `.RunsController`, `.ToolCatalogController`, `.TraceController`, `.TransferController` | y |
| `Tool` (behaviour) | partial (4 support stubs) | `Web.Assistant`, `.Layouts`, `.Files`, `Web.Testing.*` | y via screens tests |
| `TextDiff` | y (+doctest) | `Web.Router` / `Router` | y (`TestRouter` mount, `support_test`, `screens_test`) |
| `Assistant`, `.Tools`, `.Surface` | y | `Runtime.Sagents` | y (`definition_models_test`, `middleware_model_test`, `capture_order_test`, `middleware_placeholders_test`, `context_test`, `runtime/*`) — four of these are 1-4-test files that could be one `runtime/sagents_test.exs` |
| `Assistant.Baseline`, `.Context`, 11 surfaces | partial (8 of 11 via `assistant_screen_test`; agent/chain/contract surfaces **n**) | `Runtime` (behaviour), `Supervisor` | **n** / partial (started in `test_helper`) |
| `Mix.Tasks.*` (9, including the deprecated `agents.*` shims) | **n** | `Observability`, `Correlation.Links` | y |

The `n` column is now, essentially: the 24 migrations' up/down round trip, the mix tasks, `Transfer.Client`, `Atelier.Tests.ExUnit`, `Middleware.Registry`, the `Runtime` behaviour itself, `Schema.*` directly, three of eleven assistant surfaces, and `Test.Suite`. That is a much smaller and more specific list than "roughly 172 of 200 modules," and every item on it was already a named finding elsewhere in this document.
