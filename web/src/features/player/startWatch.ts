/** How long a stream may take to start before it counts as failed. */
export const START_LIMIT_MS = 20_000;

/**
 * Watches a stream that's been told to play, and calls `failed` if it hasn't started within
 * 20 seconds of the page being in view.
 *
 * Safari doesn't load a new video in a tab that isn't showing: no request, no error, until the
 * tab is back in front (Up Next starting an episode while another tab is open, say). That isn't
 * a failure, so when a hidden page's video hasn't even begun to load, `held` is called instead
 * once the page is showing again, to start afresh: the server ends a session nobody asks
 * anything of. A timer that fires long after it was due (the computer slept) starts over.
 */
export function watchStart(
  video: HTMLVideoElement,
  on: { started: () => boolean; held: () => void; failed: () => void },
): () => void {
  let timer: number | undefined;
  let loading = false;
  let waiting = false; // hidden past the limit with nothing loaded
  let due = 0;
  const arm = () => {
    window.clearTimeout(timer);
    due = Date.now() + START_LIMIT_MS;
    timer = window.setTimeout(check, START_LIMIT_MS);
  };
  const check = () => {
    if (on.started()) return;
    if (document.hidden && !loading) waiting = true;
    else if (Date.now() - due > 5_000) arm();
    else on.failed();
  };
  const onLoad = () => {
    loading = true;
  };
  const onVisible = () => {
    if (document.hidden || on.started()) return;
    if (waiting) {
      waiting = false;
      on.held();
    } else arm();
  };
  video.addEventListener("loadstart", onLoad);
  document.addEventListener("visibilitychange", onVisible);
  arm();
  return () => {
    window.clearTimeout(timer);
    video.removeEventListener("loadstart", onLoad);
    document.removeEventListener("visibilitychange", onVisible);
  };
}
