defmodule ExCedar.PolicySet do
  @moduledoc """
  Compiled Cedar policy set handle.

  `compile/1` parses Cedar policy DSL text and returns an opaque reference
  backed by a `ResourceArc<PolicySet>`. The handle is immutable, thread-safe,
  and can be shared across processes or stored in ETS. It does **not** survive
  a node restart; recompile from source on boot (e.g. in a supervised start
  task or `Application.start/2`).

  Use `link_template/4` to instantiate a template policy and get a new handle
  with the linked policy included. `add/4`, `remove/2` and `unlink/2` follow the
  same rule: they return a new handle and leave the original usable.
  """

  alias ExCedar.{EntityUid, Error, Native}

  @max_depth 32

  @doc """
  Parses Cedar policy text and returns a compiled handle.

  `:depth_limit` bounds Cedar expression depth (1 to #{@max_depth}, default
  #{@max_depth}). Exceeding it returns a parse error.

      iex> {:ok, ps} = ExCedar.PolicySet.compile("permit(principal, action, resource);")
      iex> is_reference(ps)
      true

  Returns `{:error, %ExCedar.Error.Invalid{}}` if the policy text has syntax
  errors. The error's `errors` list contains `%ExCedar.Error.Parse{}` structs
  with Cedar's parse messages.
  """
  def compile(text, opts \\ []) when is_binary(text) do
    depth = depth_limit(opts)

    :telemetry.span([:ex_cedar, :compile], %{}, fn ->
      result =
        with {:error, messages} <- Native.policy_set_from_str(text, depth) do
          entries = Enum.map(messages, &%{message: &1, span: nil})
          {:error, Error.to_class([%Error.Parse{errors: entries}])}
        end

      {result, %{}}
    end)
  end

  @doc "Like `compile/1` but raises an `ExCedar.Error` exception on failure."
  def compile!(text, opts \\ []) do
    Error.unwrap!(compile(text, opts))
  end

  @doc """
  Reads policy text from `path` and compiles it. Returns the same tuple
  shapes as `compile/1`, or `{:error, reason}` if the file cannot be read.
  """
  def from_file(path, opts \\ []) do
    with {:ok, text} <- File.read(path), do: compile(text, opts)
  end

  @doc """
  Loads a policy set from Cedar's JSON policy set format (binary string or map).

  Accepts `:depth_limit` as in `compile/2`. Returns
  `{:error, %ExCedar.Error.Invalid{}}` if Cedar rejects the document.
  """
  def from_json(json, opts \\ [])
  def from_json(term, opts) when is_map(term), do: from_json(JSON.encode!(term), opts)

  def from_json(json, opts) when is_binary(json) do
    wrap(Native.policy_set_from_json(json, depth_limit(opts)))
  end

  @doc """
  Exports the policy set as a decoded Cedar JSON policy set map, with
  `"staticPolicies"`, `"templates"` and `"templateLinks"` keys. The result
  loads back with `from_json/2`.
  """
  def to_json(policy_set) do
    with {:ok, json} <- wrap(Native.policy_set_to_json(policy_set)), do: JSON.decode(json)
  end

  @doc """
  Parses one static policy from `text`, gives it `id`, and returns a **new**
  handle that includes it. Accepts `:depth_limit` as in `compile/2`.

  The ID is required because Cedar names every policy parsed on its own
  `"policy0"`. Returns `{:error, %ExCedar.Error.Invalid{}}` if the text does not
  parse, is a template, or the ID is already taken.

      iex> {:ok, ps} = ExCedar.PolicySet.compile("permit(principal, action, resource);")
      iex> {:ok, ps2} = ExCedar.PolicySet.add(ps, "deny_all", "forbid(principal, action, resource);")
      iex> Enum.sort(ExCedar.PolicySet.policy_ids(ps2))
      ["deny_all", "policy0"]
  """
  def add(policy_set, id, text, opts \\ []) when is_binary(id) and is_binary(text) do
    wrap(Native.policy_set_add(policy_set, id, text, depth_limit(opts)))
  end

  @doc """
  Returns a **new** handle without static policy `id`. Use `unlink/2` for
  template-linked policies.
  """
  def remove(policy_set, id) when is_binary(id) do
    wrap(Native.policy_set_remove(policy_set, id))
  end

  @doc """
  Returns a **new** handle without template-linked policy `id`. The template
  stays in the set.
  """
  def unlink(policy_set, id) when is_binary(id) do
    with {:error, msg} <- Native.policy_set_unlink(policy_set, id) do
      {:error, Error.to_class([%Error.TemplateLink{message: msg}])}
    end
  end

  @doc """
  Instantiates template `template_id` with the given principal/resource UIDs
  and returns a **new** `PolicySet` handle that includes the linked policy.

  The original handle is unchanged. `env` is a map with optional `:principal`
  and `:resource` keys, each an `ExCedar.EntityUid`.

  Cedar auto-assigns IDs like `"policy0"` when parsing policy text without an
  explicit `@id()` annotation.

      iex> {:ok, ps} = ExCedar.PolicySet.compile("permit(principal == ?principal, action, resource);")
      iex> principal = ExCedar.EntityUid.new("User", "alice")
      iex> {:ok, ps2} = ExCedar.PolicySet.link_template(ps, "policy0", "alice_policy", %{principal: principal})
      iex> is_reference(ps2)
      true

  Returns `{:error, %ExCedar.Error.Invalid{}}` if the template ID does not
  exist or the slot environment is malformed.
  """
  def link_template(policy_set, template_id, new_id, env) do
    principal =
      case Map.get(env, :principal) do
        nil -> nil
        uid -> EntityUid.to_string(uid)
      end

    resource =
      case Map.get(env, :resource) do
        nil -> nil
        uid -> EntityUid.to_string(uid)
      end

    with {:error, msg} <-
           Native.policy_set_link_template(policy_set, template_id, new_id, principal, resource) do
      {:error, Error.to_class([%Error.TemplateLink{message: msg}])}
    end
  end

  @doc "Returns the IDs of static and template-linked policies in the compiled policy set."
  def policy_ids(policy_set) do
    Native.policy_set_policy_ids(policy_set)
  end

  @doc "Returns the list of template IDs in the compiled policy set."
  def template_ids(policy_set) do
    Native.policy_set_template_ids(policy_set)
  end

  @doc """
  Returns the annotations of policy or template `id` as a map, or `nil` if the
  set has no such ID. An annotation without a value, like `@reviewed`, maps to `""`.
  """
  def annotations(policy_set, id) when is_binary(id) do
    Native.policy_set_annotations(policy_set, id)
  end

  @doc """
  Returns `{:ok, ids}` with the policies linked to template `template_id`, or
  `{:error, %ExCedar.Error.Invalid{}}` if the template does not exist.
  """
  def linked_policies(policy_set, template_id) when is_binary(template_id) do
    wrap(Native.policy_set_linked_policies(policy_set, template_id))
  end

  @doc false
  def depth_limit(opts) do
    depth = Keyword.get(opts, :depth_limit, @max_depth)

    unless depth in 1..@max_depth do
      raise ArgumentError, "expected :depth_limit to be an integer from 1 to #{@max_depth}"
    end

    depth
  end

  defp wrap({:ok, _} = ok), do: ok
  defp wrap({:error, msg}), do: {:error, Error.to_class([%Error.PolicySet{message: msg}])}
end
