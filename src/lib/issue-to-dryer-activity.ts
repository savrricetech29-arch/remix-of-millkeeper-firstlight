type IssueToDryerActivityEvent = {
  paddy_silo_id?: string | null;
  dryer_id?: string | null;
  status?: string | null;
  created_at?: string | null;
  unloaded_at?: string | null;
};

export function getLatestIssueToDryerActivity(
  events: IssueToDryerActivityEvent[] = [],
  locationId: string,
  side: "source" | "destination",
) {
  const key = side === "source" ? "paddy_silo_id" : "dryer_id";
  const event = events
    .filter((item) => String(item[key] ?? "") === String(locationId))
    .filter((item) => item.status === "issued" || item.status === "unloaded")
    .sort((a, b) => {
      const aTime = new Date(a.unloaded_at || a.created_at || 0).getTime();
      const bTime = new Date(b.unloaded_at || b.created_at || 0).getTime();
      return bTime - aTime;
    })[0];

  if (!event) return { label: null, timestamp: null };

  const completed = event.status === "unloaded";
  return {
    label:
      side === "source" ? (completed ? "Unloaded" : "Unloading") : completed ? "Loaded" : "Loading",
    timestamp: event.unloaded_at || event.created_at || null,
  };
}
