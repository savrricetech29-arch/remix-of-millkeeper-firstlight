import { Defs } from "../Defs";
import { clampFill, type GraphicProps } from "../types";
import { useLanguage } from "@/lib/language";

const TANK = "M22 54 Q22 30 58 30 Q94 30 94 54 V136 Q94 150 80 150 H36 Q22 150 22 136 Z";

/** A closed, round-topped tank over a firebox, with a chimney, pressure gauge and water sight glass. */
export function BoilerGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  const { t } = useLanguage();
  const top = 38;
  const bottom = 148;
  const pct = clampFill(fill);
  const level = bottom - ((bottom - top) * pct) / 100;
  const glassTop = 62;
  const glassBottom = 128;
  const glassLevel = glassBottom - ((glassBottom - glassTop) * pct) / 100;

  return (
    <svg
      viewBox="0 0 118 196"
      className={className ?? "h-[196px] w-[118px] shrink-0"}
      role="img"
      aria-label={t("Boiler at {pct}% capacity", { pct })}
    >
      <Defs id={id} type="boiler" />
      <defs>
        <clipPath id={`${id}-bclip`}>
          <path d={TANK} />
        </clipPath>
      </defs>
      <ellipse cx="58" cy="188" rx="46" ry="8" fill={`url(#${id}-floor)`} />

      {/* chimney */}
      <rect
        x="72"
        y="10"
        width="11"
        height="26"
        fill={`url(#${id}-metal)`}
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect x="69" y="7" width="17" height="5" rx="1.5" fill="var(--metal-dark)" />
      <g stroke="var(--metal-mid)" strokeWidth="2" fill="none" opacity="0.4" strokeLinecap="round">
        <path d="M77 4 c-4 -3 4 -5 0 -8" />
      </g>

      {/* pressure gauge */}
      <rect x="38" y="20" width="4" height="13" fill="var(--metal-mid)" />
      <circle
        cx="40"
        cy="15"
        r="8"
        fill="var(--metal-highlight)"
        stroke="var(--metal-edge)"
        strokeWidth="1.5"
      />
      <line
        x1="40"
        y1="15"
        x2="45"
        y2="11"
        stroke="var(--grain-hot)"
        strokeWidth="1.6"
        strokeLinecap="round"
      />
      <circle cx="40" cy="15" r="1.4" fill="var(--metal-edge)" />

      {/* firebox */}
      <rect
        x="26"
        y="148"
        width="64"
        height="34"
        rx="3"
        fill="var(--metal-dark)"
        stroke="var(--metal-edge)"
        strokeWidth="1.5"
      />
      <rect
        x="40"
        y="156"
        width="36"
        height="20"
        rx="3"
        fill="oklch(0.2 0.02 40)"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <g>
        <path
          d="M46 176 q-2 -9 4 -14 q1 6 5 7 q-1 -7 5 -11 q0 8 5 10 q3 3 5 8 Z"
          fill="var(--grain-hot)"
        />
        <path d="M51 176 q0 -5 4 -8 q1 4 4 5 q1 -3 4 -5 q1 4 2 8 Z" fill="var(--grain-hot-light)" />
      </g>
      <rect x="22" y="181" width="72" height="5" rx="1.5" fill="var(--metal-edge)" />

      {/* feed pipe */}
      <path
        d="M4 112 h18"
        stroke="var(--metal-mid)"
        strokeWidth="6"
        fill="none"
        strokeLinecap="round"
      />
      <circle cx="12" cy="112" r="5" fill="none" stroke="var(--metal-light)" strokeWidth="2" />
      <line x1="12" y1="104" x2="12" y2="120" stroke="var(--metal-light)" strokeWidth="1.6" />

      {/* tank */}
      <path d={TANK} fill={`url(#${id}-metal)`} stroke="var(--metal-edge)" strokeWidth="1.5" />
      <g clipPath={`url(#${id}-bclip)`}>
        <rect x="20" y={level} width="78" height={bottom - level + 6} fill={`url(#${id}-grain)`} />
        <rect
          x="20"
          y={level}
          width="78"
          height={bottom - level + 6}
          fill="var(--cool-accent)"
          opacity="0.38"
        />
        <ellipse cx="58" cy={level} rx="36" ry="4" fill="var(--metal-highlight)" opacity="0.35" />
        <rect x="20" y={level} width="14" height={bottom - level + 6} fill="oklch(0 0 0 / 0.2)" />
        <rect x="82" y={level} width="16" height={bottom - level + 6} fill="oklch(0 0 0 / 0.28)" />
        <g fill="none" stroke="var(--metal-highlight)" strokeWidth="1" opacity="0.6">
          {Array.from({ length: 8 }).map((_, i) => (
            <circle
              key={i}
              cx={30 + i * 8}
              cy={level + 10 + (i % 4) * 11}
              r={1.4 + (i % 3) * 0.8}
            />
          ))}
        </g>
        <rect x="27" y="30" width="6" height="120" fill="var(--metal-highlight)" opacity="0.2" />
        <rect x="41" y="30" width="3" height="120" fill="var(--metal-highlight)" opacity="0.28" />
      </g>

      {/* bands and rivets */}
      <g stroke="var(--metal-edge)" strokeWidth="2.2" opacity="0.65">
        <line x1="22" y1="58" x2="94" y2="58" />
        <line x1="22" y1="132" x2="94" y2="132" />
      </g>
      <g fill="var(--metal-highlight)" opacity="0.55">
        {Array.from({ length: 8 }).map((_, i) => (
          <g key={i}>
            <circle cx={27 + i * 9} cy="58" r="1" />
            <circle cx={27 + i * 9} cy="132" r="1" />
          </g>
        ))}
      </g>

      {/* water sight glass */}
      <path
        d="M94 62 h10 M94 128 h10"
        stroke="var(--metal-mid)"
        strokeWidth="4"
        strokeLinecap="round"
      />
      <rect
        x="101"
        y={glassTop}
        width="6"
        height={glassBottom - glassTop}
        rx="3"
        fill="var(--metal-highlight)"
        opacity="0.5"
        stroke="var(--metal-edge)"
        strokeWidth="1"
      />
      <rect
        x="102"
        y={glassLevel}
        width="4"
        height={glassBottom - glassLevel}
        rx="2"
        fill="var(--cool-accent)"
      />
    </svg>
  );
}
