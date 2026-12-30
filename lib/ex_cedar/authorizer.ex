defmodule ExCedar.Authorizer do
  @moduledoc """
  Authorization over compiled handles.

  Use `ExCedar.authorize/4` for a stateless one-shot call. Use this module
  when you need to authorize multiple requests against the same pre-compiled
  `PolicySet` and `Entities` without recompiling on each call.

  ## Example

      {:ok, ps}   = ExCedar.PolicySet.compile(policy_text)
      {:ok, ents} = ExCedar.Entities.from_list(entities)
      {:ok, %ExCedar.Decision{decision: :allow}} =
        ExCedar.Authorizer.authorize(ps, ents, request)

  When loading entities with `schema:`, authorization reuses that schema for
  context parsing and request validation. Passing a different handle is an error.
  If the schema is first supplied here, Cedar validates the entities and loads
  the action hierarchy for this call only. Load with the schema up front to
  avoid repeating that work.
  """

  alias ExCedar.{Decision, EntityUid, Error, Native, Request}

  @batch_size 100

  @doc """
  Runs authorization over compiled `policy_set` and `entities` handles.

  Options:
  - `:schema` — a compiled `ExCedar.Schema` handle; validates the request
    against the schema before evaluating.

  Returns `{:ok, %ExCedar.Decision{}}` on success, or
  `{:error, %ExCedar.Error.Invalid{}}` if the request is invalid (e.g.
  principal type not in schema).

  Emits `[:ex_cedar, :authorize, :start | :stop | :exception]` telemetry —
  see `ExCedar.Telemetry`.
  """
  @spec authorize(term(), term(), Request.t(), keyword()) ::
          {:ok, Decision.t()} | {:error, term()}
  def authorize(policy_set, entities, %Request{} = req, opts \\ []) do
    :telemetry.span([:ex_cedar, :authorize], %{}, fn ->
      {principal, action, resource, context} = encode_request(req)
      schema = Keyword.get(opts, :schema)

      result =
        Native.authorize(policy_set, entities, principal, action, resource, context, schema)
        |> decode_result()

      stop_meta =
        case result do
          {:ok, decision} ->
            %{
              decision: decision.decision,
              determining_policy_count: length(decision.determining_policies)
            }

          {:error, _} ->
            %{error: true}
        end

      {result, stop_meta}
    end)
  end

  @doc "Like `authorize/4` but returns `%ExCedar.Decision{}` directly and raises on error."
  @spec authorize!(term(), term(), Request.t(), keyword()) :: Decision.t()
  def authorize!(policy_set, entities, %Request{} = req, opts \\ []) do
    Error.unwrap!(authorize(policy_set, entities, req, opts))
  end

  @doc """
  Authorizes a list of requests against the same compiled handles and optional
  `:schema` as `authorize/4`. Returns one result per request in input order,
  including duplicates. An empty list returns `[]`.

  An invalid request returns `{:error, %ExCedar.Error.Invalid{}}` in its own
  position. Policy evaluation errors stay in the decision's `:errors` field.

  Each native call handles up to #{@batch_size} requests. Supplying `:schema`
  for an unbound store validates it once per chunk. The entire list emits
  one `[:ex_cedar, :authorize_many]` span. See `ExCedar.Telemetry`.
  """
  @spec authorize_many(reference(), reference(), [Request.t()], keyword()) ::
          [{:ok, Decision.t()} | {:error, term()}]
  def authorize_many(policy_set, entities, requests, opts \\ []) when is_list(requests) do
    metadata = %{request_count: length(requests)}

    :telemetry.span([:ex_cedar, :authorize_many], metadata, fn ->
      schema = Keyword.get(opts, :schema)

      results =
        requests
        |> Stream.chunk_every(@batch_size)
        |> Enum.flat_map(fn chunk ->
          encoded = Enum.map(chunk, &encode_item/1)
          Enum.map(Native.authorize_many(policy_set, entities, encoded, schema), &decode_result/1)
        end)

      errors = Enum.count(results, &match?({:error, _}, &1))
      {results, Map.put(metadata, :error_count, errors)}
    end)
  end

  defp encode_request(%Request{} = req) do
    {EntityUid.to_string(req.principal), EntityUid.to_string(req.action),
     EntityUid.to_string(req.resource), Request.context_json(req)}
  end

  defp encode_item(req) do
    {:ok, encode_request(req)}
  rescue
    error in [ArgumentError, FunctionClauseError, Protocol.UndefinedError] ->
      {:error, Exception.message(error)}
  catch
    :error, :unexpected_end -> {:error, "incomplete UTF-8 in request context"}
    :error, {:invalid_byte, _} -> {:error, "invalid UTF-8 in request context"}
  end

  defp decode_result({:ok, raw}), do: {:ok, struct(Decision, raw)}
  defp decode_result({:error, msg}), do: {:error, Error.to_class([%Error.Request{message: msg}])}
end
