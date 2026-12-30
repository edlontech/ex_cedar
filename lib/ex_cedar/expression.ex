defmodule ExCedar.Expression do
  @moduledoc """
  Evaluates a Cedar expression outside of a policy.

  Useful for testing a condition against real data, or for computing a value
  with Cedar's semantics. The expression can read `principal`, `action`,
  `resource` and `context` from the request, and entities from the store.
  """

  alias ExCedar.{EntityUid, Error, Native, PolicySet, Request}

  @doc """
  Evaluates Cedar expression text against `request` and a compiled `entities` handle.

  Returns `{:ok, value}`. Booleans, integers and strings map to themselves,
  entity references to `ExCedar.EntityUid`, sets to lists and records to maps
  with string keys. Cedar only exposes an extension value as Cedar text, so it
  comes back as `{:extension, text}`, for example `{:extension, ~S|decimal("1.5")|}`.

  Options:
  - `:schema` validates the request, as in `ExCedar.Authorizer.authorize/4`.
  - `:depth_limit` bounds expression depth, as in `ExCedar.PolicySet.compile/2`.

  Returns `{:error, %ExCedar.Error.Invalid{}}` if the expression does not parse,
  the request is invalid, or evaluation fails.

      iex> {:ok, ents} = ExCedar.Entities.from_list([])
      iex> request = %ExCedar.Request{
      ...>   principal: ExCedar.EntityUid.new("User", "alice"),
      ...>   action: ExCedar.EntityUid.new("Action", "view"),
      ...>   resource: ExCedar.EntityUid.new("Document", "doc1"),
      ...>   context: %{"attempts" => 2}
      ...> }
      iex> ExCedar.Expression.evaluate("context.attempts < 3", ents, request)
      {:ok, true}
  """
  @spec evaluate(String.t(), reference(), Request.t(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def evaluate(expression, entities, %Request{} = req, opts \\ []) when is_binary(expression) do
    result =
      Native.evaluate_expression(
        expression,
        PolicySet.depth_limit(opts),
        entities,
        EntityUid.to_string(req.principal),
        EntityUid.to_string(req.action),
        EntityUid.to_string(req.resource),
        Request.context_json(req),
        Keyword.get(opts, :schema)
      )

    with {:error, {kind, msg}} <- result do
      error =
        case kind do
          :parse -> %Error.Parse{errors: [%{message: msg, span: nil}]}
          :request -> %Error.Request{message: msg}
          :evaluation -> %Error.Evaluation{message: msg}
        end

      {:error, Error.to_class([error])}
    end
  end
end
