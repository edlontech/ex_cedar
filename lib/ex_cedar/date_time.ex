defmodule ExCedar.DateTime do
  @moduledoc """
  Cedar `datetime` value for entity attributes and request context.

      ExCedar.DateTime.new("2026-01-01T00:00:00Z")
  """

  defstruct [:value]

  @type t :: %__MODULE__{value: String.t()}

  @doc "Wraps a datetime string. Cedar validates it when parsing the entity or context."
  @spec new(String.t()) :: t()
  def new(value) when is_binary(value), do: %__MODULE__{value: value}
end
