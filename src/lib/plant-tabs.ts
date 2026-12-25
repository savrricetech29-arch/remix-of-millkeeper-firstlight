// The Plant page groups its steps by machine: View, then Dryers, Cookers and
// Boilers, each with the same three steps (issue, run, unload).

export const PLANT_SECTIONS = [
  {
    id: "dryers",
    label: "Dryers",
    steps: [
      { tab: "issue", label: "Issue" },
      { tab: "dry", label: "Dry" },
      { tab: "unload", label: "Unload" },
    ],
  },
  {
    id: "cookers",
    label: "Cookers",
    steps: [
      { tab: "issue-to-cooker", label: "Issue" },
      { tab: "cooker", label: "Cooker" },
      { tab: "cooker-unload", label: "Unload" },
    ],
  },
  {
    id: "boilers",
    label: "Boilers",
    steps: [
      { tab: "issue-to-boiler", label: "Issue" },
      { tab: "boiler", label: "Boiler" },
      { tab: "boiler-unload", label: "Unload" },
    ],
  },
] as const;

export type PlantSection = (typeof PLANT_SECTIONS)[number];
export type PlantSectionId = PlantSection["id"];
export type PlantTab = "view" | PlantSection["steps"][number]["tab"];

/** The section a step belongs to; undefined for View. */
export function plantSectionOf(tab: PlantTab): PlantSection | undefined {
  return PLANT_SECTIONS.find((section) => section.steps.some((step) => step.tab === tab));
}

/** Turns whatever is in the address bar into a tab the page has. */
export function parsePlantTab(value: unknown): PlantTab {
  if (typeof value !== "string") return "view";
  const section = PLANT_SECTIONS.find((s) => s.id === value);
  if (section) return section.steps[0].tab;
  const known = PLANT_SECTIONS.some((s) => s.steps.some((step) => step.tab === value));
  return known ? (value as PlantTab) : "view";
}
