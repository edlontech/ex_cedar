use cedar_policy::{
    eval_expression, Authorizer, Context, Decision, Entities, EntityId, EntityUid, EvalResult,
    Expression, Policy, PolicyId, PolicySet, Request, Schema, SlotId,
    ValidationMode as CedarValidationMode, Validator,
};
use rustler::{Encoder, Env, Resource, ResourceArc, Term};
use std::borrow::Cow;
use std::collections::HashMap;

mod atoms {
    rustler::atoms! { extension, parse, request, evaluation }
}

const CEDAR_VERSION: &str = env!("CEDAR_POLICY_VERSION");

pub struct PolicySetResource(pub PolicySet);

#[rustler::resource_impl]
impl Resource for PolicySetResource {}

pub struct EntitiesResource {
    store: Entities,
    schema: Option<ResourceArc<SchemaResource>>,
}

#[rustler::resource_impl]
impl Resource for EntitiesResource {}

pub struct SchemaResource(pub Schema);

#[rustler::resource_impl]
impl Resource for SchemaResource {}

#[derive(rustler::NifUnitEnum)]
enum AuthzDecision {
    Allow,
    Deny,
}

#[derive(rustler::NifUnitEnum)]
enum ValidateMode {
    Strict,
}

#[derive(rustler::NifMap)]
struct Finding {
    policy_id: String,
    message: String,
}

#[derive(rustler::NifMap)]
struct ValidateResult {
    errors: Vec<Finding>,
    warnings: Vec<Finding>,
}

#[derive(rustler::NifMap)]
struct AuthzResult {
    decision: AuthzDecision,
    determining_policies: Vec<String>,
    errors: Vec<String>,
}

/// An `%ExCedar.EntityUid{}` struct. Unlike Cedar-syntax strings, it needs no
/// escaping of the entity ID.
#[derive(rustler::NifStruct)]
#[module = "ExCedar.EntityUid"]
struct Uid {
    r#type: String,
    id: String,
}

impl From<&EntityUid> for Uid {
    fn from(uid: &EntityUid) -> Self {
        Uid {
            r#type: uid.type_name().to_string(),
            id: uid.id().unescaped().to_string(),
        }
    }
}

impl TryFrom<Uid> for EntityUid {
    type Error = rustler::Error;

    fn try_from(uid: Uid) -> Result<Self, Self::Error> {
        let type_name = uid.r#type.parse().map_err(|_| rustler::Error::BadArg)?;
        Ok(EntityUid::from_type_name_and_id(
            type_name,
            EntityId::new(uid.id),
        ))
    }
}

/// Encodes a Cedar value as an Elixir term: sets as lists, records as maps,
/// extension values as `{:extension, cedar_text}`.
struct Value(EvalResult);

impl Encoder for Value {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        encode_value(env, &self.0)
    }
}

fn encode_value<'a>(env: Env<'a>, value: &EvalResult) -> Term<'a> {
    match value {
        EvalResult::Bool(b) => b.encode(env),
        EvalResult::Long(i) => i.encode(env),
        EvalResult::String(s) => s.encode(env),
        EvalResult::EntityUid(uid) => Uid::from(uid).encode(env),
        EvalResult::Set(set) => set
            .iter()
            .map(|v| encode_value(env, v))
            .collect::<Vec<_>>()
            .encode(env),
        EvalResult::Record(record) => {
            let (keys, values): (Vec<_>, Vec<_>) = record
                .iter()
                .map(|(k, v)| (k.encode(env), encode_value(env, v)))
                .unzip();
            // Record keys are unique, so building the map cannot fail.
            Term::map_from_arrays(env, &keys, &values).unwrap_or_else(|_| Term::map_new(env))
        }
        EvalResult::ExtensionValue(text) => (atoms::extension(), text).encode(env),
    }
}

#[rustler::nif]
fn cedar_version() -> &'static str {
    CEDAR_VERSION
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_from_str(
    text: String,
    depth_limit: usize,
) -> Result<ResourceArc<PolicySetResource>, Vec<String>> {
    match PolicySet::from_str_with_depth_limit(&text, depth_limit) {
        Ok(ps) => Ok(ResourceArc::new(PolicySetResource(ps))),
        Err(e) => Err(e.iter().map(|err| err.to_string()).collect()),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn entities_from_json(
    json: String,
    schema: Option<ResourceArc<SchemaResource>>,
) -> Result<ResourceArc<EntitiesResource>, String> {
    Entities::from_json_str(&json, schema.as_ref().map(|s| &s.0))
        .map(|store| ResourceArc::new(EntitiesResource { store, schema }))
        .map_err(|e| e.to_string())
}

fn build_request(
    entities: &EntitiesResource,
    schema: &Option<ResourceArc<SchemaResource>>,
    principal: &str,
    action: &str,
    resource: &str,
    context_json: &str,
) -> Result<Request, String> {
    let parse = |uid: &str| {
        uid.parse::<EntityUid>()
            .map_err(|e: cedar_policy::ParseErrors| e.to_string())
    };
    let (principal, action, resource) = (parse(principal)?, parse(action)?, parse(resource)?);
    let request_schema = schema.as_ref().or(entities.schema.as_ref()).map(|s| &s.0);
    let context = Context::from_json_str(context_json, request_schema.map(|s| (s, &action)))
        .map_err(|e| e.to_string())?;
    Request::new(principal, action, resource, context, request_schema).map_err(|e| e.to_string())
}

/// A schema first supplied here validates the store and loads the action hierarchy.
fn authorization_store<'a>(
    entities: &'a EntitiesResource,
    schema: &Option<ResourceArc<SchemaResource>>,
) -> Result<Cow<'a, Entities>, String> {
    let store = match (entities.schema.as_deref(), schema.as_deref()) {
        (None, Some(s)) => Cow::Owned(
            Entities::from_entities(entities.store.iter().cloned(), Some(&s.0))
                .map_err(|e| e.to_string())?,
        ),
        (Some(bound), Some(s)) if !std::ptr::eq(bound, s) => {
            return Err("entity store was loaded with a different schema handle".into());
        }
        _ => Cow::Borrowed(&entities.store),
    };
    Ok(store)
}

#[rustler::nif(schedule = "DirtyCpu")]
fn authorize(
    policy_set: ResourceArc<PolicySetResource>,
    entities: ResourceArc<EntitiesResource>,
    principal: String,
    action: String,
    resource: String,
    context_json: String,
    schema: Option<ResourceArc<SchemaResource>>,
) -> Result<AuthzResult, String> {
    let request = build_request(
        &entities,
        &schema,
        &principal,
        &action,
        &resource,
        &context_json,
    )?;
    let store = authorization_store(&entities, &schema)?;
    Ok(authz_result(Authorizer::new().is_authorized(
        &request,
        &policy_set.0,
        &store,
    )))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn authorize_many(
    policy_set: ResourceArc<PolicySetResource>,
    entities: ResourceArc<EntitiesResource>,
    requests: rustler::types::ListIterator<'_>,
    schema: Option<ResourceArc<SchemaResource>>,
) -> Vec<Result<AuthzResult, String>> {
    let authorizer = Authorizer::new();
    let store = authorization_store(&entities, &schema);
    requests
        .map(|item| {
            // Decode separately so invalid UTF-8 cannot fail the entire NIF call.
            let (principal, action, resource, context) = item
                .decode::<Result<(&str, &str, &str, &str), String>>()
                .map_err(|_| "invalid request encoding")??;
            let request = build_request(&entities, &schema, principal, action, resource, context)?;
            let store = store.as_deref().map_err(Clone::clone)?;
            Ok(authz_result(authorizer.is_authorized(
                &request,
                &policy_set.0,
                store,
            )))
        })
        .collect()
}

fn authz_result(response: cedar_policy::Response) -> AuthzResult {
    AuthzResult {
        decision: match response.decision() {
            Decision::Allow => AuthzDecision::Allow,
            Decision::Deny => AuthzDecision::Deny,
        },
        determining_policies: response
            .diagnostics()
            .reason()
            .map(|id| id.to_string())
            .collect(),
        errors: response
            .diagnostics()
            .errors()
            .map(|e| e.to_string())
            .collect(),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
#[allow(clippy::too_many_arguments)]
fn evaluate_expression(
    expression: String,
    depth_limit: usize,
    entities: ResourceArc<EntitiesResource>,
    principal: String,
    action: String,
    resource: String,
    context_json: String,
    schema: Option<ResourceArc<SchemaResource>>,
) -> Result<Value, (rustler::Atom, String)> {
    let expression = Expression::parse_with_depth_limit(&expression, depth_limit)
        .map_err(|e| (atoms::parse(), e.to_string()))?;
    let request = build_request(
        &entities,
        &schema,
        &principal,
        &action,
        &resource,
        &context_json,
    )
    .map_err(|e| (atoms::request(), e))?;
    let store = authorization_store(&entities, &schema).map_err(|e| (atoms::request(), e))?;
    eval_expression(&request, &store, &expression)
        .map(Value)
        .map_err(|e| (atoms::evaluation(), e.to_string()))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn entities_add(
    entities: ResourceArc<EntitiesResource>,
    json: String,
) -> Result<ResourceArc<EntitiesResource>, String> {
    let schema = entities.schema.clone();
    entities
        .store
        .clone()
        .add_entities_from_json_str(&json, schema.as_ref().map(|s| &s.0))
        .map(|store| ResourceArc::new(EntitiesResource { store, schema }))
        .map_err(|e| e.to_string())
}

#[rustler::nif]
fn entities_get(
    entities: ResourceArc<EntitiesResource>,
    uid: Uid,
) -> rustler::NifResult<Option<String>> {
    let uid = EntityUid::try_from(uid)?;
    entities
        .store
        .get(&uid)
        .map(|entity| {
            let json = entity.to_json_string();
            json.map_err(|e| rustler::Error::RaiseTerm(Box::new(e.to_string())))
        })
        .transpose()
}

#[rustler::nif]
fn entities_ancestors(
    entities: ResourceArc<EntitiesResource>,
    uid: Uid,
) -> rustler::NifResult<Option<Vec<Uid>>> {
    let uid = EntityUid::try_from(uid)?;
    Ok(entities
        .store
        .ancestors(&uid)
        .map(|ancestors| ancestors.map(Uid::from).collect()))
}

#[rustler::nif]
fn entities_is_ancestor(
    entities: ResourceArc<EntitiesResource>,
    ancestor: Uid,
    descendant: Uid,
) -> rustler::NifResult<bool> {
    Ok(entities
        .store
        .is_ancestor_of(&ancestor.try_into()?, &descendant.try_into()?))
}

#[rustler::nif]
fn schema_actions(schema: ResourceArc<SchemaResource>) -> Vec<Uid> {
    schema.0.actions().map(Uid::from).collect()
}

#[rustler::nif]
fn schema_action_groups(schema: ResourceArc<SchemaResource>) -> Vec<Uid> {
    schema.0.action_groups().map(Uid::from).collect()
}

#[rustler::nif]
fn schema_entity_types(schema: ResourceArc<SchemaResource>) -> Vec<String> {
    schema.0.entity_types().map(|t| t.to_string()).collect()
}

#[rustler::nif(schedule = "DirtyCpu")]
fn schema_action_entities(
    schema: ResourceArc<SchemaResource>,
) -> Result<ResourceArc<EntitiesResource>, String> {
    let store = schema.0.action_entities().map_err(|e| e.to_string())?;
    Ok(ResourceArc::new(EntitiesResource {
        store,
        schema: Some(schema),
    }))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn schema_from_str(text: String) -> Result<(ResourceArc<SchemaResource>, Vec<String>), String> {
    let (schema, warnings) = Schema::from_cedarschema_str(&text).map_err(|e| e.to_string())?;
    Ok((
        ResourceArc::new(SchemaResource(schema)),
        warnings.map(|w| w.to_string()).collect(),
    ))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn schema_from_json(json: String) -> Result<ResourceArc<SchemaResource>, String> {
    Schema::from_json_str(&json)
        .map(|schema| ResourceArc::new(SchemaResource(schema)))
        .map_err(|e| e.to_string())
}

#[rustler::nif(schedule = "DirtyCpu")]
fn validate(
    policy_set: ResourceArc<PolicySetResource>,
    schema: ResourceArc<SchemaResource>,
    mode: ValidateMode,
) -> ValidateResult {
    let cedar_mode = match mode {
        ValidateMode::Strict => CedarValidationMode::Strict,
    };
    let result = Validator::new(schema.0.clone()).validate(&policy_set.0, cedar_mode);
    ValidateResult {
        errors: result
            .validation_errors()
            .map(|e| Finding {
                policy_id: e.policy_id().to_string(),
                message: e.to_string(),
            })
            .collect(),
        warnings: result
            .validation_warnings()
            .map(|w| Finding {
                policy_id: w.policy_id().to_string(),
                message: w.to_string(),
            })
            .collect(),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_link_template(
    policy_set: ResourceArc<PolicySetResource>,
    template_id: String,
    new_id: String,
    principal: Option<String>,
    resource: Option<String>,
) -> Result<ResourceArc<PolicySetResource>, String> {
    let mut cloned = policy_set.0.clone();

    let mut vals: HashMap<SlotId, EntityUid> = HashMap::new();
    if let Some(p) = principal {
        let uid: EntityUid = p
            .parse()
            .map_err(|e: cedar_policy::ParseErrors| e.to_string())?;
        vals.insert(SlotId::principal(), uid);
    }
    if let Some(r) = resource {
        let uid: EntityUid = r
            .parse()
            .map_err(|e: cedar_policy::ParseErrors| e.to_string())?;
        vals.insert(SlotId::resource(), uid);
    }

    cloned
        .link(PolicyId::new(template_id), PolicyId::new(new_id), vals)
        .map_err(|e| e.to_string())?;

    Ok(ResourceArc::new(PolicySetResource(cloned)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_from_json(
    json: String,
    depth_limit: usize,
) -> Result<ResourceArc<PolicySetResource>, String> {
    PolicySet::from_json_str_with_depth_limit(&json, depth_limit)
        .map(|ps| ResourceArc::new(PolicySetResource(ps)))
        .map_err(|e| e.to_string())
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_to_json(policy_set: ResourceArc<PolicySetResource>) -> Result<String, String> {
    policy_set
        .0
        .clone()
        .to_json()
        .map(|json| json.to_string())
        .map_err(|e| e.to_string())
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_add(
    policy_set: ResourceArc<PolicySetResource>,
    id: String,
    text: String,
    depth_limit: usize,
) -> Result<ResourceArc<PolicySetResource>, String> {
    let policy = Policy::parse_with_depth_limit(Some(PolicyId::new(id)), text, depth_limit)
        .map_err(|e| e.to_string())?;
    let mut cloned = policy_set.0.clone();
    cloned.add(policy).map_err(|e| e.to_string())?;
    Ok(ResourceArc::new(PolicySetResource(cloned)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_remove(
    policy_set: ResourceArc<PolicySetResource>,
    id: String,
) -> Result<ResourceArc<PolicySetResource>, String> {
    let mut cloned = policy_set.0.clone();
    cloned
        .remove_static(PolicyId::new(id))
        .map_err(|e| e.to_string())?;
    Ok(ResourceArc::new(PolicySetResource(cloned)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn policy_set_unlink(
    policy_set: ResourceArc<PolicySetResource>,
    id: String,
) -> Result<ResourceArc<PolicySetResource>, String> {
    let mut cloned = policy_set.0.clone();
    cloned
        .unlink(PolicyId::new(id))
        .map_err(|e| e.to_string())?;
    Ok(ResourceArc::new(PolicySetResource(cloned)))
}

#[rustler::nif]
fn policy_set_annotations(
    policy_set: ResourceArc<PolicySetResource>,
    id: String,
) -> Option<HashMap<String, String>> {
    let id = PolicyId::new(id);
    let owned = |(k, v): (&str, &str)| (k.to_string(), v.to_string());
    match policy_set.0.policy(&id) {
        Some(policy) => Some(policy.annotations().map(owned).collect()),
        None => Some(
            policy_set
                .0
                .template(&id)?
                .annotations()
                .map(owned)
                .collect(),
        ),
    }
}

#[rustler::nif]
fn policy_set_linked_policies(
    policy_set: ResourceArc<PolicySetResource>,
    template_id: String,
) -> Result<Vec<String>, String> {
    policy_set
        .0
        .get_linked_policies(PolicyId::new(template_id))
        .map(|ids| ids.map(|id| id.to_string()).collect())
        .map_err(|e| e.to_string())
}

#[rustler::nif]
fn policy_set_policy_ids(policy_set: ResourceArc<PolicySetResource>) -> Vec<String> {
    policy_set
        .0
        .policies()
        .map(|p| p.id().to_string())
        .collect()
}

#[rustler::nif]
fn policy_set_template_ids(policy_set: ResourceArc<PolicySetResource>) -> Vec<String> {
    policy_set
        .0
        .templates()
        .map(|t| t.id().to_string())
        .collect()
}

rustler::init!("Elixir.ExCedar.Native");
