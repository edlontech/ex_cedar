# Authorization with ExCedar

Grant access only on `{:ok, %ExCedar.Decision{decision: :allow}}`. Matching `{:ok, _}` also accepts denials. Use `ExCedar.authorize/3` for a one-off check. Compile once and reuse handles for repeated checks.

## Check a request

Build the principal from the authenticated identity and the resource attributes from trusted application data. Pass IDs as `ExCedar.EntityUid` values instead of interpolating them into policy text.

```elixir
alias ExCedar.{Decision, Entity, EntityUid, Request}

policy = """
permit(principal, action == Action::"view", resource is Document)
when { resource.owner == principal };
"""

alice = EntityUid.new("User", "alice")
doc = EntityUid.new("Document", "doc1")
entities = [%Entity{uid: doc, attributes: %{"owner" => alice}}]
request = %Request{principal: alice, action: EntityUid.new("Action", "view"), resource: doc}

{:ok, %Decision{decision: :allow}} = ExCedar.authorize(policy, entities, request)

other = %{request | principal: EntityUid.new("User", "bob")}
{:ok, %Decision{decision: :deny, errors: []}} = ExCedar.authorize(policy, entities, other)
```

- Put group UIDs in the member's `parents` list. Put request-specific facts like verified MFA status in `request.context`, not in the shared entity store.
- Cedar denies by default. A matching `forbid` overrides every `permit`. Handle `{:error, reason}` separately from a denial and never grant access on error.
- Check `decision.errors` even on `:allow`. A policy can fail to evaluate while another permits access. In tests, match `errors: []` for expected denials so a missing attribute cannot make a negative test pass by accident. Inspect `decision.determining_policies` for the policy IDs behind the outcome.

## Validate policies and reuse handles

Compiling parses the policy. To check it against a schema before deploying, call `ExCedar.Validator.validate/2` and match `validated?: true`. Validation findings come back in `{:ok, result}`. Inspect `result.errors` and `result.warnings`.

```elixir
alias ExCedar.{Authorizer, Entities, PolicySet, Schema, ValidationResult, Validator}

schema_text = """
entity User;
entity Document { owner: User };
action "view" appliesTo { principal: [User], resource: [Document], context: {} };
"""

{:ok, schema} = Schema.compile(schema_text)
{:ok, policies} = PolicySet.compile(policy)
{:ok, %ValidationResult{validated?: true}} = Validator.validate(policies, schema)
{:ok, store} = Entities.from_list(entities, schema: schema)

[{:ok, %Decision{decision: :allow}}, {:ok, %Decision{decision: :deny, errors: []}}] =
  Authorizer.authorize_many(policies, store, [request, other])
```

- Pass the compiled schema to `Entities.from_list/2` or `Entities.from_json/2` to validate entities, decode references and load action groups. `Authorizer.authorize(policies, store, request)` reuses it. Passing a different schema handle is an error.
- Supplying `schema:` first at authorization time validates the store and loads actions for that call only. It cannot reinterpret values already decoded without the schema. Only the one-shot `ExCedar.authorize/4` accepts schema text as well as a handle.
- `Authorizer.authorize_many/3` returns a list, not `{:ok, results}`. It preserves order and duplicates. An invalid request produces `{:error, %ExCedar.Error.Invalid{}}` in its own position without discarding other results.
- Share immutable handles across processes or keep them in ETS. Rebuild them on node startup. Use the new handle returned by `Entities.add/2`, `PolicySet.add/3` or `PolicySet.link_template/4`. The original still enforces the old data or policies.
- For templates, look up the ID with `PolicySet.template_ids/1` instead of assuming `"policy0"`. Bind `?principal` and `?resource` slots with `EntityUid` values under `:principal` and `:resource`. Use `PolicySet.unlink/2` for a linked policy and `PolicySet.remove/2` for a static one.
