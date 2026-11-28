// Overcraft (Windows, Linux): relays shapes between the ArtCraft apps (VectorCraft, FigCraft,
// DesignCraft, PhotoCraft), EffectCraft and Blender. The Mac version is the native Overcraft.app;
// this program does the same work, with its Setup window and palette as local pages.
//
//	overcraft                 starts (or, already running, opens Setup)
//	overcraft --background    starts without opening Setup (launch at login)
//	overcraft overcraft://…   a link from an app's panel (palette, action/<id>, install/<app>, setup)
package main

import (
	"bytes"
	"crypto/rand"
	"embed"
	"encoding/hex"
	"fmt"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

//go:embed all:res
var resFS embed.FS

const Version = "1.0.0"

func itoa(i int) string { return strconv.Itoa(i) }

func main() {
	background, link := false, ""
	for _, a := range os.Args[1:] {
		switch {
		case a == "--background":
			background = true
		case strings.HasPrefix(a, "overcraft:"):
			link = a
		}
	}
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", PortUI))
	if err != nil { // already running: hand it the link (or "show Setup") and leave
		if link == "" && !background {
			link = "overcraft://setup"
		}
		if link != "" {
			remote(link)
		}
		return
	}
	os.MkdirAll(Paths.Overcraft, 0o755)
	buf := make([]byte, 16)
	rand.Read(buf)
	uiToken = hex.EncodeToString(buf)
	os.WriteFile(tokenPath(), []byte(uiToken), 0o600)
	registerURLScheme()
	engine.start()
	go func() {
		time.Sleep(300 * time.Millisecond)
		switch {
		case link != "":
			handleURL(link)
		case !background:
			openSetup("")
		}
		if prefBool("paletteOpen", false) {
			openPalette()
		}
	}()
	http.Serve(ln, uiHandler())
}

// remote passes a link to the Overcraft already running.
func remote(link string) {
	tok, err := os.ReadFile(tokenPath())
	if err != nil {
		return
	}
	req, _ := http.NewRequest("POST", fmt.Sprintf("http://127.0.0.1:%d/api/do", PortUI),
		bytes.NewBufferString(jsonString(M{"op": "url", "url": link})))
	req.Header.Set("X-Overcraft", strings.TrimSpace(string(tok)))
	req.Header.Set("Content-Type", "application/json")
	if r, err := http.DefaultClient.Do(req); err == nil {
		r.Body.Close()
	}
}

// handleURL: overcraft://palette, push, separate, action/<id>, visibility, install/<app>, setup[/<page>].
func handleURL(link string) {
	rest := strings.TrimPrefix(strings.TrimPrefix(link, "overcraft://"), "overcraft:")
	parts := strings.Split(strings.Trim(rest, "/"), "/")
	arg := ""
	if len(parts) > 1 {
		arg = parts[1]
	}
	switch parts[0] {
	case "palette":
		openPalette()
	case "push":
		engine.run("push")
	case "separate":
		engine.run("split")
	case "action":
		if arg != "" {
			engine.run(arg)
		}
	case "visibility":
		go engine.saveVisibility(map[string][]string{})
	case "install":
		go doInstall(arg, true)
	case "setup":
		openSetup(arg)
	}
}
