defmodule Atelier.Chains.Steps do
  @moduledoc """
  Editing a chain's step list, as pure functions.

  A chain version's `steps` is a list of maps the runner reads: `position`,
  `name`, `agent_key`, `agent_version` (nil to follow live), and the
  hand-off keys — `handoff`, `gate`, `verify`, `repair`, `context`. The draft
  editor changes that list one step at a time; each change here returns the
  whole list, renumbered, so positions are never edited by hand and never
  disagree with the order.

  Nothing here touches the database: the caller saves the result as a draft.

  Internal. The public API is `Atelier`.
  """

  @settings ~w(handoff gate verify repair context)

  @doc "The keys a step's settings may carry."
  @spec settings() :: [String.t()]
  def settings, do: @settings

  @doc "Append a step for `agent_key`, named `name` (the key when blank)."
  @spec add(list(), String.t(), String.t() | nil) :: list()
  def add(steps, agent_key, name) do
    step = %{
      "agent_key" => agent_key,
      "name" => present(name) || agent_key,
      "agent_version" => nil,
      "follow_live" => false
    }

    renumber(steps ++ [step])
  end

  @doc "Remove the step at `position`."
  @spec remove(list(), pos_integer()) :: list()
  def remove(steps, position) do
    steps |> Enum.reject(&(&1["position"] == position)) |> renumber()
  end

  @doc "Move the step at `position` one place up or down; the ends stay put."
  @spec move(list(), pos_integer(), :up | :down) :: list()
  def move(steps, position, direction) do
    index = Enum.find_index(steps, &(&1["position"] == position))

    case {index, direction} do
      {nil, _} -> steps
      {0, :up} -> steps
      {i, :down} when i == length(steps) - 1 -> steps
      {i, :up} -> steps |> swap(i - 1, i) |> renumber()
      {i, :down} -> steps |> swap(i, i + 1) |> renumber()
    end
  end

  @doc """
  Replace the settings of the step at `position` with what a form sent.

  `attrs` carries string keys: `name`, `pin` (`"live"` to follow the agent's
  live version, or a version number), `handoff`, `gate`, `verify`,
  `repair_max`, `repair_step`, and `context` as a comma-separated list. Blank
  means unset, so a cleared field removes the setting rather than storing "".
  """
  @spec put_settings(list(), pos_integer(), map()) :: list()
  def put_settings(steps, position, attrs) do
    steps
    |> Enum.map(fn step ->
      if step["position"] == position, do: apply_settings(step, attrs), else: step
    end)
    |> renumber()
  end

  defp apply_settings(step, attrs) do
    step
    |> Map.drop(@settings)
    |> Map.put("name", present(attrs["name"]) || step["name"])
    |> put_pin(attrs["pin"])
    |> put_present("handoff", attrs["handoff"])
    |> put_present("gate", attrs["gate"])
    |> put_present("verify", attrs["verify"])
    |> put_repair(attrs["repair_max"], attrs["repair_step"])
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

  defp put_repair(step, max, repair_step) do
    repair =
      %{}
      |> put_if("max", parse_int(max))
      |> put_if("step", present(repair_step))

    if repair == %{}, do: step, else: Map.put(step, "repair", repair)
  end

  defp put_context(step, value) do
    names =
      value
      |> to_string()
      |> String.split(~r/[,\s]+/, trim: true)

    if names == [], do: step, else: Map.put(step, "context", names)
  end

  @doc "The step at `position`, or nil."
  @spec at(list(), pos_integer()) :: map() | nil
  def at(steps, position), do: Enum.find(steps, &(&1["position"] == position))

  @doc "Positions 1..n in list order."
  @spec renumber(list()) :: list()
  def renumber(steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.map(fn {step, position} -> Map.put(step, "position", position) end)
  end

  defp swap(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)
    list |> List.replace_at(i, b) |> List.replace_at(j, a)
  end

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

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
