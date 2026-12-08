package settings

import (
	"context"
	"fmt"
	"net/mail"
	"net/netip"
	"net/url"
	"path"
	"path/filepath"
	"strings"

	"marquee/internal/i18n"
)

// ValidationError is returned for invalid admin input and maps to HTTP 400. Msg is the
// English message; show it with Text.
type ValidationError struct {
	Msg string
	// Key and Args, when set, are Msg's English text with {placeholders} and their values
	// (name/value pairs), so it can be shown in another language.
	Key  string
	Args []any
}

func (e *ValidationError) Error() string { return e.Msg }

// Text is the message in the language of ctx (USER-24).
func (e *ValidationError) Text(ctx context.Context) string {
	if e.Key != "" {
		return i18n.T(ctx, e.Key, e.Args...)
	}
	return i18n.T(ctx, e.Msg)
}

// invalid is a ValidationError; text is English (marked with i18n.K) with {placeholders}
// filled from kv.
func invalid(text string, kv ...any) error {
	return &ValidationError{Msg: i18n.T(i18n.For("en"), text, kv...), Key: text, Args: kv}
}

var validEncoders = map[string]bool{"nvenc": true, "qsv": true, "vaapi": true, "software": true}

func (s Settings) Validate() error {
	if s.InTown.Enabled && s.InTown.TicketmasterKey == "" {
		return invalid(i18n.K("In Town needs a Ticketmaster key"))
	}
	if b := s.InTown.DailyBudget; b < 100 || b > 4000 {
		return invalid(i18n.K("In Town's daily calls must be between 100 and 4,000"))
	}
	if m := s.Appearance.BackgroundMode; m != "tile" && m != "fill" {
		return invalid(i18n.K("the background must be tiled or fill the page"))
	}
	if d := s.Appearance.BackgroundDim; d < -90 || d > 90 {
		return invalid(i18n.K("the background's dim must be between -90 and 90"))
	}
	for _, src := range s.Integrations.LiveTVSources {
		if src.Kind != "m3u" && src.Kind != "dispatcharr" {
			return invalid(i18n.K("a Live TV source must be an M3U playlist or Dispatcharr"))
		}
		if src.Name == "" || !(strings.HasPrefix(src.URL, "http://") || strings.HasPrefix(src.URL, "https://")) {
			return invalid(i18n.K("each Live TV source needs a name and an http(s) address"))
		}
	}
	for _, src := range s.Integrations.VODSources {
		if strings.TrimSpace(src.Name) == "" || !(strings.HasPrefix(src.URL, "http://") || strings.HasPrefix(src.URL, "https://")) {
			return invalid(i18n.K("each movie source needs a name and an http(s) address"))
		}
		switch src.Kind {
		case "", "m3u":
		case VODKindXtream:
			if strings.TrimSpace(src.Username) == "" || src.Password == "" {
				return invalid(i18n.K("the Xtream Codes source \"{source}\" needs a username and password"), "source", src.Name)
			}
		default:
			return invalid(i18n.K("a movie source must be an M3U playlist or an Xtream Codes server"))
		}
	}
	if s.Integrations.DVRPaddingBefore < 0 || s.Integrations.DVRPaddingBefore > 60 || s.Integrations.DVRPaddingAfter < 0 || s.Integrations.DVRPaddingAfter > 120 {
		return invalid(i18n.K("recording padding must be 0–60 minutes before and 0–120 after"))
	}
	if h := s.Integrations.VODRefreshHours; h < 1 || h > 48 {
		return invalid(i18n.K("movie sources must sync every 1–48 hours"))
	}
	switch s.Integrations.Commercials {
	case CommercialsOff, CommercialsDetect, CommercialsRemove:
	default:
		return invalid(i18n.K("commercials must be off, detect or remove"))
	}
	if q := s.Integrations.DVRDefaultQuotaGB; q < 0 || q > 1_000_000 {
		return invalid(i18n.K("the recording quota must be 0 (unlimited) to 1,000,000 GB"))
	}
	switch s.Integrations.DVRQuotaAction {
	case DVRQuotaBlock, DVRQuotaDeleteOldest:
	default:
		return invalid(i18n.K("the quota action must be block or deleteOldest"))
	}
	if f := s.Integrations.DVRFolder; f != "" && !filepath.IsAbs(f) {
		return invalid(i18n.K("the recordings folder must be a full path, e.g. /recordings"))
	}
	switch s.Security.PinSignIn {
	case "off", "local", "everywhere":
	default:
		return invalid(i18n.K("PIN sign-in must be off, local or everywhere"))
	}
	if strings.TrimSpace(s.General.ServerName) == "" {
		return invalid(i18n.K("server name is required"))
	}
	for _, c := range s.Network.LANSubnets {
		if _, err := netip.ParsePrefix(c); err != nil {
			return invalid(i18n.K("invalid LAN subnet \"{subnet}\""), "subnet", c)
		}
	}
	if m := s.PlexSync.IntervalMinutes; m < 5 || m > 24*60 {
		return invalid(i18n.K("the Plex sync interval must be 5 minutes to 24 hours"))
	}
	for _, m := range s.PlexSync.PathMappings {
		if strings.TrimSpace(m.Plex) == "" || strings.TrimSpace(m.Marquee) == "" {
			return invalid(i18n.K("each Plex folder mapping needs a Plex folder and a Marquee folder"))
		}
	}
	for _, u := range []string{s.Network.LANURL, s.RemoteAccess.RemoteURL, s.Integrations.BazarrURL, s.PlexSync.URL} {
		if u == "" {
			continue
		}
		if p, err := url.Parse(u); err != nil || (p.Scheme != "http" && p.Scheme != "https") || p.Host == "" {
			return invalid(i18n.K("invalid URL \"{url}\" (expected http:// or https://)"), "url", u)
		}
	}
	ra := s.RemoteAccess
	if ra.UploadSpeedKbps < 0 || ra.TotalRemoteLimitKbps < 0 || ra.PerStreamRemoteLimitKbps < 0 || ra.MinStreamKbps < 0 {
		return invalid(i18n.K("bandwidth values cannot be negative"))
	}
	t := s.Transcoder
	if len(t.EncoderOrder) == 0 {
		return invalid(i18n.K("at least one encoder is required"))
	}
	for _, e := range t.EncoderOrder {
		if !validEncoders[e] {
			return invalid(i18n.K("unknown encoder \"{encoder}\""), "encoder", e)
		}
	}
	if t.MaxConcurrentTranscodes < 1 {
		return invalid(i18n.K("max concurrent transcodes must be at least 1"))
	}
	switch t.Preset {
	case "speed", "balanced", "quality":
	default:
		return invalid(i18n.K("unknown preset \"{preset}\""), "preset", t.Preset)
	}
	if t.ThrottleSegmentsAhead < 2 {
		return invalid(i18n.K("throttle must keep at least 2 segments ahead"))
	}
	if t.NVENCSessions < 0 || t.NVENCSessions > 64 {
		return invalid(i18n.K("NVENC sessions must be between 0 and 64"))
	}
	for _, r := range t.RemoteLadder {
		if r.MaxHeight <= 0 || r.VideoKbps <= 0 || r.Label == "" {
			return invalid(i18n.K("invalid quality rung {rung}"), "rung", fmt.Sprintf("%+v", r))
		}
	}
	for _, p := range s.Library.IgnorePatterns {
		if _, err := path.Match(p, ""); err != nil {
			return invalid(i18n.K("invalid ignore pattern \"{pattern}\""), "pattern", p)
		}
	}
	for _, r := range s.Library.BrowseRoots {
		if !filepath.IsAbs(r) {
			return invalid(i18n.K("browse root \"{folder}\" must be an absolute path"), "folder", r)
		}
	}
	if w := s.Library.WatchedThresholdPercent; w < 50 || w > 100 {
		return invalid(i18n.K("watched threshold must be between 50 and 100"))
	}
	if s.Metadata.OMDbDailyLimit < 1 {
		return invalid(i18n.K("OMDb daily limit must be at least 1"))
	}
	switch s.Metadata.AnimeEpisodeOrdering {
	case "seasonal", "absolute":
	default:
		return invalid(i18n.K("unknown anime ordering \"{ordering}\""), "ordering", s.Metadata.AnimeEpisodeOrdering)
	}
	if _, err := parseClock(s.Tasks.MaintenanceWindowStart); err != nil {
		return invalid(i18n.K("maintenance window start must be HH:MM"))
	}
	if h := s.Tasks.MaintenanceWindowHours; h < 1 || h > 12 {
		return invalid(i18n.K("maintenance window must be 1–12 hours"))
	}
	if r := s.Tasks.BackupRetention; r < 1 || r > 365 {
		return invalid(i18n.K("backup retention must be 1–365 days"))
	}
	if s.AI.Enabled || s.AI.URL != "" {
		if p, err := url.Parse(s.AI.URL); err != nil || (p.Scheme != "http" && p.Scheme != "https") || p.Host == "" {
			return invalid(i18n.K("the Ollama address must be an http(s) URL"))
		}
	}
	if s.AI.Enabled && (strings.TrimSpace(s.AI.ChatModel) == "" || strings.TrimSpace(s.AI.EmbedModel) == "") {
		return invalid(i18n.K("choose a chat model and an embedding model"))
	}
	if m := s.AI.UnloadMinutes; m < 0 || m > 1440 {
		return invalid(i18n.K("unload after must be 0–1440 minutes"))
	}
	if err := s.Notifications.validate(); err != nil {
		return err
	}
	if err := s.VODSave.validate(); err != nil {
		return err
	}
	if err := s.Optimize.validate(); err != nil {
		return err
	}
	if len(s.Webhooks) > 20 {
		return invalid(i18n.K("at most 20 webhooks"))
	}
	for _, w := range s.Webhooks {
		u, err := url.Parse(w.URL)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			return invalid(i18n.K("webhook \"{webhook}\" needs an http(s) URL"), "webhook", w.Name)
		}
		for _, e := range w.Events {
			if !validWebhookEvents[e] {
				return invalid(i18n.K("unknown webhook event \"{event}\""), "event", e)
			}
		}
	}
	return nil
}

var validWebhookEvents = map[string]bool{"playback.started": true, "playback.paused": true, "playback.resumed": true,
	"playback.stopped": true, "playback.watched": true, "library.added": true, "alert": true}

func (n Notifications) validate() error {
	switch n.SMTPSecurity {
	case "none", "starttls", "tls":
	default:
		return invalid(i18n.K("mail security must be none, starttls or tls"))
	}
	if n.SMTPPort < 0 || n.SMTPPort > 65535 {
		return invalid(i18n.K("the mail server port must be 1–65535"))
	}
	if strings.ContainsAny(n.SMTPHost, " /\r\n") {
		return invalid(i18n.K("the mail server must be a host name or address"))
	}
	if n.SMTPHost != "" && n.SMTPPort == 0 {
		return invalid(i18n.K("the mail server needs a port"))
	}
	for _, v := range []string{n.FromAddress, n.FromName, n.SMTPUsername} {
		if strings.ContainsAny(v, "\r\n") {
			return invalid(i18n.K("mail settings can't contain line breaks"))
		}
	}
	if n.FromAddress != "" {
		if a, err := mail.ParseAddress(n.FromAddress); err != nil || a.Address != n.FromAddress {
			return invalid(i18n.K("the from address must be an email address like marquee@example.com"))
		}
	}
	if n.LinkURL != "" {
		if p, err := url.Parse(n.LinkURL); err != nil || (p.Scheme != "http" && p.Scheme != "https") || p.Host == "" {
			return invalid(i18n.K("the link address must be an http(s) URL"))
		}
	}
	valid := map[string]bool{}
	for _, t := range AlertTypes {
		valid[t] = true
	}
	for _, a := range n.Alerts {
		if !valid[a] {
			return invalid(i18n.K("unknown alert type \"{type}\""), "type", a)
		}
	}
	if t := n.DiskThresholdPercent; t < 1 || t > 50 {
		return invalid(i18n.K("the disk space threshold must be 1–50%"))
	}
	return nil
}

func parseClock(s string) (int, error) {
	var h, m int
	if n, err := fmt.Sscanf(s, "%d:%d", &h, &m); err != nil || n != 2 || len(s) != 5 || h > 23 || m > 59 || h < 0 || m < 0 {
		return 0, fmt.Errorf("bad clock %q", s)
	}
	return h*60 + m, nil
}

func (v VODSave) validate() error {
	for _, f := range []string{v.MoviesFolder, v.ShowsFolder} {
		if f != "" && !filepath.IsAbs(f) {
			return invalid(i18n.K("the folder \"{folder}\" to save to must be an absolute path"), "folder", f)
		}
	}
	ids, names := map[string]bool{}, map[string]bool{}
	for _, d := range v.Destinations {
		name := strings.ToLower(strings.TrimSpace(d.Name))
		switch {
		case name == "":
			return invalid(i18n.K("each save folder needs a name"))
		case names[name]:
			return invalid(i18n.K("there are two save folders named \"{name}\""), "name", strings.TrimSpace(d.Name))
		case d.ID == "" || ids[d.ID]:
			return invalid(i18n.K("each save folder needs its own id"))
		case d.Folder == "":
			return invalid(i18n.K("the save folder \"{name}\" needs a folder"), "name", d.Name)
		case !filepath.IsAbs(d.Folder):
			return invalid(i18n.K("the folder \"{folder}\" to save to must be an absolute path"), "folder", d.Folder)
		}
		switch d.Kind {
		case "movies", "shows", "both":
		default:
			return invalid(i18n.K("the save folder \"{name}\" must take movies, shows or both"), "name", d.Name)
		}
		ids[d.ID], names[name] = true, true
	}
	if v.FollowDefaultMaxGB < 0 || v.FollowDefaultMaxGB > 1_000_000 {
		return invalid(i18n.K("the size limit for followed series must be 0 (none) to 1,000,000 GB"))
	}
	switch v.Quality {
	case VODSaveOriginal, VODSaveRemux, VODSaveTranscode:
	default:
		return invalid(i18n.K("saving quality must be original, remux or transcode"))
	}
	switch v.MaxHeight {
	case 2160, 1080, 720, 480:
	default:
		return invalid(i18n.K("the resolution to save at must be 2160, 1080, 720 or 480"))
	}
	switch v.VideoCodec {
	case "hevc", "h264":
	default:
		return invalid(i18n.K("the video codec to save with must be hevc or h264"))
	}
	switch v.VideoQuality {
	case "high", "balanced", "small":
	default:
		return invalid(i18n.K("the video quality to save at must be high, balanced or small"))
	}
	if v.VideoKbps < 0 || v.VideoKbps > 200000 {
		return invalid(i18n.K("the video bitrate to save at must be 0 (use the quality) to 200000 kbps"))
	}
	switch v.Audio {
	case "copy", "aac_stereo", "aac_51":
	default:
		return invalid(i18n.K("the audio to save must be copy, aac_stereo or aac_51"))
	}
	if c := v.ConcurrentPerSource; c < 1 || c > 5 {
		return invalid(i18n.K("saves at once per source must be 1–5"))
	}
	switch v.PauseScope {
	case "source", "any":
	default:
		return invalid(i18n.K("pause while watching must be source or any"))
	}
	return nil
}
