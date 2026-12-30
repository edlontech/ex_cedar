defmodule ExCedar.Native do
  @moduledoc false

  version = Mix.Project.config()[:version]

  use RustlerPrecompiled,
    otp_app: :ex_cedar,
    crate: "ex_cedar_native",
    base_url: "https://github.com/edlontech/ex_cedar/releases/download/ex_cedar-v#{version}",
    force_build: System.get_env("EX_CEDAR_BUILD") in ["1", "true"],
    version: version,
    targets: ~w(
      x86_64-unknown-linux-gnu
      aarch64-unknown-linux-gnu
      x86_64-unknown-linux-musl
      aarch64-unknown-linux-musl
      aarch64-apple-darwin
      x86_64-pc-windows-msvc
    ),
    nif_versions: ["2.15"]

  def cedar_version, do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_from_str(_text, _depth_limit), do: :erlang.nif_error(:nif_not_loaded)
  def entities_from_json(_json, _schema), do: :erlang.nif_error(:nif_not_loaded)
  def entities_add(_ents, _json), do: :erlang.nif_error(:nif_not_loaded)
  def entities_get(_ents, _uid), do: :erlang.nif_error(:nif_not_loaded)
  def entities_ancestors(_ents, _uid), do: :erlang.nif_error(:nif_not_loaded)

  def entities_is_ancestor(_ents, _ancestor, _descendant),
    do: :erlang.nif_error(:nif_not_loaded)

  def evaluate_expression(_expr, _depth_limit, _ents, _p, _a, _r, _ctx, _schema),
    do: :erlang.nif_error(:nif_not_loaded)

  def schema_actions(_schema), do: :erlang.nif_error(:nif_not_loaded)
  def schema_action_groups(_schema), do: :erlang.nif_error(:nif_not_loaded)
  def schema_entity_types(_schema), do: :erlang.nif_error(:nif_not_loaded)
  def schema_action_entities(_schema), do: :erlang.nif_error(:nif_not_loaded)
  def authorize(_ps, _ents, _p, _a, _r, _ctx, _schema), do: :erlang.nif_error(:nif_not_loaded)
  def authorize_many(_ps, _ents, _requests, _schema), do: :erlang.nif_error(:nif_not_loaded)
  def schema_from_str(_text), do: :erlang.nif_error(:nif_not_loaded)
  def schema_from_json(_json), do: :erlang.nif_error(:nif_not_loaded)
  def validate(_ps, _schema, _mode), do: :erlang.nif_error(:nif_not_loaded)

  def policy_set_link_template(_ps, _tmpl_id, _new_id, _principal, _resource),
    do: :erlang.nif_error(:nif_not_loaded)

  def policy_set_from_json(_json, _depth_limit), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_to_json(_ps), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_add(_ps, _id, _text, _depth_limit), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_remove(_ps, _id), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_unlink(_ps, _id), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_annotations(_ps, _id), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_linked_policies(_ps, _template_id), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_policy_ids(_ps), do: :erlang.nif_error(:nif_not_loaded)
  def policy_set_template_ids(_ps), do: :erlang.nif_error(:nif_not_loaded)
end
