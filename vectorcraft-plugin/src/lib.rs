//! Overcraft plug-in for VectorCraft (WebAssembly, plug-in API level 2).
//!
//! Adds Object › Plug-ins › Overcraft › "Envoyer vers EffectCraft".
//! The command does not change the document. It hands the selection to the
//! Overcraft panel in EffectCraft (1.1.0: no Overcraft app in between), which
//! sends it into the active composition:
//!   * cache entry `selection`: the selected paths as VectorCraft gives them
//!     to a filter (geometry, fills, strokes), used when VectorCraft runs
//!     without its control port;
//!   * setting `push`: a counter the EffectCraft panel watches
//!     (Plug-ins/storage/<id>/settings.json);
//!   * setting `last`: "<counter>:<command>" (push or separate), so the
//!     panel knows which command ran.

use serde_json::{json, Value};

const MANIFEST: &str = r#"{
  "api": 2,
  "id": "app.overcraft.vectorcraft",
  "name": "Overcraft",
  "version": "1.1.0",
  "kind": "filter",
  "author": "Overcraft",
  "description": "Sends the selection to EffectCraft (shape layers), through EffectCraft's Overcraft panel.",
  "permissions": ["doc.read", "doc.write", "settings", "cache"],
  "params": {},
  "commands": [
    {"id": "push", "label": "Send to EffectCraft"},
    {"id": "separate", "label": "Send as separate layers"}
  ]
}"#;

#[link(wasm_import_module = "env")]
extern "C" {
    fn vc_settings_get(key: *const u8, key_len: i32, out: *mut u8, out_cap: i32) -> i32;
    fn vc_settings_set(key: *const u8, key_len: i32, value: *const u8, value_len: i32) -> i32;
    fn vc_cache_write(key: *const u8, key_len: i32, value: *const u8, value_len: i32) -> i32;
}

fn pack(bytes: Vec<u8>) -> i64 {
    let len = bytes.len() as i64;
    let ptr = Box::leak(bytes.into_boxed_slice()).as_ptr() as i64;
    (len << 32) | ptr
}

fn setting(key: &str) -> Option<String> {
    let mut buf = vec![0u8; 256];
    let n = unsafe { vc_settings_get(key.as_ptr(), key.len() as i32, buf.as_mut_ptr(), buf.len() as i32) };
    if n < 0 || n as usize > buf.len() {
        return None;
    }
    buf.truncate(n as usize);
    String::from_utf8(buf).ok()
}

fn set_setting(key: &str, value: &str) -> i32 {
    unsafe { vc_settings_set(key.as_ptr(), key.len() as i32, value.as_ptr(), value.len() as i32) }
}

fn cache_write(key: &str, value: &[u8]) -> i32 {
    unsafe { vc_cache_write(key.as_ptr(), key.len() as i32, value.as_ptr(), value.len() as i32) }
}

#[no_mangle]
pub extern "C" fn vc_abi_version() -> i32 {
    1
}

#[no_mangle]
pub extern "C" fn vc_manifest() -> i64 {
    (MANIFEST.len() as i64) << 32 | MANIFEST.as_ptr() as i64
}

#[no_mangle]
pub extern "C" fn vc_alloc(size: i32) -> i32 {
    let buf = vec![0u8; size.max(0) as usize];
    Box::leak(buf.into_boxed_slice()).as_mut_ptr() as i32
}

#[no_mangle]
pub extern "C" fn vc_run(input: *const u8, input_len: i32, params: *const u8, params_len: i32) -> i64 {
    let input = unsafe { std::slice::from_raw_parts(input, input_len as usize) };
    let params = unsafe { std::slice::from_raw_parts(params, params_len as usize) };
    let doc: Value = serde_json::from_slice(input).unwrap_or(json!({"objects": []}));
    let params: Value = serde_json::from_slice(params).unwrap_or(json!({}));
    let objects = doc["objects"].as_array().cloned().unwrap_or_default();
    let command = params["_context"]["command"].as_str().unwrap_or("push").to_string();

    // Every input object goes back by id alone: the document stays as it is
    // (an input object left out of the output would be deleted).
    let keep: Vec<Value> = objects.iter().map(|o| json!({"id": o["id"]})).collect();

    if command == "panel" {
        let next = setting("push").and_then(|s| s.parse::<u64>().ok()).unwrap_or(0) + 1;
        set_setting("push", &next.to_string());
        set_setting("last", &format!("{next}:panel"));
        return pack(serde_json::to_vec(&json!({"objects": keep})).unwrap_or_default());
    }

    let payload = json!({
        "objects": objects,
        "context": params.get("_context").cloned().unwrap_or(Value::Null),
    });
    let payload = serde_json::to_vec(&payload).unwrap_or_default();
    if cache_write("selection", &payload) != 0 {
        // Too large for the cache: the Overcraft app still exports through
        // the control port when VectorCraft has it.
        cache_write("selection", b"{\"objects\":[],\"tooLarge\":true}");
    }

    let next = setting("push").and_then(|s| s.parse::<u64>().ok()).unwrap_or(0) + 1;
    set_setting("push", &next.to_string());
    set_setting("last", &format!("{next}:{command}"));

    pack(serde_json::to_vec(&json!({"objects": keep})).unwrap_or_default())
}
