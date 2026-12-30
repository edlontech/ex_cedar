defmodule ExCedar.SchemaTest do
  use ExUnit.Case, async: true

  alias ExCedar.{Entities, EntityUid, Error, Schema}

  @valid_human_schema """
  entity User;
  entity Document;
  action view appliesTo { principal: [User], resource: [Document] };
  """

  @valid_json_schema %{
    "" => %{
      "entityTypes" => %{
        "User" => %{},
        "Document" => %{}
      },
      "actions" => %{
        "view" => %{
          "appliesTo" => %{
            "principalTypes" => ["User"],
            "resourceTypes" => ["Document"]
          }
        }
      }
    }
  }

  describe "compile/1" do
    test "valid human schema returns {:ok, reference}" do
      assert {:ok, ref} = Schema.compile(@valid_human_schema)
      assert is_reference(ref)
    end

    test "invalid schema returns {:error, %Error.Invalid{}}" do
      assert {:error, %Error.Invalid{errors: [%Error.Schema{message: msg}]}} =
               Schema.compile("this is not a valid schema!!!")

      assert is_binary(msg) and msg != ""
    end
  end

  test "compile_with_warnings/1 exposes shadowing warnings without discarding the schema" do
    assert {:ok, schema, [warning | _]} = Schema.compile_with_warnings("entity String;")
    assert is_reference(schema)
    assert is_binary(warning) and warning != ""
    assert {:ok, _, []} = Schema.compile_with_warnings(@valid_human_schema)
    assert {:error, %Error.Invalid{}} = Schema.compile_with_warnings("invalid")
  end

  describe "compile!/1" do
    test "returns reference on valid schema" do
      assert is_reference(Schema.compile!(@valid_human_schema))
    end

    test "raises on invalid schema" do
      assert_raise Error.Invalid, fn -> Schema.compile!("not a schema") end
    end
  end

  describe "from_json/1" do
    test "accepts a map and returns {:ok, reference}" do
      assert {:ok, ref} = Schema.from_json(@valid_json_schema)
      assert is_reference(ref)
    end

    test "accepts a JSON binary and returns {:ok, reference}" do
      json = @valid_json_schema |> :json.encode() |> IO.iodata_to_binary()
      assert {:ok, ref} = Schema.from_json(json)
      assert is_reference(ref)
    end

    test "invalid JSON schema returns {:error, %Error.Invalid{}}" do
      assert {:error, %Error.Invalid{errors: [%Error.Schema{message: msg}]}} =
               Schema.from_json("{\"bad\": \"json schema\"}")

      assert is_binary(msg) and msg != ""
    end
  end

  describe "introspection" do
    setup do
      schema =
        Schema.compile!(~S"""
        entity User;
        entity Doc;
        action "read";
        action "view" in [Action::"read"] appliesTo { principal: [User], resource: [Doc] };
        """)

      %{
        schema: schema,
        read: EntityUid.new("Action", "read"),
        view: EntityUid.new("Action", "view")
      }
    end

    test "lists actions, action groups and entity types", ctx do
      assert Enum.sort(Schema.actions(ctx.schema)) == Enum.sort([ctx.read, ctx.view])
      assert Schema.action_groups(ctx.schema) == [ctx.read]
      assert Enum.sort(Schema.entity_types(ctx.schema)) == ["Doc", "User"]
    end

    test "action_entities/1 returns a store holding the action hierarchy", ctx do
      assert {:ok, ents} = Schema.action_entities(ctx.schema)
      assert Entities.ancestors(ents, ctx.view) == [ctx.read]

      assert {:error, %Error.Invalid{}} =
               Entities.add(ents, [%ExCedar.Entity{uid: EntityUid.new("Undeclared", "x")}])

      request = %ExCedar.Request{
        principal: EntityUid.new("User", "a"),
        action: ctx.view,
        resource: EntityUid.new("Doc", "1")
      }

      policy =
        ExCedar.PolicySet.compile!(~S"""
        permit(principal, action, resource);
        forbid(principal, action in Action::"read", resource);
        """)

      assert {:ok, %{decision: :deny}} = ExCedar.Authorizer.authorize(policy, ents, request)
    end
  end

  describe "from_json!/1" do
    test "returns reference on valid JSON schema map" do
      assert is_reference(Schema.from_json!(@valid_json_schema))
    end

    test "raises on invalid JSON schema" do
      assert_raise Error.Invalid, fn -> Schema.from_json!("{\"bad\": \"json schema\"}") end
    end
  end
end
