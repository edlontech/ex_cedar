defmodule ExCedar.Entities do
  @moduledoc """
  Compiled Cedar entity store handle.

  Build an entity store from a list of `ExCedar.Entity` structs via
  `from_list/1`, or pass raw Cedar entities JSON via `from_json/1`. The
  compiled handle is immutable and thread-safe.

  Both loaders accept `schema: compiled_schema` to validate entity data, parse
  implicit references and extension values, and load the schema's action hierarchy.
  Reuse that schema handle for authorization.
  """

  alias ExCedar.{Entity, Error, Native}

  @doc """
  Encodes a list of `ExCedar.Entity` structs to Cedar entities JSON and
  returns a compiled handle.

  Returns `{:error, %ExCedar.Error.Invalid{}}` if Cedar rejects the entity
  data (e.g. a duplicate entity UID or a malformed entity reference).
  """
  def from_list(entities, opts \\ []) when is_list(entities) do
    entities |> Enum.map(&Entity.to_json/1) |> from_json(opts)
  end

  @doc """
  Parses raw Cedar entities JSON (binary string, list, or map) and returns a
  compiled handle. Useful as an escape hatch when working with Cedar JSON
  produced by other tools.
  """
  def from_json(json, opts \\ [])

  def from_json(term, opts) when is_list(term) or is_map(term) do
    from_json(JSON.encode!(term), opts)
  end

  def from_json(json, opts) when is_binary(json) do
    with {:error, msg} <- Native.entities_from_json(json, Keyword.get(opts, :schema)) do
      {:error, Error.to_class([%Error.Entities{message: msg}])}
    end
  end
end
