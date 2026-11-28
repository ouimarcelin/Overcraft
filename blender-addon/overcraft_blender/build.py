"""Builds Blender objects from svgparse shapes: curves (or clean meshes), one material per
colour, stacked a hair apart, centred on the 3D cursor, and updated in place by key."""
import bmesh
import bpy
from mathutils import Vector

from .svgparse import linear

ROOT = "Overcraft"


def _hex(rgb):
    return "#" + "".join(f"{int(round(c * 255)):02x}" for c in rgb)


def _material(rgba):
    name = f"OC {_hex(rgba[:3])}" + (f" {int(round(rgba[3] * 100))}%" if rgba[3] < 0.999 else "")
    mat = bpy.data.materials.get(name)
    if mat:
        return mat
    mat = bpy.data.materials.new(name)
    lin = linear(rgba[:3])
    mat.diffuse_color = (*lin, rgba[3])
    try:
        mat.use_nodes = True
        bsdf = next((n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None)
        if bsdf:
            bsdf.inputs["Base Color"].default_value = (*lin, 1)
            bsdf.inputs["Alpha"].default_value = rgba[3]
    except Exception:
        pass
    if rgba[3] < 0.999:
        for attr, val in (("surface_render_method", "BLENDED"), ("blend_method", "BLEND")):
            try:
                setattr(mat, attr, val); break
            except Exception:
                pass
    return mat


def _collection(context, name):
    root = bpy.data.collections.get(ROOT)
    if root is None:
        root = bpy.data.collections.new(ROOT)
        context.scene.collection.children.link(root)
    col = root.children.get(name) if name else root
    if col is None:
        col = bpy.data.collections.new(name)
        root.children.link(col)
    return col


def _points(shapes):
    for sh in shapes:
        for sp in sh["subpaths"]:
            for seg in sp["segs"]:
                yield seg[0]; yield seg[3]


def _bbox(shapes):
    pts = list(_points(shapes))
    if not pts:
        return (0, 0, 0, 0)
    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
    return (min(xs), min(ys), max(xs), max(ys))


def _curve_data(name, shapes, s, k, centre, z_of):
    """One 2D curve holding the shapes' contours (only call with shapes that may share
    even-odd holes: one painted element, or several that don't overlap)."""
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "2D"
    cu.fill_mode = "BOTH"
    cu.resolution_u = s.resolution
    cu.extrude = s.depth / 2
    if s.bevel > 0:
        x0, y0, x1, y1 = _bbox(shapes)
        thin = min(x1 - x0, y1 - y0) * k
        b = min(s.bevel, thin * 0.2) if thin > 0 else s.bevel   # a bevel wider than the shape spills out
        cu.bevel_mode = "ROUND"
        cu.bevel_depth = b
        cu.bevel_resolution = s.bevel_resolution
        cu.offset = -b                                         # keeps the outline at its true size
        cu.extrude = max(0.0, s.depth / 2 - b)                 # and the thickness at the one asked for
    mats = []
    for sh in shapes:
        m = _material(sh["fill"])
        if m not in mats:
            mats.append(m)
    for m in mats:
        cu.materials.append(m)
    cx, cy = centre
    for sh in shapes:
        mi = mats.index(_material(sh["fill"]))
        for sp in sh["subpaths"]:
            segs = sp["segs"]
            n = len(segs)
            # drop a closing segment that ends where it started: its point is already there
            sp_ = bezier = cu.splines.new("BEZIER")
            bezier.material_index = mi
            bezier.bezier_points.add(n - 1)
            for i, (p0, c1, c2, p1) in enumerate(segs):
                bp = bezier.bezier_points[i]
                bp.co = ((p0[0] - cx) * k, -(p0[1] - cy) * k, 0)
                bp.handle_right = ((c1[0] - cx) * k, -(c1[1] - cy) * k, 0)
                prev = segs[i - 1]
                bp.handle_left = ((prev[2][0] - cx) * k, -(prev[2][1] - cy) * k, 0)
                bp.handle_left_type = bp.handle_right_type = "FREE"
            bezier.use_cyclic_u = True
    return cu


def _to_mesh(context, cu, name):
    """Evaluated curve → a clean mesh: doubles merged, normals recalculated."""
    tmp = bpy.data.objects.new("__oc_tmp", cu)
    context.scene.collection.objects.link(tmp)
    dg = context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(tmp.evaluated_get(dg))
    bpy.data.objects.remove(tmp)
    bpy.data.curves.remove(cu)
    me.name = name
    bm = bmesh.new(); bm.from_mesh(me)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-6)
    bmesh.ops.dissolve_degenerate(bm, edges=bm.edges, dist=1e-7)
    if bm.faces:
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me); bm.free()
    return me


def _data(context, name, shapes, s, k, centre, kind):
    cu = _curve_data(name, shapes, s, k, centre, None)
    return cu if kind == "CURVE" else _to_mesh(context, cu, name)


def _find(full_key):
    return [o for o in bpy.data.objects if o.get("overcraft_key") == full_key]


def import_shapes(context, parsed, s, params):
    shapes = parsed["shapes"]
    if not shapes:
        raise ValueError("Rien à importer : aucune forme remplie dans la sélection.")
    k = s.scale / 1000.0                         # SVG units → metres
    doc = params.get("doc") or "VectorCraft"
    name = params.get("name") or doc
    grouping = {"split": "SHAPE", "combine": "SINGLE"}.get(params.get("action"), s.grouping)
    update = params.get("action") == "update"
    kind = s.result if grouping != "SINGLE" else "MESH"   # one object for overlapping shapes: only a mesh keeps them apart

    x0, y0, x1, y1 = _bbox(shapes)
    sel_centre = ((x0 + x1) / 2, (y0 + y1) / 2)
    base = context.scene.cursor.location.copy() if s.at_cursor else Vector((0, 0, 0))
    col = None
    order = {id(sh): i for i, sh in enumerate(shapes)}   # SVG order: bottom first

    def place(c):
        return base + Vector(((c[0] - sel_centre[0]) * k, -(c[1] - sel_centre[1]) * k, 0))

    # Units: an object per VectorCraft object (key), per painted shape, or one for everything.
    units = []
    if grouping == "SINGLE":
        units.append((f"{doc}:all", name, shapes))
    elif grouping == "SHAPE":
        for i, sh in enumerate(shapes):
            units.append((f"{doc}:{sh['key'] or 'shape'}:{i}", sh["name"], [sh]))
    else:
        seen = {}
        for i, sh in enumerate(shapes):
            key = sh["key"] or f"shape-{i}"
            seen.setdefault(key, []).append(sh)
        for key, group in seen.items():
            units.append((f"{doc}:{key}", (params.get("names") or {}).get(key) or key.replace("overcraft-", "Objet "), group))

    made, updated = [], 0
    for full_key, label, group in units:
        bx0, by0, bx1, by1 = _bbox(group)
        centre = ((bx0 + bx1) / 2, (by0 + by1) / 2)
        z0 = order[id(group[0])] * s.gap
        old = _find(full_key) if update else []
        if old:
            ob = old[0]
            updated += 1
            _rebuild(context, ob, group, s, k, centre, full_key)
            made.append(ob)
            continue
        if grouping == "SINGLE":
            # each shape its own mesh piece (no even-odd clash), joined into one mesh
            me = _join_meshes(context, label, group, s, k, centre, order)
            ob = bpy.data.objects.new(label, me)
        elif len(group) == 1:
            ob = bpy.data.objects.new(label, _data(context, label, group, s, k, centre, kind))
        else:
            ob = bpy.data.objects.new(label, None)
            ob.empty_display_type = "PLAIN_AXES"; ob.empty_display_size = max((bx1 - bx0), (by1 - by0)) * k * 0.6
            col = col or _collection(context, name)
            _children(context, ob, group, s, k, centre, kind, col, order, full_key)
        ob["overcraft_key"] = full_key
        ob.location = place(centre) + Vector((0, 0, z0))
        col = col or _collection(context, name)
        col.objects.link(ob)
        made.append(ob)

    for o in context.view_layer.objects:
        o.select_set(False)
    for o in made:
        if o.name in context.view_layer.objects:
            o.select_set(True)
    if made and made[0].name in context.view_layer.objects:
        context.view_layer.objects.active = made[0]
    created = len(made) - updated
    parts = []
    if created:
        parts.append(f"{created} objet{'s' if created > 1 else ''} importé{'s' if created > 1 else ''}")
    if updated:
        parts.append(f"{updated} mis à jour")
    where = f" dans « {col.name} »" if col else ""
    return {"message": " · ".join(parts) + where + ".", "created": created, "updated": updated}


def _children(context, parent, group, s, k, centre, kind, col, order, full_key):
    for sh in group:
        bx0, by0, bx1, by1 = _bbox([sh])
        c = ((bx0 + bx1) / 2, (by0 + by1) / 2)
        child = bpy.data.objects.new(sh["name"], _data(context, sh["name"], [sh], s, k, c, kind))
        child["overcraft_part"] = True
        child.parent = parent
        child.location = Vector(((c[0] - centre[0]) * k, -(c[1] - centre[1]) * k,
                                 (order[id(sh)] - order[id(group[0])]) * s.gap))
        col.objects.link(child)


def _join_meshes(context, label, group, s, k, centre, order):
    bm = bmesh.new()
    mats = []
    me_out = bpy.data.meshes.new(label)
    for sh in group:
        me = _data(context, "__oc_piece", [sh], s, k, centre, "MESH")
        z = (order[id(sh)] - order[id(group[0])]) * s.gap
        m = _material(sh["fill"])
        if m not in mats:
            mats.append(m)
        idx = mats.index(m)
        piece = bmesh.new(); piece.from_mesh(me)
        for v in piece.verts:
            v.co.z += z
        for f in piece.faces:
            f.material_index = idx
        tmp = bpy.data.meshes.new("__oc_tmp"); piece.to_mesh(tmp); piece.free()
        bm.from_mesh(tmp)
        bpy.data.meshes.remove(tmp); bpy.data.meshes.remove(me)
    bm.to_mesh(me_out); bm.free()
    for m in mats:
        me_out.materials.append(m)
    return me_out


def _rebuild(context, ob, group, s, k, centre, full_key):
    """Update: new geometry, same object (place, rotation, modifiers, animation kept);
    the user's own materials are kept when the colours still line up."""
    if ob.type == "EMPTY":
        col = ob.users_collection[0] if ob.users_collection else _collection(context, None)
        olds = [c for c in ob.children if c.get("overcraft_part")]
        kind = "MESH" if any(c.type == "MESH" for c in olds) else "CURVE"
        old_mats = [list(c.data.materials) if c.data else [] for c in olds]
        for c in olds:
            data = c.data
            bpy.data.objects.remove(c)
            if data and data.users == 0:
                (bpy.data.curves if isinstance(data, bpy.types.Curve) else bpy.data.meshes).remove(data)
        order = {id(sh): i for i, sh in enumerate(group)}
        _children(context, ob, group, s, k, centre, kind, col, order, full_key)
        new = [c for c in ob.children if c.get("overcraft_part")]
        if len(new) == len(old_mats):
            for c, mats in zip(new, old_mats):
                _keep_materials(mats, c.data)
        return
    kind = "MESH" if ob.type == "MESH" else "CURVE"
    old = ob.data
    old_mats = list(old.materials)
    data = _data(context, ob.name, group, s, k, centre, kind)
    _keep_materials(old_mats, data)
    ob.data = data
    if old.users == 0:
        (bpy.data.curves if isinstance(old, bpy.types.Curve) else bpy.data.meshes).remove(old)


def _keep_materials(old, data):
    """Materials the user put in place stay; Overcraft's own colour materials follow the new colours."""
    if len(old) != len(data.materials):
        return
    for i, m in enumerate(old):
        if m is not None and not m.name.startswith("OC #"):
            data.materials[i] = m
