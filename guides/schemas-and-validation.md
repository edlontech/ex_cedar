# Schemas and validation

A schema describes the entity types, actions and context your application uses.
Validate policies before deployment, then use the same schema to check the data
you pass to Cedar at runtime.

## Validate a policy

Here, only users can view documents, and a document's owner must be a user.
The policy allows owners to view their own documents.

```elixir
alias ExCedar.{PolicySet, Schema, ValidationResult, Validator}

schema_text = """
entity User;
entity Document { owner: User };
action "view" appliesTo {
  principal: [User],
  resource: [Document],
  context: {}
};
"""

policy = """
permit(principal, action == Action::"view", resource is Document)
when { resource.owner == principal };
"""

{:ok, schema} = Schema.compile(schema_text)
{:ok, policies} = PolicySet.compile(policy)

{:ok, %ValidationResult{validated?: true, errors: [], warnings: _}} =
  Validator.validate(policies, schema)
```

Compilation checks syntax. Validation checks the policy against the schema.
For example, changing `resource.owner` to `resource.author` still parses, but
validation reports an unknown attribute. Check `validated?`, not just `:ok`.
The result contains both `errors` and `warnings`.

For warnings about the schema itself, use `ExCedar.Schema.compile_with_warnings/1`.
It returns `{:ok, schema, messages}` on success.

## Load entities with the schema

Pass the compiled schema to `ExCedar.Entities.from_list/2` or
`ExCedar.Entities.from_json/2`. Cedar validates attributes and action definitions,
decodes entity references and extension values, and loads action groups.

```elixir
alias ExCedar.{Authorizer, Decision, Entities, Entity, EntityUid, Request}

alice = EntityUid.new("User", "alice")
doc = EntityUid.new("Document", "doc1")
entities = [%Entity{uid: doc, attributes: %{"owner" => alice}}]
request = %Request{principal: alice, action: EntityUid.new("Action", "view"), resource: doc}

{:ok, store} = Entities.from_list(entities, schema: schema)
{:ok, %Decision{decision: :allow}} = Authorizer.authorize(policies, store, request)
```

The store retains its schema for context parsing and request validation.
Passing a different schema handle is an error. For a one-off check,
`ExCedar.authorize/4` accepts either schema text or a compiled handle:

```elixir
{:ok, %Decision{decision: :allow}} =
  ExCedar.authorize(policy, entities, request, schema: schema_text)
```

If you first supply `schema:` at authorization time, Cedar validates the existing
store and adds the schema's actions for that call only. It cannot reinterpret
values already decoded without a schema. For batches, that validation repeats
for each native chunk of up to 100 requests.

## Check action groups

Use `ExCedar.Schema.actions/1`, `ExCedar.Schema.action_groups/1` and
`ExCedar.Schema.entity_types/1` to inspect declarations. To load just the actions
and their hierarchy, use `{:ok, store} = ExCedar.Schema.action_entities(schema)`.

When upgrading, recheck policies using `action in Action::"group"`. Membership
from the schema also applies to `forbid` rules and can change a decision.
Correct any entity data that does not conform to the schema.

## Represent time values

For entity attributes or context fields declared as `datetime` and `duration`,
wrap Cedar time strings in the corresponding ExCedar types:

```elixir
%{start: ExCedar.DateTime.new("2026-01-01T00:00:00Z"), ttl: ExCedar.Duration.new("1h")}
```
