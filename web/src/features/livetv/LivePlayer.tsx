import { useEffect, useRef, useState } from "react";
import { api, ApiError, unwrap } from "@/api/client";
import { deviceProfile } from "@/features/player/deviceProfile";
import { checkTimeUp } from "@/features/player/TimeUp";
import { useVideoTurn } from "@/features/player/useVideoTurn";
import { t } from "@/i18n";

/** Why a live stream ended: its playlist answers 410 with a reason (null when it didn't end). */
async function endReason(url: string): Promise<string | null> {
  try {
    const r = await fetch(url, { cache: "no-store" });
    return r.status === 410 ? (await r.text()).trim() : null;
  } catch {
    return null;
  }
}

/** Plays a channel's live stream (LIVE-3). Stops the server stream when it goes away. When
 * the server ends it (the recording it shared finished, or it moved to a recording's stream)
 * it tunes again by itself; a reason starting "Stopped:" is shown instead. */
export function LivePlayer({
  channelId,
  muted,
  controls,
  className,
  onError,
  onTaken,
}: {
  channelId: number;
  muted?: boolean;
  controls?: boolean;
  className?: string;
  onError?: (msg: string | null) => void;
  /** Called instead of pausing when something else is started while this has its sound on. */
  onTaken?: () => void;
}) {
  const video = useRef<HTMLVideoElement>(null);
  const [loading, setLoading] = useState(true);
  // Bumped to tune again after the server ended the stream (callers key the player by
  // channel, so it starts at 0 for each one).
  const [attempt, setAttempt] = useState(0);
  // When it last tuned again: three times within two minutes is a stream that won't hold, but
  // one the server ends now and then over a long evening (a recording starting) just carries on.
  const retunes = useRef<number[]>([]);
  // With its sound on it stops music, and music stops it.
  const turn = useVideoTurn(video, { silent: !!muted, onTaken });
  // React doesn't keep the muted property in step with the attribute; autoplay needs it.
  useEffect(() => {
    if (video.current) video.current.muted = !!muted;
  }, [muted]);
  useEffect(() => {
    let hls: { destroy: () => void } | null = null;
    let session: string | null = null;
    let cancelled = false;
    // Ends a tune nobody is waiting for any more: left to finish, it held a connection of its
    // source meanwhile, and the channel switched to was refused.
    const abort = new AbortController();
    const v = video.current;
    const stop = (id: string) =>
      void api
        .DELETE("/livetv/sessions/{sessionId}", {
          params: { path: { sessionId: id } },
        })
        .catch(() => {});
    onError?.(null);
    (async () => {
      // The player code loads while tuning; if it fails to load, the session is ended.
      const hlsModule = import("hls.js");
      hlsModule.catch(() => {});
      const tune = () =>
        unwrap(
          api.POST("/livetv/channels/{channelId}/play", {
            params: { path: { channelId } },
            body: { profile: deviceProfile() },
            signal: abort.signal,
          }),
        );
      // The channel just left may still hold the source's last connection for a moment (its
      // stream is being ended as this one is asked for): "all in use" gets one more try.
      const s = await tune().catch(async (e: unknown) => {
        if (cancelled || !(e instanceof ApiError) || e.status !== 409) throw e;
        await new Promise((r) => setTimeout(r, 1500));
        if (cancelled) throw e;
        return tune();
      });
      let Hls: typeof import("hls.js").default;
      try {
        Hls = (await hlsModule).default;
      } catch (e) {
        stop(s.id);
        throw e;
      }
      // Switched channel (or closed) while tuning: end the session nobody will watch.
      if (cancelled) return stop(s.id);
      session = s.id;
      if (!v) return;
      if (Hls.isSupported()) {
        const h = new Hls({ liveSyncDurationCount: 2, lowLatencyMode: false });
        hls = h;
        h.loadSource(s.url);
        h.attachMedia(v);
        // Start once the playlist is in (browsers allow muted autoplay).
        h.on(Hls.Events.MANIFEST_PARSED, () => void turn.start(v).catch(() => {}));
        // Try to recover once, as the video player does, before giving up.
        let recovered = false;
        h.on(Hls.Events.ERROR, (_, d) => {
          if (!d.fatal || cancelled) return;
          if (d.type === Hls.ErrorTypes.NETWORK_ERROR) {
            // Ended by the server? Its reason says whether tuning again will work.
            void endReason(s.url).then((reason) => {
              if (cancelled) return;
              if (reason !== null) {
                session = null; // already gone
                const now = Date.now();
                retunes.current = retunes.current.filter((t) => now - t < 120_000);
                if (!reason.startsWith("Stopped:") && retunes.current.length < 3) {
                  retunes.current.push(now);
                  setLoading(true);
                  setAttempt((a) => a + 1);
                }
                else {
                  // "Stopped:" is the server's marker, in English; the rest is in the viewer's language.
                  const stopped = reason.startsWith("Stopped:") ? reason.slice(8).trim() : "";
                  onError?.(stopped ? t("Stopped: {reason}", { reason: stopped }) : reason || t("The stream stopped."));
                  if (reason.startsWith("Stopped:")) void checkTimeUp(); // a kid's time limit?
                }
              } else if (!recovered) {
                recovered = true;
                h.startLoad();
              } else onError?.(t("The stream stopped."));
            });
          } else if (!recovered && d.type === Hls.ErrorTypes.MEDIA_ERROR) {
            recovered = true;
            h.recoverMediaError();
          } else onError?.(t("The stream stopped."));
        });
      } else {
        v.src = s.url; // Safari plays HLS itself
        turn.start(v).catch(() => {});
      }
    })()
      .catch((e: Error) => {
        if (!cancelled) onError?.(e.message);
      })
      .finally(() => !cancelled && setLoading(false));
    return () => {
      cancelled = true;
      abort.abort();
      hls?.destroy();
      if (v?.getAttribute("src")) {
        v.removeAttribute("src");
        v.load();
      }
      if (session) stop(session);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [channelId, attempt]);
  return (
    <div className={`on-black relative bg-black ${className ?? ""}`}>
      <video
        ref={video}
        className="size-full object-contain"
        muted={muted}
        controls={controls}
        playsInline
        autoPlay
        aria-label={t("Live TV")}
      />
      {loading && (
        <div className="absolute inset-0 grid place-items-center text-sm text-muted">
          {t("Tuning…")}
        </div>
      )}
    </div>
  );
}
