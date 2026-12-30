defmodule ExCedar.Entities do
  @moduledoc """
  Compiled Cedar entity store handle.

  Build an entity store from a list of `ExCedar.Entity` structs via
  `from_list/1`, or pass raw Cedar entities JSON via `from_json/1`. The
  compiled handle is immutable and thread-safe.

  Both loaders accept `schema: compiled_schema` to validate entity data, parse
  implicit references and extension values, and load the schema's action hierarchy.
  Reuse that schema handle for authorization.

  `add/2` returns a new handle and leaves the original usable. `get/2`,
  `ancestors/2` and `ancestor?/3` read the store without rebuilding it.
  """

  alias ExCedar.{Entity, EntityUid, Error, Native}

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

  @doc """
  Adds a list of `ExCedar.Entity` structs and returns a **new** handle.

  A store loaded with a schema validates the new entities against it. Returns
  `{:error, %ExCedar.Error.Invalid{}}` if an entity fails validation or its UID
  already belongs to a different entity in the store.
  """
  def add(entities, new) when is_list(new) do
    json = new |> Enum.map(&Entity.to_json/1) |> JSON.encode!()

    with {:error, msg} <- Native.entities_add(entities, json) do
      {:error, Error.to_class([%Error.Entities{message: msg}])}
    end
  end

  @doc """
  Returns the entity with `uid`, or `nil` if the store does not have it.

  `parents` lists every ancestor, not only the direct parents, because Cedar
  stores the computed hierarchy. Loading the result again gives the same store.
  """
  @spec get(reference(), EntityUid.t()) :: Entity.t() | nil
  def get(entities, %EntityUid{} = uid) do
    with json when is_binary(json) <- Native.entities_get(entities, uid) do
      json |> JSON.decode!() |> Entity.from_json()
    end
  end

  @doc "Returns every ancestor of `uid`, or `nil` if the store does not have the entity."
  @spec ancestors(reference(), EntityUid.t()) :: [EntityUid.t()] | nil
  def ancestors(entities, %EntityUid{} = uid), do: Native.entities_ancestors(entities, uid)

  @doc """
  Returns whether `ancestor` is an ancestor of `descendant`, with the semantics
  of `descendant in ancestor` in a policy. An entity counts as its own ancestor.
  """
  @spec ancestor?(reference(), EntityUid.t(), EntityUid.t()) :: boolean()
  def ancestor?(entities, %EntityUid{} = ancestor, %EntityUid{} = descendant) do
    Native.entities_is_ancestor(entities, ancestor, descendant)
  end
end
