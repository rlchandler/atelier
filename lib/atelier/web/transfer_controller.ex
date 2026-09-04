defmodule Atelier.Web.TransferController do
  @moduledoc """
  The serving half of environment transfer.

  Authenticated by one shared key and nothing else — no user, no per-agent
  authorization. That is deliberate, and it is safe because of what the endpoint
  will and will not do: it serves **published** definitions, and it accepts an
  incoming one only as a **draft**.

  Two things it never serves: drafts and unpublished candidates. What an
  environment is *running* is a reasonable thing for a peer to read; what
  somebody there is midway through writing is not.

  Fails closed. With no key configured the whole surface 404s, so an environment
  that nobody has deliberately opened is not quietly open.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Environments
  alias Atelier.Transfer
  alias Atelier.Transfer.Landing

  plug(:authenticate)

  @doc "Format and identity, so a peer can tell whether we can talk at all."
  def describe(conn, _params) do
    json(conn, %{
      "format_version" => Definition.format_version(),
      "label" => Application.get_env(:atelier, :environment_label, "unknown"),
      "accepts" => ["receive"],
      "serves" => ["list", "fetch", "describe"]
    })
  end

  @doc "What this environment is running: every agent, its live version and hash."
  def index(conn, _params) do
    agents =
      for agent <- Definitions.list_agents(),
          {:ok, definition, version} <- [Definitions.active_definition(agent.key)] do
        %{
          "agent_key" => agent.key,
          "name" => agent.name,
          "version" => version.version,
          "content_hash" => version.content_hash,
          "updated_at" => version.published_at || version.inserted_at,
          "tools" => definition.tools
        }
      end

    json(conn, %{"format_version" => Definition.format_version(), "agents" => agents})
  end

  @doc """
  One definition: the live version, or a published one by number.

  Named versions are served from v1 — "pull the exact thing staging is testing"
  is a real workflow, and gating it behind a flag just means the flag gets turned
  on. Drafts are never served.
  """
  def show(conn, %{"agent_key" => key} = params) do
    case fetch_version(key, params["version"]) do
      {:ok, definition, version} ->
        json(
          conn,
          Transfer.envelope(definition,
            version: version.version,
            environment: Application.get_env(:atelier, :environment_label, "unknown"),
            exported_at: DateTime.utc_now()
          )
        )

      {:error, reason} ->
        conn |> put_status(:not_found) |> json(%{"error" => to_string(reason)})
    end
  end

  @doc """
  Accept a definition, as a draft.

  The one write in the whole API, and the only thing it can write. It cannot
  publish, activate, or overwrite — which is what makes a key sufficient
  authentication for the rest of it.
  """
  def receive(conn, params) do
    with false <- read_only?(),
         {:ok, definition, provenance} <- Transfer.open(params),
         {:ok, result} <- Landing.land(definition, provenance, direction: "received") do
      json(conn, %{
        "landed" => true,
        "status" => result.version.status,
        "version" => result.version.version,
        "alongside_existing" => result.alongside_existing?,
        # Reasons it would not run here. Reported, not enforced: an unrunnable
        # draft is a reasonable thing to receive and an unpublishable one.
        "findings" =>
          Enum.map(result.findings, &%{"kind" => to_string(&1.kind), "detail" => &1.detail})
      })
    else
      true ->
        conn
        |> put_status(:forbidden)
        |> json(%{"error" => "this environment does not accept transfers"})

      {:error, reason} ->
        conn |> put_status(:unprocessable_entity) |> json(%{"error" => inspect(reason)})
    end
  end

  defp fetch_version(key, nil) do
    case Definitions.active_definition(key) do
      {:ok, definition, version} -> {:ok, definition, version}
      _ -> {:error, :not_found}
    end
  end

  defp fetch_version(key, raw) do
    with {number, ""} <- Integer.parse(to_string(raw)),
         %{status: "published"} = version <- Definitions.get_version(key, number),
         {:ok, definition} <- Definition.from_map(version.definition) do
      {:ok, definition, version}
    else
      # An unpublished version is reported as absent rather than as forbidden:
      # whether a draft exists is itself information a peer has no business
      # learning.
      _ -> {:error, :not_found}
    end
  end

  defp read_only?, do: Application.get_env(:atelier, :transfer_read_only, false)

  defp authenticate(conn, _opts) do
    cond do
      not Environments.serving?() ->
        conn |> send_resp(404, "") |> halt()

      Environments.valid_inbound_key?(presented_key(conn)) ->
        conn

      true ->
        conn |> put_status(:unauthorized) |> json(%{"error" => "invalid key"}) |> halt()
    end
  end

  defp presented_key(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer " <> key | _] -> key
      _ -> List.first(Plug.Conn.get_req_header(conn, "x-agent-builder-key"))
    end
  end
end
