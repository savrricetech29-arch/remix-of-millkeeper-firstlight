import { Defs } from "../Defs";
import { clampFill, type GraphicProps } from "../types";
import { useLanguage } from "@/lib/language";

export function CookerGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  const { t } = useLanguage();
  const top = 44;
  const bottom = 160;
  const pct = clampFill(fill);
  const level = bottom - ((bottom - top) * pct) / 100;

  return (
    <svg
      viewBox="0 0 118 196"
      className={className ?? "h-[196px] w-[118px] shrink-0"}
      role="img"
      aria-label={t("Parboiling cooker at {pct}% capacity", { pct })}
    >
      <Defs id={id} type="cooker" />
      <ellipse cx="58" cy="188" rx="46" ry="8" fill={`url(#${id}-floor)`} />

      <path d="M30 140 L26 182" stroke="var(--metal-dark)" strokeWidth="5" strokeLinecap="round" />
      <path d="M86 140 L90 182" stroke="var(--metal-dark)" strokeWidth="5" strokeLinecap="round" />
      <line x1="27" y1="170" x2="89" y2="170" stroke="var(--metal-dark)" strokeWidth="3" />
      <line
        x1="30"
        y1="150"
        x2="86"
        y2="150"
        stroke="var(--metal-edge)"
        strokeWidth="2"
        opacity="0.7"
      />
      <rect x="20" y="181" width="14" height="5" rx="1.5" fill="var(--metal-edge)" />
      <rect x="82" y="181" width="14" height="5" rx="1.5" fill="var(--metal-edge)" />

      <g
        stroke="var(--cool-accent)"
        strokeWidth="2"
        fill="none"
        opacity="0.32"
        strokeLinecap="round"
      >
        <path d="M52 18 c-5 -6 5 -10 0 -16" />
        <path d="M64 22 c-5 -6 5 -10 0 -16" />
      </g>

      <rect
        x="52"
        y="14"
        width="12"
        height="12"
        rx="2"
        fill="var(--metal-mid)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect x="48" y="24" width="20" height="5" rx="1.5" fill="var(--metal-dark)" />

      <path
        d="M6 104 h12 v-32 h16"
        stroke="var(--metal-mid)"
        strokeWidth="7"
        fill="none"
        strokeLinecap="round"
      />
      <path
        d="M6 104 h12 v-32 h16"
        stroke="var(--metal-edge)"
        strokeWidth="1"
        fill="none"
        opacity="0.55"
      />
      <circle cx="18" cy="86" r="6" fill="none" stroke="var(--metal-light)" strokeWidth="2" />
      <line x1="12" y1="86" x2="24" y2="86" stroke="var(--metal-light)" strokeWidth="1.6" />
      <line x1="18" y1="80" x2="18" y2="92" stroke="var(--metal-light)" strokeWidth="1.6" />

      <path
        d="M92 132 h14 v-40"
        stroke="var(--metal-mid)"
        strokeWidth="5"
        fill="none"
        strokeLinecap="round"
      />
      <rect
        x="102"
        y="86"
        width="9"
        height="9"
        rx="2"
        fill="var(--metal-light)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />

      <path
        d="M24 40 h68 v82 L58 166 L24 122 Z"
        fill={`url(#${id}-metal)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.5"
      />

      <g clipPath={`url(#${id}-cclip)`}>
        <rect x="20" y={level} width="80" height={bottom - level + 6} fill={`url(#${id}-grain)`} />
        <ellipse cx="58" cy={level} rx="34" ry="5" fill="var(--grain-highlight)" opacity="0.3" />
        <rect x="20" y={level} width="16" height={bottom - level + 6} fill="oklch(0 0 0 / 0.2)" />
        <rect x="80" y={level} width="22" height={bottom - level + 6} fill="oklch(0 0 0 / 0.28)" />
        <g fill="var(--metal-highlight)" opacity="0.26">
          {Array.from({ length: 7 }).map((_, i) => (
            <circle key={i} cx={32 + i * 8} cy={level + 12 + (i % 3) * 12} r={1.6 + (i % 2)} />
          ))}
        </g>
        <rect x="26" y="40" width="7" height="126" fill="var(--metal-highlight)" opacity="0.2" />
        <rect x="42" y="40" width="3" height="126" fill="var(--metal-highlight)" opacity="0.28" />
      </g>

      <g stroke="var(--metal-edge)" strokeWidth="1.3" opacity="0.6">
        <line x1="24" y1="58" x2="92" y2="58" />
        <line x1="24" y1="82" x2="92" y2="82" />
        <line x1="24" y1="106" x2="92" y2="106" />
      </g>
      <g stroke="var(--metal-highlight)" strokeWidth="0.7" opacity="0.25">
        <line x1="24" y1="59.4" x2="92" y2="59.4" />
        <line x1="24" y1="83.4" x2="92" y2="83.4" />
        <line x1="24" y1="107.4" x2="92" y2="107.4" />
      </g>
    </svg>
  );
}
