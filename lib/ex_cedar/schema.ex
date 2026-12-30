defmodule ExCedar.Schema do
  @moduledoc """
  Compiled Cedar schema handle.

  Accepts human-syntax Cedar schemas via `compile/1` and Cedar JSON schemas
  via `from_json/1`. The compiled handle is immutable, thread-safe, and can be
  passed to `ExCedar.Validator.validate/3` or supplied as the `schema:` option
  on `ExCedar.Authorizer.authorize/4`.

  Like all compiled handles, it does not survive a node restart.
  """

  alias ExCedar.{Error, Native}

  @doc """
  Parses human-syntax Cedar schema text and returns a compiled handle.

  Returns `{:error, %ExCedar.Error.Invalid{}}` on a schema syntax error.
  """
  def compile(text) when is_binary(text) do
    with {:ok, schema, _warnings} <- compile_with_warnings(text), do: {:ok, schema}
  end

  @doc "Parses Cedar schema text and returns `{:ok, handle, warning_messages}` or `{:error, reason}`."
  def compile_with_warnings(text) when is_binary(text) do
    with {:ok, {schema, warnings}} <- wrap_nif(Native.schema_from_str(text)) do
      {:ok, schema, warnings}
    end
  end

  @doc "Like `compile/1` but raises an `ExCedar.Error` exception on failure."
  def compile!(text) do
    Error.unwrap!(compile(text))
  end

  @doc """
  Parses a Cedar JSON schema (binary string or map) and returns a compiled
  handle.

  Returns `{:error, %ExCedar.Error.Invalid{}}` on a schema error.
  """
  def from_json(json) when is_binary(json) do
    wrap_nif(Native.schema_from_json(json))
  end

  def from_json(term) when is_map(term) do
    json = JSON.encode!(term)
    wrap_nif(Native.schema_from_json(json))
  end

  @doc "Like `from_json/1` but raises an `ExCedar.Error` exception on failure."
  def from_json!(json) do
    Error.unwrap!(from_json(json))
  end

  @doc "Returns the `ExCedar.EntityUid` of every action declared in the schema."
  def actions(schema), do: Native.schema_actions(schema)

  @doc "Returns the `ExCedar.EntityUid` of every action that other actions are members of."
  def action_groups(schema), do: Native.schema_action_groups(schema)

  @doc ~S|Returns the name of every entity type declared in the schema, such as `"App::User"`.|
  def entity_types(schema), do: Native.schema_entity_types(schema)

  @doc """
  Returns `{:ok, entities}` with an `ExCedar.Entities` handle holding the
  schema's action entities and their hierarchy. The handle is bound to this
  schema, so `ExCedar.Entities.add/2` validates against it.
  """
  def action_entities(schema) do
    with {:error, msg} <- Native.schema_action_entities(schema) do
      {:error, Error.to_class([%Error.Entities{message: msg}])}
    end
  end

  defp wrap_nif({:ok, _} = ok), do: ok

  defp wrap_nif({:error, msg}) do
    {:error, Error.to_class([%Error.Schema{message: msg, details: nil}])}
  end
end
