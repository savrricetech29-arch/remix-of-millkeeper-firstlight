import { GRAIN, type SiloType } from "./types";

export function Defs({ id, type }: { id: string; type: SiloType }) {
  const grain = GRAIN[type];
  return (
    <defs>
      <linearGradient id={`${id}-metal`} x1="0" y1="0" x2="1" y2="0">
        <stop offset="0%" stopColor="var(--metal-edge)" />
        <stop offset="8%" stopColor="var(--metal-dark)" />
        <stop offset="26%" stopColor="var(--metal-light)" />
        <stop offset="40%" stopColor="var(--metal-highlight)" />
        <stop offset="56%" stopColor="var(--metal-mid)" />
        <stop offset="82%" stopColor="var(--metal-dark)" />
        <stop offset="100%" stopColor="var(--metal-edge)" />
      </linearGradient>
      <linearGradient id={`${id}-cap`} x1="0" y1="0" x2="1" y2="0.4">
        <stop offset="0%" stopColor="var(--metal-mid)" />
        <stop offset="35%" stopColor="var(--metal-highlight)" />
        <stop offset="100%" stopColor="var(--metal-dark)" />
      </linearGradient>
      <linearGradient id={`${id}-grain`} x1="0" y1="0" x2="0" y2="1">
        <stop offset="0%" stopColor={grain.top} />
        <stop offset="100%" stopColor={grain.bottom} />
      </linearGradient>
      <radialGradient id={`${id}-floor`} cx="0.5" cy="0.5" r="0.5">
        <stop offset="0%" stopColor="oklch(0 0 0 / 0.55)" />
        <stop offset="100%" stopColor="oklch(0 0 0 / 0)" />
      </radialGradient>
      <clipPath id={`${id}-clip`}>
        <path d="M16 40 L55 12 L94 40 V150 L55 180 L16 150 Z" />
      </clipPath>
      <clipPath id={`${id}-roofclip`}>
        <path d="M16 40 L55 12 L94 40 Z" />
      </clipPath>
      <clipPath id={`${id}-dclip`}>
        <path d="M20 26 H88 V134 L66 156 H50 L20 134 Z" />
      </clipPath>
      <clipPath id={`${id}-cclip`}>
        <path d="M24 40 h68 v82 L58 166 L24 122 Z" />
      </clipPath>
    </defs>
  );
}

export function Seams({
  from,
  to,
  x1,
  x2,
  step = 11,
}: {
  from: number;
  to: number;
  x1: number;
  x2: number;
  step?: number;
}) {
  const rows = [];
  for (let y = from; y < to; y += step) {
    rows.push(
      <g key={y}>
        <line
          x1={x1}
          x2={x2}
          y1={y}
          y2={y}
          stroke="var(--metal-edge)"
          strokeWidth="1.1"
          opacity="0.5"
        />
        <line
          x1={x1}
          x2={x2}
          y1={y + 1.2}
          y2={y + 1.2}
          stroke="var(--metal-highlight)"
          strokeWidth="0.8"
          opacity="0.3"
        />
      </g>,
    );
  }
  return <g>{rows}</g>;
}

export function LevelTicks({ x, top, bottom }: { x: number; top: number; bottom: number }) {
  return (
    <g>
      {[0, 25, 50, 75, 100].map((p) => {
        const y = bottom - ((bottom - top) * p) / 100;
        return (
          <line
            key={p}
            x1={x}
            x2={x + (p % 50 === 0 ? 9 : 5)}
            y1={y}
            y2={y}
            stroke="var(--metal-mid)"
            strokeWidth="1.2"
            opacity="0.7"
          />
        );
      })}
      <line
        x1={x}
        x2={x}
        y1={top}
        y2={bottom}
        stroke="var(--metal-mid)"
        strokeWidth="1"
        opacity="0.4"
      />
    </g>
  );
}
