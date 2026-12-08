import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { RouterProvider } from "@tanstack/react-router";
import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { ApiError } from "./api/client";
import { router } from "./app/router";
import { AppearanceSync } from "./features/appearance/AppearanceSync";
import { initialLanguage, setLanguage } from "./i18n";
import { LanguageRoot } from "./i18n/LanguageRoot";
import { AuthProvider } from "./lib/auth";
import "./index.css";

const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      retry: (count, err) => !(err instanceof ApiError && err.status < 500) && count < 2,
      refetchOnWindowFocus: false,
    },
  },
});

// The text in the language last used here (or the device's) loads before the first render.
const stored = localStorage.getItem("marquee.language");
void setLanguage(stored ? initialLanguage() : null).finally(() =>
  createRoot(document.getElementById("root")!).render(
    <StrictMode>
      <QueryClientProvider client={queryClient}>
        <AppearanceSync />
        <AuthProvider>
          <LanguageRoot>
            <RouterProvider router={router} />
          </LanguageRoot>
        </AuthProvider>
      </QueryClientProvider>
    </StrictMode>,
  ),
);
