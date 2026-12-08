import { useQuery } from "@tanstack/react-query";
import { Fragment, useEffect, useSyncExternalStore, type ReactNode } from "react";
import { meQuery } from "@/api/queries";
import { language, setLanguage, subscribeLanguage } from ".";

/** Renders the app afresh in a new language when it changes (USER-24). */
export function LanguageRoot({ children }: { children: ReactNode }) {
  const lang = useSyncExternalStore(subscribeLanguage, language);
  return <Fragment key={lang}>{children}</Fragment>;
}

/** Shows the app in the signed-in person's language (preferences.language). */
export function LanguageSync() {
  const me = useQuery(meQuery);
  const signedIn = !!me.data;
  const choice = me.data?.preferences?.language;
  useEffect(() => {
    if (signedIn) void setLanguage(choice);
  }, [signedIn, choice]);
  return null;
}
