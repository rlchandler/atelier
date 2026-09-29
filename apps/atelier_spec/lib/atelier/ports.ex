defmodule Atelier.Ports do
  @moduledoc """
  Every behaviour a host or an adapter implements, as data.

  Four packages now, and a fifth the day somebody writes an adapter for another
  framework. What holds them together is this list: a port is a contract one
  package declares and another package satisfies, and the set of them *is* the
  extension story. It was a paragraph in `Atelier.API` that had drifted to
  saying "six behaviours" above a list of eight — a list nothing checked.

  This is checked. Every entry has to be a module that really declares
  callbacks, and every public module that declares callbacks has to be an entry,
  so a behaviour cannot be added without appearing here and an entry cannot rot
  into a module that no longer is one.

  It lives in `atelier_spec` because a port belongs to the specification rather
  than to any implementation of it: an adapter author reads this package to find
  out what they have to write, and takes no database with them to do it.

  A port is a behaviour. `Atelier.Traces.Capture` is not one and is not here:
  an adapter *calls* it to record what an agent did, which makes it part of the
  public API and not a contract anybody satisfies.

  ## Who implements what

  `:host` — an application installing this library writes it.
  `:adapter` — a runtime package for one agent framework writes it.
  Both are optional unless the entry says otherwise.
  """

  @typedoc "Which kind of package satisfies a port."
  @type implementor :: :host | :adapter

  @typedoc "One port: the behaviour, who writes it, the package that declares it, and why."
  @type t :: %{
          module: module(),
          implementor: implementor(),
          package: :atelier_spec | :atelier,
          required: boolean(),
          summary: String.t()
        }

  # Ordered as somebody meets them: what you must write, what you write to run
  # agents at all, then what you add when you want more than the default.
  @ports [
    %{
      module: Atelier.Tool,
      implementor: :host,
      package: :atelier_spec,
      required: true,
      summary: "One per tool: what the model may call, and what running it does."
    },
    %{
      module: Atelier.Runtime,
      implementor: :adapter,
      package: :atelier,
      required: true,
      summary: "Builds and runs an agent on one framework. Without one nothing runs."
    },
    %{
      module: Atelier.Tools.Registry,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "Where tools come from, when they are not a list of modules in config."
    },
    %{
      module: Atelier.Middleware.Registry,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "Where middleware comes from, when it is not a list in config."
    },
    %{
      module: Atelier.Context.Registry,
      implementor: :host,
      package: :atelier,
      required: false,
      summary:
        "Which context variables each call site supplies, so publishing refuses " <>
          "a prompt asking for one it cannot get."
    },
    %{
      module: Atelier.Patterns.Pattern,
      implementor: :host,
      package: :atelier_spec,
      required: false,
      summary: "A shape of composition: what it normalises to, and what is legal."
    },
    %{
      module: Atelier.Engine.Host,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "What a host adds inside a node: context, agent options, verification."
    },
    %{
      module: Atelier.Engine.Driver,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "The loop between nodes, with the decisions left to the host."
    },
    %{
      module: Atelier.Correlation.Links,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "Where a correlation value leads, so a trace links back to the host."
    },
    %{
      module: Atelier.Files,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "Which tools write files, and where those may be read back."
    },
    %{
      module: Atelier.Assistant.Surface,
      implementor: :host,
      package: :atelier,
      required: false,
      summary: "What the assistant can read and do on one screen."
    }
  ]

  @doc "Every port."
  @spec all() :: [t()]
  def all, do: @ports

  @doc "Every port module, in declaration order."
  @spec modules() :: [module()]
  def modules, do: Enum.map(@ports, & &1.module)

  @doc "The ports one kind of package satisfies."
  @spec for(implementor()) :: [t()]
  def for(implementor) when implementor in [:host, :adapter],
    do: Enum.filter(@ports, &(&1.implementor == implementor))

  @doc "The ports nothing runs without."
  @spec required() :: [t()]
  def required, do: Enum.filter(@ports, & &1.required)

  @doc "One port by module, or nil."
  @spec get(module()) :: t() | nil
  def get(module) when is_atom(module), do: Enum.find(@ports, &(&1.module == module))

  @doc "Whether `module` is a declared port."
  @spec port?(module()) :: boolean()
  def port?(module) when is_atom(module), do: get(module) != nil
end
