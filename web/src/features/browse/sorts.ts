import type { operations } from "@/api/schema.gen";
import { tk } from "@/i18n";

export type LibrarySort = NonNullable<NonNullable<operations["listLibraryItems"]["parameters"]["query"]>["sort"]>;

/** Library sorts, also usable by smart collections (META-7). */
/** `personal` sorts (the person's own rating) are for library grids only, not smart collections. */
export const sortOptions: { value: LibrarySort; label: string; video?: boolean; personal?: boolean }[] = [
  { value: "title", label: tk("Title") },
  { value: "-added", label: tk("Date added") },
  { value: "-released", label: tk("Release date") },
  { value: "-year", label: tk("Year (newest)") },
  { value: "year", label: tk("Year (oldest)") },
  { value: "-rating", label: tk("Rating") },
  { value: "-myRating", label: tk("My rating"), personal: true },
  { value: "-favorited", label: tk("Date favourited"), personal: true },
  { value: "-viewed", label: tk("Last watched") },
  { value: "-duration", label: tk("Duration"), video: true },
  { value: "random", label: tk("Random") },
];
