defmodule ExCedar.Entity do
  @moduledoc """
  Cedar entity: a uid, a map of attributes, a list of parent UIDs, and optional tags.

  Build entity structs and pass a list of them to `ExCedar.Entities.from_list/1`.

      %ExCedar.Entity{
        uid: ExCedar.EntityUid.new("User", "alice"),
        attributes: %{"department" => "eng", "level" => 7},
        parents: [ExCedar.EntityUid.new("Group", "admins")]
      }

  Attribute values follow Cedar's JSON value encoding rules (booleans, integers,
  strings, lists as sets, maps as records, entity references, and extension
  values like `ExCedar.Decimal` and `ExCedar.IpAddr`). Tags take the same values
  and are read in policies with `hasTag` and `getTag`.
  """

  alias ExCedar.{EntityUid, Value}

  defstruct [:uid, attributes: %{}, parents: [], tags: %{}]

  @type t :: %__MODULE__{
          uid: EntityUid.t(),
          attributes: map(),
          parents: [EntityUid.t()],
          tags: map()
        }

  @doc "Encodes the entity as a Cedar entities JSON object."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{uid: uid, attributes: attributes, parents: parents, tags: tags}) do
    json = %{
      "uid" => EntityUid.to_json(uid),
      "attrs" => Value.encode(attributes),
      "parents" => Enum.map(parents, &EntityUid.to_json/1)
    }

    if tags == %{}, do: json, else: Map.put(json, "tags", Value.encode(tags))
  end

  @doc false
  @spec from_json(map()) :: t()
  def from_json(%{"uid" => uid, "attrs" => attrs, "parents" => parents} = json) do
    %__MODULE__{
      uid: uid(uid),
      attributes: Value.decode(attrs),
      parents: Enum.map(parents, &uid/1),
      tags: Value.decode(Map.get(json, "tags", %{}))
    }
  end

  defp uid(%{"type" => type, "id" => id}), do: EntityUid.new(type, id)
end
