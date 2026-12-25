package api

import (
	"context"
	"slices"
	"strconv"
	"strings"
	"time"

	"marquee/internal/auth"
	"marquee/internal/i18n"
	"marquee/internal/livetv"
	"marquee/internal/netclass"
	"marquee/internal/playback"
	"marquee/internal/vod"
)

// What's being watched outside the library's player (ADM-10, LIVE-1, LIVE-6), for the
// dashboard and the activity menu: Live TV, and films on demand whose HLS is passed through
// from the source. Films made into HLS here are playback sessions and listed with those.

// vodPausedFor is how long a passed-through film nobody fetches from is still listed, as
// paused: its session is kept for hours, long after a player that didn't say goodbye.
const vodPausedFor = 10 * time.Minute

// passedThrough lists the films on demand being watched straight from their source.
func passedThrough(v *vod.Service) []*vod.Stream {
	if v == nil || v.Streams == nil {
		return nil
	}
	var out []*vod.Stream
	for _, st := range v.Streams.List() {
		if st.PlaybackID == "" && st.ActiveWithin(vodPausedFor) {
			out = append(out, st)
		}
	}
	return out
}

// OtherStreams are the streams playing outside the library's player, for the dashboard's
// totals and bandwidth. A passed-through film's bitrate isn't known.
func OtherStreams(live *livetv.Service, films *vod.Service) []playback.OtherStream {
	var out []playback.OtherStream
	if live != nil && live.Sessions != nil {
		for _, ls := range live.Sessions.List() {
			if !ls.Ended() {
				out = append(out, playback.OtherStream{Remote: ls.Remote, Kbps: ls.BitrateKbps()})
			}
		}
	}
	for _, st := range passedThrough(films) {
		if st.ActiveWithin(playingWindow) {
			at, _ := st.Viewer()
			out = append(out, playback.OtherStream{Remote: at.Remote})
		}
	}
	return out
}

// liveSessions lists what sess may see: everyone's for administrators, else their own.
func (h *Handlers) liveSessions(ctx context.Context, sess auth.Session) []LiveSessionInfo {
	out := []LiveSessionInfo{}
	mine := func(uid int64) bool { return sess.User.IsAdmin || uid == sess.User.ID }
	names := map[int64]string{sess.User.ID: sess.User.DisplayName}
	name := func(uid int64) string {
		if _, ok := names[uid]; !ok {
			if u, err := h.Auth.GetUser(ctx, uid); err == nil {
				names[uid] = u.DisplayName
			} else {
				names[uid] = ""
			}
		}
		return names[uid]
	}
	where := func(info *LiveSessionInfo, uid, deviceID int64, remote bool, ip string) {
		info.NetworkClass = ptr(NetworkClass(netclass.Local))
		if remote {
			info.NetworkClass = ptr(NetworkClass(netclass.Remote))
		}
		info.ClientIp = nz(ip)
		if deviceID == 0 {
			return
		}
		devices, err := h.Auth.ListDevices(ctx, uid)
		if err != nil {
			return
		}
		for _, d := range devices {
			if d.ID == deviceID {
				info.DeviceName = nz(d.Name)
			}
		}
	}
	state := func(playing bool) LiveSessionInfoState {
		if playing {
			return LiveSessionInfoStatePlaying
		}
		return LiveSessionInfoStatePaused
	}

	if h.LiveTV != nil && h.LiveTV.Sessions != nil {
		for _, ls := range h.LiveTV.Sessions.List() {
			users, last := ls.Viewers()
			visible := slices.DeleteFunc(slices.Clone(users), func(u int64) bool { return !mine(u) })
			if len(visible) == 0 || ls.Ended() {
				continue
			}
			info := LiveSessionInfo{Id: ls.ID, Kind: LiveSessionInfoKindLive, Title: ls.ChannelName, Viewers: []string{},
				ChannelId: ptr(ls.ChannelID), Method: LiveSessionInfoMethod(ls.Method), BitrateKbps: nz(ls.BitrateKbps()),
				State: state(time.Since(last) <= playingWindow), StartedAt: ls.StartedAt}
			for _, u := range visible {
				info.Viewers = append(info.Viewers, name(u))
			}
			if ls.Method == "transcode" {
				info.Encoder = nz(ls.Encoder)
			}
			if ls.Shared {
				info.FromRecording = ptr(true)
			}
			// Where it's watched is known for whoever tuned it, not for those who joined.
			if slices.Contains(visible, ls.UserID) {
				where(&info, ls.UserID, ls.DeviceID, ls.Remote, ls.ClientIP)
			}
			if c, err := h.LiveTV.Channel(ctx, ls.ChannelID); err == nil {
				info.Title, info.ChannelNumber = c.Name, nz(c.Number)
				if c.HasLogo {
					info.LogoUrl = ptr(logoURL(c.ID))
				}
			}
			if p, err := h.LiveTV.OnNow(ctx, ls.ChannelID); err == nil {
				info.Programme = toAPIProg(p)
			}
			out = append(out, info)
		}
	}
	for _, st := range passedThrough(h.VOD) {
		if !mine(st.UserID) {
			continue
		}
		m, err := h.VOD.Movie(ctx, st.MovieID, st.UserID)
		if err != nil {
			continue
		}
		at, started := st.Viewer()
		info := LiveSessionInfo{Id: st.ID, Kind: LiveSessionInfoKindVod, Title: m.Title, Viewers: []string{name(st.UserID)}, MovieId: ptr(m.ID),
			Method: LiveSessionInfoMethodCopy, PositionMs: ptr(m.PositionMS), DurationMs: nz(m.RuntimeMS),
			State: state(st.ActiveWithin(playingWindow)), StartedAt: started}
		where(&info, st.UserID, at.DeviceID, at.Remote, at.ClientIP)
		out = append(out, info)
	}
	slices.SortStableFunc(out, func(a, b LiveSessionInfo) int { return b.StartedAt.Compare(a.StartedAt) })
	return out
}

func (h *Handlers) ListLiveSessions(ctx context.Context, _ ListLiveSessionsRequestObject) (ListLiveSessionsResponseObject, error) {
	sess, ok := session(ctx)
	if !ok {
		return ListLiveSessions401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	}
	return ListLiveSessions200JSONResponse(h.liveSessions(ctx, sess)), nil
}

// liveActivity is the activity menu's lines for the same streams. A channel's progress is how
// far its programme is (no total without a guide).
func (h *Handlers) liveActivity(ctx context.Context, sess auth.Session) []ActivityTask {
	var out []ActivityTask
	for _, s := range h.liveSessions(ctx, sess) {
		who := strings.Join(s.Viewers, ", ")
		title := i18n.T(ctx, "{name} is playing {title}", "name", who, "title", s.Title)
		if s.State == LiveSessionInfoStatePaused {
			title = i18n.T(ctx, "{name} is paused {title}", "name", who, "title", s.Title)
		}
		p := ScanProgress{Phase: Probing}
		detail := i18n.T(ctx, "Direct Stream")
		if s.Method == LiveSessionInfoMethodTranscode {
			detail = i18n.T(ctx, "Transcode")
		}
		if s.NetworkClass != nil {
			if *s.NetworkClass == NetworkClass(netclass.Remote) {
				detail += " · " + i18n.T(ctx, "Remote")
			} else {
				detail += " · " + i18n.T(ctx, "Local")
			}
		}
		if s.BitrateKbps != nil {
			detail += " · " + i18n.T(ctx, "{kbps} kbps", "kbps", strconv.Itoa(*s.BitrateKbps))
		}
		if s.Programme != nil {
			detail = s.Programme.Title + " · " + detail
			p.Total = int(s.Programme.End.Sub(s.Programme.Start).Seconds())
			p.Done = min(max(int(time.Since(s.Programme.Start).Seconds()), 0), p.Total)
		}
		if s.Kind == LiveSessionInfoKindVod && s.DurationMs != nil && s.PositionMs != nil {
			p.Total = int(*s.DurationMs / 1000)
			p.Done = min(int(*s.PositionMs/1000), p.Total)
		}
		p.Current = ptr(detail)
		out = append(out, ActivityTask{Id: string(s.Kind) + ":" + s.Id, Kind: ActivityTaskKindStream, State: ActivityTaskStateRunning, Title: title, Progress: &p})
	}
	return out
}
