defmodule ExCedar.Duration do
  @moduledoc """
  Cedar `duration` value for entity attributes and request context.

      ExCedar.Duration.new("1h")
  """

  defstruct [:value]

  @type t :: %__MODULE__{value: String.t()}

  @doc "Wraps a duration string. Cedar validates it when parsing the entity or context."
  @spec new(String.t()) :: t()
  def new(value) when is_binary(value), do: %__MODULE__{value: value}
end
