// Blender3D.swift: Blender's 3D objects into EffectCraft. The Blender add-on exports a .glb
// (meshes, materials, animation, cameras, lights) and a .json sidecar; this builds the
// EffectCraft side: an Advanced 3D comp, a 3D model layer, and camera and light layers.
import Foundation

enum Blender3D {
    /// request: {glb, json} from the add-on's "Envoyer vers EffectCraft" button.
    static func run(_ request: [String: Any]) throws -> String {
        guard let glbPath = request["glb"] as? String, let jsonPath = request["json"] as? String,
              FileManager.default.fileExists(atPath: jsonPath) else {
            throw OCError("Export Blender introuvable.")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: jsonPath))
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OCError("Description de l'export Blender illisible.")
        }

        // Keep the models beside the EffectCraft project (the project links to the files).
        let folder = Actions.outputFolder().appendingPathComponent("Blender")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func keep(_ path: String) throws -> URL? {
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            let dst = folder.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: dst)
            try? FileManager.default.removeItem(atPath: path)
            return dst
        }
        let mainGlb = try keep(glbPath)
        var tracks = info["tracks"] as? [[String: Any]] ?? []
        for i in tracks.indices {
            if let g = tracks[i]["glb"] as? String { tracks[i]["glb"] = try keep(g)?.path }
        }
        try? FileManager.default.removeItem(atPath: jsonPath)

        let fps = num(info["fps"]) ?? 25
        let frames = max(1, (num(info["frameEnd"]) ?? 250) - (num(info["frameStart"]) ?? 1) + 1)
        let file = (info["file"] as? String).map { ($0 as NSString).deletingPathExtension } ?? "Blender"
        let cameras = info["cameras"] as? [[String: Any]] ?? []
        let lights = info["lights"] as? [[String: Any]] ?? []

        // 1. The comp: a new one shaped like the Blender scene, or the active one.
        let comp: Any
        var size = [num(info["width"]) ?? 1920, num(info["height"]) ?? 1080]
        if info["newComp"] as? Bool ?? true {
            let r = try ec("comp.new", [
                "name": "\(file) (Blender)", "width": info["width"] ?? 1920, "height": info["height"] ?? 1080,
                "pixelAspect": info["pixelAspect"] ?? 1, "frameRate": fps, "duration": frames / fps,
                "renderer": "advanced3D", "open": true,
            ]) as? [String: Any] ?? [:]
            guard let c = r["comp"] else { throw OCError("EffectCraft n'a pas créé la composition.") }
            comp = c
        } else {
            let active = try Bridge.activeComp()
            guard let c = active["id"] else { throw OCError("Aucune composition ouverte dans EffectCraft.") }
            comp = c
            size = [num(active["width"]) ?? size[0], num(active["height"]) ?? size[1]]
        }

        if info["mode"] as? String == "keys" {
            return try withKeys(info, tracks: tracks, main: mainGlb, comp: comp, size: size, name: file)
        }
        guard let glb = mainGlb else { throw OCError("Export Blender introuvable.") }

        // 2. The model layer (switches a Classic 3D comp to Advanced 3D).
        let r = try ec("layer.newModel", ["path": glb.path, "name": file]) as? [String: Any] ?? [:]
        guard let model = r["layer"] else { throw OCError("EffectCraft n'a pas pu lire le modèle 3D.") }

        // 3. Cameras and lights from the file, back under their Blender names.
        var made: [(Any, String)] = []
        if !cameras.isEmpty, let ids = try? (ec("camera.fromModel", ["comp": comp, "layers": [model]]) as? [String: Any])?["layers"] as? [Any] {
            made += ids.map { ($0, "camera") }
        }
        if !lights.isEmpty, let ids = try? (ec("light.fromModel", ["comp": comp, "layers": [model]]) as? [String: Any])?["layers"] as? [Any] {
            made += ids.map { ($0, "light") }
        }
        let layers = (try ec("comp.info", ["comp": comp]) as? [String: Any])?["layers"] as? [[String: Any]] ?? []
        func layerName(_ id: Any) -> String? {
            layers.first { "\($0["id"] ?? "")" == "\(id)" }?["name"] as? String
        }
        var shadows = false
        for (id, kind) in made {
            let pool = kind == "camera" ? cameras : lights
            guard let name = layerName(id), let src = pool.first(where: { $0["data"] as? String == name }) else { continue }
            if let n = src["name"] as? String { _ = try? ec("layer.rename", ["layer": id, "name": n]) }
            if kind == "light" {
                _ = try? ec("prop.set", ["layer": id, "path": "lightOptions/intensity", "value": intensity(src)])
                if let c = src["color"] as? [Any] {
                    _ = try? ec("prop.set", ["layer": id, "path": "lightOptions/color", "value": c + [1 as Any]])
                }
                if src["shadow"] as? Bool ?? true {
                    _ = try? ec("layer.lightSettings", ["layer": id, "castsShadows": true])
                    shadows = true
                }
            } else if src["dof"] as? Bool == true {
                _ = try? ec("layer.cameraSettings", ["layer": id, "dof": true, "fStop": src["fStop"] ?? 2.8])
            }
        }
        // Blender objects cast and receive shadows; EffectCraft model layers don't by default.
        if shadows {
            _ = try? ec("material.set", ["layers": [model], "castsShadows": "on", "acceptsShadows": "on"])
        }

        let objects = (info["objects"] as? [Any])?.count ?? 0
        var parts = ["\(objects) objet\(objects > 1 ? "s" : "") 3D"]
        let cams = made.filter { $0.1 == "camera" }.count, lits = made.filter { $0.1 == "light" }.count
        if cams > 0 { parts.append("\(cams) caméra\(cams > 1 ? "s" : "")") }
        if lits > 0 { parts.append("\(lits) lumière\(lits > 1 ? "s" : "")") }
        return "Blender → EffectCraft : " + parts.joined(separator: ", ") + "."
    }

    // MARK: Blender keys as EffectCraft keyframes

    /// Pixels per Blender metre: the Model Scale of every model layer, and the factor for
    /// positions, so models, cameras and lights line up.
    static let pixelsPerMetre = 100.0

    /// The "Clés d'animation" mode: each moving object is its own model layer whose keys are
    /// the Blender keys (keys3d.py did the axis and angle work); cameras and lights are made
    /// here, with their keys. One script run builds it all.
    static func withKeys(_ info: [String: Any], tracks: [[String: Any]], main: URL?, comp: Any,
                         size: [Double], name: String) throws -> String {
        // Import the model files (one footage item each).
        var paths: [String] = []
        if let main { paths.append(main.path) }
        paths += tracks.compactMap { $0["glb"] as? String }
        var items: [Any] = []
        for path in paths {      // one by one: the reply doesn't keep the order of several
            let r = try ec("file.import", ["paths": [path]]) as? [String: Any] ?? [:]
            guard let item = (r["items"] as? [Any])?.first ?? existingItem(path) else {
                throw OCError("EffectCraft n'a pas pu lire le modèle 3D \((path as NSString).lastPathComponent).")
            }
            items.append(item)
        }
        var data: [String: Any] = [
            "comp": comp, "s": pixelsPerMetre, "origin": [size[0] / 2, size[1] / 2, 0],
            "size": size, "name": name, "tracks": tracks,
        ]
        var next = 0
        if main != nil { data["main"] = items[0]; next = 1 }
        data["items"] = Array(items[next...])

        let json = String(data: try JSONSerialization.data(withJSONObject: data), encoding: .utf8)!
        let res = try ec("script.run", ["code": keysScript.replacingOccurrences(of: "__DATA__", with: json)]) as? [String: Any] ?? [:]
        if let err = res["error"] as? String, !err.isEmpty { throw OCError("EffectCraft : \(err)") }
        guard let text = res["result"] as? String,
              let made = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw OCError("EffectCraft n'a pas construit la scène.")
        }

        // What the script can't reach is set with the app's own commands.
        let models = made["models"] as? [Any] ?? []
        if !models.isEmpty {
            _ = try? ec("material.set", ["layers": models, "castsShadows": "on", "acceptsShadows": "on"])
        }
        for l in made["lights"] as? [[String: Any]] ?? [] {
            var p: [String: Any] = ["layer": l["id"] ?? 0, "castsShadows": l["shadow"] as? Bool ?? true]
            if let c = l["cone"] { p["coneAngle"] = c }
            if let f = l["feather"] { p["coneFeather"] = f }
            _ = try? ec("layer.lightSettings", p)
        }
        for c in made["cameras"] as? [[String: Any]] ?? [] where c["dof"] as? Bool == true {
            _ = try? ec("layer.cameraSettings", ["layer": c["id"] ?? 0, "dof": true, "fStop": c["fStop"] ?? 2.8])
        }

        let objects = (info["objects"] as? [Any])?.count ?? 0
        let keyed = made["keys"] as? Int ?? 0
        var parts = ["\(objects) objet\(objects > 1 ? "s" : "") 3D"]
        let cams = (made["cameras"] as? [Any])?.count ?? 0, lits = (made["lights"] as? [Any])?.count ?? 0
        if cams > 0 { parts.append("\(cams) caméra\(cams > 1 ? "s" : "")") }
        if lits > 0 { parts.append("\(lits) lumière\(lits > 1 ? "s" : "")") }
        parts.append("\(keyed) clé\(keyed > 1 ? "s" : "")")
        var msg = "Blender → EffectCraft : " + parts.joined(separator: ", ") + "."
        if let bent = info["deforming"] as? [String], !bent.isEmpty {
            msg += " Animation interne gardée pour : " + bent.joined(separator: ", ") + "."
        }
        return msg
    }

    /// The project item of a file imported before (EffectCraft doesn't import a file twice).
    static func existingItem(_ path: String) -> Any? {
        let quoted = String(data: try! JSONSerialization.data(withJSONObject: [path]), encoding: .utf8)!.dropFirst().dropLast()
        let code = "var r=0;for(var i=1;i<=app.project.numItems;i++){var it=app.project.item(i);if(it.file&&it.file.fsName==\(quoted))r=it.id;}r"
        let res = try? ec("script.run", ["code": code]) as? [String: Any]
        guard let id = res?["result"] as? NSNumber, id.intValue != 0 else { return nil }
        return id
    }

    /// Runs in EffectCraft (ExtendScript). D: comp, s (px per metre), origin, size, tracks
    /// [{kind, name, props: {pos|rot|scale|lens|energy|color: [{t, v, in, out, speed…}]}}],
    /// main / items (footage ids of the models).
    static let keysScript = #"""
    (function (D) {
      var c = app.project.itemByID(D.comp), s = D.s, O = D.origin, nKeys = 0;
      var out = {models: [], cameras: [], lights: [], keys: 0};
      var KIT = {linear: KeyframeInterpolationType.LINEAR, bezier: KeyframeInterpolationType.BEZIER,
                 hold: KeyframeInterpolationType.HOLD};
      function setModel(L) {
        L.threeDLayer = true;
        L.property("geometryOptions").property("unitScale").setValue(s);
        var T = L.property("ADBE Transform Group");
        T.property("ADBE Anchor Point").setValue([0, 0, 0]);
        out.models.push(L.id);
      }
      // keys: [{t, v, in, out, speedIn, speedOut, infIn, infOut}]; val(v) -> property value;
      // spd(speeds) -> per-dimension speeds of the property; dims: 1 for scalar properties.
      function keysOn(p, keys, val, spd, dims, easeOK) {
        if (keys.length == 1 && keys[0].still) { p.setValue(val(keys[0].v)); return; }
        var times = [], vals = [];
        for (var i = 0; i < keys.length; i++) { times.push(keys[i].t); vals.push(val(keys[i].v)); }
        p.setValuesAtTimes(times, vals);
        for (var i = 0; i < keys.length; i++) {
          var k = keys[i], idx = p.nearestKeyIndex(k.t);
          var inT = easeOK ? k["in"] : (k["in"] == "bezier" ? "linear" : k["in"]);
          var outT = easeOK ? k.out : (k.out == "bezier" ? "linear" : k.out);
          p.setInterpolationTypeAtKey(idx, KIT[inT], KIT[outT]);
          if (inT == "bezier" || outT == "bezier") {
            var si = k.speedIn ? spd(k.speedIn) : null, so = k.speedOut ? spd(k.speedOut) : null;
            var ei = [], eo = [];
            for (var d = 0; d < dims; d++) {
              ei.push(new KeyframeEase(inT == "bezier" && si ? si[d] : 0, inT == "bezier" ? k.infIn : 33.33));
              eo.push(new KeyframeEase(outT == "bezier" && so ? so[d] : 0, outT == "bezier" ? k.infOut : 33.33));
            }
            p.setTemporalEaseAtKey(idx, ei, eo);
          }
        }
        out.keys += keys.length;
      }
      function scalar(d, f) { return function (v) { return f(v[d]); }; }
      function scalarSpeed(d, f) { return function (sp) { return [f(sp[d])]; }; }
      function id(x) { return x; }
      function transform(L, P) {
        var T = L.property("ADBE Transform Group");
        if (P.pos) {
          var pos = T.property("ADBE Position");
          if (P.pos.length > 1 || !P.pos[0].still) {
            pos.dimensionsSeparated = true;
            for (var d = 0; d < 3; d++) (function (d) {
              keysOn(T.property("ADBE Position_" + d), P.pos,
                     scalar(d, function (x) { return O[d] + s * x; }),
                     scalarSpeed(d, function (x) { return s * x; }), 1, true);
            })(d);
          } else {
            var v = P.pos[0].v; pos.setValue([O[0] + s * v[0], O[1] + s * v[1], O[2] + s * v[2]]);
          }
        }
        if (P.rot) {
          T.property("ADBE Orientation").setValue([0, 0, 0]);
          var names = ["ADBE Rotate X", "ADBE Rotate Y", "ADBE Rotate Z"];
          for (var d = 0; d < 3; d++)
            keysOn(T.property(names[d]), P.rot, scalar(d, id), scalarSpeed(d, id), 1, true);
        }
        if (P.scale) keysOn(T.property("ADBE Scale"), P.scale, id, id, 3, true);
      }
      if (D.main) {
        var M = c.layers.add(app.project.itemByID(D.main)); M.name = D.name; setModel(M);
      }
      var m = 0;
      for (var i = 0; i < D.tracks.length; i++) {
        var t = D.tracks[i], P = t.props, L;
        if (t.kind == "mesh") {
          L = c.layers.add(app.project.itemByID(D.items[m++])); L.name = t.name; setModel(L);
        } else if (t.kind == "camera") {
          L = c.layers.addCamera(t.name, [O[0], O[1]]);
          L.autoOrient = AutoOrientType.NO_AUTO_ORIENT;
          var span = t.fit == "VERTICAL" ? D.size[1] : D.size[0];
          if (P.lens) keysOn(L.property("ADBE Camera Options Group").property("ADBE Camera Zoom"), P.lens,
                             function (v) { return v[0] / t.sensor * span; },
                             function (sp) { return [sp[0] / t.sensor * span]; }, 1, true);
          out.cameras.push({id: L.id, dof: t.dof, fStop: t.fStop});
        } else {
          L = c.layers.addLight(t.name, [O[0], O[1]]);
          L.lightType = {SUN: LightType.PARALLEL, POINT: LightType.POINT, SPOT: LightType.SPOT,
                         AREA: LightType.SPOT}[t.type] || LightType.POINT;
          L.autoOrient = AutoOrientType.NO_AUTO_ORIENT;
          var LO = L.property("ADBE Light Options Group");
          var k = t.type == "SUN" ? 100 / 3 : 0.1;
          if (P.energy) keysOn(LO.property("ADBE Light Intensity"), P.energy,
                               function (v) { return v[0] * k; }, function (sp) { return [sp[0] * k]; }, 1, true);
          if (P.color) keysOn(LO.property("ADBE Light Color"), P.color,
                              function (v) { return [v[0], v[1], v[2], 1]; }, id, 4, false);
          var info = {id: L.id, shadow: t.shadow};
          if (t.type == "SPOT") { info.cone = t.cone; info.feather = t.feather; }
          out.lights.push(info);
        }
        transform(L, P);
      }
      return JSON.stringify(out);
    })(__DATA__);
    """#

    /// Blender light strength to EffectCraft Intensity (%): a sun of 3 (Blender's default)
    /// reads like a 100 % parallel light; point, spot and area power (W) divided by 10.
    static func intensity(_ light: [String: Any]) -> Double {
        let e = num(light["energy"]) ?? 1
        return light["type"] as? String == "SUN" ? e * 100 / 3 : e / 10
    }

    private static func num(_ v: Any?) -> Double? {
        (v as? NSNumber)?.doubleValue
    }
}
