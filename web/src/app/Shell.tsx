import { useQuery } from "@tanstack/react-query";
import { Link, useNavigate, useRouterState } from "@tanstack/react-router";
import { liveStatusQuery } from "@/features/livetv/api";
import { vodStatusQuery } from "@/features/livetv/vodApi";
import { requestsStatusQuery } from "@/features/requests/api";
import { clsx } from "clsx";
import { Search as SearchIcon, Compass } from "lucide-react";
import {
  Clapperboard,
  Film,
  Home,
  Image,
  LogOut,
  Menu,
  MonitorPlay,
  Music,
  Settings,
  Sparkles,
  Tv,
  UserRound,
  Users,
  Video,
} from "lucide-react";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { librariesQuery, meQuery, systemInfoQuery } from "@/api/queries";
import { LanguageSync } from "@/i18n/LanguageRoot";
import { t } from "@/i18n";
import type { LibraryType } from "@/api/types";
import { ActivityIndicator } from "@/features/activity/ActivityIndicator";
import { NotificationBell } from "@/features/activity/NotificationBell";
import { UpdateBanner } from "@/features/activity/UpdateBanner";
import { MuseButton } from "@/features/search/MuseVideo";
import { SearchBox } from "@/features/search/SearchBox";
import { Avatar } from "@/features/users/Avatar";
import { ProfileSwitcher } from "@/features/users/ProfileSwitcher";
import { TimeLeftNote, TimeUpHost } from "@/features/player/TimeUp";
import { useMusicState } from "@/features/player/MusicPlayer";
import { RatingPromptHost } from "@/features/player/RatingPrompt";
import { Toaster } from "@/components/Toast";
import { useAuth } from "@/lib/auth";
import { useMainScrollRestoration } from "./scrollRestore";

export const libraryIcons: Record<LibraryType, typeof Film> = {
  movies: Film,
  shows: Tv,
  anime: Sparkles,
  music: Music,
  videos: Video,
  photos: Image,
};

function Logo() {
  return (
    <Link
      to="/"
      className="flex items-center gap-2 text-lg font-bold tracking-tight"
    >
      <Clapperboard className="size-6 text-accent" aria-hidden />
      Marquee
    </Link>
  );
}

const navItem =
  "flex items-center gap-3 rounded-md px-3 py-2 text-sm text-muted hover:bg-surface-2 hover:text-text";
const navActive = { className: "bg-surface-2 !text-text font-medium" };

function UserMenu({
  name,
  avatarUrl,
  onSwitch,
  onSignOut,
}: {
  name: string;
  avatarUrl?: string;
  /** Absent for friends, who can't switch profiles (USER-13). */
  onSwitch?: () => void;
  onSignOut: () => void;
}) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) =>
      !ref.current?.contains(e.target as Node) && setOpen(false);
    document.addEventListener("mousedown", onDown);
    return () => document.removeEventListener("mousedown", onDown);
  }, [open]);
  const item =
    "flex w-full items-center gap-3 px-4 py-2 text-left text-sm hover:bg-surface-2";
  return (
    <div className="relative" ref={ref}>
      <button
        onClick={() => setOpen((v) => !v)}
        className="flex items-center gap-2 rounded-full p-0.5 pr-2 hover:bg-surface-2"
        aria-expanded={open}
        aria-label={t("Account menu")}
      >
        <Avatar
          name={name}
          url={avatarUrl}
          className="size-8 !bg-accent text-sm text-on-accent"
        />
        <span className="hidden text-sm text-muted sm:inline">{name}</span>
      </button>
      {open && (
        <div
          className="absolute right-0 z-40 mt-2 w-52 overflow-hidden rounded-lg border border-border bg-surface py-1 shadow-2xl"
          onClick={() => setOpen(false)}
        >
          <TimeLeftNote className="border-b border-border px-4 pt-1 pb-2 text-xs text-muted" />
          <Link to="/account" className={item}>
            <UserRound className="size-4" aria-hidden /> {t("Account")}
          </Link>
          {onSwitch && (
            <button onClick={onSwitch} className={item}>
              <Users className="size-4" aria-hidden /> {t("Switch profile")}
            </button>
          )}
          <button onClick={onSignOut} className={item}>
            <LogOut className="size-4" aria-hidden /> {t("Sign out")}
          </button>
        </div>
      )}
    </div>
  );
}

export function Shell({ children }: { children: ReactNode }) {
  // Back and Forward return to where the page was scrolled.
  const mainRef = useRef<HTMLElement>(null);
  useMainScrollRestoration(mainRef);
  const { signOut } = useAuth();
  const me = useQuery(meQuery);
  const info = useQuery(systemInfoQuery);
  const libraries = useQuery(librariesQuery);
  const [navOpen, setNavOpen] = useState(false);
  const [switching, setSwitching] = useState(false);
  const navigate = useNavigate();
  const music = useMusicState();

  // "/" jumps to search from anywhere, unless you're typing in a field.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement;
      if (
        e.key !== "/" ||
        e.metaKey ||
        e.ctrlKey ||
        el.closest("input, textarea, select, [contenteditable=true]")
      )
        return;
      // The search box's label is in the app's language.
      const box = document.querySelector<HTMLInputElement>(
        `header input[aria-label="Search"], header input[aria-label="${CSS.escape(t("Search"))}"]`,
      );
      if (box) {
        e.preventDefault();
        box.focus();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const requests = useQuery(requestsStatusQuery);
  const live = useQuery(liveStatusQuery);
  const vod = useQuery(vodStatusQuery); // movies and shows on demand, pages under Live TV (LIVE-6)
  const location = useRouterState({ select: (r) => r.location });
  const onLive = location.pathname.startsWith("/livetv");
  // /vod/shows… (and recommended shows) is VOD Shows; the rest of /vod… (films and their
  // pages) is VOD Movies.
  const onVodShows =
    location.pathname === "/vod/shows" ||
    location.pathname.startsWith("/vod/shows/") ||
    (location.pathname === "/vod/recommended" && (location.search as { kind?: string }).kind === "series");
  const onVod = !onVodShows && (location.pathname === "/vod" || location.pathname.startsWith("/vod/"));
  const sidebar = (
    <nav aria-label={t("Libraries")} className="flex h-full flex-col gap-1 overflow-y-auto p-3">
      {/* Who's watching, above Home: one click opens the profile picker (friends, who have
          no household profiles, go to their account instead). */}
      {me.data && (
        <button
          onClick={() => {
            setNavOpen(false);
            if (me.data?.restrictions.friend) void navigate({ to: "/account" });
            else setSwitching(true);
          }}
          className={clsx(navItem, "mb-2")}
          title={me.data.restrictions.friend ? t("Account") : t("Switch profile")}
        >
          <Avatar name={me.data.displayName} url={me.data.avatarUrl} className="size-7 shrink-0 !bg-accent text-xs text-on-accent" />
          <span className="min-w-0 flex-1 truncate text-left">{me.data.displayName}</span>
          {!me.data.restrictions.friend && <Users className="size-4 shrink-0 text-faint" aria-hidden />}
        </button>
      )}
      <Link
        to="/"
        className={navItem}
        activeProps={navActive}
        activeOptions={{ exact: true }}
        onClick={() => setNavOpen(false)}
      >
        <Home className="size-5" aria-hidden /> {t("Home")}
      </Link>
      <div className="mt-4 mb-1 px-3 text-xs font-semibold tracking-wider text-faint uppercase">
        {info.data?.serverName ?? t("Libraries")}
      </div>
      {libraries.data?.map((lib) => {
        const Icon = libraryIcons[lib.type];
        return (
          <Link
            key={lib.id}
            to="/library/$libraryId"
            params={{ libraryId: String(lib.id) }}
            className={navItem}
            activeProps={navActive}
            onClick={() => setNavOpen(false)}
          >
            <Icon className="size-5" aria-hidden />{" "}
            <span className="truncate">{lib.name}</span>
            {lib.scanStatus !== "idle" && (
              <span
                className="ml-auto size-2 animate-pulse rounded-full bg-accent"
                title={t("Scanning")}
              />
            )}
          </Link>
        );
      })}
      {libraries.data?.length === 0 && (
        <p className="px-3 text-sm text-faint">{t("No libraries yet")}</p>
      )}
      {/* Live TV sits with the libraries, only once it has channels. */}
      {live.data?.enabled && (
        <Link
          to="/livetv"
          className={clsx(navItem, onLive && navActive.className)}
          onClick={() => setNavOpen(false)}
        >
          <Tv className="size-5" aria-hidden /> {t("Live TV")}
        </Link>
      )}
      {/* Movies and shows on demand (LIVE-6), just under Live TV, each once it has some. */}
      {vod.data?.enabled && vod.data.movies > 0 && (
        <Link
          to="/vod"
          className={clsx(navItem, onVod && navActive.className)}
          onClick={() => setNavOpen(false)}
        >
          <Film className="size-5" aria-hidden /> {t("VOD Movies")}
        </Link>
      )}
      {vod.data?.enabled && vod.data.series > 0 && (
        <Link
          to="/vod/shows"
          className={clsx(navItem, onVodShows && navActive.className)}
          onClick={() => setNavOpen(false)}
        >
          <MonitorPlay className="size-5" aria-hidden /> {t("VOD Shows")}
        </Link>
      )}
      {requests.data?.enabled && requests.data.canRequest && (
        <Link
          to="/discover"
          className={clsx(navItem, "mt-4")}
          activeProps={navActive}
          onClick={() => setNavOpen(false)}
        >
          <Compass className="size-5" aria-hidden /> {t("Discover")}
          {requests.data.pendingApprovals > 0 && (
            <span
              className="ml-auto rounded-full bg-accent px-1.5 text-xs font-semibold text-on-accent"
              title={t("Requests waiting for approval")}
            >
              {requests.data.pendingApprovals}
            </span>
          )}
        </Link>
      )}
      {/* Keep the last entries clear of the player bar while something plays. */}
      {music.current && <div className="h-24 shrink-0" aria-hidden />}
    </nav>
  );

  return (
    <div className="flex h-full flex-col">
      <LanguageSync />
      <UpdateBanner />
      <header className="flex h-14 shrink-0 items-center gap-2 border-b sm:gap-4 border-border bg-surface px-4">
        <button
          className="rounded p-1 text-muted hover:text-text lg:hidden"
          onClick={() => setNavOpen((v) => !v)}
          aria-label={t("Toggle navigation")}
        >
          <Menu className="size-6" />
        </button>
        <Logo />
        <SearchBox />
        {/* Muse beside the search it belongs with (on Home it sat over the first row's See all). */}
        <div className="hidden shrink-0 md:block">
          <MuseButton />
        </div>
        <div className="ml-auto flex items-center gap-1.5 sm:gap-3">
          <Link
            to="/search"
            search={{ q: "" }}
            className="rounded p-1 text-muted hover:text-text md:hidden"
            aria-label={t("Search")}
          >
            <SearchIcon className="size-5" />
          </Link>
          {me.data?.isAdmin && (
            <Link
              to="/settings"
              className="rounded p-1.5 text-muted hover:bg-surface-2 hover:text-text"
              activeProps={{ className: "!text-text bg-surface-2" }}
              aria-label={t("Settings")}
              title={t("Settings")}
            >
              <Settings className="size-5" aria-hidden />
            </Link>
          )}
          {me.data?.isAdmin && <NotificationBell />}
          {me.data?.isAdmin && <ActivityIndicator />}
          <UserMenu
            name={me.data?.displayName ?? ""}
            avatarUrl={me.data?.avatarUrl}
            onSwitch={
              me.data?.restrictions.friend
                ? undefined
                : () => setSwitching(true)
            }
            onSignOut={() => {
              // Stop music (and its server sessions) while the token still works.
              music.close();
              void signOut();
            }}
          />
        </div>
      </header>
      <div className="flex min-h-0 flex-1">
        <aside className="hidden w-60 shrink-0 border-r border-border bg-surface lg:block">
          {sidebar}
        </aside>
        {navOpen && (
          <div className="fixed inset-0 top-14 z-30 lg:hidden">
            <div
              className="absolute inset-0 bg-black/60"
              onClick={() => setNavOpen(false)}
            />
            <aside className="relative h-full w-64 border-r border-border bg-surface">
              {sidebar}
            </aside>
          </div>
        )}
        <main ref={mainRef} className="theme-page min-w-0 flex-1 overflow-y-auto overscroll-y-contain">
          {children}
          {music.current && <div className="h-24" aria-hidden />}
        </main>
      </div>
      {switching && <ProfileSwitcher onClose={() => setSwitching(false)} />}
      <RatingPromptHost />
      <TimeUpHost />
      <Toaster />
    </div>
  );
}
