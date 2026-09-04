defmodule Atelier.Web.ToolCatalogController do
  @moduledoc """
  The tool catalog, over HTTP.

  The builder's own screens are a **client** of this endpoint rather than a
  privileged in-process reader. That is a deliberate constraint on the design:
  if the UI can only see what an API exposes, then a CLI, a CI job, a script, or
  another environment can see it too — and the catalog stops being something you
  have to be inside the application to read.

  Read-only. Authoring a contract goes through the UI, which goes through the
  library's own contexts.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  alias Atelier.Tools

  def index(conn, _params) do
    json(conn, %{
      "format_version" => Atelier.Definition.format_version(),
      "tools" => Enum.map(Tools.list(), &render_tool/1)
    })
  end

  def show(conn, %{"name" => name}) do
    case Tools.get(name) do
      nil -> conn |> put_status(:not_found) |> json(%{"error" => "no such tool"})
      contract -> json(conn, render_tool(contract))
    end
  end

  defp render_tool(contract) do
    %{
      "name" => contract.name,
      "version" => contract.version,
      "description" => contract.description,
      "input_schema" => contract.input_schema,
      "status" => contract.status,
      "side_effect_free" => contract.side_effect_free,
      "invocable" => Tools.invocable?(contract),
      # The implementing module, so a reader's obvious next question — "what does
      # it actually do" — has an answer that points at code.
      "implementation" => contract.name |> Tools.implementation() |> inspect_module()
    }
  end

  defp inspect_module(nil), do: nil
  defp inspect_module(module), do: inspect(module)
end
