package notify

import (
	"context"
	"fmt"
	"html"
	"strings"

	"marquee/internal/i18n"
)

// htmlMail is a plain, inline-styled HTML body: a title, paragraphs, an optional button and
// a small footer. Everything is escaped.
func htmlMail(title string, paras []string, linkText, linkURL, footer string) string {
	var b strings.Builder
	b.WriteString(`<!doctype html><html><body style="margin:0;padding:24px;background:#f4f4f5;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#18181b">`)
	b.WriteString(`<div style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;padding:28px">`)
	fmt.Fprintf(&b, `<h1 style="font-size:20px;margin:0 0 16px">%s</h1>`, html.EscapeString(title))
	for _, p := range paras {
		if strings.TrimSpace(p) == "" {
			continue
		}
		fmt.Fprintf(&b, `<p style="font-size:15px;line-height:1.5;margin:0 0 14px;white-space:pre-wrap">%s</p>`, html.EscapeString(p))
	}
	if linkURL != "" {
		fmt.Fprintf(&b, `<p style="margin:22px 0"><a href="%s" style="display:inline-block;background:#e11d48;color:#ffffff;text-decoration:none;padding:10px 18px;border-radius:8px;font-weight:600">%s</a></p>`,
			html.EscapeString(linkURL), html.EscapeString(linkText))
		fmt.Fprintf(&b, `<p style="font-size:13px;color:#52525b;word-break:break-all;margin:0 0 14px">%s</p>`, html.EscapeString(linkURL))
	}
	if footer != "" {
		fmt.Fprintf(&b, `<p style="font-size:12px;color:#71717a;margin:24px 0 0">%s</p>`, html.EscapeString(footer))
	}
	b.WriteString(`</div></body></html>`)
	return b.String()
}

// ResetLinkMail is the mail with a password or PIN reset link, in the recipient's language
// (ctx: i18n.For their language).
func ResetLinkMail(ctx context.Context, to, server, name, kind, link string, minutes int) Message {
	intro := i18n.T(ctx, "Hi {name},", "name", name)
	var subject, title, button, body, ignore string
	if kind == "pin" {
		subject = i18n.T(ctx, "Reset your {server} PIN", "server", server)
		title, button = i18n.T(ctx, "Reset your PIN"), i18n.T(ctx, "Choose a new PIN")
		body = i18n.TN(ctx, "Someone (hopefully you) asked to reset the PIN for your {server} account. The link below works once, for {count} minute.",
			"Someone (hopefully you) asked to reset the PIN for your {server} account. The link below works once, for {count} minutes.", minutes, "server", server)
		ignore = i18n.T(ctx, "If you didn't ask, ignore this mail: your PIN stays as it is.")
	} else {
		subject = i18n.T(ctx, "Reset your {server} password", "server", server)
		title, button = i18n.T(ctx, "Reset your password"), i18n.T(ctx, "Choose a new password")
		body = i18n.TN(ctx, "Someone (hopefully you) asked to reset the password for your {server} account. The link below works once, for {count} minute.",
			"Someone (hopefully you) asked to reset the password for your {server} account. The link below works once, for {count} minutes.", minutes, "server", server)
		ignore = i18n.T(ctx, "If you didn't ask, ignore this mail: your password stays as it is.")
	}
	text := strings.Join([]string{intro, body, link, ignore}, "\n\n")
	return Message{To: []string{to}, Subject: subject, Text: text,
		HTML: htmlMail(title, []string{intro, body}, button, link, ignore)}
}

// ResetDoneMail tells someone, in their language, that their password or PIN was changed
// with a reset link.
func ResetDoneMail(ctx context.Context, to, server, name, kind string) Message {
	intro := i18n.T(ctx, "Hi {name},", "name", name)
	var subject, title, body string
	if kind == "pin" {
		subject = i18n.T(ctx, "Your {server} PIN was changed", "server", server)
		title = i18n.T(ctx, "Your PIN was changed")
		body = i18n.T(ctx, "The PIN for your {server} account was just changed with a reset link, and every device was signed out.", "server", server)
	} else {
		subject = i18n.T(ctx, "Your {server} password was changed", "server", server)
		title = i18n.T(ctx, "Your password was changed")
		body = i18n.T(ctx, "The password for your {server} account was just changed with a reset link, and every device was signed out.", "server", server)
	}
	warn := i18n.T(ctx, "If this wasn't you, tell the server's administrator straight away.")
	text := strings.Join([]string{intro, body, warn}, "\n\n")
	return Message{To: []string{to}, Subject: subject, Text: text,
		HTML: htmlMail(title, []string{intro, body, warn}, "", "", "")}
}

// TestMail checks the mail settings, in the language of ctx.
func TestMail(ctx context.Context, to, server string) Message {
	body := i18n.T(ctx, "Email from {server} works. Password reset links and alerts will arrive like this.", "server", server)
	return Message{To: []string{to}, Subject: i18n.T(ctx, "{server}: test email", "server", server), Text: body,
		HTML: htmlMail(i18n.T(ctx, "Test email"), []string{body}, "", "", "")}
}
