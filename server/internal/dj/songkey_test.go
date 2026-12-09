package dj

import (
	"context"
	"testing"

	"marquee/internal/items"
	"marquee/internal/soundprint"
)

// The same cases as the DJ app's SongKeyTests: both sides must agree on what a song is.
func TestSongKey(t *testing.T) {
	same := [][4]string{
		{"I'm Not Moving (2015 Remaster)", "Phil Collins", "I'm Not Moving", "Phil Collins"},
		{"Emotional Rescue (Remastered 2009)", "The Rolling Stones", "Emotional Rescue - 2009 Remaster", "Rolling Stones"},
		{"One On One", "Daryl Hall & John Oates", "One on One", "Various Artists"},
		{"I Can’t Go for That (No Can Do)", "Daryl Hall & John Oates", "I Can't Go for That (No Can Do)", "Daryl Hall & John Oates"},
		{"if you where me(Original Mix)", "Till von Sein", "If You Where Me", "Till von Sein"},
		{"Pop Muzik (12 Inch Version)", "M / Robin Scott", "Pop Muzik", "M"},
		{"Sunshine - Radio Edit", "Flight Facilities", "Sunshine", "Flight Facilities feat. Reggie Watts"},
		{"Black Hole Sun", "Soundgarden", "Black Hole Sun [Live]", "Soundgarden"},
		{"Hymne à l'amour", "Édith Piaf", "Hymne a l'Amour", "Edith Piaf"},
	}
	different := [][4]string{
		{"Impossible", "Röyksopp", "Impossible", "James Arthur"},
		{"Summertime", "Louis Armstrong", "Summertime", "DJ Jazzy Jeff & The Fresh Prince"},
		{"Blaze (Through the Night Mix)", "Booka Shade", "Blaze (Kölsch Remix)", "Booka Shade"},
		{"Turning Stones", "CamelPhat", "Turning Stones (Part 2)", "CamelPhat"},
		{"Professional", "The Weeknd", "Professionals", "The Weeknd"},
	}
	for _, c := range same {
		s := newSongSet()
		s.add(newSongKey(c[0], c[1]))
		if !s.has(newSongKey(c[2], c[3])) {
			t.Errorf("%q by %q should be the same song as %q by %q", c[0], c[1], c[2], c[3])
		}
	}
	for _, c := range different {
		s := newSongSet()
		s.add(newSongKey(c[0], c[1]))
		if s.has(newSongKey(c[2], c[3])) {
			t.Errorf("%q by %q shouldn't be the same song as %q by %q", c[0], c[1], c[2], c[3])
		}
	}
}

// Another file of a song the set has had (here a remaster) isn't suggested.
func TestSuggestLeavesOutCopies(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	srv := fakeSoundprint(t)
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return true }}
	if _, err := s.Analyze(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Exec(`UPDATE items SET title = CASE id WHEN 2 THEN 'Song (2015 Remaster)' ELSE 'Song' END, artist_credit = 'B' WHERE id IN (2, 4)`); err != nil {
		t.Fatal(err)
	}
	suggested := func(set []int64) map[int64]bool {
		got, err := s.Suggest(ctx, SuggestRequest{Access: items.Access{LibraryIDs: []int64{1}}, Current: 1, Set: set, Count: 10})
		if err != nil {
			t.Fatal(err)
		}
		m := map[int64]bool{}
		for _, g := range got {
			m[g.Track.ID] = true
		}
		return m
	}
	if m := suggested([]int64{1}); !m[2] || !m[4] {
		t.Fatalf("before either played, both should be offered: %v", m)
	}
	if m := suggested([]int64{1, 2}); m[4] {
		t.Error("the remaster's original was suggested after the remaster played")
	}
}
