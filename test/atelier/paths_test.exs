defmodule Atelier.Web.PathsTest do
  @moduledoc """
  Link building is the one place a library can quietly break in every host but
  its own: the router macro's `path` argument is relative to whatever scope
  wrapped it, so links built from it work at the root mount and 404 everywhere
  else. These pin the recovery.
  """

  use ExUnit.Case, async: true

  alias Atelier.Web.Paths

  describe "prefix/2" do
    test "recovers the mount point from a scoped request path" do
      assert Paths.prefix("/observability/agents", 0) == "/observability/agents"
      assert Paths.prefix("/observability/agents/conversation", 1) == "/observability/agents"

      assert Paths.prefix("/observability/agents/conversation/versions/3", 3) ==
               "/observability/agents"
    end

    test "works at the root mount too" do
      assert Paths.prefix("/agents", 0) == "/agents"
      assert Paths.prefix("/agents/conversation", 1) == "/agents"
    end

    test "does not run off the end when the path is shorter than the drop" do
      assert Paths.prefix("/agents", 3) == ""
      assert Paths.prefix("/", 0) == ""
    end
  end

  describe "link building" do
    test "joins onto the recovered prefix" do
      assert Paths.index("/observability/agents") == "/observability/agents"

      assert Paths.agent("/observability/agents", "conversation") ==
               "/observability/agents/conversation"

      assert Paths.version("/observability/agents", "conversation", 2) ==
               "/observability/agents/conversation/versions/2"
    end

    test "encodes a key containing a colon" do
      assert Paths.agent("/agents", "infra_build:run-plan") ==
               "/agents/infra_build%3Arun-plan"
    end

    test "tolerates a trailing slash on the prefix" do
      assert Paths.agent("/agents/", "conversation") == "/agents/conversation"
    end
  end
end
