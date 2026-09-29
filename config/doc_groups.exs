# How `mix docs` groups the published modules, and the one place that decides it.
#
# Here rather than in `mix.exs` because two things need it and neither can ask
# the other. ExDoc cannot decide a module's group by calling anything — it
# matches against an atom, a string or a regex, and its function form is handed
# the module's metadata without the module — so the umbrella's `mix.exs` has to
# read a literal. And `Atelier.BoundaryTest` has to read the same literal, to
# fail the build when a module is published into no group or a port lands
# outside the ports section. `Mix.Project.in_project/3` cannot serve the test,
# because from inside an app the umbrella is already on the project stack.
#
# Ordered as somebody arriving meets them: what you call, what you have to write
# before it works, what you may write after, the values that cross between you,
# and how you test the result.
  [
    {"Start here", [Atelier]},
    {"Installing it",
   [
     Atelier.Migration,
     Atelier.Router,
     Atelier.Runtime.Sagents,
     Atelier.Runtime.LangChain
   ]},
    {"What you write", [Atelier.Tool]},
    {"Ports you may implement",
     [
       Atelier.Runtime,
       Atelier.Tools.Registry,
       Atelier.Middleware.Registry,
       Atelier.Context.Registry,
       Atelier.Patterns.Pattern,
       Atelier.Engine.Host,
       Atelier.Engine.Driver,
       Atelier.Correlation.Links,
       Atelier.Files,
       Atelier.Assistant.Surface
     ]},
    {"Values you hold",
     [Atelier.Definition, Atelier.Actor, Atelier.Subject, Atelier.Providers]},
    {"Records you receive",
     [
       Atelier.Schema.Agent,
       Atelier.Schema.Version,
       Atelier.Schema.Composition,
       Atelier.Schema.CompositionVersion,
       Atelier.Schema.Run,
       Atelier.Schema.ChangeRequest,
       Atelier.Schema.Trace,
       Atelier.Schema.TraceEvent,
       Atelier.Definition.ContextVariable
     ]},
    {"Mix tasks",
     [
       Mix.Tasks.Atelier.Test,
       Mix.Tasks.Atelier.Snapshot,
       Mix.Tasks.Atelier.Import,
       Mix.Tasks.Atelier.Push,
       Mix.Tasks.Atelier.Pull
     ]},
    {"Testing", [Atelier.Test, Atelier.Test.Suite, Atelier.Test.RuntimeConformance]},
    {"Observability and introspection",
     [
       Atelier.Correlation.Ambient,
       Atelier.Traces.Capture,
       Atelier.Runtime.Sagents.Observability,
       Atelier.Ports,
       Atelier.API
     ]}
  ]
