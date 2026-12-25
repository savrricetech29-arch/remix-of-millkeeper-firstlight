import { GrainBinGraphic } from "./GrainBinGraphic";
import type { GraphicProps } from "../types";

export function FinalRiceSiloGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  return (
    <GrainBinGraphic
      id={id}
      type="final-rice"
      fill={fill}
      className={className}
      options={{
        spout: true,
        vents: false,
        ladder: true,
        accessDoor: true,
        gauge: true,
        stencil: "FINAL",
      }}
    />
  );
}
