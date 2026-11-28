// blender.go: design apps → Blender through the Overcraft add-on (127.0.0.1:7987, guarded by a
// token in <Overcraft folder>/Blender/token), and the add-on's install on each system.
package main

import (
	"crypto/rand"
	"encoding/hex"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
)

const addonName = "overcraft_blender"

var blenderActions = map[string]bool{"push": true, "split": true, "combine": true, "update": true}

func blenderToken() string {
	if b, err := os.ReadFile(Paths.BlenderToken); err == nil {
		if t := strings.TrimSpace(string(b)); t != "" {
			return t
		}
	}
	os.MkdirAll(Paths.BlenderDir, 0o700)
	buf := make([]byte, 24)
	rand.Read(buf)
	t := hex.EncodeToString(buf)
	os.WriteFile(Paths.BlenderToken, []byte(t), 0o600)
	return t
}

func blCall(method string, p M, timeout int) (any, error) {
	if p == nil {
		p = M{}
	}
	p["token"] = blenderToken()
	return call(PortBlender, "Blender", method, p, timeout)
}

func blenderOpen() bool {
	_, err := blCall("hello", nil, 2)
	return err == nil
}

func blenderStatus(ok bool, msg string) { blCall("status", M{"ok": ok, "msg": msg}, 3) }

// blenderPending: the add-on's panel buttons ({action: push | update | toEffectCraft, ...}).
func blenderPending() []M {
	r, err := blCall("poll", nil, 2)
	if err != nil {
		return nil
	}
	return maps(mp(r)["requests"])
}

// sendToBlender: push (one object per object), split (one per shape), combine (one object),
// update (replace what was sent before).
func sendToBlender(action, app string) (string, error) {
	if !blenderOpen() {
		return "", oc("Blender n'est pas connecté : ouvre Blender avec le plug-in Overcraft (Setup › Blender).")
	}
	var svg, doc string
	names := M{}
	switch app {
	case "VectorCraft":
		var err error
		svg, doc, names, err = vectorCraftSVGForBlender()
		if err != nil {
			return "", err
		}
	case "FigCraft", "DesignCraft":
		s := sourceFor(app)
		ids, err := requireSelection(s)
		if err != nil {
			return "", err
		}
		if svg, err = s.SVG(ids); err != nil {
			return "", err
		}
		doc = app
	default:
		return "", oc("%s n'envoie que des pixels : Blender reçoit des formes de VectorCraft, FigCraft ou DesignCraft.", app)
	}
	r, err := blCall("import", M{"svg": svg, "doc": doc, "name": doc, "action": action, "names": names}, 120)
	if err != nil {
		return "", err
	}
	return "Blender : " + or(str(mp(r)["message"]), "formes envoyées."), nil
}

// vectorCraftSVGForBlender: the selection as SVG, each object tagged "overcraft-<id>", strokes and
// text outlined; the document is then put back exactly as it was (undo).
func vectorCraftSVGForBlender() (string, string, M, error) {
	ids, err := requireSelection(VectorCraftSource{})
	if err != nil {
		return "", "", nil, err
	}
	info, _ := vc("document.inspect", M{"depth": 0})
	doc := strings.ReplaceAll(or(str(mp(info)["title"]), "VectorCraft"), ".vectorcraft", "")
	names := M{}
	steps := 0
	defer func() {
		for i := 0; i < steps; i++ {
			vc("edit.undo", nil)
		}
		vc("select.set", M{"ids": ids})
	}()
	for _, id := range ids {
		k := "overcraft-" + key(id)
		if n := objectName(id); n != "" {
			names[k] = n
		}
		if _, err := vc("object.setProps", M{"ids": []any{id}, "name": k}); err == nil {
			steps++
		}
	}
	vc("select.set", M{"ids": ids})
	if _, err := vc("object.expand", M{"object": true, "fill": false, "stroke": true}); err == nil {
		steps++
	}
	tmp := tempFile(".svg")
	if _, err := vc("document.exportSelection", M{"path": tmp, "format": "svg"}); err != nil {
		return "", "", nil, err
	}
	svg, err := readTemp(tmp)
	return svg, doc, names, err
}

// MARK: Install

func blenderConfigBase() string {
	switch runtime.GOOS {
	case "darwin":
		return filepath.Join(Paths.Home, "Library", "Application Support", "Blender")
	case "windows":
		return filepath.Join(appData(), "Blender Foundation", "Blender")
	}
	return filepath.Join(xdgConfig(), "blender")
}

// blenderExe: Blender's program on this system, or "".
func blenderExe() string {
	switch runtime.GOOS {
	case "darwin":
		p := "/Applications/Blender.app/Contents/MacOS/Blender"
		if exists(p) {
			return p
		}
	case "windows":
		var found []string
		for _, pf := range []string{os.Getenv("ProgramFiles"), os.Getenv("ProgramW6432"), `C:\Program Files`} {
			if pf == "" {
				continue
			}
			m, _ := filepath.Glob(filepath.Join(pf, "Blender Foundation", "Blender*", "blender.exe"))
			found = append(found, m...)
		}
		sort.Sort(sort.Reverse(sort.StringSlice(found)))
		if len(found) > 0 {
			return found[0]
		}
	}
	if p, err := exec.LookPath("blender"); err == nil {
		return p
	}
	return ""
}

func blenderVersion() string {
	exe := blenderExe()
	if exe == "" {
		return ""
	}
	out, err := exec.Command(exe, "--version").Output()
	if err != nil {
		return ""
	}
	m := regexp.MustCompile(`Blender (\d+)\.(\d+)`).FindStringSubmatch(string(out))
	if m == nil {
		return ""
	}
	return m[1] + "." + m[2]
}

// addonFolders: Blender's user add-ons folder for each version (newest first).
func addonFolders() []string {
	base := blenderConfigBase()
	entries, _ := os.ReadDir(base)
	var versions []string
	for _, e := range entries {
		if e.IsDir() && len(e.Name()) > 0 && e.Name()[0] >= '0' && e.Name()[0] <= '9' {
			versions = append(versions, e.Name())
		}
	}
	sort.Slice(versions, func(i, j int) bool { return versionLess(versions[j], versions[i]) })
	if len(versions) == 0 {
		if v := blenderVersion(); v != "" {
			versions = []string{v}
		}
	}
	var out []string
	for _, v := range versions {
		out = append(out, filepath.Join(base, v, "scripts", "addons"))
	}
	return out
}

func versionLess(a, b string) bool {
	pa, pb := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < len(pa) && i < len(pb); i++ {
		x, _ := strconv.Atoi(pa[i])
		y, _ := strconv.Atoi(pb[i])
		if x != y {
			return x < y
		}
	}
	return len(pa) < len(pb)
}

func blenderInstalled() bool {
	for _, f := range addonFolders() {
		if exists(filepath.Join(f, addonName)) {
			return true
		}
	}
	return false
}

// installBlender copies the add-on into every Blender version's add-ons folder and turns it on
// (Blender saves that in its preferences). Blender must be closed for the preference to stick.
func installBlender() (string, error) {
	blenderToken()
	folders := addonFolders()
	if len(folders) == 0 {
		return "", oc("Blender introuvable : installe Blender, ouvre-le une fois, puis réessaie.")
	}
	for _, f := range folders {
		dst := filepath.Join(f, addonName)
		os.RemoveAll(dst)
		if err := copyEmbedded("res/Blender/"+addonName, dst); err != nil {
			return "", err
		}
	}
	exe := blenderExe()
	if exe == "" {
		return "Plug-in copié. Active « Overcraft » dans Blender › Préférences › Add-ons.", nil
	}
	cmd := exec.Command(exe, "-b", "--python-expr",
		"import bpy, addon_utils; addon_utils.enable('"+addonName+"', default_set=True, persistent=True); bpy.ops.wm.save_userpref()")
	hideWindow(cmd)
	cmd.Run()
	return "Plug-in Blender installé et activé : vue 3D › barre latérale (N) › Overcraft.", nil
}

func uninstallBlender() {
	for _, f := range addonFolders() {
		os.RemoveAll(filepath.Join(f, addonName))
	}
}

// copyEmbedded writes an embedded folder (or file) to disk.
func copyEmbedded(src, dst string) error {
	return fs.WalkDir(resFS, src, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(filepath.FromSlash(src), filepath.FromSlash(p))
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		b, err := resFS.ReadFile(p)
		if err != nil {
			return err
		}
		os.MkdirAll(filepath.Dir(target), 0o755)
		return os.WriteFile(target, b, 0o644)
	})
}
