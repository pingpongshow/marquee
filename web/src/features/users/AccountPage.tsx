import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { LastFmCard } from "./LastFm";
import { ListenBrainzCard } from "./ListenBrainz";
import { TwoFactorCard } from "./TwoFactor";
import { meQuery, systemInfoQuery, useUpdateMe } from "@/api/queries";
import type { UserPreferences } from "@/api/types";
import {
  Alert,
  Button,
  Card,
  Field,
  Input,
  Select,
  Spinner,
  Toggle,
} from "@/components/ui";
import { StatsView } from "../settings/StatsView";
import { AvatarPicker } from "./Avatar";
import { LinkDeviceCard } from "./LinkDevice";
import { SubtitleAppearanceCard } from "./SubtitleAppearance";
import { LocationCard } from "../music/InTown";
import { RecapCard } from "../music/RecapCard";
import {
  languageOptions,
  localQualityOptions,
  remoteQualityOptions,
} from "./constants";
import { deviceLanguage, LANGUAGES, languageName, t } from "@/i18n";

/** Per-user account and playback preferences (any user). */
export function AccountPage() {
  const me = useQuery(meQuery);
  const info = useQuery(systemInfoQuery);
  const update = useUpdateMe();
  const [name, setName] = useState<string | null>(null);
  const [email, setEmail] = useState<string | null>(null);
  const [cur, setCur] = useState("");
  const [next, setNext] = useState("");
  const [pin, setPin] = useState("");
  // Only the fields changed here; saved over the current preferences, so a subtitle style
  // saved meanwhile (Subtitle appearance) isn't reverted.
  const [prefs, setPrefs] = useState<Partial<UserPreferences> | null>(null);
  const [saved, setSaved] = useState<string | null>(null);
  if (!me.data) return <Spinner />;
  const u = me.data;
  const p: UserPreferences = { ...u.preferences, ...prefs };
  const done = (msg: string) => () => {
    setSaved(msg);
    setCur("");
    setNext("");
    setPin("");
  };

  return (
    <div className="mx-auto max-w-2xl space-y-6 p-6 lg:p-8">
      <h1 className="text-2xl font-bold">{t("Account")}</h1>
      {saved && <Alert tone="success">{saved}</Alert>}
      {update.isError && <Alert tone="error">{update.error.message}</Alert>}

      <Card title={t("Profile")}>
        <AvatarPicker user={u} />
        <Field label={t("Display name")}>
          {(id) => (
            <Input
              id={id}
              maxLength={64}
              value={name ?? u.displayName}
              onChange={(e) => setName(e.target.value)}
            />
          )}
        </Field>
        <div className="flex justify-end">
          <Button
            variant="primary"
            disabled={!name || name === u.displayName}
            loading={update.isPending}
            onClick={() =>
              update.mutate(
                { displayName: name ?? undefined },
                { onSuccess: done(t("Profile saved.")) },
              )
            }
          >
            {t("Save")}
          </Button>
        </div>
      </Card>

      <Card
        title={t("Email")}
        description={t("For a link to reset your password or PIN if you forget it. Administrators also get alerts here.")}
      >
        <Field label={t("Email address")}>
          {(id) =>
            u.isManaged && !u.isAdmin ? (
              <p id={id} className="text-sm text-muted">
                {u.email || t("None")} · {t("Ask an administrator to change it.")}
              </p>
            ) : (
              <Input
                id={id}
                type="email"
                autoComplete="email"
                maxLength={254}
                placeholder="you@example.com"
                value={email ?? u.email ?? ""}
                onChange={(e) => setEmail(e.target.value)}
              />
            )
          }
        </Field>
        {!(u.isManaged && !u.isAdmin) && (
          <div className="flex justify-end">
            <Button
              variant="primary"
              disabled={email === null || email.trim() === (u.email ?? "")}
              loading={update.isPending}
              onClick={() =>
                update.mutate(
                  { email: (email ?? "").trim() },
                  {
                    onSuccess: () => {
                      setEmail(null);
                      done(email?.trim() ? t("Email address saved.") : t("Email address removed."))();
                    },
                  },
                )
              }
            >
              {t("Save")}
            </Button>
          </div>
        )}
      </Card>

      <LinkDeviceCard />

      {!u.isManaged && (
        <Card
          title={t("Password")}
          description={
            u.hasPassword
              ? undefined
              : t("You don't have a password. Add one to sign in from outside the home network or on devices without PIN sign-in.")
          }
        >
          <div className="grid gap-5 sm:grid-cols-2">
            {u.hasPassword && (
              <Field label={t("Current password")}>
                {(id) => (
                  <Input
                    id={id}
                    type="password"
                    autoComplete="current-password"
                    value={cur}
                    onChange={(e) => setCur(e.target.value)}
                  />
                )}
              </Field>
            )}
            <Field label={t("New password")} help={t("At least 8 characters.")}>
              {(id) => (
                <Input
                  id={id}
                  type="password"
                  autoComplete="new-password"
                  value={next}
                  onChange={(e) => setNext(e.target.value)}
                />
              )}
            </Field>
          </div>
          <div className="flex justify-end">
            <Button
              variant="primary"
              disabled={(u.hasPassword && !cur) || next.length < 8}
              loading={update.isPending}
              onClick={() =>
                update.mutate(
                  { currentPassword: cur || undefined, newPassword: next },
                  { onSuccess: done(t("Password saved.")) },
                )
              }
            >
              {u.hasPassword ? t("Change password") : t("Set password")}
            </Button>
          </div>
        </Card>
      )}

      {u.hasPassword && <TwoFactorCard />}
      <LastFmCard />
      <ListenBrainzCard />
      <LocationCard />

      {!u.isManaged && (
        <Card
          title={t("Profile PIN")}
          description={t("Asked when someone switches to your profile on a shared device.")}
        >
          <Field label={u.hasPin ? t("New PIN") : t("PIN")} help={t("4 digits.")}>
            {(id) => (
              <Input
                id={id}
                inputMode="numeric"
                maxLength={4}
                value={pin}
                onChange={(e) => setPin(e.target.value.replace(/\D/g, ""))}
              />
            )}
          </Field>
          <div className="flex justify-end gap-2">
            {u.hasPin && (
              <Button
                variant="ghost"
                onClick={() =>
                  update.mutate(
                    { pin: "" },
                    { onSuccess: done(t("PIN removed.")) },
                  )
                }
              >
                {t("Remove PIN")}
              </Button>
            )}
            <Button
              variant="primary"
              disabled={pin.length !== 4}
              loading={update.isPending}
              onClick={() =>
                update.mutate({ pin }, { onSuccess: done(t("PIN saved.")) })
              }
            >
              {t("Save PIN")}
            </Button>
          </div>
        </Card>
      )}

      <Card
        title={t("Language")}
        description={t("The language of every Marquee app you sign in to. Choosing one also makes it your audio and subtitle language; you can change those below.")}
      >
        <Field label={t("Language")}>
          {(id) => (
            <Select
              id={id}
              value={u.preferences?.language ?? ""}
              disabled={update.isPending}
              onChange={(e) =>
                update.mutate(
                  { preferences: { ...u.preferences, language: e.target.value } },
                  { onError: (err) => setSaved(err.message) },
                )
              }
            >
              <option value="">
                {t("Device language ({language})", { language: LANGUAGES.find((l) => l.tag === deviceLanguage())?.name ?? "English" })}
              </option>
              {LANGUAGES.map((l) => (
                <option key={l.tag} value={l.tag}>
                  {l.name}
                </option>
              ))}
            </Select>
          )}
        </Field>
      </Card>

      <Card
        title={t("Playback")}
        description={t("Defaults for every app you sign in to.")}
      >
        <div className="grid gap-5 sm:grid-cols-2">
          <Field label={t("Preferred audio language")}>
            {(id) => (
              <Select
                id={id}
                value={p.audioLanguage ?? ""}
                onChange={(e) =>
                  setPrefs({ ...prefs, audioLanguage: e.target.value || undefined })
                }
              >
                {languageOptions.map((v) => (
                  <option key={v} value={v}>
                    {v ? languageName(v) : t("Default")}
                  </option>
                ))}
              </Select>
            )}
          </Field>
          <Field label={t("Preferred subtitle language")}>
            {(id) => (
              <Select
                id={id}
                value={p.subtitleLanguage ?? ""}
                onChange={(e) =>
                  setPrefs({
                    ...prefs,
                    subtitleLanguage: e.target.value || undefined,
                  })
                }
              >
                {languageOptions.map((v) => (
                  <option key={v} value={v}>
                    {v ? languageName(v) : t("Default")}
                  </option>
                ))}
              </Select>
            )}
          </Field>
          <Field label={t("Subtitles")}>
            {(id) => (
              <Select
                id={id}
                value={p.subtitleMode ?? "foreign"}
                onChange={(e) =>
                  setPrefs({
                    ...prefs,
                    subtitleMode: e.target
                      .value as UserPreferences["subtitleMode"],
                  })
                }
              >
                <option value="off">{t("Off")}</option>
                <option value="forced">{t("Forced only")}</option>
                <option value="foreign">
                  {t("When audio is in another language")}
                </option>
                <option value="always">{t("Always")}</option>
              </Select>
            )}
          </Field>
          <div />
          <Field label={t("Quality at home")}>
            {(id) => (
              <Select
                id={id}
                value={p.localQualityKbps ?? 0}
                onChange={(e) =>
                  setPrefs({ ...prefs, localQualityKbps: Number(e.target.value) })
                }
              >
                {localQualityOptions.map((o) => (
                  <option key={o.value} value={o.value}>
                    {t(o.label)}
                  </option>
                ))}
              </Select>
            )}
          </Field>
          <Field
            label={t("Quality away from home")}
            help={t("Automatic adapts to your connection.")}
          >
            {(id) => (
              <Select
                id={id}
                value={p.remoteQualityKbps ?? 0}
                onChange={(e) =>
                  setPrefs({ ...prefs, remoteQualityKbps: Number(e.target.value) })
                }
              >
                {remoteQualityOptions.map((o) => (
                  <option key={o.value} value={o.value}>
                    {o.value === 0 ? t("Automatic") : o.label}
                  </option>
                ))}
              </Select>
            )}
          </Field>
        </div>
        <Toggle
          label={t("Play trailers before movies")}
          help={t("When the server has cinema trailers on, and a movie starts from the beginning.")}
          checked={p.cinemaTrailers !== false}
          onChange={(v) => setPrefs({ ...prefs, cinemaTrailers: v })}
        />
        <Toggle
          label={t("Night mode by default")}
          help={t("Quieter loud scenes, clearer dialogue. Switch it per video in the player's Audio and subtitles menu.")}
          checked={!!p.nightMode}
          onChange={(v) => setPrefs({ ...prefs, nightMode: v })}
        />
        {info.data?.ratingPrompt && (
          <Toggle
            label={t("Ask me to rate after watching")}
            help={t("Stars to tap when a movie or episode ends.")}
            checked={p.ratingPrompt !== false}
            onChange={(v) => setPrefs({ ...prefs, ratingPrompt: v })}
          />
        )}
        <div className="flex justify-end">
          <Button
            variant="primary"
            disabled={!prefs}
            loading={update.isPending}
            onClick={() =>
              prefs &&
              update.mutate(
                { preferences: { ...u.preferences, ...prefs } },
                {
                  onSuccess: () => (
                    setPrefs(null),
                    setSaved(t("Playback preferences saved."))
                  ),
                },
              )
            }
          >
            {t("Save preferences")}
          </Button>
        </div>
      </Card>
      <SubtitleAppearanceCard />
      <Card
        title={t("Your stats")}
        description={t("What you've watched and listened to.")}
      >
        <RecapCard />
        <StatsView admin={false} />
      </Card>
    </div>
  );
}
