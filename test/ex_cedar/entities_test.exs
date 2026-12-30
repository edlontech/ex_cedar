defmodule ExCedar.EntitiesTest do
  use ExUnit.Case, async: true

  alias ExCedar.{Entities, Entity, EntityUid, Error}

  @alice %Entity{
    uid: EntityUid.new("User", "alice"),
    attributes: %{"department" => "eng", "level" => 7},
    parents: [EntityUid.new("Group", "admins")]
  }

  @group %Entity{
    uid: EntityUid.new("Group", "admins"),
    attributes: %{},
    parents: []
  }

  test "schema validation rejects missing and mistyped attributes in both loaders" do
    schema = ExCedar.Schema.compile!("entity User { level: Long };")
    user = %Entity{uid: @alice.uid}

    assert {:error, %Error.Invalid{errors: [%Error.Entities{}]}} =
             Entities.from_list([user], schema: schema)

    json = Entity.to_json(%{user | attributes: %{level: "wrong"}})

    assert {:error, %Error.Invalid{errors: [%Error.Entities{}]}} =
             Entities.from_json([json], schema: schema)
  end

  describe "from_list/1" do
    test "returns {:ok, ref} for valid entity list" do
      assert {:ok, ref} = Entities.from_list([@alice, @group])
      assert is_reference(ref)
    end

    test "returns {:ok, ref} for empty list" do
      assert {:ok, ref} = Entities.from_list([])
      assert is_reference(ref)
    end
  end

  describe "add/2" do
    test "returns a new handle and leaves the original unchanged" do
      {:ok, ents} = Entities.from_list([@group])
      assert {:ok, ents2} = Entities.add(ents, [@alice])
      assert %Entity{} = Entities.get(ents2, @alice.uid)
      assert Entities.get(ents, @alice.uid) == nil
    end

    test "rejects a conflicting entity and validates against the bound schema" do
      {:ok, ents} = Entities.from_list([@alice, @group])

      assert {:error, %Error.Invalid{errors: [%Error.Entities{}]}} =
               Entities.add(ents, [%{@alice | attributes: %{"level" => 8}}])

      schema = ExCedar.Schema.compile!("entity User { level: Long };")
      {:ok, bound} = Entities.from_list([], schema: schema)
      bob = %Entity{uid: EntityUid.new("User", "bob"), attributes: %{"level" => "wrong"}}

      assert {:error, %Error.Invalid{errors: [%Error.Entities{}]}} = Entities.add(bound, [bob])
      assert {:ok, still_bound} = Entities.add(bound, [%{bob | attributes: %{"level" => 1}}])

      assert {:error, %Error.Invalid{}} =
               Entities.add(still_bound, [%{bob | uid: EntityUid.new("User", "dan")}])
    end
  end

  describe "queries" do
    setup do
      org = %Entity{uid: EntityUid.new("Org", "acme")}
      group = %{@group | parents: [org.uid]}
      {:ok, ents} = Entities.from_list([@alice, group, org])
      %{ents: ents, org: org.uid}
    end

    test "get/2 returns the entity with decoded values, nil when missing" do
      entity = %Entity{
        uid: EntityUid.new("User", "carol"),
        attributes: %{
          "level" => 7,
          "active" => true,
          "manager" => @alice.uid,
          "rate" => ExCedar.Decimal.new("1.5000"),
          "address" => %{"ip" => ExCedar.IpAddr.new("10.0.0.0/8"), "labels" => ["a"]},
          "shift" => ExCedar.Duration.new("90m"),
          "hired" => ExCedar.DateTime.new("2026-01-02T03:04:05Z")
        },
        tags: %{"team" => "core"}
      }

      {:ok, ents} = Entities.from_list([entity])
      got = Entities.get(ents, entity.uid)

      assert got == entity
      assert %ExCedar.DateTime{} = got.attributes["hired"]
      assert %EntityUid{} = got.attributes["manager"]

      assert Entities.get(ents, EntityUid.new("User", "nobody")) == nil
    end

    test "get/2 lists every ancestor as a parent and the result loads back", ctx do
      got = Entities.get(ctx.ents, @alice.uid)
      assert Enum.sort(got.parents) == Enum.sort([@group.uid, ctx.org])
      assert got.attributes == @alice.attributes

      {:ok, reloaded} = Entities.from_list([got])
      assert Entities.ancestor?(reloaded, ctx.org, @alice.uid)
    end

    test "ancestors/2 is transitive, nil when the entity is missing", %{ents: ents, org: org} do
      assert Enum.sort(Entities.ancestors(ents, @alice.uid)) == Enum.sort([@group.uid, org])
      assert Entities.ancestors(ents, org) == []
      assert Entities.ancestors(ents, EntityUid.new("User", "nobody")) == nil
    end

    test "ancestor?/3 takes the ancestor first", %{ents: ents, org: org} do
      assert Entities.ancestor?(ents, org, @alice.uid)
      refute Entities.ancestor?(ents, @alice.uid, org)
    end

    test "an invalid entity type raises", %{ents: ents} do
      assert_raise ArgumentError, fn -> Entities.get(ents, EntityUid.new("not a type", "x")) end
    end
  end

  test "entity tags reach policy evaluation" do
    alice = %{@alice | parents: [], tags: %{"clearance" => "secret"}}

    policy = ~S"""
    permit(principal, action, resource)
    when { principal.hasTag("clearance") && principal.getTag("clearance") == "secret" };
    """

    request = %ExCedar.Request{
      principal: alice.uid,
      action: EntityUid.new("Action", "view"),
      resource: EntityUid.new("Doc", "1")
    }

    assert {:ok, %{decision: :allow}} = ExCedar.authorize(policy, [alice], request)
    assert {:ok, %{decision: :deny}} = ExCedar.authorize(policy, [%{alice | tags: %{}}], request)
  end

  describe "from_json/1 — binary" do
    test "accepts a valid Cedar entities JSON string" do
      json = ~s|[{"uid":{"type":"User","id":"alice"},"attrs":{},"parents":[]}]|
      assert {:ok, ref} = Entities.from_json(json)
      assert is_reference(ref)
    end

    test "malformed JSON returns {:error, %Error.Invalid{}} with message" do
      assert {:error, %Error.Invalid{errors: [%Error.Entities{message: msg} | _]}} =
               Entities.from_json("not valid json at all")

      assert is_binary(msg) and msg != ""
    end

    test "invalid entity structure returns {:error, %Error.Invalid{}}" do
      assert {:error, %Error.Invalid{errors: [_ | _]}} =
               Entities.from_json(~s|[{"bad": "entity"}]|)
    end
  end

  describe "from_json/1 — list" do
    test "accepts a list of entity maps" do
      entities = [
        %{
          "uid" => %{"type" => "User", "id" => "alice"},
          "attrs" => %{"level" => 7},
          "parents" => [%{"type" => "Group", "id" => "admins"}]
        },
        %{
          "uid" => %{"type" => "Group", "id" => "admins"},
          "attrs" => %{},
          "parents" => []
        }
      ]

      assert {:ok, ref} = Entities.from_json(entities)
      assert is_reference(ref)
    end

    test "accepts empty list" do
      assert {:ok, ref} = Entities.from_json([])
      assert is_reference(ref)
    end
  end
end
