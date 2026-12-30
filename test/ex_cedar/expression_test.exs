defmodule ExCedar.ExpressionTest do
  use ExUnit.Case, async: true

  doctest ExCedar.Expression

  alias ExCedar.{Entities, Entity, EntityUid, Error, Expression, Request}

  @alice EntityUid.new("User", "alice")
  @admins EntityUid.new("Group", "admins")

  setup do
    {:ok, ents} =
      Entities.from_list([
        %Entity{uid: @alice, attributes: %{"level" => 7}, parents: [@admins]},
        %Entity{uid: @admins}
      ])

    request = %Request{
      principal: @alice,
      action: EntityUid.new("Action", "view"),
      resource: EntityUid.new("Doc", "1"),
      context: %{"mfa" => true}
    }

    %{ents: ents, request: request}
  end

  test "evaluates against the request and entity store", %{ents: ents, request: request} do
    assert Expression.evaluate("principal.level + 1", ents, request) == {:ok, 8}
    assert Expression.evaluate(~S|principal in Group::"admins"|, ents, request) == {:ok, true}
    assert Expression.evaluate("context.mfa && action == resource", ents, request) == {:ok, false}
  end

  test "maps Cedar values to Elixir terms", %{ents: ents, request: request} do
    assert Expression.evaluate(~S|{who: principal, tags: ["a", "b"]}|, ents, request) ==
             {:ok, %{"who" => @alice, "tags" => ["a", "b"]}}

    assert Expression.evaluate(~S|decimal("1.5")|, ents, request) ==
             {:ok, {:extension, ~S|decimal("1.5")|}}
  end

  test "reports parse, depth, evaluation and request errors", %{ents: ents, request: request} do
    assert {:error, %Error.Invalid{errors: [%Error.Parse{}]}} =
             Expression.evaluate("principal +", ents, request)

    assert {:error, %Error.Invalid{errors: [%Error.Parse{}]}} =
             Expression.evaluate("principal.level > 1", ents, request, depth_limit: 1)

    assert {:error, %Error.Invalid{errors: [%Error.Evaluation{}]}} =
             Expression.evaluate("principal.missing", ents, request)

    schema = ExCedar.Schema.compile!("entity User; entity Doc; action view;")

    assert {:error, %Error.Invalid{errors: [%Error.Request{}]}} =
             Expression.evaluate("true", ents, request, schema: schema)
  end
end
