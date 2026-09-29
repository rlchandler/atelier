defmodule Atelier.Web.Testing.MessagesTest do
  @moduledoc """
  The conversation editor's round trip: what a captured conversation becomes
  as rows, and what the rows become as messages the runtime reads back —
  with nothing the form has no field for lost on the way.
  """

  use ExUnit.Case, async: true

  alias Atelier.Web.Testing.Messages

  # A conversation as the framework serialises it: content as parts, an
  # assistant turn that only called a tool, and the tool's answer.
  @captured [
    %{
      "role" => "user",
      "status" => "complete",
      "content" => [%{"type" => "text", "content" => "estimate the cost"}]
    },
    %{
      "role" => "assistant",
      "status" => "complete",
      "index" => 0,
      "content" => [],
      "tool_calls" => [
        %{
          "call_id" => "call-1",
          "name" => "run_infracost",
          "type" => "function",
          "status" => "complete",
          "display_text" => "Run infracost",
          "arguments" => %{"path" => "/tmp/x", "subcommand" => "breakdown"}
        }
      ]
    },
    %{
      "role" => "tool",
      "status" => "complete",
      "content" => nil,
      "tool_results" => [
        %{
          "tool_call_id" => "call-1",
          "name" => "run_infracost",
          "type" => "function",
          "is_error" => false,
          "is_interrupt" => false,
          "content" => [%{"type" => "text", "content" => "120.97 USD"}]
        }
      ]
    }
  ]

  @tools [
    %{
      name: "run_infracost",
      description: "Runs infracost",
      variables: [
        %{name: "path", type: :string, required: true, description: nil},
        %{name: "subcommand", type: :string, required: false, description: nil},
        %{name: "limit", type: :integer, required: false, description: nil}
      ]
    }
  ]

  describe "from_input/1" do
    test "flattens content parts to text and keeps calls and results" do
      [user, assistant, tool] = Messages.from_input(@captured)

      assert user["content"] == "estimate the cost"
      assert assistant["content"] == ""

      assert [%{"call_id" => "call-1", "name" => "run_infracost", "arguments" => arguments}] =
               assistant["tool_calls"]

      assert arguments == %{"path" => "/tmp/x", "subcommand" => "breakdown"}

      assert [%{"tool_call_id" => "call-1", "content" => "120.97 USD", "is_error" => false}] =
               tool["tool_results"]
    end

    test "keeps what it does not show, per message and per call" do
      [_user, assistant, _tool] = Messages.from_input(@captured)

      assert assistant["captured"] == %{"status" => "complete", "index" => 0}
      assert hd(assistant["tool_calls"])["captured"]["display_text"] == "Run infracost"
    end

    test "a plain message is plain, and nothing is a blank turn" do
      assert [%{"role" => "user", "content" => "hi", "captured" => %{}}] =
               Messages.from_input([%{"role" => "user", "content" => "hi"}])

      assert [%{"role" => "user", "content" => ""}] = Messages.from_input([])
      assert [%{"role" => "user", "content" => ""}] = Messages.from_input(nil)
    end
  end

  describe "to_input/2" do
    test "a captured conversation round-trips with the prompt edited" do
      rows = Messages.from_input(@captured)
      rows = List.update_at(rows, 0, &Map.put(&1, "content", "estimate the cost, please"))

      [user, assistant, tool] = Messages.to_input(rows, @tools)

      assert user == %{
               "role" => "user",
               "status" => "complete",
               "content" => "estimate the cost, please"
             }

      assert assistant["content"] == nil
      assert assistant["status"] == "complete"
      assert [call] = assistant["tool_calls"]
      assert call["display_text"] == "Run infracost"
      assert call["arguments"] == %{"path" => "/tmp/x", "subcommand" => "breakdown"}

      assert [result] = tool["tool_results"]
      assert result["content"] == "120.97 USD"
      assert result["is_interrupt"] == false
    end

    test "a hand-written message is role and content and nothing else" do
      rows = [
        %{
          "role" => "user",
          "content" => "how?",
          "tool_calls" => [],
          "tool_results" => [],
          "captured" => %{}
        }
      ]

      assert Messages.to_input(rows) == [%{"role" => "user", "content" => "how?"}]
    end

    test "drops a row with nothing on it, but not an assistant turn that only calls tools" do
      rows =
        Messages.blank() ++
          [
            %{
              "role" => "assistant",
              "content" => "",
              "tool_calls" => [
                %{
                  "call_id" => "",
                  "name" => "run_infracost",
                  "arguments" => %{"path" => "/tmp/y", "limit" => "3"},
                  "captured" => %{}
                }
              ],
              "tool_results" => [],
              "captured" => %{}
            }
          ]

      assert [assistant] = Messages.to_input(rows, @tools)
      assert [call] = assistant["tool_calls"]
      assert call["name"] == "run_infracost"
      assert call["type"] == "function"
      assert call["status"] == "complete"
      assert String.starts_with?(call["call_id"], "call-")
      # Cast by the contract: an integer argument is an integer, a string stays one.
      assert call["arguments"] == %{"path" => "/tmp/y", "limit" => 3}
    end
  end

  describe "from_params/2" do
    test "restores the author's order and keeps what the form did not post" do
      current = Messages.from_input(@captured)

      params = %{
        "1" => %{
          "role" => "assistant",
          "content" => "",
          "tool_calls" => %{
            "0" => %{
              "name" => "run_infracost",
              "call_id" => "call-1",
              "arguments" => %{"path" => "/tmp/z", "subcommand" => "breakdown"}
            }
          }
        },
        "0" => %{"role" => "user", "content" => "edited"},
        "2" => %{
          "role" => "tool",
          "tool_results" => %{
            "0" => %{
              "tool_call_id" => "call-1",
              "name" => "run_infracost",
              "content" => "changed",
              "is_error" => "true"
            }
          }
        }
      }

      [user, assistant, tool] = Messages.from_params(params, current)

      assert user["content"] == "edited"
      assert user["captured"] == %{"status" => "complete"}
      assert hd(assistant["tool_calls"])["arguments"]["path"] == "/tmp/z"
      assert hd(assistant["tool_calls"])["captured"]["display_text"] == "Run infracost"
      assert hd(tool["tool_results"])["is_error"] == true
      assert hd(tool["tool_results"])["content"] == "changed"
    end
  end

  describe "update/4" do
    test "adds a call to an assistant turn and a result that answers it" do
      rows =
        Messages.blank()
        |> Messages.update("msg_add", %{"role" => "assistant"}, @tools)
        |> Messages.update("msg_add_call", %{"index" => "1"}, @tools)
        |> Messages.update("msg_add", %{"role" => "tool"}, @tools)
        |> Messages.update("msg_add_result", %{"index" => "2"}, @tools)

      [_, assistant, tool] = rows
      [call] = assistant["tool_calls"]
      assert call["name"] == "run_infracost"
      assert [%{"tool_call_id" => id, "name" => "run_infracost"}] = tool["tool_results"]
      assert id == call["call_id"]

      # Answered, so nothing is waiting any more.
      assert Messages.unanswered_calls(rows, 2) == []
    end

    test "removing the last message leaves a blank turn rather than nothing" do
      assert [%{"role" => "user", "content" => ""}] =
               Messages.update(Messages.blank(), "msg_remove", %{"index" => "0"}, [])
    end
  end
end
