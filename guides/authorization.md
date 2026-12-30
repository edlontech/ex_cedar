# Authorization

Use `ExCedar.authorize/4` for a single check. For repeated checks, compile the
policy set and load the entities once. Each request can then supply its own
principal, action, resource and context.

## Check group membership and MFA

Alice belongs to the admins group. The policy lets admins view documents only
when they've completed multi-factor authentication for the current session.
Store membership on the user and pass the verified MFA status in the request.

```elixir
alias ExCedar.{Authorizer, Decision, Entities, Entity, EntityUid, PolicySet, Request}

policy = """
permit(principal in Group::"admins", action == Action::"view", resource is Document)
when { context.mfa };
"""

alice = EntityUid.new("User", "alice")
admins = EntityUid.new("Group", "admins")
entities = [%Entity{uid: alice, parents: [admins]}, %Entity{uid: admins}]

{:ok, policies} = PolicySet.compile(policy)
{:ok, store} = Entities.from_list(entities)

request = %Request{
  principal: alice,
  action: EntityUid.new("Action", "view"),
  resource: EntityUid.new("Document", "doc1"),
  context: %{"mfa" => true}
}

{:ok, %Decision{decision: :allow}} = Authorizer.authorize(policies, store, request)
```

Cedar denies a request unless at least one `permit` matches and no `forbid`
matches. Inspect `decision.determining_policies` for the IDs behind the outcome.
Individual policies can fail to evaluate even when another policy grants access.
Those failures appear in `decision.errors`, not in an `{:error, reason}` tuple.

## Authorize a batch

Pass requests that share the same policy set and entity store to
`ExCedar.Authorizer.authorize_many/4`.

```elixir
without_mfa = %{request | context: %{"mfa" => false}}

[{:ok, %Decision{decision: :allow}}, {:ok, %Decision{decision: :deny, errors: []}}] =
  Authorizer.authorize_many(policies, store, [request, without_mfa])
```

Results stay in input order, including duplicates. An invalid request returns
`{:error, %ExCedar.Error.Invalid{}}` in its position without discarding other
results. A denial is a successful decision, not a request error.

## Inspect the store and test a condition

`ExCedar.Entities.ancestor?/3` takes the ancestor first. The equivalent Cedar
expression puts the member first. Evaluate an expression to debug a condition,
not to replace authorization against the full policy set.

```elixir
%Entity{uid: ^alice} = Entities.get(store, alice)
[^admins] = Entities.ancestors(store, alice)
true = Entities.ancestor?(store, admins, alice)

condition = ~S|principal in Group::"admins" && context.mfa|
{:ok, true} = ExCedar.Expression.evaluate(condition, store, request)
{:ok, false} = ExCedar.Expression.evaluate(condition, store, without_mfa)
```

Use the entity's `attributes` map for data like a department or document owner.
The separate `tags` map is available to policies through `hasTag` and `getTag`.

## Share and update handles

Compiled policy sets, schemas and entity stores are immutable NIF resources.
Share them across processes or store them in ETS. They don't survive a node
restart, so rebuild them at startup, for example in `Application.start/2`.

Updates return a new handle. Existing requests can keep using the old one.

```elixir
bob = EntityUid.new("User", "bob")
{:ok, updated} = Entities.add(store, [%Entity{uid: bob}])
%Entity{uid: ^bob} = Entities.get(updated, bob)
nil = Entities.get(store, bob)
```

If you have a [schema](schemas-and-validation.md), pass it when loading the
store to avoid validating the same data on every request.

## Telemetry

ExCedar emits `:telemetry` spans for these operations:

- `[:ex_cedar, :compile, :start | :stop | :exception]`
- `[:ex_cedar, :authorize, :start | :stop | :exception]`
- `[:ex_cedar, :authorize_many, :start | :stop | :exception]`

A batch emits one span for the entire list. Its `:error_count` counts failed
requests, not denials. See `ExCedar.Telemetry` for measurements and metadata.
