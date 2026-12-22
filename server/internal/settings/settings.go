// Package settings stores admin-editable server settings as JSON in the settings table.
// Values are cached in memory; Update persists atomically and notifies subscribers.
package settings

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
)

const (
	keyServer   = "server_settings"
	keyServerID = "server_id"
)

type Settings struct {
	Security     Security     `json:"security"`
	General      General      `json:"general"`
	Network      Network      `json:"network"`
	RemoteAccess RemoteAccess `json:"remoteAccess"`
	Transcoder   Transcoder   `json:"transcoder"`
	Library      Library      `json:"library"`
	Metadata     Metadata     `json:"metadata"`
	Tasks        Tasks        `json:"tasks"`
	Music        Music        `json:"music"`
	Cinema       Cinema       `json:"cinema"`
	Webhooks     []Webhook    `json:"webhooks"`
	Integrations Integrations `json:"integrations"`
	AI           AI           `json:"ai"`
	// Notifications: outgoing email and admin alerts.
	Notifications Notifications `json:"notifications"`
	// VODSave saves movies-on-demand films and episodes into the library (admins only).
	VODSave VODSave `json:"vodSave"`
	// PlexSync keeps watch state, ratings, resume positions and plays in step with a Plex
	// Media Server, both ways. Exposed through /plex-sync, not /settings.
	PlexSync PlexSync `json:"plexSync"`
	// Optimize re-encodes oversized library files to save space (admins only).
	Optimize Optimize `json:"optimize"`
	// Appearance is the web app's theme and page background (USER-20). Exposed through
	// /appearance, not /settings.
	Appearance Appearance `json:"appearance"`
	// InTown shows people concerts, from the admin's own Ticketmaster key (MUSIC-27).
	InTown InTown `json:"inTown"`
	// DJ lets people use DJm Studio, the Mac DJ app, with this server (DJ-1). Off by default.
	DJ DJ `json:"dj"`
}

// DJ is for DJm Studio, the Mac DJ app (DJ-1). Off by default: while it's off nothing is analysed for DJ
// and the DJ endpoints refuse, except the status the app reads to say so.
type DJ struct {
	Enabled bool `json:"enabled"`
}

// InTown is concerts near people (MUSIC-27). Off by default.
type InTown struct {
	Enabled bool `json:"enabled"`
	// TicketmasterKey is the admin's Consumer Key. A secret: the API only says whether it's
	// set, and it's never logged.
	TicketmasterKey string `json:"ticketmasterKey"`
	// DailyBudget is the calls a day the background lookups may use.
	DailyBudget int `json:"dailyBudget"`
}

// Active reports whether In Town is on and can run.
func (t InTown) Active() bool { return t.Enabled && t.TicketmasterKey != "" }

// Appearance is how the web app looks for everyone (USER-20).
type Appearance struct {
	// ThemeID is the chosen theme; empty is the default.
	ThemeID string `json:"themeId,omitempty"`
	// AutoHolidays shows the matching holiday's theme around its date.
	AutoHolidays bool `json:"autoHolidays,omitempty"`
	// BackgroundVersion changes with each upload, for the image's URL; 0 means none is set.
	BackgroundVersion int64 `json:"backgroundVersion,omitempty"`
	// BackgroundFormat is how it's stored: png or jpg.
	BackgroundFormat string `json:"backgroundFormat,omitempty"`
	// BackgroundMode is tile (the default) or fill.
	BackgroundMode string `json:"backgroundMode,omitempty"`
	// BackgroundDim is how far the image fades towards the theme's own background, in percent,
	// so it suits whichever theme is showing, light or dark. A negative value, from when this
	// was a darken or lighten amount, means its size.
	BackgroundDim int `json:"backgroundDim"`
}

// PlexSync configures two-way sync with a Plex Media Server through its HTTP API.
type PlexSync struct {
	// URL is the Plex server's address (http://host:32400).
	URL string `json:"url"`
	// Token is the server owner's Plex token. A secret: never returned by the API, never logged.
	Token string `json:"token"`
	// Off turns Plex sync off altogether: no automatic or manual runs, and Settings hides the
	// Plex options. Off is false by default, so servers that already sync keep doing so.
	Off bool `json:"off,omitempty"`
	// Enabled turns automatic sync on (every IntervalMinutes). Manual runs work either way.
	Enabled         bool `json:"enabled"`
	IntervalMinutes int  `json:"intervalMinutes"`
	// What syncs.
	WatchState      bool `json:"watchState"`
	Ratings         bool `json:"ratings"`
	ResumePositions bool `json:"resumePositions"`
	PlayHistory     bool `json:"playHistory"`
	// PathMappings pair Plex folders with Marquee's (saved by the Plex import); empty uses
	// suggested ones.
	PathMappings []PlexPathMapping `json:"pathMappings,omitempty"`
}

// PlexPathMapping rewrites a Plex path prefix to a Marquee one.
type PlexPathMapping struct {
	Plex    string `json:"plex"`
	Marquee string `json:"marquee"`
}

// Configured reports whether a Plex server and token are set.
func (p PlexSync) Configured() bool { return p.URL != "" && p.Token != "" }

// Active reports whether sync is on and configured, so runs may happen.
func (p PlexSync) Active() bool { return !p.Off && p.Configured() }

// VODSave configures saving films and episodes from movies-on-demand (Xtream Codes) sources
// into the library's folders. An empty folder turns saving of that kind off.
type VODSave struct {
	// MoviesFolder and ShowsFolder are paths as the server sees them.
	MoviesFolder string `json:"moviesFolder"`
	ShowsFolder  string `json:"showsFolder"`
	// Quality: original (the file as it is; only an unusual container is changed, to MKV),
	// remux (to MKV, every stream copied) or transcode (the settings below).
	Quality string `json:"quality"`
	// Transcode: MaxHeight caps the resolution (never upscaled): 2160, 1080, 720 or 480.
	MaxHeight int `json:"maxHeight"`
	// VideoCodec is hevc or h264.
	VideoCodec string `json:"videoCodec"`
	// VideoQuality is a constant-quality level (high, balanced, small), used unless
	// VideoKbps (a target bitrate) is set.
	VideoQuality string `json:"videoQuality"`
	VideoKbps    int    `json:"videoKbps"`
	// Audio: copy, aac_stereo or aac_51 (at most 5.1; stereo stays stereo).
	Audio string `json:"audio"`
	// ConcurrentPerSource is how many saves run at once per source (1–5).
	ConcurrentPerSource int `json:"concurrentPerSource"`
	// ScanAfterSave scans the library whose folder holds a saved file.
	ScanAfterSave bool `json:"scanAfterSave"`
	// SkipExisting skips a title already in a library (by TMDB id) or whose file exists.
	SkipExisting bool `json:"skipExisting"`
	// PauseWhileWatching pauses saves while someone watches: from the same source (source:
	// a film or episode from it, or Live TV from the same host) or anything at all (any).
	PauseWhileWatching bool   `json:"pauseWhileWatching"`
	PauseScope         string `json:"pauseScope"`
	// RetryFailed queues failed saves again every few hours.
	RetryFailed bool `json:"retryFailed"`
	// WindowOnly downloads only during the maintenance window (Tasks); off = any time.
	WindowOnly bool `json:"windowOnly"`
	// Destinations are more folders to save to besides the two above (e.g. Anime), chosen
	// when saving ("Save to Anime").
	Destinations []VODSaveDestination `json:"destinations,omitempty"`
	// FollowEnabled lets people follow series on demand: new episodes are saved
	// automatically (counted in the follower's DVR quota). FollowDefaultMaxGB is the size
	// limit a new follow starts with, in GB (10^9 bytes); 0 = none.
	FollowEnabled      bool    `json:"followEnabled,omitempty"`
	FollowDefaultMaxGB float64 `json:"followDefaultMaxGb,omitempty"`
}

// VODSaveDestination is a folder to save to besides the default Movies and Shows ones.
type VODSaveDestination struct {
	ID     string `json:"id"`
	Name   string `json:"name"`   // shown in buttons; unique, ignoring case
	Folder string `json:"folder"` // as the server sees it
	Kind   string `json:"kind"`   // movies, shows, both
}

// Takes reports whether films (kind "movie") or episodes ("episode") can be saved there.
func (d VODSaveDestination) Takes(kind string) bool {
	switch d.Kind {
	case "both":
		return true
	case "movies":
		return kind == "movie"
	case "shows":
		return kind == "episode"
	}
	return false
}

// Destination is the destination with an id.
func (v VODSave) Destination(id string) (VODSaveDestination, bool) {
	for _, d := range v.Destinations {
		if d.ID == id {
			return d, true
		}
	}
	return VODSaveDestination{}, false
}

// VODSave quality modes.
const (
	VODSaveOriginal  = "original"
	VODSaveRemux     = "remux"
	VODSaveTranscode = "transcode"
)

// Alert types. Every alert appears in the bell; an administrator chooses which are also
// emailed (none by default, except DefaultAlerts).
const (
	AlertTaskFailed      = "task_failed"
	AlertDiskLow         = "disk_low"
	AlertRecordingFailed = "recording_failed"
	AlertSourceFailed    = "source_failed"
	AlertIntegrationDown = "integration_down"
	AlertFailedSignIns   = "failed_signins"
	AlertNewAdminDevice  = "new_admin_device"
	AlertPlaybackFailed  = "playback_failed"
	AlertVODSaveFailed   = "vod_save_failed"
	AlertVODSaveDone     = "vod_save_done"
	// AlertDVRQuota: a recording wasn't made, or older ones were removed, because its owner
	// is over their DVR quota. It isn't in the API's AlertType enum (shipped apps decode it
	// strictly); the API exposes it as NotificationSettings.dvrQuotaAlert.
	AlertDVRQuota = "dvr_quota"
	// AlertPlexSync: two-way Plex sync is failing (Plex rejects the token, or has been
	// unreachable for several runs). Like dvr_quota it isn't in the API's AlertType enum; the
	// API exposes it as NotificationSettings.plexSyncAlert.
	AlertPlexSync = "plex_sync"
	// AlertOptimizeFailed: a Large files conversion failed (not one skipped for saving too
	// little). Like dvr_quota it isn't in the API's AlertType enum; the API exposes it as
	// NotificationSettings.optimizeFailedAlert.
	AlertOptimizeFailed = "optimize_failed"
	// AlertLibraryUnreadable: a scan couldn't read one of a library's folders (offline drive,
	// permissions); its titles are kept. Like dvr_quota it isn't in the API's AlertType enum;
	// the API exposes it as NotificationSettings.libraryUnreadableAlert.
	AlertLibraryUnreadable = "library_unreadable"
	// AlertFileDamaged ("New file is damaged"): the Check new files task found a new video
	// file whose start or end doesn't decode, or whose length is wrong. Like dvr_quota it
	// isn't in the API's AlertType enum, and it has no API flag yet, so it isn't emailed (it
	// shows in the bell and goes to webhooks).
	AlertFileDamaged = "file_damaged"
	// AlertUpdateAvailable: a newer Marquee release is out (General.CheckForUpdates). Its
	// notification stays in the bell until an administrator dismisses it. Like dvr_quota it
	// isn't in the API's AlertType enum; the API exposes it as
	// NotificationSettings.updateAvailableAlert.
	AlertUpdateAvailable = "update_available"
)

// AlertTypes lists every alert type.
var AlertTypes = []string{AlertTaskFailed, AlertDiskLow, AlertRecordingFailed, AlertSourceFailed,
	AlertIntegrationDown, AlertFailedSignIns, AlertNewAdminDevice, AlertPlaybackFailed, AlertVODSaveFailed, AlertVODSaveDone, AlertDVRQuota, AlertPlexSync,
	AlertOptimizeFailed, AlertLibraryUnreadable, AlertFileDamaged, AlertUpdateAvailable}

// DefaultAlerts are on for new servers, and were turned on once for existing ones by the
// alerts version 2 upgrade (an admin can turn them off; they stay off).
var DefaultAlerts = []string{AlertVODSaveFailed, AlertOptimizeFailed, AlertLibraryUnreadable, AlertUpdateAvailable}

// AlertsVersion is the current Notifications.AlertsVersion.
const AlertsVersion = 4

// Notifications configures outgoing email (SMTP) and which alerts administrators get.
type Notifications struct {
	SMTPHost     string `json:"smtpHost"`
	SMTPPort     int    `json:"smtpPort"`
	SMTPSecurity string `json:"smtpSecurity"` // none, starttls, tls
	SMTPUsername string `json:"smtpUsername"`
	SMTPPassword string `json:"smtpPassword"`
	FromAddress  string `json:"fromAddress"`
	FromName     string `json:"fromName"`
	// LinkURL is the address used in links in mail (reset links); empty = the remote URL.
	LinkURL string `json:"linkUrl"`
	// Alerts are the alert types that are emailed (every alert appears in the bell).
	Alerts []string `json:"alerts"`
	// RecipientsAllAdmins mails every administrator with an email address; otherwise
	// Recipients lists the administrators (user ids) who get alert mail.
	RecipientsAllAdmins bool    `json:"recipientsAllAdmins"`
	Recipients          []int64 `json:"recipients"`
	// DiskThresholdPercent: alert when a volume has less free space than this.
	DiskThresholdPercent int `json:"diskThresholdPercent"`
	// AlertsVersion records the one-time alert upgrades applied (see upgradeAlerts), so
	// alerts turned on by an upgrade aren't turned on again after an admin turns them off.
	AlertsVersion int `json:"alertsVersion"`
}

// MailConfigured reports whether outgoing mail is set up.
func (n Notifications) MailConfigured() bool {
	return n.SMTPHost != "" && n.SMTPPort > 0 && n.FromAddress != ""
}

// AlertOn reports whether an alert type is turned on.
func (n Notifications) AlertOn(kind string) bool {
	for _, a := range n.Alerts {
		if a == kind {
			return true
		}
	}
	return false
}

// LinkBase is the address links in mail start with: the link URL, else the remote URL, else
// empty (links can't be made). It never comes from a request's Host header.
func (s Settings) LinkBase() string {
	if u := strings.TrimRight(strings.TrimSpace(s.Notifications.LinkURL), "/"); u != "" {
		return u
	}
	return strings.TrimRight(strings.TrimSpace(s.RemoteAccess.RemoteURL), "/")
}

// AI is the optional language model (a local Ollama) that makes Muse and recommendations
// smarter. With Enabled off, or Ollama unreachable, everything works as without it.
type AI struct {
	Enabled    bool   `json:"enabled"`
	URL        string `json:"url"`
	ChatModel  string `json:"chatModel"`
	EmbedModel string `json:"embedModel"`
	// UnloadMinutes is sent as keep_alive on every request, so Ollama frees the GPU after
	// this much idle time (0 = right after each request).
	UnloadMinutes int `json:"unloadMinutes"`
	// Per-feature switches, used only while Enabled is on.
	UnderstandPrompts bool `json:"understandPrompts"`
	RerankMovies      bool `json:"rerankMovies"`
	LyricsThemes      bool `json:"lyricsThemes"`
	Reasons           bool `json:"reasons"`
	// LearnFromBehaviour uses skips, abandoned titles and ratings; it needs no model, so
	// it works with Enabled off.
	LearnFromBehaviour bool `json:"learnFromBehaviour"`
}

// On reports whether the model may be used for a feature switched on by flag.
func (a AI) On(flag bool) bool { return a.Enabled && flag }

// Integrations are other services on the network Marquee talks to.
type Integrations struct {
	// Seerr takes requests for titles that aren't in the library (REQ-1).
	SeerrURL    string `json:"seerrUrl"`
	SeerrAPIKey string `json:"seerrApiKey"`
	// Last.fm scrobbling (MUSIC-12): the owner's API account (www.last.fm/api/account/create).
	LastFMAPIKey string `json:"lastFmApiKey"`
	LastFMSecret string `json:"lastFmSecret"`
	// Bazarr finds and downloads subtitles for movies and episodes (META-12).
	BazarrURL    string `json:"bazarrUrl"`
	BazarrAPIKey string `json:"bazarrApiKey"`
	// LiveTVSources feed Live TV (LIVE-1).
	LiveTVSources []LiveTVSource `json:"liveTvSources"`
	// DVR padding in minutes (LIVE-5).
	DVRPaddingBefore int `json:"dvrPaddingBefore"`
	DVRPaddingAfter  int `json:"dvrPaddingAfter"`
	// Commercials is what happens to finished recordings (and, nightly, older ones):
	// CommercialsOff, CommercialsDetect (find the breaks with Comskip, leave the file) or
	// CommercialsRemove (cut them out; the original goes to the media trash). Off by default,
	// since removing changes files.
	Commercials string `json:"commercials"`
	// DVRDefaultQuotaGB is every user's recording quota unless their own overrides it
	// (0 = unlimited). DVRQuotaAction is what happens when a recording is due and its owner
	// is at or over quota: DVRQuotaBlock (it isn't recorded) or DVRQuotaDeleteOldest (their
	// oldest recordings they've watched go to the media trash to make room).
	DVRDefaultQuotaGB int    `json:"dvrDefaultQuotaGB"`
	DVRQuotaAction    string `json:"dvrQuotaAction"`
	// DVRFolder is where new recordings go ("" = the server's configured recordings
	// folder). Recordings made before a change stay where they are.
	DVRFolder string `json:"dvrFolder"`
	// Movies on demand under Live TV (LIVE-6): off until the admin turns it on.
	VODEnabled bool        `json:"vodEnabled"`
	VODSources []VODSource `json:"vodSources"`
	// VODAutoRefresh reloads the movie sources' lists every VODRefreshHours (1–48) after
	// the last successful refresh; off, they reload only when an admin presses Refresh (and
	// at start for a source that has never loaded).
	VODAutoRefresh  bool `json:"vodAutoRefresh"`
	VODRefreshHours int  `json:"vodRefreshHours"`
}

// VODSource is an M3U playlist of films (e.g. Pluto TV's on-demand movies), or an Xtream
// Codes server's VOD (e.g. Dispatcharr's, with a user and its XC password).
type VODSource struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Kind string `json:"kind,omitempty"` // m3u ("" before Xtream Codes sources existed), xtream
	URL  string `json:"url"`
	// Username and Password sign in to an Xtream Codes server. The password is a secret:
	// never returned by the API, never logged.
	Username  string `json:"username,omitempty"`
	Password  string `json:"password,omitempty"`
	UserAgent string `json:"userAgent"`
	Enabled   bool   `json:"enabled"`
}

// DVR quota actions.
const (
	DVRQuotaBlock        = "block"
	DVRQuotaDeleteOldest = "deleteOldest"
)

// Commercials settings.
const (
	CommercialsOff    = "off"
	CommercialsDetect = "detect"
	CommercialsRemove = "remove"
)

// VODKindXtream is an Xtream Codes source; anything else is an M3U playlist.
const VODKindXtream = "xtream"

// Xtream reports whether the source is an Xtream Codes server.
func (s VODSource) Xtream() bool { return s.Kind == VODKindXtream }

// LiveTVSource is an M3U playlist with its XMLTV guide, or a Dispatcharr server.
type LiveTVSource struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Kind      string `json:"kind"` // m3u, dispatcharr
	URL       string `json:"url"`
	EPGURL    string `json:"epgUrl"`
	UserAgent string `json:"userAgent"`
	Enabled   bool   `json:"enabled"`
	// MaxStreams is how many connections the provider allows at once (0 = unlimited).
	MaxStreams int `json:"maxStreams,omitempty"`
}

// Webhook is a URL told about events (ADM-5).
type Webhook struct {
	ID      string   `json:"id"`
	Name    string   `json:"name"`
	URL     string   `json:"url"`
	Secret  string   `json:"secret"` // signs payloads (HMAC-SHA256) when set
	Events  []string `json:"events"`
	Enabled bool     `json:"enabled"`
}

// Cinema plays trailers (and a pre-roll video) before movies (PLAY-18).
type Cinema struct {
	Trailers      int    `json:"trailers"` // 0–5; 0 = off
	PrerollItemID *int64 `json:"prerollItemId,omitempty"`
}

// Music configures the M6.5 music features.
type Music struct {
	SoundprintAnalysis bool `json:"soundprintAnalysis"`
	OnlineLyrics       bool `json:"onlineLyrics"`
	LoudnessAnalysis   bool `json:"loudnessAnalysis"`
	// ArtistDetails looks artists and albums up on MusicBrainz (and bios on Wikipedia).
	ArtistDetails bool `json:"artistDetails"`
	// SoundModel is the Soundprint sound model wanted: "general" or "music". Another than the
	// one in use is tried on the library and compared before switching (MUSIC-1).
	SoundModel string `json:"soundModel"`
	// CommunityData fetches similar artists and tags from ListenBrainz (and Last.fm with an
	// API key) for radios, mixes, moods and Muse (MUSIC-15).
	CommunityData bool `json:"communityData"`
	// SmartMixes runs the DJ analysis (with or without the DJ app) so mixes and radios order
	// by the analysed tempo and key and players' crossfades skip silence and land on the bar
	// (MUSIC-9, MUSIC-17). Off by default.
	SmartMixes bool `json:"smartMixes"`
}

type Security struct {
	// PinSignIn is where profiles may sign in with a PIN: off, local, everywhere.
	PinSignIn string `json:"pinSignIn"`
}

type General struct {
	ServerName       string `json:"serverName"`
	MetadataLanguage string `json:"metadataLanguage"`
	// RatingPrompt asks people to rate a movie or episode when they finish it (USER-19).
	RatingPrompt bool `json:"ratingPrompt"`
	// Muse lets people describe music, movies and shows in words (USER-15, MUSIC-5). On by default.
	Muse bool `json:"muse"`
	// CheckForUpdates asks GitHub once a day for the latest Marquee release and tells the
	// administrators when a newer one is out (ADM-5). On by default.
	CheckForUpdates bool `json:"checkForUpdates"`
}

type Network struct {
	LANSubnets     []string `json:"lanSubnets"`
	LANURL         string   `json:"lanUrl"`
	BonjourEnabled bool     `json:"bonjourEnabled"`
}

type RemoteAccess struct {
	Enabled                  bool   `json:"enabled"`
	RemoteURL                string `json:"remoteUrl"`
	UploadSpeedKbps          int    `json:"uploadSpeedKbps"`
	TotalRemoteLimitKbps     int    `json:"totalRemoteLimitKbps"`
	PerStreamRemoteLimitKbps int    `json:"perStreamRemoteLimitKbps"`
	MinStreamKbps            int    `json:"minStreamKbps"`
}

type QualityRung struct {
	Label     string `json:"label"`
	MaxHeight int    `json:"maxHeight"`
	VideoKbps int    `json:"videoKbps"`
}

type Transcoder struct {
	EncoderOrder            []string      `json:"encoderOrder"`
	MaxConcurrentTranscodes int           `json:"maxConcurrentTranscodes"`
	Preset                  string        `json:"preset"`
	PreferHEVCRemote        bool          `json:"preferHevcRemote"`
	ToneMapping             bool          `json:"toneMapping"`
	ThrottleSegmentsAhead   int           `json:"throttleSegmentsAhead"`
	RemoteLadder            []QualityRung `json:"remoteLadder"`
	// NVENCSessions is how many NVENC encodes may run at once before new jobs go to
	// Quick Sync or the CPU (consumer NVIDIA drivers cap concurrent sessions). 0 = no cap.
	NVENCSessions int `json:"nvencSessions"`
	// EncodersVersion records the one-time encoder order upgrades applied (see
	// upgradeEncoders), so an encoder an admin took out stays out.
	EncodersVersion int `json:"encodersVersion"`
}

// EncodersVersion is the current Transcoder.EncodersVersion.
const EncodersVersion = 1

type Library struct {
	WatchFilesystem         bool     `json:"watchFilesystem"`
	ScanOnStartup           bool     `json:"scanOnStartup"`
	IgnorePatterns          []string `json:"ignorePatterns"`
	BrowseRoots             []string `json:"browseRoots"`
	WatchedThresholdPercent int      `json:"watchedThresholdPercent"`
	Trickplay               bool     `json:"trickplay"`
	DetectIntros            bool     `json:"detectIntros"`
	// AllowMediaDeletion lets admins delete media files from Library Health; they move to
	// a .marquee-trash folder in the library folder and are removed after 30 days.
	AllowMediaDeletion bool `json:"allowMediaDeletion"`
}

type Metadata struct {
	TMDBAPIKey           string `json:"tmdbApiKey"`
	FanartAPIKey         string `json:"fanartApiKey"`
	OpenSubtitlesAPIKey  string `json:"openSubtitlesApiKey"`
	OpenSubtitlesUser    string `json:"openSubtitlesUsername"`
	OpenSubtitlesPass    string `json:"openSubtitlesPassword"`
	OMDbAPIKey           string `json:"omdbApiKey"`
	OMDbDailyLimit       int    `json:"omdbDailyLimit"`
	AnimeEpisodeOrdering string `json:"animeEpisodeOrdering"`
}

type Tasks struct {
	MaintenanceWindowStart string `json:"maintenanceWindowStart"`
	MaintenanceWindowHours int    `json:"maintenanceWindowHours"`
	BackupRetention        int    `json:"backupRetention"` // days to keep nightly backups
	// Disabled are the ids of the scheduled tasks turned off: they don't run on their
	// schedule or automatically (Run now still works). Empty = all on.
	Disabled []string `json:"disabled,omitempty"`
}

// Defaults are applied first; stored JSON is unmarshalled over them, so new settings
// added in later versions pick up their defaults automatically.
func Defaults() Settings {
	return Settings{
		Security: Security{PinSignIn: "local"},
		General:  General{ServerName: "Marquee", MetadataLanguage: "en-US", Muse: true, CheckForUpdates: true},
		// A new background starts part way to the theme's own, so text on it stays readable.
		Appearance: Appearance{BackgroundMode: "tile", BackgroundDim: 40},
		Network: Network{
			LANSubnets:     []string{"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"},
			BonjourEnabled: true,
		},
		RemoteAccess: RemoteAccess{
			Enabled:       true,
			MinStreamKbps: 1500,
		},
		Transcoder: Transcoder{
			EncoderOrder:            []string{"nvenc", "qsv", "vaapi", "software"},
			EncodersVersion:         EncodersVersion,
			MaxConcurrentTranscodes: 12,
			Preset:                  "balanced",
			PreferHEVCRemote:        true,
			ToneMapping:             true,
			ThrottleSegmentsAhead:   10,
			NVENCSessions:           8,
			RemoteLadder: []QualityRung{
				{Label: "1080p 12 Mbps", MaxHeight: 1080, VideoKbps: 12000},
				{Label: "1080p 8 Mbps", MaxHeight: 1080, VideoKbps: 8000},
				{Label: "720p 4 Mbps", MaxHeight: 720, VideoKbps: 4000},
				{Label: "480p 1.5 Mbps", MaxHeight: 480, VideoKbps: 1500},
				{Label: "360p 750 kbps", MaxHeight: 360, VideoKbps: 750},
			},
		},
		Library: Library{
			WatchFilesystem:         true,
			ScanOnStartup:           false,
			IgnorePatterns:          []string{"*_staging.*", "*.part", "*.partial", "*.tmp", "*sample*", ".*"},
			BrowseRoots:             []string{"/media"},
			WatchedThresholdPercent: 90,
			Trickplay:               true,
			DetectIntros:            true,
		},
		Metadata: Metadata{AnimeEpisodeOrdering: "seasonal", OMDbDailyLimit: 950},
		Tasks:    Tasks{MaintenanceWindowStart: "03:00", MaintenanceWindowHours: 4, BackupRetention: 7},
		Music:    Music{SoundprintAnalysis: true, OnlineLyrics: false, LoudnessAnalysis: true, ArtistDetails: true, SoundModel: "general", CommunityData: true},
		Integrations: Integrations{DVRPaddingBefore: 1, DVRPaddingAfter: 3, Commercials: CommercialsOff, DVRQuotaAction: DVRQuotaBlock,
			VODAutoRefresh: true, VODRefreshHours: 6},
		Notifications: Notifications{SMTPPort: 587, SMTPSecurity: "starttls", FromName: "Marquee",
			RecipientsAllAdmins: true, DiskThresholdPercent: 10, Alerts: append([]string{}, DefaultAlerts...), AlertsVersion: AlertsVersion},
		VODSave: VODSave{Quality: VODSaveOriginal, MaxHeight: 1080, VideoCodec: "hevc", VideoQuality: "balanced",
			Audio: "copy", ConcurrentPerSource: 1, ScanAfterSave: true, SkipExisting: true,
			PauseWhileWatching: true, PauseScope: "source", RetryFailed: true},
		PlexSync: PlexSync{IntervalMinutes: 30, WatchState: true, Ratings: true, ResumePositions: true, PlayHistory: true},
		Optimize: defaultOptimize(),
		InTown:   InTown{DailyBudget: 2000},
		AI: AI{URL: "http://127.0.0.1:11434", ChatModel: "qwen3:8b", EmbedModel: "mxbai-embed-large", UnloadMinutes: 5,
			UnderstandPrompts: true, RerankMovies: true, LyricsThemes: true, Reasons: true, LearnFromBehaviour: true},
	}
}

type Store struct {
	db  *sql.DB
	mu  sync.RWMutex
	cur Settings
	// notifyMu delivers updates to subscribers one at a time, in the order they were saved.
	// Subscribers must not call Update.
	notifyMu sync.Mutex
	serverID string
	subs     []func(Settings)
}

func Open(ctx context.Context, db *sql.DB) (*Store, error) {
	s := &Store{db: db, cur: Defaults()}
	var raw string
	err := db.QueryRowContext(ctx, `SELECT value FROM settings WHERE key = ?`, keyServer).Scan(&raw)
	switch {
	case errors.Is(err, sql.ErrNoRows):
	case err != nil:
		return nil, err
	default:
		// Stored settings without an alerts or encoders version predate those upgrades.
		s.cur.Notifications.AlertsVersion = 0
		s.cur.Transcoder.EncodersVersion = 0
		if err := json.Unmarshal([]byte(raw), &s.cur); err != nil {
			return nil, fmt.Errorf("decode settings: %w", err)
		}
		alerts := upgradeAlerts(&s.cur.Notifications)
		if upgradeEncoders(&s.cur.Transcoder) || alerts {
			if out, err := json.Marshal(s.cur); err == nil {
				if _, err := db.ExecContext(ctx, `UPDATE settings SET value = ? WHERE key = ?`, string(out), keyServer); err != nil {
					return nil, fmt.Errorf("upgrade settings: %w", err)
				}
			}
		}
	}
	if err := s.loadServerID(ctx); err != nil {
		return nil, err
	}
	return s, nil
}

// upgradeAlerts applies the one-time alert upgrades not applied yet, reporting whether
// anything changed. Version 2 turns on the VOD download and Large files conversion failure
// alerts; version 3 the unreadable library folder alert.
func upgradeAlerts(n *Notifications) bool {
	if n.AlertsVersion >= AlertsVersion {
		return false
	}
	if n.AlertsVersion < 2 {
		for _, a := range []string{AlertVODSaveFailed, AlertOptimizeFailed} {
			if !n.AlertOn(a) {
				n.Alerts = append(n.Alerts, a)
			}
		}
	}
	if n.AlertsVersion < 3 && !n.AlertOn(AlertLibraryUnreadable) {
		n.Alerts = append(n.Alerts, AlertLibraryUnreadable)
	}
	if n.AlertsVersion < 4 && !n.AlertOn(AlertUpdateAvailable) {
		n.Alerts = append(n.Alerts, AlertUpdateAvailable)
	}
	n.AlertsVersion = AlertsVersion
	return true
}

// upgradeEncoders applies the one-time encoder order upgrades not applied yet, reporting
// whether anything changed. Version 1 adds VA-API (AMD, and Intel through VA-API) after
// Quick Sync, before the CPU.
func upgradeEncoders(t *Transcoder) bool {
	if t.EncodersVersion >= EncodersVersion {
		return false
	}
	if t.EncodersVersion < 1 && !slices.Contains(t.EncoderOrder, "vaapi") {
		at := slices.Index(t.EncoderOrder, "software")
		if at < 0 {
			at = len(t.EncoderOrder)
		}
		t.EncoderOrder = slices.Insert(slices.Clone(t.EncoderOrder), at, "vaapi")
	}
	t.EncodersVersion = EncodersVersion
	return true
}

func (s *Store) loadServerID(ctx context.Context) error {
	err := s.db.QueryRowContext(ctx, `SELECT value FROM settings WHERE key = ?`, keyServerID).Scan(&s.serverID)
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	b := make([]byte, 16)
	rand.Read(b)
	s.serverID = hex.EncodeToString(b)
	_, err = s.db.ExecContext(ctx, `INSERT INTO settings(key, value) VALUES (?, ?)`, keyServerID, s.serverID)
	return err
}

// ServerID is a stable random identifier clients use to recognise this server across addresses.
func (s *Store) ServerID() string { return s.serverID }

// Get returns a copy of the current settings.
func (s *Store) Get() Settings {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return clone(s.cur)
}

// Update applies fn to a copy of the settings, validates, persists, then swaps it in.
func (s *Store) Update(ctx context.Context, fn func(*Settings) error) (Settings, error) {
	s.mu.Lock()
	next := clone(s.cur)
	if err := fn(&next); err != nil {
		s.mu.Unlock()
		return Settings{}, err
	}
	if err := next.Validate(); err != nil {
		s.mu.Unlock()
		return Settings{}, err
	}
	raw, err := json.Marshal(next)
	if err != nil {
		s.mu.Unlock()
		return Settings{}, err
	}
	_, err = s.db.ExecContext(ctx, `INSERT INTO settings(key, value) VALUES (?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value,
		updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`, keyServer, string(raw))
	if err != nil {
		s.mu.Unlock()
		return Settings{}, err
	}
	s.cur = next
	subs := append([]func(Settings){}, s.subs...)
	s.notifyMu.Lock() // taken before mu is released, so notifications keep the save order
	s.mu.Unlock()
	defer s.notifyMu.Unlock()
	for _, fn := range subs {
		fn(clone(next))
	}
	return clone(next), nil
}

// Subscribe registers fn to be called after every successful update.
func (s *Store) Subscribe(fn func(Settings)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.subs = append(s.subs, fn)
}

func clone(in Settings) Settings {
	raw, _ := json.Marshal(in)
	var out Settings
	_ = json.Unmarshal(raw, &out)
	return out
}
