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
    output = Output.normalise(assigns.contract.output)

    assigns =
      assigns
      # Required arguments first — they are the ones a caller must supply — then
      # the optional ones. `sort_by` is stable, so authored order holds within
      # each group.
      |> assign(
        :takes,
        Enum.sort_by(ToolContract.variables(assigns.contract), & &1.required, :desc)
      )
      |> assign(:output, output)
      |> assign(:returns?, Output.declared?(output))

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

      <%!-- Only alongside the heading — a page that shows the contract under its
            own "Takes and returns" section already prints the description above
            (heading={false}), and repeating it here reads as a duplicate. --%>
      <p :if={@heading && @contract.description} class="ab-desc">{@contract.description}</p>

      <%!-- Takes/returns read like a function's args in the docs: a caption, then
            each parameter as a mono name with its type and a description under
            it — not a two-column table that strands each label in a wide gap. --%>
      <section class="ab-sig">
        <span class="ab-sig-label">Takes</span>
        <span :if={@takes == []} class="ab-empty">nothing</span>
        <div :if={@takes != []} class="ab-params">
          <div :for={variable <- @takes} class="ab-param">
            <div class="ab-param-head">
              <span class="ab-param-name">{variable.name}</span>
              <span class="ab-param-type">{variable.type}</span>
              <span :if={variable.required} class="ab-pill warn">required</span>
            </div>
            <p :if={variable.description} class="ab-param-desc">{variable.description}</p>
          </div>
        </div>
      </section>

      <section class="ab-sig">
        <span class="ab-sig-label">Returns</span>
        <span :if={not @returns?} class="ab-empty">undeclared</span>
        <div :if={@returns?} class="ab-param">
          <div class="ab-param-head">
            <span class="ab-param-type">{@output.type}</span>
          </div>
          <p :if={@output.description} class="ab-param-desc">{@output.description}</p>
          <div :if={@output.fields != []} class="ab-params ab-params-nested">
            <div :for={field <- @output.fields} class="ab-param">
              <div class="ab-param-head">
                <span class="ab-param-name">{field.name}</span>
                <span class="ab-param-type">{field.type}</span>
              </div>
              <p :if={field.description} class="ab-param-desc">{field.description}</p>
            </div>
          </div>
        </div>
      </section>
    </div>
    """
  end
end
