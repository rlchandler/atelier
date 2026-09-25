defmodule HelloAgentWeb.Layouts do
  @moduledoc """
  The document around our one page. The builder's screens bring their own;
  this is only for `/greet`.
  """

  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <title>{assigns[:page_title] || "hello_agent"}</title>
        <script defer phx-track-static type="text/javascript" src="/assets/js/app.js">
        </script>
        <style>
          body { font: 16px/1.5 system-ui, sans-serif; margin: 0; padding: 2rem; color: #222; }
          main { max-width: 36rem; margin: 0 auto; }
          form { display: flex; gap: .5rem; }
          input { flex: 1; font: inherit; padding: .5rem .75rem; border: 1px solid #bbb; border-radius: 4px; }
          button { font: inherit; padding: .5rem 1rem; border: 0; border-radius: 4px; background: #2b5797; color: #fff; }
          button[disabled] { opacity: .5; }
          .reply { margin-top: 1.5rem; padding: 1rem; background: #f4f4f4; border-radius: 4px; }
          .text { white-space: pre-wrap; }
          .error { background: #fbe9e7; }
          .gate { background: #fff8e1; }
          nav { margin-bottom: 1rem; }
          section.reply { margin-top: 1rem; }
          .meta { color: #666; font-size: .9rem; }
          a { color: #2b5797; }
        </style>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end
end
