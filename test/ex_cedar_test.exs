defmodule ExCedarTest do
  use ExUnit.Case

  doctest ExCedar

  alias ExCedar.{Authorizer, Decision, Entities, EntityUid, Error, PolicySet, Request, Schema}

  @permit_policy """
  permit(principal == User::"alice", action == Action::"view", resource == Document::"doc1");
  """

  @request %Request{
    principal: EntityUid.new("User", "alice"),
    action: EntityUid.new("Action", "view"),
    resource: EntityUid.new("Document", "doc1"),
    context: %{}
  }

  describe "ExCedar.authorize/4 (facade)" do
    test "permit policy yields allow with determining policy" do
      assert {:ok, %Decision{decision: :allow, determining_policies: [_ | _]}} =
               ExCedar.authorize(@permit_policy, [], @request)
    end

    test "no matching permit yields deny" do
      no_match = %Request{
        principal: EntityUid.new("User", "bob"),
        action: EntityUid.new("Action", "view"),
        resource: EntityUid.new("Document", "doc1"),
        context: %{}
      }

      assert {:ok, %Decision{decision: :deny, determining_policies: []}} =
               ExCedar.authorize(@permit_policy, [], no_match)
    end

    test "works without precompiling handles" do
      assert {:ok, %Decision{}} = ExCedar.authorize(@permit_policy, [], @request)
    end

    test "returns error on invalid policy text" do
      assert {:error, _} = ExCedar.authorize("not a policy", [], @request)
    end

    test "datetime and duration values work in context and entity attributes" do
      user = %ExCedar.Entity{
        uid: @request.principal,
        attributes: %{start: ExCedar.DateTime.new("2026-01-01T00:00:00Z")}
      }

      request = %{@request | context: %{ttl: ExCedar.Duration.new("1h")}}

      policy = ~S"""
      permit(principal, action, resource) when {
        principal.start.offset(context.ttl) == datetime("2026-01-01T01:00:00Z")
      };
      """

      assert {:ok, %Decision{decision: :allow}} = ExCedar.authorize(policy, [user], request)
    end

    test "per-policy evaluation errors surface in Decision.errors" do
      policy = ~s|permit(principal, action, resource) when { principal.missing == 1 };|

      alice = %ExCedar.Entity{uid: EntityUid.new("User", "alice")}

      assert {:ok, %Decision{decision: :deny, errors: [_ | _]}} =
               ExCedar.authorize(policy, [alice], @request)
    end
  end

  @schema_text """
  entity User;
  entity Document;
  action "view" appliesTo {
    principal: [User],
    resource: [Document],
    context: {}
  };
  """

  describe "ExCedar.authorize/4 with schema:" do
    test "a group forbid overrides a permit even when the schema is supplied late" do
      schema =
        Schema.compile!(~S"""
        entity User;
        entity Document;
        action "read";
        action "view" in [Action::"read"] appliesTo { principal: [User], resource: [Document] };
        """)

      policy = @permit_policy <> ~S|forbid(principal, action in Action::"read", resource);|

      assert {:ok, %Decision{decision: :deny, determining_policies: ["policy1"]}} =
               ExCedar.authorize(policy, [], @request, schema: schema)

      {:ok, store} = Entities.from_list([])
      ps = PolicySet.compile!(policy)

      assert {:ok, %Decision{decision: :deny, determining_policies: ["policy1"]}} =
               Authorizer.authorize(ps, store, @request, schema: schema)

      assert {:ok, %Decision{decision: :allow}} = Authorizer.authorize(ps, store, @request)
    end

    test "uses the action schema to decode implicit context references" do
      schema = String.replace(@schema_text, "context: {}", "context: { owner: User }")
      req = %{@request | context: %{owner: %{type: "User", id: "alice"}}}
      policy = "permit(principal, action, resource) when { context.owner == principal };"

      assert {:ok, %Decision{decision: :allow}} =
               ExCedar.authorize(policy, [], req, schema: schema)
    end

    test "rejects a conflicting action at load time and when applying a schema later" do
      schema = Schema.compile!(@schema_text)
      action = %ExCedar.Entity{uid: @request.action, parents: [EntityUid.new("Action", "other")]}
      assert {:error, %Error.Invalid{}} = Entities.from_list([action], schema: schema)

      {:ok, store} = Entities.from_list([action])
      ps = PolicySet.compile!(@permit_policy)

      assert {:error, %Error.Invalid{}} =
               Authorizer.authorize(ps, store, @request, schema: schema)
    end

    test "a bound store validates requests and cannot switch schemas" do
      schema = Schema.compile!(@schema_text)
      {:ok, store} = Entities.from_json([], schema: schema)
      ps = PolicySet.compile!(@permit_policy)
      invalid = %{@request | action: EntityUid.new("Action", "unknown")}
      assert {:error, %Error.Invalid{}} = Authorizer.authorize(ps, store, invalid)
      other = Schema.compile!(@schema_text <> "entity Group;")
      assert {:error, %Error.Invalid{}} = Authorizer.authorize(ps, store, @request, schema: other)
    end

    test "valid request with schema returns Decision" do
      assert {:ok, %Decision{decision: :allow}} =
               ExCedar.authorize(@permit_policy, [], @request, schema: @schema_text)
    end

    test "invalid principal type with schema returns Invalid error" do
      invalid_req = %Request{
        principal: EntityUid.new("Group", "admins"),
        action: EntityUid.new("Action", "view"),
        resource: EntityUid.new("Document", "doc1"),
        context: %{}
      }

      assert {:error, %Error.Invalid{}} =
               ExCedar.authorize(@permit_policy, [], invalid_req, schema: @schema_text)
    end

    test "bad schema text returns error before authorizing" do
      assert {:error, %Error.Invalid{}} =
               ExCedar.authorize(@permit_policy, [], @request, schema: "not a schema")
    end
  end

  describe "ExCedar.Authorizer.authorize_many/4" do
    test "preserves order and duplicates around invalid requests and evaluation errors" do
      ps =
        PolicySet.compile!(
          @permit_policy <> "permit(principal, action, resource) when { context.mfa };"
        )

      {:ok, store} = Entities.from_list([])
      allowed = %{@request | context: %{mfa: false}}
      invalid = %{@request | principal: EntityUid.new("bad type", "alice")}
      denied = %{@request | principal: EntityUid.new("User", "bob")}

      assert [
               {:ok, %Decision{decision: :allow, determining_policies: ["policy0"], errors: []}},
               {:error, %Error.Invalid{errors: [%Error.Request{}]}},
               {:ok, %Decision{decision: :deny, determining_policies: [], errors: [_]}},
               {:ok, %Decision{decision: :allow, errors: []}}
             ] = Authorizer.authorize_many(ps, store, [allowed, invalid, denied, allowed])
    end

    test "a late schema applies action groups and validates each request without rebinding the store" do
      schema =
        Schema.compile!(~S"""
        entity User;
        entity Document;
        action "read";
        action "view" in [Action::"read"] appliesTo { principal: [User], resource: [Document] };
        """)

      ps =
        PolicySet.compile!(
          @permit_policy <> ~S|forbid(principal, action in Action::"read", resource);|
        )

      {:ok, store} = Entities.from_list([])
      invalid = %{@request | action: EntityUid.new("Action", "unknown")}

      assert [
               {:ok, %Decision{decision: :deny, determining_policies: ["policy1"]}},
               {:error, %Error.Invalid{}},
               {:ok, %Decision{decision: :deny, determining_policies: ["policy1"]}}
             ] =
               Authorizer.authorize_many(ps, store, [@request, invalid, @request], schema: schema)

      assert [{:ok, %Decision{decision: :allow}}] =
               Authorizer.authorize_many(ps, store, [@request])

      assert [] = Authorizer.authorize_many(ps, store, [])
    end

    test "a bound store checks requests and rejects a different schema for every item" do
      schema = Schema.compile!(@schema_text)
      {:ok, store} = Entities.from_json([], schema: schema)
      ps = PolicySet.compile!(@permit_policy)
      requests = [@request, %{@request | action: EntityUid.new("Action", "unknown")}]

      assert [{:ok, %Decision{decision: :allow}}, {:error, %Error.Invalid{}}] =
               Authorizer.authorize_many(ps, store, requests)

      other = Schema.compile!(@schema_text <> "entity Group;")

      assert [{:error, %Error.Invalid{}}, {:error, %Error.Invalid{}}] =
               Authorizer.authorize_many(ps, store, [@request, @request], schema: other)
    end

    test "bad context values and malformed UIDs do not discard other results" do
      ps = PolicySet.compile!(@permit_policy)
      {:ok, store} = Entities.from_list([])
      bad_context = %{@request | context: %{score: 1.5}}
      bad_uid = %{@request | resource: EntityUid.new("Document", <<255>>)}
      truncated = %{@request | context: %{text: <<0xE2>>}}
      requests = [@request, bad_context, bad_uid, truncated, @request]

      assert [
               {:ok, %Decision{decision: :allow}},
               {:error, %Error.Invalid{errors: [%Error.Request{}]}},
               {:error, %Error.Invalid{errors: [%Error.Request{}]}},
               {:error, %Error.Invalid{errors: [%Error.Request{}]}},
               {:ok, %Decision{decision: :allow}}
             ] = Authorizer.authorize_many(ps, store, requests)
    end
  end

  describe "ExCedar.Authorizer.authorize/4" do
    test "authorize!/4 returns Decision on success" do
      {:ok, ps} = ExCedar.PolicySet.compile(@permit_policy)
      {:ok, ents} = ExCedar.Entities.from_list([])

      assert %Decision{decision: :allow} =
               ExCedar.Authorizer.authorize!(ps, ents, @request)
    end

    test "authorize!/4 raises on bad principal uid" do
      {:ok, ps} = ExCedar.PolicySet.compile(@permit_policy)
      {:ok, ents} = ExCedar.Entities.from_list([])

      bad_req = %Request{
        principal: %EntityUid{type: "bad type with spaces", id: "x"},
        action: EntityUid.new("Action", "view"),
        resource: EntityUid.new("Document", "doc1"),
        context: %{}
      }

      assert_raise ExCedar.Error.Invalid, fn ->
        ExCedar.Authorizer.authorize!(ps, ents, bad_req)
      end
    end
  end
end
