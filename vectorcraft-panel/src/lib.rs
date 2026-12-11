//! Overcraft plug-in for VectorCraft (WebAssembly, plug-in API level 2).
//!
//! A panel plug-in: Window › Plug-ins › Overcraft shows a panel with one
//! button per Overcraft action. (A panel can't declare menu commands: those
//! stay in the filter plug-in, app.overcraft.vectorcraft.)
//!
//! Nothing here changes the document. A click hands the action
//! to the Overcraft panel in EffectCraft (1.1.0: no Overcraft app in between),
//! which runs it:
//!   * cache entry `selection`: the selected paths as VectorCraft gives them
//!     (geometry, fills, strokes), used when VectorCraft runs without its
//!     control port;
//!   * setting `push`: a counter the EffectCraft panel watches
//!     (Plug-ins/storage/<id>/settings.json);
//!   * setting `last`: "<counter>:<action>[:<center 0|1>]", so the EffectCraft
//!     panel knows which action to run;
//!   * setting `center`: the panel's "Centrer" box, kept between sessions.

use serde_json::{json, Value};

const MANIFEST: &str = r#"{
  "api": 2,
  "id": "app.overcraft.vectorcraft.panel",
  "name": "Overcraft",
  "version": "1.1.0",
  "kind": "panel",
  "author": "Overcraft",
  "description": "Overcraft panel: sends the selection and the actions to EffectCraft's Overcraft panel.",
  "permissions": ["ui.panel", "doc.read", "settings", "cache"],
  "params": {}
}"#;

/// The panel's buttons: (action id the EffectCraft panel runs, label), most used first.
/// The main transfer, its variants, then the swatches.
const VC_TO_EC: &[&[(&str, &str)]] = &[
    &[("push", "Transfer"), ("update", "Update")],
    &[("combine", "One layer"), ("split", "Layer per shape"), ("rasterize", "Rasterize")],
    &[("swatches", "Swatches")],
];
/// Run by the Blender add-on (overcraft_blender), which watches the same settings. How the
/// shapes are grouped is a setting of the add-on.
const VC_TO_BLENDER: &[&[(&str, &str)]] = &[&[("blender.push", "To Blender"), ("blender.update", "Update")]];
const EC_TO_VC: &[&[(&str, &str)]] = &[&[("pushvc", "Get layers"), ("newdoc", "New doc")]];

fn label_of(action: &str) -> &'static str {
    for rows in [VC_TO_EC, VC_TO_BLENDER, EC_TO_VC] {
        for row in rows {
            for (id, label) in row.iter() {
                if *id == action {
                    return label;
                }
            }
        }
    }
    "Overcraft"
}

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

/// The selection for EffectCraft (its fallback without the control port), then
/// the counter and the action it watches. Returns the counter.
fn hand_over(action: &str, objects: &[Value], context: Value, center: bool) -> u64 {
    let payload = serde_json::to_vec(&json!({"objects": objects, "context": context})).unwrap_or_default();
    if cache_write("selection", &payload) != 0 {
        cache_write("selection", b"{\"objects\":[],\"tooLarge\":true}");
    }
    let next = setting("push").and_then(|s| s.parse::<u64>().ok()).unwrap_or(0) + 1;
    set_setting("push", &next.to_string());
    set_setting("last", &format!("{next}:{action}:{}", if center { 1 } else { 0 }));
    next
}

fn buttons(rows: &[&[(&str, &str)]]) -> Vec<Value> {
    rows.iter()
        .map(|row| {
            let items: Vec<Value> = row.iter().map(|(id, label)| json!({"type": "button", "id": id, "label": label})).collect();
            json!({"type": "row", "items": items})
        })
        .collect()
}

fn panel(center: bool, status: &str) -> Value {
    let mut items = vec![json!({"type": "heading", "text": "To EffectCraft"})];
    items.extend(buttons(VC_TO_EC));
    items.push(json!({"type": "bool", "id": "center", "label": "Center in composition", "value": center}));
    items.push(json!({"type": "separator"}));
    items.push(json!({"type": "heading", "text": "To Blender"}));
    items.extend(buttons(VC_TO_BLENDER));
    items.push(json!({"type": "separator"}));
    items.push(json!({"type": "heading", "text": "From EffectCraft"}));
    items.extend(buttons(EC_TO_VC));
    items.push(json!({"type": "separator"}));
    items.push(json!({"type": "text", "text": status}));
    json!({"panel": {"items": items}})
}

fn panel_event(doc: &Value) -> Value {
    let event = &doc["event"];
    let saved = setting("center").map(|s| s != "0").unwrap_or(true);
    let center = doc["values"]["center"].as_bool().unwrap_or(saved);
    let mut status = String::from("Select, then click. EffectCraft (Overcraft panel) or Blender runs the action.");
    match event["type"].as_str().unwrap_or("") {
        "change" if event["target"].as_str() == Some("center") => {
            let c = event["value"].as_bool().unwrap_or(center);
            set_setting("center", if c { "1" } else { "0" });
            return panel(c, &status);
        }
        "click" => {
            if let Some(action) = event["target"].as_str() {
                let objects = doc["objects"].as_array().cloned().unwrap_or_default();
                let context = json!({"artboard": doc["artboard"].clone(), "mode": "panel"});
                set_setting("center", if center { "1" } else { "0" });
                let n = hand_over(action, &objects, context, center);
                let to = if action.starts_with("blender.") { "Blender" } else { "EffectCraft" };
                status = format!("“{}” sent to {to} (no. {n}).", label_of(action));
            }
        }
        _ => {}
    }
    panel(center, &status)
}

#[no_mangle]
pub extern "C" fn vc_run(input: *const u8, input_len: i32, params: *const u8, params_len: i32) -> i64 {
    let input = unsafe { std::slice::from_raw_parts(input, input_len as usize) };
    let params = unsafe { std::slice::from_raw_parts(params, params_len as usize) };
    let doc: Value = serde_json::from_slice(input).unwrap_or(json!({"objects": []}));
    let params: Value = serde_json::from_slice(params).unwrap_or(json!({}));

    let _ = params;
    pack(serde_json::to_vec(&panel_event(&doc)).unwrap_or_default())
}
