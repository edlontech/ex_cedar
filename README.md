# ExCedar

ExCedar is an Elixir library that wraps the [Cedar](https://www.cedarpolicy.com/) authorization
policy engine via a NIF built with [Rustler](https://github.com/rusterlium/rustler). It gives
Elixir applications a fast, idiomatic interface to Cedar — evaluating authorization decisions
against policies and entity stores — without requiring users to install a Rust toolchain, thanks
to precompiled NIF artifacts distributed with the package.

## Installation

Add `ex_cedar` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:ex_cedar, "~> 0.1"}
  ]
end
```

## Usage

### Authorize

```elixir
policy = """
permit(
  principal == User::"alice",
  action == Action::"view",
  resource == Document::"doc1"
);
"""

entities = [
  %ExCedar.Entity{
    uid: ExCedar.EntityUid.new("User", "alice"),
    attributes: %{},
    parents: []
  }
]

request = %ExCedar.Request{
  principal: ExCedar.EntityUid.new("User", "alice"),
  action: ExCedar.EntityUid.new("Action", "view"),
  resource: ExCedar.EntityUid.new("Document", "doc1"),
  context: %{}
}

{:ok, %ExCedar.Decision{decision: :allow}} = ExCedar.authorize(policy, entities, request)
```

For multiple requests against the same policy set, compile once and reuse the handles:

```elixir
{:ok, ps}   = ExCedar.PolicySet.compile(policy)
{:ok, ents} = ExCedar.Entities.from_list(entities)

{:ok, %ExCedar.Decision{decision: :allow}} =
  ExCedar.Authorizer.authorize(ps, ents, request)
```

### Batch authorization

Use `ExCedar.Authorizer.authorize_many/4` when you have a list of requests
for the same compiled policy set and entity store:

```elixir
other = %{request | resource: ExCedar.EntityUid.new("Document", "doc2")}

[{:ok, %ExCedar.Decision{decision: :allow}}, {:ok, %ExCedar.Decision{decision: :deny}}] =
  ExCedar.Authorizer.authorize_many(ps, ents, [request, other])
```

Results stay in input order, including duplicates. An invalid request returns
`{:error, %ExCedar.Error.Invalid{}}` in its position without discarding other
results. A denial is a successful decision, not a request error.

The same `schema:` option as `authorize/4` applies to every request. Load the
store with the schema up front to avoid revalidating it for each native chunk
of up to 100 requests.

### Validate

Use `ExCedar.Schema` and `ExCedar.Validator` to check that your policies are consistent
with your schema before deploying them:

```elixir
schema_text = """
entity User;
entity Document;
action "view" appliesTo {
  principal: [User],
  resource: [Document],
  context: {}
};
"""

{:ok, schema} = ExCedar.Schema.compile(schema_text)
{:ok, ps}     = ExCedar.PolicySet.compile(policy)

{:ok, %ExCedar.ValidationResult{validated?: true, errors: [], warnings: _}} =
  ExCedar.Validator.validate(ps, schema)
```

Use `ExCedar.Schema.compile_with_warnings/1` for `{:ok, schema, messages}` if you
need schema compilation warnings. These are separate from policy validation findings.

For repeated requests, supply the compiled schema when loading entities. Cedar
validates attributes and action definitions, adds action groups, and uses the
schema to decode entity references and extension values.

```elixir
{:ok, ents} = ExCedar.Entities.from_list(entities, schema: schema)
ExCedar.Authorizer.authorize(ps, ents, request)
# Or use the one-shot API:
ExCedar.authorize(policy, entities, request, schema: schema_text)
```

`Entities.from_json/2` accepts the same option. The store retains its schema for
context parsing and request validation. Passing a different schema handle is an
error. If you first supply `schema:` at authorization time, Cedar validates the
existing store and adds the schema's actions for that call only. This costs more
per request and cannot reinterpret values already decoded without a schema.

**Upgrading:** Policies using `action in Action::"group"` now see membership
from the schema, including in `forbid` rules. Check authorization outcomes and
correct any entity data that does not conform to your schema.

### Policy depth and time values

Cedar expressions have a default and maximum depth of 32. Pass a lower
`depth_limit:` to `PolicySet.compile/2`, `compile!/2`, `from_file/2` or
`ExCedar.authorize/4` to restrict it further. Overly deep expressions produce
parse errors. Depth limits do not bound total input size.

Use Cedar time strings in entity attributes and request context:

```elixir
%{start: ExCedar.DateTime.new("2026-01-01T00:00:00Z"), ttl: ExCedar.Duration.new("1h")}
```

### Policy templates

Cedar supports template policies with `?principal` and `?resource` slots. Use
`ExCedar.PolicySet.link_template/4` to bind slots and get a new, immutable handle.

Cedar assigns ids (`"policy0"`, `"policy1"`, ...) when parsing policy text, so
discover the template id with `template_ids/1` rather than hardcoding it:

```elixir
template = "permit(principal == ?principal, action, resource);"

{:ok, ps} = ExCedar.PolicySet.compile(template)
[template_id] = ExCedar.PolicySet.template_ids(ps)

principal = ExCedar.EntityUid.new("User", "alice")
{:ok, ps2} = ExCedar.PolicySet.link_template(ps, template_id, "alice_policy", %{principal: principal})

# ps is unchanged; ps2 includes the linked policy
ExCedar.PolicySet.policy_ids(ps2)
# => ["alice_policy"]
```

### Updating and inspecting handles

Updates return a new handle and leave the original usable by other processes:

```elixir
{:ok, ps3} = ExCedar.PolicySet.add(ps2, "deny_all", "forbid(principal, action, resource);")
{:ok, ps4} = ExCedar.PolicySet.remove(ps3, "deny_all")
{:ok, ps5} = ExCedar.PolicySet.unlink(ps4, "alice_policy")

{:ok, ents2} = ExCedar.Entities.add(ents, [%ExCedar.Entity{uid: ExCedar.EntityUid.new("User", "bob")}])
```

`PolicySet.add/4` needs an id because Cedar names every policy parsed on its own
`"policy0"`. `PolicySet.to_json/1` and `from_json/2` convert to and from Cedar's
JSON policy set format.

Read a handle without rebuilding it:

```elixir
ExCedar.PolicySet.annotations(ps, "policy0")       # => %{"owner" => "security"}
ExCedar.PolicySet.linked_policies(ps2, template_id) # => {:ok, ["alice_policy"]}

ExCedar.Entities.get(ents, alice)                   # => %ExCedar.Entity{} or nil
ExCedar.Entities.ancestors(ents, alice)             # => [%ExCedar.EntityUid{}, ...] or nil
ExCedar.Entities.ancestor?(ents, admins, alice)     # => true

ExCedar.Schema.actions(schema)                      # also action_groups/1, entity_types/1
{:ok, action_ents} = ExCedar.Schema.action_entities(schema)
```

`ExCedar.Entity` has a `tags` map, read in policies with `hasTag` and `getTag`.

### Evaluating expressions

`ExCedar.Expression.evaluate/4` evaluates Cedar expression text against a
request and an entity store:

```elixir
ExCedar.Expression.evaluate(~S|principal in Group::"admins" && context.mfa|, ents, request)
# => {:ok, true}
```

## Handles

`ExCedar.PolicySet.compile/1`, `ExCedar.Schema.compile/1`, and `ExCedar.Entities.from_list/1`
return opaque NIF resource handles (`ResourceArc`). These handles are:

- **Immutable** — operations that "modify" a policy set (like `link_template/4`) return a
  new handle; the original is unchanged.
- **Thread-safe** — safe to share across processes or store in ETS/module attributes.
- **Not persistent** — handles do not survive a node restart. Recompile from source on
  boot, for example in `Application.start/2` or a supervised startup task.

## Telemetry

ExCedar emits `:telemetry` span events around native operations. See
`ExCedar.Telemetry` for the full event contract.

Events:

- `[:ex_cedar, :authorize, :start | :stop | :exception]`
- `[:ex_cedar, :authorize_many, :start | :stop | :exception]`
- `[:ex_cedar, :compile, :start | :stop | :exception]`

## Precompiled NIFs

By default, ExCedar downloads a precompiled NIF for your platform at compile time — no Rust
toolchain required. To force a source build (for example, when developing ExCedar itself or
targeting an unsupported platform), set `EX_CEDAR_BUILD=1` before compiling:

```sh
EX_CEDAR_BUILD=1 mix compile
```

Documentation is available at <https://hexdocs.pm/ex_cedar>.
