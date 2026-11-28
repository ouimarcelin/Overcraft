//! Overcraft plug-in for FigCraft (plug-in API 2): Plugins › Overcraft opens a panel of
//! buttons. A press doesn't touch the document: it writes "▶ <label> · #<n> <action>" in the
//! panel's État field, which the Overcraft app reads (plugin.ui) and answers by setting the
//! field to the result (plugin.event on "status").

use serde_json::{json, Value};

const LOGO: &str = include_str!("logo.b64");

const ACTIONS: [(&str, &str); 10] = [
    ("push", "Transférer vers EffectCraft"),
    ("split", "Diviser en calques"),
    ("combine", "Combiner en un seul calque"),
    ("newcomp", "Nouvelle compo depuis le cadre"),
    ("importdoc", "Importer le document"),
    ("rasterize", "Rastériser la sélection"),
    ("guides", "Transférer les repères"),
    ("swatches", "Transférer les styles de couleur"),
    ("update", "Mettre à jour les propriétés"),
    ("setup", "Système"),
];

#[link(wasm_import_module = "figcraft")]
extern "C" {
    fn reply_len() -> i32;
    fn reply_read(ptr: *mut u8, len: i32) -> i32;
    fn ui_show(ptr: *const u8, len: i32) -> i32;
    fn set_output(ptr: *const u8, len: i32);
    fn setting_get(key_ptr: *const u8, key_len: i32) -> i32;
    fn setting_set(key_ptr: *const u8, key_len: i32, value_ptr: *const u8, value_len: i32) -> i32;
}

/// Buttons the Overcraft app hides (its Hosts page): setting "hidden", a JSON list of ids.
fn hidden() -> Vec<String> {
    let key = b"hidden";
    if unsafe { setting_get(key.as_ptr(), key.len() as i32) } != 0 { return vec![]; }
    serde_json::from_slice::<Vec<String>>(&reply()).unwrap_or_default()
}

fn set_hidden(list: &[String]) {
    let key = b"hidden";
    let v = serde_json::to_vec(list).unwrap_or_default();
    unsafe { setting_set(key.as_ptr(), key.len() as i32, v.as_ptr(), v.len() as i32) };
}

static mut COUNT: u64 = 0;

fn reply() -> Vec<u8> {
    let n = unsafe { reply_len() }.max(0) as usize;
    let mut buf = vec![0u8; n];
    unsafe { reply_read(buf.as_mut_ptr(), n as i32) };
    buf
}

fn panel(status: &str) -> Value {
    let mut controls = vec![json!({"type": "image", "data": LOGO.trim(), "label": "Overcraft"})];
    let hide = hidden();
    let visible: Vec<&(&str, &str)> = ACTIONS.iter().filter(|(id, _)| !hide.iter().any(|h| h == id)).collect();
    for (i, (id, label)) in visible.iter().enumerate() {
        if i > 0 && i % 3 == 0 {
            controls.push(json!({"type": "note", "label": " "}));   // new row of buttons
        }
        controls.push(json!({"type": "button", "name": id, "label": label}));
    }
    controls.push(json!({"type": "text", "name": "status", "label": "État", "value": status}));
    json!({"title": "Overcraft", "controls": controls})
}

fn show(status: &str) -> i32 {
    let spec = serde_json::to_vec(&panel(status)).unwrap_or_default();
    unsafe { ui_show(spec.as_ptr(), spec.len() as i32) }
}

#[no_mangle]
pub extern "C" fn figcraft_run(_input_len: i32) -> i32 {
    let input: Value = serde_json::from_slice(&reply()).unwrap_or(json!({}));
    let event = &input["event"];
    let status = match event["control"].as_str() {
        None => "Prêt.".to_string(),
        Some("status") => {
            let v = event["value"].as_str().unwrap_or("");
            // "config:hide=a,b" from the Overcraft app: which buttons to show.
            if let Some(list) = v.strip_prefix("config:hide=") {
                let ids: Vec<String> = list.split(',').filter(|s| !s.is_empty()).map(String::from).collect();
                set_hidden(&ids);
                "Boutons mis à jour.".to_string()
            } else {
                v.to_string()
            }
        }
        Some(control) => match ACTIONS.iter().find(|(id, _)| *id == control) {
            Some((id, label)) => {
                let n = unsafe { COUNT += 1; COUNT };
                format!("▶ {label} · #{n} {id}")
            }
            None => return 0,
        },
    };
    let ok = show(&status);
    let out = b"{}";
    unsafe { set_output(out.as_ptr(), out.len() as i32) };
    ok
}
