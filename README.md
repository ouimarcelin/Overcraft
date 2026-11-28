# Overcraft

Overcraft transfers vector shapes from VectorCraft into EffectCraft as editable shape layers, the way
Overlord does from Illustrator to After Effects. You use it from inside the two apps. A small
menu bar app relays between them.

| Part | Where | What it does |
|---|---|---|
| `Overcraft.app` | Menu bar | Relays between the apps. Its Setup window installs the extensions, sets launch at login and shows each host's state. |
| VectorCraft plug-in (`vectorcraft-plugin/`, Rust → WebAssembly) | Object › Plug-ins › Overcraft: **Envoyer vers EffectCraft**, **Envoyer en calques séparés**, **Afficher le panneau Overcraft** | Sends the selection to the active EffectCraft composition, or opens the panel. You can give each command a shortcut in Edit › Keyboard Shortcuts. |
| VectorCraft panel (`vectorcraft-library/`) | Window › Symbol Libraries › Overcraft: a dockable tab beside Properties | One button, Overcraft's icon, that opens or closes the floating palette (a document must be open). The panel is a User Defined symbol library: a click adds the button's symbol to the document; Overcraft sees it, takes it out again and toggles the palette. VectorCraft has no panel API yet. |
| Floating palette (`app/Sources/Palette.swift`) | Overcraft menu › Afficher le panneau Overcraft | Overcraft's panel over VectorCraft and DesignCraft, laid out like Overlord's: one row (EffectCraft, Transfer with its menu, Update, Split, New comp, Import document, Swatches, Guides, Send from EffectCraft, New document from the comp), then SYSTÈME (image folder, export scale, Setup, Help). |
| EffectCraft panel (`effectcraft-panel/Overcraft.jsx`, ScriptUI) | Window › Overcraft › Overcraft.jsx (dockable) | **Importer depuis VectorCraft** brings in VectorCraft's selection. The **Centrer dans la composition** option sets placement. |

The EffectCraft panel follows the tab's width (tiles per row, full-width rows) and scrolls vertically when its content is taller than the tab, with EffectCraft's own scroll bar and the mouse wheel. EffectCraft gives every vertically scrolling script panel a few pixels of sideways play; scripts can't remove it.

## macOS, Windows, Linux

| System | Package (`dist/`) | Program | Windows |
|---|---|---|---|
| macOS | `Overcraft-macOS.zip` | `Overcraft.app` (Swift, `app/Sources/`) | Menu bar, native Setup window and floating palette |
| Windows 10/11 (x64, arm64) | `Overcraft-Windows-x64.zip`, `…-arm64.zip` | `Overcraft.exe` (Go, `portable/`) | Setup, palette and help open in an Edge (or Chrome) window without address bar; the palette stays above the other windows |
| Linux (x64, arm64) | `Overcraft-Linux-x64.tar.gz`, `…-arm64.tar.gz` | `overcraft` + `install.sh` (Go, `portable/`) | The same pages in a Chromium / Chrome / Edge / Brave window, else the default browser; the palette stays on top with `wmctrl` |

The Windows and Linux program does what the Mac app does: the same buttons and actions (`actions.go`, `sources.go`, `photocraft.go`, `tovectorcraft.go`), Blender both ways (`blender.go`, `blender3d.go`, with the EffectCraft scripts in `portable/scripts/`), the panels' buttons (`engine.go`) and the installs. It is one file with everything inside (panel, plug-ins, libraries, Blender add-on, pages). What differs per system (`platform_windows.go`, `platform_linux.go`):

- **Folders.** The ArtCraft apps keep their files in `%APPDATA%\<App>` (Windows) and `~/.config/<app>` (Linux); Overcraft in `%APPDATA%\Overcraft` and `~/.config/overcraft`; Blender's add-ons in `%APPDATA%\Blender Foundation\Blender\<version>\scripts\addons` and `~/.config/blender/<version>/scripts/addons`. The Blender add-on finds Overcraft's folder by itself (`paths.py`).
- **Control ports.** "Connecter … automatiquement" sets the user's environment variables (`setx` on Windows: apps started afterwards get them; `~/.config/environment.d/60-overcraft.conf` on Linux: at the next login). "Ouvrir …" in Setup starts the app with `--control <port>` right away (Windows: from the MSI's install folder; Linux: the program on the PATH, else its Flatpak `ai.storyteller.<app>`).
- **Source app.** The design app in front is read from the system (Windows; Linux on X11 with `xdotool` or `xprop`). The palette's **Depuis** row also lets you pick it (needed on Wayland).
- **Launch at login and links.** A Run entry (Windows) or an autostart file (Linux); `overcraft://` links are registered for the user. Running the program again opens Setup in the copy already running.
- **DesignCraft › Rastériser.** DesignCraft exports whole pages only; the selection is drawn by Overcraft itself (`raster.go`: fills, even-odd holes, strokes with round joins, gradients as their average colour).
- **Safety.** The pages are served on 127.0.0.1:7989 only. Every call that acts carries a per-session token (in the window's address after `#`, never sent over the network) and the page's host must be this computer, so a web page can't drive Overcraft.

Tested on macOS: the portable build ran against VectorCraft, EffectCraft and Blender (all transfer actions, EffectCraft → VectorCraft, the EffectCraft panel's buttons, Blender's 3D scene with its keys). The Windows and Linux builds compile and are packaged, but were not run on those systems yet.

## Source apps

| App | Panel | How a click reaches Overcraft | Limits |
|---|---|---|---|
| VectorCraft | Window › Symbol Libraries › Overcraft (dockable tab, tooltips) | The clicked symbol lands in the document; Overcraft takes it out and runs the action | Collapsed icon is VectorCraft's library icon |
| FigCraft | Plugins › Overcraft (`figcraft-plugin/`, plug-in API 2) | The button writes `▶ … · #n action` in the panel's État field; Overcraft reads it (`plugin.ui`) and writes the result back (`plugin.event`) | Plug-in buttons take text only (no icon, no tooltip); the panel floats; FigCraft can't read its ruler guides back |
| PhotoCraft | Window › Actions › Overcraft (Button Mode): one coloured action per button | Each action adds a swatch named `overcraft:<action>`; Overcraft deletes it and runs the action. The control channel authenticates by HMAC challenge with Overcraft's token file (`~/Library/Application Support/Overcraft/PhotoCraft/control.token`, 0600); files go through an exchange folder (PhotoCraft's automation write root) | Pixels only. Buttons follow Overlord's Photoshop panel: layers, rasterize selection, image sequence (timeline), new comp, import as PSD, swatches. PhotoCraft can't read its guides back. Overcraft saves a duplicate (Image › Duplicate), never the open document |
| DesignCraft | Library panel › Overcraft (`designcraft-library/Overcraft.dclib`, dockable tab) | **Place** on a row puts an object labelled `overcraft:<action>`; Overcraft removes it, gives the selection back and runs the action | No SVG export: Overcraft reads the paths from a saved copy of the document (text frames and images don't pass) |

Overcraft sends from the app it was clicked in. The EffectCraft panel's import and the palette use the design app that was in front last. `VECTORCRAFT_CONTROL_PORT` (7979), `FIGCRAFT_CONTROL_PORT` (7981), `DESIGNCRAFT_CONTROL_PORT` (7983), `PHOTOCRAFT_CONTROL_PORT` (7985, with `PHOTOCRAFT_CONTROL_TOKEN_FILE` and the automation roots) and `EFFECTCRAFT_CONTROL_PORT` (9877) are set for the session, one checkbox each in Setup.

## Blender

The VectorCraft palette has an **Envoyer vers** switch: **EffectCraft** (layers) or **Blender** (curves or meshes). With Blender chosen, Transfer, Split, Combine and Update go to Blender; the EffectCraft-only buttons are dimmed. FigCraft and DesignCraft selections go too (without the update link).

| Part | Where | What it does |
|---|---|---|
| Blender add-on (`blender-addon/overcraft_blender/`, Python) | 3D view › Sidebar (N) › Overcraft | Import from VectorCraft, update the shape, and the settings: result (curves or mesh), objects (one per object, one per shape, one in all), mm per pixel, 3D cursor, thickness, bevel, gap between stacked shapes, curve precision. Installed by Setup › Plug-in Blender (Blender closed), which copies it to Blender's add-ons folder and turns it on. |
| `app/Sources/Blender.swift` | Overcraft app | Takes the selection out of VectorCraft and sends it to the add-on on 127.0.0.1:7987 with the token in `~/Library/Application Support/Overcraft/Blender/token`. |
| `app/Sources/Blender3D.swift` | Overcraft app | Blender → EffectCraft: takes the add-on's `.glb` export, copies it beside the EffectCraft project (`Overcraft/Blender/`), and builds the comp: 3D model layer, camera and light layers. |

How the usual SVG-in-Blender troubles are handled:

- **Scale.** The add-on builds the shapes itself (not Blender's SVG importer): sizes come straight from VectorCraft's points, at the chosen mm per pixel, with no double viewBox scaling.
- **Holes and compound paths.** Each painted shape is its own curve, so separate shapes never punch holes in each other. Contours that SVG's nonzero rule fills but Blender's even-odd fill would cut out are dropped.
- **Overlaps.** Stacked shapes are set a hair apart in depth (the gap setting); "One in all" joins them as a mesh, where overlaps can't cut holes.
- **Strokes, text, effects.** VectorCraft's Expand turns them into filled outlines before export, on objects tagged with their id; the document is then undone back to how it was.
- **Quadratic and arc segments, CSS classes, `<use>`.** Read by the add-on's own SVG reader. Gradients become their average colour.
- **Materials.** One per colour (`OC #rrggbb`), reused, never black.
- **Clean meshes.** In mesh mode, doubles are merged, degenerate pieces dissolved and normals recalculated; scale is already applied.
- **Bevel.** Kept inside the outline (curve offset) and limited so thin shapes don't spill; the thickness stays the one asked for.
- **Update.** Each object remembers the VectorCraft object it came from; Update replaces its geometry and keeps its place, rotation, modifiers, animation and the materials you set yourself.

### Blender → EffectCraft (3D)

In Blender, **Overcraft › Vers EffectCraft › Envoyer vers EffectCraft** sends 3D objects to EffectCraft (open, with Overcraft running). Options: **Sélection** or **Scène**; **Nouvelle comp** (Blender render size, frame rate and length, Advanced 3D) or **Comp active**; **Caméra**, **Lumières**, **Animation**, and under it **Clés d'animation** (on by default) and **Une clé par image**.

- The add-on (`scene3d.py`) exports one `.glb` (modifiers applied, Principled BSDF materials, object animation, active camera, lights) and a `.json` with what glTF loses: frame rate and range, render size, Blender names, light strength, shadows, depth of field. The selection is given back afterwards.
- Overcraft adds the `.glb` as a 3D model layer, makes camera and light layers from it (`camera.fromModel`, `light.fromModel`), gives them their Blender names, sets light intensity and colour (sun 3 = 100 %, point/spot/area watts ÷ 10), turns shadows on for the lights and the model, and depth of field on when the Blender camera uses it.
- **Clés d'animation** (switch it off to keep the animation inside the 3D model layer, as glTF plays it): Blender keys become EffectCraft keyframes you can edit. Each moving object is its own model layer (exported at rest), the camera and lights are rebuilt as EffectCraft layers. Position (separate X/Y/Z), X/Y/Z Rotation, Scale, camera Zoom (from the focal length), light Intensity and Color get keys at the Blender key times, per property, with the Blender interpolation: constant becomes hold, linear stays linear, bezier becomes bezier with the speed and influence of the Blender handles. Axes are converted (Blender z up, metres; EffectCraft y down, pixels: 100 px per metre, the models' Model Scale). Where EffectCraft's curve would leave Blender's (a rotation keyed on axes that don't line up, a moving parent, constraints) by more than 0.5° or 2 mm, that stretch gets a key per frame. **Une clé par image** keys every frame. Meshes bent by an armature or shape keys keep their animation inside the model.
- Limits: metal looks darker (EffectCraft has no Blender world; add an Environment light). Shader nodes other than Principled BSDF, animated geometry nodes and particles need baking first. Blender frame N is comp time (N − start) / fps.
- Isolated test: `tests/blender-to-effectcraft/run.sh` renders the same frame in Blender and EffectCraft to compare.

## Buttons (Overlord equivalents)

| Button | Overlord | What it does |
|---|---|---|
| Transférer vers EffectCraft | Transfer (push) | Each selected object becomes a shape layer; a group becomes one layer. |
| Diviser en calques | Layer split | Every element gets its own layer; groups become parented null layers. |
| Combiner en un seul calque | Combine as single layer | The whole selection becomes one shape layer. |
| Nouvelle compo depuis le plan de travail | Create new comp | A comp the size of the artboard, named after it, at the open comp's frame rate. |
| Importer le document VectorCraft | Import Illustrator file | The document is exported as PDF and imported into the open comp as a composition layer. |
| Rastériser la sélection | Rasterize selection | A PNG at the image export scale (2 by default), imported at 1/scale, in the image folder: `./Overcraft` beside the EffectCraft project (else `~/Documents`), or an absolute path. Both are set in the SYSTÈME section of the palette or the EffectCraft panel. |
| Transférer les repères | Transfer guides | Ruler guides become comp guides. |
| Transférer les nuances | Transfer swatches | The document's colour swatches become a guide layer to the right of the comp. |
| Mettre à jour les propriétés | Update properties | The selected EffectCraft properties take the first selected VectorCraft object's path, size, fill or stroke colour, or stroke width. |
| Système | SYSTEM | Opens Overcraft's Setup. |
| Envoyer vers VectorCraft | Push back to Illustrator | EffectCraft panel only. The selected shape layers (paths, rectangles, ellipses, fills, strokes, group and layer transforms, at the current time) become editable paths in VectorCraft, grouped under the comp's name. With **Centrer** on, they go to the artboard's centre; off, they keep their place in the comp (the comp centred on the artboard). No document open: one the comp's size is made. |
| Nouveau document VectorCraft | New artboard / document | EffectCraft panel only. A VectorCraft document the comp's size, in pixels, named after it. |

The EffectCraft panel's top rows follow Overlord's order: source app, Transfer (its corner, or Option-click, opens the other transfer methods: separate layers, combine, rasterize), Update, Split, New comp, Import document, Swatches, Guides, Send to VectorCraft, New VectorCraft document.

### GROUPS (EffectCraft panel)

These run in the EffectCraft panel itself, without the Overcraft app. Each is one undo step. A group is the selected layers and all their children.

| Button | What it does |
|---|---|
| Précomposer | The selected layers go into a precomposition the size of their bounds at the current time. The precomp layer sits where they were. A layer whose parent stays outside is unparented in place. |
| Décomposer | The selected precomp layer's contents go back into the comp, in place, with their parent links. If the precomp layer is animated, a null keeps its animation. The precomposition is deleted when nothing else uses it. |
| Afficher / masquer | Shows or hides the group. |
| Supprimer | Deletes the group. |

Placement follows the EffectCraft panel's **Centrer dans la composition** option. With it on, the selection's centre goes to the comp's centre. With it off, the artboard maps onto the comp.

`make_library.py` rebuilds the library from `icons.svg`. It needs VectorCraft running with its control port.

## How it works

- **VectorCraft → EffectCraft.**
  1. The plug-in records the selection (paths, fills, strokes) in its own storage. It then increases a counter in `Plug-ins/storage/app.overcraft.vectorcraft/settings.json`.
  2. Overcraft sees that the file changed.
  3. If VectorCraft has its control port, Overcraft takes the selection through VectorCraft's own SVG exporter (`document.exportSelection`). Otherwise Overcraft converts the plug-in's data to SVG itself.
- **EffectCraft → VectorCraft (import).** The panel writes a request into EffectCraft's script settings (`script_settings.json`, section `Overcraft`). Overcraft takes the selection from VectorCraft. The import needs VectorCraft's control port: use the menu item "Ouvrir VectorCraft avec Overcraft".
- **Paste into EffectCraft.** Overcraft runs `edit.pasteSvg` (EffectCraft's own Paste SVG as Shapes), then `layer.transform center`. With the option off, the shapes keep their position relative to the artboard. Overcraft reaches EffectCraft through its control port (`EFFECTCRAFT_CONTROL_PORT=9877`). Overcraft puts this variable in the session environment, so EffectCraft opened from the Dock has the port.

The control ports listen on 127.0.0.1 only and have no password.

## URL scheme

`overcraft://palette`, `overcraft://push`, `overcraft://separate` and `overcraft://setup` run the same actions, for example from a system shortcut.

## Build

```sh
./build.sh            # → build/Overcraft.app (needs Rust with wasm32-unknown-unknown, and Xcode's swiftc)
./build-portable.sh   # → dist/: the macOS zip, Windows (x64, arm64) and Linux (x64, arm64) packages (also needs Go)
cd portable && go test ./...   # the portable program's tests
```

## Limits

- Text, images and symbols reach EffectCraft only through VectorCraft's SVG export (with the control port). The plug-in's own data has paths only.
- Pattern fills become grey in the plug-in data. Gradients are approximated.
- Without "separate layers", a selection becomes one shape layer with one group per shape.
