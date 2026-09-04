defmodule Atelier.Context.Registry do
  @moduledoc """
  How this library asks its host which context variables an agent's call site
  can actually supply.

  A prompt may declare a variable and reference it as `{{name}}`. Whether a value
  will exist at runtime is not something the library can answer: it depends on
  what the host's builder function is handed, which is host knowledge, in host
  code, at a call site the library has never seen.

  So it asks. `available/1` is the same shape as
  `Atelier.Tools.Registry.implemented?/1`, and for the same reason — it
  turns "this definition asks for something production cannot give it" into a
  problem caught at review, rather than a blank in a prompt discovered later by
  somebody who did not write it.

      config :atelier, context_registry: MyApp.AtelierContext

  ## `:unknown` is not `[]`

  A host that has not declared anything for an agent returns `:unknown`, and
  nothing is blocked. `[]` is a *positive claim* that the site supplies nothing,
  and blocks any required variable without a default.

  The difference matters because this is an opt-in check on a gate people already
  depend on. An agent nobody has declared for is not thereby unpublishable — the
  same reasoning as `Atelier.ChangeRequests.required_tests_pass?/1`, where an
  agent with no required cases passes rather than blocks.

  ## Keeping the declaration honest

  A list here that disagrees with the call site is worse than no list: it blocks
  publishes that would have worked, or waves through ones that will blank.

  The declaration is a claim about code, and nothing in this library can check
  it — the call site is yours. Write a test on your side that builds each agent
  with a prompt referencing every name you declare, and asserts each one renders
  rather than blanking. That test is what keeps this file honest as the call
  sites change.
  """

  @doc """
  The context variable names an agent's call site supplies, or `:unknown`.

  Names only. Whether a *value* is present on a particular request is a runtime
  question and deliberately not asked here — this answers "can this ever be
  filled", which is the question a reviewer needs and the only one that can be
  answered before publishing.
  """
  @callback available(agent_key :: String.t()) :: [String.t()] | :unknown
end
