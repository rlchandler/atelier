defmodule Atelier.FilesTest.Host do
  @moduledoc false
  # A host that says one tool writes files, and reads only from one place.
  @behaviour Atelier.Files

  def written("write", %{"path" => path} = args, result),
    do: [%{path: (is_map(result) && result["path"]) || path, content: args["content"]}]

  def written("broken", _args, _result), do: raise("host bug")
  def written(_tool, _args, _result), do: []

  def read("/allowed/" <> _ = path), do: Map.fetch(files(), path) |> missing()
  def read("/boom" <> _), do: raise("disk on fire")
  def read(_path), do: {:error, :denied}

  defp missing(:error), do: {:error, :enoent}
  defp missing(ok), do: ok

  defp files, do: Process.get(:files, %{})
end

defmodule Atelier.FilesTest do
  @moduledoc """
  A file a tool wrote, shown for checking: what is on disk now, and what the
  call asked for when the two differ or the disk cannot answer.
  """

  use ExUnit.Case, async: false

  alias Atelier.Files

  setup do
    previous = Application.get_env(:atelier, :files)
    Application.put_env(:atelier, :files, Atelier.FilesTest.Host)
    on_exit(fn -> Application.put_env(:atelier, :files, previous) end)
    :ok
  end

  describe "written/3" do
    test "asks the host, decoding JSON arguments and results first" do
      assert Files.written(
               "write",
               ~s({"path": "a.tf", "content": "x"}),
               ~s({"path": "/allowed/a.tf"})
             ) ==
               [%{path: "/allowed/a.tf", content: "x"}]
    end

    test "is empty for tools that write nothing, and for a host that raises" do
      assert Files.written("read", %{"path" => "a"}, nil) == []
      assert Files.written("broken", %{}, nil) == []
      assert Files.written(nil, %{}, nil) == []
    end

    test "is empty with no host configured" do
      Application.put_env(:atelier, :files, nil)
      refute Files.enabled?()
      assert Files.written("write", %{"path" => "a.tf"}, nil) == []
    end

    test "drops answers without a path" do
      assert Files.written("write", %{"path" => "", "content" => "x"}, nil) == []
    end
  end

  describe "captured/2" do
    test "matches the path, or its basename when the host resolved the directory" do
      files = [%{path: "/allowed/run/main.tf", content: "on disk"}]
      assert Files.captured(files, "/allowed/run/main.tf") == "on disk"
      assert Files.captured(files, "./main.tf") == "on disk"
      assert Files.captured(files, "other.tf") == nil
    end
  end

  describe "open/2" do
    test "shows the file on disk, with its size and line count" do
      Process.put(:files, %{"/allowed/main.tf" => "a\nb\nc"})

      file = Files.open("/allowed/main.tf", "a\nb\nc")

      assert file.state == :on_disk
      assert file.content == "a\nb\nc"
      assert file.name == "main.tf"
      assert file.size == 5
      assert file.lines == 3
      refute file.differs?
    end

    test "says when the disk no longer matches what the call wrote" do
      Process.put(:files, %{"/allowed/main.tf" => "later"})

      file = Files.open("/allowed/main.tf", "earlier")

      assert file.state == :on_disk
      assert file.content == "later"
      assert file.captured == "earlier"
      assert file.differs?
    end

    test "falls back to what the call wrote when the file is gone" do
      file = Files.open("/allowed/gone.tf", "what was written")

      assert file.state == :missing
      assert file.content == "what was written"
      assert file.lines == 1
      refute file.differs?
    end

    test "refuses a path the host does not allow, without reading it" do
      file = Files.open("/etc/passwd", nil)

      assert file.state == :denied
      assert file.content == nil
    end

    test "a host that raises is an unreadable file, not a crashed screen" do
      file = Files.open("/boom/x", "fallback")

      assert file.state == :unreadable
      assert file.reason == "disk on fire"
      assert file.content == "fallback"
    end

    test "binary content is not shown as text" do
      Process.put(:files, %{"/allowed/blob" => <<0, 255, 1>>})

      file = Files.open("/allowed/blob", nil)

      assert file.binary?
      assert file.content == nil
      assert file.size == 3
    end

    test "a large file is capped at 200 KB" do
      Process.put(:files, %{"/allowed/big" => String.duplicate("x", 250_000)})

      file = Files.open("/allowed/big", nil)

      assert file.truncated?
      assert byte_size(file.content) == 200_000
      assert file.size == 250_000
    end
  end
end
