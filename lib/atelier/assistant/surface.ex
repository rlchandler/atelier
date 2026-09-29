defmodule Atelier.Assistant.Surface do
  @moduledoc """
  What the assistant can see and do on one screen.

  A surface is the whole of what adding the assistant to a screen takes: what
  it is briefed with (`context/1`), what it may do there (`tools/1`), and what
  the screen is called (`name/0`). The LiveView that renders the screen
  receives the assistant's **apply** edits through its own `assistant_apply/2`
  — the edit lands in the form the person is looking at, unsaved, so they
  read it and save it or not.

  ## Tool specs

  `tools/1` returns a list of maps:

      %{
        name: "put_prompt",
        description: "Replace the system prompt on the working copy.",
        schema: %{"type" => "object", "properties" => %{"prompt" => %{"type" => "string"}}, "required" => ["prompt"]},
        kind: :apply,
        run: fn args, env -> {:apply, {:put_prompt, args["prompt"]}} end
      }

  `kind` is one of:

    * `:read` — `run` returns `{:ok, text}`; nothing changes
    * `:apply` — `run` returns `{:apply, edit}`; the edit goes to the LiveView's
      `assistant_apply/2`, which changes the form and answers with what changed
    * `:write` — `run` returns `{:ok, text}` after calling a context function
      as the actor; it may also return `{:ok, text, navigate: path}` to send the
      person somewhere the write made relevant

  `env` carries `actor`, `assigns` (the LiveView's, as of the turn), and
  `live` (its pid). A tool that raises answers the model with the error, so a
  bad edit is a sentence in the chat rather than a dead turn.
  """

  @type spec :: %{
          name: String.t(),
          description: String.t(),
          schema: map(),
          kind: :read | :apply | :write,
          run: (map(), map() -> term())
        }

  @doc "The screen, as the assistant should call it: \"the draft editor\"."
  @callback name() :: String.t()

  @doc "What the assistant is briefed with: the page, as text."
  @callback context(assigns :: map()) :: String.t()

  @doc "What the assistant may do here."
  @callback tools(assigns :: map()) :: [spec()]

  @doc """
  The apply-edit contract a LiveView with a surface implements:
  `assistant_apply(socket, edit) :: {:ok, socket, summary} | {:error, why}`.
  """
  @callback assistant_apply(socket :: term(), edit :: term()) ::
              {:ok, term(), String.t()} | {:error, String.t()}
  @optional_callbacks assistant_apply: 2

  @doc "A tool spec with the schema defaulted to an object of string properties."
  @spec tool(String.t(), String.t(), map() | [String.t()], :read | :apply | :write, function()) ::
          spec()
  def tool(name, description, schema_or_fields, kind, run) do
    %{
      name: name,
      description: description,
      schema: schema(schema_or_fields),
      kind: kind,
      run: run
    }
  end

  defp schema(%{"type" => _} = schema), do: schema

  defp schema(fields) when is_list(fields) do
    %{
      "type" => "object",
      "properties" => Map.new(fields, &{&1, %{"type" => "string"}}),
      "required" => fields
    }
  end

  defp schema(_), do: %{"type" => "object", "properties" => %{}}
end
