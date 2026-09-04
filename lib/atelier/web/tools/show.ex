defmodule Atelier.Web.Tools.Show do
  @moduledoc """
  Renders a tool contract — what it takes and what it gives back.

  Shared between the tool's own page and anywhere else a contract is worth
  reading in place, for the same reason `Atelier.Web.Definitions.Show`
  exists: two templates showing the same thing eventually disagree, and the one
  that disagrees is always the one nobody looked at.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Schema.ToolContract
  alias Atelier.Tools.Output

  @doc """
  One contract: its name, its arguments, and its result.

  `href` makes the name a link. A tool named on some other screen is a thing you
  will want to go and look at, and the name is where anybody would click.
  """
  attr(:contract, ToolContract, required: true)
  attr(:href, :string, default: nil)
  attr(:heading, :boolean, default: true)

  def contract(assigns) do
    ~H"""
    <div class="ab-tool-contract">
      <div :if={@heading} class="ab-item-head">
        <a :if={@href} class="ab-mono ab-tool-name" href={@href}>{@contract.name}</a>
        <span :if={is_nil(@href)} class="ab-mono ab-tool-name">{@contract.name}</span>
        <span :if={@contract.status != "ready"} class="ab-pill err">
          {String.replace(@contract.status, "_", " ")}
        </span>
        <span :if={@contract.side_effect_free} class="ab-pill ok">read-only</span>
      </div>

      <p :if={@contract.description} class="ab-desc">{@contract.description}</p>

      <dl class="ab-kv">
        <dt>Takes</dt>
        <dd>
          <span :if={ToolContract.variables(@contract) == []} class="ab-empty">nothing</span>
          <ul :if={ToolContract.variables(@contract) != []} class="ab-items">
            <li :for={variable <- ToolContract.variables(@contract)}>
              <span class="ab-item-head">
                <span class="ab-mono">{variable.name}</span>
                <span class="ab-pill mute">{variable.type}</span>
                <span :if={variable.required} class="ab-pill warn">required</span>
              </span>
              <span :if={variable.description} class="ab-desc">{variable.description}</span>
            </li>
          </ul>
        </dd>

        <dt>Returns</dt>
        <dd>
          <span :if={not Output.declared?(Output.normalise(@contract.output))} class="ab-empty">
            undeclared
          </span>
          <div :if={Output.declared?(Output.normalise(@contract.output))}>
            <span class="ab-pill mute">{Output.normalise(@contract.output).type}</span>
            {Output.normalise(@contract.output).description}
            <ul :if={Output.normalise(@contract.output).fields != []} class="ab-items">
              <li :for={field <- Output.normalise(@contract.output).fields}>
                <span class="ab-item-head">
                  <span class="ab-mono">{field.name}</span>
                  <span class="ab-pill mute">{field.type}</span>
                </span>
                <span :if={field.description} class="ab-desc">{field.description}</span>
              </li>
            </ul>
          </div>
        </dd>
      </dl>
    </div>
    """
  end
end
