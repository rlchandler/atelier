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

  ## Running tests from here

  **Run tests** in the bar opens the same dialog the testing screens use, with
  one target: the working copy on this page, unsaved edits included and
  labelled as such. Fixtures, cases and runs have screens of their own
  (`Atelier.Web.TestingLive`); this page only needs to run them.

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
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Tools
  alias Atelier.Web.Assistant
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets
  alias Atelier.Web.Paths

  # The controls are hidden without `:draft`, so reaching this means the event
  # arrived some other way. Says what is missing rather than "forbidden": the
  # likeliest reader is a colleague who is signed in and simply not an author.
  @forbidden_note "Editing a draft needs the draft permission."

  @impl true
  def mount(%{"agent_key" => key}, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    actor = Atelier.Web.Router.actor_from_session(session)
    # The session's path goes stale under `push_navigate` (e.g. arriving from a
    # trace's "Save as a fixture"), so recompute the prefix from the live URL on
    # every navigation — otherwise nav links duplicate the agent key.
    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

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
           rt: nil,
           page_title: "#{heading(action)} · #{key}"
         )
         |> load(agent)
         |> maybe_auto_open_draft()
         |> Assistant.attach(Atelier.Assistant.Surfaces.Draft, actor)}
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

  # `?fixture=<id>` is how a turn saved from a trace arrives: the run dialog
  # opens on that fixture, against the working copy, so the first thing on
  # the page is the input and the second is the prompt to change.
  @impl true
  def handle_params(%{"fixture" => fixture_id}, _uri, %{assigns: %{agent: %{}}} = socket)
      when is_binary(fixture_id) and fixture_id != "" do
    if Enum.any?(socket.assigns.fixtures, &(&1.id == fixture_id)) do
      {:noreply,
       RunModal.open(socket,
         tab: :fixture,
         fixture_id: fixture_id,
         targets: [Targets.working(socket.assigns.working, socket.assigns.draft)],
         after_run: &remember_suite/2
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  # `/:agent_key/draft` is two segments past the mount point.
  defp depth(_action), do: 2

  defp put_prefix(_params, uri, socket) do
    {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, depth(socket.assigns.live_action)))}
  end

  defp heading(:prompt), do: "Draft"

  defp nav_id(:prompt), do: :draft

  defp load(socket, agent) do
    # An authored agent has no live version until its first publish; the diff
    # panel then reads everything as new, which is what it is.
    live =
      case Definitions.active_definition(agent.key) do
        {:ok, live, _version} -> live
        _ -> %Definition{agent_key: agent.key, name: agent.name}
      end

    draft = Drafts.get(agent)

    {:ok, working} =
      case draft do
        nil -> {:ok, live}
        draft -> Definition.from_map(draft.definition)
      end

    socket
    |> assign(
      agent: agent,
      subject: Subject.agent(agent),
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
      flash_note: nil
    )
    |> assign(diff: Diff.compare(live, working))
    |> assign_tool_state()
  end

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

  @impl true
  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Assistant.handle_info(message, socket)

  # The assistant's edits land on the working copy, unsaved, exactly as the
  # person's own do — through the same put_working, into the same diff.
  @doc false
  def assistant_apply(socket, {:put_prompt, prompt}) when is_binary(prompt) do
    working = %{socket.assigns.working | system_prompt: prompt}
    {:ok, put_working(socket, working), "the system prompt on the working copy"}
  end

  def assistant_apply(socket, {:put_model, %{} = args}) do
    model =
      %{"provider" => args["provider"], "model" => args["model"]}
      |> then(fn m ->
        if args["temperature"], do: Map.put(m, "temperature", args["temperature"]), else: m
      end)

    working = %{socket.assigns.working | model: model}
    {:ok, put_working(socket, working), "the model: #{model["provider"]}/#{model["model"]}"}
  end

  def assistant_apply(socket, {:set_tools, names}) when is_list(names) do
    known = Enum.map(socket.assigns.catalog || [], & &1.name)
    unknown = names -- known

    if unknown == [] do
      working = %{socket.assigns.working | tools: names}
      {:ok, put_working(socket, working), "the tools: #{Enum.join(names, ", ")}"}
    else
      {:error, "not in the catalog: #{Enum.join(unknown, ", ")}"}
    end
  end

  def assistant_apply(socket, {:declare_context_variable, %{"name" => name} = args}) do
    working = socket.assigns.working
    name = String.trim(name || "")

    cond do
      name == "" ->
        {:error, "a variable needs a name"}

      Enum.any?(working.context_variables, &(&1.name == name)) ->
        {:error, "#{name} is already declared"}

      true ->
        variable =
          ContextVariable.normalise(%{
            "name" => name,
            "description" => args["description"],
            "required" => args["required"] in ["true", true]
          })

        working = %{working | context_variables: working.context_variables ++ [variable]}
        {:ok, put_working(socket, working), "declared {{#{name}}}"}
    end
  end

  def assistant_apply(socket, {:draft_change_request, title}) when is_binary(title) do
    {:ok, assign(socket, proposing?: true, proposal_title: title),
     "the change request title: #{title}"}
  end

  def assistant_apply(_socket, edit),
    do: {:error, "the draft editor cannot apply #{inspect(edit)}"}

  ## Proposing ----------------------------------------------------------------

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

      {:error, {:proposed, _id}} ->
        {:noreply,
         assign(socket,
           flash_note:
             "A change request proposes this draft. Withdraw it first — discarding " <>
               "would leave the request proposing something that no longer exists."
         )}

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

  ## Running tests -------------------------------------------------------------

  # Against the working copy — unsaved edits included, and labelled as such.
  # That is the point of running from here rather than from the Runs screen:
  # you are asking about what is on the page, not about what was last saved.
  def handle_event("open_run_tests", _params, socket) do
    {:noreply,
     RunModal.open(socket,
       tab: if(socket.assigns.cases == [], do: :fixture, else: :cases),
       case_ids: Enum.map(socket.assigns.cases, & &1.id),
       targets: [Targets.working(socket.assigns.working, socket.assigns.draft)],
       after_run: &remember_suite/2
     )}
  end

  def handle_event("rt_" <> _ = event, params, socket),
    do: RunModal.handle_event(event, params, socket)

  def handle_event("ai_" <> _ = event, params, socket),
    do: Assistant.handle_event(event, params, socket)

  def handle_event("toggle_propose", _params, socket) do
    {:noreply, assign(socket, proposing?: not socket.assigns.proposing?, flash_note: nil)}
  end

  # What a request proposes is the draft as saved, and what the person — or
  # the assistant — has been editing is the working copy on this page. It is
  # saved first: a request that proposed the draft as it stood before the
  # edits proposed nothing, and said so only on the review screen.
  def handle_event("propose", %{"title" => title}, socket) do
    with {:ok, socket} <- save_working(socket) do
      propose(socket, title)
    else
      {:error, note} -> {:noreply, assign(socket, flash_note: note)}
    end
  end

  defp save_working(%{assigns: %{draft: nil}}), do: {:error, "Open a draft before proposing."}

  defp save_working(socket) do
    case Drafts.update(socket.assigns.draft, socket.assigns.working, socket.assigns.actor) do
      {:ok, _draft} -> {:ok, socket}
      {:error, :forbidden} -> {:error, @forbidden_note}
      {:error, reason} -> {:error, "Could not save the draft: #{inspect(reason)}"}
    end
  end

  defp propose(socket, title) do
    agent = Definitions.get_agent_by_key(socket.assigns.agent.key)

    case ChangeRequests.open(agent, socket.assigns.actor, %{title: title}) do
      {:ok, change_request} ->
        # The suite result the draft was last checked against becomes the
        # request's evidence, so a reviewer sees what was verified rather than
        # having to take it on trust.
        # Only a full run counts; a partial one is refused by the library and
        # there is nothing useful to do about that here but not attach it.
        case socket.assigns.suite_result do
          %{partial: false} = test_run ->
            _ = ChangeRequests.attach_test_run(change_request, test_run.id)

          _ ->
            :ok
        end

        {:noreply,
         socket
         |> load(agent)
         |> assign(
           proposing?: false,
           modal: nil,
           flash_note: "Opened a change request. Somebody else has to approve it before it ships."
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket, flash_note: "Could not open a change request: #{inspect(reason)}")}
    end
  end

  # The last full suite result becomes a change request's evidence when one is
  # opened from here, so a reviewer sees what was verified rather than taking
  # it on trust. A partial run is not evidence and is not remembered.
  defp remember_suite(socket, {:suite, %{partial: false} = test_run}),
    do: assign(socket, suite_result: test_run)

  defp remember_suite(socket, _result), do: socket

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
      ai={assigns[:ai]}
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
          Open a Draft
        </button>

        <button
          :if={@draft && @may_draft? && not holding?(assigns)}
          phx-click="open_draft"
          phx-value-take_over="true"
        >
          Take Over
        </button>

        <button :if={@draft && @may_draft? && holding?(assigns)} phx-click="save" class="ab-primary">
          Save Draft
        </button>

        <button :if={@draft} phx-click="open_run_tests">Run Tests</button>

        <button :if={@draft && @may_draft? && holding?(assigns)} phx-click="toggle_propose">
          Open a Change Request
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
          to approve it. There is no direct publish, deliberately. Your edits are
          saved into the draft as the request opens.
        </p>
        <form phx-submit="propose" class="ab-row">
          <input name="title" placeholder="What this change does" value={assigns[:proposal_title]} required />
          <button type="submit" class="ab-primary">Open It</button>
        </form>
      </div>

      <%!-- The prompt screen auto-opens a draft for anyone who may draft, so its
            only no-draft state is the permission message. --%>
      <div :if={is_nil(@draft) and not @may_draft?} class="ab-card">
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

      <RunModal.run_modal
        :if={@rt}
        rt={@rt}
        subject={@subject}
        actor={@actor}
        cases={@cases}
        fixtures={@fixtures}
        runs_href={Paths.runs(@prefix, @key)}
        new_fixture_href={Paths.new_fixture(@prefix, @key)}
      />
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
        <button
          :if={@may_draft? && @draft}
          phx-click="open_modal"
          phx-value-which="model"
          class="ab-facet-edit"
          title="Change"
          aria-label="Change"
        >
          ✎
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
        <button
          :if={@may_draft? && @draft}
          phx-click="open_modal"
          phx-value-which="tools"
          class="ab-facet-edit"
          title="Change"
          aria-label="Change"
        >
          ✎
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
        <button
          :if={@may_draft? && @draft}
          phx-click="open_modal"
          phx-value-which="middleware"
          class="ab-facet-edit"
          title="Change"
          aria-label="Change"
        >
          ✎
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
        <button type="submit">Declare a Variable</button>
      </form>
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
end
