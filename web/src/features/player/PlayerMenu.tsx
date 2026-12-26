import { clsx } from "clsx";
import type { ReactNode } from "react";

// The rows of the video players' menus, over the picture.

export function MenuHeading({ children }: { children: ReactNode }) {
  return (
    <div className="px-3 pt-2 pb-1 text-[11px] font-semibold tracking-wider text-white/50 uppercase">
      {children}
    </div>
  );
}

export function MenuItem({
  active,
  onClick,
  children,
}: {
  active?: boolean;
  onClick: () => void;
  children: ReactNode;
}) {
  return (
    <button
      onClick={onClick}
      className={clsx(
        "flex w-full items-center rounded px-3 py-2 text-left hover:bg-white/10",
        active && "text-accent",
      )}
    >
      <span
        className={clsx(
          "mr-2 size-1.5 shrink-0 rounded-full",
          active ? "bg-accent" : "bg-transparent",
        )}
      />
      <span className="min-w-0 flex-1 truncate">{children}</span>
    </button>
  );
}
