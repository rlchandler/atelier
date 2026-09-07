defmodule Atelier.Web.AgentNewLive do
  @moduledoc """
  Author a new agent, from nothing or from a copy of another.

  The form is the smallest thing that makes a runnable draft: a key, a name,
  a model, and a prompt. Everything else — tools, middleware, context
  variables, fixtures, cases — is edited on the draft this lands in, because
  that editor already exists and a second copy of it here would drift.

  A new agent has no live version. It is runnable in the builder from its
  first draft, and it reaches production the way every agent does: a change
  request, an approval, a publish. The page says so, because a key the host's
  code never asks for is a definition nobody runs.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Web.Paths

  @impl true
  def mount(params, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 1)
    actor = Atelier.Web.Router.actor_from_session(session)
    agents = Definitions.list_agents()
    from = params["from"] && Enum.find(agents, &(&1.key == params["from"]))

    {:ok,
     socket
     |> Atelier.Web.Assistant.attach(Atelier.Assistant.Surfaces.NewAgent, actor)
     |> assign(
       prefix: prefix,
       actor: actor,
       may_draft?: Atelier.Actor.can?(actor, :draft),
       agents: agents,
       form: form_for(from),
       flash_note: nil,
       page_title: "New agent"
     )}
  end

  # Starting from a copy pre-fills the prompt and the model so the author sees
  # what they are copying; the key and the name are theirs to choose.
  defp form_for(nil) do
    %{
      "key" => "",
      "name" => "",
      "description" => "",
      "from" => "",
      "provider" => "",
      "model" => "",
      "system_prompt" => ""
    }
  end

  defp form_for(agent) do
    case source_definition(agent) do
      nil ->
        form_for(nil)

      definition ->
        %{
          "key" => "",
          "name" => "",
          "description" => "",
          "from" => agent.key,
          "provider" => definition.model["provider"] || "",
          "model" => definition.model["model"] || "",
          "system_prompt" => definition.system_prompt || ""
        }
    end
  end

  # The draft when there is one, else the live version: what the agent's
  # editor would show.
  defp source_definition(agent) do
    case Atelier.Drafts.definition(agent) do
      {:ok, definition} -> definition
      _ -> nil
    end
  end

  @impl true
  def handle_event("change", params, socket) do
    form = Map.merge(socket.assigns.form, Map.take(params, Map.keys(socket.assigns.form)))

    # Choosing a source re-fills the prompt and the model from it.
    form =
      if params["from"] != socket.assigns.form["from"] do
        source = Enum.find(socket.assigns.agents, &(&1.key == params["from"]))
        Map.merge(form, Map.take(form_for(source), ["provider", "model", "system_prompt"]))
      else
        form
      end

    {:noreply, assign(socket, form: form)}
  end

  def handle_event("create", params, socket) do
    form = Map.merge(socket.assigns.form, params)
    source = Enum.find(socket.assigns.agents, &(&1.key == form["from"]))

    opts =
      case source && source_definition(source) do
        %Definition{} = definition ->
          # A copy, then the prompt and model as edited on this form.
          [
            from: %{
              definition
              | system_prompt: form["system_prompt"],
                model: model(form, definition.model)
            }
          ]

        _ ->
          []
      end

    attrs = %{
      "key" => form["key"],
      "name" => form["name"],
      "description" => form["description"],
      "system_prompt" => form["system_prompt"],
      "model" => model(form, %{})
    }

    case Definitions.create_agent(attrs, socket.assigns.actor, opts) do
      {:ok, agent, _draft} ->
        {:noreply, push_navigate(socket, to: Paths.draft(socket.assigns.prefix, agent.key))}

      {:error, :forbidden} ->
        {:noreply,
         assign(socket, form: form, flash_note: "Authoring an agent needs the draft permission.")}

      {:error, {:invalid_key, key}} ->
        {:noreply,
         assign(socket,
           form: form,
           flash_note:
             "#{inspect(key)} is not a key a host could ask for: lower case, starting with a letter or digit, with _ . : - inside."
         )}

      {:error, {:exists, key}} ->
        {:noreply,
         assign(socket, form: form, flash_note: "There is already an agent under #{key}.")}

      {:error, reason} ->
        {:noreply,
         assign(socket, form: form, flash_note: "Could not create the agent: #{inspect(reason)}")}
    end
  end

  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  defp model(form, base) do
    base
    |> put_if("provider", form["provider"])
    |> put_if("model", form["model"])
  end

  defp put_if(map, _key, nil), do: map

  defp put_if(map, key, value),
    do: if(String.trim(value) == "", do: Map.delete(map, key), else: Map.put(map, key, value))

  @impl true
  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  @doc false
  def assistant_apply(socket, {:set_form, %{} = fields}) do
    form =
      Map.merge(
        socket.assigns.form,
        Map.new(fields, fn {k, v} -> {to_string(k), to_string(v || "")} end)
      )

    {:ok, assign(socket, form: form), "the form: #{Enum.join(Map.keys(fields), ", ")}"}
  end

  def assistant_apply(_socket, edit),
    do: {:error, "the new agent form cannot apply #{inspect(edit)}"}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell ai={assigns[:ai]} title="New agent" prefix={@prefix} active={:agents}>
      <:breadcrumb>
        <a href={Paths.index(@prefix)}>Agents</a> / New agent
      </:breadcrumb>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={not @may_draft?} class="ab-card">
        <p class="ab-empty">Authoring an agent needs the draft permission.</p>
      </div>

      <form :if={@may_draft?} phx-change="change" phx-submit="create">
        <div class="ab-card">
          <p class="ab-desc">
            A new agent starts as a draft held by you, with no live version. It can be
            run against fixtures and cases from the draft; it goes live through a change
            request somebody else approves, like every other change. Production runs it
            only where this application resolves its key.
          </p>

          <dl class="ab-kv">
            <dt>Key</dt>
            <dd>
              <input name="key" value={@form["key"]} placeholder="support:triage" required class="ab-mono" />
              <div class="ab-desc">What the application asks for. Lower case; <span class="ab-mono">_ . : -</span> inside.</div>
            </dd>
            <dt>Name</dt>
            <dd><input name="name" value={@form["name"]} placeholder="Support triage" /></dd>
            <dt>Description</dt>
            <dd><textarea name="description" rows="2" placeholder="What it is for">{@form["description"]}</textarea></dd>
            <dt>Start from</dt>
            <dd>
              <select name="from">
                <option value="" selected={@form["from"] == ""}>— nothing —</option>
                <option :for={agent <- @agents} value={agent.key} selected={@form["from"] == agent.key}>
                  {agent.name || agent.key}
                </option>
              </select>
              <div class="ab-desc">A copy of that agent's prompt, model, tools, middleware, and context variables — none of its history.</div>
            </dd>
          </dl>
        </div>

        <div class="ab-card">
          <h2>Model</h2>
          <dl class="ab-kv">
            <dt>Provider</dt>
            <dd><input name="provider" value={@form["provider"]} placeholder="anthropic" /></dd>
            <dt>Model</dt>
            <dd><input name="model" value={@form["model"]} placeholder="claude-sonnet-5" /></dd>
          </dl>
        </div>

        <div class="ab-card">
          <h2>Prompt</h2>
          <textarea name="system_prompt" rows="16" class="ab-prompt" placeholder="You are…">{@form["system_prompt"]}</textarea>
        </div>

        <div class="ab-row">
          <button type="submit" class="ab-primary">Create the draft</button>
          <a href={Paths.index(@prefix)} class="ab-button">Cancel</a>
        </div>
      </form>
    </.shell>
    """
  end
end
