defmodule Atelier.Actor do
  @moduledoc """
  Who is doing this, and what they are allowed to do.

  The library cannot know who a user is — that is the host's question — so an
  actor is passed in rather than looked up. What the library owns is the *rules*:
  that an author cannot approve their own change, that publishing needs the
  publish permission, that an anonymous request can look but not ship.

  ## Four permissions, bought separately

  `:view`, `:draft`, `:execute`, `:approve`, `:publish`. Reading, spending money
  on test runs, *making something happen*, blessing a change, and shipping it
  carry different risk, and collapsing them into one "admin" flag means the
  person who only needed to read a prompt ends up able to publish one.

  `:approve` is the one that must not be handed out by default. It is the whole
  gate.

  `:execute` is the one that is not about the builder at all. Drafting means you
  may spend money on a model; executing means a tool runs — a file is written, a
  plan is applied. Those are different questions with different answers, and the
  people who may review a prompt are not necessarily the people who may run
  OpenTofu.

  ## Anonymous

  A request authenticated by a shared secret is authenticated as a *request*, not
  as a person. That is fine for looking at things and useless for approving them:
  an approval by "whoever had the token" is not an approval. `anonymous/0` can
  view, and nothing else.
  """

  @enforce_keys [:id]
  defstruct [:id, :name, permissions: []]

  @type permission :: :view | :draft | :execute | :approve | :publish
  @type t :: %__MODULE__{id: String.t(), name: String.t() | nil, permissions: [permission()]}

  @permissions [:view, :draft, :execute, :approve, :publish]

  @doc "Every permission the library understands."
  @spec permissions() :: [permission()]
  def permissions, do: @permissions

  @doc "An identified person with the given permissions."
  @spec new(String.t(), keyword()) :: t()
  def new(id, opts \\ []) when is_binary(id) do
    %__MODULE__{
      id: id,
      name: Keyword.get(opts, :name),
      permissions:
        opts |> Keyword.get(:permissions, [:view]) |> Enum.filter(&(&1 in @permissions))
    }
  end

  @doc """
  Nobody in particular — a request that carried a valid secret and no identity.

  Deliberately not a person. Approving requires being one.
  """
  @spec anonymous() :: t()
  def anonymous, do: %__MODULE__{id: "anonymous", name: nil, permissions: [:view]}

  @doc "Whether this actor holds a permission."
  @spec can?(t() | nil, permission()) :: boolean()
  def can?(%__MODULE__{permissions: permissions}, permission), do: permission in permissions
  def can?(_actor, _permission), do: false

  @doc "Whether this actor is an identified person rather than an anonymous request."
  @spec identified?(t() | nil) :: boolean()
  def identified?(%__MODULE__{id: "anonymous"}), do: false
  def identified?(%__MODULE__{id: id}), do: is_binary(id) and id != ""
  def identified?(_actor), do: false
end
