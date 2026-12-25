import { Defs, LevelTicks, Seams } from "../Defs";
import { TYPE_LABEL, clampFill, type SiloType } from "../types";
import { useLanguage } from "@/lib/language";

export interface GrainBinOptions {
  spout?: boolean;
  vents?: boolean;
  ladder?: boolean;
  accessDoor?: boolean;
  gauge?: boolean;
  stencil?: string;
}

export function GrainBinGraphic({
  id,
  type,
  fill,
  options = {},
  className,
}: {
  id: string;
  type: SiloType;
  fill: number;
  options?: GrainBinOptions;
  className?: string;
}) {
  const { t } = useLanguage();
  const {
    spout = true,
    vents = true,
    ladder = true,
    accessDoor = true,
    gauge = true,
    stencil,
  } = options;

  const top = 24;
  const bottom = 176;
  const pct = clampFill(fill);
  const level = bottom - ((bottom - top) * pct) / 100;
  const halfW = level >= 150 ? Math.max(2, 39 * ((180 - level) / 30)) : 39;

  return (
    <svg
      viewBox="0 0 118 196"
      className={className ?? "h-[196px] w-[118px] shrink-0"}
      role="img"
      aria-label={t("{type} at {pct}% capacity", { type: t(TYPE_LABEL[type]), pct })}
    >
      <Defs id={id} type={type} />
      <ellipse cx="56" cy="190" rx="48" ry="7" fill={`url(#${id}-floor)`} />

      <path d="M20 150 L16 186" stroke="var(--metal-dark)" strokeWidth="5" strokeLinecap="round" />
      <path d="M90 150 L94 186" stroke="var(--metal-dark)" strokeWidth="5" strokeLinecap="round" />
      <path
        d="M20 158 L94 186 M90 158 L16 186"
        stroke="var(--metal-edge)"
        strokeWidth="1.6"
        opacity="0.55"
      />
      <line
        x1="17"
        y1="172"
        x2="93"
        y2="172"
        stroke="var(--metal-edge)"
        strokeWidth="2"
        opacity="0.6"
      />
      <rect x="10" y="185" width="14" height="5" rx="1.5" fill="var(--metal-edge)" />
      <rect x="86" y="185" width="14" height="5" rx="1.5" fill="var(--metal-edge)" />

      {spout && (
        <>
          <path d="M100 6 H60" stroke="var(--metal-mid)" strokeWidth="8" strokeLinecap="round" />
          <path d="M100 6 H60" stroke="var(--metal-edge)" strokeWidth="1" opacity="0.5" />
          <path d="M60 4 v8 l-6 4 h-4" stroke="var(--metal-dark)" strokeWidth="3" fill="none" />
        </>
      )}

      <path
        d="M16 150 L55 180 L94 150 Z"
        fill={`url(#${id}-cap)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.4"
      />
      <path
        d="M16 40 L55 12 L94 40 V150 L55 180 L16 150 Z"
        fill={`url(#${id}-metal)`}
        stroke="none"
      />

      <g clipPath={`url(#${id}-clip)`}>
        <rect x="10" y={level} width="98" height={bottom - level + 6} fill={`url(#${id}-grain)`} />
        <ellipse cx="55" cy={level} rx={halfW} ry={halfW / 8} fill={`url(#${id}-grain)`} />
        <ellipse
          cx="55"
          cy={level - 1.5}
          rx={halfW}
          ry={halfW / 9}
          fill="var(--grain-highlight)"
          opacity="0.45"
        />
        <rect x="10" y={level} width="18" height={bottom - level + 6} fill="oklch(0 0 0 / 0.22)" />
        <rect x="84" y={level} width="24" height={bottom - level + 6} fill="oklch(0 0 0 / 0.3)" />
      </g>

      <g clipPath={`url(#${id}-clip)`}>
        <Seams from={44} to={150} x1={16} x2={94} step={7} />
        {[24, 34, 45, 56, 67, 78, 88].map((x) => (
          <rect
            key={x}
            x={x}
            y="40"
            width="3"
            height="110"
            fill="var(--metal-dark)"
            opacity="0.45"
          />
        ))}
        {[24, 34, 45, 56, 67, 78, 88].map((x) => (
          <rect
            key={`h${x}`}
            x={x}
            y="40"
            width="1"
            height="110"
            fill="var(--metal-highlight)"
            opacity="0.35"
          />
        ))}
        <rect x="16" y="40" width="8" height="110" fill="var(--metal-highlight)" opacity="0.2" />
        <rect x="86" y="40" width="8" height="110" fill="oklch(0 0 0 / 0.25)" />
        {gauge && <LevelTicks x={20} top={40} bottom={150} />}
      </g>

      <path
        d="M16 40 L55 12 L94 40 Z"
        fill={`url(#${id}-cap)`}
        stroke="var(--metal-edge)"
        strokeWidth="1.3"
      />
      <g clipPath={`url(#${id}-roofclip)`} stroke="var(--metal-edge)" strokeWidth="1" opacity="0.5">
        <path d="M55 12 L24 40 M55 12 L38 40 M55 12 L55 40 M55 12 L72 40 M55 12 L86 40" />
      </g>
      <path d="M16 40 L55 12" stroke="var(--metal-highlight)" strokeWidth="1.4" opacity="0.5" />

      <ellipse
        cx="55"
        cy="12"
        rx="9"
        ry="3"
        fill="var(--metal-mid)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect
        x="49"
        y="3"
        width="12"
        height="8"
        rx="2"
        fill="var(--metal-light)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      {vents && (
        <>
          <ellipse
            cx="34"
            cy="30"
            rx="5"
            ry="2.4"
            fill="var(--metal-mid)"
            stroke="var(--metal-edge)"
            strokeWidth="0.9"
          />
          <ellipse
            cx="76"
            cy="30"
            rx="5"
            ry="2.4"
            fill="var(--metal-mid)"
            stroke="var(--metal-edge)"
            strokeWidth="0.9"
          />
        </>
      )}

      <rect x="14" y="38" width="82" height="5" rx="2" fill="var(--metal-dark)" />
      <rect x="14" y="146" width="82" height="6" rx="2" fill="var(--metal-dark)" />

      {accessDoor && (
        <>
          <rect
            x="60"
            y="112"
            width="17"
            height="26"
            rx="2"
            fill="var(--metal-dark)"
            stroke="var(--metal-edge)"
            strokeWidth="1"
          />
          <rect
            x="62"
            y="114"
            width="13"
            height="22"
            rx="1.5"
            fill="var(--metal-mid)"
            opacity="0.7"
          />
          <circle cx="74" cy="125" r="1.6" fill="var(--metal-light)" />
        </>
      )}

      {ladder && (
        <g stroke="var(--metal-edge)" strokeWidth="1.2" opacity="0.9" fill="none">
          <line x1="33" y1="42" x2="33" y2="150" />
          <line x1="43" y1="42" x2="43" y2="150" />
          {Array.from({ length: 11 }).map((_, i) => (
            <line key={i} x1="33" x2="43" y1={48 + i * 9.5} y2={48 + i * 9.5} />
          ))}
          <g opacity="0.5">
            {[60, 80, 100, 120].map((y) => (
              <path key={y} d={`M30 ${y} a8 8 0 0 1 16 0`} />
            ))}
            <line x1="30" y1="60" x2="30" y2="120" />
            <line x1="46" y1="60" x2="46" y2="120" />
          </g>
        </g>
      )}

      {stencil && (
        <text
          x="55"
          y="66"
          textAnchor="middle"
          fontSize="8"
          fontFamily="var(--font-mono)"
          letterSpacing="1"
          fill="var(--metal-edge)"
          opacity="0.65"
        >
          {stencil}
        </text>
      )}

      <path
        d="M16 40 V150 L55 180 L94 150 V40"
        fill="none"
        stroke="var(--metal-edge)"
        strokeWidth="1.5"
      />
      <rect
        x="46"
        y="178"
        width="19"
        height="8"
        rx="2"
        fill="var(--metal-dark)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <line
        x1="46"
        y1="182"
        x2="70"
        y2="182"
        stroke="var(--metal-light)"
        strokeWidth="1.4"
        opacity="0.8"
      />
    </svg>
  );
}
