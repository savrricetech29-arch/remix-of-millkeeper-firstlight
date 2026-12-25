import type { MillProcess } from "@/lib/processes";

const starter = (
  key: string,
  name: string,
  sortOrder: number,
  aliases: string[] = [],
): MillProcess => ({
  key,
  name,
  sortOrder,
  active: true,
  aliases,
  route: [],
  routeTimes: [],
  firstDryOptional: false,
});

/** The list a mill starts with. It is saved in the database, not built into the screens. */
export const STARTING_PROCESSES: MillProcess[] = [
  starter("raw rice", "Raw rice", 1, ["raw"]),
  starter("steam rice", "Steam rice", 2, ["steam"]),
  starter("boiled", "Boiled", 3, ["full boiled"]),
  starter("half boiled", "Half boiled", 4),
  starter("double boiled", "Double boiled", 5),
];
