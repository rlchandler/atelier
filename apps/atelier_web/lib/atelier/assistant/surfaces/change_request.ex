defmodule Atelier.Assistant.Surfaces.ChangeRequest do
  @moduledoc """
  A change request: the diff, for a reviewer. It can summarise and comment,
  and nothing else — approving and publishing are people's.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "a change request"

  @impl true
  def context(assigns) do
    cr = assigns[:selected]

    Context.block("The change request", cr && "#{cr.title} · #{cr.status}") <>
      Context.block("What it changes", assigns[:diff] && Context.json(assigns[:diff])) <>
      Context.block("Blockers", Enum.map(assigns[:blockers] || [], &inspect/1)) <>
      Context.block("Required cases", Enum.map(assigns[:required_cases] || [], & &1.name)) <>
      Context.block(
        "Events (type · actor · body)",
        Enum.map(assigns[:events] || [], &"#{&1.type} · #{&1.actor_id} · #{&1.body || ""}")
      ) <>
      Context.block(
        "What you cannot do here",
        "Approve, publish, roll back, or break glass. Offer a summary or a comment instead."
      )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "comment",
        "Post `body` as a comment on the change request, as the person.",
        ["body"],
        :write,
        fn args, env -> comment(args["body"], env) end
      )
    ]
  end

  defp comment(body, env) do
    case env.assigns[:selected] do
      nil ->
        {:error, "no change request selected"}

      cr ->
        {:ok, _} = Atelier.ChangeRequests.comment(cr, env[:actor], body)
        {:ok, "commented", reload: true}
    end
  end
end
