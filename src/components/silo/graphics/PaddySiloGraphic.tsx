import { GrainBinGraphic } from "./GrainBinGraphic";
import type { GraphicProps } from "../types";

export function PaddySiloGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  return (
    <GrainBinGraphic
      id={id}
      type="paddy"
      fill={fill}
      className={className}
      options={{
        spout: true,
        vents: true,
        ladder: true,
        accessDoor: true,
        gauge: true,
        stencil: "PADDY",
      }}
    />
  );
}
