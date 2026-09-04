defmodule Atelier.Web.DraftEditLive do
  @moduledoc """
  The draft: a prompt, a model, and a set of tools — on one page, saved together.

  Those three *are* the draft, so they are edited in one place and saved by one
  button. Fixtures, runs, changes and versions are not part of a draft — they are
  the agent over time — and they were only ever siblings of it because the nav
  was one flat list. They have their own screens; the nav says which is which.

  The page still belongs to the prompt. The model and the tool selection each
  take a single line and open a modal when you want them, because a permanent
  form for either crowds out the thing you actually came to read.

  ## One working copy, one Save

  Every screen edits the same in-memory `working` definition, and the **Save
  draft** button in the top bar persists all of it. That is a fix rather than a
  refactor: before, `Save draft` sat mid-page and wrote only the form fields
  above it, while the tool toggles took effect the moment you clicked them and
  nothing on screen said which was which. Now the rule is the same everywhere —
  edits are yours until you save, and the bar that saves them is visible from
  every screen.

  ## Why one module

  Six `live_action`s rather than six modules. They share the draft, its
  permission check, the diff panel and the actions bar; splitting them would
  duplicate all four to render one card each.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actors
  alias Atelier.ChangeRequests
  alias Atelier.Definition
  alias Atelier.Definition.ContextVariable
  alias Atelier.Definition.Diff
  alias Atelier.Definitions
  alias Atelier.Drafts
  alias Atelier.Fixtures
  alias Atelier.Runs
  alias Atelier.Tests
  alias Atelier.Tests.Runner
  alias Atelier.Tools
  alias Atelier.Web.Paths
  alias Atelier.Web.Tools.Show, as: ToolsShow

  # The controls are hidden without `:draft`, so reaching this means the event
  # arrived some other way. Says what is missing rather than "forbidden": the
  # likeliest reader is a colleague who is signed in and simply not an author.
  @forbidden_note "Editing a draft needs the draft permission."

  @blank_messages [%{"role" => "user", "content" => ""}]

  @impl true
  def mount(%{"agent_key" => key}, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    actor = Atelier.Web.Router.actor_from_session(session)

    case Definitions.get_agent_by_key(key) do
      nil ->
        {:ok, assign(socket, prefix: prefix, key: key, agent: nil, page_title: key)}

      agent ->
        {:ok,
         socket
         |> assign(
           prefix: prefix,
           key: key,
           actor: actor,
           may_draft?: Atelier.Actor.can?(actor, :draft),
           proposing?: false,
           modal: nil,
           run_mode: :replay,
           fixture_name: "",
           fixture_messages: @blank_messages,
           fixture_context: %{},
           page_title: "#{heading(action)} · #{key}"
         )
         |> load(agent)
         |> maybe_auto_open_draft()}
    end
  end

  # The draft screen is the editor, not a preview: landing on it with no draft
  # open — from the "Open Draft" call-to-action or a typed URL — opens one and
  # holds it, so the reader lands in the editable draft rather than on a
  # read-only "open a draft" prompt they have to click through.
  #
  # Only on connect, never during the static mount, which must not write; and
  # only when the account may draft — otherwise the permission message stands.
  defp maybe_auto_open_draft(socket) do
    if connected?(socket) and socket.assigns.live_action == :prompt and
         is_nil(socket.assigns.draft) and socket.assigns.may_draft? do
      case Drafts.open(socket.assigns.agent, socket.assigns.actor, []) do
        {:ok, _draft} -> load(socket, Definitions.get_agent_by_key(socket.assigns.key))
        _ -> socket
      end
    else
      socket
    end
  end

  # `/:agent_key/fixtures/new` is three segments deep; every other screen is two.
  defp depth(:new_fixture), do: 3
  defp depth(_action), do: 2

  defp heading(:prompt), do: "Draft"
  defp heading(:fixtures), do: "Fixtures"
  defp heading(:new_fixture), do: "New fixture"
  defp heading(:runs), do: "Runs"

  # The nav highlights by screen. An agent's tools are a different nav item from
  # the tool catalog, so the ids differ.
  defp nav_id(:prompt), do: :draft
  defp nav_id(:new_fixture), do: :fixtures
  defp nav_id(action), do: action

  defp load(socket, agent) do
    {:ok, live} = Definitions.active_definition(agent.key) |> unwrap()
    draft = Drafts.get(agent)

    {:ok, working} =
      case draft do
        nil -> {:ok, live}
        draft -> Definition.from_map(draft.definition)
      end

    socket
    |> assign(
      agent: agent,
      draft: draft,
      live: live,
      working: working,
      holder_info: Drafts.holder(agent),
      fixtures: Fixtures.list(agent.id),
      catalog: Tools.list(),
      middleware_catalog: Atelier.Middleware.list(),
      locked_middleware:
        Atelier.Middleware.list() |> Enum.filter(& &1.locked) |> Enum.map(& &1.name),
      cases: Tests.list(agent.id),
      suite_result: nil,
      runs: Runs.list(agent.id, limit: 10),
      compare_ids: [],
      transcript: nil,
      flash_note: nil
    )
    |> assign(diff: Diff.compare(live, working))
    |> assign_tool_state()
  end

  defp unwrap({:ok, definition, _version}), do: {:ok, definition}
  defp unwrap(other), do: other

  # Recomputed wherever `working` changes, because "can this be published" has to
  # be visible while editing rather than discovered at the gate.
  defp assign_tool_state(socket) do
    working = socket.assigns.working
    catalogued = Enum.map(socket.assigns.catalog, & &1.name)

    assign(socket,
      unimplemented_middleware: Atelier.Middleware.unimplemented(working.middleware),
      unimplemented: Tools.unimplemented(working.tools),
      unfulfilled: Tools.unfulfilled(working.tools),
      uncatalogued: working.tools -- catalogued
    )
  end

  defp put_working(socket, working) do
    socket
    |> assign(working: working, diff: Diff.compare(socket.assigns.live, working))
    |> assign_tool_state()
  end

  # Whether the reader holds the draft, which is what the bar keys off: Save and
  # Discard belong to the holder, Take over to everybody else.
  defp holding?(%{draft: nil}), do: false
  defp holding?(%{holder_info: nil}), do: false
  defp holding?(%{holder_info: %{by: by}, actor: actor}), do: by == actor.id

  ## Draft lifecycle ----------------------------------------------------------

  @impl true
  def handle_event("open_draft", %{"take_over" => "true"}, socket) do
    do_open(socket, take_over: true)
  end

  def handle_event("open_draft", _params, socket), do: do_open(socket, [])

  def handle_event("save", _params, socket) do
    case socket.assigns.draft do
      nil ->
        {:noreply, assign(socket, flash_note: "Open a draft before saving.")}

      draft ->
        case Drafts.update(draft, socket.assigns.working, socket.assigns.actor) do
          {:ok, _draft} ->
            agent = Definitions.get_agent_by_key(socket.assigns.agent.key)
            {:noreply, socket |> load(agent) |> assign(flash_note: "Draft saved.")}

          {:error, :forbidden} ->
            {:noreply, assign(socket, flash_note: @forbidden_note)}
        end
    end
  end

  def handle_event("discard", _params, socket) do
    case Drafts.discard(socket.assigns.agent, socket.assigns.actor) do
      {:ok, agent} ->
        {:noreply, socket |> load(agent) |> assign(flash_note: "Draft discarded.")}

      {:error, :forbidden} ->
        {:noreply, assign(socket, flash_note: @forbidden_note)}
    end
  end

  ## Editing the definition ---------------------------------------------------

  def handle_event("change", params, socket) do
    {:noreply, put_working(socket, apply_params(socket.assigns.working, params))}
  end

  def handle_event("change_model", params, socket) do
    working = socket.assigns.working

    {:noreply, put_working(socket, %{working | model: apply_model(working.model, params)})}
  end

  def handle_event("open_modal", %{"which" => which}, socket) do
    modal =
      case which do
        "model" -> :model
        "middleware" -> :middleware
        _ -> :tools
      end

    {:noreply, assign(socket, modal: modal, flash_note: nil)}
  end

  def handle_event("close_modal", _params, socket), do: {:noreply, assign(socket, modal: nil)}

  def handle_event("toggle_middleware", %{"name" => name}, socket) do
    working = socket.assigns.working
    present = Enum.any?(working.middleware, &(middleware_name(&1) == name))

    entries =
      cond do
        # A locked entry stays. Removing it from a published definition is the
        # thing the gate refuses, and offering the click only to refuse the save
        # is a worse way to say so than not offering it.
        present and name in socket.assigns.locked_middleware ->
          working.middleware

        present ->
          Enum.reject(working.middleware, &(middleware_name(&1) == name))

        true ->
          working.middleware ++ [%{"name" => name}]
      end

    {:noreply, put_working(socket, %{working | middleware: entries})}
  end

  def handle_event("move_middleware", %{"name" => name, "direction" => direction}, socket) do
    working = socket.assigns.working
    entries = move(working.middleware, name, direction)

    {:noreply, put_working(socket, %{working | middleware: entries})}
  end

  def handle_event("toggle_tool", %{"name" => name}, socket) do
    working = socket.assigns.working

    tools =
      if name in working.tools,
        do: List.delete(working.tools, name),
        else: working.tools ++ [name]

    {:noreply, put_working(socket, %{working | tools: tools})}
  end

  def handle_event("add_context_var", %{"name" => name}, socket) do
    name = String.trim(name)
    working = socket.assigns.working

    cond do
      name == "" ->
        {:noreply, assign(socket, flash_note: "A variable needs a name.")}

      Enum.any?(working.context_variables, &(&1.name == name)) ->
        {:noreply, assign(socket, flash_note: "#{name} is already declared.")}

      true ->
        variable = ContextVariable.normalise(%{"name" => name})

        {:noreply,
         put_working(socket, %{
           working
           | context_variables: working.context_variables ++ [variable]
         })}
    end
  end

  def handle_event("remove_context_var", %{"name" => name}, socket) do
    working = socket.assigns.working
    variables = Enum.reject(working.context_variables, &(&1.name == name))

    {:noreply, put_working(socket, %{working | context_variables: variables})}
  end

  def handle_event("change_context", %{"vars" => vars}, socket) do
    working = socket.assigns.working

    variables =
      working.context_variables
      |> Enum.with_index()
      |> Enum.map(fn {variable, index} ->
        case Map.get(vars, to_string(index)) do
          nil -> variable
          attrs -> merge_variable(variable, attrs)
        end
      end)

    {:noreply, put_working(socket, %{working | context_variables: variables})}
  end

  def handle_event("change_context", _params, socket), do: {:noreply, socket}

  ## Fixtures -----------------------------------------------------------------

  def handle_event("fixture_change", params, socket) do
    {:noreply,
     assign(socket,
       fixture_name: params["name"] || "",
       fixture_messages: messages_from(params),
       fixture_context: params["context"] || %{}
     )}
  end

  def handle_event("fixture_add_message", _params, socket) do
    messages = socket.assigns.fixture_messages ++ [%{"role" => "user", "content" => ""}]

    {:noreply, assign(socket, fixture_messages: messages)}
  end

  def handle_event("fixture_remove_message", %{"index" => index}, socket) do
    messages = List.delete_at(socket.assigns.fixture_messages, String.to_integer(index))
    messages = if messages == [], do: @blank_messages, else: messages

    {:noreply, assign(socket, fixture_messages: messages)}
  end

  def handle_event("fixture_save", params, socket) do
    agent = socket.assigns.agent

    attrs = %{
      agent_id: agent.id,
      name: String.trim(params["name"] || ""),
      source: "manual",
      input: fixture_input(params)
    }

    case Fixtures.create(attrs) do
      {:ok, _fixture} ->
        {:noreply,
         push_navigate(socket, to: Paths.fixtures(socket.assigns.prefix, socket.assigns.key))}

      {:error, changeset} ->
        {:noreply, assign(socket, flash_note: fixture_error(changeset))}
    end
  end

  ## Runs ---------------------------------------------------------------------

  def handle_event("set_mode", %{"mode" => mode}, socket) do
    {:noreply, assign(socket, run_mode: String.to_existing_atom(mode))}
  end

  def handle_event("run", %{"fixture_id" => id}, socket) do
    fixture = Fixtures.get(id)
    agent = socket.assigns.agent

    {:ok, _run} =
      Runs.run(agent.id, socket.assigns.working, fixture,
        version_id: socket.assigns.draft && socket.assigns.draft.id,
        mode: socket.assigns.run_mode,
        tool_stubs: %{},
        actor: socket.assigns.actor
      )

    {:noreply,
     socket
     |> assign(runs: Runs.list(agent.id, limit: 10))
     |> assign(flash_note: "Run recorded.")}
  end

  def handle_event("show_run", %{"run_id" => id}, socket) do
    {:noreply, assign(socket, transcript: Runs.get(id))}
  end

  def handle_event("close_transcript", _params, socket),
    do: {:noreply, assign(socket, transcript: nil)}

  def handle_event("fork", %{"run_id" => id}, socket) do
    run = Runs.get(id)

    {:ok, _child} =
      Runs.fork(run, socket.assigns.working,
        version_id: socket.assigns.draft && socket.assigns.draft.id
      )

    {:noreply,
     assign(socket,
       runs: Runs.list(socket.assigns.agent.id, limit: 10),
       flash_note: "Forked from run #{run.seq}."
     )}
  end

  def handle_event("rate", %{"run_id" => id, "rating" => rating}, socket) do
    {:ok, _run} = id |> Runs.get() |> Runs.review(%{rating: String.to_integer(rating)})

    {:noreply, assign(socket, runs: Runs.list(socket.assigns.agent.id, limit: 10))}
  end

  # Two at a time. A comparison of three things is three comparisons, and a
  # screen that pretends otherwise just makes the reader do the pairing.
  def handle_event("toggle_compare", %{"run_id" => id}, socket) do
    selected =
      case socket.assigns.compare_ids do
        ids when is_list(ids) ->
          if id in ids, do: List.delete(ids, id), else: Enum.take([id | ids], 2)
      end

    {:noreply, assign(socket, compare_ids: selected)}
  end

  def handle_event("run_suite", _params, socket) do
    agent = socket.assigns.agent

    {:ok, test_run} =
      Runner.run_suite(agent.id, socket.assigns.working,
        version_id: socket.assigns.draft && socket.assigns.draft.id
      )

    {:noreply,
     socket
     |> assign(suite_result: test_run, runs: Runs.list(agent.id, limit: 10))
     |> assign(flash_note: suite_summary(test_run))}
  end

  def handle_event("promote", %{"run_id" => id}, socket) do
    run = Runs.get(id)
    agent = socket.assigns.agent

    attrs = %{
      name: "case from run #{run.seq}",
      # The cheapest assertion that says something true, as a starting point.
      # A case with no assertions cannot be saved, and guessing at a richer one
      # would be putting words in the author's mouth about what mattered.
      assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
    }

    case Tests.promote_run(run, attrs) do
      {:ok, _case} ->
        {:noreply,
         assign(socket,
           cases: Tests.list(agent.id),
           flash_note:
             "Promoted run #{run.seq} to a case — add assertions to make it say something."
         )}

      {:error, _changeset} ->
        {:noreply, assign(socket, flash_note: "Could not promote that run.")}
    end
  end

  ## Proposing ----------------------------------------------------------------

  def handle_event("toggle_propose", _params, socket) do
    {:noreply, assign(socket, proposing?: not socket.assigns.proposing?, flash_note: nil)}
  end

  def handle_event("propose", %{"title" => title}, socket) do
    agent = Definitions.get_agent_by_key(socket.assigns.agent.key)

    case ChangeRequests.open(agent, socket.assigns.actor, %{title: title}) do
      {:ok, change_request} ->
        # The suite result the draft was last checked against becomes the
        # request's evidence, so a reviewer sees what was verified rather than
        # having to take it on trust.
        if socket.assigns.suite_result do
          {:ok, _} =
            ChangeRequests.attach_test_run(change_request, socket.assigns.suite_result.id)
        end

        {:noreply,
         assign(socket,
           proposing?: false,
           modal: nil,
           run_mode: :replay,
           flash_note: "Opened a change request. Somebody else has to approve it before it ships."
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket, flash_note: "Could not open a change request: #{inspect(reason)}")}
    end
  end

  ## Helpers ------------------------------------------------------------------

  # Only fields the screens edit. A definition has more in it than this, and
  # silently rewriting the parts no form shows would lose them.
  defp apply_params(definition, params) do
    %{
      definition
      | system_prompt: params["system_prompt"] || definition.system_prompt,
        model: apply_model(definition.model, params)
    }
  end

  defp apply_model(model, params) do
    model
    |> maybe_put("provider", params["provider"])
    |> maybe_put("model", params["model"])
    |> put_temperature(params["temperature"])
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp put_temperature(map, nil), do: map
  defp put_temperature(map, ""), do: Map.delete(map, "temperature")

  defp put_temperature(map, raw) do
    case Float.parse(raw) do
      {value, _} -> Map.put(map, "temperature", value)
      :error -> map
    end
  end

  # The name is not editable here: it is what the prompt references, so renaming
  # it silently would break the interpolation the author is looking at.
  defp merge_variable(variable, attrs) do
    ContextVariable.normalise(%{
      "name" => variable.name,
      "description" => blank_to_nil(attrs["description"]),
      "source" => blank_to_nil(attrs["source"]),
      "type" => attrs["type"] || to_string(variable.type),
      "required" => attrs["required"] == "true",
      "default" => blank_to_nil(attrs["default"])
    })
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # Form params arrive as %{"0" => %{...}}; the index order is what the author
  # sees, so it is restored rather than trusted to map ordering.
  defp messages_from(%{"messages" => messages}) when is_map(messages) do
    messages
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, message} ->
      %{"role" => message["role"] || "user", "content" => message["content"] || ""}
    end)
  end

  defp messages_from(_params), do: @blank_messages

  # Messages and context. Tools are not a fixture's business: the agent's own
  # selection decides those.
  defp fixture_input(params) do
    messages =
      params
      |> messages_from()
      |> Enum.reject(&(String.trim(&1["content"]) == ""))

    context =
      (params["context"] || %{})
      |> Enum.reject(fn {_name, value} -> value in [nil, ""] end)
      |> Map.new()

    # No tools. A hand-authored fixture describes an *input*, and which tools the
    # agent offers is the agent's business — `Atelier.Request` resolves them
    # from the definition. A fixture captured from a real interaction does carry
    # them, so that a replay offers what was offered then.
    %{"messages" => messages, "context" => context}
    |> put_state("todos", params["todos"])
    |> put_state("metadata", params["metadata"])
  end

  # `todos` and `metadata` matter once real middleware runs: TodoList reads the
  # first, and an agent whose behaviour depends on metadata a middleware wrote
  # cannot be reproduced without the second. Behind a disclosure on the form,
  # because most fixtures will not use them and they should not crowd the
  # messages.
  defp put_state(input, _key, nil), do: input
  defp put_state(input, _key, ""), do: input

  defp put_state(input, key, raw) do
    case Jason.decode(raw) do
      {:ok, value} -> Map.put(input, key, value)
      {:error, _} -> input
    end
  end

  # The changeset's own words, not a generic "invalid" — a form that will not
  # save and will not say why is the worst possible outcome here.
  defp fixture_error(changeset) do
    changeset.errors
    |> Enum.map(fn {field, {message, _}} -> "#{field} #{message}" end)
    |> Enum.join("; ")
  end

  defp do_open(socket, opts) do
    case Drafts.open(socket.assigns.agent, socket.assigns.actor, opts) do
      {:ok, _draft} ->
        agent = Definitions.get_agent_by_key(socket.assigns.agent.key)
        {:noreply, load(socket, agent)}

      {:error, {:held_by, who}} ->
        {:noreply, assign(socket, flash_note: "#{Actors.label(who)} already has a draft open.")}

      {:error, :forbidden} ->
        {:noreply, assign(socket, flash_note: @forbidden_note)}
    end
  end

  # Two selected runs, oldest first so the diff reads forwards.
  defp comparison(runs, [_, _] = ids) do
    case Enum.filter(runs, &(&1.id in ids)) |> Enum.sort_by(& &1.seq) do
      [base, candidate] -> Runs.compare(base, candidate)
      _ -> nil
    end
  end

  defp comparison(_runs, _ids), do: nil

  defp suite_summary(test_run) do
    base = "#{test_run.passed}/#{test_run.total} passed"

    if test_run.required_failed > 0,
      do: base <> " — #{test_run.required_failed} required failing, so this cannot be published.",
      else: base <> "."
  end

  defp case_name(cases, id) do
    case Enum.find(cases, &(&1.id == id)) do
      nil -> "(retired case)"
      test_case -> test_case.name
    end
  end

  defp outcome_class("pass"), do: "ok"
  defp outcome_class("fail"), do: "err"
  defp outcome_class(_), do: "warn"

  defp marker(:eq), do: "  "
  defp marker(:del), do: "- "
  defp marker(:ins), do: "+ "

  # In the definition's order rather than the catalog's: the order an agent lists
  # its tools in is the order somebody chose.
  defp selected_contracts(catalog, names) do
    by_name = Map.new(catalog, &{&1.name, &1})

    names |> Enum.map(&Map.get(by_name, &1)) |> Enum.reject(&is_nil/1)
  end

  defp uncatalogued_tools(catalog, names), do: names -- Enum.map(catalog, & &1.name)

  # "Grok (grok-4-3)" — the provider as a person would say it, the model as it is
  # actually spelled. One line, because that is all it needs until you change it.
  defp model_line(%{} = model) do
    provider = model["provider"]
    name = model["model"]
    temperature = model["temperature"]

    base =
      case {provider, name} do
        {nil, nil} -> "not set"
        {nil, name} -> name
        {provider, nil} -> String.capitalize(provider)
        {provider, name} -> "#{String.capitalize(provider)} (#{name})"
      end

    if temperature, do: base <> " · temperature #{temperature}", else: base
  end

  defp model_line(_model), do: "not set"

  defp run_modes do
    [
      {:replay, "Replay — one call, no agent"},
      {:stubbed, "Run the agent, tools stubbed"},
      {:integration, "Run the agent, tools for real"}
    ]
  end

  # Offered only when it could actually be used: the adapter must serve it, and
  # for integration the person must be allowed and the tools must be runnable.
  # A radio you can pick and then be refused for is a worse way to say no.
  defp offered?(mode, assigns) do
    Atelier.Runtime.supports?(mode) and
      (mode != :integration or
         Atelier.Runs.refuse(assigns.working, :integration, actor: assigns.actor) == nil)
  end

  defp integration_refusal(assigns),
    do: Atelier.Runs.refuse(assigns.working, :integration, actor: assigns.actor)

  defp mode_note(:replay),
    do:
      "One request to the model and one response. No middleware, no second turn, " <>
        "and nothing executed — the cheapest way to see what a prompt does."

  defp mode_note(:stubbed),
    do:
      "The real agent, with its middleware and as many turns as it takes. Every " <>
        "tool call is answered from the case's stubs rather than executed, so " <>
        "nothing happens outside this page."

  defp mode_note(:integration),
    do:
      "The real agent, executing its tools for real. Only tools that are " <>
        "read-only or declare a sandbox can run at all."

  defp middleware_name(entry),
    do: entry |> List.wrap() |> Atelier.Middleware.names() |> List.first()

  # `before_model` runs in order and `after_model` in reverse, so this list is a
  # sequence rather than a set and moving an entry changes behaviour.
  defp move(entries, name, direction) do
    case Enum.find_index(entries, &(middleware_name(&1) == name)) do
      nil ->
        entries

      index ->
        target = if direction == "up", do: index - 1, else: index + 1

        if target < 0 or target >= length(entries) do
          entries
        else
          entry = Enum.at(entries, index)

          entries |> List.delete_at(index) |> List.insert_at(target, entry)
        end
    end
  end

  defp message_count(%{input: %{"messages" => messages}}) when is_list(messages),
    do: length(messages)

  defp message_count(_fixture), do: 0

  ## Render -------------------------------------------------------------------

  @impl true
  def render(%{agent: nil} = assigns) do
    ~H"""
    <.shell title={@key} prefix={@prefix} active={:agents}>
      <div class="ab-card">
        <p class="ab-empty">No agent with that key has been adopted.</p>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      title={heading(@live_action)}
      prefix={@prefix}
      agent_key={@key}
      active={nav_id(@live_action)}
      diff={@diff}
      draft?={not is_nil(@draft)}
      draft_scoped
    >
      <:breadcrumb>
        <a href={Paths.index(@prefix)}>Agents</a> /
        <a href={Paths.agent(@prefix, @key)}>{agent_display_name(@key)}</a> / {heading(@live_action)}
      </:breadcrumb>

      <:actions>
        <span :if={@draft && @holder_info && not holding?(assigns)} class="ab-mono ab-held">
          held by {Actors.label(@holder_info.by)}
        </span>

        <button :if={is_nil(@draft) && @may_draft?} phx-click="open_draft" class="ab-primary">
          Open a draft
        </button>

        <button
          :if={@draft && @may_draft? && not holding?(assigns)}
          phx-click="open_draft"
          phx-value-take_over="true"
        >
          Take over
        </button>

        <button :if={@draft && @may_draft? && holding?(assigns)} phx-click="save" class="ab-primary">
          Save draft
        </button>

        <button :if={@draft && @may_draft? && holding?(assigns)} phx-click="toggle_propose">
          Open a change request
        </button>

        <button :if={@draft && @may_draft? && holding?(assigns)} phx-click="discard" class="ab-danger">
          Discard
        </button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <.runtime_prompt_notice definition={@live} />

      <div :if={@proposing?} class="ab-card">
        <h2>Open a change request</h2>
        <p>
          Publishing goes through a change request, and somebody other than you has
          to approve it. There is no direct publish, deliberately.
        </p>
        <form phx-submit="propose" class="ab-row">
          <input name="title" placeholder="What this change does" required />
          <button type="submit" class="ab-primary">Open it</button>
        </form>
      </div>

      <%!-- The prompt screen auto-opens a draft for anyone who may draft, so its
            only no-draft state is the permission message. Fixtures and Runs still
            explain that opening one copies the live version. --%>
      <div :if={is_nil(@draft) and not (@may_draft? and @live_action == :prompt)} class="ab-card">
        <p :if={@may_draft?} class="ab-empty">
          No draft open. Opening one copies the live version; the live version is
          untouched until something is published, and nothing here can publish.
        </p>
        <p :if={not @may_draft?} class="ab-empty">
          No draft open, and your account cannot open one. Editing an agent needs
          the draft permission.
        </p>
      </div>

      {screen(assigns)}

      <.transcript_modal :if={@transcript} run={@transcript} />
      <.model_modal :if={@modal == :model} working={@working} />
      <.middleware_modal
        :if={@modal == :middleware}
        working={@working}
        catalog={@middleware_catalog}
      />
      <.tools_modal :if={@modal == :tools} working={@working} catalog={@catalog} prefix={@prefix} />
    </.shell>
    """
  end

  defp screen(%{live_action: :prompt} = assigns) do
    ~H"""
    <div class="ab-card">
      <div class="ab-facet">
        <span class="ab-facet-label">Model</span>
        <span class="ab-mono">{model_line(@working.model)}</span>
        <button :if={@may_draft? && @draft} phx-click="open_modal" phx-value-which="model">
          Change
        </button>
      </div>

      <div class="ab-facet" style="margin-top:.6rem">
        <span class="ab-facet-label">Tools</span>
        <span :if={@working.tools == []} class="ab-empty">none</span>
        <span :for={tool <- @working.tools} class="ab-facet-tool">
          <a class="ab-mono" href={Paths.tool(@prefix, tool)}>{tool}</a>
          <span :if={tool in @unimplemented} class="ab-pill err">no implementation</span>
          <span :if={tool in @unfulfilled} class="ab-pill err">code does not match</span>
        </span>
        <button :if={@may_draft? && @draft} phx-click="open_modal" phx-value-which="tools">
          Change
        </button>
      </div>

      <div class="ab-facet" style="margin-top:.6rem">
        <span class="ab-facet-label">Middleware</span>
        <span :if={@working.middleware == []} class="ab-empty">none</span>
        <span :for={entry <- @working.middleware} class="ab-facet-tool">
          <span class="ab-mono">{middleware_name(entry)}</span>
          <span :if={middleware_name(entry) in @unimplemented_middleware} class="ab-pill err">
            not implemented
          </span>
        </span>
        <button :if={@may_draft? && @draft} phx-click="open_modal" phx-value-which="middleware">
          Change
        </button>
      </div>

      <p :if={@uncatalogued != []} class="ab-empty">
        Named but not in the catalog: <span class="ab-mono">{Enum.join(@uncatalogued, ", ")}</span>
      </p>
    </div>

    <form :if={@draft && @may_draft?} phx-change="change">
      <div class="ab-card">
        <textarea name="system_prompt" rows="24" class="ab-prompt">{@working.system_prompt}</textarea>
      </div>
    </form>

    <div :if={is_nil(@draft) || not @may_draft?} class="ab-card">
      <pre>{@working.system_prompt}</pre>
    </div>

    <div class="ab-card">
      <h2>Context variables</h2>
      <p class="ab-desc">
        What this prompt may reference. A required variable with no default that
        the call site cannot supply blocks publishing, rather than rendering blank
        in production.
      </p>

      <p :if={@working.context_variables == []} class="ab-empty">
        None declared. The prompt above is sent exactly as written.
      </p>

      <form :if={@working.context_variables != []} phx-change="change_context">
        <div :for={{variable, index} <- Enum.with_index(@working.context_variables)} class="ab-var">
          <div class="ab-item-head">
            <span class="ab-mono ab-var-name">{"{{" <> variable.name <> "}}"}</span>
            <span :if={variable.required} class="ab-pill warn">required</span>
            <button
              :if={@may_draft? && @draft}
              type="button"
              phx-click="remove_context_var"
              phx-value-name={variable.name}
              class="ab-danger"
            >
              Remove
            </button>
          </div>

          <dl class="ab-kv">
            <dt>Type</dt>
            <dd>
              <select name={"vars[#{index}][type]"} disabled={not @may_draft? || is_nil(@draft)}>
                <option
                  :for={type <- ~w(string integer float boolean map list)}
                  value={type}
                  selected={to_string(variable.type) == type}
                >
                  {type}
                </option>
              </select>
            </dd>
            <dt>Required</dt>
            <dd>
              <input type="hidden" name={"vars[#{index}][required]"} value="false" />
              <input
                type="checkbox"
                name={"vars[#{index}][required]"}
                value="true"
                checked={variable.required}
                disabled={not @may_draft? || is_nil(@draft)}
              />
            </dd>
            <dt>Default</dt>
            <dd>
              <input
                name={"vars[#{index}][default]"}
                value={variable.default}
                placeholder="none"
                disabled={not @may_draft? || is_nil(@draft)}
              />
            </dd>
            <dt>Description</dt>
            <dd>
              <input
                name={"vars[#{index}][description]"}
                value={variable.description}
                placeholder="what this is for"
                disabled={not @may_draft? || is_nil(@draft)}
              />
            </dd>
            <dt>Source</dt>
            <dd>
              <input
                name={"vars[#{index}][source]"}
                value={variable.source}
                placeholder="where the runtime fills it from"
                disabled={not @may_draft? || is_nil(@draft)}
              />
            </dd>
          </dl>
        </div>
      </form>

      <form :if={@draft && @may_draft?} phx-submit="add_context_var" class="ab-row">
        <input name="name" placeholder="Variable name" required />
        <button type="submit">Declare a variable</button>
      </form>
    </div>
    """
  end

  defp screen(%{live_action: :fixtures} = assigns) do
    ~H"""
    <div class="ab-card">
      <p class="ab-desc">
        A saved input — messages, context values, and any starting state — so a
        version can be run against the same question every time. Which tools an
        agent offers comes from the agent; what a tool returns comes from the
        case that stubs it.
      </p>

      <div class="ab-facet" style="margin-bottom:.9rem">
        <span class="ab-facet-label">Mode</span>
        <label :for={{mode, label} <- run_modes()} class="ab-check">
          <input
            type="radio"
            name="run_mode"
            checked={@run_mode == mode}
            disabled={not offered?(mode, assigns)}
            phx-click="set_mode"
            phx-value-mode={mode}
          />
          <span>{label}</span>
        </label>
      </div>

      <p class="ab-desc">{mode_note(@run_mode)}</p>

      <p :if={integration_refusal(assigns)} class="ab-pill err">
        {integration_refusal(assigns)}
      </p>

      <p :if={@fixtures == []} class="ab-empty">No fixtures yet.</p>

      <ul :if={@fixtures != []} class="ab-items">
        <li :for={fixture <- @fixtures}>
          <span class="ab-item-head">
            <strong>{fixture.name}</strong>
            <span class="ab-pill mute">{fixture.source}</span>
            <span class="ab-pill mute">{message_count(fixture)} message(s)</span>
            <button phx-click="run" phx-value-fixture_id={fixture.id} class="ab-primary">Run</button>
          </span>
          <span :if={fixture.description} class="ab-desc">{fixture.description}</span>
        </li>
      </ul>

      <p><a href={Paths.new_fixture(@prefix, @key)} class="ab-button ab-primary">Create Fixture</a></p>
    </div>
    """
  end

  defp screen(%{live_action: :new_fixture} = assigns) do
    ~H"""
    <form phx-change="fixture_change" phx-submit="fixture_save">
      <div class="ab-card">
        <h2>Name</h2>
        <input name="name" value={@fixture_name} placeholder="What this input is" required />
      </div>

      <div class="ab-card">
        <h2>Messages</h2>
        <p class="ab-desc">
          The conversation this is run against — more than one turn, when what you
          are testing only shows up after a few.
        </p>

        <div :for={{message, index} <- Enum.with_index(@fixture_messages)} class="ab-var">
          <div class="ab-item-head">
            <select name={"messages[#{index}][role]"}>
              <option
                :for={role <- ~w(user assistant system)}
                value={role}
                selected={message["role"] == role}
              >
                {role}
              </option>
            </select>
            <button
              type="button"
              phx-click="fixture_remove_message"
              phx-value-index={index}
              class="ab-danger"
            >
              Remove
            </button>
          </div>
          <textarea name={"messages[#{index}][content]"} rows="3" placeholder="What is said">{message["content"]}</textarea>
        </div>

        <button type="button" phx-click="fixture_add_message">Add a message</button>
      </div>

      <div class="ab-card">
        <h2>Context</h2>
        <p :if={@working.context_variables == []} class="ab-empty">
          This agent declares no context variables.
        </p>

        <dl :if={@working.context_variables != []} class="ab-kv">
          <%= for variable <- @working.context_variables do %>
            <dt>
              <span class="ab-mono">{variable.name}</span>
              <span :if={variable.required} class="ab-pill warn">required</span>
            </dt>
            <dd>
              <input
                name={"context[#{variable.name}]"}
                value={Map.get(@fixture_context, variable.name) || variable.default}
                required={variable.required and is_nil(variable.default)}
              />
              <div :if={variable.description || variable.source} class="ab-desc">
                {variable.description}
                <span :if={variable.source} class="ab-mono">· from {variable.source}</span>
              </div>
            </dd>
          <% end %>
        </dl>
      </div>

      <div class="ab-card">
        <h2>State</h2>
        <p class="ab-desc">
          What the agent is treated as already carrying. Most fixtures need none of
          this; it matters when a middleware reads it — TodoList reads todos, and
          an agent whose behaviour turns on metadata another middleware wrote
          cannot be reproduced without it.
        </p>
        <dl class="ab-kv">
          <dt>Todos</dt>
          <dd>
            <textarea name="todos" rows="2" placeholder={~s([{"content": "…", "status": "pending"}])}></textarea>
          </dd>
          <dt>Metadata</dt>
          <dd>
            <textarea name="metadata" rows="2" placeholder={~s({"conversation_title": "…"})}></textarea>
          </dd>
        </dl>
      </div>

      <div class="ab-card">
        <h2>Tools</h2>
        <p :if={@working.tools == []} class="ab-empty">This agent offers no tools.</p>

        <div :for={tool <- selected_contracts(@catalog, @working.tools)}>
          <ToolsShow.contract contract={tool} href={Paths.tool(@prefix, tool.name)} />
        </div>

        <p :if={uncatalogued_tools(@catalog, @working.tools) != []} class="ab-empty">
          Named but not in the catalog:
          <span class="ab-mono">{Enum.join(uncatalogued_tools(@catalog, @working.tools), ", ")}</span>
        </p>
      </div>

      <div class="ab-row">
        <button type="submit" class="ab-primary">Save fixture</button>
        <a href={Paths.fixtures(@prefix, @key)}>Cancel</a>
      </div>
    </form>
    """
  end

  defp screen(%{live_action: :runs} = assigns) do
    ~H"""
    <div class="ab-card">
      <h2>Test cases</h2>
      <p :if={@cases == []} class="ab-empty">
        No cases yet. Promote a run below to start one — a library accumulates from
        work already happening, not from a separate authoring session.
      </p>

      <ul :if={@cases != []} class="ab-items">
        <li :for={test_case <- @cases}>
          <span class="ab-item-head">
            <strong>{test_case.name}</strong>
            <span :if={test_case.required} class="ab-pill err">required</span>
            <span :if={test_case.status == "quarantined"} class="ab-pill warn">quarantined</span>
          </span>
          <span class="ab-desc ab-mono">
            {length(test_case.assertions)} assertions · {test_case.samples} sample(s), passes at {test_case.pass_threshold}
          </span>
        </li>
      </ul>

      <button :if={@cases != []} phx-click="run_suite">Run the suite against this draft</button>
    </div>

    <div :if={@suite_result} class="ab-card ab-scroll">
      <h2>Suite result</h2>
      <dl class="ab-kv">
        <dt>Outcome</dt>
        <dd>
          <span class={"ab-pill #{if @suite_result.required_failed == 0, do: "ok", else: "err"}"}>
            {@suite_result.passed}/{@suite_result.total} passed
          </span>
          <span :if={@suite_result.required_failed > 0} class="ab-pill err">
            {@suite_result.required_failed} required failing — cannot publish
          </span>
          <span :if={@suite_result.skipped > 0} class="ab-pill warn">
            {@suite_result.skipped} skipped
          </span>
        </dd>
      </dl>

      <table>
        <thead>
          <tr>
            <th>Case</th>
            <th>Outcome</th>
            <th>Samples</th>
            <th>Why</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={result <- @suite_result.results}>
            <td>{case_name(@cases, result.test_case_id)}</td>
            <td>
              <span class={"ab-pill #{outcome_class(result.outcome)}"}>{result.outcome}</span>
              <span :if={result.required} class="ab-pill err">required</span>
            </td>
            <td class="ab-mono">{result.samples_passed}/{result.samples_run}</td>
            <td>
              <div :for={assertion <- result.assertion_results}>
                <span class="ab-mono">{assertion["tier"]}/{assertion["kind"]}</span>
                — {assertion["detail"]}
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>

    <div :if={comparison(@runs, @compare_ids)} class="ab-card">
      <h2>Comparing</h2>
      {render_comparison(%{comparison: comparison(@runs, @compare_ids)})}
    </div>

    <div :if={@runs == []} class="ab-card">
      <p class="ab-empty">
        No runs yet. Run this draft against a fixture from the
        <a href={Paths.fixtures(@prefix, @key)}>fixtures page</a>.
      </p>
    </div>

    <div :if={@runs != []} class="ab-card ab-scroll">
      <h2>Recent runs</h2>
      <table>
        <thead>
          <tr>
            <th>#</th>
            <th>Label</th>
            <th>Status</th>
            <th>Latency</th>
            <th>Rating</th>
            <th>Response</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={run <- @runs}>
            <td class="ab-mono">
              {run.seq}
              <span :if={run.parent_run_id} class="ab-pill mute">fork</span>
            </td>
            <td>{run.label}</td>
            <td>
              <span class={"ab-pill #{if run.status == "completed", do: "ok", else: "err"}"}>
                {run.status}
              </span>
            </td>
            <td class="ab-mono">{run.latency_ms && "#{run.latency_ms}ms"}</td>
            <td class="ab-mono">
              <button
                :for={n <- 1..5}
                phx-click="rate"
                phx-value-run_id={run.id}
                phx-value-rating={n}
                class="ab-star"
              >
                {if run.rating && run.rating >= n, do: "★", else: "☆"}
              </button>
            </td>
            <td>
              <span class="ab-clamp" title={run.error || Atelier.Schema.Run.response_text(run)}>
                {run.error || String.slice(Atelier.Schema.Run.response_text(run), 0, 200)}
              </span>
              <span :if={turn_count(run) > 1} class="ab-pill mute">{turn_count(run)} turns</span>
            </td>
            <td>
              <span class="ab-row">
                <button phx-click="show_run" phx-value-run_id={run.id}>Transcript</button>
                <button phx-click="fork" phx-value-run_id={run.id}>Fork</button>
                <button phx-click="promote" phx-value-run_id={run.id}>Make a case</button>
                <button phx-click="toggle_compare" phx-value-run_id={run.id}>
                  {if run.id in @compare_ids, do: "Selected", else: "Compare"}
                </button>
              </span>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  # The model and the tool selection, as modals. Each is the same editing surface
  # the standalone screens had; what changed is that neither takes the page when
  # you are not using it.
  defp model_modal(assigns) do
    ~H"""
    <.modal title="Model">
      <%!-- Its own event, not the prompt form's: two forms answering to one name
            is ambiguous to read and ambiguous to test. --%>
      <form phx-change="change_model">
        <dl class="ab-kv">
          <dt>Provider</dt>
          <dd><input name="provider" value={@working.model["provider"]} /></dd>
          <dt>Model</dt>
          <dd><input name="model" value={@working.model["model"]} /></dd>
          <dt>Temperature</dt>
          <dd><input name="temperature" value={@working.model["temperature"]} /></dd>
        </dl>
      </form>

      <p class="ab-desc">
        Changes land in the draft as you type. Save draft keeps them.
      </p>

      <:footer>
        <button type="button" phx-click="close_modal" class="ab-primary">Done</button>
      </:footer>
    </.modal>
    """
  end

  # The whole run, in order. "Why did it do that" is the question an experiment
  # exists to answer, and the answer is in the turns rather than in the last
  # message — which is all the runs table has room to show.
  defp transcript_modal(assigns) do
    ~H"""
    <.modal title="Transcript" on_close="close_transcript">
      <dl class="ab-kv">
        <dt>Mode</dt>
        <dd>
          <span class="ab-pill mute">{execution(@run)["mode"]}</span>
          <span :if={execution(@run)["stubbed_tools"] != []} class="ab-pill warn">
            stubbed: {Enum.join(execution(@run)["stubbed_tools"], ", ")}
          </span>
        </dd>
        <dt :if={execution(@run)["middleware"] != []}>Middleware</dt>
        <dd :if={execution(@run)["middleware"] != []} class="ab-mono ab-desc">
          {Enum.join(execution(@run)["middleware"], ", ")}
        </dd>
      </dl>

      <p :if={interactions(@run) == []} class="ab-empty">
        Nothing recorded — this run predates the transcript, or it never reached
        the model.
      </p>

      <div :for={{turn, index} <- Enum.with_index(interactions(@run), 1)} class="ab-var">
        <div class="ab-item-head">
          <span class="ab-facet-label">Turn {index}</span>
        </div>

        <p :if={content(turn) != ""} class="ab-desc">{content(turn)}</p>

        <div :for={call <- turn["tool_calls"] || []} class="ab-desc">
          <span class="ab-mono">→ {call["name"]}</span>
          <span class="ab-mono">{Jason.encode!(call["arguments"] || %{})}</span>
        </div>

        <div :for={result <- turn["tool_results"] || []} class="ab-desc">
          <span class={"ab-pill #{if result["is_error"], do: "err", else: "ok"}"}>
            ← {result["name"]}
          </span>
          <span class="ab-mono ab-clamp" title={result["content"]}>{result["content"]}</span>
        </div>
      </div>

      <:footer>
        <button type="button" phx-click="close_transcript" class="ab-primary">Done</button>
      </:footer>
    </.modal>
    """
  end

  defp execution(%{execution: execution}) when is_map(execution), do: execution
  defp execution(_run), do: %{"mode" => "replay", "middleware" => [], "stubbed_tools" => []}

  defp interactions(run), do: execution(run)["interactions"] || []

  defp content(turn), do: get_in(turn, ["response", "content"]) || ""

  defp turn_count(run), do: length(interactions(run))

  defp middleware_modal(assigns) do
    ~H"""
    <.modal title="Middleware">
      <p class="ab-desc">
        Runs on every turn and can rewrite what the next one sees. Order matters:
        <span class="ab-mono">before_model</span>
        runs top to bottom and <span class="ab-mono">after_model</span> bottom to top.
      </p>

      <p :if={@catalog == []} class="ab-empty">
        No middleware contracts yet. They are seeded from what this application
        registers.
      </p>

      <ul :if={@catalog != []} class="ab-items ab-divided">
        <li :for={contract <- @catalog}>
          <span class="ab-item-head">
            <label class="ab-check">
              <input
                type="checkbox"
                checked={selected?(@working, contract.name)}
                disabled={contract.locked}
                phx-click="toggle_middleware"
                phx-value-name={contract.name}
              />
              <span class="ab-mono">{contract.name}</span>
            </label>
            <span :if={contract.locked} class="ab-pill err">always on</span>
            <span :if={contract.mutates_state} class="ab-pill warn">changes state</span>
            <span :if={contract.status != "ready"} class="ab-pill err">not implemented</span>

            <span :if={selected?(@working, contract.name)} class="ab-row">
              <button
                type="button"
                phx-click="move_middleware"
                phx-value-name={contract.name}
                phx-value-direction="up"
              >
                ↑
              </button>
              <button
                type="button"
                phx-click="move_middleware"
                phx-value-name={contract.name}
                phx-value-direction="down"
              >
                ↓
              </button>
            </span>
          </span>
          <span class="ab-desc">{contract.description}</span>
        </li>
      </ul>

      <:footer>
        <button type="button" phx-click="close_modal" class="ab-primary">Done</button>
      </:footer>
    </.modal>
    """
  end

  defp selected?(working, name),
    do: Enum.any?(working.middleware, &(middleware_name(&1) == name))

  defp tools_modal(assigns) do
    ~H"""
    <.modal title="Tools">
      <p :if={@catalog == []} class="ab-empty">
        The tool catalog is empty. Contracts are authored on the
        <a href={Paths.tools(@prefix)}>tools page</a>.
      </p>

      <ul :if={@catalog != []} class="ab-items">
        <li :for={contract <- @catalog}>
          <span class="ab-item-head">
            <label class="ab-check">
              <input
                type="checkbox"
                checked={contract.name in @working.tools}
                phx-click="toggle_tool"
                phx-value-name={contract.name}
              />
              <span class="ab-mono">{contract.name}</span>
            </label>
            <span :if={contract.status == "awaiting_implementation"} class="ab-pill err">
              no implementation
            </span>
            <span :if={contract.status == "contract_unfulfilled"} class="ab-pill err">
              code does not match
            </span>
            <span :if={!contract.side_effect_free} class="ab-pill warn">has effects</span>
          </span>
          <span class="ab-desc">{contract.description}</span>
        </li>
      </ul>

      <:footer>
        <button type="button" phx-click="close_modal" class="ab-primary">Done</button>
      </:footer>
    </.modal>
    """
  end

  defp render_comparison(assigns) do
    ~H"""
    <p :if={@comparison["same_definition"]} class="ab-empty">
      Same definition and same input — this is a spread of samples, not a change.
    </p>

    <dl class="ab-kv">
      <dt>Latency</dt>
      <dd class="ab-mono">
        {@comparison["latency"]["from"]}ms &rarr; {@comparison["latency"]["to"]}ms
      </dd>
      <dt>Lines</dt>
      <dd class="ab-mono">
        +{@comparison["response_summary"].added} &minus;{@comparison["response_summary"].removed}
      </dd>
    </dl>

    <div :if={@comparison["request"] != []}>
      <h2>Request</h2>
      <ul class="ab-mono">
        <li :for={change <- @comparison["request"]}>{change["key"]}</li>
      </ul>
    </div>

    <h2>Response</h2>
    <div class="ab-diff">
      <div :for={{op, line} <- @comparison["response"]} class={"ab-diff-" <> to_string(op)}>{marker(op)}{line}</div>
    </div>
    """
  end
end
