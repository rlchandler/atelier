defmodule Atelier.Assistant.Tools do
  @moduledoc """
  A surface's actions as tool specs the runtime can hand to the model.

  These are `Atelier.Tools.Spec` structs rather than any framework's function
  type: the adapter converts them, so the assistant works on whichever runtime
  is installed.

  Three kinds. A **read** tool answers from data. An **apply** tool sends its
  edit to the LiveView that owns the page and waits for what changed — the
  edit lands in the form, unsaved. A **write** tool calls a context function
  as the actor and says what it made, sometimes with somewhere to go next.

  Every tool answers the model with text, and a tool that raises answers
  with the error: the turn goes on, and the person reads what went wrong in
  the chat instead of watching it die.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Tools.Spec

  @apply_timeout 5_000

  @doc "Build the tool specs for `specs`; `env` is what every closure carries."
  @spec build([map()], map()) :: [Spec.t()]
  def build(specs, env) do
    Enum.map(specs, fn spec ->
      %Spec{
        name: spec.name,
        description: spec.description,
        schema: spec.schema,
        run: fn args, _context -> {:ok, run(spec, args || %{}, env)} end
      }
    end)
  end

  @doc false
  def run(spec, args, env) do
    notify(env, {:tool, spec.name})

    case spec.run.(args, env) do
      {:ok, text} -> to_text(text)
      {:ok, text, navigate: path} -> navigate(env, path) && to_text(text)
      {:ok, text, reload: true} -> notify(env, {:reload}) && to_text(text)
      {:apply, edit} -> apply_edit(env, edit)
      {:error, why} -> "error: #{to_text(why)}"
      other -> to_text(other)
    end
  rescue
    error -> "error: #{Exception.message(error)}"
  catch
    :exit, reason -> "error: #{inspect(reason)}"
  end

  # The LiveView applies the edit and answers with what changed; nothing is
  # saved by this, and the person sees it land.
  defp apply_edit(%{live: live}, edit) when is_pid(live) do
    ref = make_ref()
    send(live, {:atelier_assistant, :apply, ref, self(), edit})

    receive do
      {:atelier_assistant, :applied, ^ref, {:ok, summary}} -> "applied: #{summary}"
      {:atelier_assistant, :applied, ^ref, {:error, why}} -> "error: #{to_text(why)}"
    after
      @apply_timeout -> "error: the page did not answer in time"
    end
  end

  defp apply_edit(_env, _edit), do: "error: no page to apply this to"

  defp navigate(env, path) do
    notify(env, {:navigate, path})
    true
  end

  defp notify(%{notify: fun}, event) when is_function(fun, 1) do
    fun.(event)
    true
  end

  defp notify(_env, _event), do: true

  defp to_text(text) when is_binary(text), do: text
  defp to_text(other), do: Atelier.Assistant.Context.json(other)
end
