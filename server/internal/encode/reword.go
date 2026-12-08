package encode

import (
	"context"
	"regexp"
	"strings"
	"sync"

	"marquee/internal/i18n"
)

// Reword shows text kept in English (a job's error, a file's check result) in ctx's
// language (USER-24). When the text was made from one of templates (i18n keys marked with
// i18n.K, with {placeholders}), the values are read back from it and translated in turn (an
// error inside an error); other text is translated as it is, so fixed text still is.
func Reword(ctx context.Context, s string, templates []string) string {
	return reword(ctx, s, templates, 0)
}

func reword(ctx context.Context, s string, templates []string, depth int) string {
	if s == "" || depth > 4 {
		return s
	}
	for _, t := range templates {
		re, names := pattern(t)
		m := re.FindStringSubmatch(s)
		if m == nil {
			continue
		}
		kv := make([]any, 0, 2*len(names))
		for i, n := range names {
			kv = append(kv, n, reword(ctx, m[i+1], templates, depth+1))
		}
		return i18n.T(ctx, t, kv...)
	}
	return i18n.T(ctx, s)
}

type compiled struct {
	re    *regexp.Regexp
	names []string
}

var (
	patternsMu sync.Mutex
	patterns   = map[string]compiled{}
	braces     = regexp.MustCompile(`\{([A-Za-z]+)\}`)
)

// pattern is the regular expression that reads a template's values back from its text.
func pattern(t string) (*regexp.Regexp, []string) {
	patternsMu.Lock()
	defer patternsMu.Unlock()
	if c, ok := patterns[t]; ok {
		return c.re, c.names
	}
	var b strings.Builder
	var names []string
	b.WriteString(`^`)
	last := 0
	for _, loc := range braces.FindAllStringSubmatchIndex(t, -1) {
		b.WriteString(regexp.QuoteMeta(t[last:loc[0]]))
		b.WriteString(`(.*?)`)
		names = append(names, t[loc[2]:loc[3]])
		last = loc[1]
	}
	b.WriteString(regexp.QuoteMeta(t[last:]))
	b.WriteString(`$`)
	c := compiled{regexp.MustCompile(`(?s)` + b.String()), names}
	patterns[t] = c
	return c.re, c.names
}
