// control.go: one request on an app's control channel: TCP on 127.0.0.1, one JSON object per line.
package main

import (
	"bufio"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"strings"
	"time"
)

const (
	PortVectorCraft = 7979
	PortEffectCraft = 9877
	PortFigCraft    = 7981
	PortDesignCraft = 7983
	PortPhotoCraft  = 7985
	PortBlender     = 7987
	PortUI          = 7989 // Overcraft's own pages (Setup, palette), on this computer only
)

type lineConn struct {
	c   net.Conn
	r   *bufio.Reader
	app string
}

func (l *lineConn) request(method string, params M) (any, error) {
	msg, _ := json.Marshal(M{"id": 1, "method": method, "params": params})
	msg = append(msg, '\n')
	if _, err := l.c.Write(msg); err != nil {
		return nil, oc("%s : envoi interrompu", l.app)
	}
	line, err := l.r.ReadBytes('\n')
	if err != nil {
		return nil, oc("%s : réponse interrompue", l.app)
	}
	var obj M
	if json.Unmarshal(line, &obj) != nil {
		return nil, oc("%s : réponse illisible", l.app)
	}
	if obj["ok"] != true {
		e := str(obj["error"])
		if e == "" {
			e = "erreur inconnue"
		}
		return nil, oc("%s : %s", l.app, e)
	}
	return obj["result"], nil
}

// call sends one request; timeout in seconds.
func call(port int, app, method string, params M, timeout int) (any, error) {
	if params == nil {
		params = M{}
	}
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 2*time.Second)
	if err != nil {
		return nil, oc("%s n'est pas ouvert avec Overcraft (port %d fermé).", app, port)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(time.Duration(timeout) * time.Second))
	l := &lineConn{c: c, r: bufio.NewReaderSize(c, 1<<20), app: app}
	if port == PortPhotoCraft {
		if err := l.authenticate(); err != nil {
			return nil, err
		}
	}
	return l.request(method, params)
}

func isOpen(port int) bool {
	_, err := call(port, "", "engine.commands", nil, 2)
	return err == nil
}

func execOn(port int, app, command string, params M, timeout int) (any, error) {
	if params == nil {
		params = M{}
	}
	return call(port, app, "engine.execute", M{"command": command, "params": params}, timeout)
}

func vc(command string, params M) (any, error) {
	return execOn(PortVectorCraft, "VectorCraft", command, params, 30)
}
func ec(command string, params M) (any, error) {
	return execOn(PortEffectCraft, "EffectCraft", command, params, 120)
}

// PhotoCraft's challenge authentication: the token never leaves this computer's file, and the
// server proves it holds it before Overcraft answers.
func (l *lineConn) authenticate() error {
	raw, err := os.ReadFile(Paths.PCToken)
	token := strings.ToLower(strings.TrimSpace(string(raw)))
	if err != nil || token == "" {
		return oc("PhotoCraft : jeton absent (relance PhotoCraft après avoir coché Connecter PhotoCraft).")
	}
	nonce := make([]byte, 32)
	rand.Read(nonce)
	client := hex.EncodeToString(nonce)
	r, err := l.request("auth.challenge", M{"clientNonce": client})
	if err != nil {
		return err
	}
	server, proof := str(mp(r)["serverNonce"]), str(mp(r)["serverProof"])
	if server == "" || proof == "" {
		return oc("PhotoCraft : défi d'authentification invalide")
	}
	mac := func(label string) string {
		h := hmac.New(sha256.New, []byte(token))
		h.Write([]byte(label + "\n" + client + "\n" + server))
		return hex.EncodeToString(h.Sum(nil))
	}
	if mac("photocraft-control-v1 server") != strings.ToLower(proof) {
		return oc("PhotoCraft : le serveur n'a pas prouvé qu'il détient le jeton (rien n'a été envoyé).")
	}
	_, err = l.request("auth", M{"proof": mac("photocraft-control-v1 client")})
	return err
}
