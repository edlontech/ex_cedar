defmodule ExCedar.Value do
  @moduledoc false

  alias ExCedar.{DateTime, Decimal, Duration, EntityUid, IpAddr}

  @spec encode(term()) :: term()
  def encode(v) when is_boolean(v), do: v
  def encode(v) when is_integer(v), do: v
  def encode(v) when is_binary(v), do: v
  def encode(v) when is_list(v), do: Enum.map(v, &encode/1)
  def encode(%EntityUid{} = uid), do: %{"__entity" => EntityUid.to_json(uid)}
  def encode(%DateTime{value: value}), do: extension("datetime", value)
  def encode(%Decimal{value: value}), do: extension("decimal", value)
  def encode(%Duration{value: value}), do: extension("duration", value)
  def encode(%IpAddr{value: value}), do: extension("ip", value)

  def encode(v) when is_map(v) and not is_struct(v) do
    Map.new(v, fn {k, val} -> {to_string(k), encode(val)} end)
  end

  def encode(other) do
    raise ArgumentError,
          "cannot encode #{inspect(other)} as a Cedar value: Cedar has no float, null, atom, or tuple type"
  end

  defp extension(name, value), do: %{"__extn" => %{"fn" => name, "arg" => value}}

  @extensions %{
    "datetime" => DateTime,
    "decimal" => Decimal,
    "duration" => Duration,
    "ip" => IpAddr
  }

  @doc """
  Decodes Cedar JSON into the values `encode/1` accepts. An extension call this
  library has no struct for stays a raw `"__extn"` map, which still encodes back.
  """
  @spec decode(term()) :: term()
  def decode(%{"__entity" => %{"type" => type, "id" => id}}), do: EntityUid.new(type, id)

  def decode(%{"__extn" => %{"fn" => name, "arg" => arg}})
      when is_map_key(@extensions, name) and is_binary(arg) do
    struct(@extensions[name], value: arg)
  end

  def decode(%{"__extn" => _} = raw), do: raw
  def decode(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, decode(v)} end)
  def decode(list) when is_list(list), do: Enum.map(list, &decode/1)
  def decode(value), do: value
end
