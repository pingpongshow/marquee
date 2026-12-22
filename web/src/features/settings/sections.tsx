import {
  Activity,
  AudioLines,
  Bell,
  Sparkles,
  BarChart3,
  CalendarClock,
  Webhook,
  Cpu,
  Database,
  Download,
  Film,
  Globe,
  HeartPulse,
  Library,
  MonitorSmartphone,
  Network,
  Palette,
  Popcorn,
  ScrollText,
  Server,
  Users,
  Inbox,
  Tv,
} from "lucide-react";
import type { ComponentType } from "react";
import { tk } from "@/i18n";
import { AiSettings } from "./AiSettings";
import { AppearanceSettings } from "./AppearanceSettings";
import { CinemaSettings } from "./CinemaSettings";
import { DashboardSettings } from "./DashboardSettings";
import { MusicSettings } from "./MusicSettings";
import { NotificationsSettings } from "./NotificationsSettings";
import { LibrariesSettings } from "./LibrariesSettings";
import { LogsSettings } from "./LogsSettings";
import { PlexImportSettings } from "./PlexImportSettings";
import {
  GeneralSettings,
  MetadataSettings,
  NetworkSettings,
  RemoteAccessSettings,
} from "./ServerSections";
import { StatsView } from "./StatsView";
import { LiveTvSettings } from "./LiveTvSettings";
import { VodSettings } from "./VodSettings";
import { LibraryHealthSettings } from "./LibraryHealth";
import { RequestsSettings } from "./RequestsSettings";
import { WebhooksSettings } from "./WebhooksSettings";
import { ScheduledTasksSettings } from "./TasksSettings";
import { TranscoderSettings } from "./TranscoderSettings";
import { DevicesSettings } from "../users/DevicesSettings";
import { UsersSettings } from "../users/UsersSettings";

export type SettingsSection = {
  id: string;
  label: string;
  description: string;
  icon: ComponentType<{ className?: string }>;
  component?: ComponentType;
  /** Milestone that delivers a section not yet built. */
  milestone?: string;
  /** Extra words for settings search: the settings inside the section. */
  keywords?: string;
};

// Structure follows docs/01-requirements.md §7a.
export const settingsGroups: { label: string; sections: SettingsSection[] }[] =
  [
    {
      label: tk("Server"),
      sections: [
        {
          id: "general",
          label: tk("General"),
          icon: Server,
          component: GeneralSettings,
          keywords: "server name language restart reboot rating prompt rate stars ask muse update updates version new release upgrade github",
          description: tk("Server identity and defaults."),
        },
        {
          id: "appearance",
          label: tk("Appearance"),
          icon: Palette,
          component: AppearanceSettings,
          keywords:
            "theme themes colours colors background image pattern wallpaper dark light holiday holidays season seasons halloween christmas tile fill dim",
          description: tk("The web app's theme and page background, for everyone."),
        },
        {
          id: "libraries",
          label: tk("Libraries"),
          icon: Library,
          component: LibrariesSettings,
          keywords:
            "folders paths scan add library ignore patterns watcher file watching empty trash refresh metadata trickplay seek previews thumbnails delete media files duplicates",
          description:
            tk("Add and manage the folders Marquee organises, and how they are scanned."),
        },
        {
          id: "network",
          label: tk("Network"),
          icon: Network,
          component: NetworkSettings,
          keywords: "lan subnets local port discovery bonjour address",
          description:
            tk("Which devices count as local, and how local apps find this server."),
        },
        {
          id: "remote-access",
          label: tk("Remote Access"),
          icon: Globe,
          component: RemoteAccessSettings,
          keywords:
            "tailscale remote wan upload speed bandwidth limit internet",
          description:
            tk("Streaming to devices away from home over Tailscale, and how bandwidth is shared."),
        },
        {
          id: "transcoder",
          label: tk("Transcoder"),
          icon: Cpu,
          component: TranscoderSettings,
          keywords:
            "nvenc qsv quick sync vaapi va-api amd radeon gpu hardware encoder hevc tone mapping quality ladder preset max transcodes throttle",
          description:
            tk("Hardware encoders, quality and the automatic remote quality ladder."),
        },
        {
          id: "metadata",
          label: tk("Metadata"),
          icon: Database,
          component: MetadataSettings,
          keywords:
            "tmdb omdb api key ratings imdb rotten tomatoes artwork posters deezer",
          description: tk("Online metadata providers and their API keys."),
        },
        {
          id: "music",
          label: tk("Music"),
          icon: AudioLines,
          component: MusicSettings,
          keywords:
            "soundprint analysis sound journey radio sage mixes lyrics lrclib loudness replaygain volume levelling gpu in town concerts shows tickets ticketmaster",
          description: tk("Soundprint analysis, lyrics and volume levelling."),
        },
        {
          id: "ai",
          label: tk("AI"),
          icon: Sparkles,
          component: AiSettings,
          keywords:
            "ai ollama llm language model muse prompts re-rank rerank recommendations reasons why lyrics themes embeddings qwen gpu unload skips learning",
          description:
            tk("Optional local AI (Ollama) for smarter Muse and recommendations."),
        },
        {
          id: "cinema",
          label: tk("Cinema Trailers"),
          icon: Popcorn,
          component: CinemaSettings,
          keywords: "trailers preroll pre-roll intro cinema before movie extras",
          description:
            tk("Trailers and a pre-roll video before movies, like at the cinema."),
        },
        {
          id: "scheduled-tasks",
          label: tk("Scheduled Tasks"),
          icon: CalendarClock,
          component: ScheduledTasksSettings,
          keywords:
            "maintenance window backup restore database optimize tasks run now retention",
          description:
            tk("Maintenance window, background tasks and database backups."),
        },
        {
          id: "live-tv",
          label: tk("Live TV"),
          icon: Tv,
          component: LiveTvSettings,
          keywords:
            "live tv iptv m3u xmltv epg guide dispatcharr pluto channels tuner",
          description:
            tk("Channels and the guide from Dispatcharr or an M3U playlist."),
        },
        {
          id: "vod",
          label: tk("VOD"),
          icon: Film,
          component: VodSettings,
          keywords:
            "vod movies on demand pluto films m3u live tv tmdb free streaming save download library queue",
          description:
            tk("Movies and shows from Dispatcharr (Xtream Codes) or an M3U playlist such as Pluto TV's, saving them to the library, and the download queue."),
        },
        {
          id: "requests",
          label: tk("Requests"),
          icon: Inbox,
          component: RequestsSettings,
          keywords:
            "seerr overseerr jellyseerr requests approve decline radarr sonarr discover bazarr subtitles integrations",
          description:
            tk("Connect Seerr and Bazarr, and approve what people request."),
        },
        {
          id: "webhooks",
          label: tk("Webhooks"),
          icon: Webhook,
          component: WebhooksSettings,
          keywords:
            "webhooks notifications home assistant discord integrations events play stop new",
          description:
            tk("Tell other services when something plays or new titles arrive."),
        },
        {
          id: "notifications",
          label: tk("Notifications"),
          icon: Bell,
          component: NotificationsSettings,
          keywords:
            "email smtp mail alerts notifications disk space task failed backup recording sign-in password reset forgot pin link",
          description:
            tk("Email for password resets, and alerts when something goes wrong."),
        },
        {
          id: "plex-import",
          label: tk("Plex"),
          icon: Download,
          component: PlexImportSettings,
          keywords: "plex import sync two-way watch history ratings resume scrobble migrate accounts path mapping",
          description:
            tk("Keep watch status and ratings in step with Plex, and import from it."),
        },
      ],
    },
    {
      label: tk("Manage"),
      sections: [
        {
          id: "library-health",
          label: tk("Library Health"),
          icon: HeartPulse,
          component: LibraryHealthSettings,
          keywords:
            "health duplicates unmatched missing files unavailable unplayable upgrades playback errors artwork posters subtitles bazarr ignore problems",
          description:
            tk("Duplicates, unmatched titles, missing files and other things worth fixing."),
        },
        {
          id: "users",
          label: tk("Users"),
          icon: Users,
          component: UsersSettings,
          keywords:
            "accounts managed profiles pin password restrictions content rating sign-in profile pictures",
          description: tk("Accounts, managed profiles, PINs and library access."),
        },
        {
          id: "devices",
          label: tk("Devices"),
          icon: MonitorSmartphone,
          component: DevicesSettings,
          keywords: "sign out revoke sessions apps browsers",
          description: tk("Signed-in apps and browsers. Sign devices out here."),
        },
      ],
    },
    {
      label: tk("Activity"),
      sections: [
        {
          id: "dashboard",
          label: tk("Dashboard"),
          icon: Activity,
          component: DashboardSettings,
          keywords: "now playing streams bandwidth graph cpu memory gpu server stats watch statistics top users stop",
          description: tk("Now playing, bandwidth, the server's CPU, memory and GPU, and watch stats."),
        },
        {
          id: "statistics",
          label: tk("Statistics"),
          icon: BarChart3,
          component: StatisticsSettings,
          keywords:
            "stats plays history most watched top movies shows artists users tautulli year in music",
          description:
            tk("What's been played, by whom, on which apps, and how it was delivered."),
        },
        {
          id: "logs",
          label: tk("Logs"),
          icon: ScrollText,
          component: LogsSettings,
          keywords: "errors troubleshooting debug",
          description: tk("What the server has been doing, for troubleshooting."),
        },
      ],
    },
  ];

function StatisticsSettings() {
  return <StatsView admin />;
}

// Old section ids still open their section (bookmarks, links in alerts).
const renamedSections: Record<string, string> = { "movies-on-demand": "vod" };

export function findSection(id: string) {
  id = renamedSections[id] ?? id;
  for (const g of settingsGroups) {
    const s = g.sections.find((x) => x.id === id);
    if (s) return s;
  }
  return undefined;
}
