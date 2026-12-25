export type SiloType =
  "paddy" | "mill-paddy" | "dryer" | "cooker" | "boiler" | "rice" | "final-rice" | "godown";
export type SiloStatus = "filling" | "holding" | "drying" | "cooking" | "discharging";

export interface GraphicProps {
  id: string;
  type: SiloType;
  fill: number;
  className?: string;
}

export interface SiloCardProps {
  type: SiloType;
  name: string;
  batchId: string;
  variety: string;
  quantity: string;
  capacity: string;
  status: SiloStatus;
  fill: number;
}

export const TYPE_LABEL: Record<SiloType, string> = {
  paddy: "Paddy Silo",
  "mill-paddy": "Mill Paddy Silo",
  dryer: "Dryer",
  cooker: "Parboiling Cooker",
  boiler: "Boiler",
  rice: "Rice Silo",
  "final-rice": "Final Rice Silo",
  godown: "Godown",
};

export const GRAIN: Record<SiloType, { top: string; bottom: string }> = {
  paddy: { top: "var(--grain-paddy-light)", bottom: "var(--grain-paddy)" },
  "mill-paddy": { top: "var(--grain-paddy-light)", bottom: "var(--grain-paddy)" },
  dryer: { top: "var(--grain-hot-light)", bottom: "var(--grain-hot)" },
  cooker: { top: "var(--grain-hot-light)", bottom: "var(--grain-paddy)" },
  boiler: { top: "var(--grain-paddy-light)", bottom: "var(--grain-paddy)" },
  rice: { top: "var(--grain-rice-light)", bottom: "var(--grain-rice)" },
  "final-rice": { top: "var(--grain-rice-light)", bottom: "var(--grain-rice)" },
  godown: { top: "var(--grain-paddy-light)", bottom: "var(--grain-paddy)" },
};

export const clampFill = (fill: number) => Math.min(100, Math.max(0, fill));
