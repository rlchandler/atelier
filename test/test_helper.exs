# The library's own suite runs without a host, so it configures itself. A test
# that needs different wiring sets it explicitly and restores it.
Application.put_env(:atelier, :repo, Atelier.TestRepo)
Application.put_env(:atelier, :llm, Atelier.TestLLM)
Application.put_env(:atelier, :replay, Atelier.TestReplay)
Application.put_env(:atelier, :tool_registry, Atelier.TestToolRegistry)
Application.put_env(:atelier, :pubsub, Atelier.TestPubSub)

Application.put_env(:atelier, :correlation,
  account_id: [type: :binary_id, label: "Account", filter: true, index: true],
  run_id: [type: :binary_id, label: "Run", filter: true],
  job_id: [
    type: :integer,
    column_type: :bigint,
    label: "Job",
    filter: true,
    index: [where: "job_id IS NOT NULL"]
  ]
)

ExUnit.start()
