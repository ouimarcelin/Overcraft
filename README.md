# Overcraft 1.1.0

Overcraft 1.1.0 links VectorCraft, FigCraft, DesignCraft, PhotoCraft, Blender and EffectCraft without the Overcraft app.
The EffectCraft panel talks to each app directly and runs every action itself. Version 1.0 (with the Overcraft app) is tagged `v1.0.0`.

One package for macOS, Windows and Linux: `dist/Overcraft-1.1.0.zip`. It holds only files that run inside the apps (WebAssembly, EffectCraft JavaScript), two install scripts and the user guide.

**User guides:** `Guide Overcraft 1.1.0.pdf` (French) and `Overcraft 1.1.0 Guide.pdf` (English), 5 pages each: what it does, install on each system, first settings, the EffectCraft panel and its buttons, where to click in each app, troubleshooting. Sources: `docs/guide/guide.html` and `guide-en.html`; `swift docs/guide/render.swift docs/guide/guide-en.html "docs/guide/Overcraft 1.1.0 Guide.pdf"` rebuilds one on a Mac and checks its layout.

## What is in it

| File | Runs in | Role |
|---|---|---|
| `Overcraft.wasm` (`vectorcraft-plugin/`, Rust) | VectorCraft | Object ▸ Plug-ins ▸ Overcraft: **Send to EffectCraft**, **Send as separate layers**. Writes the selection to its cache and bumps a counter in its `settings.json`. |
| `OvercraftPanel.wasm` (`vectorcraft-panel/`, Rust) | VectorCraft | opened by **Connection** in the EffectCraft panel: a panel with one button per action and the “Center in composition” box. A click writes `<n>:<action>:<center>` to its own `settings.json` (and the selection to its cache). A panel plug-in can't declare menu commands, hence two plug-ins. |
| `figcraft/` (`figcraft-plugin/`, Rust) | FigCraft | Plug-ins ▸ Overcraft: the panel of buttons, with **Send to VectorCraft** (the selection as SVG into VectorCraft's document, at its place in its frame, or centred with “Center in composition”; a new document the frame's size when none is open). The EffectCraft panel imports the plug-in again when the version in `<Overcraft>/FigCraft/` changes. A press writes `▶ <label> · #<n> <action>` in its État field; the EffectCraft panel reads it (`plugin.ui`) and answers there. |
| `Overcraft.dclib` (`designcraft-library/`) | DesignCraft | Library panel ▸ Overcraft: **Place** on a row puts an object labelled `overcraft:<action>`; the EffectCraft panel removes it, gives the selection back and runs the action. The geometry comes from the selection's snippet (`snippet.export`, a zip the panel inflates itself). |
| PhotoCraft action set | PhotoCraft | Actions panel (Button Mode) ▸ Overcraft: each action adds a swatch `overcraft:<action>`; the EffectCraft panel deletes it and runs the action (layers, one layer, image sequence, swatches). The panel builds the set itself. |
| `overcraft_blender/` (`blender-addon/`, Python) | Blender | 3D view ▸ Sidebar (N) ▸ Overcraft: **Send to EffectCraft** exports the 3D objects (.glb, camera, lights, animation or keys) and writes `<Overcraft>/Blender/request.json`; the EffectCraft panel builds the comp (`blender3d.js`). Also import from VectorCraft and update, with the 1.0 settings (curves or mesh, objects, mm per pixel, thickness, bevel). It reads VectorCraft's selection itself on the control port (same token, HMAC challenge) and watches the VectorCraft panel's `settings.json` for the `blender.*` buttons (Vers Blender, Update). The two actions come first; their settings are in the closed sub-panels “Import settings” and “Send settings”. |
| `Overcraft.jsx` (`effectcraft-panel/`) | EffectCraft | Dockable panel and relay: text buttons as in VectorCraft's panel: TO VECTORCRAFT (Send shapes, New doc), FROM VECTORCRAFT (Update: it needs EffectCraft's selected properties), then SYSTEM (with “Center in composition”) and GROUPS, closed. The transfers from VectorCraft are in VectorCraft's own panel on top of the engine. It watches the plug-in's `settings.json` every 300 ms. It talks to VectorCraft's control port (127.0.0.1:7979), or else reads the plug-in's cache. It also watches FigCraft (7981), DesignCraft (7983) and PhotoCraft (7985) on their ports (`apps.js`), and Blender's request file. The first time it sees an app open, it installs that app's part from `<Overcraft>/<App>/`. `build.sh` joins `engine.js`, `blender3d.js`, `apps.js`, and `panel.jsx` into it (`make_panel.py`). |
| `install.sh` | macOS, Linux | Copies the panel, makes the VectorCraft and PhotoCraft control tokens, sets the control ports of VectorCraft, FigCraft, DesignCraft and PhotoCraft (and PhotoCraft's token and automation folder), puts the FigCraft plug-in and DesignCraft library in `<Overcraft>/`, opens VectorCraft with its plug-ins, installs the Blender add-on. |
| `install.ps1` | Windows | The same. |
| `Guide Overcraft 1.1.0.pdf`, `Overcraft 1.1.0 Guide.pdf` (`docs/guide/`) | Any PDF reader | The user guide, in French and in English. |

## Changes since 1.0

- **No launcher.** Overcraft.app is gone: the EffectCraft panel talks to every app on its control port and runs the actions itself. The package is one zip (about 730 KB, with the two PDF guides) for macOS, Windows and Linux, with `install.sh` and `install.ps1`.
- **Every link of 1.0 ported:** VectorCraft ↔ EffectCraft, VectorCraft → Blender, Blender → EffectCraft, the FigCraft plug-in, the DesignCraft library and the PhotoCraft action set. VectorCraft 0.25's authenticated port (HMAC challenge) is supported.
- **FigCraft → VectorCraft:** new **Send to VectorCraft** button in the FigCraft plug-in.
- **Same buttons everywhere,** same names and order, most used first. Removed: New comp, Import document, Guides, and VectorCraft's “Document” category (Swatches moved to “To EffectCraft”).
- **Interfaces reworked:** the EffectCraft panel has text buttons instead of icon tiles and keeps only the actions that need its own selection; the FigCraft panel has a sharp banner and two rows with headings; Blender's settings moved into closed sub-panels; the PhotoCraft set is rebuilt when its actions change.
- **Updates:** the EffectCraft panel imports the FigCraft plug-in again when its version changes.
- **User guide:** a 5-page PDF in French and in English in the package explains install, first settings and every button, app by app.
- **Fixes:** PhotoCraft image sequences had 10× too many frames (the timeline counts frames, not seconds); the connected-apps line was wrong right after the panel opened; uneven letter spacing in the panel's section titles.

## Install

1. Unzip `Overcraft-1.1.0.zip`.
2. Run the installer:
   - macOS / Linux: `sh install.sh`
   - Windows: `powershell -ExecutionPolicy Bypass -File install.ps1`

   Add `--sans-port` (or `--no-port`, `-SansPort`) to skip the control port. Without the port, only the plug-in's data passes: paths, fills and strokes.
3. Confirm the two plug-ins in VectorCraft (Overcraft and its panel), restart the apps, then click **Connection** in the EffectCraft panel: it opens VectorCraft's Overcraft panel. (The panel's own « Overcraft » menu entry does not open it in VectorCraft.)
4. In EffectCraft, turn on **Settings ▸ Scripting & Expressions ▸ Allow Scripts to Write Files and Access Network** (« Réglages ▸ Scripts et expressions ▸ Autoriser les scripts à écrire des fichiers et à accéder au réseau »). The panel needs it for sockets and for files outside the project.
5. Open the panel: **Window ▸ Overcraft 1.1.0 ▸ Overcraft.jsx**.

Do not run Overcraft.app 1.0 at the same time: both would paste the same selection.

## Language

Overcraft's interface is in English only: the EffectCraft panel, the plug-ins, the DesignCraft library,
the PhotoCraft actions, the Blender add-on and the installers' messages. The French user guide shows
the English labels and gives their meaning.

## Use

- In VectorCraft: the **Overcraft** panel (opened by **Connection** in the EffectCraft panel) runs every action below; EffectCraft's panel carries them out. **Object ▸ Plug-ins ▸ Overcraft** still sends the selection.
- Every app shows the buttons in the same order and with the same names, most used first: **Transfer**, **Update**, then the variants (**One layer**, **Layer per shape**, **Rasterize**), then **Swatches**. PhotoCraft adds **Image sequence** and has no Update. New comp, document import and guides were removed from the buttons.
- The EffectCraft panel keeps only what needs EffectCraft's selection: **Send shapes** and **New doc** (to VectorCraft), and **Update**. The line under the status lists the apps that answer on their port (●) and those that don't (○); SYSTEM ▸ Connexion checks them again.

| Action | What it does |
|---|---|
| Transfer | One shape layer per selected object. |
| One layer | The whole selection as one shape layer. |
| Layer per shape | Every element its own layer; groups become parented nulls. |
| Update | The selected EffectCraft properties (path, rectangle size, fill or stroke colour, stroke width) take the first selected VectorCraft object's values. |
| Rasterize | A PNG at the export scale, imported at 1/scale. |
| Swatches | The colour swatches as squares on a guide layer to the right of the comp. |
| Send shapes (“Get layers” in VectorCraft's panel) | The selected shape layers become paths in VectorCraft, grouped under the comp's name. |
| New doc | A VectorCraft document the comp's size. |

  All actions except the plug-in's transfer need the control port.
- **SYSTEM**: centre in the comp (on: the selection's centre goes to the comp's centre; off: the artboard maps onto the comp), relative image folder, image folder, export scale. PNG and PDF files go to that folder (default `./Overcraft` beside the project, else in Documents).
- GROUPS (precomp, decomp, show/hide, delete) work as in 1.0.

## VectorCraft's control port

VectorCraft 0.25 and later answer on their port only after authentication. The installer writes a 64-hex-digit token to `<Overcraft>/VectorCraft/control.token` (only you can read it) and gives VectorCraft its path (`--control-token-file`, or `VECTORCRAFT_CONTROL_TOKEN_FILE`). The panel authenticates by challenge (HMAC-SHA256, as PhotoCraft does it). The token itself never goes over the socket, and VectorCraft proves it holds the token before the panel sends anything.

Overcraft 1.0 doesn't authenticate to VectorCraft. With VectorCraft 0.25.2, its port path fails ("authentication required").

## Two contexts in EffectCraft

EffectCraft runs `app.scheduleTask` code in its own global context, not in the panel's. `$.evalFile` doesn't define functions there either. So:

- The watcher task reads `Overcraft.jsx` and evaluates it in its own context with `OC11_ENGINE_ONLY` set, so no panel is built there. It reloads the file when the panel is reopened.
- The task writes its results into EffectCraft's script settings (section `Overcraft 1.1.0`: `status`, `link`). The panel shows them when the mouse moves over it, because a panel has no timer of its own.
- The panel's buttons run the actions in the panel's own context.

The task runs while EffectCraft is in the background: a transfer started from VectorCraft arrives at once.

## How the panel finds the files

EffectCraft gives scripts neither the home folder nor the script's full path (`$.fileName` is just its name). The installer writes the apps' common folder into the panel (`OC11_ROOT`):

| System | Folders |
|---|---|
| macOS | `~/Library/Application Support/<App>` |
| Windows | `%APPDATA%\<App>` |
| Linux | `~/.config/<app>`, in lower case |

Temporary SVG exports go to `<Overcraft>/tmp`, and the panel deletes each one after reading it.

## Prototype limits

- Everything of 1.0 is ported: VectorCraft, FigCraft, DesignCraft, PhotoCraft and Blender (both ways). As in 1.0, FigCraft and PhotoCraft can't give their guides back; DesignCraft's rasterization is an SVG imported as footage (DesignCraft exports pages only). The FigCraft, DesignCraft and PhotoCraft buttons need EffectCraft open with the Overcraft panel, and the app started with its control port (the installer sets it for the next launch).
- VectorCraft handles control requests on its interface thread. When that thread stalls (seen once for 200 s, with VectorCraft in the background), the panel waits, then reports “unreadable answer” or “not connected”. Bring VectorCraft forward and retry.
- EffectCraft must be open with the panel open.
- The panel's status updates when the mouse moves over it.
- Tested on macOS (VectorCraft 0.25.3, EffectCraft 0.26.0, FigCraft 0.20.0, DesignCraft 0.22.0, PhotoCraft 0.24.6, Blender 5.0), every action, and `install.sh` end to end. FigCraft's “Update” updates colour, size and stroke width, not the path (as in 1.0). `install.ps1` and the Linux side of `install.sh` have not been run yet.
- The floating palette of 1.0 is replaced by VectorCraft's own plug-in panel. VectorCraft draws it only while its window is on screen.
- Without the control port, only Transfer and One layer work from the VectorCraft panel (with the panel's selection data).
- The 1.0 symbol library “Overcraft” no longer works: remove it from VectorCraft's libraries.

## Build

```sh
./build.sh   # → dist/Overcraft-1.1.0.zip (needs Rust with wasm32-unknown-unknown)
```
