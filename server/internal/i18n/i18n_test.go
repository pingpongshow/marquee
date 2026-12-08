package i18n

import (
	"context"
	"testing"
)

func TestPickAndText(t *testing.T) {
	if got := Pick("", "de-AT,de;q=0.9,en;q=0.8"); got != "de" {
		t.Fatalf("Accept-Language: got %q", got)
	}
	if got := Pick("ja", "de"); got != "ja" {
		t.Fatalf("the person's choice should win: got %q", got)
	}
	if got := Pick("", "tl-PH"); got != "fil" {
		t.Fatalf("tl is Tagalog: got %q", got)
	}
	if got := Pick("", "zh-CN"); got != "en" {
		t.Fatalf("unsupported: got %q", got)
	}
	ctx := context.Background()
	if got := T(ctx, "Saved to {folder}", "folder", "Anime"); got != "Saved to Anime" {
		t.Fatal(got)
	}
	if got := TN(ctx, "{count} file", "{count} files", 1); got != "1 file" {
		t.Fatal(got)
	}
	if got := TN(ctx, "{count} file", "{count} files", 1234); got != "1,234 files" {
		t.Fatal(got)
	}
	if got := TC(ctx, "theme group", "Seasons"); got != "Seasons" {
		t.Fatal(got)
	}
	if got := T(WithLanguage(ctx, "de"), "{count} items", "count", 1234567); got != "1.234.567 items" && got != "{count} items" {
		t.Fatal(got)
	}
	for n, want := range map[int]string{1: "one", 2: "few", 5: "many", 12: "many", 22: "few", 21: "one", 111: "many"} {
		if got := Category("ru", n); got != want {
			t.Errorf("ru %d: got %s want %s", n, got, want)
		}
	}
	if Category("pl", 21) != "many" || Category("pl", 22) != "few" || Category("fil", 4) != "other" || Category("fil", 3) != "one" {
		t.Error("plural rules")
	}
	if Number("fr", 1234) != "1 234" || Number("es", 1234) != "1234" || Number("es", 12345) != "12.345" || Number("en", -1234) != "-1,234" {
		t.Errorf("numbers: %q %q %q %q", Number("fr", 1234), Number("es", 1234), Number("es", 12345), Number("en", -1234))
	}
}
