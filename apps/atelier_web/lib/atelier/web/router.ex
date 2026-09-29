defmodule Atelier.Web.Router do
  @moduledoc """
  Mounts the builder's screens inside a host application's router.

      import Atelier.Web.Router

      scope "/" do
        pipe_through [:browser, :require_admin]
        atelier "/agents"
      end

  A macro that expands **inside** the host's router, rather than a plug the host
  forwards to. The difference matters: expanded here, the routes are ordinary
  host routes, so host pipelines apply, `live_session` works, and the LiveView
  socket connects the way it does for every other page. A forwarded router gets
  none of that, and LiveView in particular does not survive it well.

  ## Options

    * `:on_mount` — hooks the host wants on every builder LiveView. This is where
      authentication belongs: the library has no idea who a user is and should
      not pretend to.

  ## Paths

  The mount point is not known at compile time, so LiveViews build their own
  links from the request path handed to them in the session. Nothing here uses
  verified routes: `~p` needs the host's endpoint, and a library that reaches for
  the host's endpoint only works in one application.

  Note that the macro's own `path` argument is **not** the mount point — a host
  that writes `scope "/admin" do atelier "/agents" end` mounts us at
  `/admin/agents`, and the macro only ever sees `"/agents"`. Building links from
  it produces URLs that 404 in every scoped mount, so the prefix is derived at
  request time instead: each LiveView drops its own route segments off the end of
  `conn.request_path` (see `Atelier.Web.Paths.prefix/2`).

  Internal. The public API is `Atelier`.
  """

  @doc "Mount the agent builder at `path`."
  defmacro atelier(path, opts \\ []) do
    quote bind_quoted: [path: path, opts: opts] do
      scope path, alias: false, as: false do
        # `live/4` has a default argument, so `live/3` is a separate arity and
        # importing only the four-arity form leaves the three-arity calls undefined.
        import Phoenix.LiveView.Router, only: [live: 3, live: 4, live_session: 3]

        # Read-only JSON, outside the live_session because they are not
        # LiveViews. The builder's own screens are clients of the first of
        # these; see Atelier.Web.ToolCatalogController.
        get("/api/tools", Atelier.Web.ToolCatalogController, :index)
        get("/api/tools/:name", Atelier.Web.ToolCatalogController, :show)
        post("/mcp", Atelier.Web.MCPController, :handle)
        get("/traces/:id/export.json", Atelier.Web.TraceController, :export)
        get("/bundle.json", Atelier.Web.BundleController, :download)

        get(
          "/compositions/:composition_key/bundle.json",
          Atelier.Web.BundleController,
          :composition
        )

        get("/:agent_key/bundle.json", Atelier.Web.BundleController, :agent)
        get("/:agent_key/runs/compare.md", Atelier.Web.RunsController, :compare)

        live_session :atelier,
          session: {Atelier.Web.Router, :__session__, [path]},
          root_layout: {Atelier.Web.Layouts, :root},
          on_mount: Keyword.get(opts, :on_mount, []) do
          live("/", Atelier.Web.AgentIndexLive, :index)
          # Before `/:agent_key`, which would otherwise claim it.
          live("/new", Atelier.Web.AgentNewLive, :new)
          live("/tools", Atelier.Web.ToolCatalogLive, :index)
          live("/tools/new", Atelier.Web.ToolCatalogLive, :new)
          live("/tools/:tool_name", Atelier.Web.ToolCatalogLive, :show)
          live("/tools/:tool_name/edit", Atelier.Web.ToolCatalogLive, :edit)
          live("/environments", Atelier.Web.TransferLive, :index)

          # Traces belong to an agent — `/:agent_key/traces` below is the
          # canonical screen — but an incident starts from a conversation or a
          # run rather than from an agent, so a cross-agent index stays here.
          live("/traces", Atelier.Web.TraceIndexLive, :index)
          live("/traces/:id", Atelier.Web.TraceShowLive, :show)

          live("/compositions", Atelier.Web.CompositionIndexLive, :index)

          # Before `/compositions/:composition_key`, which would otherwise
          # claim any of them.
          live("/compositions/traces", Atelier.Web.CompositionTracesLive, :index)

          live(
            "/compositions/:composition_key/traces",
            Atelier.Web.CompositionTracesLive,
            :composition
          )

          live(
            "/compositions/:composition_key/traces/:run_id",
            Atelier.Web.CompositionTracesLive,
            :run
          )

          # The draft, on its own screen, the way an agent's is.
          live("/compositions/:composition_key/draft", Atelier.Web.CompositionDraftLive, :draft)

          # A composition ships the way an agent does: through a change request.
          live(
            "/compositions/:composition_key/changes",
            Atelier.Web.ChangeRequestLive,
            :composition_index
          )

          live(
            "/compositions/:composition_key/changes/:id",
            Atelier.Web.ChangeRequestLive,
            :composition_show
          )

          # Testing is the same three screens — fixtures, cases, runs — for an
          # agent, a tool, and a composition. One module, told which subject by
          # the route it was reached through.
          for {kind, base} <- [
                tool: "/tools/:tool_name",
                composition: "/compositions/:composition_key"
              ] do
            live("#{base}/fixtures", Atelier.Web.TestingLive, :fixtures)
            live("#{base}/fixtures/new", Atelier.Web.TestingLive, :new_fixture)
            live("#{base}/fixtures/:id/edit", Atelier.Web.TestingLive, :edit_fixture)
            live("#{base}/cases", Atelier.Web.TestingLive, :cases)
            live("#{base}/cases/new", Atelier.Web.TestingLive, :new_case)
            live("#{base}/cases/:id/edit", Atelier.Web.TestingLive, :edit_case)
            live("#{base}/runs", Atelier.Web.TestingLive, :runs)
          end

          # After the fixed segments above, and before `/:agent_key`, which
          # would otherwise claim "compositions".
          live("/compositions/:composition_key", Atelier.Web.CompositionShowLive, :show)

          live("/:agent_key", Atelier.Web.AgentShowLive, :show)
          live("/:agent_key/versions", Atelier.Web.AgentShowLive, :versions)

          # The draft: a prompt, a model, and a set of tools, edited together.
          live("/:agent_key/draft", Atelier.Web.DraftEditLive, :prompt)

          live("/:agent_key/fixtures", Atelier.Web.TestingLive, :fixtures)
          live("/:agent_key/fixtures/new", Atelier.Web.TestingLive, :new_fixture)
          live("/:agent_key/fixtures/:id/edit", Atelier.Web.TestingLive, :edit_fixture)
          live("/:agent_key/cases", Atelier.Web.TestingLive, :cases)
          live("/:agent_key/cases/new", Atelier.Web.TestingLive, :new_case)
          live("/:agent_key/cases/:id/edit", Atelier.Web.TestingLive, :edit_case)
          live("/:agent_key/runs", Atelier.Web.TestingLive, :runs)
          live("/:agent_key/traces", Atelier.Web.TraceIndexLive, :agent)
          live("/:agent_key/traces/:id", Atelier.Web.TraceShowLive, :agent)

          live("/:agent_key/changes", Atelier.Web.ChangeRequestLive, :index)
          live("/:agent_key/changes/:id", Atelier.Web.ChangeRequestLive, :show)
          live("/:agent_key/versions/:version", Atelier.Web.VersionShowLive, :show)
        end
      end
    end
  end

  @doc """
  Mount the environment-transfer API.

      scope "/api" do
        pipe_through :api
        atelier_transfer "/agent-builder"
      end

  **Separate from `atelier/2` on purpose.** The caller here is another
  environment, not a person: it has no session, no cookie, and no business being
  routed through a browser pipeline. Mounting it inside the UI's scope would put
  a machine surface behind a human gate, which fails in one of two ways — either
  the gate blocks the peer, or it is loosened until it stops gating the humans.

  It authenticates itself, with a key, and 404s entirely unless one is
  configured. An environment nobody deliberately opened is not quietly open.
  """
  defmacro atelier_transfer(path) do
    quote bind_quoted: [path: path] do
      scope path, alias: false, as: false do
        get("/describe", Atelier.Web.TransferController, :describe)
        get("/agents", Atelier.Web.TransferController, :index)
        get("/agents/:agent_key", Atelier.Web.TransferController, :show)
        post("/agents/:agent_key", Atelier.Web.TransferController, :receive)
      end
    end
  end

  @doc false
  # Everything a builder LiveView needs that only the request knows: where it is
  # mounted, and who is asking.
  #
  # The actor comes from `conn.assigns[:atelier_actor]`, which the host
  # sets — the library has no idea who a user is and should not pretend to. When
  # the host sets nothing, the request is anonymous: it may look at things and
  # cannot approve them, because an approval by "whoever reached this URL" is not
  # an approval.
  def __session__(conn, _path) do
    %{
      "atelier_path" => conn.request_path,
      "atelier_actor" => serialize_actor(conn.assigns[:atelier_actor])
    }
  end

  @doc false
  # Sessions are JSON-ish; a struct would not survive the round trip.
  def serialize_actor(%Atelier.Actor{} = actor) do
    %{
      "id" => actor.id,
      "name" => actor.name,
      "permissions" => Enum.map(actor.permissions, &to_string/1)
    }
  end

  def serialize_actor(_other), do: nil

  @doc "Rebuild the actor a LiveView was handed, or an anonymous one."
  @spec actor_from_session(map()) :: Atelier.Actor.t()
  def actor_from_session(%{"atelier_actor" => %{"id" => id} = actor}) when is_binary(id) do
    Atelier.Actor.new(id,
      name: actor["name"],
      permissions: Enum.map(actor["permissions"] || [], &permission/1)
    )
  end

  def actor_from_session(_session), do: Atelier.Actor.anonymous()

  # Only the closed set the library understands; anything else is dropped rather
  # than minting an atom from session data.
  defp permission(value) do
    Enum.find(Atelier.Actor.permissions(), &(to_string(&1) == to_string(value)))
  end
end
