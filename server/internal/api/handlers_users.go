package api

import (
	"context"
	"errors"
	"log/slog"
	"strings"

	"marquee/internal/auth"
	"marquee/internal/i18n"
	"marquee/internal/items"
	"marquee/internal/settings"
)

// access returns the caller's item visibility rules for listings: libraries, Home, search,
// browse, Discover, collections, playlists, people, "More like this"… Live TV recordings are
// never listed there, for anyone, admins included: they appear only under Live TV →
// Recordings and are opened from there (itemAccess).
func access(ctx context.Context) items.Access {
	s, ok := session(ctx)
	if !ok {
		return items.Unrestricted
	}
	return userAccess(s.User)
}

// userAccess returns a user's item visibility rules for listings (see access).
func userAccess(u auth.User) items.Access {
	acc := userItemAccess(u)
	acc.HideRecordings, acc.AllowRecordings = true, false
	return acc
}

// itemAccess returns the caller's rules for opening an item by id (its page, playback,
// subtitles, the Recordings list…): Live TV recordings are allowed to who may view DVR
// recordings, within their rating limit.
func itemAccess(ctx context.Context) items.Access {
	s, ok := session(ctx)
	if !ok {
		return items.Unrestricted
	}
	return userItemAccess(s.User)
}

// userItemAccess returns a user's rules for opening an item by id (see itemAccess).
func userItemAccess(u auth.User) items.Access {
	acc := items.Access{UserID: u.ID}
	if u.IsAdmin {
		return acc
	}
	acc.HideRecordings = !u.Restrictions.DVRViewAllowed()
	acc.AllowRecordings = !acc.HideRecordings
	if r := u.Restrictions; r.LibraryIDs != nil {
		acc.LibraryIDs = append([]int64{}, *r.LibraryIDs...)
	}
	if r := u.Restrictions.MaxContentRating; r != nil {
		acc.MaxRating = *r
	}
	return acc
}

// canSeeLibrary reports whether a library is listed to the caller (sidebar, Home, search,
// browse): never a Live TV recordings library (see access).
func (h *Handlers) canSeeLibrary(ctx context.Context, id int64) bool {
	if h.Libraries != nil && h.Libraries.IsRecordings(ctx, id) {
		return false
	}
	acc := access(ctx)
	if acc.LibraryIDs == nil {
		return true
	}
	for _, l := range acc.LibraryIDs {
		if l == id {
			return true
		}
	}
	return false
}

func toAPIRestrictions(r auth.Restrictions) UserRestrictions {
	out := UserRestrictions{LibraryIds: r.LibraryIDs, AllowRemote: ptr(r.RemoteAllowed()), RemoteQualityKbps: ptr(r.RemoteQualityKbps),
		CanRequest: ptr(r.CanRequest), CanRecord: ptr(r.DVRRecordAllowed()), SeerrUserId: r.SeerrUserID,
		AutoApproveRequests: ptr(r.AutoApproveRequests), CanDownloadVod: ptr(r.VODDownloads), CanUseDJ: ptr(r.UseDJ && !r.IsKid),
		CanRecordDVR: ptr(r.DVRRecordAllowed()), CanViewDVR: ptr(r.DVRViewAllowed()), DvrQuotaGb: r.DVRQuotaGB,
		LiveTv: ptr(r.LiveTVAllowed()), Friend: ptr(r.Friend), IsKid: ptr(r.IsKid), OpenSignIn: ptr(r.OpenSignIn),
		DailyLimitMinutes: r.DailyLimitMinutes, WeekendLimitMinutes: r.WeekendLimitMinutes,
		AllowedFrom: nz(r.AllowedFrom), AllowedUntil: nz(r.AllowedUntil)}
	if r.MaxContentRating != nil {
		out.MaxContentRating = ptr(UserRestrictionsMaxContentRating(*r.MaxContentRating))
	}
	return out
}

func fromAPIRestrictions(r *UserRestrictions) (auth.Restrictions, error) {
	var out auth.Restrictions
	if r == nil {
		return out, nil
	}
	out.LibraryIDs = r.LibraryIds
	if r.MaxContentRating != nil && *r.MaxContentRating != "" {
		v := string(*r.MaxContentRating)
		if items.RatingLevel(v) == 0 {
			return out, invalidInput(i18n.K("unknown content rating {rating}"), "rating", v)
		}
		out.MaxContentRating = &v
	}
	out.AllowRemote = r.AllowRemote
	if r.RemoteQualityKbps != nil {
		if *r.RemoteQualityKbps < 0 {
			return out, errors.New(i18n.K("remote quality cannot be negative"))
		}
		out.RemoteQualityKbps = *r.RemoteQualityKbps
	}
	if r.CanRequest != nil {
		out.CanRequest = *r.CanRequest
	}
	set(&out.AutoApproveRequests, r.AutoApproveRequests)
	set(&out.VODDownloads, r.CanDownloadVod)
	set(&out.UseDJ, r.CanUseDJ)
	// Only "no" is stored; canRecord is the old name, read when canRecordDVR isn't sent.
	switch {
	case r.CanRecordDVR != nil && !*r.CanRecordDVR:
		out.RecordDVR = r.CanRecordDVR
	case r.CanRecordDVR == nil && r.CanRecord != nil && !*r.CanRecord:
		out.RecordDVR = r.CanRecord
	}
	if r.CanViewDVR != nil && !*r.CanViewDVR {
		out.ViewDVR = r.CanViewDVR
	}
	if q := r.DvrQuotaGb; q != nil {
		if *q < 0 || *q > 1_000_000 {
			return out, errors.New(i18n.K("the DVR quota must be 0 (unlimited) to 1,000,000 GB"))
		}
		out.DVRQuotaGB = ptr(*q)
	}
	if r.LiveTv != nil && !*r.LiveTv {
		out.LiveTV = r.LiveTv // only "no" is stored; absent means allowed
	}
	// liveTvGroups is deprecated and ignored: channel groups no longer limit anyone.
	out.SeerrUserID = r.SeerrUserId
	set(&out.Friend, r.Friend)
	set(&out.IsKid, r.IsKid)
	set(&out.OpenSignIn, r.OpenSignIn)
	if err := timeLimitsFromAPI(r, &out); err != nil {
		return out, err
	}
	return out, nil
}

func toAPIPrefs(p auth.Preferences) UserPreferences {
	out := UserPreferences{Language: nz(p.Language), AudioLanguage: nz(p.AudioLanguage), SubtitleLanguage: nz(p.SubtitleLanguage),
		LocalQualityKbps: ptr(p.LocalQualityKbps), RemoteQualityKbps: ptr(p.RemoteQualityKbps),
		CinemaTrailers: ptr(p.CinemaTrailers == nil || *p.CinemaTrailers), RatingPrompt: ptr(p.RatingPrompt == nil || *p.RatingPrompt),
		NightMode: ptr(p.NightMode)}
	if p.SubtitleMode != "" {
		out.SubtitleMode = ptr(UserPreferencesSubtitleMode(p.SubtitleMode))
	}
	if st := p.SubtitleStyle; st != nil {
		out.SubtitleStyle = &SubtitleStyle{Color: nz(st.Color)}
		if st.Size != "" {
			out.SubtitleStyle.Size = ptr(SubtitleStyleSize(st.Size))
		}
		if st.Background != "" {
			out.SubtitleStyle.Background = ptr(SubtitleStyleBackground(st.Background))
		}
		if st.Position != "" {
			out.SubtitleStyle.Position = ptr(SubtitleStylePosition(st.Position))
		}
	}
	return out
}

func fromAPIPrefs(p UserPreferences) (auth.Preferences, error) {
	out := auth.Preferences{}
	if l := nzs(p.Language); l != "" {
		if _, ok := auth.Languages[l]; !ok {
			return out, invalidInput(i18n.K("language \"{code}\" isn't one the apps come in"), "code", l)
		}
		out.Language = l
	}
	set(&out.AudioLanguage, p.AudioLanguage)
	set(&out.SubtitleLanguage, p.SubtitleLanguage)
	set(&out.LocalQualityKbps, p.LocalQualityKbps)
	set(&out.RemoteQualityKbps, p.RemoteQualityKbps)
	set(&out.NightMode, p.NightMode)
	if p.CinemaTrailers != nil && !*p.CinemaTrailers {
		out.CinemaTrailers = p.CinemaTrailers // only "no" is stored
	}
	if p.RatingPrompt != nil && !*p.RatingPrompt {
		out.RatingPrompt = p.RatingPrompt
	}
	if p.SubtitleMode != nil {
		out.SubtitleMode = string(*p.SubtitleMode)
	}
	if p.SubtitleStyle != nil {
		st, err := fromAPISubtitleStyle(*p.SubtitleStyle)
		if err != nil {
			return out, err
		}
		out.SubtitleStyle = st
	}
	return out, nil
}

// fromAPISubtitleStyle validates a subtitle style (PLAY-20); nil when nothing is set.
func fromAPISubtitleStyle(p SubtitleStyle) (*auth.SubtitleStyle, error) {
	var st auth.SubtitleStyle
	if p.Size != nil && *p.Size != "" {
		if !p.Size.Valid() {
			return nil, invalidInput(i18n.K("unknown subtitle size {size}"), "size", string(*p.Size))
		}
		st.Size = string(*p.Size)
	}
	if p.Color != nil && *p.Color != "" {
		if !validHexColor(*p.Color) {
			return nil, errors.New(i18n.K("subtitle colour must look like #RRGGBB"))
		}
		st.Color = strings.ToUpper(*p.Color)
	}
	if p.Background != nil && *p.Background != "" {
		if !p.Background.Valid() {
			return nil, invalidInput(i18n.K("unknown subtitle background {background}"), "background", string(*p.Background))
		}
		st.Background = string(*p.Background)
	}
	if p.Position != nil && *p.Position != "" {
		if !p.Position.Valid() {
			return nil, invalidInput(i18n.K("unknown subtitle position {position}"), "position", string(*p.Position))
		}
		st.Position = string(*p.Position)
	}
	if st == (auth.SubtitleStyle{}) {
		return nil, nil
	}
	return &st, nil
}

// validHexColor accepts #RRGGBB.
func validHexColor(c string) bool {
	if len(c) != 7 || c[0] != '#' {
		return false
	}
	for _, r := range c[1:] {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f' || r >= 'A' && r <= 'F') {
			return false
		}
	}
	return true
}

func validPIN(p string) bool {
	if len(p) != 4 {
		return false
	}
	for _, c := range p {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func adminCheck(ctx context.Context) (authed, admin bool) { return isAdmin(ctx) }

// ---------- /me ----------

func (h *Handlers) UpdateMe(ctx context.Context, req UpdateMeRequestObject) (UpdateMeResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return UpdateMe401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	b := req.Body
	upd := auth.UserUpdate{}
	if b.DisplayName != nil {
		name := strings.TrimSpace(*b.DisplayName)
		if name == "" || len(name) > 64 {
			return UpdateMe400JSONResponse{BadRequestJSONResponse(apiErr("invalid", i18n.K("display name must be 1–64 characters")))}, nil
		}
		upd.DisplayName = &name
	}
	if b.NewPassword != nil {
		if s.User.IsManaged {
			return UpdateMe403JSONResponse{ForbiddenJSONResponse(apiErr("forbidden", i18n.K("managed profiles can't set a password")))}, nil
		}
		if len(*b.NewPassword) < 8 {
			return UpdateMe400JSONResponse{BadRequestJSONResponse(apiErr("invalid", i18n.K("password must be at least 8 characters")))}, nil
		}
		cur := ""
		if b.CurrentPassword != nil {
			cur = *b.CurrentPassword
		}
		// Changing an existing password needs the current one; setting a first one doesn't.
		if s.User.HasPassword {
			if ok, err := h.Auth.CheckPassword(ctx, s.User.ID, cur); err != nil {
				return nil, internal(ctx, "updateMe", err)
			} else if !ok {
				return UpdateMe403JSONResponse{ForbiddenJSONResponse(apiErr("wrong_password", i18n.K("current password is incorrect")))}, nil
			}
		}
		upd.Password = b.NewPassword
	}
	if b.Pin != nil {
		if *b.Pin != "" && !validPIN(*b.Pin) {
			return UpdateMe400JSONResponse{BadRequestJSONResponse(apiErr("invalid", i18n.K("PIN must be 4 digits")))}, nil
		}
		if s.User.IsManaged && !s.User.IsAdmin {
			// A child shouldn't be able to remove or change the PIN their parent set.
			return UpdateMe403JSONResponse{ForbiddenJSONResponse(apiErr("forbidden", i18n.K("ask an administrator to change this PIN")))}, nil
		}
		upd.PIN = b.Pin
	}
	if b.Preferences != nil {
		p, err := fromAPIPrefs(*b.Preferences)
		if err != nil {
			return UpdateMe400JSONResponse{BadRequestJSONResponse(apiErr("invalid", errText(ctx, err)))}, nil
		}
		// A location has a route of its own (MUSIC-27), so apps sending the preferences they
		// know about don't wipe it.
		p.Location = s.User.Preferences.Location
		// So do apps that don't know about the app language (USER-24); choosing one makes it
		// the audio and subtitle language as well.
		if b.Preferences.Language == nil {
			p.Language = s.User.Preferences.Language
		}
		p.FollowLanguage(s.User.Preferences)
		upd.Preferences = &p
	}
	if b.Email != nil {
		if s.User.IsManaged && !s.User.IsAdmin {
			// Reset links go to this address, so a child mustn't be able to point it at themselves.
			return UpdateMe403JSONResponse{ForbiddenJSONResponse(apiErr("forbidden", i18n.K("ask an administrator to change this email address")))}, nil
		}
		e, err := auth.NormalizeEmail(*b.Email)
		if err != nil {
			return UpdateMe400JSONResponse{BadRequestJSONResponse(apiErr("invalid", err.Error()))}, nil
		}
		upd.Email = &e
	}
	u, err := h.Auth.Update(ctx, s.User.ID, upd)
	if errors.Is(err, auth.ErrEmailTaken) {
		return UpdateMe409JSONResponse{ConflictJSONResponse(apiErr("email_taken", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "updateMe", err)
	}
	return UpdateMe200JSONResponse(toAPIUser(u)), nil
}

// ---------- users (admin) ----------

func (h *Handlers) ListUsers(ctx context.Context, _ ListUsersRequestObject) (ListUsersResponseObject, error) {
	switch authed, admin := adminCheck(ctx); {
	case !authed:
		return ListUsers401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return ListUsers403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	list, err := h.Auth.ListUsers(ctx)
	if err != nil {
		return nil, internal(ctx, "listUsers", err)
	}
	out := make(ListUsers200JSONResponse, len(list))
	for i, u := range list {
		out[i] = toAPIUser(u)
	}
	return out, nil
}

var errAdminKid = i18n.K("an administrator can't be a kid's profile")

// invalidInput is an error about a request's values whose message is shown to the person:
// text is English, marked with i18n.K, with {placeholders} filled from kv. errText shows it in
// the person's language.
func invalidInput(text string, kv ...any) error {
	return &settings.ValidationError{Msg: i18n.T(i18n.For("en"), text, kv...), Key: text, Args: kv}
}

// errText is an error's message in the context's language: an invalidInput's (or a settings
// ValidationError's) text, else the error's own text if that's a fixed message.
func errText(ctx context.Context, err error) string {
	var ve *settings.ValidationError
	if errors.As(err, &ve) {
		return ve.Text(ctx)
	}
	return i18n.T(ctx, err.Error())
}

func (h *Handlers) CreateUser(ctx context.Context, req CreateUserRequestObject) (CreateUserResponseObject, error) {
	switch authed, admin := adminCheck(ctx); {
	case !authed:
		return CreateUser401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return CreateUser403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	b := req.Body
	bad := func(msg string) (CreateUserResponseObject, error) {
		return CreateUser400JSONResponse{BadRequestJSONResponse(apiErr("invalid", msg))}, nil
	}
	n := auth.NewUser{Username: strings.TrimSpace(b.Username)}
	if n.Username == "" || len(n.Username) > 64 {
		return bad(i18n.K("username must be 1–64 characters"))
	}
	set(&n.DisplayName, b.DisplayName)
	n.DisplayName = strings.TrimSpace(n.DisplayName)
	set(&n.Password, b.Password)
	set(&n.PIN, b.Pin)
	set(&n.IsAdmin, b.IsAdmin)
	set(&n.IsManaged, b.IsManaged)
	if n.Password != "" && len(n.Password) < 8 {
		return bad(i18n.K("password must be at least 8 characters"))
	}
	if n.PIN != "" && !validPIN(n.PIN) {
		return bad(i18n.K("PIN must be 4 digits"))
	}
	if b.Email != nil {
		e, err := auth.NormalizeEmail(*b.Email)
		if err != nil {
			return bad(err.Error())
		}
		n.Email = e
	}
	r, err := fromAPIRestrictions(b.Restrictions)
	if err != nil {
		return bad(errText(ctx, err))
	}
	if n.IsAdmin && r.IsKid {
		return bad(errAdminKid)
	}
	n.Restrictions = r
	u, err := h.Auth.Create(ctx, n)
	switch {
	case errors.Is(err, auth.ErrUsernameTaken):
		return CreateUser409JSONResponse{ConflictJSONResponse(apiErr("username_taken", err.Error()))}, nil
	case errors.Is(err, auth.ErrEmailTaken):
		return CreateUser409JSONResponse{ConflictJSONResponse(apiErr("email_taken", err.Error()))}, nil
	case errors.Is(err, auth.ErrNoAuthMeans):
		return bad(err.Error())
	case err != nil:
		return nil, internal(ctx, "createUser", err)
	}
	return CreateUser201JSONResponse(toAPIUser(u)), nil
}

func (h *Handlers) UpdateUser(ctx context.Context, req UpdateUserRequestObject) (UpdateUserResponseObject, error) {
	switch authed, admin := adminCheck(ctx); {
	case !authed:
		return UpdateUser401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return UpdateUser403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	b := req.Body
	bad := func(msg string) (UpdateUserResponseObject, error) {
		return UpdateUser400JSONResponse{BadRequestJSONResponse(apiErr("invalid", msg))}, nil
	}
	upd := auth.UserUpdate{DisplayName: b.DisplayName, Password: b.Password, PIN: b.Pin, IsAdmin: b.IsAdmin}
	if b.Password != nil && len(*b.Password) < 8 {
		return bad(i18n.K("password must be at least 8 characters"))
	}
	if b.Pin != nil && *b.Pin != "" && !validPIN(*b.Pin) {
		return bad(i18n.K("PIN must be 4 digits"))
	}
	if b.Email != nil {
		e, err := auth.NormalizeEmail(*b.Email)
		if err != nil {
			return bad(err.Error())
		}
		upd.Email = &e
	}
	if b.Restrictions != nil {
		r, err := fromAPIRestrictions(b.Restrictions)
		if err != nil {
			return bad(errText(ctx, err))
		}
		// A friend stays a friend, a kid a kid, and a profile that signs in without a code
		// stays one, unless the editor says otherwise (older apps don't send them).
		if b.Restrictions.Friend == nil || b.Restrictions.IsKid == nil || b.Restrictions.OpenSignIn == nil {
			if cur, err := h.Auth.GetUser(ctx, req.UserId); err == nil {
				if b.Restrictions.Friend == nil {
					r.Friend = cur.Restrictions.Friend
				}
				if b.Restrictions.IsKid == nil {
					r.IsKid = cur.Restrictions.IsKid
				}
				if b.Restrictions.OpenSignIn == nil {
					r.OpenSignIn = cur.Restrictions.OpenSignIn
				}
			}
		}
		upd.Restrictions = &r
	}
	// However the two came to be asked for together, an administrator isn't a kid.
	if b.IsAdmin != nil || upd.Restrictions != nil {
		if cur, err := h.Auth.GetUser(ctx, req.UserId); err == nil {
			admin, kid := cur.IsAdmin, cur.Restrictions.IsKid
			if b.IsAdmin != nil {
				admin = *b.IsAdmin
			}
			if upd.Restrictions != nil {
				kid = upd.Restrictions.IsKid
			}
			if admin && kid {
				return bad(errAdminKid)
			}
		}
	}
	u, err := h.Auth.Update(ctx, req.UserId, upd)
	switch {
	case errors.Is(err, auth.ErrUserNotFound):
		return UpdateUser404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	case errors.Is(err, auth.ErrLastAdmin):
		return UpdateUser409JSONResponse{ConflictJSONResponse(apiErr("last_admin", err.Error()))}, nil
	case errors.Is(err, auth.ErrEmailTaken):
		return UpdateUser409JSONResponse{ConflictJSONResponse(apiErr("email_taken", err.Error()))}, nil
	case errors.Is(err, auth.ErrNoAuthMeans):
		return bad(i18n.K("set a password to make this user an administrator"))
	case err != nil && strings.Contains(err.Error(), "managed profiles"):
		return bad(err.Error())
	case err != nil:
		return nil, internal(ctx, "updateUser", err)
	}
	return UpdateUser200JSONResponse(toAPIUser(u)), nil
}

func (h *Handlers) DeleteUser(ctx context.Context, req DeleteUserRequestObject) (DeleteUserResponseObject, error) {
	switch authed, admin := adminCheck(ctx); {
	case !authed:
		return DeleteUser401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return DeleteUser403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	err := h.Auth.Delete(ctx, req.UserId)
	switch {
	case errors.Is(err, auth.ErrUserNotFound):
		return DeleteUser404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	case errors.Is(err, auth.ErrLastAdmin):
		return DeleteUser409JSONResponse{ConflictJSONResponse(apiErr("last_admin", err.Error()))}, nil
	case err != nil:
		return nil, internal(ctx, "deleteUser", err)
	}
	if err := h.Avatars.Remove(ctx, req.UserId); err != nil {
		slog.WarnContext(ctx, "remove avatar", "user", req.UserId, "err", err)
	}
	if h.Remote != nil {
		h.Remote.DropUser(req.UserId)
	}
	if h.Speakers != nil {
		h.Speakers.DropUser(ctx, req.UserId)
	}
	return DeleteUser204Response{}, nil
}

// ---------- profiles ----------

func (h *Handlers) ListProfiles(ctx context.Context, _ ListProfilesRequestObject) (ListProfilesResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return ListProfiles401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	list, err := h.Auth.ListUsers(ctx)
	if err != nil {
		return nil, internal(ctx, "profiles", err)
	}
	// Friends (USER-13) only see themselves; the household doesn't see friends.
	me, _ := session(ctx)
	out := ListProfiles200JSONResponse{}
	for _, u := range list {
		if u.ID == me.User.ID || (!me.User.Restrictions.Friend && !u.Restrictions.Friend) {
			out = append(out, toAPIProfile(ctx, u))
		}
	}
	return out, nil
}

func (h *Handlers) SwitchProfile(ctx context.Context, req SwitchProfileRequestObject) (SwitchProfileResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return SwitchProfile401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	target, err := h.Auth.GetUser(ctx, req.UserId)
	if errors.Is(err, auth.ErrUserNotFound) {
		return SwitchProfile404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "switch", err)
	}
	if target.ID != s.User.ID && (s.User.Restrictions.Friend || target.Restrictions.Friend) {
		return SwitchProfile404JSONResponse{NotFoundJSONResponse(apiErr("not_found", auth.ErrUserNotFound.Error()))}, nil
	}
	b := req.Body
	pin, pw := "", ""
	set(&pin, b.Pin)
	set(&pw, b.Password)
	ip := requestInfo(ctx).ClientIP
	// Away from home a two-factor account needs its authenticator code, which switching
	// doesn't take: a PIN (even sent with a password) or a password alone isn't enough.
	if pinBlockedBy2FA(ctx, target) {
		return SwitchProfile401JSONResponse{UnauthorizedJSONResponse(apiErr("password_required", errPinNeeds2FA))}, nil
	}
	// Admins can switch into managed profiles without the PIN, and anyone into a profile an
	// admin chose to open without one at home (USER-22).
	if !(s.User.IsAdmin && target.IsManaged) && !openSignIn(ctx, target) {
		err = h.Auth.VerifySwitch(ctx, ip, target, pin, pw)
		var rl *auth.RateLimitedError
		switch {
		case errors.As(err, &rl):
			return SwitchProfile429JSONResponse{TooManyRequestsJSONResponse(rateLimitedErr(ctx, rl))}, nil
		case errors.Is(err, auth.ErrWrongPIN):
			return SwitchProfile401JSONResponse{UnauthorizedJSONResponse(apiErr("wrong_pin", err.Error()))}, nil
		case err != nil:
			return nil, internal(ctx, "switch", err)
		}
	}
	if !validDevice(b.Device) {
		return SwitchProfile401JSONResponse{UnauthorizedJSONResponse(apiErr("invalid_device", i18n.K("device clientId and name are required")))}, nil
	}
	token, err := h.Auth.IssueToken(ctx, h.DB, target.ID, toDevice(b.Device), ip)
	if err != nil {
		return nil, internal(ctx, "switch", err)
	}
	// The previous profile's session on this device ends. Switching to the profile already
	// signed in on this device renewed that same session: ending it would end the new one.
	var issued int64
	if err := h.DB.QueryRowContext(ctx, `SELECT id FROM devices WHERE user_id = ? AND client_id = ?`, target.ID, b.Device.ClientId).Scan(&issued); err != nil {
		return nil, internal(ctx, "switch", err)
	}
	if issued != s.DeviceID {
		if err := h.Auth.RevokeDevice(ctx, s.DeviceID); err != nil {
			return nil, internal(ctx, "switch", err)
		}
	}
	return SwitchProfile200JSONResponse{Token: token, User: toAPIUser(target)}, nil
}

// ---------- devices ----------

func (h *Handlers) ListDevices(ctx context.Context, _ ListDevicesRequestObject) (ListDevicesResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return ListDevices401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	uid := s.User.ID
	if s.User.IsAdmin {
		uid = 0
	}
	list, err := h.Auth.ListDevices(ctx, uid)
	if err != nil {
		return nil, internal(ctx, "devices", err)
	}
	out := make(ListDevices200JSONResponse, len(list))
	for i, d := range list {
		out[i] = Device{Id: d.ID, UserId: d.UserID, UserName: d.UserName, Name: d.Name, Platform: d.Platform,
			Product: nz(d.Product), Version: nz(d.Version), LastIp: nz(d.LastIP), LastSeenAt: d.LastSeenAt,
			CreatedAt: d.CreatedAt, Current: d.ID == s.DeviceID}
	}
	return out, nil
}

func (h *Handlers) RevokeDevice(ctx context.Context, req RevokeDeviceRequestObject) (RevokeDeviceResponseObject, error) {
	s, ok := session(ctx)
	if !ok {
		return RevokeDevice401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	owner, err := h.Auth.DeviceOwner(ctx, req.DeviceId)
	if errors.Is(err, auth.ErrUserNotFound) {
		return RevokeDevice404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("device not found")))}, nil
	}
	if err != nil {
		return nil, internal(ctx, "revoke", err)
	}
	if owner != s.User.ID && !s.User.IsAdmin {
		return RevokeDevice403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	if err := h.Auth.RevokeDevice(ctx, req.DeviceId); err != nil {
		return nil, internal(ctx, "revoke", err)
	}
	return RevokeDevice204Response{}, nil
}

// ---------- search ----------

func (h *Handlers) Search(ctx context.Context, req SearchRequestObject) (SearchResponseObject, error) {
	if _, ok := session(ctx); !ok {
		return Search401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	limit := 10
	if req.Params.Limit != nil && *req.Params.Limit > 0 && *req.Params.Limit <= 50 {
		limit = *req.Params.Limit
	}
	// Search only libraries the user can see that are included in search.
	acc := access(ctx)
	libs, err := h.Libraries.List(ctx)
	if err != nil {
		return nil, internal(ctx, "search", err)
	}
	ids := []int64{}
	for _, l := range libs {
		if (l.Options.IncludeInSearch == nil || *l.Options.IncludeInSearch) && h.canSeeLibrary(ctx, l.ID) {
			ids = append(ids, l.ID)
		}
	}
	acc.LibraryIDs = ids
	groups, err := h.Items.SearchFavorites(ctx, acc, req.Params.Q, limit, req.Params.Favorites != nil && *req.Params.Favorites)
	if err != nil {
		return nil, internal(ctx, "search", err)
	}
	out := SearchResults{Query: req.Params.Q, Groups: make([]SearchGroup, len(groups))}
	for i, g := range groups {
		sg := SearchGroup{Type: ItemType(g.Type), Items: make([]ItemSummary, len(g.Items))}
		for j, it := range g.Items {
			sg.Items[j] = toAPISummary(it)
		}
		out.Groups[i] = sg
	}
	return Search200JSONResponse(out), nil
}
