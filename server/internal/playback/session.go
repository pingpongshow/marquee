package playback

import (
	"cmp"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"marquee/internal/i18n"
	"marquee/internal/plays"
	"marquee/internal/settings"
)

var (
	ErrNoMedia        = errors.New(i18n.K("this item has no playable file"))
	ErrUnavailable    = errors.New(i18n.K("the file for this item is unavailable"))
	ErrBusy           = errors.New(i18n.K("the server is already running its maximum number of transcodes"))
	ErrRemoteDisabled = errors.New(i18n.K("your account isn't allowed to stream away from home"))
	ErrNoSession      = errors.New(i18n.K("playback session not found"))
)

// Request starts a session.
type Request struct {
	UserID, DeviceID int64
	UserName         string
	DeviceName       string
	ItemID           int64
	FileID           int64 // 0 = best file
	Preload          bool  // gapless: don't end the device's current session yet
	AudioStreamID    int64 // 0 = automatic
	SubtitleStreamID int64 // 0 = automatic (forced/preferred), -1 = off
	StartMS          int64 // -1 = resume position
	Profile          DeviceProfile
	Remote           bool
	ClientIP         string
	Quality          QualityInputs
	UserAudioLang    string
	UserSubLang      string
	UserSubMode      string // off, forced, foreign, always
	RemoteAllowed    bool
	// Timing offsets (PLAY-17), in ms: positive shows subtitles / plays audio later. Nil uses
	// what this user last chose for the file; a value given is remembered for next time.
	SubtitleOffsetMS, AudioOffsetMS *int
	// SubtitleStyle is how this person wants text subtitles to look (PLAY-20), for burn-in.
	SubtitleStyle SubtitleStyle
	// NightMode converts the audio with a dialogue boost and compression (video only).
	NightMode bool
	// Context is what the play was started from (a mix, a station…), for the music playlist
	// statistics; "" when not from one.
	Context string
	// SampleRate has ConvertAudio resample a song to this rate; 0 keeps the original's.
	SampleRate int
}

// Session is an active playback.
type Session struct {
	Plan []float64 // HLS segment start times (seconds)
	// Volume levelling for music (MUSIC-9), in dB; nil when unknown.
	TrackGainDB, AlbumGainDB, Peak *float64
	// TextSubs are the file's text subtitles, offered as WebVTT renditions to clients that
	// need subtitles inside HLS (HLSSubs).
	TextSubs         []SubtitleRendition
	HLSSubs          bool
	ID               string
	UserID           int64
	UserName         string
	DeviceID         int64
	DeviceName       string
	ItemID           int64
	ItemType         string
	Extra            string // the item's extra type (trailer, …); "" for a main title
	Title            string
	FileID           int64
	Path             string
	Media            Media
	AudioStreamID    int64
	SubtitleStreamID int64
	SubtitleCodec    string
	SubtitleOffsetMS int // PLAY-17: applied to the subtitle sidecar, renditions and burn-in
	AudioOffsetMS    int // PLAY-17: applied when repackaging or transcoding
	Decision         Decision
	LimitKbps        int
	LimitReason      string
	StartMS          int64
	Remote           bool
	ClientIP         string
	StartedAt        time.Time
	// External is a remote file that isn't a library item (movies on demand): no history,
	// watch state or webhooks here; its owner keeps progress.
	External bool
	// StandIn: an External session playing a film's copy on demand in place of the library
	// item ItemID (whose files have no audio in the person's language). It counts as the
	// item's: history, watch state and webhooks as for a library session.
	StandIn bool
	// VODMovieID is the film on demand a StandIn session plays.
	VODMovieID int64
	// Tracks are an External session's audio and subtitle tracks, and the ones playing.
	Tracks *ExternalTracks

	mu         sync.Mutex
	suspended  bool                // External: idle, FFmpeg ended until the viewer comes back
	redact     func(string) string // External: cleans messages that may name the link
	lastActive time.Time
	positionMS int64
	state      string
	watched    bool
	started    bool // has reported playing (for webhooks)
	preload    bool // prepared for gapless playback; not yet playing
	historyID  int64
	transcoder *Transcoder
	rungs      []Rung // lower ABR variants of a remote transcode
	// The tracks last remembered from the player's reports (RememberChoice), so a report
	// that repeats them writes nothing.
	rememberedAudio, rememberedSub int64
}

// Snapshot is a copy of a session's live state.
type Snapshot struct {
	PositionMS int64
	State      string
	LastActive time.Time
	Encoder    string
	Throttled  bool
}

func (s *Session) Snapshot() Snapshot {
	s.mu.Lock()
	defer s.mu.Unlock()
	snap := Snapshot{PositionMS: s.positionMS, State: s.state, LastActive: s.lastActive}
	if s.transcoder != nil {
		snap.Encoder = s.transcoder.Encoder()
	}
	return snap
}

// position is the last reported playback position.
func (s *Session) position() int64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.positionMS
}

// playhead returns the Transcoder.Playhead for this session: the plan segment at the
// reported position.
func (s *Session) playhead(plan []float64) func() int {
	return func() int { return segmentFor(plan, float64(s.position())/1000) }
}

func (s *Session) touch() {
	s.mu.Lock()
	s.lastActive = time.Now()
	s.suspended = false
	s.mu.Unlock()
}

func (s *Session) isSuspended() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.suspended
}

// Transcoder returns the session's transcoder, or nil for direct play.
func (s *Session) Transcoder() *Transcoder { return s.transcoder }

// Preloading reports whether the session is a queued gapless track that hasn't started.
func (s *Session) Preloading() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.preload
}

// BitrateKbps is what the stream uses (for bandwidth sharing).
func (s *Session) BitrateKbps() int {
	if s.Decision.Method == Transcode {
		return s.Decision.VideoKbps + audioKbps(s.Decision.AudioChannels)
	}
	return s.Media.BitrateKbps
}

type Manager struct {
	subMu        sync.Mutex
	probeMu      sync.Mutex
	probes       map[string]keptProbe    // remote files read lately (externaltracks.go)
	subJobs      map[string]*subtitleJob // subtitle conversions in progress, by output file
	DB           *sql.DB
	Settings     *settings.Store
	FFmpeg       string
	TranscodeDir string
	Encoders     Encoders
	FFprobe      string
	// RemoteFFprobe probes remote files (movies on demand); FFprobe when empty.
	RemoteFFprobe string
	// IFrames, when set, returns a file's scrubbing-thumbnail stream (an all-keyframe MP4
	// and its HLS I-frame playlist) for Apple players.
	IFrames func(fileID, durationMS int64) (file string, playlist []byte, ok bool)
	// Events, when set, hears playback.started/paused/resumed/watched/stopped (webhooks).
	Events func(kind string, s *Session, positionMS int64)
	// OnFailure, when set, hears a transcode that failed to produce video (admin alerts).
	OnFailure func(s *Session, err error)

	mu       sync.Mutex
	sessions map[string]*Session
	history  []Sample // last hour, one a minute
	others   func() []OtherStream
}

// OtherStream is a stream played outside this manager (Live TV, films passed through from
// their source), for the dashboard's totals.
type OtherStream struct {
	Remote bool
	Kbps   int // 0 = not known
}

// SetOthers sets where the streams played outside this manager are read from.
func (m *Manager) SetOthers(f func() []OtherStream) {
	m.mu.Lock()
	m.others = f
	m.mu.Unlock()
}

// Sample is one minute of the dashboard's bandwidth graph.
type Sample struct {
	At                    time.Time
	LocalKbps, RemoteKbps int
	Streams, Transcodes   int
}

// Usage sums the current streams, Live TV included. Transcodes are those the transcode limit
// counts, which Live TV's aren't.
func (m *Manager) Usage() Sample {
	u := Sample{At: time.Now()}
	for _, s := range m.List() {
		if s.Preloading() {
			continue
		}
		u.Streams++
		if s.Transcoder() != nil {
			u.Transcodes++
		}
		if s.Remote {
			u.RemoteKbps += s.BitrateKbps()
		} else {
			u.LocalKbps += s.BitrateKbps()
		}
	}
	m.mu.Lock()
	others := m.others
	m.mu.Unlock()
	if others == nil {
		return u
	}
	for _, o := range others() {
		u.Streams++
		if o.Remote {
			u.RemoteKbps += o.Kbps
		} else {
			u.LocalKbps += o.Kbps
		}
	}
	return u
}

// History returns the last hour of usage samples, oldest first.
func (m *Manager) History() []Sample {
	m.mu.Lock()
	defer m.mu.Unlock()
	return append([]Sample(nil), m.history...)
}

func (m *Manager) record() {
	u := m.Usage()
	m.mu.Lock()
	defer m.mu.Unlock()
	m.history = append(m.history, u)
	if len(m.history) > 60 {
		m.history = m.history[len(m.history)-60:]
	}
}

func (m *Manager) init() {
	if m.sessions == nil {
		m.sessions = map[string]*Session{}
	}
}

func newID() string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
}

// isSessionID reports whether name has the shape of a session id (newID).
func isSessionID(name string) bool {
	if len(name) != 32 {
		return false
	}
	_, err := hex.DecodeString(name)
	return err == nil
}

// Get returns an active session.
func (m *Manager) Get(id string) (*Session, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.init()
	s, ok := m.sessions[id]
	if ok {
		s.touch()
	}
	return s, ok
}

// Exists reports whether a session is active, without counting as activity.
func (m *Manager) Exists(id string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	_, ok := m.sessions[id]
	return ok
}

// List returns active sessions, newest first.
func (m *Manager) List() []*Session {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]*Session, 0, len(m.sessions))
	for _, s := range m.sessions {
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].StartedAt.After(out[j].StartedAt) })
	return out
}

// remoteUsage sums the remote streams, leaving out the sessions in except (ones about to be
// replaced).
func (m *Manager) remoteUsage(except map[string]bool) (kbps, count int) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for id, s := range m.sessions {
		if s.Remote && !except[id] {
			if !s.isSuspended() { // a paused, suspended session sends nothing
				kbps += s.BitrateKbps()
			}
			count++
		}
	}
	return
}

func (m *Manager) transcodeCount() int { return m.transcodeCountExcept(nil) }

// transcodeCountExcept counts the running transcodes, leaving out the sessions in except.
func (m *Manager) transcodeCountExcept(except map[string]bool) int {
	m.mu.Lock()
	defer m.mu.Unlock()
	n := 0
	for id, s := range m.sessions {
		if s.transcoder != nil && !s.isSuspended() && !except[id] {
			n++
		}
	}
	return n
}

// Start creates a session: picks the file and tracks, decides how to play it, and prepares
// a transcoder if needed. A previous session from the same device is stopped.
func (m *Manager) Start(ctx context.Context, r Request) (*Session, error) {
	if r.Remote && !r.RemoteAllowed {
		return nil, ErrRemoteDisabled
	}
	cfg := m.Settings.Get()
	s := &Session{ID: newID(), UserID: r.UserID, UserName: r.UserName, DeviceID: r.DeviceID, DeviceName: r.DeviceName,
		ItemID: r.ItemID, Remote: r.Remote, ClientIP: r.ClientIP, StartedAt: time.Now(), lastActive: time.Now(), state: "playing"}
	if err := m.load(ctx, s, r); err != nil {
		return nil, err
	}

	// This device's previous session is replaced (switching tracks or quality starts a new
	// one), but only once this one is known to start: until then it's just left out of what's
	// counted, so a start refused as busy doesn't end what was playing. A preloaded session
	// replaces nothing until it starts playing.
	replaced := map[string]bool{}
	if r.Preload {
		s.preload = true
	} else {
		for _, old := range m.List() {
			if old.DeviceID == s.DeviceID && old.UserID == s.UserID {
				replaced[old.ID] = true
			}
		}
	}

	q := r.Quality
	q.Remote = r.Remote
	q.OtherRemoteKbps, q.OtherRemoteCount = m.remoteUsage(replaced)
	s.LimitKbps, s.LimitReason = MaxKbps(q, cfg.RemoteAccess)
	m.offsets(ctx, s, r)
	limits := Limits{MaxKbps: s.LimitKbps, Remote: r.Remote, PreferHEVC: r.Remote && cfg.Transcoder.PreferHEVCRemote,
		Resync: s.AudioOffsetMS != 0 && s.Media.Video != nil && s.Media.Audio != nil, NightMode: r.NightMode}
	s.Decision = Decide(s.Media, r.Profile, limits)
	// Copied video is cut on its own keyframes; without an index of them, transcode instead.
	var plan []float64
	if s.Decision.Method == DirectStream && s.Media.Video != nil {
		kf, err := m.keyframes(ctx, s.FileID, s.Path, s.Media.Container, 15*time.Second)
		if err == nil {
			plan = KeyframePlan(kf, float64(s.Media.DurationMS)/1000, SegmentSeconds)
		} else {
			slog.Warn("no keyframe index; transcoding video", "file", s.Path, "err", err)
			limits.NoVideoCopy = true
			s.Decision = Decide(s.Media, r.Profile, limits)
		}
	}
	if plan == nil {
		plan = FixedPlan(s.Media.DurationMS)
	}
	s.Plan = plan
	if s.Decision.ToneMap && !cfg.Transcoder.ToneMapping {
		s.Decision.ToneMap = false
	}

	// Music that needs converting streams progressively from /audio, without HLS.
	if s.Decision.Method != DirectPlay && s.Media.Video != nil {
		if m.transcodeCountExcept(replaced) >= cfg.Transcoder.MaxConcurrentTranscodes {
			return nil, ErrBusy
		}
		job := Job{Input: s.Path, Decision: s.Decision, VideoIndex: -1, AudioIndex: -1, SubIndex: -1, SubRelIndex: -1,
			Dir: filepath.Join(m.TranscodeDir, s.ID), Preset: cfg.Transcoder.Preset, QSVDevice: m.Encoders.QSVDevice, VAAPIDevice: m.Encoders.VAAPIDevice, Plan: plan,
			AudioOffsetMS: s.AudioOffsetMS, SubOffsetMS: s.SubtitleOffsetMS}
		if v := s.Media.Video; v != nil {
			job.VideoIndex, job.VideoCodec = v.Index, v.Codec
		}
		if a := s.Media.Audio; a != nil {
			job.AudioIndex, job.AudioCodec, job.AudioChannels = a.Index, a.Codec, a.Channels
		}
		if sub := s.Media.Subtitle; sub != nil && s.Decision.BurnSubtitle {
			job.SubIndex, job.SubExternal, job.SubImage = sub.Index, sub.External, sub.IsImage()
			job.SubRelIndex = m.subtitleRelIndex(ctx, s.FileID, sub.Index)
			job.SubForceStyle = burnStyle(sub, r.SubtitleStyle)
		}
		s.transcoder = &Transcoder{FFmpeg: m.FFmpeg, Job: job, Encoders: m.encodersFor(cfg.Transcoder.EncoderOrder),
			TotalSegments: len(plan), ThrottleAhead: cfg.Transcoder.ThrottleSegmentsAhead, Playhead: s.playhead(plan)}
		if s.Decision.VideoCopy {
			s.transcoder.Encoders = []string{"software"} // copying video needs no encoder
		}
		s.transcoder.lastRequest = segmentFor(plan, float64(s.StartMS)/1000)
		if s.Remote && s.Decision.Method == Transcode && s.Media.Video != nil {
			s.rungs = ladderFor(s.Decision, s.Media.Video.Height, cfg.Transcoder.RemoteLadder)
		}
	}

	if !r.Preload {
		m.stopOthers(ctx, s)
	}

	m.recordPlay(ctx, s, r.Context)

	m.mu.Lock()
	m.init()
	m.sessions[s.ID] = s
	m.mu.Unlock()
	// Which audio and subtitles it started with, and whether the player asked for them or they
	// were chosen here (remembered for the show, or the person's languages): what to look at when
	// a choice didn't carry on to the next episode (PLAY-8).
	audio, subs := "none", "none"
	if a := s.Media.Audio; a != nil {
		audio = cmp.Or(a.Language, "und")
	}
	if s.SubtitleStreamID > 0 {
		subs = strconv.FormatInt(s.SubtitleStreamID, 10)
	}
	slog.Info("playback started", "user", s.UserName, "title", s.Title, "method", s.Decision.Method,
		"remote", s.Remote, "limitKbps", s.LimitKbps, "reasons", strings.Join(s.Decision.Reasons, "; "),
		"audio", audio, "audioAsked", r.AudioStreamID != 0, "subtitle", subs, "subtitleAsked", r.SubtitleStreamID != 0)
	return s, nil
}

// MaxOffsetMS bounds subtitle and audio offsets (PLAY-17).
const MaxOffsetMS = 30000

// offsets settles the session's timing offsets: the ones asked for (and remembers them for
// this user and file), else the ones last used.
func (m *Manager) offsets(ctx context.Context, s *Session, r Request) {
	var sub, audio int
	m.DB.QueryRowContext(ctx, `SELECT subtitle_ms, audio_ms FROM playback_offsets WHERE user_id = ? AND file_id = ?`,
		s.UserID, s.FileID).Scan(&sub, &audio)
	if r.SubtitleOffsetMS == nil && r.AudioOffsetMS == nil {
		s.SubtitleOffsetMS, s.AudioOffsetMS = sub, audio
		return
	}
	clamp := func(v int) int { return min(max(v, -MaxOffsetMS), MaxOffsetMS) }
	if r.SubtitleOffsetMS != nil {
		sub = clamp(*r.SubtitleOffsetMS)
	}
	if r.AudioOffsetMS != nil {
		audio = clamp(*r.AudioOffsetMS)
	}
	s.SubtitleOffsetMS, s.AudioOffsetMS = sub, audio
	if s.UserID == 0 {
		return
	}
	if sub == 0 && audio == 0 {
		m.DB.ExecContext(ctx, `DELETE FROM playback_offsets WHERE user_id = ? AND file_id = ?`, s.UserID, s.FileID)
		return
	}
	m.DB.ExecContext(ctx, `INSERT INTO playback_offsets (user_id, file_id, subtitle_ms, audio_ms) VALUES (?, ?, ?, ?)
		ON CONFLICT (user_id, file_id) DO UPDATE SET subtitle_ms = excluded.subtitle_ms, audio_ms = excluded.audio_ms`,
		s.UserID, s.FileID, sub, audio)
}

// load fills the session's file, media and track choices from the database.
func (m *Manager) load(ctx context.Context, s *Session, r Request) error {
	var title, typ string
	var parent, grand sql.NullString
	var grandID sql.NullInt64
	err := m.DB.QueryRowContext(ctx, `SELECT i.title, i.type, p.title, g.title, i.grandparent_id, COALESCE(i.extra_type, '') FROM items i
		LEFT JOIN items p ON p.id = i.parent_id LEFT JOIN items g ON g.id = i.grandparent_id WHERE i.id = ?`, r.ItemID).
		Scan(&title, &typ, &parent, &grand, &grandID, &s.Extra)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNoMedia
	}
	if err != nil {
		return err
	}
	s.ItemType = typ
	s.Title = title
	defer func() {
		if typ == "track" && s.FileID > 0 {
			m.DB.QueryRowContext(ctx, `SELECT track_gain_db, album_gain_db, track_peak FROM media_files WHERE id = ?`, s.FileID).
				Scan(&s.TrackGainDB, &s.AlbumGainDB, &s.Peak)
		}
	}()
	if typ == "episode" && grand.Valid {
		s.Title = grand.String + " – " + title
	} else if typ == "track" && grand.Valid {
		s.Title = grand.String + " – " + title
	}

	q := `SELECT f.id, f.path, COALESCE(f.container, ''), COALESCE(f.bitrate_kbps, 0), COALESCE(f.duration_ms, 0),
		COALESCE(f.hdr_format, ''), f.available, COALESCE(f.probe_json, ''), f.timing_error IS NOT NULL
		FROM media_files f JOIN media_versions v ON v.id = f.version_id
		WHERE v.item_id = ?`
	args := []any{r.ItemID}
	if r.FileID > 0 {
		q += ` AND f.id = ?`
		args = append(args, r.FileID)
	}
	// Prefer an available file, then one with audio in the person's language (a version saved
	// for its language), then the highest quality, then the first part.
	q += ` ORDER BY f.available DESC`
	if langs := languageForms(r.UserAudioLang); r.FileID == 0 && len(langs) > 0 && typ != "track" {
		q += ` , EXISTS (SELECT 1 FROM streams st WHERE st.file_id = f.id AND st.kind = 'audio' AND LOWER(st.language) IN (?` +
			strings.Repeat(", ?", len(langs)-1) + `)) DESC`
		for _, l := range langs {
			args = append(args, l)
		}
	}
	q += `, COALESCE(f.height, 0) DESC, f.part_index LIMIT 1`
	var hdr, probeJSON string
	var available bool
	err = m.DB.QueryRowContext(ctx, q, args...).Scan(&s.FileID, &s.Path, &s.Media.Container, &s.Media.BitrateKbps,
		&s.Media.DurationMS, &hdr, &available, &probeJSON, &s.Media.MistimedFrames)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNoMedia
	}
	if err != nil {
		return err
	}
	if !available {
		return ErrUnavailable
	}

	type stream struct {
		id                    int64
		index                 int
		kind, codec, lang     string
		title                 string
		def, forced           bool
		channels, w, h, depth int
		kbps                  int
		fps                   float64
		external              string
	}
	rows, err := m.DB.QueryContext(ctx, `SELECT id, COALESCE(stream_index, -1), kind, codec, COALESCE(language, ''), is_default, is_forced,
		COALESCE(channels, 0), COALESCE(width, 0), COALESCE(height, 0), COALESCE(bit_depth, 8), COALESCE(bitrate_kbps, 0),
		COALESCE(frame_rate, 0), COALESCE(external_path, ''), COALESCE(title, '') FROM streams WHERE file_id = ? ORDER BY id`, s.FileID)
	if err != nil {
		return err
	}
	var vids, auds, subs []stream
	for rows.Next() {
		var st stream
		if err := rows.Scan(&st.id, &st.index, &st.kind, &st.codec, &st.lang, &st.def, &st.forced, &st.channels, &st.w, &st.h,
			&st.depth, &st.kbps, &st.fps, &st.external, &st.title); err != nil {
			rows.Close()
			return err
		}
		switch st.kind {
		case "video":
			vids = append(vids, st)
		case "audio":
			auds = append(auds, st)
		case "subtitle":
			subs = append(subs, st)
		}
	}
	rows.Close()

	// A track id that isn't this file's (one carried over from the last episode) counts as
	// automatic, so the show's remembered choice applies.
	if r.AudioStreamID > 0 && !hasStream(auds, r.AudioStreamID, func(st stream) int64 { return st.id }) {
		r.AudioStreamID = 0
	}
	if r.SubtitleStreamID > 0 && !hasStream(subs, r.SubtitleStreamID, func(st stream) int64 { return st.id }) {
		r.SubtitleStreamID = 0
	}

	// Track choices are remembered per show (or per movie) and reused when the client asks
	// for automatic selection (PLAY-8): the same language, and of those the track with the
	// same title (SDH, Commentary) and, for subtitles, the forced one or not as chosen.
	memoryID := r.ItemID
	if typ == "episode" && grandID.Valid {
		memoryID = grandID.Int64
	}
	var memAudioPick, memSubPick *stream
	if typ != "track" && r.UserID > 0 {
		var memAudio, memSub, memAudioTitle, memSubTitle sql.NullString
		var memSubForced sql.NullBool
		m.DB.QueryRowContext(ctx, `SELECT audio_language, subtitle_language, audio_title, subtitle_title, subtitle_forced
			FROM user_item_state WHERE user_id = ? AND item_id = ?`, r.UserID, memoryID).
			Scan(&memAudio, &memSub, &memAudioTitle, &memSubTitle, &memSubForced)
		info := func(st *stream) (string, string, bool) { return st.lang, st.title, st.forced }
		if r.AudioStreamID == 0 && memAudio.String != "" {
			memAudioPick = rememberedTrack(auds, memAudio.String, memAudioTitle.String, nil, info)
			if memAudioPick == nil && memAudio.String != undLang {
				r.UserAudioLang = memAudio.String
			}
		}
		if r.SubtitleStreamID == 0 && memSub.String != "" {
			if memSub.String == "off" {
				r.UserSubMode = "off"
			} else {
				var forced *bool
				if memSubForced.Valid {
					forced = &memSubForced.Bool
				}
				memSubPick = rememberedTrack(textFirst(subs, func(st stream) string { return st.codec }), memSub.String, memSubTitle.String, forced, info)
				if memSubPick == nil && memSub.String != undLang {
					r.UserSubMode, r.UserSubLang = "always", memSub.String
				}
			}
		}
	}

	if len(vids) > 0 {
		v := vids[0]
		s.Media.Video = &VideoStream{Index: v.index, Codec: v.codec, Width: v.w, Height: v.h, BitDepth: v.depth, HDR: hdr,
			BitrateKbps: v.kbps, FrameRate: v.fps, Tag: codecTag(probeJSON, v.index)}
	}

	// Audio: the requested track, else the one remembered for the show, else the user's
	// language, else the default, else the first.
	audio := memAudioPick
	for i := range auds {
		if audio != nil && r.AudioStreamID == 0 {
			break
		}
		a := &auds[i]
		switch {
		case r.AudioStreamID > 0 && a.id == r.AudioStreamID:
			audio = a
		case r.AudioStreamID == 0 && audio == nil && r.UserAudioLang != "" && a.lang == r.UserAudioLang:
			audio = a
		}
	}
	if audio == nil {
		for i := range auds {
			if auds[i].def {
				audio = &auds[i]
				break
			}
		}
	}
	if audio == nil && len(auds) > 0 {
		audio = &auds[0]
	}
	if audio != nil {
		s.Media.Audio = &AudioStream{Index: audio.index, Codec: audio.codec, Profile: streamProfile(probeJSON, audio.index), Channels: audio.channels, BitrateKbps: audio.kbps, Language: audio.lang}
		s.AudioStreamID = audio.id
		for i := range auds {
			if o := &auds[i]; o.id != audio.id && (o.def || o.index < audio.index) {
				s.Media.OtherAudioStarts = true
			}
		}
	}

	// Subtitles: the requested track; otherwise follow the user's subtitle mode.
	var sub *stream
	if r.SubtitleStreamID > 0 {
		for i := range subs {
			if subs[i].id == r.SubtitleStreamID {
				sub = &subs[i]
			}
		}
	} else if r.SubtitleStreamID == 0 && memSubPick != nil {
		sub = memSubPick
	} else if r.SubtitleStreamID == 0 {
		sub = autoSubtitle(textFirst(subs, func(st stream) string { return st.codec }), r, audio, func(st *stream) (string, bool) { return st.lang, st.forced })
	}
	s.HLSSubs = r.Profile.HLSSubtitles
	for _, st := range subs {
		if !(&SubtitleStream{Codec: st.codec}).IsImage() {
			s.TextSubs = append(s.TextSubs, SubtitleRendition{ID: st.id, Language: st.lang, Title: st.title, Forced: st.forced})
		}
	}
	if sub != nil {
		s.Media.Subtitle = &SubtitleStream{ID: sub.id, Index: sub.index, Codec: sub.codec, External: sub.external}
		s.SubtitleStreamID, s.SubtitleCodec = sub.id, sub.codec
	}

	if typ != "track" && r.UserID > 0 && (r.AudioStreamID != 0 || r.SubtitleStreamID != 0) {
		rememberTracks(ctx, m, r.UserID, memoryID, r.AudioStreamID > 0, audio, r.SubtitleStreamID, sub,
			func(st *stream) (string, string, bool) { return st.lang, st.title, st.forced })
	}

	// What the player reports later counts as a choice only when it differs from these.
	s.rememberedAudio, s.rememberedSub = s.AudioStreamID, s.SubtitleStreamID
	if s.rememberedSub == 0 {
		s.rememberedSub = -1
	}

	s.StartMS = r.StartMS
	if s.StartMS < 0 {
		var off sql.NullInt64
		m.DB.QueryRowContext(ctx, `SELECT view_offset_ms FROM user_item_state WHERE user_id = ? AND item_id = ?`, r.UserID, r.ItemID).Scan(&off)
		s.StartMS = off.Int64
	}
	if s.StartMS >= s.Media.DurationMS {
		s.StartMS = 0
	}
	s.positionMS = s.StartMS
	return nil
}

// textFirst orders text subtitles before image ones (stable otherwise): a client shows text
// itself, while an image subtitle has to be burned in, which forces a video transcode.
func textFirst[T any](subs []T, codec func(T) string) []T {
	out := append([]T(nil), subs...)
	sort.SliceStable(out, func(i, j int) bool {
		return !(&SubtitleStream{Codec: codec(out[i])}).IsImage() && (&SubtitleStream{Codec: codec(out[j])}).IsImage()
	})
	return out
}

// autoSubtitle applies the user's subtitle mode: forced (only forced tracks in the audio's
// language), foreign (subtitles when the audio isn't in the user's language), always.
func autoSubtitle[T any](subs []T, r Request, audio *T, info func(*T) (string, bool)) *T {
	mode := r.UserSubMode
	if mode == "" {
		mode = "foreign"
	}
	if mode == "off" || len(subs) == 0 {
		return nil
	}
	want := r.UserSubLang
	if want == "" {
		want = r.UserAudioLang
	}
	audioLang := ""
	if audio != nil {
		audioLang, _ = info(audio)
	}
	pick := func(forced bool, lang string) *T {
		for i := range subs {
			l, f := info(&subs[i])
			if f == forced && (lang == "" || l == lang) {
				return &subs[i]
			}
		}
		return nil
	}
	switch mode {
	case "always":
		if s := pick(false, want); s != nil {
			return s
		}
		return pick(true, want)
	case "foreign":
		if want != "" && audioLang != "" && audioLang != want {
			if s := pick(false, want); s != nil {
				return s
			}
		}
	}
	// forced subtitles (signs, foreign dialogue) in the language being heard
	if audioLang != "" {
		return pick(true, audioLang)
	}
	return nil
}

// undLang stands for a track without a language in the remembered choices.
const undLang = "und"

// rememberTracks stores explicitly chosen tracks on the show or movie (PLAY-8): the audio when
// audioChosen, and the subtitles when subChoice isn't 0 (-1 = off). Each keeps its language
// ("und" when it has none), title and, for subtitles, whether it's the forced track.
func rememberTracks[T any](ctx context.Context, m *Manager, userID, itemID int64, audioChosen bool, audio *T, subChoice int64, sub *T,
	info func(*T) (lang, title string, forced bool)) {
	var audioLang, audioTitle, subLang, subTitle string
	var subForced any
	if audioChosen && audio != nil {
		audioLang, audioTitle, _ = info(audio)
		if audioLang == "" {
			audioLang = undLang
		}
	}
	switch {
	case subChoice < 0:
		subLang = "off"
	case subChoice > 0 && sub != nil:
		var f bool
		subLang, subTitle, f = info(sub)
		if subLang == "" {
			subLang = undLang
		}
		subForced = f
	}
	if audioLang == "" && subLang == "" {
		return
	}
	_, err := m.DB.ExecContext(ctx, `INSERT INTO user_item_state (user_id, item_id, audio_language, audio_title, subtitle_language, subtitle_title, subtitle_forced)
		VALUES (?1, ?2, NULLIF(?3, ''), NULLIF(?4, ''), NULLIF(?5, ''), NULLIF(?6, ''), ?7)
		ON CONFLICT (user_id, item_id) DO UPDATE SET
		audio_title = CASE WHEN ?3 != '' THEN NULLIF(?4, '') ELSE audio_title END,
		audio_language = COALESCE(excluded.audio_language, audio_language),
		subtitle_title = CASE WHEN ?5 != '' THEN NULLIF(?6, '') ELSE subtitle_title END,
		subtitle_forced = CASE WHEN ?5 != '' THEN ?7 ELSE subtitle_forced END,
		subtitle_language = COALESCE(excluded.subtitle_language, subtitle_language)`,
		userID, itemID, audioLang, audioTitle, subLang, subTitle, subForced)
	if err != nil {
		slog.WarnContext(ctx, "remember tracks", "err", err)
	}
}

// rememberedTrack finds the track like the one remembered: of those in its language ("und" =
// none), the one with the same title and forced flag, else the same forced flag, else the
// first. nil when no track is in that language.
func rememberedTrack[T any](tracks []T, lang, title string, forced *bool, info func(*T) (string, string, bool)) *T {
	var best *T
	bestScore := -1
	for i := range tracks {
		l, t, f := info(&tracks[i])
		if !(sameLanguage(l, lang) || (lang == undLang && l == "")) {
			continue
		}
		score := 0
		if forced != nil && f == *forced {
			score += 2
		}
		if title != "" && strings.EqualFold(strings.TrimSpace(t), strings.TrimSpace(title)) {
			score++
		}
		if forced == nil && f {
			score-- // an audio track has no forced flag; nor do older remembered subtitles
		}
		if score > bestScore {
			best, bestScore = &tracks[i], score
		}
	}
	return best
}

func hasStream[T any](list []T, id int64, idOf func(T) int64) bool {
	for _, st := range list {
		if idOf(st) == id {
			return true
		}
	}
	return false
}

// sameLanguage compares language tags across their forms: ISO 639-1 (en), and 639-2's
// bibliographic and terminology codes (fre, fra).
func sameLanguage(a, b string) bool {
	a, b = canonicalLang(a), canonicalLang(b)
	return a != "" && a == b
}

var langAliases = map[string]string{
	"en": "eng", "fr": "fre", "fra": "fre", "de": "ger", "deu": "ger", "es": "spa", "it": "ita", "pt": "por", "nl": "dut",
	"nld": "dut", "ja": "jpn", "ko": "kor", "zh": "chi", "zho": "chi", "ru": "rus", "sv": "swe", "no": "nor", "nb": "nob",
	"da": "dan", "fi": "fin", "pl": "pol", "cs": "cze", "ces": "cze", "el": "gre", "ell": "gre", "tr": "tur", "ar": "ara",
	"he": "heb", "hi": "hin", "hu": "hun", "ro": "rum", "ron": "rum", "th": "tha", "vi": "vie", "id": "ind", "uk": "ukr",
	"fa": "per", "fas": "per", "ms": "may", "msa": "may", "is": "ice", "isl": "ice", "sk": "slo", "slk": "slo",
	"tl": "tgl", "fil": "tgl",
}

// SameLanguage reports whether two language tags name the same language (en, eng; fre, fra).
func SameLanguage(a, b string) bool { return sameLanguage(a, b) }

// languageForms lists the tags a language may be stored as (eng, en; fre, fra, fr), lower case.
func languageForms(l string) []string {
	c := canonicalLang(l)
	if c == "" || c == undLang {
		return nil
	}
	out := []string{c}
	for alias, canon := range langAliases {
		if canon == c {
			out = append(out, alias)
		}
	}
	sort.Strings(out[1:])
	return out
}

func canonicalLang(l string) string {
	l = strings.ToLower(strings.TrimSpace(l))
	if c, ok := langAliases[l]; ok {
		return c
	}
	return l
}

// RememberChoice stores tracks a player switched to by itself (a subtitle picked in the
// player's own menu, which doesn't start a new session) on the session's show or movie, so
// the next episode plays with them (PLAY-8). audioID 0 and subtitleID 0 leave that choice as
// it is; subtitleID -1 is subtitles off. Ids that aren't the session's file's are ignored.
func (m *Manager) RememberChoice(ctx context.Context, s *Session, audioID, subtitleID int64) {
	if s.External || s.UserID == 0 || s.ItemType == "track" || (audioID == 0 && subtitleID == 0) {
		return
	}
	s.mu.Lock()
	same := (audioID == 0 || audioID == s.rememberedAudio) && (subtitleID == 0 || subtitleID == s.rememberedSub)
	if !same {
		if audioID != 0 {
			s.rememberedAudio = audioID
		}
		if subtitleID != 0 {
			s.rememberedSub = subtitleID
		}
	}
	s.mu.Unlock()
	if same {
		return
	}
	type track struct {
		lang, title string
		forced      bool
	}
	load := func(id int64, kind string) *track {
		var t track
		if err := m.DB.QueryRowContext(ctx, `SELECT COALESCE(language, ''), COALESCE(title, ''), is_forced FROM streams WHERE id = ? AND file_id = ? AND kind = ?`,
			id, s.FileID, kind).Scan(&t.lang, &t.title, &t.forced); err != nil {
			return nil
		}
		return &t
	}
	var audio, sub *track
	if audioID > 0 {
		if audio = load(audioID, "audio"); audio == nil {
			audioID = 0
		}
	}
	if subtitleID > 0 {
		if sub = load(subtitleID, "subtitle"); sub == nil {
			subtitleID = 0
		}
	}
	memoryID := s.ItemID
	if s.ItemType == "episode" {
		var show sql.NullInt64
		m.DB.QueryRowContext(ctx, `SELECT grandparent_id FROM items WHERE id = ?`, s.ItemID).Scan(&show)
		if show.Valid {
			memoryID = show.Int64
		}
	}
	rememberTracks(ctx, m, s.UserID, memoryID, audioID > 0, audio, subtitleID, sub,
		func(t *track) (string, string, bool) { return t.lang, t.title, t.forced })
}

func (m *Manager) subtitleRelIndex(ctx context.Context, fileID int64, index int) int {
	var n int
	m.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM streams WHERE file_id = ? AND kind = 'subtitle' AND stream_index IS NOT NULL AND stream_index < ?`,
		fileID, index).Scan(&n)
	return n
}

// Progress records the playback position. Past the watched threshold the item is marked
// watched (once per session) and its resume point cleared.
// stopOthers ends the device's other sessions.
func (m *Manager) stopOthers(ctx context.Context, s *Session) {
	for _, old := range m.List() {
		if old.ID != s.ID && old.DeviceID == s.DeviceID && old.UserID == s.UserID {
			m.Stop(ctx, old.ID)
		}
	}
}

func (m *Manager) Progress(ctx context.Context, id string, positionMS int64, state string) error {
	s, ok := m.Get(id)
	if !ok {
		return ErrNoSession
	}
	s.mu.Lock()
	takeOver := s.preload && state == "playing"
	if takeOver {
		s.preload = false
	}
	prev, started := s.state, s.started
	if state == "playing" {
		s.started = true
	}
	s.positionMS, s.state = positionMS, state
	s.mu.Unlock()
	if s.External && !s.StandIn {
		return nil // its owner records progress (movies on demand)
	}
	if takeOver {
		m.stopOthers(ctx, s)
	}
	switch {
	case state == "playing" && !started:
		m.emit("playback.started", s, positionMS)
	case started && prev == "playing" && state == "paused":
		m.emit("playback.paused", s, positionMS)
	case started && prev == "paused" && state == "playing":
		m.emit("playback.resumed", s, positionMS)
	}
	s.mu.Lock()
	alreadyWatched := s.watched
	nowWatched := m.pastEnd(s, positionMS)
	if nowWatched {
		s.watched = true
	}
	s.mu.Unlock()

	switch {
	case nowWatched && !alreadyWatched:
		m.emit("playback.watched", s, positionMS)
		if s.ItemType != "track" {
			m.DB.ExecContext(ctx, `UPDATE play_history SET finished = 1 WHERE id = ?`, s.historyID)
		}
		_, err := m.DB.ExecContext(ctx, `INSERT INTO user_item_state(user_id, item_id, play_count, view_offset_ms, last_viewed_at)
			VALUES (?, ?, 1, 0, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
			ON CONFLICT(user_id, item_id) DO UPDATE SET play_count = play_count + 1, view_offset_ms = 0,
			last_viewed_at = excluded.last_viewed_at, updated_at = excluded.last_viewed_at,
			watchlisted_at = NULL`, s.UserID, s.ItemID) // watched: off the watchlist (USER-8)
		return err
	case !nowWatched && positionMS > 10_000 && s.ItemType != "track":
		_, err := m.DB.ExecContext(ctx, `INSERT INTO user_item_state(user_id, item_id, view_offset_ms, last_viewed_at)
			VALUES (?, ?, ?, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
			ON CONFLICT(user_id, item_id) DO UPDATE SET view_offset_ms = excluded.view_offset_ms,
			last_viewed_at = excluded.last_viewed_at, updated_at = excluded.last_viewed_at`, s.UserID, s.ItemID, positionMS)
		return err
	}
	return nil
}

// recordPlay opens the session's history entry. A film or episode carried on from an earlier
// session belongs to the same play, and is a new one only once it was watched to the end.
func (m *Manager) recordPlay(ctx context.Context, s *Session, from string) {
	now := time.Now().UTC()
	key, finished, err := plays.Continues(ctx, m.DB, s.UserID, s.ItemID, now, m.pastEnd(s, s.StartMS))
	if err != nil {
		slog.WarnContext(ctx, "find the play this carries on", "item", s.ItemID, "err", err)
	}
	if finished {
		s.watched = true // only its credits are left: already counted as watched
	}
	res, err := m.DB.ExecContext(ctx, `INSERT INTO play_history(user_id, item_id, device_id, item_title, started_at, position_ms,
		network_class, decision, bitrate_kbps, context, play_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		s.UserID, s.ItemID, s.DeviceID, s.Title, now.Format("2006-01-02T15:04:05.000Z"), s.StartMS,
		map[bool]string{true: "remote", false: "local"}[s.Remote], string(s.Decision.Method), s.BitrateKbps(), nullStr(from), plays.ID(key))
	if err != nil {
		slog.WarnContext(ctx, "record the play", "item", s.ItemID, "err", err)
		return
	}
	s.historyID, _ = res.LastInsertId()
}

// pastEnd says a position is past the point where the item counts as watched.
func (m *Manager) pastEnd(s *Session, positionMS int64) bool {
	threshold := int64(m.Settings.Get().Library.WatchedThresholdPercent)
	if s.ItemType == "track" {
		threshold = 50 // music counts as played at half way
	}
	dur := s.Media.DurationMS
	return dur > 0 && positionMS*100 >= dur*threshold
}

// Stop ends a session: kills any transcode and closes the history entry.
func (m *Manager) Stop(ctx context.Context, id string) error {
	m.mu.Lock()
	m.init()
	s, ok := m.sessions[id]
	delete(m.sessions, id)
	m.mu.Unlock()
	if !ok {
		return ErrNoSession
	}
	encoder := ""
	if s.transcoder != nil {
		encoder = s.transcoder.Encoder()
		if s.Decision.VideoCopy {
			encoder = "copy"
		}
		s.transcoder.Stop()
		s.stopRungs()
	}
	snap := s.Snapshot()
	m.DB.ExecContext(ctx, `UPDATE play_history SET stopped_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), position_ms = ?, video_encoder = ?
		WHERE id = ?`, snap.PositionMS, nullStr(encoder), s.historyID)
	slog.Info("playback stopped", "user", s.UserName, "title", s.Title, "position", time.Duration(snap.PositionMS)*time.Millisecond)
	s.mu.Lock()
	started := s.started
	s.mu.Unlock()
	if started {
		m.emit("playback.stopped", s, snap.PositionMS)
	}
	return nil
}

func (m *Manager) emit(kind string, s *Session, positionMS int64) {
	if m.Events != nil {
		m.Events(kind, s, positionMS)
	}
}

func nullStr(s string) any {
	if s == "" {
		return nil
	}
	return s
}

// preloadLimit is the longest a preloaded track waits for its turn.
const preloadLimit = 2 * time.Hour

// PausedIdle is how long a session its player reported paused is kept (without FFmpeg once
// idle): a paused player sends nothing. Players start a new session when theirs is gone.
const PausedIdle = 5 * time.Minute

// Reap stops sessions that stopped reporting (closed tab, lost connection).
//
// A preloaded (gapless) session makes no requests while it waits, often longer than idle
// (a long track before it): it's kept while another session of the same device is active,
// up to preloadLimit. Ending it left the player holding a dead address, so the next track
// failed, or stopped part-way once its buffered start ran out.
func (m *Manager) Reap(ctx context.Context, idle time.Duration) {
	sessions := m.List()
	activeDevice := map[int64]bool{}
	for _, s := range sessions {
		if !s.Preloading() && time.Since(s.Snapshot().LastActive) <= idle {
			activeDevice[s.DeviceID] = true
		}
	}
	for _, s := range sessions {
		quiet := time.Since(s.Snapshot().LastActive)
		if s.Preloading() && activeDevice[s.DeviceID] && quiet <= preloadLimit {
			continue
		}
		// A film on demand, or anything its player left paused, keeps its session (and
		// segments) for a while, without FFmpeg: a paused player sends nothing.
		keep := time.Duration(0)
		if s.External {
			keep = ExternalIdle
		} else if s.Snapshot().State == "paused" {
			keep = PausedIdle
		}
		if quiet > idle && quiet <= keep {
			s.mu.Lock()
			suspend := !s.suspended
			s.suspended = true
			s.mu.Unlock()
			if suspend && s.transcoder != nil {
				slog.Info("pausing idle stream", "user", s.UserName, "title", s.Title)
				s.transcoder.Suspend()
			}
			continue
		}
		if quiet > idle {
			slog.Info("ending idle playback session", "user", s.UserName, "title", s.Title)
			m.Stop(ctx, s.ID)
		}
	}
}

// Run reaps idle sessions until ctx ends, then stops everything.
func (m *Manager) Run(ctx context.Context) {
	// No session survives a restart, so session folders left in the transcode directory are
	// stale. Only those: offline downloads (kept for a week) and Live TV share the directory.
	if entries, err := os.ReadDir(m.TranscodeDir); err == nil {
		for _, e := range entries {
			if e.IsDir() && isSessionID(e.Name()) {
				os.RemoveAll(filepath.Join(m.TranscodeDir, e.Name()))
			}
		}
	}
	t := time.NewTicker(30 * time.Second)
	defer t.Stop()
	minute := time.NewTicker(time.Minute)
	defer minute.Stop()
	m.record()
	for {
		select {
		case <-ctx.Done():
			for _, s := range m.List() {
				m.Stop(context.Background(), s.ID)
			}
			return
		case <-t.C:
			m.Reap(ctx, 3*time.Minute)
			now := time.Now()
			for _, s := range m.List() {
				s.reapRungs(now)
			}
		case <-minute.C:
			m.record()
		}
	}
}

// String describes the decision for logs and the info panel.
func (d Decision) String() string {
	switch d.Method {
	case DirectPlay:
		return "Direct Play"
	case DirectStream:
		return "Direct Stream"
	}
	return fmt.Sprintf("Transcode %s %dp %d kbps", d.VideoCodec, d.Height, d.VideoKbps)
}

// StringIn is String in the context's language, for the info panel.
func (d Decision) StringIn(ctx context.Context) string {
	switch d.Method {
	case DirectPlay:
		return i18n.T(ctx, "Direct Play")
	case DirectStream:
		return i18n.T(ctx, "Direct Stream")
	}
	return i18n.T(ctx, "Transcode {codec} {height}p {bitrate} kbps", "codec", d.VideoCodec,
		"height", strconv.Itoa(d.Height), "bitrate", strconv.Itoa(d.VideoKbps))
}

// codecTag reads a stream's container codec tag (hvc1, hev1, avc1…) from the stored ffprobe output.
// streamProfile is a stream's codec profile from the stored probe (e.g. "HE-AAC").
func streamProfile(probeJSON string, index int) string {
	var out struct {
		Streams []struct {
			Index   int    `json:"index"`
			Profile string `json:"profile"`
		} `json:"streams"`
	}
	if json.Unmarshal([]byte(probeJSON), &out) != nil {
		return ""
	}
	for _, st := range out.Streams {
		if st.Index == index {
			return st.Profile
		}
	}
	return ""
}

func codecTag(probeJSON string, index int) string {
	var out struct {
		Streams []struct {
			Index int    `json:"index"`
			Tag   string `json:"codec_tag_string"`
		} `json:"streams"`
	}
	if json.Unmarshal([]byte(probeJSON), &out) != nil {
		return ""
	}
	for _, st := range out.Streams {
		if st.Index == index {
			return st.Tag
		}
	}
	return ""
}

// keyframes returns the cached keyframe index of a file, building it if needed. Indexes
// from Matroska Cues or MP4 tables take milliseconds; others may need an ffprobe scan,
// bounded by timeout here (a background task fills them in ahead of time).
func (m *Manager) keyframes(ctx context.Context, fileID int64, path, container string, timeout time.Duration) ([]float64, error) {
	var size, mtime int64
	if err := m.DB.QueryRowContext(ctx, `SELECT size, mtime FROM media_files WHERE id = ?`, fileID).Scan(&size, &mtime); err != nil {
		return nil, err
	}
	var cachedSize, cachedMtime int64
	var data string
	err := m.DB.QueryRowContext(ctx, `SELECT size, mtime, times FROM keyframes WHERE file_id = ?`, fileID).Scan(&cachedSize, &cachedMtime, &data)
	if err == nil && cachedSize == size && cachedMtime == mtime {
		var kf []float64
		if json.Unmarshal([]byte(data), &kf) == nil && len(kf) > 0 {
			return kf, nil
		}
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	kf, err := Keyframes(ctx, m.FFprobe, path, normalizeContainer(container))
	if err != nil {
		return nil, err
	}
	for i := range kf {
		kf[i] = math.Round(kf[i]*1000) / 1000
	}
	b, _ := json.Marshal(kf)
	m.DB.ExecContext(context.WithoutCancel(ctx), `INSERT INTO keyframes(file_id, size, mtime, times) VALUES (?, ?, ?, ?)
		ON CONFLICT(file_id) DO UPDATE SET size = excluded.size, mtime = excluded.mtime, times = excluded.times`, fileID, size, mtime, string(b))
	return kf, nil
}

// SubtitleRendition is a text subtitle track offered inside HLS.
type SubtitleRendition struct {
	ID              int64
	Language, Title string
	Forced          bool
}
