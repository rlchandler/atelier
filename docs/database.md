# The Atelier database

20 tables, all prefixed `atelier_`, installed by `Atelier.migrate/1` into the
host's own database (optionally under a Postgres schema prefix). Primary keys
are `binary_id` UUIDs except `atelier_actors`, whose key is the host's own actor
id string.

Four clusters, largely independent of one another:

| Cluster | Tables | What it holds |
|---|---|---|
| **Definitions** | agents, agent_versions, compositions, composition_versions, version_activations | What an agent or a composition *is*, every frozen version of it, and what is live. |
| **Review** | change_requests, change_request_events, actors | The path from a draft to production, and who did what. |
| **Testing** | fixtures, test_cases, test_suite_revisions, test_runs, test_results, runs | Inputs, assertions, and every execution. |
| **Observability** | traces, events | What actually happened at the provider. |
| **Catalog & transfer** | tool_contracts, middleware_contracts, environments, environment_transfers | The model-facing contracts, and moving definitions between deployments. |

---

## Definitions

```mermaid
erDiagram
    atelier_agents ||--o{ atelier_agent_versions : "has versions"
    atelier_agents ||--o{ atelier_version_activations : "activated as"
    atelier_agent_versions ||--o{ atelier_version_activations : "live for"
    atelier_agent_versions |o--o| atelier_agent_versions : "parent_version_id"
    atelier_compositions ||--o{ atelier_composition_versions : "has versions"

    atelier_agents {
        uuid id PK
        string key UK "stable name, e.g. support"
        string name
        string description
        string origin "authored | imported | migration"
        uuid active_version_id FK "the live version"
        uuid draft_version_id FK "the one mutable version"
        string draft_held_by "who has it open"
        utc draft_held_at
        utc archived_at
    }

    atelier_agent_versions {
        uuid id PK
        uuid agent_id FK
        int version "monotonic per agent"
        string status "draft | proposed | published"
        jsonb definition "prompt, model, tools, middleware, schema"
        string content_hash "canonical hash of definition"
        int format_version
        string changelog
        uuid parent_version_id FK
        string origin "authored | transferred | imported | migration"
        string source_environment
        int source_version
        string source_hash
        utc transferred_at
        utc published_at
        string published_by
        string approved_by
    }

    atelier_compositions {
        uuid id PK
        string key UK
        string name
        string description
        string pattern "chain | graph | router | parallel_judge"
        uuid active_version_id FK
        uuid draft_version_id FK
        utc archived_at
    }

    atelier_composition_versions {
        uuid id PK
        uuid composition_id FK
        int version
        string status "draft | proposed | published"
        string pattern
        jsonb topology "nodes and edges"
        jsonb supplied "state keys the caller hands in"
        string content_hash
        string changelog
        utc published_at
        string published_by
    }

    atelier_version_activations {
        uuid id PK
        uuid agent_id FK
        uuid version_id FK
        string scope "global | a correlation field"
        string scope_id
        int percentage
        utc activated_at
        string activated_by
        utc deactivated_at
        string reason
    }
```

**A topology is nodes and edges, and its agents are a soft reference.**
`composition_versions.topology` is `%{"nodes" => [...], "edges" => [...]}`. A
node carries a generated `id` that never changes, a `label` a person reads, the
`agent_key` it runs, an `agent_version` (or `follow_live`, meaning follow the
agent's live version), and the state keys it `reads` and `writes`. An edge is
`%{"from" => id, "to" => id}` and may carry a condition. There is no foreign key
from a node to an agent — a composition can name an agent this database does not
have yet, which is what makes it transferable between environments.

**The pattern decides which topologies are legal; the engine only sees nodes and
edges.** `chain` is the pattern that reproduces a line of steps, which is what
this cluster held before compositions replaced chains: a chain's authored form is
still a list, and `Atelier.Patterns.Chain.normalise/1` turns it into a path.
`supplied` is what a run has to hand in, recorded so a later version of the same
composition is validated against the same contract rather than an empty one.

**Activations are recorded but not consulted on the read path.** `Resolver`
reads `agents.active_version_id` only. See `AUDIT.md` §4.2.

---

## Review

```mermaid
erDiagram
    atelier_agents ||--o{ atelier_change_requests : "proposed for"
    atelier_compositions ||--o{ atelier_change_requests : "proposed for"
    atelier_change_requests ||--o{ atelier_change_request_events : "audit trail"
    atelier_change_requests }o--|| atelier_agent_versions : "candidate_version_id"
    atelier_change_requests }o--o| atelier_test_runs : "test_run_id"

    atelier_change_requests {
        uuid id PK
        string subject "agent | composition"
        uuid agent_id FK
        uuid composition_id FK
        string title
        string description
        uuid candidate_version_id "the version being proposed"
        uuid base_version_id "what it is measured against"
        string target_environment
        string status "open | approved | draft | withdrawn | published"
        string author_id "an actor id"
        utc opened_at
        utc published_at
        string published_by
        bool break_glass
        string break_glass_reason
        uuid test_run_id
    }

    atelier_change_request_events {
        uuid id PK
        uuid change_request_id FK
        string type "open | comment | approve | publish | break_glass | ..."
        string actor_id
        string body
        string definition_hash "approvals bind to the hash approved"
    }

    atelier_actors {
        string id PK "the host's own actor id"
        string label "display name"
        utc last_seen_at
    }
```

`atelier_actors` has no foreign keys pointing at it. Every `*_by`, `author_id`,
and `actor_id` column across the schema is a plain string holding a host actor
id; `Atelier.Actors` resolves them to labels for display. The library never
requires an actor to have a row here.

Approvals bind to `definition_hash`: an approval recorded against one hash does
not carry to a version whose content changed afterward.

---

## Testing

```mermaid
erDiagram
    atelier_agents ||--o{ atelier_fixtures : "inputs for"
    atelier_compositions ||--o{ atelier_fixtures : "inputs for"
    atelier_fixtures ||--o{ atelier_test_cases : "case input"
    atelier_fixtures ||--o{ atelier_runs : "run input"
    atelier_agents ||--o{ atelier_test_cases : "cases for"
    atelier_agents ||--o{ atelier_test_suite_revisions : "suite of"
    atelier_agents ||--o{ atelier_test_runs : "suite run of"
    atelier_agents ||--o{ atelier_runs : "runs of"
    atelier_test_runs ||--o{ atelier_test_results : "results"
    atelier_test_cases ||--o{ atelier_test_results : "outcome per case"
    atelier_test_suite_revisions |o--o{ atelier_test_runs : "which cases existed"
    atelier_runs |o--o| atelier_runs : "parent_run_id (a composition&#39;s nodes)"

    atelier_fixtures {
        uuid id PK
        string subject "agent | tool | composition"
        uuid agent_id FK
        string tool_name
        uuid composition_id FK
        string name
        string description
        jsonb input
        string source "manual | trace"
        jsonb source_ref
    }

    atelier_test_cases {
        uuid id PK
        string subject
        uuid agent_id FK
        string tool_name
        uuid composition_id FK
        uuid fixture_id FK
        string name
        string description
        jsonb assertions "array of tiered claims"
        jsonb tool_stubs
        jsonb arguments "unused; tool args live on the fixture"
        string test_class "stubbed | integration"
        int samples
        int pass_threshold
        bool required "blocks publish when failing"
        string status "active | quarantined | retired"
        utc quarantined_at
        string quarantine_reason
        utc retired_at
        string origin
        jsonb cassette "recorded provider response"
        string cassette_model
        utc cassette_recorded_at
        bool cassette_pending_review
    }

    atelier_test_suite_revisions {
        uuid id PK
        string subject
        uuid agent_id FK
        uuid composition_id FK
        int revision
        uuid_array case_ids "which cases existed at this revision"
        string content_hash
    }

    atelier_test_runs {
        uuid id PK
        string subject
        uuid agent_id FK
        string tool_name
        uuid composition_id FK
        uuid agent_version_id "what was run"
        string definition_hash
        uuid suite_revision_id
        string target_kind
        string target_ref
        uuid_array selection
        bool partial
        utc started_at
        utc finished_at
        int total
        int passed
        int failed
        int skipped
        int required_failed
    }

    atelier_test_results {
        uuid id PK
        uuid test_run_id FK
        uuid test_case_id
        string outcome "passed | failed | skipped | not_evaluated"
        int samples_run
        int samples_passed
        jsonb assertion_results
        uuid_array run_ids "the runs this result came from"
        bool required
    }

    atelier_runs {
        uuid id PK
        string subject "agent | tool | composition"
        uuid agent_id FK
        string tool_name
        uuid composition_id FK
        string node_id "which node of the topology"
        uuid version_id "definition executed"
        string target_kind "live | draft | version | captured | composition_version"
        string target_ref
        string definition_hash
        uuid fixture_id FK
        int seq "ordering within a subject"
        string label
        uuid parent_run_id "the composition run this node belongs to"
        jsonb request "what was sent"
        jsonb response
        jsonb execution "interactions, steps, attempts, gate state"
        string mode "replay | stubbed | integration"
        string status "pending | completed | error | gated | running"
        string error
        int latency_ms
        jsonb token_usage
        float estimated_cost
        int rating
        string notes
    }
```

**`atelier_runs` is two things in one table.** A plain run is one execution of
one definition against one input. A *composition* run is a parent row whose
`execution` map holds the run's shared state and its bookkeeping — which nodes
have completed and at which visit, which were skipped and why, which gates are
approved and by whom — with each node's own run pointing back at it through
`parent_run_id` and naming itself with `node_id` and `iteration`. A node's row is
inserted to *claim* the node, which is what stops two drivers running it at once,
and then recorded into.

**The polymorphic subject pattern.** Five tables — fixtures, test_cases,
test_runs, test_suite_revisions, runs — describe something that may be an agent,
a tool, or a composition. They all carry `subject` plus exactly one of `agent_id`,
`composition_id`, or `tool_name`. `Atelier.Subject` normalises the three into one
value; `Subject.where/1` builds the matching query clause. `tool_name` is a soft
reference to `tool_contracts.name` — no foreign key, because a case may outlive
the contract it exercises.

---

## Observability

```mermaid
erDiagram
    atelier_traces ||--o{ atelier_events : "events in seq order"
    atelier_traces |o--o| atelier_traces : "parent_trace_id (delegation)"
    atelier_runs |o--o{ atelier_traces : "composition_run_id / node_run_id"

    atelier_traces {
        uuid id PK
        string agent_id "the runtime's agent id, not a FK"
        string agent_key
        uuid agent_version_id
        string kind
        string model
        string provider
        string status "running | completed | error"
        utc started_at
        utc ended_at
        int event_count
        int tool_call_count
        int interaction_count
        int dropped_count "shed under load"
        jsonb token_usage
        string error
        jsonb final_state
        bool delegated
        uuid parent_trace_id
        string delegation_call_id
        uuid composition_run_id
        uuid node_run_id
        string node_id
        int iteration
        various correlation_fields "host-declared, see below"
    }

    atelier_events {
        uuid id PK
        uuid trace_id FK
        int seq "assigned by the Collector"
        jsonb payload
        string type
    }
```

**Correlation columns are declared by the host.** `config :atelier,
correlation: [account_id: [type: :binary_id, ...], ...]` adds a real column per
field to `atelier_traces`, and `Atelier.Schema.Trace` adds a matching Ecto field
at compile time. This is why that schema module has a compile-time dependency on
`Atelier.Correlation`. `Atelier.correlation_diff/0` reports drift between the
declaration and the actual columns.

**`traces.agent_id` is a string, not a foreign key.** It is the runtime's own
per-session agent id, unrelated to `atelier_agents.id`. The link back to a
managed agent is `agent_key` and `agent_version_id`.

---

## Catalog and transfer

```mermaid
erDiagram
    atelier_environments ||--o{ atelier_environment_transfers : "moved via"

    atelier_tool_contracts {
        uuid id PK
        string name "unique with version"
        int version
        string description "what the model reads"
        jsonb inputs
        jsonb input_schema
        jsonb output
        string status "awaiting_implementation | ready | ..."
        bool side_effect_free
        jsonb sandbox_mode
        string content_hash
        string changelog
    }

    atelier_middleware_contracts {
        uuid id PK
        string name
        int version
        string description
        jsonb options "may carry {{context_variable}} placeholders"
        string status
        bool mutates_state
        string content_hash
        string changelog
    }

    atelier_environments {
        uuid id PK
        string name UK
        string label "production | staging | other"
        string base_url
        binary api_key_encrypted
        bool read_only
        int format_version
        utc last_seen_at
        bool active
    }

    atelier_environment_transfers {
        uuid id PK
        uuid environment_id FK
        string environment_name
        string direction "push | pull"
        string agent_key
        int source_version
        string content_hash
        uuid landed_version_id "the draft it became here"
        string actor_id
        string outcome
        string detail
    }
```

Contracts are versioned like definitions: a row per `(name, version)`, with a
content hash. Nothing in the database points at a contract — a definition names
a tool by string, and `Atelier.Tools` joins the two at read time.

---

## Referential integrity

Only these foreign keys are enforced by the database. Everything else is a plain
`binary_id` column, deliberately, so that rows survive the thing they point at.

| Child | Column | Parent | On delete |
|---|---|---|---|
| agent_versions | agent_id | agents | cascade |
| fixtures | agent_id | agents | cascade |
| fixtures | composition_id | compositions | cascade |
| runs | agent_id | agents | cascade |
| runs | composition_id | compositions | cascade |
| runs | fixture_id | fixtures | nilify |
| composition_versions | composition_id | compositions | cascade |
| test_cases | agent_id | agents | cascade |
| test_cases | composition_id | compositions | cascade |
| test_cases | fixture_id | fixtures | nilify |
| test_suite_revisions | agent_id | agents | cascade |
| test_suite_revisions | composition_id | compositions | cascade |
| test_runs | agent_id | agents | cascade |
| test_runs | composition_id | compositions | cascade |
| test_results | test_run_id | test_runs | cascade |
| change_requests | agent_id | agents | cascade |
| change_request_events | change_request_id | change_requests | cascade |
| version_activations | agent_id | agents | cascade |
| events | trace_id | traces | cascade |

Unenforced on purpose: `agents.active_version_id` and `draft_version_id` (a
circular reference with `agent_versions`), every `*_version_id` on change
requests and runs, `test_results.test_case_id`, `test_runs.suite_revision_id`,
all trace columns, and every actor id string.

---

## Whole-schema view

```mermaid
erDiagram
    atelier_agents ||--o{ atelier_agent_versions : ""
    atelier_agents ||--o{ atelier_version_activations : ""
    atelier_agents ||--o{ atelier_change_requests : ""
    atelier_agents ||--o{ atelier_fixtures : ""
    atelier_agents ||--o{ atelier_test_cases : ""
    atelier_agents ||--o{ atelier_test_suite_revisions : ""
    atelier_agents ||--o{ atelier_test_runs : ""
    atelier_agents ||--o{ atelier_runs : ""
    atelier_compositions ||--o{ atelier_composition_versions : ""
    atelier_compositions ||--o{ atelier_fixtures : ""
    atelier_compositions ||--o{ atelier_test_cases : ""
    atelier_compositions ||--o{ atelier_test_runs : ""
    atelier_compositions ||--o{ atelier_test_suite_revisions : ""
    atelier_compositions ||--o{ atelier_runs : ""
    atelier_compositions ||--o{ atelier_change_requests : ""
    atelier_agent_versions ||--o{ atelier_version_activations : ""
    atelier_change_requests ||--o{ atelier_change_request_events : ""
    atelier_fixtures ||--o{ atelier_test_cases : ""
    atelier_fixtures ||--o{ atelier_runs : ""
    atelier_test_runs ||--o{ atelier_test_results : ""
    atelier_test_cases ||--o{ atelier_test_results : ""
    atelier_test_suite_revisions ||--o{ atelier_test_runs : ""
    atelier_traces ||--o{ atelier_events : ""
    atelier_environments ||--o{ atelier_environment_transfers : ""
    atelier_tool_contracts ||..o{ atelier_test_cases : "by name"
    atelier_runs ||..o{ atelier_traces : "composition_run_id"
    atelier_agent_versions ||..o{ atelier_environment_transfers : "landed_version_id"
```
