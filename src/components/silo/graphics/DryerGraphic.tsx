import { Defs } from "../Defs";
import { clampFill, type GraphicProps } from "../types";
import { useLanguage } from "@/lib/language";

export function DryerGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  const { t } = useLanguage();
  const top = 30;
  const bottom = 150;
  const pct = clampFill(fill);
  const level = bottom - ((bottom - top) * pct) / 100;
  const body = "M20 26 H88 V134 L66 156 H50 L20 134 Z";

  return (
    <svg
      viewBox="0 0 118 196"
      className={className ?? "h-[196px] w-[118px] shrink-0"}
      role="img"
      aria-label={t("Dryer at {pct}% capacity", { pct })}
    >
      <Defs id={id} type="dryer" />
      <ellipse cx="58" cy="188" rx="48" ry="8" fill={`url(#${id}-floor)`} />

      <g
        stroke="var(--metal-light)"
        strokeWidth="2"
        fill="none"
        opacity="0.18"
        strokeLinecap="round"
      >
        <path d="M100 24 c-5 -6 5 -9 0 -15" />
      </g>

      <rect
        x="95"
        y="22"
        width="11"
        height="96"
        fill="var(--metal-mid)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect x="93" y="20" width="15" height="5" rx="1.5" fill="var(--metal-dark)" />
      <rect
        x="88"
        y="118"
        width="24"
        height="34"
        rx="3"
        fill={`url(#${id}-cap)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.3"
      />
      <rect x="92" y="130" width="16" height="12" rx="2" fill="var(--heat-glow)" opacity="0.9" />
      <rect
        x="94"
        y="133"
        width="12"
        height="2"
        rx="1"
        fill="var(--grain-highlight)"
        opacity="0.75"
      />
      <line
        x1="88"
        y1="126"
        x2="112"
        y2="126"
        stroke="var(--metal-edge)"
        strokeWidth="1"
        opacity="0.7"
      />
      <path d="M88 112 H74" stroke="var(--metal-mid)" strokeWidth="9" strokeLinecap="butt" />
      <path d="M88 112 H74" stroke="var(--metal-edge)" strokeWidth="1" opacity="0.5" />

      <circle
        cx="12"
        cy="106"
        r="11"
        fill={`url(#${id}-cap)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.3"
      />
      <circle cx="12" cy="106" r="5" fill="var(--metal-dark)" />
      <g stroke="var(--metal-light)" strokeWidth="1.3" opacity="0.75">
        <path d="M12 97 v5 M12 110 v5 M3 106 h5 M16 106 h5" />
      </g>
      <path
        d="M20 100 h6 v12 h-6"
        fill="var(--metal-mid)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect x="4" y="118" width="16" height="7" rx="2" fill="var(--metal-dark)" />

      <path
        d="M6 34 h10 v56 H6 Z"
        fill="var(--metal-mid)"
        stroke="var(--metal-edge)"
        strokeWidth="1.1"
      />
      <g stroke="var(--metal-edge)" strokeWidth="0.9" opacity="0.55">
        {Array.from({ length: 6 }).map((_, i) => (
          <line key={i} x1="6" x2="16" y1={42 + i * 9} y2={42 + i * 9} />
        ))}
      </g>
      <path
        d="M6 34 L6 22 H34"
        stroke="var(--metal-mid)"
        strokeWidth="7"
        fill="none"
        strokeLinejoin="round"
      />

      <path
        d="M16 26 L28 12 H80 L92 26 Z"
        fill={`url(#${id}-cap)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.4"
      />
      <rect
        x="46"
        y="5"
        width="18"
        height="8"
        rx="2"
        fill="var(--metal-mid)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <line
        x1="28"
        y1="19"
        x2="80"
        y2="19"
        stroke="var(--metal-edge)"
        strokeWidth="1"
        opacity="0.6"
      />

      <path d={body} fill={`url(#${id}-metal)`} stroke="var(--metal-edge)" strokeWidth="1.5" />

      <g clipPath={`url(#${id}-dclip)`}>
        <rect x="18" y={level} width="72" height={bottom - level + 10} fill={`url(#${id}-grain)`} />
        <rect x="18" y={level} width="10" height={bottom - level + 10} fill="oklch(0 0 0 / 0.22)" />
        <rect x="78" y={level} width="12" height={bottom - level + 10} fill="oklch(0 0 0 / 0.28)" />
        <rect x="18" y={level} width="72" height="2" fill="var(--grain-highlight)" opacity="0.35" />
        <g fill="var(--metal-dark)" opacity="0.55">
          {Array.from({ length: 6 }).map((_, r) =>
            Array.from({ length: 4 }).map((_, c) => {
              const x = 26 + c * 16 + (r % 2 ? 8 : 0);
              const y = 48 + r * 15;
              return (
                <path
                  key={`${r}-${c}`}
                  d={`M${x - 6} ${y + 5} L${x} ${y - 3} L${x + 6} ${y + 5} Z`}
                />
              );
            }),
          )}
        </g>
        <g stroke="var(--metal-highlight)" strokeWidth="0.8" fill="none" opacity="0.25">
          {Array.from({ length: 6 }).map((_, r) =>
            Array.from({ length: 4 }).map((_, c) => {
              const x = 26 + c * 16 + (r % 2 ? 8 : 0);
              const y = 48 + r * 15;
              return (
                <path
                  key={`h${r}-${c}`}
                  d={`M${x - 6} ${y + 5} L${x} ${y - 3} L${x + 6} ${y + 5}`}
                />
              );
            }),
          )}
        </g>
        <rect x="20" y="26" width="8" height="130" fill="var(--metal-highlight)" opacity="0.16" />
      </g>

      <g stroke="var(--metal-edge)" strokeWidth="1" opacity="0.65">
        <line x1="20" y1="42" x2="88" y2="42" />
        <line x1="20" y1="88" x2="88" y2="88" />
        <line x1="20" y1="134" x2="88" y2="134" />
      </g>
      <path d={body} fill="none" stroke="var(--metal-edge)" strokeWidth="1.5" />

      <rect x="60" y="52" width="20" height="15" rx="2" fill="var(--metal-edge)" opacity="0.75" />
      <rect
        x="62"
        y="54"
        width="16"
        height="11"
        rx="1.5"
        fill="var(--grain-hot-light)"
        opacity="0.65"
      />

      <g stroke="var(--metal-light)" strokeWidth="1.1" opacity="0.65">
        <line x1="82" y1="30" x2="82" y2="130" />
        <line x1="88" y1="30" x2="88" y2="130" />
        {Array.from({ length: 10 }).map((_, i) => (
          <line key={i} x1="82" x2="88" y1={36 + i * 10} y2={36 + i * 10} />
        ))}
      </g>

      <rect
        x="46"
        y="154"
        width="24"
        height="8"
        rx="2"
        fill="var(--metal-dark)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect
        x="26"
        y="162"
        width="66"
        height="11"
        rx="5.5"
        fill={`url(#${id}-cap)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.2"
      />
      <g stroke="var(--metal-light)" strokeWidth="1.1" fill="none" opacity="0.55">
        {Array.from({ length: 6 }).map((_, i) => (
          <path key={i} d={`M${32 + i * 10} 163 q5 4.5 0 9`} />
        ))}
      </g>

      <path d="M30 173 L24 184" stroke="var(--metal-dark)" strokeWidth="5" strokeLinecap="round" />
      <path d="M88 173 L94 184" stroke="var(--metal-dark)" strokeWidth="5" strokeLinecap="round" />
      <rect x="18" y="183" width="14" height="5" rx="1.5" fill="var(--metal-edge)" />
      <rect x="86" y="183" width="14" height="5" rx="1.5" fill="var(--metal-edge)" />
    </svg>
  );
}
