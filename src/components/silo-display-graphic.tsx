import type { SiloType } from "./silo/types";
import { GRAPHIC_REGISTRY } from "./silo/registry";

const TYPE_MAP: Record<string, SiloType> = {
  paddy_silo: "paddy",
  mill_paddy_silo: "mill-paddy",
  dryer: "dryer",
  cooker: "cooker",
  boiler: "boiler",
  rice_silo: "rice",
  final_rice_silo: "final-rice",
  godown: "godown",
};

export function SiloDisplayGraphic({
  type,
  fill,
  id,
  className,
}: {
  type: string;
  fill: number;
  id: string;
  className?: string;
}) {
  const normalizedType = String(type ?? "").toLowerCase();
  const graphicType = TYPE_MAP[normalizedType] ?? "paddy";
  const Graphic = GRAPHIC_REGISTRY[graphicType];

  return <Graphic id={id} fill={fill} className={className} />;
}
