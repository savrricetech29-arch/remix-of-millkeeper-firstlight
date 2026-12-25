import type { ComponentType } from "react";
import { BoilerGraphic } from "./graphics/BoilerGraphic";
import { CookerGraphic } from "./graphics/CookerGraphic";
import { DryerGraphic } from "./graphics/DryerGraphic";
import { GodownGraphic } from "./graphics/GodownGraphic";
import { FinalRiceSiloGraphic } from "./graphics/FinalRiceSiloGraphic";
import { MillPaddySiloGraphic } from "./graphics/MillPaddySiloGraphic";
import { PaddySiloGraphic } from "./graphics/PaddySiloGraphic";
import { RiceSiloGraphic } from "./graphics/RiceSiloGraphic";
import type { SiloType } from "./types";

export type UnitGraphic = ComponentType<{ id: string; fill: number; className?: string }>;

export const GRAPHIC_REGISTRY: Record<SiloType, UnitGraphic> = {
  paddy: PaddySiloGraphic,
  "mill-paddy": MillPaddySiloGraphic,
  dryer: DryerGraphic,
  cooker: CookerGraphic,
  boiler: BoilerGraphic,
  rice: RiceSiloGraphic,
  "final-rice": FinalRiceSiloGraphic,
  godown: GodownGraphic,
};
