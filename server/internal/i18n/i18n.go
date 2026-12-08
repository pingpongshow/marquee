// Package i18n gives the server's text in each person's language (USER-24), from the same
// catalogs as the web, Android and Apple apps (i18n/<tag>.json at the top of the
// repository; see scripts/i18n.mjs).
//
// The English text is the key: i18n.T(ctx, "Library scan finished"). {name} in the text is
// replaced by the value given after "name":
//
//	i18n.T(ctx, "Saved to {folder}", "folder", dir)
//	i18n.TN(ctx, "{count} file", "{count} files", n)       // {count} is n
//	i18n.TC(ctx, "theme group", "Seasons")                 // same English, other meaning
//	i18n.K("Recently added")   // marks text kept in a variable; show it with T(ctx, label)
//
// The language comes from the context: the signed-in person's choice, else the request's
// Accept-Language (see WithLanguage), else English. For text made outside a request (an
// email to someone), use For(language). Keys must be plain string literals so the script
// finds them.
package i18n

//go:generate sh -c "cp ../../../i18n/*.json catalogs/ && rm -f catalogs/keys.json"

import (
	"context"
	"embed"
	"encoding/json"
	"fmt"
	"path"
	"strconv"
	"strings"
	"sync"
)

//go:embed catalogs
var files embed.FS

// Languages are the languages the apps come in, by tag.
var Languages = []string{"en", "de", "es", "fr", "it", "nl", "pl", "pt-BR", "ru", "uk", "ja", "ko", "fil"}

type catalog struct {
	text   map[string]string
	plural map[string]map[string]string
}

var (
	mu       sync.Mutex
	catalogs = map[string]*catalog{}
)

func load(lang string) *catalog {
	mu.Lock()
	defer mu.Unlock()
	if c, ok := catalogs[lang]; ok {
		return c
	}
	c := &catalog{text: map[string]string{}, plural: map[string]map[string]string{}}
	if lang != "en" {
		if b, err := files.ReadFile(path.Join("catalogs", lang+".json")); err == nil {
			var raw map[string]json.RawMessage
			if json.Unmarshal(b, &raw) == nil {
				for k, v := range raw {
					var s string
					if json.Unmarshal(v, &s) == nil {
						c.text[k] = s
						continue
					}
					var forms map[string]string
					if json.Unmarshal(v, &forms) == nil {
						c.plural[k] = forms
					}
				}
			}
		}
	}
	catalogs[lang] = c
	return c
}

// Match returns the supported language for a tag such as de-AT, pt-PT or tl, if any.
func Match(tag string) (string, bool) {
	tag = strings.TrimSpace(tag)
	if tag == "" {
		return "", false
	}
	for _, l := range Languages {
		if strings.EqualFold(l, tag) {
			return l, true
		}
	}
	base := strings.ToLower(strings.FieldsFunc(tag, func(r rune) bool { return r == '-' || r == '_' })[0])
	if base == "tl" {
		return "fil", true
	}
	for _, l := range Languages {
		if strings.SplitN(l, "-", 2)[0] == base {
			return l, true
		}
	}
	return "", false
}

// Pick chooses a request's language: the person's choice (preferences.language), else the
// first supported language of an Accept-Language header, else English.
func Pick(choice, acceptLanguage string) string {
	if l, ok := Match(choice); ok {
		return l
	}
	for _, part := range strings.Split(acceptLanguage, ",") {
		tag := strings.TrimSpace(strings.SplitN(part, ";", 2)[0])
		if tag == "*" {
			continue
		}
		if l, ok := Match(tag); ok {
			return l
		}
	}
	return "en"
}

type ctxKey struct{}

// WithLanguage returns a context whose text is in lang.
func WithLanguage(ctx context.Context, lang string) context.Context {
	if l, ok := Match(lang); ok {
		lang = l
	} else {
		lang = "en"
	}
	return context.WithValue(ctx, ctxKey{}, lang)
}

// For is a context for text in a person's language outside a request, e.g. an email to them.
func For(lang string) context.Context { return WithLanguage(context.Background(), lang) }

// Lang is the context's language: en unless WithLanguage set another.
func Lang(ctx context.Context) string {
	if ctx != nil {
		if l, ok := ctx.Value(ctxKey{}).(string); ok {
			return l
		}
	}
	return "en"
}

// T is text in the context's language; {name} is replaced by the value after "name" in kv.
// A "context::text" key (see TC) shows its text part in English.
func T(ctx context.Context, text string, kv ...any) string {
	lang := Lang(ctx)
	if tr := load(lang).text[text]; tr != "" {
		return fill(lang, tr, kv)
	}
	if i := strings.Index(text, "::"); i > 0 {
		text = text[i+2:]
	}
	return fill(lang, text, kv)
}

// TN is text that depends on a count, with {count} replaced by n.
func TN(ctx context.Context, one, other string, n int, kv ...any) string {
	lang := Lang(ctx)
	kv = append([]any{"count", n}, kv...)
	if forms := load(lang).plural[other]; forms != nil {
		f := forms[Category(lang, n)]
		if f == "" {
			f = forms["other"]
		}
		if f != "" {
			return fill(lang, f, kv)
		}
	}
	if n == 1 {
		return fill(lang, one, kv)
	}
	return fill(lang, other, kv)
}

// TC is text whose English is the same as other text meaning something else, told apart by
// a context. The catalog key is "context::text".
func TC(ctx context.Context, context, text string, kv ...any) string {
	return T(ctx, context+"::"+text, kv...)
}

// K marks text for translation where it's kept (a variable, a table); show it with T.
func K(text string) string { return text }

// Category is the CLDR plural category of a whole number in a language.
func Category(lang string, n int) string {
	if n < 0 {
		n = -n
	}
	m10, m100 := n%10, n%100
	switch strings.SplitN(lang, "-", 2)[0] {
	case "ja", "ko":
		return "other"
	case "fr", "pt":
		if n == 0 || n == 1 {
			return "one"
		}
		return "other"
	case "fil":
		if m10 == 4 || m10 == 6 || m10 == 9 {
			return "other"
		}
		return "one"
	case "pl":
		if n == 1 {
			return "one"
		}
		if m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14) {
			return "few"
		}
		return "many"
	case "ru", "uk":
		if m10 == 1 && m100 != 11 {
			return "one"
		}
		if m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14) {
			return "few"
		}
		return "many"
	}
	if n == 1 {
		return "one"
	}
	return "other"
}

func fill(lang, s string, kv []any) string {
	if len(kv) == 0 || !strings.Contains(s, "{") {
		return s
	}
	for i := 0; i+1 < len(kv); i += 2 {
		k, _ := kv[i].(string)
		s = strings.ReplaceAll(s, "{"+k+"}", value(lang, kv[i+1]))
	}
	return s
}

func value(lang string, v any) string {
	switch x := v.(type) {
	case int:
		return Number(lang, int64(x))
	case int64:
		return Number(lang, x)
	case int32:
		return Number(lang, int64(x))
	case string:
		return x
	case fmt.Stringer:
		return x.String()
	default:
		return fmt.Sprint(v)
	}
}

// Number writes a whole number the way the language groups thousands (1,234 / 1.234 / 1 234).
func Number(lang string, n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	s = strings.TrimPrefix(s, "-")
	if len(s) <= 3 {
		if neg {
			return "-" + s
		}
		return s
	}
	sep := ","
	switch strings.SplitN(lang, "-", 2)[0] {
	case "de", "es", "it", "nl", "pt":
		sep = "."
	case "fr", "pl", "ru", "uk":
		sep = " "
	}
	if strings.SplitN(lang, "-", 2)[0] == "es" && len(s) == 4 {
		sep = "" // Spanish groups from five digits
	}
	var b strings.Builder
	if neg {
		b.WriteByte('-')
	}
	first := len(s) % 3
	if first > 0 {
		b.WriteString(s[:first])
	}
	for i := first; i < len(s); i += 3 {
		if b.Len() > 0 && !(neg && b.Len() == 1) {
			b.WriteString(sep)
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}
