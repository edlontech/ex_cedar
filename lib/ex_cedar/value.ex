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
end
