// paths.go: where the apps and Overcraft keep their files on each system.
//
//	ArtCraft apps (their own code): macOS ~/Library/Application Support/<App>,
//	Windows %APPDATA%\<App>, Linux $XDG_CONFIG_HOME/<app> (lower case) or ~/.config/<app>.
//	Overcraft: the same convention, with the Blender add-on reading the same folder (paths.py).
package main

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

type paths struct {
	Home, Support                                  string
	Overcraft, FCPluginFolder, PCFolder, PCToken   string
	PCExchange, DCLibrary, VCLibrary               string
	ECSettingsFolder, ECScriptSettings, ECPanelDir string
	ECPanel, BlenderDir, BlenderToken, BrowserDir  string
	Prefs                                          string
}

const PluginID = "app.overcraft.vectorcraft"

// appDir: an ArtCraft app's per-user folder.
func appDir(app string) string {
	switch runtime.GOOS {
	case "darwin":
		return filepath.Join(homeDir(), "Library", "Application Support", app)
	case "windows":
		return filepath.Join(appData(), app)
	default:
		return filepath.Join(xdgConfig(), strings.ToLower(app))
	}
}

func homeDir() string {
	h, _ := os.UserHomeDir()
	return h
}

func appData() string {
	if a := os.Getenv("APPDATA"); a != "" {
		return a
	}
	return filepath.Join(homeDir(), "AppData", "Roaming")
}

func xdgConfig() string {
	if x := os.Getenv("XDG_CONFIG_HOME"); x != "" {
		return x
	}
	return filepath.Join(homeDir(), ".config")
}

var Paths = func() paths {
	p := paths{Home: homeDir()}
	p.Overcraft = appDir("Overcraft")
	p.FCPluginFolder = filepath.Join(p.Overcraft, "FigCraft")
	p.PCFolder = filepath.Join(p.Overcraft, "PhotoCraft")
	p.PCToken = filepath.Join(p.PCFolder, "control.token")
	p.PCExchange = filepath.Join(p.PCFolder, "out")
	p.DCLibrary = filepath.Join(p.Overcraft, "DesignCraft", "Overcraft.dclib")
	p.VCLibrary = filepath.Join(appDir("VectorCraft"), "Symbols", "Overcraft.vectorcraft")
	p.ECSettingsFolder = appDir("EffectCraft")
	p.ECScriptSettings = filepath.Join(p.ECSettingsFolder, "script_settings.json")
	p.ECPanelDir = filepath.Join(p.ECSettingsFolder, "Scripts", "ScriptUI Panels", "Overcraft")
	p.ECPanel = filepath.Join(p.ECPanelDir, "Overcraft.jsx")
	p.BlenderDir = filepath.Join(p.Overcraft, "Blender")
	p.BlenderToken = filepath.Join(p.BlenderDir, "token")
	p.BrowserDir = filepath.Join(p.Overcraft, "Window")
	p.Prefs = filepath.Join(p.Overcraft, "settings.json")
	return p
}()

// vcPlugins: VectorCraft's Plug-ins folder, the one it reports, else the usual place.
func vcPlugins() string {
	if r, err := vc("plugin.list", nil); err == nil {
		if f := str(mp(r)["folder"]); f != "" {
			return f
		}
	}
	for _, name := range []string{"Plug-ins", "plugins"} {
		d := filepath.Join(appDir("VectorCraft"), name)
		if exists(d) {
			return d
		}
	}
	return filepath.Join(appDir("VectorCraft"), "Plug-ins")
}

// vcStorage: VectorCraft names the storage folder from the id: "id-" + the id with "_" → "_1",
// "." → "_0". Falls back to a folder that names Overcraft.
func vcStorage() string {
	storage := filepath.Join(vcPlugins(), "storage")
	enc := "id-" + strings.ReplaceAll(strings.ReplaceAll(PluginID, "_", "_1"), ".", "_0")
	guess := filepath.Join(storage, enc)
	if exists(guess) {
		return guess
	}
	entries, _ := os.ReadDir(storage)
	for _, e := range entries {
		if strings.Contains(e.Name(), "overcraft") && !strings.HasSuffix(e.Name(), ".removed") {
			return filepath.Join(storage, e.Name())
		}
	}
	return guess
}

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}
