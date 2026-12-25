import { Defs } from "../Defs";
import { TYPE_LABEL, clampFill, type GraphicProps } from "../types";
import { useLanguage } from "@/lib/language";

// A godown is a warehouse, not a bin: a pitched-roof shed whose open bay shows the
// stacked bags rising with how full it is.
export function GodownGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  const { t } = useLanguage();
  const pct = clampFill(fill);
  const bayTop = 92;
  const bayBottom = 182;
  const level = bayBottom - ((bayBottom - bayTop) * pct) / 100;
  const bagHeight = 10;
  const bagWidth = 19;
  const rows = [];
  for (let row = 0; row * bagHeight < bayBottom - bayTop; row += 1) {
    const y = bayBottom - (row + 1) * bagHeight;
    const shift = row % 2 === 0 ? 0 : -bagWidth / 2;
    for (let x = 22 + shift; x < 98; x += bagWidth) {
      rows.push(
        <rect
          key={`${row}-${x}`}
          x={x + 0.6}
          y={y + 0.6}
          width={bagWidth - 1.2}
          height={bagHeight - 1.2}
          rx="3"
          fill={`url(#${id}-grain)`}
          stroke="oklch(0 0 0 / 0.28)"
          strokeWidth="0.7"
        />,
      );
    }
  }

  return (
    <svg
      viewBox="0 0 118 196"
      className={className ?? "h-[196px] w-[118px] shrink-0"}
      role="img"
      aria-label={t("{type} at {pct}% capacity", { type: t(TYPE_LABEL.godown), pct })}
    >
      <Defs id={id} type="godown" />
      <defs>
        <clipPath id={`${id}-bay`}>
          <rect x="22" y={bayTop} width="74" height={bayBottom - bayTop} />
        </clipPath>
        <clipPath id={`${id}-stack`}>
          <rect x="22" y={level} width="74" height={Math.max(0, bayBottom - level)} />
        </clipPath>
      </defs>
      <ellipse cx="59" cy="189" rx="54" ry="6" fill={`url(#${id}-floor)`} />

      {/* Walls */}
      <rect x="8" y="70" width="102" height="116" fill={`url(#${id}-metal)`} />
      {Array.from({ length: 16 }, (_, index) => (
        <line
          key={index}
          x1={11 + index * 6.4}
          x2={11 + index * 6.4}
          y1="71"
          y2="185"
          stroke="var(--metal-edge)"
          strokeWidth="0.8"
          opacity="0.35"
        />
      ))}
      <rect x="6" y="184" width="106" height="5" rx="1.5" fill="var(--metal-edge)" />

      {/* Roof */}
      <path d="M2 72 L59 30 L116 72 L110 76 L59 39 L8 76 Z" fill="var(--metal-edge)" />
      <path d="M8 76 L59 39 L110 76 Z" fill={`url(#${id}-cap)`} />
      <path d="M59 39 V76" stroke="var(--metal-edge)" strokeWidth="1" opacity="0.4" />
      <circle
        cx="59"
        cy="60"
        r="6.5"
        fill="var(--metal-dark)"
        stroke="var(--metal-edge)"
        strokeWidth="1.2"
      />
      <path
        d="M53.5 60 H64.5 M59 54.5 V65.5"
        stroke="var(--metal-highlight)"
        strokeWidth="1"
        opacity="0.7"
      />
      <rect x="55" y="24" width="8" height="8" rx="1.5" fill="var(--metal-dark)" />

      {/* Open bay with the stacked bags */}
      <rect
        x="20"
        y={bayTop - 2}
        width="78"
        height={bayBottom - bayTop + 4}
        fill="var(--metal-edge)"
      />
      <rect x="22" y={bayTop} width="74" height={bayBottom - bayTop} fill="oklch(0.2 0.01 250)" />
      <g clipPath={`url(#${id}-bay)`}>
        <g clipPath={`url(#${id}-stack)`}>{rows}</g>
        {pct > 0 && pct < 100 && (
          <line
            x1="22"
            x2="96"
            y1={level}
            y2={level}
            stroke="oklch(1 0 0 / 0.35)"
            strokeWidth="1"
          />
        )}
      </g>
      {/* Rolled-up shutter */}
      <rect x="19" y={bayTop - 8} width="80" height="8" rx="2" fill="var(--metal-dark)" />
      <line
        x1="21"
        x2="97"
        y1={bayTop - 5.5}
        y2={bayTop - 5.5}
        stroke="var(--metal-highlight)"
        strokeWidth="0.8"
        opacity="0.5"
      />
      <line
        x1="21"
        x2="97"
        y1={bayTop - 2.8}
        y2={bayTop - 2.8}
        stroke="var(--metal-highlight)"
        strokeWidth="0.8"
        opacity="0.4"
      />

      {/* Level marks beside the bay */}
      {[25, 50, 75].map((mark) => {
        const y = bayBottom - ((bayBottom - bayTop) * mark) / 100;
        return (
          <line
            key={mark}
            x1="100"
            x2="105"
            y1={y}
            y2={y}
            stroke="var(--metal-edge)"
            strokeWidth="1.2"
            opacity="0.7"
          />
        );
      })}
      <text
        x="59"
        y="82.5"
        textAnchor="middle"
        fontSize="6.5"
        fontWeight="700"
        letterSpacing="1.2"
        fill="var(--metal-edge)"
        opacity="0.75"
      >
        GODOWN
      </text>
    </svg>
  );
}
