import { useMutation, useQuery } from "@tanstack/react-query";
import { useNavigate, useParams } from "@tanstack/react-router";
import { useState, type FormEvent } from "react";
import { ApiError, api, deviceInfo, unwrap } from "@/api/client";
import { Alert, Button, Field, Input, Spinner } from "@/components/ui";
import { useAuth } from "@/lib/auth";
import { AuthLayout } from "./AuthLayout";
import { locale, t } from "@/i18n";

/** Joining with a friend's invite link (USER-13): public, outside the sign-in gate. */
export function JoinPage() {
  const { token } = useParams({ from: "/join/$token" });
  const navigate = useNavigate();
  const { signIn } = useAuth();
  const invite = useQuery({
    queryKey: ["invitation", token],
    queryFn: () => unwrap(api.GET("/invitations/{token}", { params: { path: { token } } })),
    retry: false,
  });
  const [username, setUsername] = useState("");
  const [displayName, setDisplayName] = useState("");
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [touched, setTouched] = useState(false);
  const accept = useMutation({
    mutationFn: () =>
      unwrap(
        api.POST("/invitations/{token}/accept", {
          params: { path: { token } },
          body: { username: username.trim(), displayName: displayName.trim() || undefined, password, device: deviceInfo() },
        }),
      ),
    onSuccess: (res) => {
      signIn(res.token);
      navigate({ to: "/", replace: true });
    },
  });

  if (invite.isPending)
    return (
      <AuthLayout title={t("Join Marquee")}>
        <Spinner label={t("Checking your invite")} />
      </AuthLayout>
    );
  if (invite.isError) {
    const gone = invite.error instanceof ApiError && invite.error.status === 404;
    return (
      <AuthLayout title={t("This invite can't be used")}>
        <Alert tone="error">
          {gone
            ? t("This invite link isn't valid, or it has already been used or has expired. Ask whoever sent it for a new one.")
            : invite.error instanceof ApiError && invite.error.status === 429
              ? t("Too many attempts. Wait a minute and try again.")
              : t("Couldn't check this invite. {error}", { error: invite.error.message })}
        </Alert>
      </AuthLayout>
    );
  }

  const info = invite.data;
  const shortPassword = password.length > 0 && password.length < 8;
  const mismatch = confirm.length > 0 && confirm !== password;
  const valid = username.trim() && password.length >= 8 && confirm === password;
  const error =
    accept.error instanceof ApiError
      ? accept.error.status === 409
        ? t("That username is taken. Choose another.")
        : accept.error.status === 404
          ? t("This invite link has just been used or has expired.")
          : accept.error.message
      : accept.error?.message;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setTouched(true);
    if (valid) accept.mutate();
  };

  return (
    <AuthLayout
      title={
        info.invitedBy
          ? t("{name} invited you to {server}", { name: info.invitedBy, server: info.serverName })
          : t("You're invited to {server}", { server: info.serverName })
      }
      subtitle={
        <>
          {info.note && <span className="block">“{info.note}”</span>}
          {t("Choose a username and password to join. The invite expires {date}.", { date: new Date(info.expiresAt).toLocaleDateString(locale()) })}
        </>
      }
    >
      <form onSubmit={submit} className="space-y-4" noValidate>
        {error && <Alert tone="error">{error}</Alert>}
        <Field label={t("Username")} error={touched && !username.trim() ? t("Choose a username.") : undefined}>
          {(id) => <Input id={id} autoComplete="username" autoCapitalize="none" autoFocus required maxLength={64} value={username} onChange={(e) => setUsername(e.target.value)} />}
        </Field>
        <Field label={t("Display name")} help={t("Optional. How your name appears in Marquee.")}>
          {(id) => <Input id={id} autoComplete="name" maxLength={64} value={displayName} onChange={(e) => setDisplayName(e.target.value)} />}
        </Field>
        <Field label={t("Password")} error={shortPassword || (touched && password.length < 8) ? t("At least 8 characters.") : undefined}>
          {(id) => <Input id={id} type="password" autoComplete="new-password" required value={password} onChange={(e) => setPassword(e.target.value)} />}
        </Field>
        <Field label={t("Confirm password")} error={mismatch ? t("The passwords don't match.") : undefined}>
          {(id) => <Input id={id} type="password" autoComplete="new-password" required value={confirm} onChange={(e) => setConfirm(e.target.value)} />}
        </Field>
        <Button type="submit" variant="primary" className="w-full" loading={accept.isPending}>
          {t("Join {server}", { server: info.serverName })}
        </Button>
      </form>
    </AuthLayout>
  );
}
