import { useMutation, useQuery } from "@tanstack/react-query";
import { Lock } from "lucide-react";
import { useState, type FormEvent } from "react";
import { ApiError, api, deviceInfo, unwrap } from "@/api/client";
import type { Profile } from "@/api/types";
import { PinPad } from "@/components/PinPad";
import { Alert, Button, Field, Input, Spinner } from "@/components/ui";
import { useAuth } from "@/lib/auth";
import { Avatar } from "@/features/users/Avatar";
import { AuthLayout } from "./AuthLayout";
import { ForgotForm, type ResetKind } from "./ResetPages";
import { t } from "@/i18n";

function PasswordForm({ onBack, onForgot }: { onBack?: () => void; onForgot: () => void }) {
  const { signIn } = useAuth();
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [code, setCode] = useState<string | null>(null); // two-factor, once the server asks
  const login = useMutation({
    mutationFn: () =>
      unwrap(
        api.POST("/auth/login", {
          body: {
            username,
            password,
            totpCode: code ?? undefined,
            device: deviceInfo(),
          },
        }),
      ),
    onSuccess: (res) => signIn(res.token),
    onError: (e) => {
      if (e instanceof ApiError && e.code === "totp_required") setCode("");
    },
  });
  const needsCode = code !== null;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    login.mutate();
  };
  return (
    <form onSubmit={submit} className="space-y-4">
      {login.isError &&
        !(
          login.error instanceof ApiError &&
          login.error.code === "totp_required"
        ) && <Alert tone="error">{login.error.message}</Alert>}
      {needsCode && (
        <Field
          label={t("Authentication code")}
          help={t("From your authenticator app, or one of your recovery codes.")}
        >
          {(id) => (
            <Input
              id={id}
              inputMode="numeric"
              autoComplete="one-time-code"
              autoFocus
              required
              value={code ?? ""}
              onChange={(e) => setCode(e.target.value)}
            />
          )}
        </Field>
      )}
      <Field label={t("Username")}>
        {(id) => (
          <Input
            id={id}
            autoComplete="username"
            autoFocus
            required
            value={username}
            onChange={(e) => setUsername(e.target.value)}
          />
        )}
      </Field>
      <Field label={t("Password")}>
        {(id) => (
          <Input
            id={id}
            type="password"
            autoComplete="current-password"
            required
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
        )}
      </Field>
      <Button
        variant="primary"
        type="submit"
        className="w-full"
        loading={login.isPending}
      >
        {t("Sign in")}
      </Button>
      <button
        type="button"
        onClick={onForgot}
        className="w-full text-center text-sm text-muted hover:text-text"
      >
        {t("Forgot password?")}
      </button>
      {onBack && (
        <button
          type="button"
          onClick={onBack}
          className="w-full text-center text-sm text-muted hover:text-text"
        >
          {t("Back to profiles")}
        </button>
      )}
    </form>
  );
}

/** "Who's watching?": choose a profile, then its PIN (or password). */
function ProfilePicker({
  profiles,
  onUsePassword,
  onForgot,
}: {
  profiles: Profile[];
  onUsePassword: () => void;
  onForgot: (kind: ResetKind) => void;
}) {
  const { signIn } = useAuth();
  const [chosen, setChosen] = useState<Profile | null>(null);
  const [password, setPassword] = useState("");
  const [attempt, setAttempt] = useState(0);
  const [code, setCode] = useState<string | null>(null);
  const login = useMutation({
    mutationFn: (p: { userId: number; pin?: string; password?: string }) =>
      unwrap(
        api.POST("/auth/pin", {
          body: { ...p, totpCode: code ?? undefined, device: deviceInfo() },
        }),
      ),
    onSuccess: (res) => signIn(res.token),
    onError: (e) => {
      setAttempt((n) => n + 1);
      if (e instanceof ApiError && e.code === "totp_required") setCode("");
    },
  });
  const choose = (p: Profile) => {
    login.reset();
    if (p.requires === "none") login.mutate({ userId: p.id });
    else setChosen(p);
  };

  if (!chosen)
    return (
      <div className="space-y-6">
        {login.isError && <Alert tone="error">{login.error.message}</Alert>}
        <ul className="grid grid-cols-3 gap-4">
          {profiles.map((p) => (
            <li key={p.id}>
              <button
                onClick={() => choose(p)}
                disabled={login.isPending}
                className="group flex w-full flex-col items-center gap-2 rounded-lg p-2 hover:bg-surface-2"
              >
                <Avatar
                  name={p.displayName}
                  url={p.avatarUrl}
                  className="size-16 text-2xl group-hover:ring-2 group-hover:ring-accent"
                >
                  {p.requires !== "none" && (
                    <Lock
                      className="absolute -right-0.5 -bottom-0.5 size-5 rounded-full bg-surface p-1 text-muted"
                      aria-label={t("Locked")}
                    />
                  )}
                </Avatar>
                <span className="max-w-full truncate text-sm">
                  {p.displayName}
                </span>
              </button>
            </li>
          ))}
        </ul>
        <button
          onClick={onUsePassword}
          className="w-full text-center text-sm text-muted hover:text-text"
        >
          {t("Sign in with username and password")}
        </button>
      </div>
    );

  return (
    <div className="space-y-5">
      <div className="text-center">
        <Avatar
          name={chosen.displayName}
          url={chosen.avatarUrl}
          className="mx-auto mb-2 size-16 text-2xl"
        />
        <div className="font-medium">{chosen.displayName}</div>
      </div>
      {login.isError && chosen.requires !== "pin" && <Alert tone="error">{login.error.message}</Alert>}
      {chosen.requires === "pin" ? (
        <PinPad
          disabled={login.isPending}
          resetKey={attempt}
          error={login.isError ? login.error.message : null}
          onComplete={(pin) => login.mutate({ userId: chosen.id, pin })}
        />
      ) : (
        <form
          className="space-y-4"
          onSubmit={(e) => {
            e.preventDefault();
            login.mutate({ userId: chosen.id, password });
          }}
        >
          <Input
            type="password"
            aria-label={t("Password")}
            placeholder={t("Password")}
            autoFocus
            autoComplete="current-password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
          {code !== null && (
            <Input
              aria-label={t("Authentication code")}
              placeholder={t("Authentication code")}
              inputMode="numeric"
              autoComplete="one-time-code"
              autoFocus
              value={code}
              onChange={(e) => setCode(e.target.value)}
            />
          )}
          <Button
            variant="primary"
            type="submit"
            className="w-full"
            loading={login.isPending}
          >
            {t("Sign in")}
          </Button>
        </form>
      )}
      {login.isPending && <Spinner label={t("Signing in")} />}
      <button
        onClick={() => onForgot(chosen.requires === "pin" ? "pin" : "password")}
        className="w-full text-center text-sm text-muted hover:text-text"
      >
        {chosen.requires === "pin" ? t("Forgot PIN?") : t("Forgot password?")}
      </button>
      <button
        onClick={() => (setChosen(null), setPassword(""), setCode(null), login.reset())}
        className="w-full text-center text-sm text-muted hover:text-text"
      >
        {t("Choose a different profile")}
      </button>
    </div>
  );
}

export function LoginPage({
  serverName,
  pinSignIn,
}: {
  serverName: string;
  pinSignIn: boolean;
}) {
  const [usePassword, setUsePassword] = useState(false);
  const [forgot, setForgot] = useState<ResetKind | null>(null);
  const profiles = useQuery({
    queryKey: ["auth", "profiles"],
    queryFn: () => unwrap(api.GET("/auth/profiles")),
    enabled: pinSignIn,
  });
  const showPicker =
    pinSignIn && !usePassword && (profiles.data?.length ?? 0) > 0;
  if (forgot)
    return (
      <AuthLayout
        title={forgot === "pin" ? t("Forgot your PIN?") : t("Forgot your password?")}
        subtitle={serverName}
      >
        <ForgotForm kind={forgot} onBack={() => setForgot(null)} />
      </AuthLayout>
    );
  return (
    <AuthLayout
      title={showPicker ? t("Who's watching?") : t("Sign in to {name}", { name: serverName })}
      subtitle={showPicker ? serverName : undefined}
    >
      {pinSignIn && profiles.isPending ? (
        <Spinner />
      ) : showPicker ? (
        <ProfilePicker
          profiles={profiles.data!}
          onUsePassword={() => setUsePassword(true)}
          onForgot={setForgot}
        />
      ) : (
        <PasswordForm
          onForgot={() => setForgot("password")}
          onBack={
            pinSignIn && (profiles.data?.length ?? 0) > 0
              ? () => setUsePassword(false)
              : undefined
          }
        />
      )}
    </AuthLayout>
  );
}
