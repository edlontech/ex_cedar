# Policy sets and templates

Use a static policy for a fixed rule. When the same rule applies to different
principals or resources, compile a template and bind its `?principal` or
`?resource` slots to entity UIDs.

## Link a template

This template grants a user permission to view a specific document. Linking it
creates a policy for Alice and leaves the original set unchanged.

```elixir
alias ExCedar.{EntityUid, PolicySet}

template = """
permit(principal == ?principal, action == Action::"view", resource == ?resource);
"""

{:ok, policies} = PolicySet.compile(template)
[template_id] = PolicySet.template_ids(policies)

bindings = %{
  principal: EntityUid.new("User", "alice"),
  resource: EntityUid.new("Document", "doc1")
}

{:ok, linked} = PolicySet.link_template(policies, template_id, "alice_view", bindings)
{:ok, ["alice_view"]} = PolicySet.linked_policies(linked, template_id)
{:ok, []} = PolicySet.linked_policies(policies, template_id)
```

Cedar assigns IDs like `"policy0"` and `"policy1"` when parsing text. Look up
template IDs with `ExCedar.PolicySet.template_ids/1` rather than guessing one.
Give each linked policy a unique ID so you can revoke it later.

## Add and remove policies

`ExCedar.PolicySet.add/4` also requires an explicit ID because Cedar names each
policy parsed on its own `"policy0"`. Use the returned handle for subsequent
checks. Here a temporary `forbid` overrides Alice's permission.

```elixir
block = """
@owner("security")
forbid(principal, action, resource);
"""

{:ok, blocked} = PolicySet.add(linked, "freeze", block)
["alice_view", "freeze"] = Enum.sort(PolicySet.policy_ids(blocked))
%{"owner" => "security"} = PolicySet.annotations(blocked, "freeze")

{:ok, restored} = PolicySet.remove(blocked, "freeze")
{:ok, revoked} = PolicySet.unlink(restored, "alice_view")
{:ok, []} = PolicySet.linked_policies(revoked, template_id)
```

Use `ExCedar.PolicySet.remove/2` for static policies and `ExCedar.PolicySet.unlink/2`
for linked policies. Unlinking leaves the template available for reuse.

## Export and reload a policy set

Keep policy source or Cedar JSON rather than persisting a native handle.
`ExCedar.PolicySet.to_json/1` returns a decoded map containing static policies,
templates and links. `ExCedar.PolicySet.from_json/2` accepts a map or JSON string.

```elixir
{:ok, data} = PolicySet.to_json(linked)
{:ok, reloaded} = PolicySet.from_json(data)
{:ok, ["alice_view"]} = PolicySet.linked_policies(reloaded, template_id)
```

## Limit expression depth

Cedar expressions have a default and maximum depth of 32. Pass a lower
`depth_limit:` to `ExCedar.PolicySet.compile/2`, `ExCedar.PolicySet.compile!/2`,
`ExCedar.PolicySet.from_file/2` or `ExCedar.authorize/4` to restrict it further.
Overly deep expressions produce parse errors. Depth limits do not bound total
input size.
