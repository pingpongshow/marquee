import { useQuery } from "@tanstack/react-query";
import { useEffect, useRef } from "react";
import type { components } from "@/api/schema.gen";
import { toast } from "@/components/Toast";
import { languageName, t } from "@/i18n";
import { toastResult, useIsAdmin } from "../livetv/VodSaves";
import { useSaveVod, vodMovieQuery } from "../livetv/vodApi";

type PlaybackSession = components["schemas"]["PlaybackSession"];

/**
 * When a film plays its copy on demand in place of the library's, which has no audio in the
 * person's language (LIVE-6), says so once, with a button that saves that copy beside the
 * library's as another version for those who may save films on demand.
 */
export function useStandInNotice(sess: PlaybackSession | null) {
  const movieId = sess?.vodMovieId;
  const movie = useQuery({ ...vodMovieQuery(movieId ?? 0), enabled: !!movieId });
  const admin = useIsAdmin();
  const save = useSaveVod();
  const told = useRef<number | null>(null);
  const settled = !movie.isLoading;
  useEffect(() => {
    if (!movieId || told.current === movieId || !settled) return;
    told.current = movieId;
    const lang = sess?.vodAudioLanguage;
    const name = lang ? languageName(lang) : "";
    const message = name
      ? t("Playing the copy on demand: the library's copy has no {language} audio.", { language: name })
      : t("Playing the copy on demand in place of the library's.");
    const canSave = !!lang && !!movie.data?.canSave;
    toast(message, {
      ms: 10_000,
      action: canSave
        ? {
            label: t("Save {language} version", { language: name }),
            onClick: () =>
              save.mutate(
                { movieId, language: lang },
                { onSuccess: (r) => toastResult(r, admin), onError: (e) => toast(e.message, { tone: "error" }) },
              ),
          }
        : undefined,
    });
  }, [movieId, settled, sess?.vodAudioLanguage, movie.data?.canSave, admin, save]);
}
