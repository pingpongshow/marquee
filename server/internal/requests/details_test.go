package requests

import (
	"encoding/json"
	"slices"
	"testing"
)

func TestToDetails(t *testing.T) {
	var movie DetailsRaw
	if err := json.Unmarshal([]byte(`{"tagline":"Hold on.","runtime":132,"releaseDate":"1988-07-15","status":"Released",
		"genres":[{"id":28,"name":"Action"},{"id":53,"name":"Thriller"}],
		"credits":{"cast":[{"name":"Bruce Willis","character":"John McClane"},{"name":"Alan Rickman","character":"Hans Gruber"}],
		"crew":[{"name":"John McTiernan","job":"Director"},{"name":"Jan de Bont","job":"Director of Photography"}]},
		"releases":{"results":[{"iso_3166_1":"DE","release_dates":[{"certification":"16"}]},{"iso_3166_1":"US","release_dates":[{"certification":""},{"certification":"R"}]}]}}`), &movie); err != nil {
		t.Fatal(err)
	}
	d := toDetails(movie, false)
	if d.Runtime != 132 || d.Certification != "R" || !slices.Equal(d.Creators, []string{"John McTiernan"}) ||
		!slices.Equal(d.Genres, []string{"Action", "Thriller"}) || len(d.Cast) != 2 || d.Cast[1].Character != "Hans Gruber" || d.ReleaseDate != "1988-07-15" {
		t.Fatalf("movie: %+v", d)
	}

	var show DetailsRaw
	if err := json.Unmarshal([]byte(`{"episodeRunTime":[47,50],"firstAirDate":"2008-01-20","status":"Ended","numberOfSeasons":5,"numberOfEpisodes":62,
		"networks":[{"name":"AMC"}],"createdBy":[{"name":"Vince Gilligan"}],
		"contentRatings":{"results":[{"iso_3166_1":"GB","rating":"15"}]}}`), &show); err != nil {
		t.Fatal(err)
	}
	d = toDetails(show, true)
	if d.Runtime != 47 || d.Certification != "15" || d.Network != "AMC" || d.Seasons != 5 || d.Episodes != 62 ||
		!slices.Equal(d.Creators, []string{"Vince Gilligan"}) || d.ReleaseDate != "2008-01-20" {
		t.Fatalf("show: %+v", d)
	}
}
