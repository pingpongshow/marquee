import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "@tanstack/react-router";
import { useState, type FormEvent } from "react";
import { api, deviceInfo, unwrap } from "@/api/client";
import { systemInfoQuery } from "@/api/queries";
import { Alert, Button, Field, Input } from "@/components/ui";
import { useAuth } from "@/lib/auth";
import { AuthLayout } from "./AuthLayout";
import { RestoreExport } from "./RestoreExport";
import { t } from "@/i18n";

/** First-run setup (ADM-1): name the server and create the admin account. */
export function SetupPage() {
  const { signIn } = useAuth();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const [serverName, setServerName] = useState("Marquee");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [restoring, setRestoring] = useState(false);
  const mismatch = confirm.length > 0 && confirm !== password;

  const setup = useMutation({
    mutationFn: () =>
      unwrap(
        api.POST("/setup", {
          body: { serverName, username, password, device: deviceInfo() },
        }),
      ),
    onSuccess: async (res) => {
      signIn(res.token);
      await qc.invalidateQueries({ queryKey: systemInfoQuery.queryKey });
      navigate({ to: "/settings/$section", params: { section: "libraries" } });
    },
  });

  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!mismatch) setup.mutate();
  };

  if (restoring)
    return (
      <AuthLayout title={t("Restore from an export")} subtitle={t("Carry on with another Marquee server's libraries, users, watch history and settings.")}>
        <RestoreExport onBack={() => setRestoring(false)} />
      </AuthLayout>
    );

  return (
    <AuthLayout
      title={t("Welcome to Marquee")}
      subtitle={t("Let’s set up your server. You’ll add libraries next.")}
    >
      <form onSubmit={submit} className="space-y-4">
        {setup.isError && <Alert tone="error">{setup.error.message}</Alert>}
        <Field label={t("Server name")} help={t("Shown to every app that connects.")}>
          {(id) => (
            <Input
              id={id}
              required
              maxLength={64}
              value={serverName}
              onChange={(e) => setServerName(e.target.value)}
            />
          )}
        </Field>
        <Field label={t("Admin username")}>
          {(id) => (
            <Input
              id={id}
              autoComplete="username"
              required
              maxLength={64}
              value={username}
              onChange={(e) => setUsername(e.target.value)}
            />
          )}
        </Field>
        <Field label={t("Password")} help={t("At least 8 characters.")}>
          {(id) => (
            <Input
              id={id}
              type="password"
              autoComplete="new-password"
              required
              minLength={8}
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
          )}
        </Field>
        <Field
          label={t("Confirm password")}
          error={mismatch ? t("Passwords don’t match") : undefined}
        >
          {(id) => (
            <Input
              id={id}
              type="password"
              autoComplete="new-password"
              required
              value={confirm}
              onChange={(e) => setConfirm(e.target.value)}
            />
          )}
        </Field>
        <Button
          variant="primary"
          type="submit"
          className="w-full"
          loading={setup.isPending}
          disabled={mismatch}
        >
          {t("Create server")}
        </Button>
        <button type="button" className="w-full text-center text-sm text-muted hover:text-text" onClick={() => setRestoring(true)}>
          {t("Moving from another Marquee server? Restore an export")}
        </button>
      </form>
    </AuthLayout>
  );
}
