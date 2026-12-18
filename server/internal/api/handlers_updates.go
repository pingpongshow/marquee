package api

import (
	"context"

	"marquee/internal/updates"
)

// ---------- update check (ADM-5) ----------

func (h *Handlers) GetUpdateStatus(ctx context.Context, _ GetUpdateStatusRequestObject) (GetUpdateStatusResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return GetUpdateStatus401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return GetUpdateStatus403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	return GetUpdateStatus200JSONResponse(h.updateStatus(h.updateChecker().Status())), nil
}

func (h *Handlers) CheckForUpdate(ctx context.Context, _ CheckForUpdateRequestObject) (CheckForUpdateResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return CheckForUpdate401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return CheckForUpdate403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	// A failed check is reported in the status, not as an error.
	s, _ := h.updateChecker().Check(ctx)
	return CheckForUpdate200JSONResponse(h.updateStatus(s)), nil
}

// updateChecker is the server's checker, or one that only knows the running version.
func (h *Handlers) updateChecker() *updates.Checker {
	if h.Updates != nil {
		return h.Updates
	}
	return &updates.Checker{DB: h.DB, Settings: h.Settings, Current: h.Version}
}

func (h *Handlers) updateStatus(s updates.Status) UpdateStatus {
	out := UpdateStatus{CurrentVersion: s.Current, UpdateAvailable: s.Available, CheckEnabled: h.Settings.Get().General.CheckForUpdates}
	if s.Latest != "" {
		out.LatestVersion, out.ReleaseUrl = ptr(s.Latest), ptr(s.URL)
	}
	if !s.CheckedAt.IsZero() {
		out.CheckedAt = ptr(s.CheckedAt.UTC())
	}
	if s.Err != "" {
		out.Error = ptr(s.Err)
	}
	return out
}
