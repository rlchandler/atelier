import Config

# A library ships no configuration: a host's config is what runs it. This
# file exists for the library's own `mix test`, which needs a repo and an
# endpoint of its own to stand in for a host.
if config_env() == :test, do: import_config("test.exs")
