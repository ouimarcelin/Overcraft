// util.go: small helpers for the loosely typed JSON the apps speak.
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"strconv"
	"strings"
)

type M = map[string]any

// OCError is an error shown to the person as it is (French, like the Mac app).
type OCError struct{ msg string }

func (e OCError) Error() string        { return e.msg }
func oc(format string, a ...any) error { return OCError{fmt.Sprintf(format, a...)} }

func num(v any) (float64, bool) {
	switch x := v.(type) {
	case float64:
		return x, true
	case float32:
		return float64(x), true
	case int:
		return float64(x), true
	case int64:
		return float64(x), true
	case json.Number:
		f, err := x.Float64()
		return f, err == nil
	}
	return 0, false
}

func numOr(v any, d float64) float64 {
	if f, ok := num(v); ok {
		return f
	}
	return d
}

func str(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}

func mp(v any) M {
	if m, ok := v.(map[string]any); ok {
		return m
	}
	return M{}
}

func arr(v any) []any {
	if a, ok := v.([]any); ok {
		return a
	}
	return nil
}

func maps(v any) []M {
	var out []M
	for _, x := range arr(v) {
		if m, ok := x.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func boolOr(v any, d bool) bool {
	if b, ok := v.(bool); ok {
		return b
	}
	return d
}

// key turns any id into the string the apps' ids compare as.
func key(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case float64:
		if x == math.Trunc(x) {
			return strconv.FormatInt(int64(x), 10)
		}
		return strconv.FormatFloat(x, 'f', -1, 64)
	case nil:
		return ""
	}
	return fmt.Sprint(v)
}

func plural(n int, s string) string {
	if n > 1 {
		return s
	}
	return ""
}

// fmtNum: up to 3 decimals, no trailing zeros ("-0" → "0").
func fmtNum(v float64) string {
	s := strconv.FormatFloat(v, 'f', 3, 64)
	if strings.Contains(s, ".") {
		s = strings.TrimRight(strings.TrimRight(s, "0"), ".")
	}
	if s == "-0" {
		return "0"
	}
	return s
}

func xmlEsc(s string) string {
	r := strings.NewReplacer("&", "&amp;", "\"", "&quot;", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

func jsonString(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}
