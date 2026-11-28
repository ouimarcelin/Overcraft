//go:build darwin

// platform_darwin.go: lets the portable app run on a Mac too (the Mac version is the native
// Overcraft.app; this build is for testing the portable engine against the Mac apps).
package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func hideWindow(cmd *exec.Cmd) {}

func runningApps() map[string]bool {
	out := map[string]bool{}
	b, _ := exec.Command("ps", "-axco", "comm").Output()
	for _, l := range strings.Split(string(b), "\n") {
		out[strings.ToLower(strings.TrimSpace(l))] = true
	}
	return out
}

func frontApp() string {
	asn, err := exec.Command("lsappinfo", "front").Output()
	if err != nil {
		return ""
	}
	b, err := exec.Command("lsappinfo", "info", "-only", "name", strings.TrimSpace(string(asn))).Output()
	if err != nil {
		return ""
	}
	s := string(b)
	if i := strings.Index(s, "=\""); i >= 0 {
		return strings.TrimSuffix(strings.TrimSpace(s[i+2:]), "\"")
	}
	return ""
}

func openApp(app string, port int, file string) error {
	args := []string{"-a", app}
	if file != "" {
		args = append(args, file)
	}
	args = append(args, "--args")
	return exec.Command("open", append(args, appArgs(app, port)...)...).Start()
}

func openBlenderApp() error { return exec.Command("open", "-a", "Blender").Start() }

func setUserEnv(vars map[string]string) {
	for k, v := range vars {
		if v == "" {
			exec.Command("launchctl", "unsetenv", k).Run()
		} else {
			exec.Command("launchctl", "setenv", k, v).Run()
		}
	}
}

func openWindow(url, title string, w, h int, onTop bool) {
	chrome := "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
	if exists(chrome) {
		exec.Command(chrome, "--app="+url, "--user-data-dir="+Paths.BrowserDir, "--no-first-run",
			"--window-size="+itoa(w)+","+itoa(h)).Start()
		return
	}
	openPath(url)
}

func openPath(p string) { exec.Command("open", p).Start() }

func revealPath(p string) { exec.Command("open", p).Start() }

func beep() { exec.Command("afplay", "/System/Library/Sounds/Funk.aiff").Start() }

func launchAtLogin() bool { return false }

func setLaunchAtLogin(on bool) error {
	return oc("Sur Mac, utilise Overcraft.app (Réglages Système › Ouverture).")
}

func registerURLScheme() {}

var _ = filepath.Join
var _ = os.Getenv

const osName = "macOS"
