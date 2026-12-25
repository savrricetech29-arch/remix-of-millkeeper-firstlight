import { GrainBinGraphic } from "./GrainBinGraphic";
import type { GraphicProps } from "../types";

export function RiceSiloGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  return (
    <GrainBinGraphic
      id={id}
      type="rice"
      fill={fill}
      className={className}
      options={{
        spout: true,
        vents: true,
        ladder: true,
        accessDoor: true,
        gauge: true,
        stencil: "RICE",
      }}
    />
  );
}
