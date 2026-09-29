defmodule Atelier.Environments do
  @moduledoc """
  The registry of peers, and the keys used to reach them.

  ## Where the trust sits

  Possession of a key plus a URL is sufficient — no user identity, no per-agent
  authorization. That is a deliberate simplification, and it is tolerable for
  three specific reasons:

  1. Definitions carry no credentials. A model spec names a provider; resolving
     it into something that can spend money is the host's job, so a stolen
     definition cannot redirect spend.
  2. Definitions carry no customer data. Fixtures can, which is why they are not
     transferred by default.
  3. **A transfer can only ever create a draft.** Making one live requires
     someone logging into the receiving environment and getting a change request
     approved there.

  What a key is *not* is a substitute for the approval gate, and no future
  convenience should let a transfer skip it.

  ## Keys at rest

  Encrypted with a host-supplied secret and never read back into a form. Storing
  them plainly would put every peer's credentials in any database dump; making
  them readable would put them in a screenshot.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query, only: [from: 2]

  alias Atelier.Config
  alias Atelier.Schema.Environment

  @doc "Every registered peer, by name."
  @spec list() :: [Environment.t()]
  def list do
    repo().all(from(e in Environment, where: e.active == true, order_by: [asc: e.name]))
  end

  @doc "One peer by name, or nil."
  @spec get(String.t()) :: Environment.t() | nil
  def get(name) when is_binary(name), do: repo().get_by(Environment, name: name)

  @doc """
  Register a peer.

  Refuses to store a key when no encryption secret is configured, rather than
  falling back to storing it in the clear. A credential quietly written
  unencrypted is worse than one that failed loudly to save.
  """
  @spec register(map()) :: {:ok, Environment.t()} | {:error, term()}
  def register(attrs) do
    changeset = Environment.changeset(%Environment{}, attrs)

    with {:ok, changeset} <- put_encrypted_key(changeset) do
      repo().insert(changeset)
    end
  end

  @doc "Update a peer. Supplying `api_key` rotates it; omitting it leaves it alone."
  @spec update(Environment.t(), map()) :: {:ok, Environment.t()} | {:error, term()}
  def update(%Environment{} = environment, attrs) do
    changeset = Environment.changeset(environment, attrs)

    with {:ok, changeset} <- put_encrypted_key(changeset) do
      repo().update(changeset)
    end
  end

  @doc "Stop using a peer without losing the record that it existed."
  @spec deactivate(Environment.t()) :: {:ok, Environment.t()} | {:error, term()}
  def deactivate(%Environment{} = environment) do
    environment
    |> Environment.changeset(%{active: false})
    |> repo().update()
  end

  @doc "The plaintext key for a peer, or nil. Used to make a request, never to display."
  @spec api_key(Environment.t()) :: String.t() | nil
  def api_key(%Environment{api_key_encrypted: nil}), do: nil

  def api_key(%Environment{api_key_encrypted: encrypted}) do
    case secret() do
      nil -> nil
      secret -> decrypt(encrypted, secret)
    end
  end

  @doc """
  Whether this environment serves the transfer API at all.

  Off unless a key is configured — fail closed. An environment that would accept
  any request because nobody set a key is worse than one that serves nothing.
  """
  @spec serving?() :: boolean()
  def serving?, do: is_binary(inbound_key()) and inbound_key() != ""

  @doc "Constant-time check of a presented key against this environment's own."
  @spec valid_inbound_key?(term()) :: boolean()
  def valid_inbound_key?(candidate) when is_binary(candidate) do
    case inbound_key() do
      key when is_binary(key) and key != "" -> Plug.Crypto.secure_compare(candidate, key)
      _ -> false
    end
  end

  def valid_inbound_key?(_candidate), do: false

  @doc "This environment's own key, which peers present to reach it."
  @spec inbound_key() :: String.t() | nil
  def inbound_key, do: Application.get_env(:atelier, :transfer_key)

  defp put_encrypted_key(changeset) do
    case Ecto.Changeset.get_change(changeset, :api_key) do
      nil ->
        {:ok, changeset}

      key ->
        case secret() do
          nil ->
            {:error, :no_encryption_secret}

          secret ->
            {:ok, Ecto.Changeset.put_change(changeset, :api_key_encrypted, encrypt(key, secret))}
        end
    end
  end

  defp secret do
    case Application.get_env(:atelier, :secret_key) do
      key when is_binary(key) and byte_size(key) >= 16 -> :crypto.hash(:sha256, key)
      _ -> nil
    end
  end

  # The associated data is part of the ciphertext's authentication, so it keeps
  # the name the library had when the first keys were stored: changing it would
  # make every environment already configured unreadable. A name, not a claim.
  @encryption_context "agent_builder_environment"

  defp encrypt(value, secret) do
    Plug.Crypto.MessageEncryptor.encrypt(value, secret, @encryption_context)
  end

  defp decrypt(value, secret) do
    case Plug.Crypto.MessageEncryptor.decrypt(value, secret, @encryption_context) do
      {:ok, plaintext} -> plaintext
      :error -> nil
    end
  end

  defp repo, do: Config.repo!()
end
