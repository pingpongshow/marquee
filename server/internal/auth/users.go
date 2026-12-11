package auth

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/mail"
	"strings"
	"time"

	"marquee/internal/i18n"
)

var (
	ErrLastAdmin        = errors.New(i18n.K("there must be at least one administrator"))
	ErrPasswordRequired = errors.New(i18n.K("this profile signs in with a password"))
	ErrWrongPIN         = errors.New(i18n.K("incorrect PIN or password"))
	ErrNoAuthMeans      = errors.New(i18n.K("administrators need a password"))
)

// Restrictions limit what a user can see and how they can stream (USER-2, WAN-4).
type Restrictions struct {
	// IsKid: a kid's profile, set by an admin. Kids don't get In Town (MUSIC-27). What they
	// can watch is MaxContentRating's business.
	IsKid             bool     `json:"isKid,omitempty"`
	LibraryIDs        *[]int64 `json:"libraryIds,omitempty"` // nil = all libraries
	MaxContentRating  *string  `json:"maxContentRating,omitempty"`
	AllowRemote       *bool    `json:"allowRemote,omitempty"` // nil = allowed
	RemoteQualityKbps int      `json:"remoteQualityKbps,omitempty"`
	// CanRequest lets the user ask for titles through Seerr (REQ-1); admins always may.
	CanRequest bool `json:"canRequest,omitempty"`
	// AutoApproveRequests sends the user's requests straight to Seerr, without waiting for an
	// admin (admins' own requests always go straight through).
	AutoApproveRequests bool `json:"autoApproveRequests,omitempty"`
	// VODDownloads lets the user queue films and episodes on demand in the VOD download tool
	// (into the library's download folders); admins always may. Managing the queue and
	// upgrades that replace the library's copies stay with admins.
	VODDownloads bool `json:"canDownloadVod,omitempty"`
	// UseDJ lets the user use DJm Studio, the Mac DJ app (DJ-1); admins always may, kids never.
	UseDJ bool `json:"canUseDJ,omitempty"`
	// RecordDVR: nil or true = may schedule Live TV recordings (LIVE-5); ViewDVR: nil or
	// true = may see and play the household's recordings. Admins always may. Only "no" is
	// stored. (Recording used to be opt-in as "canRecord"; migration 41 converted it.)
	RecordDVR *bool `json:"canRecordDVR,omitempty"`
	ViewDVR   *bool `json:"canViewDVR,omitempty"`
	// DVRQuotaGB is this user's recording quota: nil = the server default, 0 = unlimited.
	DVRQuotaGB *int `json:"dvrQuotaGB,omitempty"`
	// LiveTV: nil or true = may watch Live TV (LIVE-4), every channel group (per-user group
	// limits were dropped; a stored "liveTvGroups" is ignored and removed by migration 46).
	LiveTV      *bool  `json:"liveTv,omitempty"`
	SeerrUserID *int64 `json:"seerrUserId,omitempty"`
	// Friend: joined through an invite (USER-13). Signs in with a password, isn't on the
	// profile picker, and can't switch to household profiles.
	Friend bool `json:"friend,omitempty"`
	// OpenSignIn: an admin chose that this profile signs in from the profile picker without a
	// PIN or password (USER-22), at home only: away from home it asks as before. Its password
	// and PIN, if it has them, still work, and the username and password form still needs the
	// password. Not for friends, who aren't on the picker.
	OpenSignIn bool `json:"openSignIn,omitempty"`
	// Time limits (kids' profiles; never for admins): minutes of video a day (nil or 0 =
	// none), at weekends instead (nil = the same, 0 = none), and viewing hours ("HH:MM",
	// both empty = any time; the window may cross midnight). See package timelimit.
	DailyLimitMinutes   *int   `json:"dailyLimitMinutes,omitempty"`
	WeekendLimitMinutes *int   `json:"weekendLimitMinutes,omitempty"`
	AllowedFrom         string `json:"allowedFrom,omitempty"`
	AllowedUntil        string `json:"allowedUntil,omitempty"`
}

// IsKid reports a kid's profile. An admin is never one, whatever's stored.
func (u User) IsKid() bool { return !u.IsAdmin && u.Restrictions.IsKid }

// DJAllowed reports whether the user may use the DJ app: admins always, kids never, others
// when an admin allowed it (DJ-1).
func (u User) DJAllowed() bool { return u.IsAdmin || (!u.IsKid() && u.Restrictions.UseDJ) }

// LiveTVAllowed reports whether the user may watch Live TV at all.
func (r Restrictions) LiveTVAllowed() bool { return r.LiveTV == nil || *r.LiveTV }

// DVRRecordAllowed reports whether a non-admin may schedule recordings.
func (r Restrictions) DVRRecordAllowed() bool { return r.RecordDVR == nil || *r.RecordDVR }

// DVRViewAllowed reports whether a non-admin may see and play recordings.
func (r Restrictions) DVRViewAllowed() bool { return r.ViewDVR == nil || *r.ViewDVR }

// RemoteAllowed reports whether the user may stream outside the LAN.
func (r Restrictions) RemoteAllowed() bool { return r.AllowRemote == nil || *r.AllowRemote }

// Preferences are per-user playback defaults.
type Preferences struct {
	// Language is the apps' language (USER-24): a tag from Languages; empty = the device's.
	Language          string `json:"language,omitempty"`
	AudioLanguage     string `json:"audioLanguage,omitempty"`
	SubtitleLanguage  string `json:"subtitleLanguage,omitempty"`
	SubtitleMode      string `json:"subtitleMode,omitempty"`
	LocalQualityKbps  int    `json:"localQualityKbps,omitempty"`
	RemoteQualityKbps int    `json:"remoteQualityKbps,omitempty"`
	CinemaTrailers    *bool  `json:"cinemaTrailers,omitempty"` // nil = on (PLAY-18)
	RatingPrompt      *bool  `json:"ratingPrompt,omitempty"`   // nil = on (USER-19)
	NightMode         bool   `json:"nightMode,omitempty"`      // night mode (dialogue boost) by default
	// SubtitleStyle is how text subtitles look (PLAY-20); nil = the defaults.
	SubtitleStyle *SubtitleStyle `json:"subtitleStyle,omitempty"`
	// Location is where they want to hear about concerts (MUSIC-27); nil = not set. Only they
	// can see it, so it isn't part of the preferences the API returns.
	Location *Location `json:"location,omitempty"`
}

// Location is coarse on purpose: a postcode or a city, plus country and how far they'd go.
type Location struct {
	PostalCode  string `json:"postalCode,omitempty"`
	City        string `json:"city,omitempty"`
	CountryCode string `json:"countryCode"`
	Distance    int    `json:"distance"`
	Unit        string `json:"unit"`
}

// SubtitleStyle holds a person's subtitle look; empty fields mean the default.
type SubtitleStyle struct {
	Size       string `json:"size,omitempty"`       // small, medium, large, huge
	Color      string `json:"color,omitempty"`      // #RRGGBB
	Background string `json:"background,omitempty"` // none, outline, translucent, opaque
	Position   string `json:"position,omitempty"`   // bottom, raised
}

type NewUser struct {
	Username, DisplayName, Password, PIN string
	Email                                string // optional; NormalizeEmail it first
	IsAdmin, IsManaged                   bool
	Restrictions                         Restrictions
	// Imported users (from Plex) may start without a password; they can't sign in or be
	// switched to until an administrator sets one.
	Imported bool
}

type UserUpdate struct {
	DisplayName  *string
	Password     *string
	PIN          *string // "" removes
	Email        *string // "" removes; NormalizeEmail it first
	IsAdmin      *bool
	Restrictions *Restrictions
	Preferences  *Preferences
}

func (s *Service) ListUsers(ctx context.Context) ([]User, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT `+userCols+` FROM users u ORDER BY u.is_admin DESC, u.display_name COLLATE NOCASE`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []User
	for rows.Next() {
		u, err := scanUser(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, u)
	}
	return out, rows.Err()
}

func (s *Service) GetUser(ctx context.Context, id int64) (User, error) { return getUser(ctx, s.db, id) }

// Create adds a user. Managed profiles may have no password (they sign in by PIN through
// profile switching); everyone else needs one.
func (s *Service) Create(ctx context.Context, n NewUser) (User, error) {
	// Only administrators must have a password; everyone else may have a password, a PIN,
	// both or neither (on the home network, tapping your profile is enough).
	if n.Password == "" && n.IsAdmin && !n.IsManaged {
		return User{}, ErrNoAuthMeans
	}
	if n.DisplayName == "" {
		n.DisplayName = n.Username
	}
	var pw, pin any
	if n.Password != "" {
		h, err := HashPassword(n.Password)
		if err != nil {
			return User{}, err
		}
		pw = h
	}
	if n.PIN != "" {
		h, err := HashPassword(n.PIN)
		if err != nil {
			return User{}, err
		}
		pin = h
	}
	restr, _ := json.Marshal(n.Restrictions)
	r, err := s.db.ExecContext(ctx, `INSERT INTO users(username, display_name, password_hash, pin_hash, is_admin, is_managed, restrictions, email)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)`, n.Username, n.DisplayName, pw, pin, n.IsAdmin && !n.IsManaged, n.IsManaged, string(restr), nullable(n.Email))
	if err != nil {
		if isEmailConflict(err) {
			return User{}, ErrEmailTaken
		}
		if strings.Contains(err.Error(), "UNIQUE constraint failed") {
			return User{}, ErrUsernameTaken
		}
		return User{}, err
	}
	id, _ := r.LastInsertId()
	return getUser(ctx, s.db, id)
}

// Update applies non-nil fields. Demoting the last admin is refused.
func (s *Service) Update(ctx context.Context, id int64, u UserUpdate) (User, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, err
	}
	defer tx.Rollback()
	cur, err := getUser(ctx, tx, id)
	if err != nil {
		return User{}, err
	}
	if u.DisplayName != nil {
		if _, err := tx.ExecContext(ctx, `UPDATE users SET display_name = ? WHERE id = ?`, *u.DisplayName, id); err != nil {
			return User{}, err
		}
	}
	if u.Password != nil {
		h, err := HashPassword(*u.Password)
		if err != nil {
			return User{}, err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE users SET password_hash = ? WHERE id = ?`, h, id); err != nil {
			return User{}, err
		}
	}
	if u.PIN != nil {
		var pin any
		if *u.PIN != "" {
			h, err := HashPassword(*u.PIN)
			if err != nil {
				return User{}, err
			}
			pin = h
		}
		if _, err := tx.ExecContext(ctx, `UPDATE users SET pin_hash = ? WHERE id = ?`, pin, id); err != nil {
			return User{}, err
		}
	}
	if u.Email != nil {
		if _, err := tx.ExecContext(ctx, `UPDATE users SET email = ? WHERE id = ?`, nullable(*u.Email), id); err != nil {
			if isEmailConflict(err) {
				return User{}, ErrEmailTaken
			}
			return User{}, err
		}
	}
	if u.IsAdmin != nil && *u.IsAdmin != cur.IsAdmin {
		if cur.IsManaged && *u.IsAdmin {
			return User{}, errors.New(i18n.K("managed profiles cannot be administrators"))
		}
		if !*u.IsAdmin {
			if err := ensureAnotherAdmin(ctx, tx, id); err != nil {
				return User{}, err
			}
		} else if !cur.HasPassword && (u.Password == nil || *u.Password == "") {
			return User{}, ErrNoAuthMeans
		}
		if _, err := tx.ExecContext(ctx, `UPDATE users SET is_admin = ? WHERE id = ?`, *u.IsAdmin, id); err != nil {
			return User{}, err
		}
	}
	if u.Restrictions != nil {
		raw, _ := json.Marshal(u.Restrictions)
		if _, err := tx.ExecContext(ctx, `UPDATE users SET restrictions = ? WHERE id = ?`, string(raw), id); err != nil {
			return User{}, err
		}
	}
	if u.Preferences != nil {
		raw, _ := json.Marshal(u.Preferences)
		if _, err := tx.ExecContext(ctx, `UPDATE users SET preferences = ? WHERE id = ?`, string(raw), id); err != nil {
			return User{}, err
		}
	}
	if _, err := tx.ExecContext(ctx, `UPDATE users SET updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE id = ?`, id); err != nil {
		return User{}, err
	}
	if err := tx.Commit(); err != nil {
		return User{}, err
	}
	return getUser(ctx, s.db, id)
}

// NormalizeEmail trims an email address and checks it looks like one ("" stays "").
func NormalizeEmail(e string) (string, error) {
	e = strings.TrimSpace(e)
	if e == "" {
		return "", nil
	}
	a, err := mail.ParseAddress(e)
	if err != nil || a.Address != e || len(e) > 254 || !strings.Contains(e[strings.LastIndex(e, "@")+1:], ".") {
		return "", errors.New(i18n.K("enter an email address like name@example.com"))
	}
	return e, nil
}

func nullable(s string) any {
	if s == "" {
		return nil
	}
	return s
}

func isEmailConflict(err error) bool {
	return strings.Contains(err.Error(), "UNIQUE constraint failed") && strings.Contains(err.Error(), "email")
}

func ensureAnotherAdmin(ctx context.Context, q querier, excluding int64) error {
	var n int
	if err := q.QueryRowContext(ctx, `SELECT COUNT(*) FROM users WHERE is_admin = 1 AND id != ?`, excluding).Scan(&n); err != nil {
		return err
	}
	if n == 0 {
		return ErrLastAdmin
	}
	return nil
}

// Delete removes a user; devices, watch state and playlists cascade.
func (s *Service) Delete(ctx context.Context, id int64) error {
	u, err := getUser(ctx, s.db, id)
	if err != nil {
		return err
	}
	if u.IsAdmin {
		if err := ensureAnotherAdmin(ctx, s.db, id); err != nil {
			return err
		}
	}
	_, err = s.db.ExecContext(ctx, `DELETE FROM users WHERE id = ?`, id)
	return err
}

// VerifyPassword checks a user's current password.
func (s *Service) CheckPassword(ctx context.Context, id int64, password string) (bool, error) {
	var hash sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT password_hash FROM users WHERE id = ?`, id).Scan(&hash); err != nil {
		return false, err
	}
	if !hash.Valid {
		return false, nil
	}
	return VerifyPassword(hash.String, password)
}

// SwitchCredentials reports what choosing a profile requires: its PIN if it has one, else
// its password if it has one, else nothing.
func SwitchCredentials(u User) string {
	switch {
	case u.HasPIN:
		return "pin"
	case u.HasPassword:
		return "password"
	}
	return "none"
}

// VerifySwitch checks the PIN (or password, for profiles without a PIN) and rate-limits
// attempts per device, since PINs are short.
func (s *Service) VerifySwitch(ctx context.Context, clientIP string, target User, pin, password string) error {
	key := fmt.Sprintf("profile:%d", target.ID)
	if wait := s.pins.blocked(clientIP, key); wait > 0 {
		return &RateLimitedError{RetryAfter: wait}
	}
	var pinHash, pwHash sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT pin_hash, password_hash FROM users WHERE id = ?`, target.ID).Scan(&pinHash, &pwHash); err != nil {
		return err
	}
	ok := false
	switch {
	case pinHash.Valid:
		ok, _ = VerifyPassword(pinHash.String, pin)
	case pwHash.Valid:
		ok, _ = VerifyPassword(pwHash.String, password)
	default:
		ok = true // no PIN or password set: open by choosing the profile
	}
	if !ok {
		s.pins.fail(clientIP, key)
		return ErrWrongPIN
	}
	s.pins.success(clientIP, key)
	return nil
}

type DeviceInfo struct {
	ID, UserID                                 int64
	UserName, Name, Platform, Product, Version string
	LastIP                                     string
	LastSeenAt, CreatedAt                      time.Time
}

// ListDevices returns devices, optionally limited to one user (userID > 0).
func (s *Service) ListDevices(ctx context.Context, userID int64) ([]DeviceInfo, error) {
	q := `SELECT d.id, d.user_id, u.display_name, d.name, d.platform, d.product, d.version, d.last_ip, d.last_seen_at, d.created_at
		FROM devices d JOIN users u ON u.id = d.user_id`
	var args []any
	if userID > 0 {
		q += ` WHERE d.user_id = ?`
		args = append(args, userID)
	}
	rows, err := s.db.QueryContext(ctx, q+` ORDER BY d.last_seen_at DESC`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []DeviceInfo
	for rows.Next() {
		var d DeviceInfo
		var seen, created string
		if err := rows.Scan(&d.ID, &d.UserID, &d.UserName, &d.Name, &d.Platform, &d.Product, &d.Version, &d.LastIP, &seen, &created); err != nil {
			return nil, err
		}
		d.LastSeenAt, _ = time.Parse(time.RFC3339Nano, seen)
		d.CreatedAt, _ = time.Parse(time.RFC3339Nano, created)
		out = append(out, d)
	}
	return out, rows.Err()
}

// DeviceOwner returns the user owning a device, or ErrUserNotFound.
func (s *Service) DeviceOwner(ctx context.Context, deviceID int64) (int64, error) {
	var uid int64
	err := s.db.QueryRowContext(ctx, `SELECT user_id FROM devices WHERE id = ?`, deviceID).Scan(&uid)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrUserNotFound
	}
	return uid, err
}

// PINSignIn signs a profile in with its PIN. Profiles without a PIN use their password if they
// have one, otherwise nothing. Five wrong PINs lock the profile (and the
// device's address) for 15 minutes.
func (s *Service) PINSignIn(ctx context.Context, clientIP string, userID int64, pin string) (User, error) {
	key := fmt.Sprintf("pin:%d", userID)
	if wait := s.pins.blocked(clientIP, key); wait > 0 {
		return User{}, &RateLimitedError{RetryAfter: wait}
	}
	var pinHash, pwHash sql.NullString
	err := s.db.QueryRowContext(ctx, `SELECT pin_hash, password_hash FROM users WHERE id = ?`, userID).Scan(&pinHash, &pwHash)
	if errors.Is(err, sql.ErrNoRows) {
		s.pins.fail(clientIP, key)
		return User{}, ErrWrongPIN
	}
	if err != nil {
		return User{}, err
	}
	switch {
	case pinHash.Valid:
		if ok, _ := VerifyPassword(pinHash.String, pin); !ok {
			s.pins.fail(clientIP, key)
			return User{}, ErrWrongPIN
		}
	case pwHash.Valid:
		return User{}, ErrPasswordRequired
	}
	s.pins.success(clientIP, key)
	return getUser(ctx, s.db, userID)
}

// Languages are the languages the apps come in (USER-24), by tag, with the ISO 639-2 code
// that a person's audio and subtitle languages default to when they choose one.
var Languages = map[string]string{
	"en": "eng", "de": "ger", "es": "spa", "fr": "fre", "pt-BR": "por", "it": "ita",
	"nl": "dut", "pl": "pol", "ja": "jpn", "ko": "kor", "ru": "rus", "uk": "ukr",
	"fil": "tgl",
}

// AudioLang is the language a person's audio tracks are picked in: the one they chose, else
// their app language's (USER-24).
func (p Preferences) AudioLang() string {
	if p.AudioLanguage != "" {
		return p.AudioLanguage
	}
	return Languages[p.Language]
}

// SubtitleLang is the language a person's subtitles are picked in: the one they chose, else
// their app language's (USER-24).
func (p Preferences) SubtitleLang() string {
	if p.SubtitleLanguage != "" {
		return p.SubtitleLanguage
	}
	return Languages[p.Language]
}

// FollowLanguage applies a change of app language to the audio and subtitle languages
// (USER-24): choosing a language makes it the audio and subtitle language too, except for
// those changed at the same time. prev is the preferences before the change.
func (p *Preferences) FollowLanguage(prev Preferences) {
	code, ok := Languages[p.Language]
	if !ok || p.Language == prev.Language {
		return
	}
	if p.AudioLanguage == prev.AudioLanguage {
		p.AudioLanguage = code
	}
	if p.SubtitleLanguage == prev.SubtitleLanguage {
		p.SubtitleLanguage = code
	}
}
