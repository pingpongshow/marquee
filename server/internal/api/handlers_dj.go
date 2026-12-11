package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"marquee/internal/auth"
	"marquee/internal/dj"
	"marquee/internal/i18n"
	"marquee/internal/netclass"
)

// DJm Studio, the Mac DJ app (DJ-1…DJ-11). Everything here refuses while an admin hasn't turned the
// DJ app on, except the status, which tells the app why.

var (
	errDJDisabled   = apiErr("dj_disabled", i18n.K("The DJ app isn't turned on for this server."))
	errDJNotAllowed = apiErr("dj_not_allowed", i18n.K("You don't have permission to use the DJ app."))
	errDJRemote     = apiErr("dj_remote_not_allowed", i18n.K("Using the DJ app away from home isn't allowed for this account."))
	errAIOff        = apiErr("ai_unavailable", i18n.K("The AI service isn't available"))
)

// djAudioPrefix serves tracks' original files to the DJ app (see DJAudio).
const djAudioPrefix = "/api/v1/dj/audio/"

// djCheck is the one gate for the DJ endpoints: the DJ app is on, the caller may use it,
// and may use it from where they are. ok=false gives the 401 or 403 error to answer with.
func (h *Handlers) djCheck(ctx context.Context) (sess auth.Session, e Error, unauth bool, ok bool) {
	sess, signedIn := session(ctx)
	switch {
	case !signedIn:
		return sess, errUnauthorized, true, false
	case h.DJ == nil || !h.Settings.Get().DJ.Enabled:
		return sess, localized(ctx, errDJDisabled), false, false
	case !sess.User.DJAllowed():
		return sess, localized(ctx, errDJNotAllowed), false, false
	case requestInfo(ctx).Class == netclass.Remote && !sess.User.IsAdmin && !sess.User.Restrictions.RemoteAllowed():
		return sess, localized(ctx, errDJRemote), false, false
	}
	return sess, Error{}, false, true
}

func localized(ctx context.Context, e Error) Error {
	return Error{Code: e.Code, Message: i18n.T(ctx, e.Message)}
}

func (h *Handlers) DjStatus(ctx context.Context, _ DjStatusRequestObject) (DjStatusResponseObject, error) {
	sess, ok := session(ctx)
	if !ok {
		return DjStatus401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	enabled := h.DJ != nil && h.Settings.Get().DJ.Enabled
	out := DjStatus200JSONResponse{Enabled: enabled, Allowed: sess.User.DJAllowed()}
	switch {
	case !enabled:
		out.Error = ptr(DjDisabled)
	case !out.Allowed:
		out.Error = ptr(DjNotAllowed)
	}
	if h.DJ == nil {
		return out, nil
	}
	st := h.DJ.Status(ctx)
	out.SoundprintAvailable, out.AiAvailable, out.Running = st.SoundprintAvailable, st.AIAvailable, ptr(st.Running)
	out.Analyzed, out.Failed, out.Total, out.Unsupported = st.Analyzed, ptr(st.Failed), st.Total, ptr(st.Unsupported)
	out.Progress, out.RunTotal = nz(st.Progress), nz(st.RunTotal)
	return out, nil
}

func toAPIDJTrack(t dj.Track) DjTrack {
	out := DjTrack{Id: t.ID, Title: t.Title, Artist: t.Artist, Album: t.Album, DurationMs: t.DurationMs,
		AlbumId: nz(t.AlbumID), ArtistId: nz(t.ArtistID), FileId: nz(t.FileID), Year: nz(t.Year), ArtworkId: nz(t.ArtworkID),
		Playable: t.Playable(), Format: t.Format(), BitrateKbps: nz(t.BitrateKbps), SampleRate: nz(t.SampleRate), BitDepth: nz(t.BitDepth),
		MusicBrainzId: nz(t.MusicBrainzID), Analysis: DjTrackAnalysis(t.Analysis), Key: nz(t.Key), Camelot: nz(t.Camelot),
		Estimated: nz(t.Estimated)}
	if len(t.Genres) > 0 {
		out.Genres = ptr(append([]string{}, t.Genres...))
	}
	if t.TrackGainDb != nil {
		out.TrackGainDb = ptr(float32(*t.TrackGainDb))
	}
	if t.BPM != nil {
		out.Bpm = ptr(float32(*t.BPM))
	}
	if t.Energy != nil {
		out.Energy = ptr(float32(*t.Energy))
	}
	if out.Playable {
		out.AudioUrl = djAudioPrefix + strconv.FormatInt(t.ID, 10)
	}
	if at, err := time.Parse(time.RFC3339Nano, t.AddedAt); err == nil {
		out.AddedAt = &at
	}
	return out
}

// djTrackVersion fingerprints what the DJ app keeps of a track: its DjTrack, with the
// track's own energy measurement in place of its level among the library's tracks.
func djTrackVersion(t dj.Track) int64 {
	a := toAPIDJTrack(t)
	a.Energy = nil
	b, _ := json.Marshal(a)
	h := fnv.New32a()
	h.Write(b)
	h.Write([]byte(t.EnergySource()))
	return int64(h.Sum32())
}

// DjTrackVersions lists every track with its fingerprint, for the DJ app's copy of the
// library (DJ-3): it fetches only the tracks whose fingerprint changed.
func (h *Handlers) DjTrackVersions(ctx context.Context, _ DjTrackVersionsRequestObject) (DjTrackVersionsResponseObject, error) {
	_, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return DjTrackVersions401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return DjTrackVersions403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	list, err := h.DJ.All(ctx, itemAccess(ctx))
	if err != nil {
		return nil, internal(ctx, "djTrackVersions", err)
	}
	out := DjTrackVersions200JSONResponse{Ids: make([]int64, len(list)), Versions: make([]int64, len(list))}
	for i, t := range list {
		out.Ids[i], out.Versions[i] = t.ID, djTrackVersion(t)
	}
	return out, nil
}

func toAPIDJCues(c *dj.Cues) *DjCues {
	if c == nil {
		return nil
	}
	out := &DjCues{Cues: []DjCue{}, GridOffsetMs: ptr(float32(c.GridOffsetMs)), FileChanged: ptr(c.FileChanged)}
	if c.GridBPM != nil {
		out.GridBpm = ptr(float32(*c.GridBPM))
	}
	if c.GridDownbeatMs != nil {
		out.GridDownbeatMs = ptr(float32(*c.GridDownbeatMs))
	}
	for _, q := range c.Cues {
		out.Cues = append(out.Cues, DjCue{Slot: q.Slot, Ms: float32(q.Ms), Kind: DjCueKind(q.Kind), LengthBeats: nz(float32(q.LengthBeats)),
			Colour: nz(q.Colour), Name: nz(q.Name)})
	}
	return out
}

func splitIDs(s *string) []int64 {
	if s == nil {
		return nil
	}
	out := []int64{}
	for _, p := range strings.Split(*s, ",") {
		if id, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64); err == nil && len(out) < 1000 {
			out = append(out, id)
		}
	}
	return out
}

func f64(p *float32) float64 {
	if p == nil {
		return 0
	}
	return float64(*p)
}

func (h *Handlers) DjTracks(ctx context.Context, req DjTracksRequestObject) (DjTracksResponseObject, error) {
	_, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return DjTracks401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return DjTracks403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	p := req.Params
	q := dj.Query{Access: itemAccess(ctx), IDs: splitIDs(p.Ids), BPMMin: f64(p.BpmMin), BPMMax: f64(p.BpmMax),
		EnergyMin: f64(p.EnergyMin), EnergyMax: f64(p.EnergyMax), Playable: p.Playable, Analysed: p.Analysed}
	if p.LibraryId != nil {
		q.LibraryID = *p.LibraryId
	}
	if p.Q != nil {
		q.Text = *p.Q
	}
	if p.Camelot != nil {
		for _, c := range strings.Split(*p.Camelot, ",") {
			if c = strings.TrimSpace(c); c != "" {
				q.Camelot = append(q.Camelot, c)
			}
		}
	}
	if p.Genre != nil {
		q.Genre = *p.Genre
	}
	if p.Sort != nil {
		q.Sort = string(*p.Sort)
	}
	if p.Desc != nil {
		q.Desc = *p.Desc
	}
	if p.Limit != nil {
		q.Limit = *p.Limit
	}
	if p.Offset != nil {
		q.Offset = *p.Offset
	}
	list, total, err := h.DJ.List(ctx, q)
	if err != nil {
		return nil, internal(ctx, "djTracks", err)
	}
	out := DjTracks200JSONResponse{Items: make([]DjTrack, 0, len(list)), Total: total}
	for _, t := range list {
		out.Items = append(out.Items, toAPIDJTrack(t))
	}
	return out, nil
}

func (h *Handlers) DjTrack(ctx context.Context, req DjTrackRequestObject) (DjTrackResponseObject, error) {
	sess, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return DjTrack401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return DjTrack403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	d, err := h.DJ.Detail(ctx, itemAccess(ctx), sess.User.ID, req.ItemId)
	if errors.Is(err, dj.ErrNotFound) {
		return DjTrack404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.T(ctx, "not found")))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "djTrack", err)
	}
	// The detail is the track plus its analysis: start from the track's fields.
	var out DjTrackDetail
	b, _ := json.Marshal(toAPIDJTrack(d.Track))
	if err := json.Unmarshal(b, &out); err != nil {
		return nil, internal(ctx, "djTrack", err)
	}
	out.BpmConfidence, out.KeyConfidence = nz(float32(d.BPMConfidence)), nz(float32(d.KeyConfidence))
	if g := d.BeatGrid; g != nil {
		grid := DjBeatGrid{FirstBeatMs: float32(g.FirstBeatMs), FirstDownbeatMs: float32(g.FirstDownbeatMs), BeatsPerBar: g.BeatsPerBar}
		grid.Segments = make([]struct {
			Bpm     float32 `json:"bpm"`
			StartMs int64   `json:"startMs"`
		}, len(g.Segments))
		for i, s := range g.Segments {
			grid.Segments[i].Bpm, grid.Segments[i].StartMs = float32(s.BPM), s.StartMs
		}
		if grid.BeatsPerBar == 0 {
			grid.BeatsPerBar = 4
		}
		out.BeatGrid = &grid
	}
	if len(d.EnergyCurve) > 0 {
		out.EnergyCurve = ptr(append([]float32{}, d.EnergyCurve...))
	}
	secs := make([]DjSection, 0, len(d.Sections))
	for _, s := range d.Sections {
		secs = append(secs, DjSection{StartMs: s.StartMs, EndMs: s.EndMs, Kind: DjSectionKind(s.Kind), Bars: s.Bars})
	}
	voc := make([]DjSpan, 0, len(d.Vocals))
	for _, v := range d.Vocals {
		voc = append(voc, DjSpan{StartMs: v.StartMs, EndMs: v.EndMs})
	}
	pts := make([]DjCuePoint, 0, len(d.CuePoints))
	for _, p := range d.CuePoints {
		pts = append(pts, DjCuePoint{Ms: p.Ms, Kind: DjCuePointKind(p.Kind)})
	}
	if d.Analysis == "ready" {
		out.Sections, out.Vocals, out.CuePoints = &secs, &voc, &pts
	}
	out.Cues = toAPIDJCues(d.Cues)
	return DjTrack200JSONResponse(out), nil
}

func (h *Handlers) SaveDjCues(ctx context.Context, req SaveDjCuesRequestObject) (SaveDjCuesResponseObject, error) {
	sess, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return SaveDjCues401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return SaveDjCues403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	if req.Body == nil {
		return SaveDjCues400JSONResponse{BadRequestJSONResponse(apiErr("bad_request", i18n.T(ctx, "missing body")))}, nil
	}
	t, err := h.DJ.Get(ctx, itemAccess(ctx), req.ItemId)
	if errors.Is(err, dj.ErrNotFound) {
		return SaveDjCues404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.T(ctx, "not found")))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "saveDjCues", err)
	}
	c := dj.Cues{GridOffsetMs: f64(req.Body.GridOffsetMs)}
	if b := req.Body.GridBpm; b != nil {
		c.GridBPM = ptr(float64(*b))
	}
	if d := req.Body.GridDownbeatMs; d != nil {
		c.GridDownbeatMs = ptr(float64(*d))
	}
	for _, q := range req.Body.Cues {
		cue := dj.Cue{Slot: q.Slot, Ms: float64(q.Ms), Kind: string(q.Kind), LengthBeats: f64(q.LengthBeats)}
		if q.Colour != nil {
			cue.Colour = *q.Colour
		}
		if q.Name != nil {
			cue.Name = *q.Name
		}
		c.Cues = append(c.Cues, cue)
	}
	saved, err := h.DJ.SaveCues(ctx, sess.User.ID, t, c)
	if errors.Is(err, dj.ErrBadCues) {
		return SaveDjCues400JSONResponse{BadRequestJSONResponse(apiErr("bad_request", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "saveDjCues", err)
	}
	if saved == nil {
		saved = &dj.Cues{}
	}
	return SaveDjCues200JSONResponse(*toAPIDJCues(saved)), nil
}

func (h *Handlers) PrioritizeDjAnalysis(ctx context.Context, req PrioritizeDjAnalysisRequestObject) (PrioritizeDjAnalysisResponseObject, error) {
	_, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return PrioritizeDjAnalysis401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return PrioritizeDjAnalysis403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	if req.Body != nil {
		ids := req.Body.ItemIds
		if len(ids) > 100 {
			ids = ids[:100]
		}
		// Only tracks the caller can see.
		var visible []int64
		if list, _, err := h.DJ.List(ctx, dj.Query{Access: itemAccess(ctx), IDs: ids, Limit: 500}); err == nil {
			for _, t := range list {
				visible = append(visible, t.ID)
			}
		}
		h.DJ.Prioritize(visible)
	}
	return PrioritizeDjAnalysis202Response{}, nil
}

func toDJGoal(g *DjGoal) dj.Goal {
	var out dj.Goal
	if g == nil {
		return out
	}
	if g.Energy != nil {
		e := float64(*g.Energy)
		out.Energy = &e
	}
	if g.Direction != nil {
		out.Direction = string(*g.Direction)
	}
	out.BPMMin, out.BPMMax = f64(g.BpmMin), f64(g.BpmMax)
	if g.Genres != nil {
		out.Genres = *g.Genres
	}
	if g.Families != nil {
		for _, f := range *g.Families {
			out.Families = append(out.Families, string(f))
		}
	}
	if g.GenresOnly != nil {
		out.GenresOnly = *g.GenresOnly
	}
	if g.YearFrom != nil {
		out.YearFrom = *g.YearFrom
	}
	if g.YearTo != nil {
		out.YearTo = *g.YearTo
	}
	if g.Vocals != nil {
		out.Vocals = string(*g.Vocals)
	}
	if g.KeyChanges != nil {
		out.KeyChanges = string(*g.KeyChanges)
	}
	return out
}

func toAPIDJGoal(g dj.Goal) DjGoal {
	out := DjGoal{BpmMin: nz(float32(g.BPMMin)), BpmMax: nz(float32(g.BPMMax)), YearFrom: nz(g.YearFrom), YearTo: nz(g.YearTo)}
	if g.Energy != nil {
		out.Energy = ptr(float32(*g.Energy))
	}
	if g.Direction != "" {
		out.Direction = ptr(DjGoalDirection(g.Direction))
	}
	if len(g.Genres) > 0 {
		out.Genres = ptr(append([]string{}, g.Genres...))
	}
	if len(g.Families) > 0 {
		fs := []DjGenreFamilyId{}
		for _, f := range g.Families {
			fs = append(fs, DjGenreFamilyId(f))
		}
		out.Families = &fs
	}
	if g.GenresOnly {
		out.GenresOnly = ptr(true)
	}
	if g.Vocals != "" {
		out.Vocals = ptr(DjGoalVocals(g.Vocals))
	}
	if g.KeyChanges != "" {
		out.KeyChanges = ptr(DjGoalKeyChanges(g.KeyChanges))
	}
	return out
}

func ids(p *[]int64) []int64 {
	if p == nil {
		return nil
	}
	return *p
}

// DjGenres lists the genres the caller can see, grouped into families.
func (h *Handlers) DjGenres(ctx context.Context, _ DjGenresRequestObject) (DjGenresResponseObject, error) {
	_, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return DjGenres401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return DjGenres403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	fams, genres, err := h.DJ.Genres(ctx, itemAccess(ctx))
	if err != nil {
		return nil, err
	}
	out := DjGenres200JSONResponse{Families: []DjGenreFamily{}, Genres: []DjGenre{}}
	for _, f := range fams {
		out.Families = append(out.Families, DjGenreFamily{Id: DjGenreFamilyId(f.ID), Tracks: f.Tracks})
	}
	for _, g := range genres {
		fs := []DjGenreFamilyId{}
		for _, f := range g.Families {
			fs = append(fs, DjGenreFamilyId(f))
		}
		out.Genres = append(out.Genres, DjGenre{Name: g.Name, Tracks: g.Tracks, Families: fs})
	}
	return out, nil
}

func (h *Handlers) SuggestDjTracks(ctx context.Context, req SuggestDjTracksRequestObject) (SuggestDjTracksResponseObject, error) {
	_, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return SuggestDjTracks401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return SuggestDjTracks403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	r := dj.SuggestRequest{Access: itemAccess(ctx)}
	if b := req.Body; b != nil {
		if b.Current != nil {
			r.Current = *b.Current
		}
		r.Set, r.Recent, r.Banned, r.Goal = ids(b.Set), ids(b.Recent), ids(b.Banned), toDJGoal(b.Goal)
		r.Like, r.Avoid = ids(b.Like), ids(b.Avoid)
		r.KeyShift = b.KeyShift != nil && *b.KeyShift
		if b.CurrentShift != nil {
			r.CurrentShift = *b.CurrentShift
		}
		if b.Count != nil {
			r.Count = *b.Count
		}
	}
	list, err := h.DJ.Suggest(ctx, r)
	if err != nil {
		return nil, internal(ctx, "suggestDjTracks", err)
	}
	out := SuggestDjTracks200JSONResponse{Items: make([]DjSuggestion, 0, len(list))}
	for _, s := range list {
		item := DjSuggestion{Track: toAPIDJTrack(s.Track), Score: float32(s.Score), Reasons: s.Reasons}
		if s.KeyShift != 0 {
			item.KeyShift = &s.KeyShift
		}
		out.Items = append(out.Items, item)
	}
	return out, nil
}

func (h *Handlers) PlanDjSet(ctx context.Context, req PlanDjSetRequestObject) (PlanDjSetResponseObject, error) {
	_, e, unauth, ok := h.djCheck(ctx)
	if !ok {
		if unauth {
			return PlanDjSet401JSONResponse{UnauthorizedJSONResponse(e)}, nil
		}
		return PlanDjSet403JSONResponse{ForbiddenJSONResponse(e)}, nil
	}
	if req.Body == nil || strings.TrimSpace(req.Body.Text) == "" {
		return PlanDjSet503JSONResponse(localized(ctx, errAIOff)), nil
	}
	r := dj.PlanRequest{Access: itemAccess(ctx), Text: req.Body.Text, Set: ids(req.Body.Set)}
	if req.Body.PlayedMinutes != nil {
		r.PlayedMinutes = *req.Body.PlayedMinutes
	}
	p, err := h.DJ.Plan(ctx, r)
	if errors.Is(err, dj.ErrAIUnavailable) {
		return PlanDjSet503JSONResponse(localized(ctx, errAIOff)), nil
	}
	if err != nil {
		return nil, internal(ctx, "planDjSet", err)
	}
	out := PlanDjSet200JSONResponse{DurationMinutes: p.DurationMinutes, Goal: toAPIDJGoal(p.Goal), Explanation: p.Explanation}
	for _, a := range p.Arc {
		out.Arc = append(out.Arc, struct {
			Energy float32 `json:"energy"`
			Minute int     `json:"minute"`
		}{float32(a.Energy), a.Minute})
	}
	return out, nil
}

func (h *Handlers) DeleteDjData(ctx context.Context, req DeleteDjDataRequestObject) (DeleteDjDataResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return DeleteDjData401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return DeleteDjData403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	if h.DJ == nil {
		return DeleteDjData204Response{}, nil
	}
	if req.Params.Analysis == nil || *req.Params.Analysis {
		if err := h.DJ.DeleteAnalysis(ctx); err != nil {
			return nil, internal(ctx, "deleteDjData", err)
		}
	}
	if req.Params.Cues != nil && *req.Params.Cues {
		if err := h.DJ.DeleteCues(ctx); err != nil {
			return nil, internal(ctx, "deleteDjData", err)
		}
	}
	return DeleteDjData204Response{}, nil
}

// DJAudio serves a track's original file, byte for byte, with HTTP Range, under
// /api/v1/dj/audio/<item>: the DJ app downloads whole tracks to play them. Formats macOS
// can't decode are refused (415), never converted.
func (h *Handlers) DJAudio() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		_, e, unauth, ok := h.djCheck(ctx)
		if !ok {
			status := http.StatusForbidden
			if unauth {
				status = http.StatusUnauthorized
			}
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(status)
			json.NewEncoder(w).Encode(e)
			return
		}
		id, err := strconv.ParseInt(strings.TrimPrefix(r.URL.Path, djAudioPrefix), 10, 64)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		t, err := h.DJ.Get(ctx, itemAccess(ctx), id)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		if !t.Playable() {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusUnsupportedMediaType)
			json.NewEncoder(w).Encode(apiErr("dj_unsupported_format", i18n.T(ctx, "The DJ app can't play {format} files.", "format", t.Format())))
			return
		}
		_, path, _, err := h.originalFile(ctx, id, t.FileID)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		f, err := os.Open(path)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		defer f.Close()
		st, err := f.Stat()
		if err != nil {
			http.Error(w, "unreadable", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", audioType(t.Container))
		w.Header().Set("Cache-Control", "private, max-age=86400")
		w.Header().Set("X-Marquee-File-Id", fmt.Sprint(t.FileID))
		http.ServeContent(w, r, "", st.ModTime(), f)
	})
}

func audioType(container string) string {
	switch container {
	case "mp3":
		return "audio/mpeg"
	case "mp4", "m4a":
		return "audio/mp4"
	case "flac":
		return "audio/flac"
	case "wav":
		return "audio/wav"
	case "aiff":
		return "audio/aiff"
	}
	return "application/octet-stream"
}
