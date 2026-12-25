package api

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"os"
	"strconv"
	"strings"
	"time"

	openapi_types "github.com/oapi-codegen/runtime/types"

	"marquee/internal/i18n"
	"marquee/internal/images"
	"marquee/internal/items"
	"marquee/internal/library"
	"marquee/internal/playback"
	"marquee/internal/scanner"
	"marquee/internal/tasks"
	"marquee/internal/vodsave"
)

// ---------- scans ----------

func (h *Handlers) ScanLibrary(ctx context.Context, req ScanLibraryRequestObject) (ScanLibraryResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return ScanLibrary401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return ScanLibrary403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	l, err := h.Libraries.Get(ctx, req.LibraryId)
	if errors.Is(err, library.ErrNotFound) {
		return ScanLibrary404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "scanLibrary", err)
	}
	h.Scans.Queue(l.ID)
	return ScanLibrary202JSONResponse(h.toAPILibrary(l)), nil
}

// RemoveMissingTitles removes the library's missing files (in folders that can be reached)
// and the titles left without files.
func (h *Handlers) RemoveMissingTitles(ctx context.Context, req RemoveMissingTitlesRequestObject) (RemoveMissingTitlesResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return RemoveMissingTitles401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return RemoveMissingTitles403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	l, err := h.Libraries.Get(ctx, req.LibraryId)
	if errors.Is(err, library.ErrNotFound) {
		return RemoveMissingTitles404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "removeMissingTitles", err)
	}
	// A running scan holds its own picture of the library's files.
	if h.Scans != nil && h.Scans.Status(l.ID).State != tasks.Idle {
		return RemoveMissingTitles409JSONResponse{ConflictJSONResponse(apiErr("scanning", i18n.K("The library is being scanned; try again when the scan has finished.")))}, nil
	}
	n, err := scanner.RemoveMissing(ctx, h.DB, l)
	if errors.Is(err, scanner.ErrNoReachableFolder) {
		return RemoveMissingTitles409JSONResponse{ConflictJSONResponse(apiErr("unreachable", i18n.K("None of the library's folders can be reached, so nothing was removed: the files might only be offline.")))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "removeMissingTitles", err)
	}
	if n > 0 {
		slog.Info("removed missing titles", "library", l.Name, "titles", n)
	}
	return RemoveMissingTitles200JSONResponse{Removed: n}, nil
}

func (h *Handlers) CancelLibraryScan(ctx context.Context, req CancelLibraryScanRequestObject) (CancelLibraryScanResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return CancelLibraryScan401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return CancelLibraryScan403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	h.Scans.Cancel(req.LibraryId)
	return CancelLibraryScan204Response{}, nil
}

func (h *Handlers) ScanAllLibraries(ctx context.Context, _ ScanAllLibrariesRequestObject) (ScanAllLibrariesResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return ScanAllLibraries401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return ScanAllLibraries403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	h.Scans.QueueAll(ctx)
	return ScanAllLibraries202Response{}, nil
}

// ---------- items ----------

func nz[T comparable](v T) *T {
	var zero T
	if v == zero {
		return nil
	}
	return &v
}

// losslessCodec reports whether an audio codec keeps the original samples.
func losslessCodec(c string) bool {
	switch {
	case c == "flac", c == "alac", c == "ape", c == "wavpack", c == "tta", c == "mlp", c == "truehd",
		strings.HasPrefix(c, "pcm_"), strings.HasPrefix(c, "dsd_"):
		return true
	}
	return false
}

func toAPISummary(s items.Summary) ItemSummary {
	out := ItemSummary{
		Id: s.ID, LibraryId: s.LibraryID, Type: ItemType(s.Type), Title: s.Title,
		OriginalTitle: nz(s.OriginalTitle), Year: nz(s.Year), AbsoluteIndex: nz(s.AbsIndex), Disc: nz(s.Disc),
		ParentId: nz(s.ParentID), GrandparentId: nz(s.GrandparentID), ParentTitle: nz(s.ParentTitle),
		GrandparentTitle: nz(s.GrandparentTitle), ArtistCredit: nz(s.ArtistCredit),
		ChildCount: s.ChildCount, LeafCount: s.LeafCount, DurationMs: nz(s.DurationMS),
		Available: s.Available, MatchState: ItemSummaryMatchState(s.MatchState), AddedAt: s.AddedAt,
	}
	if s.CommunityCount > 0 {
		out.CommunityRating = &CommunityRating{Average: float32(math.Round(s.CommunityRating*10) / 10), Count: s.CommunityCount}
	}
	if a := s.Audio; a.Codec != "" {
		out.AudioFormat = &AudioFormat{Codec: a.Codec, Lossless: losslessCodec(a.Codec), BitrateKbps: nz(a.BitrateKbps),
			SampleRate: nz(a.SampleRate), BitDepth: nz(a.BitDepth), Channels: nz(a.Chans)}
	}
	// Index 0 is meaningful (Specials, track 0 is not); report it for seasons/episodes.
	if s.Index != 0 || s.Type == "season" || s.Type == "episode" {
		out.Index = ptr(s.Index)
	}
	out.ViewOffsetMs = nz(s.ViewOffsetMS)
	out.ViewCount = nz(s.ViewCount)
	out.WatchedLeafCount = nz(s.WatchedLeaves)
	if s.UserRating > 0 {
		out.UserRating = ptr(float32(s.UserRating))
	}
	out.Watchlisted = nz(s.Watchlisted)
	out.Favorite = nz(s.Favorite)
	out.Disliked = nz(s.Disliked)
	out.Liked = nz(s.Liked)
	if s.ExtraType != "" {
		out.ExtraType = ptr(ItemSummaryExtraType(s.ExtraType))
	}
	if s.ReleaseType != "" {
		out.ReleaseType = ptr(ItemSummaryReleaseType(s.ReleaseType))
	}
	if t, err := time.Parse(time.RFC3339Nano, s.LastViewedAt); err == nil {
		out.LastViewedAt = &t
	}
	if s.Poster+s.Backdrop+s.Thumb+s.Logo > 0 {
		out.Images = &ItemImages{Poster: nz(s.Poster), Backdrop: nz(s.Backdrop), Thumb: nz(s.Thumb), Logo: nz(s.Logo)}
	}
	if t, err := time.Parse("2006-01-02", s.ReleaseDate); err == nil {
		out.OriginallyAvailableAt = &openapi_types.Date{Time: t}
	}
	out.Reason = nz(s.Reason)
	return out
}

func page(list []items.Summary, total, offset int) ItemPage {
	out := ItemPage{Items: make([]ItemSummary, len(list)), Total: total, Offset: offset}
	for i, s := range list {
		out.Items[i] = toAPISummary(s)
	}
	return out
}

func paging(offset, limit *int) (int, int) {
	o, l := 0, 100
	if offset != nil && *offset > 0 {
		o = *offset
	}
	if limit != nil && *limit > 0 && *limit <= 500 {
		l = *limit
	}
	return o, l
}

func (h *Handlers) ListLibraryItems(ctx context.Context, req ListLibraryItemsRequestObject) (ListLibraryItemsResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return ListLibraryItems401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	lib, err := h.Libraries.Get(ctx, req.LibraryId)
	if errors.Is(err, library.ErrNotFound) || (err == nil && !h.canSeeLibrary(ctx, req.LibraryId)) {
		return ListLibraryItems404JSONResponse{NotFoundJSONResponse(apiErr("not_found", library.ErrNotFound.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "listItems", err)
	}
	typ := items.TopLevelType(string(lib.Type))
	if req.Params.Type != nil {
		typ = string(*req.Params.Type)
	}
	sort := "title"
	if req.Params.Sort != nil {
		sort = string(*req.Params.Sort)
	}
	offset, limit := paging(req.Params.Offset, req.Params.Limit)
	var f items.Filter
	p := req.Params
	if p.Watch != nil {
		f.Watch = string(*p.Watch)
	}
	if p.Resolution != nil {
		f.Resolution = string(*p.Resolution)
	}
	set(&f.Genre, p.Genre)
	set(&f.Decade, p.Decade)
	set(&f.ContentRating, p.ContentRating)
	set(&f.HDR, p.Hdr)
	set(&f.Letter, p.Letter)
	if p.MinMyRating != nil {
		f.MinMyRating = float64(*p.MinMyRating)
	}
	set(&f.Favorites, p.Favorites)
	set(&f.Seed, p.Seed)
	list, total, err := h.Items.List(ctx, access(ctx), lib.ID, typ, sort, f, offset, limit)
	if err != nil {
		return nil, internal(ctx, "listItems", err)
	}
	return ListLibraryItems200JSONResponse(page(list, total, offset)), nil
}

func (h *Handlers) ListItemChildren(ctx context.Context, req ListItemChildrenRequestObject) (ListItemChildrenResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return ListItemChildren401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	if err := h.Items.Visible(ctx, itemAccess(ctx), req.ItemId); errors.Is(err, items.ErrNotFound) {
		return ListItemChildren404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	} else if err != nil {
		return nil, internal(ctx, "children", err)
	}
	offset, limit := paging(req.Params.Offset, req.Params.Limit)
	favOnly := req.Params.Favorites != nil && *req.Params.Favorites
	list, total, err := h.Items.ChildrenFavorites(ctx, itemAccess(ctx), req.ItemId, favOnly, offset, limit)
	if err != nil {
		return nil, internal(ctx, "children", err)
	}
	return ListItemChildren200JSONResponse(page(list, total, offset)), nil
}

func (h *Handlers) ListPopularTracks(ctx context.Context, req ListPopularTracksRequestObject) (ListPopularTracksResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return ListPopularTracks401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	if err := h.Items.Visible(ctx, itemAccess(ctx), req.ItemId); errors.Is(err, items.ErrNotFound) {
		return ListPopularTracks404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	} else if err != nil {
		return nil, internal(ctx, "popular", err)
	}
	var ids []int64
	rows, err := h.DB.QueryContext(ctx, `SELECT mp.track_id FROM music_popular mp WHERE mp.artist_id = ? AND mp.track_id NOT IN
		(SELECT item_id FROM user_item_state WHERE user_id = ? AND disliked_at IS NOT NULL) ORDER BY mp.rank`, req.ItemId, access(ctx).UserID)
	if err != nil {
		return nil, internal(ctx, "popular", err)
	}
	for rows.Next() {
		var id int64
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	rows.Close()
	list, err := h.Items.ByIDs(ctx, access(ctx), ids)
	if err != nil {
		return nil, internal(ctx, "popular", err)
	}
	return ListPopularTracks200JSONResponse(page(list, len(list), 0)), nil
}

func (h *Handlers) ListTopSongs(ctx context.Context, req ListTopSongsRequestObject) (ListTopSongsResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return ListTopSongs401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	if err := h.Items.Visible(ctx, itemAccess(ctx), req.ItemId); errors.Is(err, items.ErrNotFound) {
		return ListTopSongs404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	} else if err != nil {
		return nil, internal(ctx, "topSongs", err)
	}
	offset, limit := paging(req.Params.Offset, req.Params.Limit)
	list, total, err := h.Items.TopSongs(ctx, access(ctx), req.ItemId, offset, limit)
	if err != nil {
		return nil, internal(ctx, "topSongs", err)
	}
	return ListTopSongs200JSONResponse(page(list, total, offset)), nil
}

func (h *Handlers) GetItem(ctx context.Context, req GetItemRequestObject) (GetItemResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return GetItem401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	out, err := h.detail(ctx, req.ItemId)
	if errors.Is(err, items.ErrNotFound) {
		return GetItem404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "getItem", err)
	}
	if out.Type == ItemTypeMovie || out.Type == ItemTypeShow {
		h.Items.Opened(ctx, s.User.ID, out.Id) // looked at: no longer passed over on Home (USER-16)
		out.NotInterested = ptr(h.Items.NotInterested(ctx, s.User.ID, out.Id))
	}
	return GetItem200JSONResponse(out), nil
}

// MarkNotInterested stops suggesting a movie or show to the caller (USER-16).
func (h *Handlers) MarkNotInterested(ctx context.Context, req MarkNotInterestedRequestObject) (MarkNotInterestedResponseObject, error) {
	found, authed, err := h.setNotInterested(ctx, req.ItemId, true)
	switch {
	case !authed:
		return MarkNotInterested401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case err != nil:
		return nil, internal(ctx, "markNotInterested", err)
	case !found:
		return MarkNotInterested404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("no such movie or show")))}, nil
	}
	return MarkNotInterested204Response{}, nil
}

func (h *Handlers) UnmarkNotInterested(ctx context.Context, req UnmarkNotInterestedRequestObject) (UnmarkNotInterestedResponseObject, error) {
	found, authed, err := h.setNotInterested(ctx, req.ItemId, false)
	switch {
	case !authed:
		return UnmarkNotInterested401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case err != nil:
		return nil, internal(ctx, "unmarkNotInterested", err)
	case !found:
		return UnmarkNotInterested404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("no such movie or show")))}, nil
	}
	return UnmarkNotInterested204Response{}, nil
}

// setNotInterested marks a movie or show the caller can see Not interested, or unmarks it.
func (h *Handlers) setNotInterested(ctx context.Context, id int64, on bool) (found, authed bool, err error) {
	s, ok := session(ctx)
	if !ok {
		return false, false, nil
	}
	d, err := h.Items.Get(ctx, itemAccess(ctx), id, false)
	if errors.Is(err, items.ErrNotFound) || (err == nil && d.Type != "movie" && d.Type != "show") {
		return false, true, nil
	}
	if err != nil {
		return false, true, err
	}
	if err := h.Items.SetNotInterested(ctx, s.User.ID, id, on); err != nil {
		return true, true, err
	}
	if h.VODSuggest != nil {
		h.VODSuggest.Forget(s.User.ID) // their VOD suggestions follow their taste
	}
	return true, true, nil
}

// detail loads an item as the caller may see it.
func (h *Handlers) detail(ctx context.Context, id int64) (ItemDetail, error) {
	s, _ := session(ctx)
	d, err := h.Items.Get(ctx, itemAccess(ctx), id, s.User.IsAdmin)
	if err != nil {
		return ItemDetail{}, err
	}
	sum := toAPISummary(d.Summary)
	out := ItemDetail{
		Id: sum.Id, LibraryId: sum.LibraryId, Type: sum.Type, Title: sum.Title, OriginalTitle: sum.OriginalTitle,
		Year: sum.Year, Index: sum.Index, AbsoluteIndex: sum.AbsoluteIndex, Disc: sum.Disc, ParentId: sum.ParentId,
		GrandparentId: sum.GrandparentId, ParentTitle: sum.ParentTitle, GrandparentTitle: sum.GrandparentTitle,
		ArtistCredit: sum.ArtistCredit, ChildCount: sum.ChildCount, LeafCount: sum.LeafCount, DurationMs: sum.DurationMs,
		OriginallyAvailableAt: sum.OriginallyAvailableAt, Available: sum.Available,
		MatchState: ItemDetailMatchState(sum.MatchState), AddedAt: sum.AddedAt, Images: sum.Images,
		ViewOffsetMs: sum.ViewOffsetMs, ViewCount: sum.ViewCount, WatchedLeafCount: sum.WatchedLeafCount, LastViewedAt: sum.LastViewedAt,
		UserRating: sum.UserRating, Watchlisted: sum.Watchlisted, Favorite: sum.Favorite, Disliked: sum.Disliked, Liked: sum.Liked, ExtraType: (*ItemDetailExtraType)(sum.ExtraType),
		ReleaseType:    (*ItemDetailReleaseType)(sum.ReleaseType),
		AudienceRating: nz(float32(d.AudienceRating)), Credits: make([]Credit, len(d.Credits)),
		Summary: nz(d.Plot), Tagline: nz(d.Tagline), ContentRating: nz(d.ContentRating), Studio: nz(d.Studio),
		Genres: d.Genres, Styles: nzSlice(d.Styles), Moods: nzSlice(d.Moods), Countries: nzSlice(d.Countries),
		ExternalIds: d.ExternalIDs, LockedFields: d.LockedFields,
		Versions: make([]MediaVersion, len(d.Versions)), Chapters: make([]Chapter, len(d.Chapters)),
		CommunityRating: sum.CommunityRating, AudioFormat: sum.AudioFormat,
	}
	if xs, err := h.Items.Extras(ctx, itemAccess(ctx), id); err == nil && len(xs) > 0 {
		list := make([]ItemSummary, len(xs))
		for i, x := range xs {
			list[i] = toAPISummary(x)
		}
		out.Extras = &list
	}
	if cs, err := h.Items.CollectionsOf(ctx, access(ctx), id); err == nil && len(cs) > 0 {
		list := make([]ItemSummary, len(cs))
		for i, c := range cs {
			list[i] = toAPISummary(c)
		}
		out.Collections = &list
	}
	if d.Type == "track" && s.User.IsAdmin {
		out.PlacementOverride = ptr(scanner.HasPlacement(ctx, h.DB, id))
	}
	if d.Type == "collection" {
		if sc, ok := h.Items.Smart(ctx, id); ok {
			out.SmartRules = ptr(smartToAPI(sc))
		}
	}
	for i, v := range d.Versions {
		mv := MediaVersion{Id: v.ID, Label: v.Label, Files: make([]MediaFile, len(v.Files))}
		for j, f := range v.Files {
			mv.Files[j] = toAPIMediaFile(f)
		}
		out.Versions[i] = mv
	}
	if d.IMDbRating > 0 || d.RTCritic >= 0 || d.Metacritic >= 0 || d.AniListScore > 0 {
		r := Ratings{Imdb: nz(float32(d.IMDbRating)), ImdbVotes: nz(d.IMDbVotes)}
		if d.RTCritic >= 0 {
			r.RottenTomatoes = ptr(d.RTCritic)
		}
		if d.Metacritic >= 0 {
			r.Metacritic = ptr(d.Metacritic)
		}
		r.Anilist = nz(d.AniListScore)
		out.Ratings = &r
	}
	for i, c := range d.Credits {
		out.Credits[i] = Credit{PersonId: c.PersonID, Name: c.Name, Role: CreditRole(c.Role), Character: nz(c.Character), HasPhoto: ptr(c.HasPhoto)}
	}
	for i, c := range d.Chapters {
		out.Chapters[i] = Chapter{Title: nz(c.Title), StartMs: c.StartMS, EndMs: c.EndMS}
	}
	return out, nil
}

// toAPIMediaFile maps a file with its streams (the path only when it was loaded: admins).
func toAPIMediaFile(f items.File) MediaFile {
	mf := MediaFile{
		Id: f.ID, Path: nz(f.Path), Size: f.Size, Container: nz(f.Container), DurationMs: nz(f.DurationMS),
		BitrateKbps: nz(f.BitrateKbps), Width: nz(f.Width), Height: nz(f.Height), VideoCodec: nz(f.VideoCodec),
		AudioCodec: nz(f.AudioCodec), DvProfile: nz(f.DVProfile), PartIndex: f.PartIndex, Available: f.Available,
		Streams: make([]MediaStream, len(f.Streams)),
	}
	if f.HDRFormat != "" {
		mf.HdrFormat = ptr(MediaFileHdrFormat(f.HDRFormat))
	}
	if len(f.Problems) > 0 {
		ps := make([]FileProblem, len(f.Problems))
		for i, p := range f.Problems {
			ps[i] = FileProblem{Check: FileProblemCheck(p.Check), Detail: p.Detail}
		}
		mf.Problems = &ps
	}
	for k, st := range f.Streams {
		mf.Streams[k] = MediaStream{
			Id: st.ID, Kind: MediaStreamKind(st.Kind), Codec: st.Codec, Profile: nz(st.Profile), Language: nz(st.Language),
			Title: nz(st.Title), Default: st.Default, Forced: st.Forced, HearingImpaired: st.HearingImpaired,
			External: st.External, Channels: nz(st.Channels), ChannelLayout: nz(st.ChannelLayout),
			SampleRate: nz(st.SampleRate), BitrateKbps: nz(st.BitrateKbps), Width: nz(st.Width), Height: nz(st.Height),
			FrameRate: nz(float32(st.FrameRate)), BitDepth: nz(st.Depth), LanguageDetected: nz(st.LanguageDetected),
		}
	}
	return mf
}

// ---------- images ----------

const immutable = "private, max-age=31536000, immutable"

func (h *Handlers) GetImage(ctx context.Context, req GetImageRequestObject) (GetImageResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return GetImage401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	// Artwork ids are sequential: profiles see only art of items they may see.
	if !s.User.IsAdmin {
		var itemID int64
		if h.DB.QueryRowContext(ctx, `SELECT item_id FROM artwork WHERE id = ?`, req.ArtworkId).Scan(&itemID) != nil ||
			h.Items.Visible(ctx, itemAccess(ctx), itemID) != nil {
			return GetImage404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("image not found")))}, nil
		}
	}
	w := 0
	if req.Params.W != nil {
		// Resized copies are made on request: keep the width sane (0 = original).
		w = min(max(*req.Params.W, 0), 3840)
	}
	path, ctype, err := h.Images.Path(ctx, req.ArtworkId, w)
	if errors.Is(err, images.ErrNotFound) || errors.Is(err, os.ErrNotExist) {
		return GetImage404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("image not found")))}, nil
	}
	if err != nil {
		slog.WarnContext(ctx, "image", "artwork", req.ArtworkId, "err", err)
		return GetImage404JSONResponse{NotFoundJSONResponse(apiErr("unavailable", i18n.K("image unavailable")))}, nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, internal(ctx, "image", err)
	}
	st, _ := f.Stat()
	hdr := GetImage200ResponseHeaders{CacheControl: ptr(immutable)}
	if ctype == "image/png" {
		return GetImage200ImagepngResponse{Body: f, ContentLength: st.Size(), Headers: hdr}, nil
	}
	return GetImage200ImagejpegResponse{Body: f, ContentLength: st.Size(), Headers: hdr}, nil
}

func (h *Handlers) GetPersonPhoto(ctx context.Context, req GetPersonPhotoRequestObject) (GetPersonPhotoResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return GetPersonPhoto401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	w := 0
	if req.Params.W != nil {
		w = *req.Params.W
	}
	path, _, err := h.Images.PersonPhoto(ctx, req.PersonId, w)
	if err != nil {
		if !errors.Is(err, images.ErrNotFound) {
			slog.WarnContext(ctx, "person photo", "person", req.PersonId, "err", err)
		}
		return GetPersonPhoto404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("photo not found")))}, nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, internal(ctx, "photo", err)
	}
	st, _ := f.Stat()
	return GetPersonPhoto200ImagejpegResponse{Body: f, ContentLength: st.Size(), Headers: GetPersonPhoto200ResponseHeaders{CacheControl: ptr(immutable)}}, nil
}

// ---------- activity ----------

func (h *Handlers) GetActivity(ctx context.Context, _ GetActivityRequestObject) (GetActivityResponseObject, error) {
	sess, ok := session(ctx)
	if !ok {
		return GetActivity401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	out := Activity{ServerVersion: h.Version, Tasks: []ActivityTask{}}
	if !sess.User.IsAdmin {
		return GetActivity200JSONResponse(out), nil
	}
	if h.Playback != nil {
		for _, s := range h.Playback.List() {
			if s.Preloading() {
				continue
			}
			snap := s.Snapshot()
			title := i18n.T(ctx, "{name} is playing {title}", "name", s.UserName, "title", s.Title)
			if snap.State == "paused" {
				title = i18n.T(ctx, "{name} is paused {title}", "name", s.UserName, "title", s.Title)
			}
			where := i18n.T(ctx, "Local")
			if s.Remote {
				where = i18n.T(ctx, "Remote")
			}
			out.Tasks = append(out.Tasks, ActivityTask{Id: "stream:" + s.ID, Kind: ActivityTaskKindStream, State: ActivityTaskStateRunning,
				Title: title,
				Progress: &ScanProgress{Phase: Probing, Done: int(snap.PositionMS / 1000), Total: int(s.Media.DurationMS / 1000),
					Current: ptr(decisionText(ctx, s.Decision) + " · " + where + " · " + i18n.T(ctx, "{kbps} kbps", "kbps", strconv.Itoa(s.BitrateKbps())))}})
		}
	}
	out.Tasks = append(out.Tasks, h.liveActivity(ctx, sess)...)
	if h.Plex != nil {
		if running, p, _ := h.Plex.Status(); running {
			out.Tasks = append(out.Tasks, ActivityTask{Id: "import:plex", Kind: ActivityTaskKindImport, State: ActivityTaskStateRunning,
				Title:    i18n.T(ctx, "Importing from Plex: {step}", "step", p.Step),
				Progress: &ScanProgress{Phase: Metadata, Done: p.Done, Total: p.Total}})
		}
	}
	if h.PlexSync != nil {
		if running, p := h.PlexSync.Running(); running {
			out.Tasks = append(out.Tasks, ActivityTask{Id: "import:plex-sync", Kind: ActivityTaskKindImport, State: ActivityTaskStateRunning,
				Title:    i18n.T(ctx, "Syncing with Plex: {step}", "step", p.Step),
				Progress: &ScanProgress{Phase: Metadata, Done: p.Done, Total: p.Total}})
		}
	}
	if h.Tasks != nil {
		for _, t := range h.Tasks.Running() {
			if t.Progress == nil {
				continue // short tasks aren't worth showing
			}
			done, total := t.Progress()
			out.Tasks = append(out.Tasks, ActivityTask{Id: "task:" + t.ID, Kind: ActivityTaskKindTask, State: ActivityTaskStateRunning, Title: i18n.T(ctx, t.Name),
				Progress: &ScanProgress{Phase: Metadata, Done: done, Total: total}})
		}
	}
	out.Tasks = append(out.Tasks, h.recordingActivity(ctx)...)
	out.Tasks = append(out.Tasks, h.vodSaveActivity(ctx)...)
	out.Tasks = append(out.Tasks, h.optimizeActivity(ctx)...)
	if h.Scans == nil {
		return GetActivity200JSONResponse(out), nil
	}
	active := h.Scans.Active()
	if len(active) == 0 {
		return GetActivity200JSONResponse(out), nil
	}
	libs, err := h.Libraries.List(ctx)
	if err != nil {
		return nil, internal(ctx, "activity", err)
	}
	for _, l := range libs { // library order keeps the list stable
		st, ok := active[l.ID]
		if !ok {
			continue
		}
		t := ActivityTask{Id: fmt.Sprintf("scan:%d", l.ID), Kind: ActivityTaskKindScan, LibraryId: ptr(l.ID), State: ActivityTaskStateQueued}
		t.Title = i18n.T(ctx, "Waiting to scan {library}", "library", l.Name)
		if st.State == "scanning" {
			t.State = ActivityTaskStateRunning
			t.Title = i18n.T(ctx, "Scanning {library}", "library", l.Name)
			if p := st.Progress; p != nil {
				if p.Phase == "metadata" {
					t.Title = i18n.T(ctx, "Getting metadata for {library}", "library", l.Name)
				}
				t.Progress = &ScanProgress{Phase: ScanProgressPhase(p.Phase), Done: p.Done, Total: p.Total, Current: nz(p.Current)}
			}
		}
		out.Tasks = append(out.Tasks, t)
	}
	return GetActivity200JSONResponse(out), nil
}

// recordingActivity lists the Live TV recordings in progress (LIVE-5): "Recording Gold Rush
// on Discovery", progress = time elapsed of the programme's scheduled length, linking to
// Live TV → Recordings, where they can be stopped.
func (h *Handlers) recordingActivity(ctx context.Context) []ActivityTask {
	if h.DVR == nil {
		return nil
	}
	var out []ActivityTask
	now := time.Now()
	for _, r := range h.DVR.ActiveRecordings() {
		title := i18n.T(ctx, "Recording {title}", "title", r.Title)
		if r.Channel != "" {
			title = i18n.T(ctx, "Recording {title} on {channel}", "title", r.Title, "channel", r.Channel)
		}
		total := int(r.Stop.Sub(r.Start).Seconds())
		done := min(max(int(now.Sub(r.Start).Seconds()), 0), max(total, 0))
		left := r.Stop.Sub(now).Round(time.Minute)
		detail := i18n.T(ctx, "Finishing")
		if left > 0 {
			detail = i18n.T(ctx, "{time} left", "time", strings.TrimSuffix(left.String(), "0s"))
		}
		out = append(out, ActivityTask{Id: fmt.Sprintf("recording:%d", r.ID), Kind: ActivityTaskKindTask, State: ActivityTaskStateRunning, Title: title,
			Progress: &ScanProgress{Phase: Probing, Done: done, Total: total, Current: ptr(detail)}, Link: ptr("/livetv?tab=recordings")})
	}
	return out
}

// vodSaveActivity lists the VOD downloads that are running, and one line for the ones waiting
// (with why, when the queue is held up).
func (h *Handlers) vodSaveActivity(ctx context.Context) []ActivityTask {
	if h.VODSaves == nil {
		return nil
	}
	saves, err := h.VODSaves.List(ctx)
	if err != nil {
		return nil
	}
	var out []ActivityTask
	waiting, reason := 0, ""
	for _, v := range saves {
		switch v.State {
		case vodsave.Queued, vodsave.Paused:
			waiting++
			if reason == "" && v.PauseReason != "" {
				reason = i18n.T(ctx, v.PauseReason)
			}
			continue
		case vodsave.Downloading, vodsave.Processing, vodsave.Verifying:
		default:
			continue
		}
		t := ActivityTask{Id: fmt.Sprintf("download:%d", v.ID), Kind: ActivityTaskKindDownload, State: ActivityTaskStateRunning}
		const mb = 1 << 20
		switch v.State {
		case vodsave.Downloading:
			t.Title = i18n.T(ctx, "Downloading {title}", "title", v.Title)
			if v.Connections > 1 {
				t.Title = i18n.TN(ctx, "Downloading {title} ({count} connection)", "Downloading {title} ({count} connections)", v.Connections, "title", v.Title)
			}
			detail := i18n.T(ctx, "{done} of {total} GB", "done", fmt.Sprintf("%.1f", float64(v.BytesDone)/(1<<30)), "total", fmt.Sprintf("%.1f", float64(v.BytesTotal)/(1<<30)))
			if v.SpeedBps > 0 {
				detail += " · " + i18n.T(ctx, "{speed} MB/s", "speed", fmt.Sprintf("%.1f", v.SpeedBps/mb))
			}
			if v.ETASeconds > 0 {
				detail += " · " + i18n.T(ctx, "{time} left", "time", (time.Duration(v.ETASeconds)*time.Second).Round(time.Minute).String())
			}
			t.Progress = &ScanProgress{Phase: Probing, Done: int(v.BytesDone / mb), Total: int(v.BytesTotal / mb), Current: ptr(detail)}
		default:
			t.Title = i18n.T(ctx, "Converting {title}", "title", v.Title)
			if v.State == vodsave.Verifying {
				t.Title = i18n.T(ctx, "Checking {title}", "title", v.Title)
			}
			t.Progress = &ScanProgress{Phase: Probing, Done: int(v.Progress * 100), Total: 100}
		}
		out = append(out, t)
	}
	if waiting > 0 {
		t := ActivityTask{Id: "download:waiting", Kind: ActivityTaskKindDownload, State: ActivityTaskStateQueued,
			Title: i18n.TN(ctx, "{count} VOD download waiting", "{count} VOD downloads waiting", waiting)}
		if reason != "" {
			t.Progress = &ScanProgress{Phase: Walking, Current: ptr(reason)}
		}
		out = append(out, t)
	}
	return out
}

// decisionText is how a stream is played, for the activity list.
func decisionText(ctx context.Context, d playback.Decision) string {
	switch d.Method {
	case playback.DirectPlay:
		return i18n.T(ctx, "Direct Play")
	case playback.DirectStream:
		return i18n.T(ctx, "Direct Stream")
	}
	return i18n.T(ctx, "Transcode {codec} {height}p {kbps} kbps", "codec", d.VideoCodec, "height", strconv.Itoa(d.Height), "kbps", strconv.Itoa(d.VideoKbps))
}

// ---------- logs ----------

func (h *Handlers) GetLogs(ctx context.Context, req GetLogsRequestObject) (GetLogsResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return GetLogs401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return GetLogs403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	out := GetLogs200JSONResponse{}
	if h.Logs == nil {
		return out, nil
	}
	min := slog.LevelInfo
	if req.Params.Level != nil {
		min.UnmarshalText([]byte(*req.Params.Level))
	}
	limit := 500
	if req.Params.Limit != nil && *req.Params.Limit > 0 && *req.Params.Limit <= 5000 {
		limit = *req.Params.Limit
	}
	for _, e := range h.Logs.Recent(min, limit) {
		lvl := LogEntryLevel(strings.ToLower(e.Level.String()))
		le := LogEntry{Time: e.Time, Level: lvl, Message: e.Message}
		if len(e.Attrs) > 0 {
			attrs := e.Attrs
			le.Attrs = &attrs
		}
		out = append(out, le)
	}
	return out, nil
}
