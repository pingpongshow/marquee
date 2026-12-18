package api

import (
	"context"
	"errors"
	"mime"

	"marquee/internal/i18n"
	"marquee/internal/transfer"
)

// ---------- export for moving to a new server, restored during setup (ADM-3) ----------

func (h *Handlers) GetExportOptions(ctx context.Context, _ GetExportOptionsRequestObject) (GetExportOptionsResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return GetExportOptions401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return GetExportOptions403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	parts := h.Transfer.Parts()
	out := ExportOptions{Parts: make([]ExportPart, len(parts))}
	for i, p := range parts {
		out.Parts[i] = ExportPart{Id: ExportPartId(p.ID), Size: p.Size, Required: p.Required}
	}
	return GetExportOptions200JSONResponse(out), nil
}

func (h *Handlers) CreateExport(ctx context.Context, req CreateExportRequestObject) (CreateExportResponseObject, error) {
	switch authed, admin := isAdmin(ctx); {
	case !authed:
		return CreateExport401JSONResponse{UnauthorizedJSONResponse(errUnauthorized)}, nil
	case !admin:
		return CreateExport403JSONResponse{ForbiddenJSONResponse(errForbidden)}, nil
	}
	parts := make([]string, 0, len(req.Body.Parts))
	for _, p := range req.Body.Parts {
		parts = append(parts, string(p))
	}
	token, expires := h.Transfer.NewLink(parts)
	return CreateExport200JSONResponse{DownloadUrl: "/api/v1/system/export/" + token, ExpiresAt: expires.UTC()}, nil
}

func (h *Handlers) DownloadExport(ctx context.Context, req DownloadExportRequestObject) (DownloadExportResponseObject, error) {
	parts, ok := h.Transfer.Link(req.Token)
	if !ok {
		return DownloadExport404JSONResponse{NotFoundJSONResponse(apiErr("not_found", i18n.K("this export link has expired: make a new one")))}, nil
	}
	body, name, err := h.Transfer.Export(ctx, parts)
	if err != nil {
		return nil, internal(ctx, "export", err)
	}
	disp := mime.FormatMediaType("attachment", map[string]string{"filename": name})
	return DownloadExport200ApplicationzipResponse{Body: body, Headers: DownloadExport200ResponseHeaders{ContentDisposition: &disp}}, nil
}

// setupOpen reports whether setup hasn't been done: restoring an export is only for a new
// server.
func (h *Handlers) setupOpen(ctx context.Context) (bool, error) {
	n, err := h.Auth.UserCount(ctx)
	return n == 0, err
}

var errSetupDone = apiErr("setup_complete", i18n.K("setup has already been completed"))

func toRestorePreview(p *transfer.Preview) RestorePreview {
	out := RestorePreview{File: p.File, Size: p.Size, ServerName: p.Manifest.ServerName, Version: p.Manifest.Version,
		CreatedAt: p.Manifest.CreatedAt, Users: p.Users, Parts: []ExportPartId{}, Libraries: []RestoreLibrary{}}
	for _, id := range p.Manifest.Parts {
		out.Parts = append(out.Parts, ExportPartId(id))
	}
	for _, l := range p.Libraries {
		rl := RestoreLibrary{Name: l.Name, Folders: []RestoreFolder{}}
		for _, f := range l.Folders {
			rl.Folders = append(rl.Folders, RestoreFolder{Path: f.Path, Found: f.Found})
		}
		out.Libraries = append(out.Libraries, rl)
	}
	return out
}

// restoreErr is a checked export's problem as a 400, or nil for other errors.
func restoreErr(err error) *Error {
	if errors.Is(err, transfer.ErrNotExport) {
		e := apiErr("not_export", err.Error())
		return &e
	}
	if errors.Is(err, transfer.ErrNewer) {
		e := apiErr("newer_version", err.Error())
		return &e
	}
	return nil
}

func (h *Handlers) GetRestorePreview(ctx context.Context, _ GetRestorePreviewRequestObject) (GetRestorePreviewResponseObject, error) {
	if open, err := h.setupOpen(ctx); err != nil {
		return nil, internal(ctx, "restorePreview", err)
	} else if !open {
		return GetRestorePreview409JSONResponse{ConflictJSONResponse(errSetupDone)}, nil
	}
	p, err := h.Transfer.Check(ctx)
	switch {
	case errors.Is(err, transfer.ErrNoneWaiting):
		return GetRestorePreview404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	case restoreErr(err) != nil:
		return GetRestorePreview400JSONResponse{BadRequestJSONResponse(*restoreErr(err))}, nil
	case err != nil:
		return nil, internal(ctx, "restorePreview", err)
	}
	return GetRestorePreview200JSONResponse(toRestorePreview(p)), nil
}

func (h *Handlers) UploadRestore(ctx context.Context, req UploadRestoreRequestObject) (UploadRestoreResponseObject, error) {
	if open, err := h.setupOpen(ctx); err != nil {
		return nil, internal(ctx, "uploadRestore", err)
	} else if !open {
		return UploadRestore409JSONResponse{ConflictJSONResponse(errSetupDone)}, nil
	}
	p, err := h.Transfer.Upload(ctx, req.Body)
	if e := restoreErr(err); e != nil {
		return UploadRestore400JSONResponse{BadRequestJSONResponse(*e)}, nil
	} else if err != nil {
		return nil, internal(ctx, "uploadRestore", err)
	}
	return UploadRestore200JSONResponse(toRestorePreview(p)), nil
}

func (h *Handlers) CancelRestore(ctx context.Context, _ CancelRestoreRequestObject) (CancelRestoreResponseObject, error) {
	if open, err := h.setupOpen(ctx); err != nil {
		return nil, internal(ctx, "cancelRestore", err)
	} else if !open {
		return CancelRestore409JSONResponse{ConflictJSONResponse(errSetupDone)}, nil
	}
	if err := h.Transfer.Cancel(); err != nil {
		return nil, internal(ctx, "cancelRestore", err)
	}
	return CancelRestore204Response{}, nil
}

func (h *Handlers) ApplyRestore(ctx context.Context, _ ApplyRestoreRequestObject) (ApplyRestoreResponseObject, error) {
	if open, err := h.setupOpen(ctx); err != nil {
		return nil, internal(ctx, "applyRestore", err)
	} else if !open {
		return ApplyRestore409JSONResponse{ConflictJSONResponse(errSetupDone)}, nil
	}
	err := h.Transfer.Apply(ctx)
	switch {
	case errors.Is(err, transfer.ErrNoneWaiting):
		return ApplyRestore404JSONResponse{NotFoundJSONResponse(apiErr("not_found", err.Error()))}, nil
	case restoreErr(err) != nil:
		return ApplyRestore400JSONResponse{BadRequestJSONResponse(*restoreErr(err))}, nil
	case err != nil:
		return nil, internal(ctx, "applyRestore", err)
	}
	h.restartSoon()
	return ApplyRestore202Response{}, nil
}
