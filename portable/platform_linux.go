//go:build linux

// platform_linux.go: what differs on Linux.
package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

func hideWindow(cmd *exec.Cmd) {}

// runningApps: lower-case program names of the running processes.
func runningApps() map[string]bool {
	out := map[string]bool{}
	entries, _ := os.ReadDir("/proc")
	for _, e := range entries {
		if b, err := os.ReadFile(filepath.Join("/proc", e.Name(), "comm")); err == nil {
			out[strings.ToLower(strings.TrimSpace(string(b)))] = true
		}
	}
	return out
}

// frontApp: the program of the window in front (X11 with xdotool or xprop; Wayland doesn't say).
func frontApp() string {
	pid := ""
	if b, err := exec.Command("xdotool", "getactivewindow", "getwindowpid").Output(); err == nil {
		pid = strings.TrimSpace(string(b))
	} else if b, err := exec.Command("xprop", "-root", "_NET_ACTIVE_WINDOW").Output(); err == nil {
		f := strings.Fields(string(b))
		if len(f) > 0 {
			if b2, err := exec.Command("xprop", "-id", f[len(f)-1], "_NET_WM_PID").Output(); err == nil {
				g := strings.Fields(string(b2))
				if len(g) > 0 {
					pid = g[len(g)-1]
				}
			}
		}
	}
	if pid == "" {
		return ""
	}
	b, err := os.ReadFile("/proc/" + pid + "/comm")
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

// appCommand: how to start an app: its program on the PATH, else its Flatpak.
func appCommand(app string) []string {
	if p, err := exec.LookPath(strings.ToLower(app)); err == nil {
		return []string{p}
	}
	id := "ai.storyteller." + strings.ToLower(app)
	if fp, err := exec.LookPath("flatpak"); err == nil {
		if exec.Command(fp, "info", id).Run() == nil {
			return []string{fp, "run", id}
		}
	}
	return nil
}

func openApp(app string, port int, file string) error {
	c := appCommand(app)
	if c == nil {
		return oc("%s introuvable : installe-le (paquet ou Flatpak ArtCraft) puis réessaie.", app)
	}
	args := append(c[1:], appArgs(app, port)...)
	if file != "" {
		args = append(args, file)
	}
	return exec.Command(c[0], args...).Start()
}

func openBlenderApp() error {
	exe := blenderExe()
	if exe == "" {
		return oc("Blender introuvable.")
	}
	return exec.Command(exe).Start()
}

// setUserEnv writes the variables to ~/.config/environment.d (read by the desktop session at the
// next login), so apps started from the menu have their port.
func setUserEnv(vars map[string]string) {
	var lines []string
	for k, v := range vars {
		if v != "" {
			lines = append(lines, k+"="+v)
		}
	}
	sort.Strings(lines)
	f := filepath.Join(xdgConfig(), "environment.d", "60-overcraft.conf")
	os.MkdirAll(filepath.Dir(f), 0o755)
	text := "# Written by Overcraft: control ports of the ArtCraft apps.\n" + strings.Join(lines, "\n") + "\n"
	if old, _ := os.ReadFile(f); string(old) != text {
		os.WriteFile(f, []byte(text), 0o644)
	}
}

func openWindow(url, title string, w, h int, onTop bool) {
	for _, b := range []string{"chromium", "chromium-browser", "google-chrome", "google-chrome-stable", "microsoft-edge", "brave-browser"} {
		if p, err := exec.LookPath(b); err == nil {
			exec.Command(p, "--app="+url, "--user-data-dir="+Paths.BrowserDir, "--no-first-run",
				"--window-size="+itoa(w)+","+itoa(h)).Start()
			if onTop {
				go func() {
					if wm, err := exec.LookPath("wmctrl"); err == nil {
						for i := 0; i < 20; i++ {
							time.Sleep(300 * time.Millisecond)
							if exec.Command(wm, "-r", title, "-b", "add,above").Run() == nil {
								return
							}
						}
					}
				}()
			}
			return
		}
	}
	openPath(url)
}

func openPath(p string) { exec.Command("xdg-open", p).Start() }

func revealPath(p string) { exec.Command("xdg-open", p).Start() }

func beep() {}

func autostartFile() string { return filepath.Join(xdgConfig(), "autostart", "overcraft.desktop") }

func launchAtLogin() bool { return exists(autostartFile()) }

func setLaunchAtLogin(on bool) error {
	if !on {
		return os.Remove(autostartFile())
	}
	exe, _ := os.Executable()
	os.MkdirAll(filepath.Dir(autostartFile()), 0o755)
	return os.WriteFile(autostartFile(), []byte("[Desktop Entry]\nType=Application\nName=Overcraft\nExec=\""+exe+"\" --background\nX-GNOME-Autostart-enabled=true\n"), 0o644)
}

// registerURLScheme: overcraft:// links open this program, and Overcraft is in the menu.
func registerURLScheme() {
	exe, _ := os.Executable()
	dir := filepath.Join(os.Getenv("HOME"), ".local", "share", "applications")
	if x := os.Getenv("XDG_DATA_HOME"); x != "" {
		dir = filepath.Join(x, "applications")
	}
	os.MkdirAll(dir, 0o755)
	desktop := "[Desktop Entry]\nType=Application\nName=Overcraft\nComment=Relie les apps ArtCraft et Blender\nExec=\"" + exe + "\" %u\nTerminal=false\nCategories=Graphics;\nMimeType=x-scheme-handler/overcraft;\n"
	f := filepath.Join(dir, "overcraft.desktop")
	if old, _ := os.ReadFile(f); string(old) != desktop {
		os.WriteFile(f, []byte(desktop), 0o755)
		exec.Command("xdg-mime", "default", "overcraft.desktop", "x-scheme-handler/overcraft").Run()
		exec.Command("update-desktop-database", dir).Run()
	}
}

const osName = "Linux"
