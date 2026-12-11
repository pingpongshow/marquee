import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  KeyRound,
  Pencil,
  Plus,
  Shield,
  Trash2,
  UserPlus,
  UserRound,
  Users,
} from "lucide-react";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { allRecordingUsageQuery, formatSize, liveStatusQuery, usageLabel } from "../livetv/api";
import { vodStatusQuery } from "../livetv/vodApi";
import { vodFollowsQuery } from "../livetv/vodApi";
import { requestsStatusQuery } from "../requests/api";
import {
  librariesQuery,
  meQuery,
  settingsQuery,
  useCreateUser,
  useDeleteUser,
  usersQuery,
  useUpdateUser,
} from "@/api/queries";
import type { User, UserRestrictions } from "@/api/types";
import {
  Alert,
  Badge,
  Button,
  Card,
  Dialog,
  Field,
  Input,
  Select,
  Spinner,
  Toggle,
} from "@/components/ui";
import { SaveBar } from "../settings/SaveBar";
import { useSectionDraft } from "../settings/useSectionDraft";
import { Avatar, AvatarPicker } from "./Avatar";
import { ratingOptions, remoteQualityOptions } from "./constants";
import { InviteDialog, InviteList } from "./Invites";
import { TimeLimitsEditor } from "./TimeLimitsEditor";
import { describeTimeLimits } from "./timeLimits";
import { locale, t, tr } from "@/i18n";

function describe(r: UserRestrictions, libraryNames: Map<number, string>) {
  const parts: string[] = [];
  if (r.isKid) parts.push(t("Kid"));
  if (r.openSignIn) parts.push(t("No PIN at home"));
  if (r.libraryIds)
    parts.push(
      r.libraryIds.length
        ? r.libraryIds.map((id) => libraryNames.get(id) ?? "?").join(", ")
        : t("No libraries"),
    );
  if (r.maxContentRating) parts.push(t("Up to {rating}", { rating: r.maxContentRating }));
  if (r.allowRemote === false) parts.push(t("Home network only"));
  if (r.remoteQualityKbps)
    parts.push(t("Remote ≤ {mbps} Mbps", { mbps: Math.round(r.remoteQualityKbps / 1000) }));
  if (r.liveTv === false) parts.push(t("No Live TV"));
  if ((r.canRecordDVR ?? r.canRecord) === false) parts.push(t("No recording"));
  if (r.canRequest && r.autoApproveRequests) parts.push(t("Requests approved automatically"));
  if (r.canDownloadVod) parts.push(t("VOD downloads"));
  if (r.canUseDJ && !r.isKid) parts.push(t("DJ app"));
  if (r.canViewDVR === false) parts.push(t("Can't watch recordings"));
  const limits = describeTimeLimits(r);
  if (limits) parts.push(limits);
  return parts.join(" · ");
}

/** May this person request titles (Seerr), and as which Seerr user. */
function RequestPermission({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const status = useQuery(requestsStatusQuery);
  const seerrUsers = useQuery({
    queryKey: ["requests", "seerr-users"],
    queryFn: () => unwrap(api.GET("/requests/seerr/users")),
    enabled: !!status.data?.enabled && !!value.canRequest,
  });
  if (!status.data?.enabled) return null;
  return (
    <div className="space-y-3">
      <Toggle
        label={t("Can request movies and shows")}
        help={
          value.autoApproveRequests
            ? t("Through Seerr.")
            : t("Through Seerr. Every request needs an admin's approval unless approved automatically (below).")
        }
        checked={!!value.canRequest}
        onChange={(v) => onChange({ ...value, canRequest: v })}
      />
      {value.canRequest && (
        <Toggle
          label={t("Approve their requests automatically")}
          help={t("Their requests go straight to Seerr, without waiting for an admin.")}
          checked={!!value.autoApproveRequests}
          onChange={(v) => onChange({ ...value, autoApproveRequests: v })}
        />
      )}
      {value.canRequest && (
        <Field
          label={t("Request as Seerr user")}
          help={t("Requests appear in Seerr under this user.")}
        >
          {(id) => (
            <Select
              id={id}
              value={value.seerrUserId ?? ""}
              onChange={(e) =>
                onChange({
                  ...value,
                  seerrUserId: e.target.value ? Number(e.target.value) : null,
                })
              }
            >
              <option value="">{t("Seerr's admin (the API key)")}</option>
              {seerrUsers.data?.map((u) => (
                <option key={u.id} value={u.id}>
                  {u.displayName}
                </option>
              ))}
            </Select>
          )}
        </Field>
      )}
    </div>
  );
}

/** May this person queue films and episodes on demand in the VOD download tool. */
function VodDownloadPermission({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const status = useQuery(vodStatusQuery);
  if (!status.data?.enabled) return null;
  return (
    <Toggle
      label={t("Can download from VOD")}
      help={
        value.liveTv === false
          ? t("Needs Live TV, which on demand is part of.")
          : t("Can queue films and episodes on demand into the library's download folders, from the VOD pages and Discover. Managing the download queue and replacing the library's copies stay with admins.")
      }
      checked={!!value.canDownloadVod}
      onChange={(v) => onChange({ ...value, canDownloadVod: v })}
    />
  );
}

/** May this person use DJm Studio, the Mac DJ app (DJ-1), once an admin has turned it on. Kids can't. */
function DjPermission({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const settings = useQuery(settingsQuery);
  if (!settings.data?.dj?.enabled || value.isKid) return null;
  return (
    <Toggle
      label={t("Can use the DJ app")}
      help={t("Can mix this server's music in the DJm Studio app for Mac, with their own cues and loops.")}
      checked={!!value.canUseDJ}
      onChange={(v) => onChange({ ...value, canUseDJ: v })}
    />
  );
}

/** May this person watch Live TV (LIVE-4): every channel group, or none. */
function LiveTvPermission({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const status = useQuery(liveStatusQuery);
  if (!status.data?.enabled) return null;
  return (
    <Toggle
      label={t("Can watch Live TV")}
      checked={value.liveTv !== false}
      onChange={(v) => {
        const next = { ...value, liveTv: v };
        delete next.liveTvGroups; // no longer used
        onChange(next);
      }}
    />
  );
}

/** DVR (LIVE-5): may this person record, may they see the household's recordings, and
 * their recording quota (the server default, unlimited, or their own). */
function DvrPermissions({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const status = useQuery(liveStatusQuery);
  if (!status.data?.dvrAvailable) return null;
  const record = value.canRecordDVR ?? value.canRecord ?? true;
  return (
    <div className="space-y-3">
      <Toggle
        label={t("Can record Live TV")}
        help={t("Schedule recordings and series. When off, their series are paused (kept) and nothing new is recorded for them.")}
        checked={record}
        onChange={(v) => onChange({ ...value, canRecordDVR: v, canRecord: v })}
      />
      <Toggle
        label={t("Can watch recordings")}
        help={t("See and play the household's recordings (within their rating limit): under Live TV → Recordings.")}
        checked={value.canViewDVR !== false}
        onChange={(v) => onChange({ ...value, canViewDVR: v })}
      />
      <DvrQuotaField value={value} onChange={onChange} />
    </div>
  );
}

/** A person's recording quota: the server default (none for admins), no limit, or their
 * own. Admins can set it for anyone, admins and themselves included (LIVE-5). */
function DvrQuotaField({
  value,
  onChange,
  admin,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
  admin?: boolean;
}) {
  const settings = useQuery({ ...settingsQuery, retry: false });
  const quota = value.dvrQuotaGb;
  const mode = quota == null ? "default" : quota === 0 ? "unlimited" : "own";
  const def = settings.data?.integrations?.dvrDefaultQuotaGb ?? 0;
  // The number is typed freely and applied as it's typed when valid; clearing the box
  // doesn't snap it back to 1 (it used to, so typing a new amount made "150" of "50").
  const [text, setText] = useState<string | null>(null);
  return (
      <Field
        label={t("Recording quota")}
        help={t("Space their recordings may take, with the episodes saved for series they follow on demand. Recordings in progress always finish.")}
      >
        {(id) => (
          <div className="flex flex-wrap items-center gap-2">
            <Select
              id={id}
              className="w-auto"
              value={mode}
              onChange={(e) => {
                const m = e.target.value;
                const next = { ...value };
                if (m === "default") delete next.dvrQuotaGb;
                else next.dvrQuotaGb = m === "unlimited" ? 0 : quota || def || 50;
                onChange(next);
              }}
            >
              <option value="default">
                {admin
                  ? t("Use the default (no limit for admins)")
                  : def
                    ? t("Use the default ({size} GB)", { size: def })
                    : t("Use the default (no limit)")}
              </option>
              <option value="unlimited">{t("No limit")}</option>
              <option value="own">{t("A set amount")}</option>
            </Select>
            {mode === "own" && (
              <>
                <Input
                  type="number"
                  min={1}
                  inputMode="numeric"
                  aria-label={t("Quota in GB")}
                  className="w-28"
                  value={text ?? String(quota ?? "")}
                  onChange={(e) => {
                    setText(e.target.value);
                    const n = Math.floor(Number(e.target.value));
                    if (n >= 1) onChange({ ...value, dvrQuotaGb: n });
                  }}
                  onBlur={() => setText(null)}
                />
                <span className="text-sm text-muted">GB</span>
              </>
            )}
          </div>
        )}
      </Field>
  );
}

/**
 * Signing in from the profile picker without a PIN or password (USER-22): an admin's choice for
 * any profile, their own included. Only at home: away from home the profile asks for its PIN or
 * password as before, and the username and password form still needs the password.
 */
function OpenSignInToggle({
  value,
  onChange,
  admin,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
  admin: boolean;
}) {
  return (
    <div className="space-y-3">
      <Toggle
        label={t("Sign in without a PIN or password")}
        help={t("At home, choosing this profile on “Who's watching?” or Switch profile opens it straight away. Away from home it still asks for its PIN or password.")}
        checked={!!value.openSignIn}
        onChange={(v) => onChange({ ...value, openSignIn: v })}
      />
      {value.openSignIn && admin && (
        <Alert tone="info">
          {t("Anyone on your home network can open this administrator profile, and change settings and users, without a PIN or password.")}
        </Alert>
      )}
    </div>
  );
}

/** Restrictions editor shared by the add and edit dialogs. */
function RestrictionsEditor({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const libraries = useQuery(librariesQuery);
  const all = value.libraryIds == null;
  const selected = new Set(value.libraryIds ?? []);
  return (
    <div className="space-y-5">
      <div>
        <Toggle
          label={t("Access to all libraries")}
          help={t("Includes libraries added later.")}
          checked={all}
          onChange={(v) =>
            onChange({
              ...value,
              libraryIds: v
                ? undefined
                : (libraries.data?.map((l) => l.id) ?? []),
            })
          }
        />
        {!all && (
          <div className="mt-3 grid gap-2 sm:grid-cols-2">
            {libraries.data?.map((l) => (
              <label
                key={l.id}
                className="flex items-center gap-2 rounded-md bg-surface-2 px-3 py-2 text-sm"
              >
                <input
                  type="checkbox"
                  className="size-4 accent-[var(--color-accent)]"
                  checked={selected.has(l.id)}
                  onChange={(e) => {
                    const next = new Set(selected);
                    if (e.target.checked) next.add(l.id);
                    else next.delete(l.id);
                    onChange({ ...value, libraryIds: [...next] });
                  }}
                />
                {l.name}
              </label>
            ))}
          </div>
        )}
      </div>
      <Toggle
        label={t("Kid's profile")}
        help={t("For a child. Kids don't get In Town.")}
        checked={!!value.isKid}
        onChange={(v) => onChange({ ...value, isKid: v })}
      />
      {value.isKid && !value.maxContentRating && (
        <Alert tone="info">
          <div className="flex flex-wrap items-center justify-between gap-3">
            <span>{t("This profile can watch anything until it has a maximum content rating.")}</span>
            <Button size="sm" onClick={() => onChange({ ...value, maxContentRating: "PG" })}>
              {t("Use PG / TV-PG")}
            </Button>
          </div>
        </Alert>
      )}
      <Field
        label={t("Maximum content rating")}
        help={t("Movies and shows rated higher, and unrated ones, are hidden. Music isn't affected.")}
      >
        {(id) => (
          <Select
            id={id}
            value={value.maxContentRating ?? ""}
            onChange={(e) =>
              onChange({
                ...value,
                maxContentRating: (e.target.value ||
                  undefined) as UserRestrictions["maxContentRating"],
              })
            }
          >
            {ratingOptions.map((o) => (
              <option key={o.value} value={o.value}>
                {t(o.label)}
              </option>
            ))}
          </Select>
        )}
      </Field>
      <RequestPermission value={value} onChange={onChange} />
      <LiveTvPermission value={value} onChange={onChange} />
      <VodDownloadPermission value={value} onChange={onChange} />
      <DjPermission value={value} onChange={onChange} />
      <DvrPermissions value={value} onChange={onChange} />
      <Toggle
        label={t("Allow streaming away from home")}
        help={t("Over Tailscale. Turn off to limit this person to the home network.")}
        checked={value.allowRemote !== false}
        onChange={(v) => onChange({ ...value, allowRemote: v })}
      />
      <Field label={t("Remote quality limit")}>
        {(id) => (
          <Select
            id={id}
            value={value.remoteQualityKbps ?? 0}
            onChange={(e) =>
              onChange({ ...value, remoteQualityKbps: Number(e.target.value) })
            }
          >
            {remoteQualityOptions.map((o) => (
              <option key={o.value} value={o.value}>
                {t(o.label)}
              </option>
            ))}
          </Select>
        )}
      </Field>
      <TimeLimitsEditor value={value} onChange={onChange} />
    </div>
  );
}

function AddUserDialog({ onClose }: { onClose: () => void }) {
  const create = useCreateUser();
  const [managed, setManaged] = useState(false);
  const [username, setUsername] = useState("");
  const [displayName, setDisplayName] = useState("");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [pin, setPin] = useState("");
  const [isAdmin, setIsAdmin] = useState(false);
  const [restrictions, setRestrictions] = useState<UserRestrictions>({});
  // Only administrators need a password; anyone else may have a password, a PIN, both or neither.
  const valid =
    username.trim() &&
    // A managed profile has no password: one typed before switching to it is ignored.
    (managed || !password || password.length >= 8) &&
    (!isAdmin || managed || password.length >= 8) &&
    (!pin || /^\d{4}$/.test(pin));

  return (
    <Dialog
      open
      wide
      onClose={onClose}
      title={t("Add user")}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button
            variant="primary"
            disabled={!valid}
            loading={create.isPending}
            onClick={() =>
              create.mutate(
                {
                  username: username.trim(),
                  displayName: displayName.trim() || undefined,
                  email: email.trim() || undefined,
                  password: managed ? undefined : password,
                  pin: pin || undefined,
                  isManaged: managed,
                  isAdmin: !managed && isAdmin,
                  restrictions: !managed && isAdmin ? { ...restrictions, isKid: false } : restrictions,
                },
                { onSuccess: onClose },
              )
            }
          >
            {t("Add user")}
          </Button>
        </>
      }
    >
      <div className="space-y-5">
        {create.isError && <Alert tone="error">{create.error.message}</Alert>}
        <div className="grid gap-2 sm:grid-cols-2">
          {[
            {
              m: false,
              icon: UserRound,
              title: t("Person"),
              help: t("Signs in by choosing their profile, with an optional PIN or password."),
            },
            {
              m: true,
              icon: Users,
              title: t("Managed profile"),
              help: t("For children or shared TVs. Opened by switching profile, optionally with a PIN."),
            },
          ].map((o) => (
            <button
              key={o.title}
              type="button"
              aria-pressed={managed === o.m}
              onClick={() => setManaged(o.m)}
              className={
                managed === o.m
                  ? "flex gap-3 rounded-lg border border-accent bg-accent/10 p-3 text-left"
                  : "flex gap-3 rounded-lg border border-border p-3 text-left hover:bg-surface-2"
              }
            >
              <o.icon
                className="mt-0.5 size-5 shrink-0 text-accent"
                aria-hidden
              />
              <div>
                <div className="text-sm font-medium">{o.title}</div>
                <div className="text-xs text-muted">{o.help}</div>
              </div>
            </button>
          ))}
        </div>
        <div className="grid gap-5 sm:grid-cols-2">
          <Field label={t("Username")}>
            {(id) => (
              <Input
                id={id}
                autoComplete="off"
                maxLength={64}
                value={username}
                onChange={(e) => setUsername(e.target.value)}
              />
            )}
          </Field>
          <Field label={t("Display name")} help={t("Optional.")}>
            {(id) => (
              <Input
                id={id}
                maxLength={64}
                value={displayName}
                onChange={(e) => setDisplayName(e.target.value)}
              />
            )}
          </Field>
          <Field label={t("Email")} help={t("Optional. For reset links if they forget their password or PIN.")}>
            {(id) => (
              <Input
                id={id}
                type="email"
                maxLength={254}
                autoComplete="off"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
              />
            )}
          </Field>
          {!managed && (
            <Field
              label={t("Password")}
              help={
                isAdmin
                  ? t("Required for administrators. At least 8 characters.")
                  : t("Optional. Needed to sign in from outside the home network if PIN sign-in is home-only.")
              }
            >
              {(id) => (
                <Input
                  id={id}
                  type="password"
                  autoComplete="new-password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                />
              )}
            </Field>
          )}
          <Field
            label={t("PIN")}
            help={t("Optional, 4 digits. Asked when choosing this profile.")}
          >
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
        </div>
        {!managed && (
          <Toggle
            label={t("Administrator")}
            help={t("Can change settings, libraries and users.")}
            checked={isAdmin}
            onChange={setIsAdmin}
          />
        )}
        {!(isAdmin && !managed) && (
          <RestrictionsEditor value={restrictions} onChange={setRestrictions} />
        )}
      </div>
    </Dialog>
  );
}

function EditUserDialog({
  user,
  isSelf,
  onClose,
}: {
  user: User;
  isSelf: boolean;
  onClose: () => void;
}) {
  const update = useUpdateUser();
  const live = useQuery(usersQuery).data?.find((u) => u.id === user.id) ?? user; // picture changes save immediately
  const [displayName, setDisplayName] = useState(user.displayName);
  const [email, setEmail] = useState(user.email ?? "");
  const [password, setPassword] = useState("");
  const [pin, setPin] = useState<string | null>(null);
  const [isAdmin, setIsAdmin] = useState(user.isAdmin);
  const [restrictions, setRestrictions] = useState<UserRestrictions>(
    user.restrictions,
  );
  const needsPassword = isAdmin && !user.isAdmin && !user.hasPassword;
  const valid =
    displayName.trim() &&
    (!password || password.length >= 8) &&
    (!needsPassword || password.length >= 8) &&
    (pin === null || pin === "" || /^\d{4}$/.test(pin));

  return (
    <Dialog
      open
      wide
      onClose={onClose}
      title={t("Edit {name}", { name: user.displayName })}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button
            variant="primary"
            disabled={!valid}
            loading={update.isPending}
            onClick={() =>
              update.mutate(
                {
                  id: user.id,
                  body: {
                    displayName: displayName.trim(),
                    email: email.trim() !== (user.email ?? "") ? email.trim() : undefined,
                    password: password || undefined,
                    pin: pin ?? undefined,
                    isAdmin: user.isManaged ? undefined : isAdmin,
                    // An administrator isn't a kid; the switch is hidden for them.
                    restrictions: isAdmin ? { ...restrictions, isKid: false } : restrictions,
                  },
                },
                { onSuccess: onClose },
              )
            }
          >
            {t("Save changes")}
          </Button>
        </>
      }
    >
      <div className="space-y-5">
        {update.isError && <Alert tone="error">{update.error.message}</Alert>}
        <AvatarPicker user={live} />
        <div className="grid gap-5 sm:grid-cols-2">
          <Field label={t("Display name")}>
            {(id) => (
              <Input
                id={id}
                maxLength={64}
                value={displayName}
                onChange={(e) => setDisplayName(e.target.value)}
              />
            )}
          </Field>
          <Field label={t("Email")} help={t("For reset links, and alerts for administrators. Empty removes it.")}>
            {(id) => (
              <Input
                id={id}
                type="email"
                maxLength={254}
                autoComplete="off"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
              />
            )}
          </Field>
          {!user.isManaged && (
            <Field
              label={user.hasPassword ? t("Reset password") : t("Set a password")}
              help={
                needsPassword
                  ? t("Administrators need a password.")
                  : user.hasPassword
                    ? t("Leave empty to keep the current one.")
                    : t("Optional.")
              }
            >
              {(id) => (
                <Input
                  id={id}
                  type="password"
                  autoComplete="new-password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                />
              )}
            </Field>
          )}
          <Field
            label={t("PIN")}
            help={
              user.hasPin
                ? t("Set. Enter a new PIN, or clear it below.")
                : t("Not set.")
            }
          >
            {(id) => (
              <div className="flex gap-2">
                <Input
                  id={id}
                  inputMode="numeric"
                  maxLength={4}
                  placeholder={user.hasPin ? "••••" : ""}
                  value={pin ?? ""}
                  onChange={(e) => setPin(e.target.value.replace(/\D/g, ""))}
                />
                {user.hasPin && (
                  <Button variant="ghost" onClick={() => setPin("")}>
                    {t("Remove")}
                  </Button>
                )}
              </div>
            )}
          </Field>
        </div>
        {!restrictions.friend && (
          <OpenSignInToggle
            value={restrictions}
            onChange={setRestrictions}
            admin={isAdmin}
          />
        )}
        {live.hasTwoFactor && !isSelf && <TwoFactorOff user={live} />}
        {!user.isManaged && (
          <Toggle
            label={t("Administrator")}
            help={
              isSelf
                ? t("You can't remove your own admin access if you're the only administrator.")
                : undefined
            }
            checked={isAdmin}
            onChange={setIsAdmin}
          />
        )}
        {!isAdmin ? (
          <RestrictionsEditor value={restrictions} onChange={setRestrictions} />
        ) : (
          <AdminDvrQuota value={restrictions} onChange={setRestrictions} />
        )}
      </div>
    </Dialog>
  );
}

/** Admins have every permission; only their recording quota can be set (none by default). */
function AdminDvrQuota({
  value,
  onChange,
}: {
  value: UserRestrictions;
  onChange: (r: UserRestrictions) => void;
}) {
  const status = useQuery(liveStatusQuery);
  if (!status.data?.dvrAvailable) return null;
  return <DvrQuotaField value={value} onChange={onChange} admin />;
}

/** Turns off another user's two-factor sign-in, e.g. when they've lost their phone (USER-9). */
function TwoFactorOff({ user }: { user: User }) {
  const qc = useQueryClient();
  const off = useMutation({
    mutationFn: () =>
      unwrap(api.POST("/auth/totp/disable", { body: { userId: user.id } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: usersQuery.queryKey }),
  });
  return (
    <div className="flex items-center justify-between gap-4 rounded-lg border border-border p-3">
      <div className="text-sm">
        <div className="font-medium">{t("Two-factor sign-in is on")}</div>
        <div className="text-muted">
          {t("Turn it off if {name} can't get to their authenticator app or recovery codes.", { name: user.displayName })}
        </div>
        {off.isError && <Alert tone="error">{off.error.message}</Alert>}
      </div>
      <Button
        variant="ghost"
        loading={off.isPending}
        onClick={() => off.mutate()}
      >
        {t("Turn off")}
      </Button>
    </div>
  );
}

function SignInOptions() {
  const s = useSectionDraft("security");
  if (!s.draft) return null;
  return (
    <Card
      title={t("Sign-in")}
      description={t("How people sign in on this server's apps and web page.")}
    >
      <Field
        label={t("PIN sign-in")}
        help={t("Shows a “Who's watching?” profile picker where people enter their 4-digit PIN. Over Tailscale, a password is safer than a 4-digit PIN.")}
      >
        {(id) => (
          <Select
            id={id}
            value={s.draft!.pinSignIn ?? "local"}
            onChange={(e) =>
              s.update({
                pinSignIn: e.target.value as "off" | "local" | "everywhere",
              })
            }
          >
            <option value="local">
              {t("On the home network only (recommended)")}
            </option>
            <option value="everywhere">{t("Everywhere, including remote")}</option>
            <option value="off">{t("Off: always use a password")}</option>
          </Select>
        )}
      </Field>
      <p className="text-xs text-faint">
        {t("Five wrong PINs lock that profile for 15 minutes. People without a PIN use their password; managed profiles without a PIN open with one tap.")}
      </p>
      <SaveBar
        dirty={s.dirty}
        saving={s.saving}
        error={s.error}
        savedAt={s.savedAt}
        onSave={s.save}
        onReset={s.reset}
      />
    </Card>
  );
}

export function UsersSettings() {
  const users = useQuery(usersQuery);
  const me = useQuery(meQuery);
  const libraries = useQuery(librariesQuery);
  const dvrUsage = useQuery({ ...allRecordingUsageQuery, retry: false });
  const usageOf = new Map((dvrUsage.data ?? []).map((u) => [u.userId, u]));
  // Episodes saved for followed series on demand count towards the recording quota too.
  const follows = useQuery({ ...vodFollowsQuery(true), retry: false });
  const followedOf = new Map<number, number>();
  for (const f of follows.data ?? []) followedOf.set(f.userId, (followedOf.get(f.userId) ?? 0) + f.usedBytes);
  const del = useDeleteUser();
  const [adding, setAdding] = useState(false);
  const [editing, setEditing] = useState<User | null>(null);
  const [deleting, setDeleting] = useState<User | null>(null);
  const libraryNames = new Map(
    (libraries.data ?? []).map((l) => [l.id, l.name]),
  );
  const [inviting, setInviting] = useState(false);
  // Friends joined through an invite (USER-13); everyone else is the household.
  const household = users.data?.filter((u) => !u.restrictions.friend) ?? [];
  const friends = users.data?.filter((u) => u.restrictions.friend) ?? [];
  const row = (u: User) => (
    <li key={u.id} className="flex items-center gap-4 py-3">
      <Avatar
        name={u.displayName}
        url={u.avatarUrl}
        className="size-10 text-sm"
      />
      <div className="min-w-0 flex-1">
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-medium">{u.displayName}</span>
          <span className="text-xs text-faint">@{u.username}</span>
          {u.email && <span className="text-xs text-faint">{u.email}</span>}
          {u.isAdmin && (
            <Badge tone="accent">
              <Shield className="mr-0.5 inline size-3" aria-hidden />{" "}
              {t("Admin")}
            </Badge>
          )}
          {u.isManaged && <Badge>{t("Managed")}</Badge>}
          {u.hasPin && (
            <Badge>
              <KeyRound className="mr-0.5 inline size-3" aria-hidden />{" "}
              {t("PIN")}
            </Badge>
          )}
          {u.id === me.data?.id && <Badge>{t("You")}</Badge>}
        </div>
        <div className="truncate text-xs text-muted">
          {u.isAdmin
            ? t("Full access")
            : describe(u.restrictions, libraryNames) || t("All libraries")}
          {u.lastSeenAt &&
            ` · ${t("Last active {date}", { date: new Date(u.lastSeenAt).toLocaleDateString(locale()) })}`}
        </div>
        {(() => {
          const du = usageOf.get(u.id);
          if (!du || (du.recordings === 0 && du.usedBytes === 0 && du.quotaSource === "default" && du.quotaBytes === 0)) return null;
          const followed = followedOf.get(u.id) ?? 0;
          return (
            <div className={du.overQuota ? "text-xs text-danger" : "text-xs text-muted"}>
              {t("Recordings: {usage}", { usage: usageLabel(du) })}
              {followed > 0 ? ` ${t("(with {size} saved for followed series)", { size: formatSize(followed) })}` : ""}
              {du.quotaSource === "user" ? ` ${t("(own quota)")}` : ""}
              {du.overQuota ? ` · ${t("over quota")}` : ""}
            </div>
          );
        })()}
      </div>
      <Button
        size="sm"
        variant="ghost"
        aria-label={t("Edit {name}", { name: u.displayName })}
        onClick={() => setEditing(u)}
      >
        <Pencil className="size-4" />
      </Button>
      {u.id !== me.data?.id && (
        <Button
          size="sm"
          variant="ghost"
          aria-label={t("Delete {name}", { name: u.displayName })}
          onClick={() => {
            del.reset(); // not the last person's error
            setDeleting(u);
          }}
        >
          <Trash2 className="size-4" />
        </Button>
      )}
    </li>
  );

  return (
    <div className="space-y-6">
      <SignInOptions />
      <Card
        title={t("Users")}
        description={t("Everyone in your household. Managed profiles are for children and shared TVs.")}
        actions={
          <Button size="sm" variant="primary" onClick={() => setAdding(true)}>
            <Plus className="size-4" /> {t("Add user")}
          </Button>
        }
      >
        {users.isPending && <Spinner />}
        <ul className="-my-2 divide-y divide-border">{household.map(row)}</ul>
      </Card>
      <Card
        title={t("Friends")}
        description={t("People outside your household you've shared this server with. They sign in with their own password and can't switch profiles.")}
        actions={
          <Button size="sm" variant="primary" onClick={() => setInviting(true)}>
            <UserPlus className="size-4" /> {t("Invite a friend")}
          </Button>
        }
      >
        {friends.length > 0 ? (
          <ul className="-my-2 divide-y divide-border" aria-label={t("Friends")}>
            {friends.map(row)}
          </ul>
        ) : (
          <p className="text-sm text-muted">{t("No friends have joined yet.")}</p>
        )}
        <InviteList />
      </Card>
      {inviting && (
        <InviteDialog
          onClose={() => setInviting(false)}
          restrictionsEditor={(value, onChange) => (
            <RestrictionsEditor value={value} onChange={onChange} />
          )}
        />
      )}
      {adding && <AddUserDialog onClose={() => setAdding(false)} />}
      {editing && (
        <EditUserDialog
          user={editing}
          isSelf={editing.id === me.data?.id}
          onClose={() => setEditing(null)}
        />
      )}
      <Dialog
        open={!!deleting}
        onClose={() => setDeleting(null)}
        title={t("Delete user?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setDeleting(null)}>
              {t("Cancel")}
            </Button>
            <Button
              variant="danger"
              loading={del.isPending}
              onClick={() =>
                deleting &&
                del.mutate(deleting.id, { onSuccess: () => setDeleting(null) })
              }
            >
              {t("Delete user")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">
          {tr("<b>{name}</b> will be signed out everywhere, and their watch history and playlists will be removed.", {
            b: (s) => <strong className="text-text">{s}</strong>,
            name: deleting?.displayName,
          })}
        </p>
        {del.isError && (
          <div className="mt-3">
            <Alert tone="error">{del.error.message}</Alert>
          </div>
        )}
      </Dialog>
    </div>
  );
}
