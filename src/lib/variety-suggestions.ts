/** Variety names compared without case, spaces or punctuation: "bpt5204" = "BPT 5204". */
export function varietyKey(value: string | null | undefined): string {
  return (value ?? "").toLowerCase().replace(/[^a-z0-9]/g, "");
}

/** Distinct variety names, most used first, keeping the most common spelling of each. */
export function distinctVarieties(values: Array<string | null | undefined>): string[] {
  const groups = new Map<string, { total: number; spellings: Map<string, number> }>();
  for (const raw of values) {
    const name = (raw ?? "").trim();
    const key = varietyKey(name);
    if (!key) continue;
    const group = groups.get(key) ?? { total: 0, spellings: new Map<string, number>() };
    group.total += 1;
    group.spellings.set(name, (group.spellings.get(name) ?? 0) + 1);
    groups.set(key, group);
  }
  return [...groups.values()]
    .sort((a, b) => b.total - a.total)
    .map((group) => [...group.spellings.entries()].sort((a, b) => b[1] - a[1])[0]?.[0] ?? "")
    .filter(Boolean);
}

/** Known varieties to offer for what has been typed so far (all of them when nothing is typed). */
export function suggestVarieties(known: string[], typed: string, limit = 6): string[] {
  const needle = varietyKey(typed);
  return known
    .filter((name) => {
      const key = varietyKey(name);
      if (!needle) return true;
      return key.includes(needle) && name !== typed.trim();
    })
    .slice(0, limit);
}

/** The saved spelling of a typed variety when it is already known, else the typed text trimmed. */
export function canonicalVariety(known: string[], typed: string): string {
  const key = varietyKey(typed);
  if (!key) return "";
  return known.find((name) => varietyKey(name) === key) ?? typed.trim();
}
