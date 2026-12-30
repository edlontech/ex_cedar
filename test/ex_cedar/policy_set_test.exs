defmodule ExCedar.PolicySetTest do
  use ExUnit.Case, async: true

  doctest ExCedar.PolicySet

  alias ExCedar.PolicySet

  @valid_policy "permit(principal, action, resource);"

  test "rejects deeply nested expressions by default and supports stricter limits" do
    deep = Enum.reduce(1..70, "true", fn _, expr -> "(true && #{expr})" end)

    assert {:error, %ExCedar.Error.Invalid{}} =
             PolicySet.compile("permit(principal, action, resource) when { #{deep} };")

    policy = "permit(principal, action, resource) when { principal.age > 18 };"
    assert {:ok, _} = PolicySet.compile(policy)
    assert {:error, %ExCedar.Error.Invalid{}} = PolicySet.compile(policy, depth_limit: 1)
    assert_raise ArgumentError, fn -> PolicySet.compile(policy, depth_limit: 0) end
  end

  test "compile/1 returns {:ok, ref} for valid policy" do
    assert {:ok, ref} = PolicySet.compile(@valid_policy)
    assert is_reference(ref)
  end

  test "compile/1 returns {:error, %ExCedar.Error.Invalid{}} for invalid policy" do
    assert {:error, %ExCedar.Error.Invalid{errors: [_ | _]}} = PolicySet.compile("not a policy")
  end

  test "compile/1 error contains a Cedar parse message" do
    {:error, %ExCedar.Error.Invalid{errors: errors}} = PolicySet.compile("not a policy")
    assert [%ExCedar.Error.Parse{errors: [%{message: msg} | _]} | _] = errors
    assert is_binary(msg) and msg != ""
  end

  test "compile!/1 returns ref for valid policy" do
    ref = PolicySet.compile!(@valid_policy)
    assert is_reference(ref)
  end

  test "compile!/1 raises for invalid policy" do
    assert_raise ExCedar.Error.Invalid, fn ->
      PolicySet.compile!("not a policy")
    end
  end

  @tag :tmp_dir
  test "from_file/1 round-trips via a temp file", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "test.cedar")
    File.write!(path, @valid_policy)
    assert {:ok, ref} = PolicySet.from_file(path)
    assert is_reference(ref)
  end

  describe "Cedar JSON" do
    test "to_json/1 output loads back with from_json/2, keeping templates and links" do
      ps = PolicySet.compile!("permit(principal == ?principal, action, resource);")
      alice = ExCedar.EntityUid.new("User", "alice")
      {:ok, ps} = PolicySet.link_template(ps, "policy0", "alice", %{principal: alice})

      assert {:ok, %{"templates" => %{"policy0" => _}} = json} = PolicySet.to_json(ps)
      assert {:ok, loaded} = PolicySet.from_json(json)
      assert PolicySet.policy_ids(loaded) == ["alice"]
      assert {:ok, from_text} = PolicySet.from_json(JSON.encode!(json))
      assert PolicySet.template_ids(from_text) == ["policy0"]
    end

    test "from_json/2 rejects malformed input and applies the depth limit" do
      assert {:error, %ExCedar.Error.Invalid{errors: [%ExCedar.Error.PolicySet{}]}} =
               PolicySet.from_json(%{"staticPolicies" => "nope"})

      policy = "permit(principal, action, resource) when { principal.age > 18 };"
      {:ok, json} = policy |> PolicySet.compile!() |> PolicySet.to_json()

      assert {:ok, _} = PolicySet.from_json(json)
      assert {:error, %ExCedar.Error.Invalid{}} = PolicySet.from_json(json, depth_limit: 1)
    end
  end

  describe "updates" do
    setup do
      %{ps: PolicySet.compile!(@valid_policy)}
    end

    test "add/4 returns a new handle and leaves the original unchanged", %{ps: ps} do
      assert {:ok, ps2} = PolicySet.add(ps, "deny_all", "forbid(principal, action, resource);")
      assert Enum.sort(PolicySet.policy_ids(ps2)) == ["deny_all", "policy0"]
      assert PolicySet.policy_ids(ps) == ["policy0"]

      request = %ExCedar.Request{
        principal: ExCedar.EntityUid.new("User", "a"),
        action: ExCedar.EntityUid.new("Action", "view"),
        resource: ExCedar.EntityUid.new("Doc", "1")
      }

      {:ok, ents} = ExCedar.Entities.from_list([])
      assert {:ok, %{decision: :deny}} = ExCedar.Authorizer.authorize(ps2, ents, request)
      assert {:ok, %{decision: :allow}} = ExCedar.Authorizer.authorize(ps, ents, request)
    end

    test "add/4 rejects duplicate ids, bad syntax, templates and deep expressions", %{ps: ps} do
      for {text, opts} <- [
            {@valid_policy, [id: "policy0"]},
            {"not a policy", []},
            {"permit(principal == ?principal, action, resource);", []},
            {"permit(principal, action, resource) when { principal.age > 18 };", [depth_limit: 1]}
          ] do
        {id, opts} = Keyword.pop(opts, :id, "new")

        assert {:error, %ExCedar.Error.Invalid{errors: [%ExCedar.Error.PolicySet{}]}} =
                 PolicySet.add(ps, id, text, opts)
      end
    end

    test "remove/2 drops a static policy and rejects unknown ids", %{ps: ps} do
      assert {:ok, ps2} = PolicySet.remove(ps, "policy0")
      assert PolicySet.policy_ids(ps2) == []
      assert PolicySet.policy_ids(ps) == ["policy0"]

      assert {:error, %ExCedar.Error.Invalid{errors: [%ExCedar.Error.PolicySet{}]}} =
               PolicySet.remove(ps, "missing")
    end
  end

  describe "templates and annotations" do
    setup do
      ps =
        PolicySet.compile!("""
        @owner("security")
        permit(principal == ?principal, action, resource);
        @owner("platform")
        @reviewed
        permit(principal, action, resource);
        """)

      alice = ExCedar.EntityUid.new("User", "alice")
      {:ok, linked} = PolicySet.link_template(ps, "policy0", "alice", %{principal: alice})
      %{ps: ps, linked: linked}
    end

    test "linked_policies/2 lists links and rejects unknown templates", ctx do
      assert PolicySet.linked_policies(ctx.ps, "policy0") == {:ok, []}
      assert PolicySet.linked_policies(ctx.linked, "policy0") == {:ok, ["alice"]}

      assert {:error, %ExCedar.Error.Invalid{errors: [%ExCedar.Error.PolicySet{}]}} =
               PolicySet.linked_policies(ctx.ps, "missing")
    end

    test "unlink/2 removes a linked policy and rejects static ones", ctx do
      assert {:ok, unlinked} = PolicySet.unlink(ctx.linked, "alice")
      assert PolicySet.linked_policies(unlinked, "policy0") == {:ok, []}
      assert PolicySet.linked_policies(ctx.linked, "policy0") == {:ok, ["alice"]}

      assert {:error, %ExCedar.Error.Invalid{errors: [%ExCedar.Error.TemplateLink{}]}} =
               PolicySet.unlink(ctx.linked, "policy1")
    end

    test "annotations/2 reads policies and templates, nil for unknown ids", ctx do
      assert PolicySet.annotations(ctx.ps, "policy0") == %{"owner" => "security"}

      assert PolicySet.annotations(ctx.ps, "policy1") == %{
               "owner" => "platform",
               "reviewed" => ""
             }

      assert PolicySet.annotations(ctx.ps, "missing") == nil
    end
  end
end
