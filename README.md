# ExCedar

ExCedar lets Elixir applications check authorization requests against
[Cedar](https://www.cedarpolicy.com/) policies. It runs the Cedar engine in a
[Rustler](https://github.com/rusterlium/rustler) NIF.

## Installation

Add `ex_cedar` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:ex_cedar, "~> 0.1"}
  ]
end
```

ExCedar downloads a precompiled NIF at compile time. On supported platforms,
you don't need Rust. To build from source instead, install Rust and run
`EX_CEDAR_BUILD=1 mix compile`.

## Authorize a request

This policy lets Alice view one document. It compares IDs directly, so the
entity list can be empty.

```elixir
alias ExCedar.{Decision, EntityUid, Request}

policy = """
permit(
  principal == User::"alice",
  action == Action::"view",
  resource == Document::"doc1"
);
"""

request = %Request{
  principal: EntityUid.new("User", "alice"),
  action: EntityUid.new("Action", "view"),
  resource: EntityUid.new("Document", "doc1")
}

{:ok, %Decision{decision: :allow}} = ExCedar.authorize(policy, [], request)

other = %{request | resource: EntityUid.new("Document", "doc2")}
{:ok, %Decision{decision: :deny}} = ExCedar.authorize(policy, [], other)
```

Grant access only on `:allow`. Both decisions return `{:ok, decision}`.
An `{:error, reason}` means the check failed.

## Guides

- [Authorization](guides/authorization.md): use groups and request context, reuse handles, and check requests in batches.
- [Schemas and validation](guides/schemas-and-validation.md): check policies before deployment and validate entities and requests.
- [Policy sets and templates](guides/policy-sets-and-templates.md): bind template slots, update policies, and export a policy set.

See the [API reference](https://hexdocs.pm/ex_cedar/api-reference.html) for all modules and functions.
