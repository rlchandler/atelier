# Changelog

## Unreleased

The first version. Not published yet: the definition format becomes a public API
the moment it is, and it should survive real use here before anyone else builds
on it.

### What it does

- **Definitions in the database.** An agent's prompt, tools, model, output
  schema, and middleware become versioned data, resolved at construction with a
  three-step fallback — database, last-known, code baseline — so a database
  problem degrades rather than taking a conversation down.
- **A drafting and testing loop.** Open a draft from the live version, edit it,
  run it against saved inputs, compare runs, rate them. Runs never execute
  tools: a tool call comes back as data to display.
- **Tool contracts as data, implementations as code.** The catalog is editable
  and versioned; behaviour stays Elixir and is reviewed as code. Publishing is
  blocked while a definition names a tool nothing implements.
- **Chains versioned as a unit,** with each step pinned to an agent version, so
  "which combination did we ship" has an answer.
- **A regression library.** Cases belong to the agent rather than a version and
  keep running against every version after. Assertions are tiered by how
  deterministic they are; flapping cases are quarantined automatically.
- **Change requests as the only path to production.** An author cannot approve
  their own; approvals bind to the definition hash they approved. Rollback needs
  no approval. Break-glass is permanently recorded.
- **Transfer between environments,** in either direction, where the strongest
  thing a transfer can do is create a draft.
- **CI that costs nothing.** Cassettes replay recorded responses, so the
  deterministic assertions run with no provider call and no key.

### Fixed before release

- **The root layout did not load the LiveView client.** Pages rendered correctly
  and did nothing — every `phx-click` inert, no error anywhere. `LiveViewTest`
  drives the LiveView process directly and never loads a browser, so a full green
  suite proved nothing about it. The layout now emits a `phx-track-static` script
  tag with a digest-resolved path, matching what a generated Phoenix root layout
  does, and a test fetches the src to prove it is actually served — a tag
  pointing at the wrong path is exactly as inert as no tag.

### Known gaps

- **Sub-agent parentage is detected but not linked.** A delegate's trace is
  identified as delegated work; which trace delegated it needs a carrier Sagents
  does not currently offer that is not persisted agent state.
- **Semantic (LLM-judge) assertions are declared and not evaluated.** They report
  "did not run" rather than passing.
- **Correlation-aware routing is not on the hot path.** Scoped and percentage
  activations are recorded and resolvable; wiring them into agent construction is
  the next piece.
