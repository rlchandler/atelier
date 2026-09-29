defmodule Atelier.Web.Layouts do
  @moduledoc """
  The chrome around the builder's screens, and the styles that make them legible.

  ## The script tag is not optional

  A LiveView page without the client bundle renders perfectly and does nothing:
  every `phx-click` is inert, and the failure is silent because the markup is
  correct. `Phoenix.LiveViewTest` drives the LiveView process directly and never
  loads a browser, so a full green test suite proves nothing about this — which
  is exactly how it got shipped once already.

  The bundle loaded is the **host's**, not one this package ships. That is
  deliberate rather than lazy: the client has to match the host's
  `phoenix_live_view` version, and a copy vendored here would skew the first time
  a consumer upgraded.

      config :atelier,
        endpoint: MyAppWeb.Endpoint,
        live_socket_js: "/assets/js/app.js"

  Two details that a hand-written script tag gets wrong, and a generated Phoenix
  layout gets right:

    * **`phx-track-static`.** LiveView compares the static assets it rendered
      against the ones the client holds, and forces a full page load when they
      differ. Without it, a client that reconnects after a deploy keeps a bundle
      the server has moved on from, and the resulting breakage looks like
      anything except a caching problem.

    * **Digested paths.** In production `Phoenix.Endpoint.static_path/1` resolves
      `/assets/js/app.js` to its content-hashed name, which is what makes a
      far-future cache header safe. A raw string skips that, so browsers cache
      the old bundle indefinitely. The endpoint is configurable precisely so this
      can be resolved rather than guessed; without one it falls back to the raw
      path and says so in the docs rather than silently shipping a stale-cache
      bug.

  ## Styles

  CSS is **inlined into the root layout** rather than served from
  `priv/static`. A static route means a plug the host has to mount, a
  cache-busting scheme, and a Content-Security-Policy conversation with every
  consumer — all to avoid one page-weight-sized `<style>` block on an internal
  tool nobody loads in a loop. If the stylesheet grows past the point where that
  trade holds, a cache-busted route is the upgrade.

  There is no host theme to inherit and no guarantee of one, so the palette is
  defined here and follows the viewer's system preference.

  Controls are styled rather than left native, which is not a polish detail on
  these screens: a draft editor is mostly buttons, inputs, and a textarea, so
  leaving them to the browser meant bevelled OS widgets sitting inside a flat
  card design — a collision that reads worse than no styling at all. Native
  controls also do not follow a palette, so the dark block was only ever half
  true until `color-scheme` was declared alongside it.

  The `<style>` element is emitted through `raw/1` rather than written as markup
  with the CSS interpolated into it: HEEx treats the contents of `<style>` and
  `<script>` as literal text, so `{...}` inside one does not evaluate — it ships
  the interpolation as characters and leaves the page unstyled.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  import Phoenix.HTML, only: [raw: 1]

  alias Atelier.Definition
  alias Atelier.Web.Paths

  @doc "The outer document. Referenced as `root_layout: {__MODULE__, :root}`."
  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <title>{assigns[:page_title] || "Atelier"}</title>
        {raw("<style>" <> styles() <> "</style>")}
        <script defer phx-track-static type="text/javascript" src={live_socket_js()}>
        </script>
        {raw("<script>" <> dictation_js() <> "</script>")}
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end

  @doc """
  The page: a fixed left column and a scrolling right panel.

  The left column carries navigation and, while a draft is open, what has
  changed — both things you want visible *while* you work rather than after
  scrolling back to them. Only the right panel scrolls, so the actions that
  apply to the whole draft stay reachable from anywhere in it.

  Everything the builder renders goes through here, so a screen only writes its
  own content.
  """
  attr(:title, :string, required: true)
  attr(:subtitle, :string, default: nil)
  attr(:prefix, :string, required: true)
  attr(:agent_key, :string, default: nil)

  attr(:subject, :any,
    default: nil,
    doc:
      "`{kind, key}` for a tool's or a composition's testing screens, which get a sub-nav like an agent's"
  )

  attr(:active, :atom, default: nil)
  attr(:diff, :any, default: nil)
  attr(:draft?, :boolean, default: false)

  attr(:draft_scoped, :boolean,
    default: false,
    doc: "the page carries its own open/manage-draft controls, so the header CTA is redundant"
  )

  attr(:ai, :any,
    default: nil,
    doc:
      "the assistant's state (`Atelier.Web.Assistant`) for a screen with a surface; nil for one without"
  )

  slot(:breadcrumb)
  slot(:actions)
  slot(:title_suffix, doc: "trails the title in the same line, e.g. a key beside a name")
  slot(:title_meta, doc: "inline beside the page title, e.g. a version pill")
  slot(:inner_block, required: true)

  def shell(assigns) do
    # Resolve the agent once: the nav heading needs its name, and the "Draft"
    # link and the "Open Draft" call-to-action both key off whether a draft is
    # already open (an agent carries its open draft as `draft_version_id`).
    agent = assigns.agent_key && Atelier.Definitions.get_agent_by_key(assigns.agent_key)
    has_draft = is_struct(agent) and not is_nil(agent.draft_version_id)

    assigns =
      assigns
      |> assign(:agent_name, agent_name(agent) || assigns.agent_key)
      |> assign(:has_draft, has_draft)
      # Offer to start one only where there is not one already and the page does
      # not carry its own draft controls (the draft/fixtures/runs workspace does).
      |> assign(
        :draft_cta?,
        is_binary(assigns.agent_key) and not assigns.draft_scoped and not has_draft
      )

    ~H"""
    <div class="ab-shell">
      <aside class="ab-side">
        <%!-- On a phone the nav folds behind this; on a desk it is never shown.
              A checkbox rather than a script, so it works before the socket
              connects and a page navigation resets it. --%>
        <input type="checkbox" id="ab-menu-toggle" class="ab-menu-toggle" />
        <div class="ab-side-head">
          <%!-- The Delegation mark: three carets on one axis, each hand-off
                narrower than the last. Always to the left of the wordmark. --%>
          <a class="ab-brand" href={Paths.index(@prefix)}>
            <svg
              class="ab-logo"
              viewBox="0 0 48 48"
              fill="none"
              stroke-width="2.8"
              stroke-linecap="square"
              aria-hidden="true"
            >
              <path d="M9 16l15 12 15-12" class="ab-logo-a" />
              <path d="M15 27l9 7 9-7" class="ab-logo-b" />
              <path d="M20 36l4 3 4-3" class="ab-logo-c" />
            </svg>
            <span>Atelier</span>
          </a>
          <label for="ab-menu-toggle" class="ab-menu-button">Menu</label>
        </div>

        <nav class="ab-nav">
          <a href={Paths.index(@prefix)} class={nav_class(@active, :agents)}>Agents</a>

          <div :if={@agent_key} class="ab-subnav">
            <a href={Paths.agent(@prefix, @agent_key)} class="ab-subnav-head">
              {@agent_name}
            </a>

            <div class="ab-subnav-body">
              <a
                :if={@has_draft}
                href={Paths.draft(@prefix, @agent_key)}
                class={nav_class(@active, :draft)}
              >
                Draft
              </a>

              <%= for {group, items} <- agent_nav(@prefix, @agent_key) do %>
                <div class="ab-subnav-group">
                  <span class="ab-subnav-head">{group}</span>
                  <div class="ab-subnav-body">
                    <a :for={{label, path, id} <- items} href={path} class={nav_class(@active, id)}>
                      {label}
                    </a>
                  </div>
                </div>
              <% end %>
            </div>
          </div>

          <a href={Paths.traces(@prefix)} class={nav_class(@active, :traces)}>Traces</a>
          <a href={Paths.tools(@prefix)} class={nav_class(@active, :tools)}>Tools</a>
          <.subject_subnav
            :if={match?({:tool, _}, @subject)}
            subject={@subject}
            prefix={@prefix}
            active={@active}
          />
          <a href={Paths.compositions(@prefix)} class={nav_class(@active, :compositions)}>Compositions</a>
          <.subject_subnav
            :if={match?({:composition, _}, @subject)}
            subject={@subject}
            prefix={@prefix}
            active={@active}
          />
          <a href={Paths.environments(@prefix)} class={nav_class(@active, :environments)}>
            Environments
          </a>
        </nav>

        <.changed_panel :if={@draft?} diff={@diff} />
      </aside>

      <main class="ab-main">
        <header class="ab-bar">
          <div class="ab-bar-crumbs ab-crumbs">
            <span :if={@breadcrumb == []}>{@title}</span>
            {render_slot(@breadcrumb)}
          </div>
          <div :if={@actions != [] or @draft_cta? or @ai} class="ab-bar-actions">
            <a
              :if={@draft_cta?}
              href={Paths.draft(@prefix, @agent_key)}
              class="ab-button ab-primary"
            >
              Open Draft
            </a>
            {render_slot(@actions)}
            <button
              :if={@ai && not @ai.open?}
              type="button"
              phx-click="ai_open"
              class="ab-ask"
              title="Ask the assistant about this page, or for a change"
            >
              ✦ Ask
            </button>
          </div>
        </header>

        <div class="ab-panel">
          <div class="ab-title-row">
            <h1 class="ab-title">{@title}</h1>
            <span :if={@title_meta != []} class="ab-title-meta">{render_slot(@title_meta)}</span>
          </div>
          <div :if={@title_suffix != []} class="ab-title-key">{render_slot(@title_suffix)}</div>
          <p :if={@subtitle} class="ab-sub">{@subtitle}</p>

          {render_slot(@inner_block)}
        </div>
      </main>

      <Atelier.Web.Assistant.panel :if={@ai && @ai.open?} ai={@ai} />
    </div>
    """
  end

  # A tool's or a composition's testing screens, under its entry in the nav, the way
  # an agent's sit under the agent. Same three words, same order.
  attr(:subject, :any, required: true)
  attr(:prefix, :string, required: true)
  attr(:active, :atom, default: nil)

  defp subject_subnav(%{subject: {kind, key}} = assigns) do
    assigns = assign(assigns, kind: kind, key: key, has_draft: composition_draft?(kind, key))

    ~H"""
    <div class="ab-subnav">
      <a href={Paths.subject(@prefix, @kind, @key)} class="ab-subnav-head">
        {subject_name(@kind, @key)}
      </a>
      <div class="ab-subnav-body">
        <%!-- Like an agent's: the draft is a place, listed while it exists. --%>
        <a :if={@has_draft} href={Paths.composition_draft(@prefix, @key)} class={nav_class(@active, :draft)}>
          Draft
        </a>
        <%!-- Traces are the run record, not a testing artifact, so they sit at
              the top of the sub-nav — a peer of the global "Traces" link, not a
              fourth entry inside "testing". --%>
        <a
          :if={@kind == :composition}
          href={Paths.composition_traces(@prefix, @key)}
          class={nav_class(@active, :composition_traces)}
        >
          Traces
        </a>
        <div class="ab-subnav-group">
          <span class="ab-subnav-head">testing</span>
          <div class="ab-subnav-body">
            <a
              :for={{label, segment, id} <- testing_nav()}
              href={Paths.testing(@prefix, @kind, @key, [segment])}
              class={nav_class(@active, id)}
            >
              {label}
            </a>
          </div>
        </div>
        <%!-- A composition publishes through a change request, like an agent; a
              tool's contract does not, so only a composition gets the link. --%>
        <div :if={@kind == :composition} class="ab-subnav-group">
          <span class="ab-subnav-head">history</span>
          <div class="ab-subnav-body">
            <a href={Paths.composition_changes(@prefix, @key)} class={nav_class(@active, :changes)}>
              Change Requests
            </a>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp composition_draft?(:composition, key) do
    case Atelier.Compositions.get(key) do
      %{draft_version_id: id} -> not is_nil(id)
      _ -> false
    end
  end

  defp composition_draft?(_kind, _key), do: false

  defp testing_nav do
    [
      {"Fixtures", "fixtures", :fixtures},
      {"Test Cases", "cases", :cases},
      {"Runs", "runs", :runs}
    ]
  end

  # A subject's display name for the nav heading: an agent's or a composition's stored
  # name, falling back to the key. A tool's name is its key, so it is shown as-is.
  defp subject_name(:agent, key), do: named(Atelier.Definitions.get_agent_by_key(key), key)
  defp subject_name(:composition, key), do: named(Atelier.Compositions.get(key), key)
  defp subject_name(_kind, key), do: key

  defp named(%{name: name}, _key) when is_binary(name) and name != "", do: name
  defp named(_record, key), do: key

  # Below the nav rather than in the scrolling panel: watching what you are
  # changing while you change it is the whole value, and it had none at the
  # bottom of a page you had to leave the edit to reach.
  attr(:diff, :any, default: nil)

  defp changed_panel(assigns) do
    ~H"""
    <div class="ab-changed">
      <h2>Changed from live</h2>
      <p :if={is_nil(@diff) || @diff["identical"]} class="ab-empty">Nothing changed yet.</p>
      <ul :if={@diff && !@diff["identical"]} class="ab-mono">
        <li :for={label <- @diff["changed"]}>{label}</li>
      </ul>
    </div>
    """
  end

  # What is *not* the draft. A draft is a prompt, a model and a set of tools, and
  # those live together on one page. These four are the agent over time, and they
  # were siblings of the draft only because the nav was one flat list.
  #
  # Two groups rather than one, because they answer different questions: what
  # have I tried, and what has shipped.
  defp agent_nav(prefix, key) do
    [
      {"testing",
       [
         {"Fixtures", Paths.fixtures(prefix, key), :fixtures},
         {"Test cases", Paths.cases(prefix, key), :cases},
         {"Runs", Paths.runs(prefix, key), :runs},
         {"Traces", Paths.agent_traces(prefix, key), :agent_traces}
       ]},
      {"history",
       [
         {"Change Requests", Paths.changes(prefix, key), :changes},
         {"Versions", Paths.versions(prefix, key), :versions}
       ]}
    ]
  end

  defp nav_class(active, id) when active == id, do: "ab-nav-item is-active"
  defp nav_class(_active, _id), do: "ab-nav-item"

  @doc """
  An agent's display name for headings and breadcrumbs, falling back to its key
  when there is no agent under it, or it has no stored name.
  """
  def agent_display_name(nil), do: nil

  def agent_display_name(key) do
    case Atelier.Definitions.get_agent_by_key(key) do
      %{name: name} when is_binary(name) and name != "" -> name
      _ -> key
    end
  end

  # The stored name of an already-resolved agent, or nil to fall back to its key.
  defp agent_name(%{name: name}) when is_binary(name) and name != "", do: name
  defp agent_name(_agent), do: nil

  @doc """
  Says that this agent's prompt is assembled by the host at runtime.

  Renders nothing for an ordinary agent. For one where it applies, it is the
  first thing on the page, because everything below it — the diff, the runs, the
  review gate — is about a version that will not be the prompt production sends.
  """
  attr(:definition, :any, default: nil)

  def runtime_prompt_notice(assigns) do
    ~H"""
    <div :if={@definition && Definition.prompt_assembled_at_runtime?(@definition)} class="ab-card">
      <h2>Edits here do not reach production</h2>
      <p>
        This application assembles this agent's prompt when it runs, from its own
        code, rather than from the version published here. You can draft, run, and
        publish — and what production sends will not change.
      </p>
      <p class="ab-empty">
        The version below is still the record of what was intended, and is worth
        keeping accurate. It is not what the model is given.
      </p>
    </div>
    """
  end

  @doc """
  A modal: a titled panel over the page, dismissed by its own close control.

  For editing one facet of the thing the page is about, where a permanent panel
  would crowd out the thing itself. The draft page uses two — the model and the
  tool selection — so that the prompt keeps the page and the other two keep a
  single line each until you want them.

  Deliberately not `<dialog>`: it needs no JavaScript beyond the click that
  opens it, and a server-rendered panel cannot get out of step with the state it
  is editing.
  """
  attr(:title, :string, required: true)
  attr(:on_close, :string, default: "close_modal")

  attr(:wide, :boolean,
    default: false,
    doc: "for reading a file, where the width is the content's"
  )

  slot(:inner_block, required: true)
  slot(:footer)

  def modal(assigns) do
    ~H"""
    <div class="ab-modal-backdrop">
      <%!-- Closes on a click outside the panel (the dim) via `phx-click-away`.
            Not a backdrop `phx-click` paired with `stopPropagation` on the panel:
            that stops every click inside the panel from reaching LiveView too, so
            the ✕ and the footer buttons did nothing. --%>
      <div class={["ab-modal", @wide && "ab-modal-wide"]} phx-click-away={@on_close}>
        <header class="ab-modal-head">
          <h2>{@title}</h2>
          <button type="button" phx-click={@on_close} aria-label="Close">✕</button>
        </header>

        <div class="ab-modal-body">{render_slot(@inner_block)}</div>

        <footer :if={@footer != []} class="ab-modal-foot">{render_slot(@footer)}</footer>
      </div>
    </div>
    """
  end

  @doc false
  # The host's LiveView client bundle, digest-resolved where possible. Without it
  # the page is markup and nothing else.
  def live_socket_js do
    # `||` rather than `get_env/3`'s default, because a key explicitly set to nil
    # is a set key: the default never fires, `src` renders as no attribute at
    # all, and the page looks right while every phx-click is inert. That is the
    # exact failure this bundle is here to prevent, so it does not get to happen
    # by way of a config typo.
    path = Application.get_env(:atelier, :live_socket_js) || "/assets/js/app.js"

    case Application.get_env(:atelier, :endpoint) do
      nil -> path
      endpoint -> static_path(endpoint, path)
    end
  end

  @doc false
  # Talking instead of typing, in the Ask panel. The browser's own speech
  # recognition, when it has one; what it hears goes into the textarea, where
  # the person edits it or sends it as it is. Plain DOM rather than a hook,
  # because the library rides on the host's LiveView bundle and cannot
  # register hooks in it; delegation on the document survives every patch.
  # Sending an `input` event is what tells LiveView the box changed.
  def dictation_js do
    """
    (function () {
      var Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
      if (!Recognition) { document.documentElement.classList.add("ab-no-speech"); return; }
      var active = null;
      function tell(box) { box.dispatchEvent(new Event("input", { bubbles: true })); }
      function stop() {
        if (!active) return;
        var a = active; active = null;
        try { a.rec.stop(); } catch (e) {}
        a.button.classList.remove("is-listening");
        a.button.setAttribute("aria-pressed", "false");
        a.button.textContent = a.label;
        tell(a.box);
      }
      document.addEventListener("click", function (event) {
        var button = event.target.closest("[data-atelier-dictate]");
        if (!button) return;
        event.preventDefault();
        if (active) { var same = active.button === button; stop(); if (same) return; }
        var box = document.getElementById(button.getAttribute("data-atelier-dictate"));
        if (!box || box.disabled) return;
        var rec = new Recognition();
        rec.continuous = true; rec.interimResults = true; rec.lang = document.documentElement.lang || "en-US";
        var base = box.value.trim(); var heard = "";
        rec.onresult = function (e) {
          var finals = "", interim = "";
          for (var i = 0; i < e.results.length; i++) {
            var t = e.results[i][0].transcript;
            if (e.results[i].isFinal) finals += t; else interim += t;
          }
          heard = finals;
          box.value = [base, (finals + interim).trim()].filter(Boolean).join(" ");
          box.scrollTop = box.scrollHeight;
        };
        rec.onerror = function () { stop(); };
        rec.onend = function () { if (active && active.rec === rec) stop(); };
        active = { rec: rec, button: button, box: box, label: button.textContent };
        button.classList.add("is-listening");
        button.setAttribute("aria-pressed", "true");
        button.textContent = "■ Stop";
        box.focus();
        try { rec.start(); } catch (e) { stop(); }
      });
    })();
    """
  end

  # `static_path/1` exists on every Phoenix endpoint, but a misconfigured module
  # should cost a cache-busting suffix rather than the whole page.
  defp static_path(endpoint, path) do
    endpoint.static_path(path)
  rescue
    _ -> path
  end

  defp styles do
    """
    /* Moss-led. One green family carries ground, structure, action and status;
       walnut is kept for hairlines, edge marks and small labels only. The
       values are the design's moss scale: 50 #eef3f0, 100 #dde7e2, 200 #bcd0c8,
       300 #8aa79c, 400 #5e8175, 500 #46685c (anchor), 600 #365046, 700 #2b3f37,
       900 #16211c. */
    :root {
      --ab-bg: #eef1ea; --ab-surface: #f7f9f6; --ab-raised: #eef3f0; --ab-fill: #dde7e2;
      --ab-ink: #1b211e; --ab-ink-2: #5e8175; --ab-prose: #365046; --ab-heading: #1e2c26;
      --ab-line: #bcd0c8; --ab-line-2: #8aa79c;
      --ab-accent: #46685c; --ab-accent-2: #365046; --ab-accent-3: #2b3f37; --ab-on-accent: #eef3f0;
      --ab-ok: #46685c; --ab-warn: #8a6a2f; --ab-err: #a4442f;
      --ab-walnut: #3a2e27; --ab-wordmark: #3a2e27;
      --ab-logo-1: #46685c; --ab-logo-2: #3a2e27; --ab-logo-trail: .55;
      --ab-shadow: 0 1px 0 rgba(255,255,255,.7) inset, 0 12px 30px -22px rgba(22,33,28,.5);
      --ab-mono: "SF Mono", ui-monospace, Menlo, monospace;
      --ab-serif: "Iowan Old Style", "Palatino Linotype", "Book Antiqua", Georgia, serif;
      --ab-sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, sans-serif;
      /* Native widgets — checkbox, caret, scrollbar — take their colours from
         the UA, not from these variables. Without this the dark palette applied
         to everything the stylesheet drew and nothing the browser drew. */
      color-scheme: light dark;
    }
    /* Night: moss at its darkest rather than soot, so the bench stays one
       family. Walnut is the only warm mark left, and the logo goes one colour. */
    @media (prefers-color-scheme: dark) {
      :root {
        --ab-bg: #16211c; --ab-surface: #1e2c26; --ab-raised: #16211c; --ab-fill: #2b3f37;
        --ab-ink: #dde7e2; --ab-ink-2: #8aa79c; --ab-prose: #8aa79c; --ab-heading: #eef3f0;
        --ab-line: #2b3f37; --ab-line-2: #46685c;
        --ab-accent: #8fb7a1; --ab-accent-2: #a7c9b6; --ab-accent-3: #dde7e2; --ab-on-accent: #16211c;
        --ab-ok: #8fbf87; --ab-warn: #e0b356; --ab-err: #e2876f;
        --ab-walnut: #b09a86; --ab-wordmark: #eef3f0;
        --ab-logo-1: #8fb7a1; --ab-logo-2: #8fb7a1; --ab-logo-trail: 1;
        --ab-shadow: 0 0 0 1px rgba(255,255,255,.03) inset, 0 12px 30px -22px rgba(0,0,0,.8);
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0; background: var(--ab-bg); color: var(--ab-ink);
      font: 15px/1.55 var(--ab-sans);
    }
    /* Two columns. Only the right one scrolls, so the nav, what has changed, and
       the actions that apply to the whole draft stay put however far you read. */
    .ab-shell { display: flex; height: 100vh; overflow: hidden; }
    .ab-side { width: 15rem; flex: 0 0 15rem; border-right: 1px solid var(--ab-line);
      background: var(--ab-surface); padding: 1rem .9rem; display: flex;
      flex-direction: column; gap: 1rem; overflow: hidden; }
    .ab-main { flex: 1; min-width: 0; display: flex; flex-direction: column; overflow: hidden; }
    .ab-bar { display: flex; gap: .6rem; align-items: center; flex-wrap: wrap;
      padding: .7rem 1.25rem; border-bottom: 1px solid var(--ab-line);
      background: var(--ab-surface); }
    .ab-bar-crumbs { flex: 1; min-width: 0; }
    .ab-bar-actions { display: flex; gap: .5rem; align-items: center; flex-wrap: wrap; }
    .ab-held { color: var(--ab-ink-2); font-size: .78rem; }
    .ab-panel { flex: 1; overflow-y: auto; padding: 1.4rem 1.25rem 5rem; }
    .ab-panel > * { max-width: 58rem; }
    /* A wide data table needs the screen, not the readable-prose column — opt it
       out of the 58rem cap so its columns are not crushed on a large display. */
    .ab-panel > .ab-wide { max-width: none; }

    /* The lockup: mark 1.5× the wordmark's cap height, nudged up and pulled in
       so it sits tight to the "A". Never stacked. */
    .ab-brand { display: flex; align-items: center; gap: 0; text-decoration: none;
      font-family: var(--ab-serif); font-size: 1.24rem; font-weight: 400;
      letter-spacing: -.01em; color: var(--ab-wordmark); line-height: 1; }
    .ab-logo { width: 30px; height: 30px; flex: none; position: relative; top: -2px;
      margin-right: -4px; }
    .ab-logo-a, .ab-logo-c { stroke: var(--ab-logo-1); }
    .ab-logo-b { stroke: var(--ab-logo-2); }
    .ab-logo-c { opacity: var(--ab-logo-trail); }
    .ab-side-head { display: flex; align-items: center; justify-content: space-between; }
    .ab-menu-toggle, .ab-menu-button { display: none; }

    .ab-nav { display: flex; flex-direction: column; gap: .1rem; overflow-y: auto; }
    .ab-nav-item { display: block; padding: .32rem .5rem; border-radius: 5px;
      color: var(--ab-ink); text-decoration: none; font-size: .88rem; }
    .ab-nav-item:hover { background: var(--ab-raised); }
    /* Walnut's one job on the bench: the edge mark on the current page. */
    .ab-nav-item.is-active { background: var(--ab-fill); color: var(--ab-accent-3);
      font-weight: 600; box-shadow: inset 3px 0 0 var(--ab-walnut); }
    .ab-subnav { display: flex; flex-direction: column; gap: .1rem;
      margin: .15rem 0 .5rem .55rem; padding-left: .5rem;
      border-left: 1px solid var(--ab-line); }
    /* A heading, not a caption: at least as large as the links beneath it, bold,
       and full-strength ink so the eye reads it as the thing they hang off. */
    .ab-subnav-head { font-size: .88rem; font-weight: 600; color: var(--ab-ink);
      padding: .2rem .5rem; text-overflow: ellipsis; overflow: hidden; text-decoration: none; }
    /* Everything below a heading is indented under it, so the heading reads as
       the thing its links belong to rather than one item in a flat list. */
    .ab-subnav-body { display: flex; flex-direction: column; gap: .1rem; padding-left: .7rem; }
    .ab-subnav-group { display: flex; flex-direction: column; gap: .1rem; margin-top: .25rem; }
    /* The group names are authored lower-case; a heading reads better capitalised.
       Scoped to group heads so it never touches the agent-name head above, which
       may be a key we must show verbatim. */
    .ab-subnav-group > .ab-subnav-head { text-transform: capitalize; }

    /* Pinned below the nav rather than at the bottom of the page: watching what
       you change while you change it is the point, and it had none where you
       had to leave the edit to reach it. */
    .ab-changed { margin-top: auto; border-top: 1px solid var(--ab-line);
      padding-top: .8rem; overflow-y: auto; max-height: 40%; }
    .ab-changed h2 { font-size: .68rem; text-transform: uppercase; letter-spacing: .16em;
      color: var(--ab-accent); margin: 0 0 .4rem; font-family: var(--ab-mono); }
    .ab-changed ul { list-style: none; margin: 0; padding: 0; font-size: .8rem; }
    .ab-changed .ab-empty { font-size: .8rem; }

    .ab-prompt { width: 100%; min-height: 24rem; }
    .ab-var { border-top: 1px solid var(--ab-line); padding-top: .7rem; margin-top: .7rem; }
    .ab-var:first-child { border-top: none; padding-top: 0; margin-top: 0; }
    /* Messages read as separate blocks: no divider, a little padding, and every
       other one shaded so a long captured conversation is easy to scan. */
    .ab-msg { margin-top: .5rem; padding: .6rem .7rem; border-radius: 6px;
      border: 1px solid var(--ab-line); }
    /* `.ab-var:first-child` strips the top border; restore it so the first
       message is boxed like the rest. */
    .ab-msg:first-child { margin-top: 0; border-top: 1px solid var(--ab-line); }
    .ab-msg-alt { background: var(--ab-bg); }
    .ab-var-name { font-weight: 600; }
    .ab-var textarea, .ab-var > input { width: 100%; margin-top: .4rem; }
    /* A list of records rather than a list of lines: a rule between them is
       what stops one entry's description reading as the next one's. */
    .ab-items.ab-divided > li { border-top: 1px solid var(--ab-line); padding-top: .8rem; }
    .ab-items.ab-divided > li:first-child { border-top: none; padding-top: 0; }
    /* A row of five is a rating, not five buttons. */
    .ab-star { border: none; background: none; padding: 0 .05rem; font-size: .95rem; }
    /* A tool name in a trace reads as a link but is a button (it opens the
       contract in a modal): drop the button chrome, keep the accent. */
    .ab-tool-link { border: none; background: none; padding: 0; cursor: pointer;
      color: var(--ab-accent); font: inherit; text-align: left; }
    .ab-tool-link:hover { text-decoration: underline; }

    /* The assistant: a third column beside the page on a desk, a sheet over
       it on a phone. */
    .ab-ask { font-weight: 600; }
    .ab-assistant { width: 22rem; flex: 0 0 22rem; border-left: 1px solid var(--ab-line);
      background: var(--ab-surface); display: flex; flex-direction: column; overflow: hidden; }
    .ab-assistant-head { display: flex; gap: .5rem; align-items: center; padding: .7rem .9rem;
      border-bottom: 1px solid var(--ab-line); }
    .ab-assistant-body { flex: 1; overflow-y: auto; padding: .8rem .9rem; display: flex;
      flex-direction: column; gap: .6rem; }
    .ab-assistant-line.is-user { display: flex; justify-content: flex-end; }
    .ab-assistant-bubble { background: var(--ab-accent); color: var(--ab-on-accent);
      border-radius: 12px 12px 2px 12px; padding: .45rem .7rem; max-width: 90%;
      white-space: pre-wrap; font-size: .92rem; }
    .ab-assistant-answer { white-space: pre-wrap; font-size: .98rem; line-height: 1.55;
      font-family: var(--ab-serif); }
    .ab-assistant-cursor { color: var(--ab-accent); }
    .ab-assistant-form { padding: .7rem .9rem; border-top: 1px solid var(--ab-line);
      display: flex; flex-direction: column; gap: .4rem; }
    .ab-assistant-form textarea { width: 100%; }
    .ab-dictate.is-listening { color: var(--ab-err); border-color: var(--ab-err); }
    .ab-no-speech .ab-dictate { display: none; }
    @media (max-width: 60rem) {
      .ab-assistant { position: fixed; inset: auto 0 0 0; height: 70vh; width: auto; flex: none;
        z-index: 5; border-left: none; border-top: 1px solid var(--ab-line);
        box-shadow: 0 -8px 30px rgba(0,0,0,.25); border-radius: 14px 14px 0 0; }
    }

    /* A labelled field: the label above, the control full width. */
    .ab-field { display: flex; flex-direction: column; gap: .25rem; margin-bottom: .6rem; flex: 1; }
    .ab-field > span { font-family: var(--ab-mono); font-size: .64rem; text-transform: uppercase;
      letter-spacing: .12em; color: var(--ab-ink-2); }
    .ab-field > input, .ab-field > textarea, .ab-field > select { width: 100%; }

    .ab-crumbs { font-family: var(--ab-mono); font-size: .78rem; color: var(--ab-ink-2); }
    .ab-crumbs a { color: var(--ab-accent); }
    .ab-title { font-family: var(--ab-serif); font-weight: 500; color: var(--ab-heading);
      font-size: 1.6rem; line-height: 1.15; letter-spacing: -.01em; margin: 1.4rem 0 .3rem; }
    /* The title and whatever sits beside it (a version pill) share a baseline;
       the meta is pushed to the right edge. */
    .ab-title-row { display: flex; align-items: baseline; gap: .6rem; flex-wrap: wrap; }
    /* The key under the name: the secondary identifier, in mono light grey, at
       the title's size. */
    .ab-title-key { margin-top: .1rem; font-family: var(--ab-mono); font-size: 1.6rem;
      color: var(--ab-ink-2); }
    .ab-title-meta { margin-left: auto; padding-right: 1rem; }
    .ab-title-meta .ab-held { font-size: 1.6rem; }
    .ab-sub { color: var(--ab-prose); margin: 0 0 1.2rem; font-family: var(--ab-serif);
      font-size: 1.02rem; line-height: 1.6; }
    .ab-card { background: var(--ab-surface); border: 1px solid var(--ab-line);
      border-radius: 6px; padding: 1rem 1.1rem; margin-bottom: 1rem; box-shadow: var(--ab-shadow); }
    .ab-card h2 { font-size: .68rem; text-transform: uppercase; letter-spacing: .16em;
      color: var(--ab-accent); margin: 0 0 .7rem; font-family: var(--ab-mono); font-weight: 600; }
    /* Nothing in the builder scrolls sideways. A page that does has hidden
       something from you without saying what, and the thing it hides is always
       the column somebody added last. Long values truncate with the whole value
       on hover instead, and `table-layout: fixed` is what stops one long cell
       deciding the width of the table. */
    .ab-scroll { overflow-x: hidden; }
    table { border-collapse: collapse; width: 100%; font-size: .88rem; table-layout: fixed; }
    th, td { text-align: left; padding: .5rem .65rem; border-bottom: 1px solid var(--ab-line);
      vertical-align: top; overflow-wrap: anywhere; }
    /* One line, ellipsis, full value in the title attribute. */
    .ab-truncate { display: block; white-space: nowrap; overflow: hidden;
      text-overflow: ellipsis; max-width: 100%; }
    /* Several lines, then ellipsis — for prose, where one line is too little. */
    .ab-clamp { display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical;
      overflow: hidden; }
    th { font-family: var(--ab-mono); font-size: .64rem; text-transform: uppercase;
      letter-spacing: .14em; color: var(--ab-ink-2); white-space: nowrap;
      border-bottom-color: var(--ab-line-2); }
    /* Narrow columns for a row number and a version: under `table-layout: fixed`
       content never sizes a column, so these carry an explicit small width and
       the space they give up goes to the auto columns that carry the names. The
       version cell wraps (its occasional pills — "follows live" — are longer than
       "v1"); the number never needs to. */
    .ab-col-num { width: 2.75rem; white-space: nowrap; }
    .ab-col-ver { width: 5rem; }
    /* The traces table's first column carries a name and three lines of mono
       detail; without a width `table-layout: fixed` gives it a share too small
       to hold any of them, and every line wraps character by character into a
       tower. A real width plus per-line truncation is the same trade the rest of
       the table makes. */
    .ab-col-name { width: 15rem; }
    /* The traces table carries many columns (a correlation field each); let its
       headers wrap to a second line rather than clip, since they cannot all get
       a label's width. */
    .ab-traces th { white-space: normal; }
    tbody tr:last-child td { border-bottom: none; }
    tbody tr:hover td { background: rgba(70,104,92,.06); }
    a { color: var(--ab-accent); }
    code, .ab-mono { font-family: var(--ab-mono); font-size: .85em; }
    pre { font-family: var(--ab-mono); font-size: .78rem; line-height: 1.5;
      background: var(--ab-raised); border: 1px solid var(--ab-line); border-radius: 4px;
      padding: .8rem .9rem; overflow-x: auto; white-space: pre-wrap; word-break: break-word; }
    /* A stamp rather than a pill: mono, upper case, a 1.5px rule in its own
       colour. Green no longer means only "pass" — pass reads as the anchor. */
    .ab-pill { display: inline-block; font-family: var(--ab-mono); font-size: .64rem;
      text-transform: uppercase; letter-spacing: .12em;
      border-radius: 4px; border: 1.5px solid currentColor; white-space: nowrap;
      padding: .14rem .42rem; line-height: 1.5; }
    .ab-pill.ok { color: var(--ab-ok); } .ab-pill.warn { color: var(--ab-warn); }
    .ab-pill.err { color: var(--ab-err); } .ab-pill.mute { color: var(--ab-ink-2); }
    /* A pill that would outgrow its column truncates to the column width, with
       the full value in its `title`. (`inline-block` + `nowrap` are already the
       pill's own; these add the clip.) */
    .ab-pill.ab-clip { max-width: 100%; overflow: hidden; text-overflow: ellipsis;
      cursor: pointer; }
    /* The settings cog reads small next to the arrows and ✕; nudge it up. */
    .ab-gear { font-size: 1.05rem; line-height: 1; }
    /* A pill that toggles something on click. */
    .ab-clickable { cursor: pointer; user-select: none; }
    /* One attempt in a step's expanded breakdown; a rule between each. */
    .ab-attempt { padding: .55rem 0; border-top: 1px solid var(--ab-line); }
    .ab-attempt:first-of-type { border-top: none; padding-top: .2rem; }
    /* The step's "Needs:" line sits on its own row under the pills, flush left
       (`.ab-desc` carries a left padding meant for inline notes; the combined
       selector out-specifies it so the padding drops here). */
    .ab-desc.ab-needs { display: block; margin-top: .3rem; padding-left: 0; }
    .ab-empty { color: var(--ab-prose); font-style: italic; }
    .ab-diff { font-family: var(--ab-mono); font-size: .8rem; line-height: 1.6;
      white-space: pre-wrap; word-break: break-word; background: var(--ab-surface);
      border: 1px solid var(--ab-line); border-radius: 4px; padding: .3rem 0;
      overflow-x: auto; }
    .ab-diff > div { padding: 0 .7rem; }
    .ab-diff-eq { color: var(--ab-ink-2); }
    /* A sortable column header: the header text itself, not a button parked
       beside it, with an arrow on the column in force. */
    .ab-sort { border: none; background: none; padding: 0; margin: 0; cursor: pointer;
      font-family: inherit; font-size: inherit; font-weight: inherit;
      letter-spacing: inherit; text-transform: inherit; color: inherit; }
    .ab-sort:hover:not(:disabled) { color: var(--ab-accent); background: none; }

    /* The unchanged stretch a diff skipped over: a rule, not a line of text. */
    .ab-diff-skip { border-top: 1px dashed var(--ab-line-2);
      border-bottom: 1px dashed var(--ab-line-2); margin: .3rem 0;
      color: var(--ab-ink-2); font-size: .72rem; }
    .ab-diff-del { color: var(--ab-err); background: rgba(164,68,47,.1); }
    .ab-diff-ins { color: var(--ab-accent-3); background: rgba(70,104,92,.14); }
    /* Two side-by-side sections inside one card — live version beside the model,
       with anything after the split (the tools list) spanning both underneath. */
    .ab-split { display: grid; grid-template-columns: 1fr 1fr; gap: .4rem 1.6rem; align-items: start; }
    .ab-kv { display: grid; grid-template-columns: minmax(8rem, max-content) 1fr; gap: .35rem .9rem; }
    .ab-kv dt { font-family: var(--ab-mono); font-size: .66rem; text-transform: uppercase;
      letter-spacing: .14em; color: var(--ab-ink-2); padding-top: .2rem; }
    .ab-kv dd { margin: 0; }
    /* A field in a label/value grid should fill its column. Left at the browser
       default they all come out the same ~20 characters wide, whatever they
       hold — a name, a paragraph, or a JSON object. */
    .ab-kv dd > input:not([type="checkbox"]):not([type="radio"]),
    .ab-kv dd > textarea,
    .ab-kv dd > select { width: 100%; max-width: 34rem; }

    /* Controls. Every screen here is a control surface, so these carry most of
       the page: 30 buttons, 12 inputs, and the editor's textarea. */
    button, select, textarea,
    input:not([type="checkbox"]):not([type="radio"]) {
      font-family: inherit; font-size: .84rem; line-height: 1.4;
      color: var(--ab-ink); background: var(--ab-raised);
      border: 1px solid var(--ab-line); border-radius: 4px;
      padding: .34rem .65rem; margin: 0;
    }
    /* A field is a line to write on: moss ground, a rule underneath. */
    textarea, input:not([type="checkbox"]):not([type="radio"]) {
      border-bottom: 2px solid var(--ab-accent); border-radius: 4px 4px 0 0;
      transition: border-color .15s, background .15s;
    }
    input:not([type="checkbox"]):not([type="radio"]) { font-family: var(--ab-serif); font-size: .92rem; }
    textarea:focus, input:not([type="checkbox"]):not([type="radio"]):focus {
      border-bottom-color: var(--ab-accent-3); background: var(--ab-surface); }
    /* A secondary button is quiet: transparent, a moss-300 rule, sans 600. */
    button {
      cursor: pointer; -webkit-appearance: none; appearance: none;
      white-space: nowrap; transition: border-color .15s, color .15s, background .15s;
      background: transparent; border-color: var(--ab-line-2); color: var(--ab-accent-3);
      border-radius: 5px; font-weight: 600; font-size: .82rem;
    }
    button:hover:not(:disabled) { border-color: var(--ab-accent); color: var(--ab-accent-3);
      background: var(--ab-raised); }
    button:active:not(:disabled) { background: var(--ab-fill); }
    button:disabled { opacity: .5; cursor: not-allowed; }
    select { border-radius: 5px; }
    select, input:not([type="checkbox"]):not([type="radio"]) { min-width: 0; max-width: 100%; }
    input::placeholder { color: var(--ab-ink-2); opacity: .8; }
    /* A prompt is read as code even though it is prose — proportional type here
       hides the trailing whitespace and alignment that a prompt depends on. */
    textarea { font-family: var(--ab-mono); font-size: .8rem; line-height: 1.5; resize: vertical; }
    /* One focus ring for everything, including links: the browser default is
       inconsistent across controls and invisible against a dark ground. */
    :focus-visible { outline: 2px solid var(--ab-accent); outline-offset: 1px; }

    /* The one action a card is for. Everything beside it stays quiet. */
    .ab-primary {
      background: var(--ab-accent); border-color: var(--ab-accent-2); color: var(--ab-on-accent);
      font-weight: 600;
    }
    .ab-primary:hover:not(:disabled) {
      background: var(--ab-accent-2); border-color: var(--ab-accent-2); color: var(--ab-on-accent);
    }
    /* Discarding work and publishing past the review gate should not look like
       the button next to them. */
    .ab-danger { color: var(--ab-err); border-color: color-mix(in srgb, var(--ab-err) 45%, var(--ab-line)); }
    .ab-danger:hover:not(:disabled) { color: var(--ab-err); border-color: var(--ab-err); }

    /* Buttons and text sitting on one line — a holder and its two actions, or a
       short form. Left to `inline`, controls sit on the text baseline and the
       row drifts by a couple of pixels per element. */
    .ab-row { display: flex; gap: .5rem; align-items: center; flex-wrap: wrap; }

    /* Lists here are records and choices, not prose, so the marker is noise and
       the indent misaligns them with everything else in the card. */
    /* `.ab-items` carries the reset itself rather than inheriting it from a card,
       so a list keeps its shape wherever it is put — inside a modal, for one,
       where the card selector never matched and the bullets came back. */
    .ab-card ul, ul.ab-items { list-style: none; margin: 0; padding: 0;
      display: flex; flex-direction: column; gap: .45rem; }
    /* A list that is itself the card keeps the card's padding — the reset above,
       needed so a bare list holds its shape anywhere, would otherwise leave the
       rows flush against the card border. */
    ul.ab-items.ab-card { padding: 1rem 1.1rem; }
    .ab-card li, ul.ab-items > li { display: flex; gap: .45rem; align-items: baseline;
      flex-wrap: wrap; }
    /* A list row with a description under it — a name and its pills read as one
       line, the prose belongs to that line rather than to the gap between rows,
       and the indent is what says so. */
    .ab-card ul.ab-items { gap: .8rem; }
    .ab-items li { flex-direction: column; align-items: stretch; gap: .15rem; }
    .ab-item-head { display: flex; gap: .45rem; align-items: baseline; flex-wrap: wrap; }
    .ab-desc { padding-left: 1.45rem; font-size: .85rem; color: var(--ab-prose); }
    /* A cell carrying a name *and* its prose. Auto table layout hands the column
       whatever is left after the short ones have taken their width, which for a
       paragraph is a two-inch gutter of wrapped text beside three empty columns. */
    .ab-col-prose .ab-desc { padding-left: 0; margin-top: .3rem; }
    /* A link that performs navigation but reads as an action — "New tool" is a
       destination, not a form submission, so it stays an anchor and only looks
       like a button. */
    .ab-button { display: inline-block; font-size: .82rem; line-height: 1.4; font-weight: 600;
      padding: .34rem .65rem; border: 1px solid var(--ab-line-2); border-radius: 5px;
      background: transparent; color: var(--ab-accent-3); text-decoration: none;
      white-space: nowrap; transition: border-color .15s, background .15s; }
    .ab-button:hover { border-color: var(--ab-accent); color: var(--ab-accent-3);
      background: var(--ab-raised); }
    .ab-button.ab-primary { background: var(--ab-accent); border-color: var(--ab-accent-2);
      color: var(--ab-on-accent); font-weight: 600; }
    .ab-button.ab-primary:hover { background: var(--ab-accent-2); color: var(--ab-on-accent); }
    .ab-tool-name { font-weight: 600; }

    .ab-modal-backdrop { position: fixed; inset: 0; z-index: 10; display: flex;
      align-items: flex-start; justify-content: center; padding: 4rem 1rem 2rem;
      background: rgba(0, 0, 0, .38); overflow-y: auto;
      /* The backdrop is a child of `.ab-panel`, whose `> *` caps content at
         58rem — a cap meant for the readable column, not a full-screen overlay.
         Without this the dim covers only the panel and the sidebar stays live. */
      max-width: none; }
    .ab-modal { background: var(--ab-surface); border: 1px solid var(--ab-line);
      border-radius: 8px; width: 100%; max-width: 38rem; box-shadow: var(--ab-shadow); }
    .ab-modal-head { display: flex; align-items: center; justify-content: space-between;
      gap: .75rem; padding: .8rem 1.1rem; border-bottom: 1px solid var(--ab-line); }
    .ab-modal-head h2 { margin: 0; font-family: var(--ab-serif); font-weight: 500;
      color: var(--ab-heading); }
    .ab-modal-body { padding: 1rem 1.1rem; max-height: 60vh; overflow-y: auto; }
    .ab-modal-wide { max-width: 64rem; }
    .ab-modal-wide .ab-modal-body { max-height: 72vh; }
    .ab-modal-head .ab-modal-title { min-width: 0; display: flex; flex-direction: column; gap: .15rem; }
    .ab-modal-head .ab-modal-title h2 { overflow-wrap: anywhere; }

    /* A file, read: no wrapping, so an indented line looks like one; the pre
       scrolls sideways inside the modal instead of the modal growing. */
    .ab-file-meta { display: flex; gap: .5rem; align-items: center; flex-wrap: wrap; margin: 0 0 .6rem; }
    .ab-file { margin: 0; white-space: pre; overflow-x: auto; tab-size: 2; }
    .ab-file-links { display: flex; gap: .4rem; flex-wrap: wrap; margin: .3rem 0 .4rem; }
    .ab-file-links button { font-family: var(--ab-mono); font-size: .82rem; }
    .ab-modal-foot { display: flex; gap: .5rem; justify-content: flex-end;
      padding: .8rem 1.1rem; border-top: 1px solid var(--ab-line); }

    /* One line each, so the prompt keeps the page. */
    .ab-facet { display: flex; gap: .6rem; align-items: baseline; flex-wrap: wrap; }
    .ab-facet-label { font-family: var(--ab-mono); font-size: .66rem;
      text-transform: uppercase; letter-spacing: .14em; color: var(--ab-ink-2);
      min-width: 4rem; }
    .ab-facet-tool { display: inline-flex; gap: .35rem; align-items: baseline; }
    /* The pencil that edits a facet — an icon button, so subtle until hovered
       rather than a bordered "Change" competing with the value beside it. */
    /* `transform: scaleX(-1)` mirrors the pencil so it tilts to the right — tip
       at lower-right — while staying the same monochrome glyph. */
    .ab-facet-edit { margin-left: -.35rem; padding: .05rem .35rem; font-size: 1rem;
      line-height: 1; border-color: transparent; background: transparent;
      color: var(--ab-ink-2); display: inline-block; transform: scaleX(-1); }
    .ab-facet-edit:hover:not(:disabled) { color: var(--ab-accent);
      border-color: var(--ab-accent); }
    /* Several contracts stacked in one card want a rule between them, or the
       last argument of one reads as the first of the next. */
    .ab-tool-contract + .ab-tool-contract { border-top: 1px solid var(--ab-line);
      margin-top: .9rem; padding-top: .9rem; }
    .ab-tool-contract .ab-kv { margin-top: .5rem; }
    /* A tool's takes/returns, laid out like a function's args in the docs. */
    .ab-sig { margin-top: 1rem; }
    .ab-sig:first-of-type { margin-top: .6rem; }
    .ab-sig-label { display: block; font-family: var(--ab-mono); font-size: .68rem;
      text-transform: uppercase; letter-spacing: .16em; font-weight: 600;
      color: var(--ab-accent); margin-bottom: .5rem; }
    .ab-params { display: flex; flex-direction: column; gap: .65rem; }
    .ab-params-nested { margin-top: .55rem; padding-left: .9rem;
      border-left: 1px solid var(--ab-line); }
    .ab-param { display: flex; flex-direction: column; gap: .15rem; }
    .ab-param-head { display: flex; gap: .5rem; align-items: baseline; flex-wrap: wrap; }
    /* Dark grey rather than the near-black ink — the arg name stays prominent
       without shouting. Mixed from the theme tokens so it softens in dark mode
       too. */
    .ab-param-name { font-family: var(--ab-mono); font-weight: 600; font-size: .9rem;
      color: color-mix(in srgb, var(--ab-ink) 65%, var(--ab-ink-2)); }
    .ab-param-type { font-family: var(--ab-mono); font-size: .82rem; color: var(--ab-ink-2); }
    .ab-param-desc { margin: 0; font-size: .85rem; line-height: 1.5; color: var(--ab-prose); }
    .ab-check { display: inline-flex; gap: .45rem; align-items: baseline; cursor: pointer; }
    /* Radio options stacked one per line — for a choice whose labels are long
       enough that a single wrapping row reads as a jumble. */
    .ab-radio-list { display: flex; flex-direction: column; gap: .4rem; }
    .ab-check input { accent-color: var(--ab-accent); cursor: pointer; }
    .ab-check input:disabled { cursor: default; }

    /* Narrow viewports. These pages were laid out at desk width and read on a
       phone anyway, which is where a fixed-width input pushes the page sideways
       and a two-column grid collapses into two useless columns.

       The tables are deliberately left alone: they are already inside
       `.ab-scroll`, and a table that scrolls in its own box is more readable
       than one restacked into a list of unlabelled cells. */
    @media (max-width: 60rem) {
      /* Two fixed columns do not fit; the page becomes one scroll again. The
         nav folds behind a Menu button at the top — unrolled, an agent's
         sub-navigation alone filled half a phone screen before the page began.
         Keeping the bar sticky is what preserves the property that matters:
         Save is reachable without scrolling back up. */
      .ab-shell { flex-direction: column; height: auto; overflow: visible; }
      .ab-side { width: auto; flex: none; border-right: none; padding: .55rem .85rem;
        gap: .6rem; border-bottom: 1px solid var(--ab-line); }
      .ab-menu-button { display: inline-flex; align-items: center; gap: .35rem;
        padding: .3rem .65rem; border: 1px solid var(--ab-line-2); border-radius: 5px;
        font-size: .85rem; font-weight: 600; cursor: pointer; user-select: none;
        color: var(--ab-accent-3); }
      .ab-menu-button::before { content: "☰"; font-size: .95rem; }
      .ab-menu-toggle:checked ~ .ab-side-head .ab-menu-button {
        background: var(--ab-fill); color: var(--ab-accent-3); border-color: var(--ab-accent); }
      .ab-menu-toggle:not(:checked) ~ .ab-nav,
      .ab-menu-toggle:not(:checked) ~ .ab-changed { display: none; }
      /* Open, it is the same column a desk shows — indented, grouped — because
         a wrapped row of eleven links is not a menu, it is a word search. */
      .ab-nav { padding: .2rem 0 .4rem; }
      .ab-nav-item { padding: .45rem .5rem; font-size: .95rem; }
      .ab-changed { margin-top: 0; max-height: none; }
      .ab-main { overflow: visible; }
      .ab-bar { position: sticky; top: 0; z-index: 2; }
      .ab-panel { overflow: visible; padding: 1rem .85rem 4rem; }
    }

    @media (max-width: 40rem) {
      .ab-panel { padding: 1rem .85rem 4rem; }
      .ab-bar { padding: .5rem .85rem; }
      .ab-title, .ab-title-key { font-size: 1.3rem; }

      /* A six-column table cannot be read at 390px however it is squeezed —
         `table-layout: fixed` gave every column a sliver and wrapped names one
         syllable to a line. On a phone the table keeps its natural column
         widths and its box scrolls sideways instead: the one place in the
         builder that does, because the alternative hid more than it showed. */
      .ab-scroll { overflow-x: auto; -webkit-overflow-scrolling: touch; }
      table { table-layout: auto; width: max-content; min-width: 100%; }
      th, td { overflow-wrap: normal; word-break: normal; }
      td { max-width: 18rem; }
      td .ab-truncate { max-width: 18rem; }

      /* Fixed widths are set inline per field, so this has to outrank them. */
      input:not([type="radio"]):not([type="checkbox"]), select, textarea {
        width: 100% !important; max-width: 100%; }

      /* Short forms are rows on a desk and a stack on a phone; a submit button
         that lines up under its fields is easier to hit than one beside them. */
      .ab-row { flex-direction: column; align-items: stretch; }
      .ab-row button { width: 100%; }

      /* A label above its value, rather than a column of each squeezed to
         nothing. */
      .ab-kv { grid-template-columns: 1fr; gap: .1rem .0; }
      .ab-kv dd { margin-bottom: .55rem; }

      /* One column under the other rather than two squeezed side by side. */
      .ab-split { grid-template-columns: 1fr; gap: .2rem; }

      .ab-desc { padding-left: 0; }
      pre, .ab-diff { font-size: .72rem; }

      /* The run dialog: its tabs stay side by side, and each mode sits on its
         own line with the refusal, if any, wrapping under it instead of
         squeezing the label to one word per line. */
      .ab-modal .ab-row { flex-direction: row; flex-wrap: wrap; }
      .ab-modal .ab-row button { width: auto; }
      .ab-facet > .ab-check { flex-basis: 100%; flex-wrap: wrap; }
      .ab-check .ab-pill { white-space: normal; flex-basis: 100%; margin-left: 1.5rem; }
    }

    /* The holder row is the one place a stacked `.ab-row` reads worse than it
       wraps: "Held by someone" belongs on its own line with its buttons beside
       each other, not three full-width blocks. */
    @media (max-width: 40rem) {
      .ab-holder { flex-direction: row; flex-wrap: wrap; }
      .ab-holder button { width: auto; }
    }
    """
  end
end
