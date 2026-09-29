defmodule Atelier.Web.TestingLive do
  @moduledoc """
  Fixtures, test cases, and runs — for an agent, a tool, or a composition.

  One module, three subjects, seven screens. The screens are the same for every
  subject because the vocabulary is: a **fixture** is a saved input, a **test
  case** is a fixture plus what has to be true about the answer, a **run** is
  what happened when one was run against something. What differs — which
  loader, what a fixture holds, what a run can be against — arrives through
  `Atelier.Subject` and a handful of clauses on its kind, rather than through
  three copies of the same module that would disagree within a month.

  Nothing here edits a draft. Running against one is a matter of picking it as
  the target in the run dialog (`Atelier.Web.Testing.RunModal`), which is the
  same dialog the draft editor and a version's page open.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Compositions
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Runs
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Tools
  alias Atelier.Traces
  alias Atelier.Tools.Invocation
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.CaseForm
  alias Atelier.Web.Testing.FixtureForm
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.RunsView
  alias Atelier.Web.Testing.Stubs
  alias Atelier.Web.Testing.Targets

  @page 20

  @impl true
  def mount(params, session, socket) do
    action = socket.assigns.live_action
    {kind, key} = subject_from(params)
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(kind, action))
    actor = Atelier.Web.Router.actor_from_session(session)

    # The session's path goes stale under `push_navigate` (e.g. arriving from a
    # trace's "Create fixture"), so recompute the prefix from the live URL on
    # every navigation — otherwise links duplicate the subject key.
    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

    socket =
      assign(socket,
        prefix: prefix,
        kind: kind,
        key: key,
        actor: actor,
        flash_note: nil,
        rt: nil,
        transcript: nil,
        file: nil,
        compare_ids: [],
        open_test_run: nil,
        deleting: nil,
        retiring: nil,
        quarantining: nil,
        selected: MapSet.new(),
        filter_target: "",
        filter_fixture: "",
        editing: nil,
        fixture_form: FixtureForm.blank(),
        case_form: CaseForm.blank(kind),
        from_run: nil,
        page_title: "#{heading(action)} · #{key}"
      )

    case owner(kind, key) do
      nil -> {:ok, assign(socket, owner: nil, subject: nil)}
      owner -> {:ok, socket |> assign(owner: owner, subject: subject(kind, owner)) |> load()}
    end
  end

  @impl true
  def handle_params(params, _uri, %{assigns: %{owner: nil}} = socket),
    do: {:noreply, assign(socket, params: params)}

  def handle_params(params, _uri, socket) do
    socket =
      case {socket.assigns.live_action, params} do
        {:edit_fixture, %{"id" => id}} ->
          case Fixtures.get(id) do
            nil ->
              assign(socket, editing: nil, flash_note: "No such fixture.")

            fixture ->
              assign(socket, editing: fixture, fixture_form: FixtureForm.from_fixture(fixture))
          end

        {:edit_case, %{"id" => id}} ->
          case Tests.get(id) do
            nil ->
              assign(socket, editing: nil, flash_note: "No such case.")

            test_case ->
              assign(socket, editing: test_case, case_form: CaseForm.from_case(test_case))
          end

        # `?fixture=` and `?target=` are how a link arrives at one input's
        # runs — from the editor, from a trace — so they are read on entry,
        # not only from the filter form.
        {:runs, params} when is_map_key(params, "fixture") or is_map_key(params, "target") ->
          socket
          |> assign(
            filter_target: params["target"] || "",
            filter_fixture: params["fixture"] || ""
          )
          |> load_runs()

        {:new_case, %{"from_run" => run_id}} ->
          case Runs.get(run_id) do
            nil ->
              socket

            run ->
              assign(socket,
                from_run: run,
                case_form: CaseForm.from_run(socket.assigns.kind, run)
              )
          end

        # `?from_event=` is how a trace turn arrives: the new-fixture form opens
        # pre-filled with that turn's input, for the reader to edit and save.
        {:new_fixture, %{"from_event" => event_id}} ->
          case Traces.get_event(event_id) do
            %{payload: %{"request" => request}} = event when is_map(request) ->
              assign(socket,
                fixture_form: FixtureForm.from_interaction(request, name: captured_name(event))
              )

            _ ->
              socket
          end

        _ ->
          socket
      end

    {:noreply,
     Atelier.Web.Assistant.attach(
       socket,
       assistant_surface(socket.assigns.live_action),
       socket.assigns[:actor]
     )}
  end

  defp assistant_surface(action) when action in [:fixtures, :new_fixture, :edit_fixture],
    do: Atelier.Assistant.Surfaces.Fixture

  defp assistant_surface(action) when action in [:cases, :new_case, :edit_case],
    do: Atelier.Assistant.Surfaces.Case

  defp assistant_surface(_action), do: Atelier.Assistant.Surfaces.Runs

  ## Subjects -----------------------------------------------------------------

  defp subject_from(%{"agent_key" => key}), do: {:agent, key}
  defp subject_from(%{"tool_name" => name}), do: {:tool, name}
  defp subject_from(%{"composition_key" => key}), do: {:composition, key}

  # How many segments this route added past the mount point.
  defp depth(kind, action) do
    base = if kind == :agent, do: 1, else: 2

    base +
      case action do
        a when a in [:new_fixture, :new_case] -> 2
        a when a in [:edit_fixture, :edit_case] -> 3
        _ -> 1
      end
  end

  defp put_prefix(_params, uri, socket) do
    drop = depth(socket.assigns.kind, socket.assigns.live_action)
    {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, drop))}
  end

  # A default name for a fixture captured from a trace turn — editable before save.
  defp captured_name(%{trace_id: trace_id, seq: seq}) when is_binary(trace_id),
    do: "trace #{String.slice(trace_id, 0, 8)} · turn #{seq}"

  defp captured_name(_event), do: ""

  defp owner(:agent, key), do: Definitions.get_agent_by_key(key)
  defp owner(:tool, name), do: Tools.get(name)
  defp owner(:composition, key), do: Compositions.get(key)

  defp subject(:agent, agent), do: Subject.agent(agent)
  defp subject(:tool, contract), do: Subject.tool(contract.name)
  defp subject(:composition, composition), do: Subject.composition(composition)

  defp targets(%{kind: :agent, owner: agent}), do: Targets.for_agent(agent)
  defp targets(%{kind: :tool, owner: contract}), do: [Targets.for_tool(contract)]

  defp targets(%{kind: :composition, owner: composition}),
    do: Targets.for_composition(composition)

  # The definition a fixture form and a case form describe inputs for: the
  # draft when one is open, else the live version. A tool has a contract
  # instead, and a composition's first step decides what it is asked.
  defp definition(%{kind: :agent, owner: agent}) do
    case Targets.default(agent) do
      nil -> nil
      target -> target.definition
    end
  end

  defp definition(%{kind: :composition, owner: composition}),
    do: Compositions.first_node_definition(composition)

  defp definition(_assigns), do: nil

  defp heading(:fixtures), do: "Fixtures"
  defp heading(:new_fixture), do: "New Fixture"
  defp heading(:edit_fixture), do: "Edit Fixture"
  defp heading(:cases), do: "Test Cases"
  defp heading(:new_case), do: "New Test Case"
  defp heading(:edit_case), do: "Edit Test Case"
  defp heading(:runs), do: "Runs"

  defp screen_of(action) when action in [:fixtures, :new_fixture, :edit_fixture], do: :fixtures
  defp screen_of(action) when action in [:cases, :new_case, :edit_case], do: :cases
  defp screen_of(:runs), do: :runs

  defp load(socket) do
    subject = socket.assigns.subject
    cases = Tests.list(subject)

    socket
    |> assign(
      fixtures: Fixtures.list(subject),
      cases: cases,
      latest: Tests.latest_results(cases),
      test_runs: Tests.list_runs(subject, limit: @page),
      catalog: Tools.list(),
      definition: definition(socket.assigns),
      targets: targets(socket.assigns)
    )
    |> load_runs()
  end

  defp load_runs(socket) do
    runs = Runs.list(socket.assigns.subject, run_filters(socket.assigns, []))
    assign(socket, runs: baseline_first(runs, socket.assigns.filter_fixture))
  end

  # Reading one input's runs, what production did comes first; everything
  # after it is read against it.
  defp baseline_first(runs, fixture_id) when is_binary(fixture_id) and fixture_id != "" do
    {captured, rest} = Enum.split_with(runs, &(&1.target_kind == "captured"))
    captured ++ rest
  end

  defp baseline_first(runs, _), do: runs

  defp run_filters(assigns, extra) do
    filters = [limit: @page] ++ extra

    filters =
      case assigns.filter_target do
        "" -> filters
        value -> [{:target, parse_target(value)} | filters]
      end

    case assigns.filter_fixture do
      "" -> filters
      id -> [{:fixture_id, id} | filters]
    end
  end

  defp parse_target(value) do
    [kind, ref] = String.split(value, ":", parts: 2)
    {String.to_existing_atom(kind), ref}
  end

  defp path(assigns, segments),
    do: Paths.testing(assigns.prefix, assigns.kind, assigns.key, segments)

  defp owner_name(%{kind: :agent, owner: agent}), do: agent.name || agent.key
  defp owner_name(%{kind: :tool, owner: contract}), do: contract.name

  defp owner_name(%{kind: :composition, owner: composition}),
    do: composition.name || composition.key

  ## Fixtures -----------------------------------------------------------------

  @impl true
  def handle_event("fixture_change", params, socket) do
    {:noreply,
     assign(socket, fixture_form: FixtureForm.apply_params(socket.assigns.fixture_form, params))}
  end

  # The conversation editor's and the state rows' own events.
  def handle_event(event, params, socket)
      when binary_part(event, 0, 4) in ["msg_", "todo", "meta"] do
    form = FixtureForm.update(socket.assigns.fixture_form, event, params, fixture_tools(socket))
    {:noreply, assign(socket, fixture_form: form)}
  end

  def handle_event("fixture_save", params, socket) do
    form = FixtureForm.apply_params(socket.assigns.fixture_form, params)
    contract = if socket.assigns.kind == :tool, do: socket.assigns.owner, else: nil

    with {:ok, attrs} <-
           FixtureForm.to_attrs(form, socket.assigns.kind, contract, fixture_tools(socket)),
         {:ok, _fixture} <- save_fixture(socket, attrs) do
      {:noreply, push_navigate(socket, to: path(socket.assigns, ["fixtures"]))}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(socket, fixture_form: form, flash_note: Atelier.Errors.sentence(changeset))}

      {:error, reason} ->
        {:noreply, assign(socket, fixture_form: form, flash_note: to_string(reason))}
    end
  end

  def handle_event("delete_fixture", %{"id" => id}, socket) do
    case Fixtures.get(id) do
      nil ->
        {:noreply, socket}

      fixture ->
        case Fixtures.delete(fixture) do
          {:ok, _} ->
            {:noreply, socket |> load() |> assign(flash_note: "Deleted #{fixture.name}.")}

          {:error, {:in_use, cases}} ->
            {:noreply, assign(socket, deleting: %{fixture: fixture, cases: cases})}

          {:error, reason} ->
            {:noreply, assign(socket, flash_note: "Could not delete: #{inspect(reason)}")}
        end
    end
  end

  def handle_event("confirm_delete_fixture", _params, socket) do
    %{fixture: fixture} = socket.assigns.deleting

    case Fixtures.delete(fixture, retire_cases: "fixture deleted") do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(deleting: nil)
         |> load()
         |> assign(flash_note: "Deleted #{fixture.name} and retired the cases that used it.")}

      {:error, reason} ->
        {:noreply,
         assign(socket, deleting: nil, flash_note: "Could not delete: #{inspect(reason)}")}
    end
  end

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, deleting: nil)}

  def handle_event("run_fixture", %{"id" => id}, socket) do
    {:noreply, open_run(socket, tab: :fixture, fixture_id: id)}
  end

  ## Cases ---------------------------------------------------------------------

  def handle_event("toggle_case", %{"id" => id}, socket) do
    selected = socket.assigns.selected

    selected =
      if MapSet.member?(selected, id),
        do: MapSet.delete(selected, id),
        else: MapSet.put(selected, id)

    {:noreply, assign(socket, selected: selected)}
  end

  def handle_event("select_all_cases", _params, socket),
    do: {:noreply, assign(socket, selected: MapSet.new(socket.assigns.cases, & &1.id))}

  def handle_event("select_no_cases", _params, socket),
    do: {:noreply, assign(socket, selected: MapSet.new())}

  def handle_event("run_selected", _params, socket) do
    {:noreply, open_run(socket, tab: :cases, case_ids: MapSet.to_list(socket.assigns.selected))}
  end

  def handle_event("run_all", _params, socket) do
    {:noreply, open_run(socket, tab: :cases, case_ids: Enum.map(socket.assigns.cases, & &1.id))}
  end

  def handle_event("run_case", %{"id" => id}, socket),
    do: {:noreply, open_run(socket, tab: :cases, case_ids: [id])}

  def handle_event("start_retire", %{"id" => id}, socket),
    do: {:noreply, assign(socket, retiring: id, quarantining: nil)}

  def handle_event("start_quarantine", %{"id" => id}, socket),
    do: {:noreply, assign(socket, quarantining: id, retiring: nil)}

  def handle_event("cancel_case_action", _params, socket),
    do: {:noreply, assign(socket, retiring: nil, quarantining: nil)}

  def handle_event("retire_case", %{"case_id" => id, "reason" => reason}, socket) do
    with %{} = test_case <- Tests.get(id),
         {:ok, _} <- Tests.retire(test_case, String.trim(reason)) do
      {:noreply,
       socket
       |> assign(retiring: nil)
       |> load()
       |> assign(flash_note: "Retired #{test_case.name}.")}
    else
      _ -> {:noreply, assign(socket, retiring: nil, flash_note: "Could not retire that case.")}
    end
  end

  def handle_event("quarantine_case", %{"case_id" => id, "reason" => reason}, socket) do
    with %{} = test_case <- Tests.get(id),
         {:ok, _} <- Tests.quarantine(test_case, String.trim(reason)) do
      {:noreply,
       socket
       |> assign(quarantining: nil)
       |> load()
       |> assign(flash_note: "Quarantined #{test_case.name}.")}
    else
      _ ->
        {:noreply,
         assign(socket, quarantining: nil, flash_note: "Could not quarantine that case.")}
    end
  end

  def handle_event("release_case", %{"id" => id}, socket) do
    with %{} = test_case <- Tests.get(id),
         {:ok, _} <- Tests.Quarantine.release(test_case) do
      {:noreply, socket |> load() |> assign(flash_note: "Released #{test_case.name}.")}
    else
      _ -> {:noreply, assign(socket, flash_note: "Could not release that case.")}
    end
  end

  def handle_event("case_change", params, socket),
    do:
      {:noreply,
       assign(socket, case_form: CaseForm.apply_params(socket.assigns.case_form, params))}

  def handle_event("case_add_expectation", _params, socket) do
    {:noreply,
     assign(socket,
       case_form: CaseForm.add_expectation(socket.assigns.case_form, socket.assigns.kind)
     )}
  end

  def handle_event("case_remove_expectation", %{"index" => index}, socket) do
    form = CaseForm.remove_expectation(socket.assigns.case_form, String.to_integer(index))
    {:noreply, assign(socket, case_form: form)}
  end

  def handle_event("case_save", params, socket) do
    form = CaseForm.apply_params(socket.assigns.case_form, params)

    with {:ok, attrs} <- CaseForm.to_attrs(form, socket.assigns.kind),
         {:ok, _case} <- save_case(socket, attrs) do
      {:noreply, push_navigate(socket, to: path(socket.assigns, ["cases"]))}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(socket, case_form: form, flash_note: Atelier.Errors.sentence(changeset))}

      {:error, reason} ->
        {:noreply, assign(socket, case_form: form, flash_note: to_string(reason))}
    end
  end

  ## Runs ----------------------------------------------------------------------

  def handle_event("open_test_run", %{"id" => id}, socket),
    do: {:noreply, assign(socket, open_test_run: Tests.get_run(id))}

  def handle_event("close_test_run", _params, socket),
    do: {:noreply, assign(socket, open_test_run: nil)}

  def handle_event("show_run", %{"run_id" => id}, socket),
    do: {:noreply, assign(socket, transcript: Runs.get(id))}

  def handle_event("close_transcript", _params, socket),
    do: {:noreply, assign(socket, transcript: nil, file: nil)}

  # A file a run's tool wrote, over the transcript that shows the call.
  def handle_event("view_file", %{"path" => path} = params, socket) do
    captured =
      case socket.assigns.transcript do
        nil -> nil
        run -> RunsView.captured_in_run(run, path, index(params["turn"]), index(params["call"]))
      end

    {:noreply, assign(socket, file: Atelier.Files.open(path, captured))}
  end

  def handle_event("close_file", _params, socket), do: {:noreply, assign(socket, file: nil)}

  def handle_event("filter", params, socket) do
    {:noreply,
     socket
     |> assign(filter_target: params["target"] || "", filter_fixture: params["fixture"] || "")
     |> load_runs()}
  end

  def handle_event("more_runs", _params, socket) do
    case List.last(socket.assigns.runs) do
      nil ->
        {:noreply, socket}

      last ->
        more =
          Runs.list(socket.assigns.subject, run_filters(socket.assigns, before_seq: last.seq))

        {:noreply, assign(socket, runs: socket.assigns.runs ++ more)}
    end
  end

  def handle_event("rate", %{"run_id" => id, "rating" => rating}, socket) do
    {:ok, _run} = id |> Runs.get() |> Runs.review(%{rating: String.to_integer(rating)})
    {:noreply, load_runs(socket)}
  end

  # Two at a time. A comparison of three things is three comparisons, and a
  # screen that pretends otherwise just makes the reader do the pairing.
  def handle_event("toggle_compare", %{"run_id" => id}, socket) do
    ids = socket.assigns.compare_ids
    ids = if id in ids, do: List.delete(ids, id), else: Enum.take([id | ids], 2)
    {:noreply, assign(socket, compare_ids: ids)}
  end

  def handle_event("fork", %{"run_id" => id}, socket) do
    run = Runs.get(id)

    result =
      case {socket.assigns.kind, List.first(socket.assigns.targets)} do
        {_, nil} ->
          {:error, "nothing to run against"}

        {:tool, target} ->
          case run.fixture_id && Fixtures.get(run.fixture_id) do
            nil ->
              {:error, "that run's fixture is gone"}

            fixture ->
              Invocation.run_fixture(fixture, target, mode: String.to_existing_atom(run.mode))
          end

        # A captured run forks as itself — the request production sent, once
        # more — so the fork reads as a sample of the baseline rather than as
        # the draft's run.
        {:agent, _target} when run.target_kind == "captured" ->
          case Runs.captured_definition(socket.assigns.owner.key, run.request) do
            {:ok, definition} ->
              Runs.fork(run, definition,
                target: {:captured, run.target_ref},
                mode: :replay,
                actor: socket.assigns.actor
              )

            {:error, reason} ->
              {:error, inspect(reason)}
          end

        {_, target} ->
          Runs.fork(run, target.definition,
            version_id: target.version_id,
            target: target.target,
            mode: String.to_existing_atom(run.mode || "replay"),
            actor: socket.assigns.actor
          )
      end

    case result do
      {:ok, _child} ->
        {:noreply, socket |> load_runs() |> assign(flash_note: "Forked from run #{run.seq}.")}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not fork: #{reason}")}
    end
  end

  def handle_event("promote", %{"run_id" => id}, socket) do
    {:noreply,
     push_navigate(socket, to: path(socket.assigns, ["cases", "new"]) <> "?from_run=#{id}")}
  end

  def handle_event("rt_" <> _ = event, params, socket),
    do: RunModal.handle_event(event, params, socket)

  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  @impl true
  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  # The assistant's edits land on whichever form is open, unsaved — through
  # the same form modules the person's own edits go through.
  @doc false
  def assistant_apply(socket, {:set_messages, messages}) do
    rows =
      Atelier.Web.Testing.Messages.from_input(
        Atelier.Assistant.Surfaces.Fixture.pair_results(messages)
      )

    form = Map.put(socket.assigns.fixture_form, "messages", rows)
    {:ok, assign(socket, fixture_form: form), "the conversation: #{length(rows)} messages"}
  end

  def assistant_apply(socket, {:set_context, values}) when is_map(values) do
    form =
      Map.put(
        socket.assigns.fixture_form,
        "context",
        Map.new(values, fn {k, v} -> {to_string(k), to_string(v)} end)
      )

    {:ok, assign(socket, fixture_form: form), "the context values"}
  end

  def assistant_apply(socket, {:set_fixture_name, args}) do
    form =
      socket.assigns.fixture_form
      |> Map.put("name", args["name"] || socket.assigns.fixture_form["name"])
      |> Map.put("description", args["description"] || socket.assigns.fixture_form["description"])

    {:ok, assign(socket, fixture_form: form), "the name and description"}
  end

  def assistant_apply(socket, {:set_assertions, assertions}) do
    case Atelier.Assistant.Surfaces.Case.validate(assertions) do
      {:ok, valid} ->
        form = CaseForm.put_assertions(socket.assigns.case_form, valid, socket.assigns.kind)
        {:ok, assign(socket, case_form: form), "#{length(valid)} assertions"}

      {:error, why} ->
        {:error, why}
    end
  end

  def assistant_apply(socket, {:set_stubs, stubs}) when is_map(stubs) do
    form = Map.put(socket.assigns.case_form, "stubs", Stubs.to_boxes(stubs))
    {:ok, assign(socket, case_form: form), "stubs for #{Enum.join(Map.keys(stubs), ", ")}"}
  end

  def assistant_apply(socket, {:pick_fixture, name}) do
    case Enum.find(socket.assigns.fixtures, &(&1.name == name)) do
      nil ->
        {:error, "no fixture named #{inspect(name)}"}

      fixture ->
        {:ok,
         assign(socket, case_form: Map.put(socket.assigns.case_form, "fixture_id", fixture.id)),
         "the fixture: #{fixture.name}"}
    end
  end

  def assistant_apply(socket, {:set_case_name, args}) do
    form =
      Enum.reduce(["name", "description", "test_class"], socket.assigns.case_form, fn key, form ->
        if args[key], do: Map.put(form, key, args[key]), else: form
      end)

    {:ok, assign(socket, case_form: form), "the case's name and class"}
  end

  def assistant_apply(_socket, edit), do: {:error, "this screen cannot apply #{inspect(edit)}"}

  @doc false
  def assistant_reload(socket), do: load(socket)

  defp fixture_tools(socket),
    do: FixtureForm.tools(socket.assigns[:definition], socket.assigns[:catalog] || [])

  defp save_fixture(%{assigns: %{editing: %Atelier.Schema.Fixture{} = fixture}}, attrs),
    do: Fixtures.update(fixture, attrs)

  defp save_fixture(socket, attrs), do: Fixtures.create(socket.assigns.subject, attrs)

  defp save_case(%{assigns: %{editing: %Atelier.Schema.TestCase{} = test_case}}, attrs),
    do: Tests.update(test_case, attrs)

  defp save_case(socket, attrs) do
    attrs = if socket.assigns.from_run, do: Map.put(attrs, "origin", "promoted"), else: attrs
    Tests.create(socket.assigns.subject, attrs)
  end

  defp open_run(socket, opts) do
    RunModal.open(
      socket,
      Keyword.merge(opts,
        targets: socket.assigns.targets,
        after_run: fn socket, _result -> load(socket) end
      )
    )
  end

  ## Render -------------------------------------------------------------------

  @impl true
  def render(%{owner: nil} = assigns) do
    ~H"""
    <.shell ai={assigns[:ai]} title={@key} prefix={@prefix} active={nav_root(@kind)}>
      <div class="ab-card">
        <p class="ab-empty">Nothing under <span class="ab-mono">{@key}</span> to test.</p>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell ai={assigns[:ai]}
      title={heading(@live_action)}
      prefix={@prefix}
      agent_key={@kind == :agent && @key}
      subject={{@kind, @key}}
      active={nav_active(@kind, screen_of(@live_action))}
    >
      <:breadcrumb>
        <a href={root_path(@prefix, @kind)}>{root_label(@kind)}</a> /
        <a href={Paths.subject(@prefix, @kind, @key)}>{owner_name(assigns)}</a> / {heading(@live_action)}
      </:breadcrumb>

      <:actions>
        <a :if={@live_action == :fixtures} href={path(assigns, ["fixtures", "new"])} class="ab-button ab-primary">New Fixture</a>
        <a :if={@live_action == :cases} href={path(assigns, ["cases", "new"])} class="ab-button ab-primary">New Test Case</a>
        <button :if={@live_action == :cases and @cases != []} phx-click="run_selected" disabled={MapSet.size(@selected) == 0}>
          Run Selected ({MapSet.size(@selected)})
        </button>
        <button :if={@live_action == :cases and @cases != []} phx-click="run_all">Run All</button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      {screen(assigns)}

      <RunModal.run_modal
        :if={@rt}
        rt={@rt}
        subject={@subject}
        actor={@actor}
        cases={@cases}
        fixtures={@fixtures}
        runs_href={path(assigns, ["runs"])}
        new_fixture_href={path(assigns, ["fixtures", "new"])}
      />
      <RunsView.transcript_modal :if={@transcript} run={@transcript} nodes={node_runs(@transcript)} file={@file} />
    </.shell>
    """
  end

  defp index(value) when is_integer(value), do: value
  defp index(value) when is_binary(value), do: String.to_integer(value)
  defp index(_value), do: 0

  defp nav_root(:agent), do: :agents
  defp nav_root(:tool), do: :tools
  defp nav_root(:composition), do: :compositions

  defp nav_active(_kind, screen), do: screen

  defp root_label(:agent), do: "Agents"
  defp root_label(:tool), do: "Tools"
  defp root_label(:composition), do: "Compositions"

  defp root_path(prefix, :agent), do: Paths.index(prefix)
  defp root_path(prefix, :tool), do: Paths.tools(prefix)
  defp root_path(prefix, :composition), do: Paths.compositions(prefix)

  # In the order the engine recorded them, which is the order they ran — a
  # fan-out has no other order, and `seq` is the one thing that says which
  # finished first.
  defp node_runs(%{subject: "composition"} = run),
    do: Runs.children(run) |> Enum.sort_by(& &1.seq)

  defp node_runs(_run), do: []

  ## Fixtures screen

  defp screen(%{live_action: :fixtures} = assigns) do
    ~H"""
    <div class="ab-card">
      <p class="ab-desc">{fixtures_blurb(@kind)}</p>

      <p :if={@fixtures == []} class="ab-empty">No fixtures yet.</p>

      <ul :if={@fixtures != []} class="ab-items ab-divided">
        <li :for={fixture <- @fixtures}>
          <span class="ab-item-head">
            <strong>{fixture.name}</strong>
            <span class="ab-pill mute">{fixture.source}</span>
            <span :if={@kind != :tool} class="ab-pill mute">{message_count(fixture)} message(s)</span>
            <span :if={@kind == :tool} class="ab-pill mute">{map_size(Atelier.Schema.Fixture.arguments(fixture))} argument(s)</span>
            <span class="ab-row">
              <button phx-click="run_fixture" phx-value-id={fixture.id} class="ab-primary">Run</button>
              <a href={path(assigns, ["fixtures", fixture.id, "edit"])} class="ab-button">Edit</a>
              <button phx-click="delete_fixture" phx-value-id={fixture.id} class="ab-danger">Delete</button>
            </span>
          </span>
          <span :if={fixture.description} class="ab-desc">{fixture.description}</span>
        </li>
      </ul>
    </div>

    <div :if={@deleting} class="ab-card">
      <h2>Delete {@deleting.fixture.name}?</h2>
      <p>
        {length(@deleting.cases)} active case(s) run against it and would report as
        not evaluated forever. Deleting it retires them, with the reason recorded.
        Runs that used it keep their frozen request.
      </p>
      <ul class="ab-items">
        <li :for={test_case <- @deleting.cases}><strong>{test_case.name}</strong></li>
      </ul>
      <div class="ab-row">
        <button phx-click="confirm_delete_fixture" class="ab-danger">Retire the Cases and Delete</button>
        <button phx-click="cancel_delete">Keep It</button>
      </div>
    </div>
    """
  end

  defp screen(%{live_action: action} = assigns) when action in [:new_fixture, :edit_fixture] do
    ~H"""
    <FixtureForm.fixture_form
      form={@fixture_form}
      kind={@kind}
      definition={@definition}
      contract={@kind == :tool && @owner}
      catalog={@catalog}
      prefix={@prefix}
      cancel_href={path(assigns, ["fixtures"])}
      editing?={not is_nil(@editing)}
    />
    """
  end

  ## Cases screen

  defp screen(%{live_action: :cases} = assigns) do
    ~H"""
    <div class="ab-card">
      <p class="ab-desc">
        A fixture, and what has to be true about the answer. Cases belong to the
        {@kind}, not to a version — a case written while iterating on v3 keeps
        asserting against v11. Tick the ones you want and run them, or run them all.
      </p>

      <p :if={@cases == []} class="ab-empty">
        No cases yet. Write one from a fixture and an expected output, or promote a run from the Runs screen.
      </p>

      <div :if={@cases != []} class="ab-row" style="margin-bottom:.5rem">
        <button phx-click="select_all_cases">Select All</button>
        <button phx-click="select_no_cases">Select None</button>
      </div>

      <ul :if={@cases != []} class="ab-items ab-divided">
        <li :for={test_case <- @cases}>
          <span class="ab-item-head">
            <label class="ab-check">
              <input type="checkbox" checked={MapSet.member?(@selected, test_case.id)} phx-click="toggle_case" phx-value-id={test_case.id} />
              <strong>{test_case.name}</strong>
            </label>
            <span class="ab-pill mute">{test_case.test_class}</span>
            <span :if={test_case.required} class="ab-pill err">required</span>
            <span :if={test_case.status == "quarantined"} class="ab-pill warn">quarantined</span>
            <.last_outcome result={Map.get(@latest, test_case.id)} />
            <span class="ab-row">
              <button phx-click="run_case" phx-value-id={test_case.id} class="ab-primary">Run</button>
              <a href={path(assigns, ["cases", test_case.id, "edit"])} class="ab-button">Edit</a>
              <button :if={test_case.status == "active"} phx-click="start_quarantine" phx-value-id={test_case.id}>Quarantine</button>
              <button :if={test_case.status == "quarantined"} phx-click="release_case" phx-value-id={test_case.id}>Release</button>
              <button phx-click="start_retire" phx-value-id={test_case.id} class="ab-danger">Retire</button>
            </span>
          </span>
          <span class="ab-desc ab-mono">
            {length(test_case.assertions)} assertion(s) · {test_case.samples} sample(s), passes at {test_case.pass_threshold}
            · fixture: {RunsView.fixture_name(@fixtures, test_case.fixture_id)}
          </span>
          <span :if={test_case.description} class="ab-desc">{test_case.description}</span>

          <form :if={@retiring == test_case.id} phx-submit="retire_case" class="ab-row">
            <input type="hidden" name="case_id" value={test_case.id} />
            <input name="reason" placeholder="Why this case is being retired" required />
            <button type="submit" class="ab-danger">Retire</button>
            <button type="button" phx-click="cancel_case_action">Cancel</button>
          </form>

          <form :if={@quarantining == test_case.id} phx-submit="quarantine_case" class="ab-row">
            <input type="hidden" name="case_id" value={test_case.id} />
            <input name="reason" placeholder="Why this case cannot be trusted right now" required />
            <button type="submit">Quarantine</button>
            <button type="button" phx-click="cancel_case_action">Cancel</button>
          </form>
        </li>
      </ul>
    </div>
    """
  end

  defp screen(%{live_action: action} = assigns) when action in [:new_case, :edit_case] do
    ~H"""
    <div :if={@from_run} class="ab-card">
      <h2>From run {@from_run.seq}</h2>
      <p class="ab-desc">
        The fixture and the class are taken from the run. What mattered about this
        answer is yours to say — write it as the expected output below, with the
        answer here to look at.
      </p>
      <pre class="ab-prompt">{Atelier.Schema.Run.response_text(@from_run)}</pre>
    </div>

    <form phx-change="case_change" phx-submit="case_save">
      <div class="ab-card">
        <h2>Name</h2>
        <input name="name" value={@case_form["name"]} placeholder="What this case checks" required />
        <textarea name="description" rows="2" placeholder="Why it matters, for the next person">{@case_form["description"]}</textarea>
      </div>

      <div class="ab-card">
        <h2>Fixture</h2>
        <p :if={@fixtures == []} class="ab-empty">
          No fixtures yet — <a href={path(assigns, ["fixtures", "new"])}>create one</a> first.
        </p>
        <select :if={@fixtures != []} name="fixture_id" required>
          <option value="">— pick the input —</option>
          <option :for={fixture <- @fixtures} value={fixture.id} selected={fixture.id == @case_form["fixture_id"]}>
            {fixture.name}
          </option>
        </select>
      </div>

      <div class="ab-card">
        <h2>How it runs</h2>
        <label :for={{class, label} <- CaseForm.classes(@kind)} class="ab-check">
          <input type="radio" name="test_class" value={class} checked={@case_form["test_class"] == class} />
          <span>{label}</span>
        </label>
        <p class="ab-desc">{class_note(@kind, @case_form["test_class"])}</p>

        <div :if={@case_form["test_class"] == "stubbed" and stub_tools(assigns) != []}>
          <h2>Tool stubs</h2>
          <p class="ab-desc">What each tool returns when the agent calls it. Leave a tool blank and a run that calls it says so.</p>
          <Stubs.stub_fields tools={FixtureForm.tools(@definition, @catalog)} boxes={@case_form["stubs"]} />
        </div>
      </div>

      <div class="ab-card">
        <h2>Expected output</h2>
        <p class="ab-desc">{expected_blurb(@kind)}</p>

        <div :for={{row, index} <- Enum.with_index(@case_form["expectations"])} class="ab-row" style="margin-bottom:.4rem">
          <select name={"expectations[#{index}][kind]"}>
            <option :for={{value, label, _} <- CaseForm.expectations(@kind)} value={value} selected={row["kind"] == value}>
              {label}
            </option>
          </select>
          <input
            :if={needs_text?(@kind, row["kind"])}
            name={"expectations[#{index}][value]"}
            value={row["value"]}
            placeholder={value_placeholder(row["kind"])}
          />
          <input :if={not needs_text?(@kind, row["kind"])} type="hidden" name={"expectations[#{index}][value]"} value="" />
          <button type="button" phx-click="case_remove_expectation" phx-value-index={index} class="ab-danger">Remove</button>
        </div>

        <button type="button" phx-click="case_add_expectation">Add Another</button>

        <details style="margin-top:.8rem">
          <summary>Advanced: assertions as JSON</summary>
          <p class="ab-desc">
            For the assertions with no short name — tool calls, turn counts, budgets,
            schemas. A JSON list of objects with tier, kind, and config; tiers:
            <span class="ab-mono">{Enum.join(Atelier.Tests.Assertion.tiers(), ", ")}</span>.
          </p>
          <textarea name="advanced" rows="4" placeholder={~s([{"tier": "structural", "kind": "tool_called", "config": {"name": "run_infracost"}}])}>{@case_form["advanced"]}</textarea>
        </details>
      </div>

      <div class="ab-card">
        <h2>Reliability</h2>
        <dl class="ab-kv">
          <dt>Samples</dt>
          <dd><input name="samples" value={@case_form["samples"]} type="number" min="1" /></dd>
          <dt>Passes at</dt>
          <dd><input name="pass_threshold" value={@case_form["pass_threshold"]} type="number" min="1" /></dd>
          <dt>Required</dt>
          <dd>
            <label class="ab-check">
              <input type="hidden" name="required" value="false" />
              <input type="checkbox" name="required" value="true" checked={@case_form["required"] == true} />
              <span>a failure blocks publishing</span>
            </label>
          </dd>
        </dl>
        <p class="ab-desc">
          More than one sample with a threshold below all of them is a flake dampener:
          four of five is a written claim that the behaviour must hold about 80% of the time.
        </p>
      </div>

      <div class="ab-row">
        <button type="submit" class="ab-primary">{if @editing, do: "Save Changes", else: "Save Test Case"}</button>
        <a href={path(assigns, ["cases"])} class="ab-button">Cancel</a>
      </div>
    </form>
    """
  end

  ## Runs screen

  defp screen(%{live_action: :runs} = assigns) do
    ~H"""
    <div class="ab-card">
      <h2>Suite runs</h2>
      <p class="ab-desc">
        Every time cases were run together. A partial run — a selection rather than
        the suite — is marked, because it is never evidence for a publish.
      </p>
      <RunsView.suite_runs_table test_runs={@test_runs} open={@open_test_run} cases={@cases} />
    </div>

    <div :if={RunsView.compare(@runs, @compare_ids)} class="ab-card">
      <h2>Comparing</h2>
      <RunsView.comparison comparison={RunsView.compare(@runs, @compare_ids)} />
      <p :if={@kind == :agent}>
        <a href={compare_href(assigns)} class="ab-button">Download as markdown</a>
      </p>
    </div>

    <%!-- One input's history: what it is for, where it came from, and the
          baseline first when it has one, so the rest read against it. --%>
    <div :if={filtered_fixture(assigns)} class="ab-card">
      <% fixture = filtered_fixture(assigns) %>
      <h2>Input</h2>
      <dl class="ab-kv">
        <dt>Fixture</dt>
        <dd>
          {fixture.name}
          <a :if={@kind == :agent} href={path(assigns, ["fixtures", fixture.id, "edit"])} class="ab-desc">edit</a>
        </dd>
        <dt :if={fixture.description}>About</dt>
        <dd :if={fixture.description} style="white-space: pre-wrap">{fixture.description}</dd>
        <dt :if={fixture.source_ref["trace_id"]}>Captured from</dt>
        <dd :if={fixture.source_ref["trace_id"]}>
          <a href={Paths.trace(@prefix, fixture.source_ref["trace_id"])} class="ab-mono">trace {String.slice(fixture.source_ref["trace_id"], 0, 8)}</a>
        </dd>
      </dl>
    </div>

    <div class="ab-card">
      <h2>Runs</h2>
      <form phx-change="filter" class="ab-row" style="margin-bottom:.5rem">
        <select name="target">
          <option value="">any target</option>
          <option :for={target <- @targets} value={target_value(target)} selected={target_value(target) == @filter_target}>
            {target.label}
          </option>
        </select>
        <select name="fixture">
          <option value="">any fixture</option>
          <option :for={fixture <- @fixtures} value={fixture.id} selected={fixture.id == @filter_fixture}>{fixture.name}</option>
        </select>
      </form>

      <p :if={@runs == []} class="ab-empty">
        No runs yet. Run a fixture from the <a href={path(assigns, ["fixtures"])}>fixtures screen</a>,
        or open the run dialog from the {@kind}'s own page.
      </p>

      <RunsView.runs_table :if={@runs != []} runs={@runs} compare_ids={@compare_ids} fixtures={@fixtures} />

      <button :if={length(@runs) >= 20} phx-click="more_runs" style="margin-top:.6rem">Show More</button>
    </div>
    """
  end

  defp target_value(%{target: {kind, ref}}), do: "#{kind}:#{ref}"

  defp filtered_fixture(%{filter_fixture: id, fixtures: fixtures})
       when is_binary(id) and id != "",
       do: Enum.find(fixtures, &(&1.id == id))

  defp filtered_fixture(_assigns), do: nil

  defp compare_href(%{compare_ids: ids, runs: runs, prefix: prefix, owner: owner}) do
    case runs |> Enum.filter(&(&1.id in ids)) |> Enum.sort_by(& &1.seq) do
      [base, candidate] -> Paths.runs_compare(prefix, owner.key, base.id, candidate.id)
      _ -> "#"
    end
  end

  defp message_count(%{input: %{"messages" => messages}}) when is_list(messages),
    do: length(messages)

  defp message_count(_fixture), do: 0

  ## Helpers ------------------------------------------------------------------

  defp fixtures_blurb(:tool),
    do:
      "A saved set of arguments, so the tool can be called the same way every time — by a run, or by a case that says what should come back."

  defp fixtures_blurb(:composition),
    do:
      "A saved input for the whole composition — the first step's messages and the context every step reads. A frozen project, in effect."

  defp fixtures_blurb(_),
    do:
      "A saved input — messages, context values, and any starting state — so a version can be run against the same question every time. Which tools an agent offers comes from the agent; what a tool returns comes from the case that stubs it. How much of the agent runs is asked when you run it, and recorded on the case when you write one."

  defp last_outcome(assigns) do
    ~H"""
    <span :if={@result} class={"ab-pill #{RunsView.outcome_class(@result.outcome)}"} title="most recent result">
      last: {@result.outcome}
    </span>
    """
  end

  defp stub_tools(%{definition: %{tools: tools}}) when is_list(tools), do: tools
  defp stub_tools(_assigns), do: []

  defp needs_text?(kind, value) do
    case List.keyfind(CaseForm.expectations(kind), value, 0) do
      {_, _, needs?} -> needs?
      nil -> true
    end
  end

  defp value_placeholder("matches"), do: "a regular expression"
  defp value_placeholder("result_matches"), do: "a regular expression"
  defp value_placeholder("judge"), do: "what a judge should look for"
  defp value_placeholder(_), do: "text"

  defp expected_blurb(:tool),
    do:
      "What has to be true when the tool is called with the fixture's arguments. Checking the contract needs no execution; anything about the result runs the implementation."

  defp expected_blurb(_),
    do:
      "What has to be true of the answer. Each row is one assertion; a case with several makes several claims about the same answer."

  defp class_note(:tool, "invoke"), do: RunModal.mode_note(:invoke)
  defp class_note(:tool, _), do: RunModal.mode_note(:schema)
  defp class_note(_, "replay"), do: RunModal.mode_note(:replay)
  defp class_note(_, "integration"), do: RunModal.mode_note(:integration)
  defp class_note(_, _), do: RunModal.mode_note(:stubbed)
end
