import { GrainBinGraphic } from "./GrainBinGraphic";
import type { GraphicProps } from "../types";

export function MillPaddySiloGraphic({ id, fill, className }: Omit<GraphicProps, "type">) {
  return (
    <GrainBinGraphic
      id={id}
      type="mill-paddy"
      fill={fill}
      className={className}
      options={{
        spout: true,
        vents: false,
        ladder: true,
        accessDoor: true,
        gauge: true,
        stencil: "MILL",
      }}
    />
  );
}
