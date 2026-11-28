// Shared by the Overcraft pages: the session token (from the address's #t=…) and the calls.
const TOKEN = new URLSearchParams(location.hash.slice(1)).get("t") || sessionStorage.getItem("oc-t") || "";
if (TOKEN) sessionStorage.setItem("oc-t", TOKEN);

async function api(path, body) {
  const r = await fetch(path, {
    method: body ? "POST" : "GET",
    headers: { "X-Overcraft": TOKEN, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (r.status === 403) throw new Error("Session expirée : rouvre Overcraft.");
  const j = await r.json();
  if (!j.ok) throw new Error(j.error);
  return j.result;
}
const state = () => api("/api/state" + (window.IS_PALETTE ? "?palette" : ""));
const doOp = (op, extra) => api("/api/do", Object.assign({ op }, extra || {}));

function el(tag, attrs, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (k === "class") e.className = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (k === "html") e.innerHTML = v;
    else if (v !== false && v != null) e.setAttribute(k, v === true ? "" : v);
  }
  for (const k of kids.flat()) if (k != null) e.append(k.nodeType ? k : document.createTextNode(k));
  return e;
}

const APPS = {
  VectorCraft: { short: "Vc", color: "#ffb347" }, FigCraft: { short: "Fc", color: "#4d9bff" },
  DesignCraft: { short: "Dc", color: "#f24d66" }, PhotoCraft: { short: "Pc", color: "#4db3ff" },
  EffectCraft: { short: "Ec", color: "#7359f2" }, Blender: { short: "Bl", color: "#f28019" },
};
function badge(app, size) {
  const a = APPS[app] || { short: "?", color: "#888" };
  const b = el("div", { class: "badge" }, a.short);
  b.style.color = a.color;
  if (size) { b.style.width = b.style.height = size + "px"; b.style.fontSize = size * 0.38 + "px"; b.style.borderRadius = size / 4 + "px"; }
  return b;
}
