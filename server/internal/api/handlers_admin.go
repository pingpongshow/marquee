package api

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"log/slog"
	"marquee/internal/i18n"
	"marquee/internal/speedtest"
	"path/filepath"
	"strings"

	"marquee/internal/library"
	"marquee/internal/scanner"
	"marquee/internal/settings"
)

// ---------- settings ----------

func toAPISettings(s settings.Settings) ServerSettings {
	order := make([]EncoderKind, len(s.Transcoder.EncoderOrder))
	for i, e := range s.Transcoder.EncoderOrder {
		order[i] = EncoderKind(e)
	}
	ladder := make([]QualityRung, len(s.Transcoder.RemoteLadder))
	for i, r := range s.Transcoder.RemoteLadder {
		ladder[i] = QualityRung{Label: r.Label, MaxHeight: r.MaxHeight, VideoKbps: r.VideoKbps}
	}
	return ServerSettings{
		Security: SecuritySettings{PinSignIn: ptr(SecuritySettingsPinSignIn(s.Security.PinSignIn))},
		General: GeneralSettings{ServerName: ptr(s.General.ServerName), MetadataLanguage: ptr(s.General.MetadataLanguage), RatingPrompt: ptr(s.General.RatingPrompt), Muse: ptr(s.General.Muse),
			CheckForUpdates: ptr(s.General.CheckForUpdates)},
		Network: NetworkSettings{
			LanSubnets:     ptr(append([]string{}, s.Network.LANSubnets...)),
			LanUrl:         ptr(s.Network.LANURL),
			BonjourEnabled: ptr(s.Network.BonjourEnabled),
		},
		RemoteAccess: RemoteAccessSettings{
			Enabled:                  ptr(s.RemoteAccess.Enabled),
			RemoteUrl:                ptr(s.RemoteAccess.RemoteURL),
			UploadSpeedKbps:          ptr(s.RemoteAccess.UploadSpeedKbps),
			TotalRemoteLimitKbps:     ptr(s.RemoteAccess.TotalRemoteLimitKbps),
			PerStreamRemoteLimitKbps: ptr(s.RemoteAccess.PerStreamRemoteLimitKbps),
			MinStreamKbps:            ptr(s.RemoteAccess.MinStreamKbps),
		},
		Transcoder: TranscoderSettings{
			EncoderOrder:            &order,
			MaxConcurrentTranscodes: ptr(s.Transcoder.MaxConcurrentTranscodes),
			Preset:                  ptr(TranscoderSettingsPreset(s.Transcoder.Preset)),
			PreferHevcRemote:        ptr(s.Transcoder.PreferHEVCRemote),
			ToneMapping:             ptr(s.Transcoder.ToneMapping),
			ThrottleSegmentsAhead:   ptr(s.Transcoder.ThrottleSegmentsAhead),
			NvencSessions:           ptr(s.Transcoder.NVENCSessions),
			RemoteLadder:            &ladder,
		},
		Library: LibraryGlobalSettings{
			WatchFilesystem:         ptr(s.Library.WatchFilesystem),
			ScanOnStartup:           ptr(s.Library.ScanOnStartup),
			IgnorePatterns:          ptr(append([]string{}, s.Library.IgnorePatterns...)),
			BrowseRoots:             ptr(append([]string{}, s.Library.BrowseRoots...)),
			WatchedThresholdPercent: ptr(s.Library.WatchedThresholdPercent),
			Trickplay:               ptr(s.Library.Trickplay),
			DetectIntros:            ptr(s.Library.DetectIntros),
			AllowMediaDeletion:      ptr(s.Library.AllowMediaDeletion),
		},
		Metadata: MetadataSettings{
			TmdbApiKeySet:            ptr(s.Metadata.TMDBAPIKey != ""),
			FanartApiKeySet:          ptr(s.Metadata.FanartAPIKey != ""),
			OpenSubtitlesApiKeySet:   ptr(s.Metadata.OpenSubtitlesAPIKey != ""),
			OpenSubtitlesUsername:    nz(s.Metadata.OpenSubtitlesUser),
			OpenSubtitlesPasswordSet: ptr(s.Metadata.OpenSubtitlesPass != ""),
			OmdbApiKeySet:            ptr(s.Metadata.OMDbAPIKey != ""),
			OmdbDailyLimit:           ptr(s.Metadata.OMDbDailyLimit),
			AnimeEpisodeOrdering:     ptr(MetadataSettingsAnimeEpisodeOrdering(s.Metadata.AnimeEpisodeOrdering)),
		},
		Tasks: TaskSettings{
			MaintenanceWindowStart: ptr(s.Tasks.MaintenanceWindowStart),
			MaintenanceWindowHours: ptr(s.Tasks.MaintenanceWindowHours),
			BackupRetention:        ptr(s.Tasks.BackupRetention),
			Disabled:               ptr(append([]string{}, s.Tasks.Disabled...)),
		},
		Music: &MusicSettings{
			SoundprintAnalysis: ptr(s.Music.SoundprintAnalysis),
			OnlineLyrics:       ptr(s.Music.OnlineLyrics),
			LoudnessAnalysis:   ptr(s.Music.LoudnessAnalysis),
			ArtistDetails:      ptr(s.Music.ArtistDetails),
			SoundModel:         ptr(MusicSettingsSoundModel(soundModelOr(s.Music.SoundModel))),
			CommunityData:      ptr(s.Music.CommunityData),
			SmartMixes:         ptr(s.Music.SmartMixes),
		},
		InTown: &InTownSettings{
			Enabled:            ptr(s.InTown.Enabled),
			TicketmasterKeySet: ptr(s.InTown.TicketmasterKey != ""),
			DailyBudget:        ptr(s.InTown.DailyBudget),
		},
		Cinema: &CinemaSettings{Trailers: ptr(s.Cinema.Trailers), PrerollItemId: s.Cinema.PrerollItemID},
		Dj:     &DjSettings{Enabled: ptr(s.DJ.Enabled)},
		Integrations: &IntegrationSettings{
			SeerrUrl:          ptr(s.Integrations.SeerrURL),
			SeerrApiKeySet:    ptr(s.Integrations.SeerrAPIKey != ""),
			LastFmConfigured:  ptr(s.Integrations.LastFMAPIKey != "" && s.Integrations.LastFMSecret != ""),
			BazarrUrl:         ptr(s.Integrations.BazarrURL),
			BazarrApiKeySet:   ptr(s.Integrations.BazarrAPIKey != ""),
			LiveTvSources:     ptr(toAPILiveSources(s.Integrations.LiveTVSources)),
			DvrPaddingBefore:  ptr(s.Integrations.DVRPaddingBefore),
			DvrPaddingAfter:   ptr(s.Integrations.DVRPaddingAfter),
			Commercials:       ptr(IntegrationSettingsCommercials(s.Integrations.Commercials)),
			DvrDefaultQuotaGb: ptr(s.Integrations.DVRDefaultQuotaGB),
			DvrQuotaAction:    ptr(IntegrationSettingsDvrQuotaAction(s.Integrations.DVRQuotaAction)),
			DvrFolder:         ptr(s.Integrations.DVRFolder),
			VodEnabled:        ptr(s.Integrations.VODEnabled),
			VodAutoRefresh:    ptr(s.Integrations.VODAutoRefresh),
			VodRefreshHours:   ptr(s.Integrations.VODRefreshHours),
			VodSources:        ptr(toAPIVodSources(s.Integrations.VODSources)),
		},
		Webhooks:      ptr(toAPIWebhooks(s.Webhooks)),
		Notifications: toAPINotifications(s.Notifications),
		VodSave:       toAPIVodSaveSettings(s.VODSave),
		Ai: &AiSettings{
			Enabled: ptr(s.AI.Enabled), Url: ptr(s.AI.URL), ChatModel: ptr(s.AI.ChatModel), EmbedModel: ptr(s.AI.EmbedModel),
			UnloadMinutes: ptr(s.AI.UnloadMinutes), UnderstandPrompts: ptr(s.AI.UnderstandPrompts), RerankMovies: ptr(s.AI.RerankMovies),
			LyricsThemes: ptr(s.AI.LyricsThemes), Reasons: ptr(s.AI.Reasons), LearnFromBehaviour: ptr(s.AI.LearnFromBehaviour),
		},
	}
}

func toAPIWebhooks(ws []settings.Webhook) []Webhook {
	out := make([]Webhook, len(ws))
	for i, w := range ws {
		ev := make([]WebhookEvents, len(w.Events))
		for j, e := range w.Events {
			ev[j] = WebhookEvents(e)
		}
		out[i] = Webhook{Id: ptr(w.ID), Name: w.Name, Url: w.URL, Secret: nz(w.Secret), Events: ev, Enabled: w.Enabled}
	}
	return out
}

func set[T any](dst *T, src *T) {
	if src != nil {
		*dst = *src
	}
}

// applySettingsUpdate copies every non-nil field of u onto s.
func applySettingsUpdate(s *settings.Settings, u ServerSettingsUpdate) {
	if sec := u.Security; sec != nil && sec.PinSignIn != nil {
		s.Security.PinSignIn = string(*sec.PinSignIn)
	}
	if g := u.General; g != nil {
		set(&s.General.ServerName, g.ServerName)
		set(&s.General.RatingPrompt, g.RatingPrompt)
		set(&s.General.Muse, g.Muse)
		set(&s.General.CheckForUpdates, g.CheckForUpdates)
		set(&s.General.MetadataLanguage, g.MetadataLanguage)
	}
	if n := u.Network; n != nil {
		set(&s.Network.LANSubnets, n.LanSubnets)
		set(&s.Network.LANURL, n.LanUrl)
		set(&s.Network.BonjourEnabled, n.BonjourEnabled)
	}
	if r := u.RemoteAccess; r != nil {
		set(&s.RemoteAccess.Enabled, r.Enabled)
		set(&s.RemoteAccess.RemoteURL, r.RemoteUrl)
		set(&s.RemoteAccess.UploadSpeedKbps, r.UploadSpeedKbps)
		set(&s.RemoteAccess.TotalRemoteLimitKbps, r.TotalRemoteLimitKbps)
		set(&s.RemoteAccess.PerStreamRemoteLimitKbps, r.PerStreamRemoteLimitKbps)
		set(&s.RemoteAccess.MinStreamKbps, r.MinStreamKbps)
	}
	if t := u.Transcoder; t != nil {
		if t.EncoderOrder != nil {
			s.Transcoder.EncoderOrder = make([]string, len(*t.EncoderOrder))
			for i, e := range *t.EncoderOrder {
				s.Transcoder.EncoderOrder[i] = string(e)
			}
		}
		set(&s.Transcoder.MaxConcurrentTranscodes, t.MaxConcurrentTranscodes)
		if t.Preset != nil {
			s.Transcoder.Preset = string(*t.Preset)
		}
		set(&s.Transcoder.PreferHEVCRemote, t.PreferHevcRemote)
		set(&s.Transcoder.ToneMapping, t.ToneMapping)
		set(&s.Transcoder.ThrottleSegmentsAhead, t.ThrottleSegmentsAhead)
		set(&s.Transcoder.NVENCSessions, t.NvencSessions)
		if t.RemoteLadder != nil {
			s.Transcoder.RemoteLadder = make([]settings.QualityRung, len(*t.RemoteLadder))
			for i, r := range *t.RemoteLadder {
				s.Transcoder.RemoteLadder[i] = settings.QualityRung{Label: r.Label, MaxHeight: r.MaxHeight, VideoKbps: r.VideoKbps}
			}
		}
	}
	if l := u.Library; l != nil {
		set(&s.Library.WatchFilesystem, l.WatchFilesystem)
		set(&s.Library.ScanOnStartup, l.ScanOnStartup)
		set(&s.Library.IgnorePatterns, l.IgnorePatterns)
		set(&s.Library.BrowseRoots, l.BrowseRoots)
		set(&s.Library.WatchedThresholdPercent, l.WatchedThresholdPercent)
		set(&s.Library.Trickplay, l.Trickplay)
		set(&s.Library.DetectIntros, l.DetectIntros)
		set(&s.Library.AllowMediaDeletion, l.AllowMediaDeletion)
	}
	if m := u.Metadata; m != nil {
		set(&s.Metadata.TMDBAPIKey, m.TmdbApiKey)
		set(&s.Metadata.FanartAPIKey, m.FanartApiKey)
		set(&s.Metadata.OpenSubtitlesAPIKey, m.OpenSubtitlesApiKey)
		set(&s.Metadata.OpenSubtitlesUser, m.OpenSubtitlesUsername)
		set(&s.Metadata.OpenSubtitlesPass, m.OpenSubtitlesPassword)
		set(&s.Metadata.OMDbAPIKey, m.OmdbApiKey)
		set(&s.Metadata.OMDbDailyLimit, m.OmdbDailyLimit)
		if m.AnimeEpisodeOrdering != nil {
			s.Metadata.AnimeEpisodeOrdering = string(*m.AnimeEpisodeOrdering)
		}
	}
	if t := u.Tasks; t != nil {
		set(&s.Tasks.MaintenanceWindowStart, t.MaintenanceWindowStart)
		set(&s.Tasks.MaintenanceWindowHours, t.MaintenanceWindowHours)
		set(&s.Tasks.BackupRetention, t.BackupRetention)
		if t.Disabled != nil {
			s.Tasks.Disabled = append([]string{}, *t.Disabled...)
		}
	}
	if t := u.InTown; t != nil {
		set(&s.InTown.Enabled, t.Enabled)
		set(&s.InTown.DailyBudget, t.DailyBudget)
		if t.TicketmasterKey != nil {
			s.InTown.TicketmasterKey = strings.TrimSpace(*t.TicketmasterKey)
		}
	}
	if d := u.Dj; d != nil {
		set(&s.DJ.Enabled, d.Enabled)
	}
	if m := u.Music; m != nil {
		set(&s.Music.SoundprintAnalysis, m.SoundprintAnalysis)
		set(&s.Music.OnlineLyrics, m.OnlineLyrics)
		set(&s.Music.LoudnessAnalysis, m.LoudnessAnalysis)
		set(&s.Music.ArtistDetails, m.ArtistDetails)
		set(&s.Music.CommunityData, m.CommunityData)
		set(&s.Music.SmartMixes, m.SmartMixes)
		if m.SoundModel != nil && (*m.SoundModel == MusicSettingsSoundModelGeneral || *m.SoundModel == MusicSettingsSoundModelMusic) {
			s.Music.SoundModel = string(*m.SoundModel)
		}
	}
	if a := u.Ai; a != nil {
		set(&s.AI.Enabled, a.Enabled)
		if a.Url != nil {
			s.AI.URL = strings.TrimRight(strings.TrimSpace(*a.Url), "/")
		}
		if a.ChatModel != nil {
			s.AI.ChatModel = strings.TrimSpace(*a.ChatModel)
		}
		if a.EmbedModel != nil {
			s.AI.EmbedModel = strings.TrimSpace(*a.EmbedModel)
		}
		set(&s.AI.UnloadMinutes, a.UnloadMinutes)
		set(&s.AI.UnderstandPrompts, a.UnderstandPrompts)
		set(&s.AI.RerankMovies, a.RerankMovies)
		set(&s.AI.LyricsThemes, a.LyricsThemes)
		set(&s.AI.Reasons, a.Reasons)
		set(&s.AI.LearnFromBehaviour, a.LearnFromBehaviour)
	}
	if c := u.Cinema; c != nil {
		if c.Trailers != nil {
			s.Cinema.Trailers = min(max(*c.Trailers, 0), 5)
		}
		if c.PrerollItemId != nil {
			s.Cinema.PrerollItemID = c.PrerollItemId
			if *c.PrerollItemId <= 0 {
				s.Cinema.PrerollItemID = nil
			}
		}
	}
	if i := u.Integrations; i != nil {
		if i.SeerrUrl != nil {
			s.Integrations.SeerrURL = strings.TrimRight(strings.TrimSpace(*i.SeerrUrl), "/")
		}
		set(&s.Integrations.SeerrAPIKey, i.SeerrApiKey)
		if i.LastFmApiKey != nil {
			s.Integrations.LastFMAPIKey = strings.TrimSpace(*i.LastFmApiKey)
		}
		if i.LastFmSecret != nil {
			s.Integrations.LastFMSecret = strings.TrimSpace(*i.LastFmSecret)
		}
		if i.BazarrUrl != nil {
			s.Integrations.BazarrURL = strings.TrimRight(strings.TrimSpace(*i.BazarrUrl), "/")
		}
		if i.BazarrApiKey != nil {
			s.Integrations.BazarrAPIKey = strings.TrimSpace(*i.BazarrApiKey)
		}
		set(&s.Integrations.DVRPaddingBefore, i.DvrPaddingBefore)
		set(&s.Integrations.DVRPaddingAfter, i.DvrPaddingAfter)
		if i.Commercials != nil {
			s.Integrations.Commercials = string(*i.Commercials)
		}
		set(&s.Integrations.DVRDefaultQuotaGB, i.DvrDefaultQuotaGb)
		if i.DvrQuotaAction != nil {
			s.Integrations.DVRQuotaAction = string(*i.DvrQuotaAction)
		}
		if i.DvrFolder != nil {
			s.Integrations.DVRFolder = cleanFolder(*i.DvrFolder)
		}
		if i.LiveTvSources != nil {
			s.Integrations.LiveTVSources = make([]settings.LiveTVSource, len(*i.LiveTvSources))
			for k, src := range *i.LiveTvSources {
				id := ""
				if src.Id != nil {
					id = *src.Id
				}
				if id == "" {
					id = newWebhookID()
				}
				out := settings.LiveTVSource{ID: id, Name: strings.TrimSpace(src.Name), Kind: string(src.Kind), URL: strings.TrimSpace(src.Url), Enabled: src.Enabled == nil || *src.Enabled}
				if src.EpgUrl != nil {
					out.EPGURL = strings.TrimSpace(*src.EpgUrl)
				}
				if src.UserAgent != nil {
					out.UserAgent = strings.TrimSpace(*src.UserAgent)
				}
				if src.MaxStreams != nil {
					out.MaxStreams = min(max(*src.MaxStreams, 0), 1000)
				}
				s.Integrations.LiveTVSources[k] = out
			}
		}
		set(&s.Integrations.VODEnabled, i.VodEnabled)
		set(&s.Integrations.VODAutoRefresh, i.VodAutoRefresh)
		set(&s.Integrations.VODRefreshHours, i.VodRefreshHours)
		if i.VodSources != nil {
			s.Integrations.VODSources = fromAPIVodSources(*i.VodSources, s.Integrations.VODSources)
		}
	}
	if n := u.Notifications; n != nil {
		applyNotifications(&s.Notifications, *n)
	}
	if v := u.VodSave; v != nil {
		applyVodSaveSettings(&s.VODSave, *v)
	}
	if u.Webhooks != nil {
		s.Webhooks = make([]settings.Webhook, len(*u.Webhooks))
		for i, w := range *u.Webhooks {
			id := ""
			if w.Id != nil {
				id = *w.Id
			}
			if id == "" {
				id = newWebhookID()
			}
			ev := make([]string, len(w.Events))
			for j, e := range w.Events {
				ev[j] = string(e)
			}
			s.Webhooks[i] = settings.Webhook{ID: id, Name: strings.TrimSpace(w.Name), URL: strings.TrimSpace(w.Url), Events: ev, Enabled: w.Enabled}
			if w.Secret != nil {
				s.Webhooks[i].Secret = *w.Secret
			}
		}
	}
}

func newWebhookID() string {
	b := make([]byte, 6)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func (h *Handlers) GetSettings(ctx context.Context, _ GetSettingsRequestObject) (GetSettingsResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return GetSettings401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return GetSettings403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	cur := h.Settings.Get()
	out := toAPISettings(cur)
	h.fillVodSaveCoverage(ctx, &out, cur)
	h.fillComskipAvailable(&out)
	h.fillDVRFolder(ctx, &out)
	return GetSettings200JSONResponse(out), nil
}

func (h *Handlers) UpdateSettings(ctx context.Context, req UpdateSettingsRequestObject) (UpdateSettingsResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return UpdateSettings401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return UpdateSettings403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	var folderChanged bool
	next, err := h.Settings.Update(ctx, func(s *settings.Settings) error {
		before := s.VODSave
		beforeDVR := s.Integrations.DVRFolder
		applySettingsUpdate(s, *req.Body)
		if req.Body.Tasks != nil && req.Body.Tasks.Disabled != nil && h.Tasks != nil {
			s.Tasks.Disabled = h.Tasks.Known(s.Tasks.Disabled) // unknown task ids are dropped
		}
		// The recordings folder must be there and writable; checked when it changes.
		folderChanged = s.Integrations.DVRFolder != beforeDVR
		if f := s.Integrations.DVRFolder; folderChanged && f != "" && filepath.IsAbs(f) {
			if err := checkSaveFolder("recordings", f); err != nil {
				return err
			}
		}
		// Folders to save to must be there and writable; checked when they change.
		if f := s.VODSave.MoviesFolder; f != "" && f != before.MoviesFolder {
			if err := checkSaveFolder("movies", f); err != nil {
				return err
			}
		}
		if f := s.VODSave.ShowsFolder; f != "" && f != before.ShowsFolder {
			if err := checkSaveFolder("shows", f); err != nil {
				return err
			}
		}
		return checkSaveDestinations(before.Destinations, s.VODSave.Destinations)
	})
	var ve *settings.ValidationError
	if errors.As(err, &ve) {
		return UpdateSettings400JSONResponse{BadRequestJSONResponse(apiErr("invalid", ve.Text(ctx)))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "updateSettings", err)
	}
	out := toAPISettings(next)
	if folderChanged {
		h.coverDVRFolder(ctx)
	}
	h.fillVodSaveCoverage(ctx, &out, next)
	h.fillComskipAvailable(&out)
	h.fillDVRFolder(ctx, &out)
	return UpdateSettings200JSONResponse(out), nil
}

// ---------- libraries ----------

func (h *Handlers) toAPILibrary(l library.Library) Library {
	o := l.Options.WithDefaults(l.Type, h.Settings.Get().General.MetadataLanguage)
	opts := LibraryOptions{
		Language:          o.Language,
		IgnorePatterns:    o.IgnorePatterns,
		IncludeInHome:     o.IncludeInHome,
		IncludeInSearch:   o.IncludeInSearch,
		ScanIntervalHours: o.ScanIntervalHours, PersonalCollections: o.PersonalCollections,
	}
	if o.EpisodeOrdering != nil {
		opts.EpisodeOrdering = ptr(LibraryOptionsEpisodeOrdering(*o.EpisodeOrdering))
	}
	out := Library{
		Id: l.ID, Name: l.Name, Type: LibraryType(l.Type), Paths: l.Paths, Options: opts,
		ItemCount: l.ItemCount, ScanStatus: LibraryScanStatusIdle, LastScannedAt: l.LastScannedAt,
		CreatedAt: l.CreatedAt, UpdatedAt: l.UpdatedAt, Recordings: nz(l.Recordings),
	}
	if h.Scans != nil {
		st := h.Scans.Status(l.ID)
		out.ScanStatus = LibraryScanStatus(st.State)
		out.LastScanResult = nz(st.LastResult)
		out.LastScanError = nz(st.LastError)
		if p := st.Progress; p != nil {
			out.ScanProgress = &ScanProgress{Phase: ScanProgressPhase(p.Phase), Done: p.Done, Total: p.Total, Current: nz(p.Current)}
		}
	}
	return out
}

func fromAPIOptions(o *LibraryOptions) library.Options {
	if o == nil {
		return library.Options{}
	}
	out := library.Options{
		Language: o.Language, IgnorePatterns: o.IgnorePatterns, IncludeInHome: o.IncludeInHome,
		IncludeInSearch: o.IncludeInSearch, ScanIntervalHours: o.ScanIntervalHours,
		PersonalCollections: o.PersonalCollections,
	}
	if o.EpisodeOrdering != nil {
		out.EpisodeOrdering = ptr(string(*o.EpisodeOrdering))
	}
	return out
}

func (h *Handlers) ListLibraries(ctx context.Context, req ListLibrariesRequestObject) (ListLibrariesResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return ListLibraries401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	libs, err := h.Libraries.List(ctx)
	if err != nil {
		return nil, internal(ctx, "listLibraries", err)
	}
	// The Live TV recordings libraries are listed only to admins managing libraries
	// (Settings → Libraries): recordings appear only under Live TV → Recordings.
	manage := s.User.IsAdmin && req.Params.Manage != nil && *req.Params.Manage
	out := ListLibraries200JSONResponse{}
	for _, l := range libs {
		if (manage && l.Recordings) || h.canSeeLibrary(ctx, l.ID) {
			a := h.toAPILibrary(l)
			if manage {
				// Settings → Libraries offers to remove the titles whose files are gone.
				if n, err := scanner.MissingCount(ctx, h.DB, l); err != nil {
					slog.Warn("count missing titles", "library", l.Name, "err", err)
				} else {
					a.MissingCount = &n
				}
				// …and warns about folders it can't read (their titles are kept).
				if u := scanner.UnreadableRoots(l.Paths); len(u) > 0 {
					a.UnreadablePaths = &u
				}
			}
			out = append(out, a)
		}
	}
	return out, nil
}

func (h *Handlers) GetLibrary(ctx context.Context, req GetLibraryRequestObject) (GetLibraryResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return GetLibrary401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	l, err := h.Libraries.Get(ctx, req.LibraryId)
	// Admins can still look up a recordings library (to manage it); it isn't browsable.
	if errors.Is(err, library.ErrNotFound) || (err == nil && !(l.Recordings && admin(ctx)) && !h.canSeeLibrary(ctx, req.LibraryId)) {
		return GetLibrary404JSONResponse{NotFoundJSONResponse(apiErr("not_found", library.ErrNotFound.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "getLibrary", err)
	}
	return GetLibrary200JSONResponse(h.toAPILibrary(l)), nil
}

func (h *Handlers) CreateLibrary(ctx context.Context, req CreateLibraryRequestObject) (CreateLibraryResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return CreateLibrary401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return CreateLibrary403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	b := req.Body
	l, err := h.Libraries.Create(ctx, b.Name, library.Type(b.Type), b.Paths, fromAPIOptions(b.Options))
	var ve *library.ValidationError
	if errors.As(err, &ve) {
		return CreateLibrary400JSONResponse{BadRequestJSONResponse(apiErr("invalid", ve.Text(ctx)))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "createLibrary", err)
	}
	if h.Scans != nil {
		h.Scans.Queue(l.ID) // new libraries scan straight away
	}
	h.librariesChanged()
	return CreateLibrary201JSONResponse(h.toAPILibrary(l)), nil
}

func (h *Handlers) UpdateLibrary(ctx context.Context, req UpdateLibraryRequestObject) (UpdateLibraryResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return UpdateLibrary401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return UpdateLibrary403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	b := req.Body
	var opts *library.Options
	if b.Options != nil {
		o := fromAPIOptions(b.Options)
		opts = &o
	}
	l, err := h.Libraries.Update(ctx, req.LibraryId, b.Name, b.Paths, opts)
	var ve *library.ValidationError
	switch {
	case errors.As(err, &ve):
		return UpdateLibrary400JSONResponse{BadRequestJSONResponse(apiErr("invalid", ve.Text(ctx)))}, nil
	case errors.Is(err, library.ErrNotFound):
		return UpdateLibrary404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	case err != nil:
		return nil, internal(ctx, "updateLibrary", err)
	}
	if b.Paths != nil && h.Scans != nil {
		h.Scans.Queue(l.ID) // folders changed: pick up new files and drop removed ones
	}
	if b.Paths != nil {
		h.librariesChanged()
	}
	return UpdateLibrary200JSONResponse(h.toAPILibrary(l)), nil
}

func (h *Handlers) DeleteLibrary(ctx context.Context, req DeleteLibraryRequestObject) (DeleteLibraryResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return DeleteLibrary401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return DeleteLibrary403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	err := h.Libraries.Delete(ctx, req.LibraryId)
	if errors.Is(err, library.ErrNotFound) {
		return DeleteLibrary404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "deleteLibrary", err)
	}
	h.librariesChanged()
	return DeleteLibrary204Response{}, nil
}

// ---------- filesystem ----------

func (h *Handlers) BrowseFilesystem(ctx context.Context, req BrowseFilesystemRequestObject) (BrowseFilesystemResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return BrowseFilesystem401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return BrowseFilesystem403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	dir := ""
	if req.Params.Path != nil {
		dir = *req.Params.Path
	}
	entries, parent, err := library.Browse(h.Settings.Get().Library.BrowseRoots, dir)
	switch {
	case errors.Is(err, library.ErrOutsideRoots):
		return BrowseFilesystem403JSONResponse{ForbiddenJSONResponse(apiErr("outside_roots", err.Error()))}, nil
	case errors.Is(err, library.ErrNoSuchDir):
		return BrowseFilesystem404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	case err != nil:
		return nil, internal(ctx, "browse", err)
	}
	out := DirectoryListing{Entries: make([]DirectoryEntry, len(entries))}
	for i, e := range entries {
		out.Entries[i] = DirectoryEntry{Name: e.Name, Path: e.Path}
	}
	if dir != "" {
		out.Path = &dir
	}
	if parent != "" {
		out.Parent = &parent
	}
	return BrowseFilesystem200JSONResponse(out), nil
}

func (h *Handlers) librariesChanged() {
	if h.LibrariesChanged != nil {
		go h.LibrariesChanged()
	}
}

func toAPILiveSources(in []settings.LiveTVSource) []LiveTvSource {
	out := make([]LiveTvSource, len(in))
	for i, s := range in {
		out[i] = LiveTvSource{Id: ptr(s.ID), Name: s.Name, Kind: LiveTvSourceKind(s.Kind), Url: s.URL, EpgUrl: nz(s.EPGURL), UserAgent: nz(s.UserAgent), Enabled: ptr(s.Enabled), MaxStreams: nz(s.MaxStreams)}
	}
	return out
}

// RunSpeedTest measures the server's internet speed (admin only).
func (h *Handlers) RunSpeedTest(ctx context.Context, _ RunSpeedTestRequestObject) (RunSpeedTestResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return RunSpeedTest401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return RunSpeedTest403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	t := h.SpeedTest
	if t == nil {
		t = &speedtest.Tester{}
	}
	r, err := t.Run(ctx)
	if err != nil {
		slog.WarnContext(ctx, "speed test failed", "err", err)
		return RunSpeedTest502JSONResponse{BadGatewayJSONResponse(apiErr("speedtest_failed", i18n.T(ctx, "The speed test couldn't reach Cloudflare: {error}", "error", err.Error())))}, nil
	}
	slog.InfoContext(ctx, "speed test", "downMbps", int(r.DownloadMbps), "upMbps", int(r.UploadMbps), "latencyMs", int(r.LatencyMs))
	return RunSpeedTest200JSONResponse{DownloadMbps: float32(r.DownloadMbps), UploadMbps: float32(r.UploadMbps),
		LatencyMs: float32(r.LatencyMs), TestedAt: r.TestedAt, Server: ptr("Cloudflare")}, nil
}
