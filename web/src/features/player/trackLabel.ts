import type { MediaStream } from "@/api/types";
import { t } from "@/i18n";
import { trackLanguage } from "../browse/format";

/** What a track is listed as: its language, title, codec, channels, and Forced or SDH. */
export function trackLabel(
  s: Pick<MediaStream, "codec" | "language" | "title" | "channels" | "forced" | "hearingImpaired" | "languageDetected">,
) {
  return [
    trackLanguage(s),
    s.title,
    s.codec.toUpperCase(),
    s.channels ? `${s.channels > 2 ? `${s.channels - 1}.1` : t("Stereo")}` : "",
    s.forced ? t("Forced") : "",
    s.hearingImpaired ? t("SDH") : "",
  ]
    .filter(Boolean)
    .join(" · ");
}
