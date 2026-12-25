import { useLanguage } from "@/lib/language";

export type CookerStatus = "cooking" | "holding" | "discharging";

export interface CookerGraphicProps {
  id: string;
  /** 0 - 100 */
  fill: number;
  status?: CookerStatus;
  className?: string;
}

const WATER = {
  top: "rgba(255, 214, 122, 0.95)",
  mid: "rgba(235, 134, 34, 0.92)",
  bottom: "rgba(168, 70, 20, 0.92)",
};

function CookerDefs({ id }: { id: string }) {
  return (
    <defs>
      <linearGradient id={`${id}-metal`} x1="0" y1="0" x2="1" y2="0">
        <stop offset="0%" stopColor="var(--metal-edge)" />
        <stop offset="22%" stopColor="var(--metal-dark)" />
        <stop offset="48%" stopColor="var(--metal-light)" />
        <stop offset="68%" stopColor="var(--metal-highlight)" />
        <stop offset="88%" stopColor="var(--metal-mid)" />
        <stop offset="100%" stopColor="var(--metal-edge)" />
      </linearGradient>
      <linearGradient id={`${id}-lid`} x1="0" y1="0" x2="1" y2="0">
        <stop offset="0%" stopColor="var(--metal-dark)" />
        <stop offset="50%" stopColor="var(--metal-light)" />
        <stop offset="100%" stopColor="var(--metal-dark)" />
      </linearGradient>
      <linearGradient id={`${id}-water`} x1="0" y1="0" x2="0" y2="1">
        <stop offset="0%" stopColor={WATER.top} />
        <stop offset="45%" stopColor={WATER.mid} />
        <stop offset="100%" stopColor={WATER.bottom} />
      </linearGradient>
      <radialGradient id={`${id}-floor`} cx="0.5" cy="0.5" r="0.5">
        <stop offset="0%" stopColor="oklch(0 0 0 / 0.45)" />
        <stop offset="100%" stopColor="oklch(0 0 0 / 0)" />
      </radialGradient>
      <clipPath id={`${id}-cclip`}>
        <rect x="28" y="86" width="62" height="48" rx="18" />
      </clipPath>
    </defs>
  );
}

export function CookerGraphic({ id, fill, status = "holding", className }: CookerGraphicProps) {
  const { t } = useLanguage();
  const clampedFill = Math.min(100, Math.max(0, fill));
  const top = 88;
  const bottom = 126;
  const level = bottom - ((bottom - top) * clampedFill) / 100;
  const statusLabel = status.charAt(0).toUpperCase() + status.slice(1);

  return (
    <div className={className}>
      <svg
        viewBox="0 0 118 196"
        className="h-[196px] w-[118px] shrink-0"
        role="img"
        aria-label={t("Parboiling cooker at {fill}% capacity, status {statusLabel}", {
          fill,
          statusLabel,
        })}
      >
        <CookerDefs id={id} />

        <ellipse cx="59" cy="188" rx="46" ry="8" fill={`url(#${id}-floor)`} />

        <path
          d="M35 158 L28 186"
          stroke="var(--metal-dark)"
          strokeWidth="6"
          strokeLinecap="round"
        />
        <path
          d="M81 158 L88 186"
          stroke="var(--metal-dark)"
          strokeWidth="6"
          strokeLinecap="round"
        />
        <line
          x1="32"
          y1="178"
          x2="91"
          y2="178"
          stroke="var(--metal-dark)"
          strokeWidth="5"
          strokeLinecap="round"
        />

        <path
          d="M29 74 C29 58 49 50 59 50 C69 50 89 58 89 74 Z"
          fill={`url(#${id}-lid)`}
          stroke="var(--metal-edge)"
          strokeWidth="2"
        />
        <path d="M31 74 H87" stroke="var(--metal-edge)" strokeWidth="1.5" />
        <circle
          cx="59"
          cy="50"
          r="7"
          fill="var(--metal-dark)"
          stroke="var(--metal-edge)"
          strokeWidth="1.5"
        />
        <path d="M59 44 L59 30" stroke="var(--metal-edge)" strokeWidth="2" strokeLinecap="round" />

        <path
          d="M48 42 C42 30 56 24 60 32"
          fill="none"
          stroke="rgba(233, 242, 247, 0.85)"
          strokeWidth="3"
          strokeLinecap="round"
          opacity="0.9"
        />
        <path
          d="M68 44 C62 32 74 26 72 34"
          fill="none"
          stroke="rgba(224, 236, 245, 0.75)"
          strokeWidth="3"
          strokeLinecap="round"
          opacity="0.75"
        />
        <path
          d="M56 50 C52 42 64 36 62 44"
          fill="none"
          stroke="rgba(205, 220, 232, 0.65)"
          strokeWidth="2.5"
          strokeLinecap="round"
          opacity="0.6"
        />

        <path d="M24 102 H38" stroke="var(--metal-dark)" strokeWidth="8" strokeLinecap="round" />
        <path d="M24 102 H38" stroke="var(--metal-edge)" strokeWidth="1.2" />
        <rect
          x="15"
          y="96"
          width="10"
          height="20"
          rx="4"
          fill="var(--metal-mid)"
          stroke="var(--metal-edge)"
          strokeWidth="1.2"
        />
        <circle cx="10" cy="104" r="3" fill="var(--metal-light)" />

        <path d="M94 92 H106" stroke="var(--metal-dark)" strokeWidth="7" strokeLinecap="round" />
        <path d="M94 92 H106" stroke="var(--metal-edge)" strokeWidth="1.2" />
        <circle cx="109" cy="92" r="3" fill="var(--metal-light)" />
        <circle
          cx="94"
          cy="92"
          r="5.5"
          fill="var(--metal-edge)"
          stroke="var(--metal-light)"
          strokeWidth="1"
        />
        <path
          d="M94 92 L97 88"
          stroke="var(--metal-highlight)"
          strokeWidth="1.4"
          strokeLinecap="round"
        />

        <rect
          x="24"
          y="86"
          width="70"
          height="54"
          rx="20"
          fill={`url(#${id}-metal)`}
          stroke="var(--metal-edge)"
          strokeWidth="1.8"
        />
        <ellipse cx="59" cy="86" rx="30" ry="8" fill="rgba(255,255,255,0.24)" />
        <path
          d="M24 86 C24 96 59 100 94 86"
          fill="none"
          stroke="var(--metal-edge)"
          strokeWidth="1.2"
          opacity="0.55"
        />
        <path
          d="M24 86 C24 94 59 98 94 86"
          fill="none"
          stroke="var(--metal-edge)"
          strokeWidth="1"
          opacity="0.35"
        />

        <g clipPath={`url(#${id}-cclip)`}>
          <rect
            x="30"
            y={level}
            width="56"
            height={bottom - level + 2}
            fill={`url(#${id}-water)`}
          />
          <ellipse cx="58" cy={level} rx="26" ry="5" fill="rgba(255,255,255,0.28)" />
          <path
            d="M36 114 C44 106 48 126 62 118 C72 112 82 126 92 118"
            fill="rgba(255,255,255,0.15)"
          />
          {Array.from({ length: 5 }).map((_, index) => (
            <circle
              key={index}
              cx={35 + index * 12}
              cy={Math.min(level + 16 + (index % 2) * 10, bottom - 6)}
              r="2"
              fill="rgba(255,255,255,0.22)"
            />
          ))}
        </g>

        <rect x="34" y="94" width="14" height="6" rx="3" fill="rgba(255,255,255,0.2)" />
        <rect x="70" y="106" width="18" height="6" rx="3" fill="rgba(255,255,255,0.16)" />

        <ellipse cx="59" cy="146" rx="30" ry="10" fill="var(--metal-dark)" opacity="0.85" />
        <rect
          x="45"
          y="142"
          width="28"
          height="14"
          rx="6"
          fill="var(--metal-dark)"
          stroke="var(--metal-edge)"
          strokeWidth="1.4"
        />
        <path d="M48 150 H72" stroke="var(--metal-light)" strokeWidth="2" strokeLinecap="round" />

        <line
          x1="42"
          y1="154"
          x2="36"
          y2="186"
          stroke="var(--metal-dark)"
          strokeWidth="6"
          strokeLinecap="round"
        />
        <line
          x1="75"
          y1="154"
          x2="81"
          y2="186"
          stroke="var(--metal-dark)"
          strokeWidth="6"
          strokeLinecap="round"
        />
        <line
          x1="38"
          y1="178"
          x2="80"
          y2="178"
          stroke="var(--metal-dark)"
          strokeWidth="4"
          strokeLinecap="round"
        />
      </svg>
      <div className="mt-2 rounded-2xl border border-border bg-slate-50 px-2 py-2 text-xs">
        <div className="uppercase tracking-wide text-muted-foreground">{t("Status")}</div>
        <div className="mt-1 font-semibold capitalize">{statusLabel}</div>
      </div>
    </div>
  );
}
