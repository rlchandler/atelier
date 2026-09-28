defmodule Atelier.Patterns.Chain.Steps do
  @moduledoc """
  Editing a chain's step list, as pure functions.

  A chain is authored as an ordered list of steps: an `agent_key`, a `label`,
  a pin, and the hand-off keys — `handoff`, `gate`, `verify`, `repair`,
  `context`. The draft screen changes that list one step at a time and hands
  the whole list back to the pattern, which recomputes the ids, reads, writes
  and edges from the order.

  A step's `id` travels through every edit it survives, because the id is what
  a run, a trace and an assertion refer to. Only a step that was just added has
  none, and the pattern gives it one.

  Nothing here touches the database: the caller saves the result as a draft.

  Internal. The public API is `Atelier`.
  """

  @settings ~w(handoff gate verify repair context)

  @doc "The keys a step's settings may carry."
  @spec settings() :: [String.t()]
  def settings, do: @settings

  @doc "Append a step for `agent_key`, labelled `label` (the key when blank)."
  @spec add(list(), String.t(), String.t() | nil) :: list()
  def add(steps, agent_key, label) do
    step = %{
      "agent_key" => agent_key,
      "label" => present(label) || agent_key,
      "agent_version" => nil,
      "follow_live" => false
    }

    steps ++ [step]
  end

  @doc "Remove the step at `position`, counting from 1."
  @spec remove(list(), pos_integer()) :: list()
  def remove(steps, position), do: List.delete_at(steps, position - 1)

  @doc "Move the step at `position` one place up or down; the ends stay put."
  @spec move(list(), pos_integer(), :up | :down) :: list()
  def move(steps, position, direction) do
    index = position - 1

    cond do
      index < 0 or index >= length(steps) -> steps
      direction == :up and index == 0 -> steps
      direction == :down and index == length(steps) - 1 -> steps
      direction == :up -> swap(steps, index - 1, index)
      direction == :down -> swap(steps, index, index + 1)
    end
  end

  @doc """
  Replace the settings of the step at `position` with what a form sent.

  `attrs` carries string keys: `label`, `pin` (`"live"` to follow the agent's
  live version, or a version number), `handoff`, `gate`, `verify`,
  `repair_max`, and `context` as a comma-separated list. Blank means unset, so
  a cleared field removes the setting rather than storing `""`.
  """
  @spec put_settings(list(), pos_integer(), map()) :: list()
  def put_settings(steps, position, attrs) do
    List.update_at(steps, position - 1, &apply_settings(&1, attrs))
  end

  @doc "The step at `position`, or nil."
  @spec at(list(), pos_integer()) :: map() | nil
  def at(steps, position), do: Enum.at(steps, position - 1)

  defp apply_settings(step, attrs) do
    step
    |> Map.drop(@settings)
    |> Map.put("label", present(attrs["label"]) || step["label"])
    |> put_pin(attrs["pin"])
    |> put_present("handoff", attrs["handoff"])
    |> put_present("gate", attrs["gate"])
    |> put_present("verify", attrs["verify"])
    |> put_repair(attrs["repair_max"])
    |> put_context(attrs["context"])
  end

  defp put_pin(step, "live"),
    do: step |> Map.put("agent_version", nil) |> Map.put("follow_live", true)

  defp put_pin(step, pin) when is_binary(pin) do
    case Integer.parse(pin) do
      {version, ""} -> step |> Map.put("agent_version", version) |> Map.delete("follow_live")
      _ -> step
    end
  end

  defp put_pin(step, _pin), do: step

  defp put_present(step, key, value) do
    case present(value) do
      nil -> step
      value -> Map.put(step, key, value)
    end
  end

  defp put_repair(step, max) do
    case parse_int(max) do
      nil -> step
      0 -> step
      max -> Map.put(step, "repair", %{"max" => max})
    end
  end

  defp put_context(step, value) do
    names = value |> to_string() |> String.split(~r/[,\s]+/, trim: true)

    if names == [], do: step, else: Map.put(step, "context", names)
  end

  defp swap(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)
    list |> List.replace_at(i, b) |> List.replace_at(j, a)
  end

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} when int >= 0 -> int
      _ -> nil
    end
  end

  defp parse_int(_value), do: nil

  defp present(nil), do: nil

  defp present(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present(value), do: value
end
