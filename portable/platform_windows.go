//go:build windows

// platform_windows.go: what differs on Windows.
package main

import (
	"encoding/csv"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	user32                    = syscall.NewLazyDLL("user32.dll")
	kernel32                  = syscall.NewLazyDLL("kernel32.dll")
	procGetForegroundWindow   = user32.NewProc("GetForegroundWindow")
	procGetWindowThreadProcID = user32.NewProc("GetWindowThreadProcessId")
	procFindWindowW           = user32.NewProc("FindWindowW")
	procSetWindowPos          = user32.NewProc("SetWindowPos")
	procMessageBeep           = user32.NewProc("MessageBeep")
	procOpenProcess           = kernel32.NewProc("OpenProcess")
	procQueryFullImageName    = kernel32.NewProc("QueryFullProcessImageNameW")
	procCloseHandle           = kernel32.NewProc("CloseHandle")
)

func hideWindow(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000} // CREATE_NO_WINDOW
}

func quiet(name string, args ...string) *exec.Cmd {
	c := exec.Command(name, args...)
	hideWindow(c)
	return c
}

// runningApps: lower-case program names (without .exe) of the running processes.
func runningApps() map[string]bool {
	out := map[string]bool{}
	b, err := quiet("tasklist", "/fo", "csv", "/nh").Output()
	if err != nil {
		return out
	}
	rows, _ := csv.NewReader(strings.NewReader(string(b))).ReadAll()
	for _, r := range rows {
		if len(r) > 0 {
			out[strings.TrimSuffix(strings.ToLower(r[0]), ".exe")] = true
		}
	}
	return out
}

// frontApp: the program of the window in front.
func frontApp() string {
	hwnd, _, _ := procGetForegroundWindow.Call()
	if hwnd == 0 {
		return ""
	}
	var pid uint32
	procGetWindowThreadProcID.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	h, _, _ := procOpenProcess.Call(0x1000, 0, uintptr(pid)) // PROCESS_QUERY_LIMITED_INFORMATION
	if h == 0 {
		return ""
	}
	defer procCloseHandle.Call(h)
	buf := make([]uint16, 1024)
	n := uint32(len(buf))
	r, _, _ := procQueryFullImageName.Call(h, 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&n)))
	if r == 0 {
		return ""
	}
	return strings.TrimSuffix(filepath.Base(syscall.UTF16ToString(buf[:n])), ".exe")
}

// regValue reads one registry value with reg.exe (no extra libraries).
func regValue(keyPath, name string) string {
	args := []string{"query", keyPath}
	if name == "" {
		args = append(args, "/ve")
	} else {
		args = append(args, "/v", name)
	}
	b, err := quiet("reg", args...).Output()
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(b), "\n") {
		f := strings.Fields(line)
		if len(f) >= 3 && strings.HasPrefix(f[1], "REG_") {
			i := strings.Index(line, f[1]) + len(f[1])
			return strings.TrimSpace(line[i:])
		}
	}
	return ""
}

// appExe: an ArtCraft app's program (MSI: "<Product> (Craft Apps)" in the uninstall list).
func appExe(app string) string {
	exe := strings.ToLower(app) + ".exe"
	var dirs []string
	for _, root := range []string{`HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall`,
		`HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall`,
		`HKLM\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall`} {
		b, err := quiet("reg", "query", root, "/s", "/v", "InstallLocation").Output()
		if err != nil {
			continue
		}
		for _, line := range strings.Split(string(b), "\n") {
			if i := strings.Index(line, "REG_SZ"); i >= 0 {
				if d := strings.TrimSpace(line[i+6:]); strings.Contains(strings.ToLower(d), strings.ToLower(app)) {
					dirs = append(dirs, d)
				}
			}
		}
	}
	for _, pf := range []string{os.Getenv("ProgramFiles"), os.Getenv("ProgramW6432"), os.Getenv("LOCALAPPDATA") + `\Programs`} {
		if pf != "" {
			dirs = append(dirs, filepath.Join(pf, app), filepath.Join(pf, "Craft Apps", app))
		}
	}
	for _, d := range dirs {
		for _, p := range []string{filepath.Join(d, exe), filepath.Join(d, "bin", exe)} {
			if exists(p) {
				return p
			}
		}
	}
	if p, err := exec.LookPath(exe); err == nil {
		return p
	}
	return ""
}

// openApp opens an app with its control port (and a file to open, or "").
func openApp(app string, port int, file string) error {
	exe := appExe(app)
	if exe == "" {
		return oc("%s introuvable : installe-le (MSI ArtCraft) puis réessaie.", app)
	}
	args := appArgs(app, port)
	if file != "" {
		args = append(args, file)
	}
	c := exec.Command(exe, args...)
	c.Dir = filepath.Dir(exe)
	return c.Start()
}

func openBlenderApp() error {
	exe := blenderExe()
	if exe == "" {
		return oc("Blender introuvable.")
	}
	return exec.Command(exe).Start()
}

// setUserEnv: the user's environment variables ("" removes one), for apps started from the
// Start menu or the desktop. setx tells Windows; only changed values are written.
func setUserEnv(vars map[string]string) {
	for k, v := range vars {
		if regValue(`HKCU\Environment`, k) == v {
			continue
		}
		if v == "" {
			quiet("reg", "delete", `HKCU\Environment`, "/v", k, "/f").Run()
		} else {
			quiet("setx", k, v).Run()
		}
	}
}

func browserPath() string {
	for _, p := range []string{
		os.Getenv("ProgramFiles(x86)") + `\Microsoft\Edge\Application\msedge.exe`,
		os.Getenv("ProgramFiles") + `\Microsoft\Edge\Application\msedge.exe`,
		os.Getenv("ProgramFiles") + `\Google\Chrome\Application\chrome.exe`,
		os.Getenv("LOCALAPPDATA") + `\Google\Chrome\Application\chrome.exe`,
	} {
		if exists(p) {
			return p
		}
	}
	return ""
}

// openWindow: an Overcraft page in its own window (Edge or Chrome "app" window), kept above the
// other windows when onTop.
func openWindow(url, title string, w, h int, onTop bool) {
	if b := browserPath(); b != "" {
		exec.Command(b, "--app="+url, "--user-data-dir="+Paths.BrowserDir, "--no-first-run",
			"--window-size="+itoa(w)+","+itoa(h)).Start()
		if onTop {
			go keepOnTop(title)
		}
		return
	}
	openPath(url)
}

func keepOnTop(title string) {
	t, _ := syscall.UTF16PtrFromString(title)
	for i := 0; i < 40; i++ {
		if hwnd, _, _ := procFindWindowW.Call(0, uintptr(unsafe.Pointer(t))); hwnd != 0 {
			procSetWindowPos.Call(hwnd, ^uintptr(0), 0, 0, 0, 0, 0x0001|0x0002|0x0010) // HWND_TOPMOST, NOSIZE|NOMOVE|NOACTIVATE
			return
		}
		time.Sleep(250 * time.Millisecond)
	}
}

func openPath(p string) { quiet("rundll32", "url.dll,FileProtocolHandler", p).Start() }

func revealPath(p string) { exec.Command("explorer", p).Start() }

func beep() { procMessageBeep.Call(0) }

const runKey = `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`

func launchAtLogin() bool { return regValue(runKey, "Overcraft") != "" }

func setLaunchAtLogin(on bool) error {
	if !on {
		return quiet("reg", "delete", runKey, "/v", "Overcraft", "/f").Run()
	}
	exe, _ := os.Executable()
	return quiet("reg", "add", runKey, "/v", "Overcraft", "/t", "REG_SZ", "/d", `"`+exe+`" --background`, "/f").Run()
}

// registerURLScheme: overcraft:// links open this program (for the apps' panels).
func registerURLScheme() {
	exe, _ := os.Executable()
	base := `HKCU\Software\Classes\overcraft`
	quiet("reg", "add", base, "/ve", "/d", "URL:Overcraft", "/f").Run()
	quiet("reg", "add", base, "/v", "URL Protocol", "/d", "", "/f").Run()
	quiet("reg", "add", base+`\shell\open\command`, "/ve", "/d", `"`+exe+`" "%1"`, "/f").Run()
}

const osName = "Windows"
