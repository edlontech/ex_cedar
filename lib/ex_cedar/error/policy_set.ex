defmodule ExCedar.Error.PolicySet do
  @moduledoc false

  use Splode.Error, fields: [:message], class: :invalid

  def message(%{message: msg}) when is_binary(msg), do: msg
  def message(_), do: "policy set error"
end
