defmodule Atelier.Web.MCPController do
  @moduledoc """
  Serves the tool catalog to MCP clients.

  A contract is a name, a description, and an input schema, which is exactly
  MCP's `tools/list` shape — so this is a rename rather than a translation, and
  it makes contracts authored here readable by an editor, another agent runtime,
  or a coding assistant.

  **We serve MCP; we do not consume it.** Importing another server's tools would
  mean remote execution we do not control, per-server auth, schema drift arriving
  unannounced, and a publish gate that depends on a third party being up — and it
  would breach the contract/implementation split this package is built on, since
  a tool whose behaviour lives on someone else's server is exactly what that
  split exists to prevent. External capabilities get a local implementation that
  calls them, reviewed as code.

  ## Scope

  A deliberate subset: `initialize`, `tools/list`, and `ping`. There is no
  `tools/call`, because calling a tool is execution and execution belongs to the
  agent runtime, not to a catalog. Unknown methods get a proper JSON-RPC
  "method not found" rather than a 500.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  alias Atelier.Tools

  @protocol_version "2024-11-05"
  @method_not_found -32_601
  @invalid_request -32_600

  def handle(conn, %{"jsonrpc" => "2.0", "method" => method} = params) do
    id = Map.get(params, "id")

    case dispatch(method) do
      {:ok, result} -> json(conn, %{"jsonrpc" => "2.0", "id" => id, "result" => result})
      {:error, code, message} -> json(conn, error(id, code, message))
    end
  end

  def handle(conn, params) do
    conn
    |> put_status(:bad_request)
    |> json(error(Map.get(params, "id"), @invalid_request, "expected a JSON-RPC 2.0 request"))
  end

  defp dispatch("initialize") do
    {:ok,
     %{
       "protocolVersion" => @protocol_version,
       "capabilities" => %{"tools" => %{"listChanged" => false}},
       "serverInfo" => %{"name" => "atelier", "version" => "0.1.0-dev"}
     }}
  end

  defp dispatch("tools/list"), do: {:ok, %{"tools" => Tools.mcp_tools()}}
  defp dispatch("ping"), do: {:ok, %{}}

  defp dispatch("tools/call") do
    {:error, @method_not_found,
     "this server publishes tool definitions; calling them is the agent runtime's job"}
  end

  defp dispatch(method), do: {:error, @method_not_found, "unknown method: #{method}"}

  defp error(id, code, message) do
    %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => message}}
  end
end
