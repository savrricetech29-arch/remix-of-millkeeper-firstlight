import { getLatestIssueToDryerActivity } from "@/lib/issue-to-dryer-activity";

type ActiveUnloadBatch = {
  dryer_id?: string | null;
  started_at?: string | null;
  unload_quantity?: number | string | null;
  status?: string | null;
  active_unload_destinations?: Array<{
    target_silo_id?: string | null;
    quantity?: number | string | null;
  }>;
};

type ActivityResolution = {
  label: string | null;
  timestamp: string | null;
  quantity: number | null;
};

export function resolveStorageRecentActivity(
  events: any[] = [],
  activeUnloadBatches: ActiveUnloadBatch[] = [],
  locationId: string,
  side: "source" | "destination",
  locationKind: "dryer" | "paddy_silo" | "destination" = side === "source"
    ? "paddy_silo"
    : "destination",
): ActivityResolution {
  const activeBatches = activeUnloadBatches
    .filter((batch) => batch.status === "transfer_pending")
    .filter((batch) => {
      if (side === "source") return String(batch.dryer_id ?? "") === String(locationId);
      return (batch.active_unload_destinations ?? []).some(
        (destination) => String(destination.target_silo_id ?? "") === String(locationId),
      );
    })
    .sort((a, b) => new Date(b.started_at || 0).getTime() - new Date(a.started_at || 0).getTime());

  const activeBatch = activeBatches[0];
  if (activeBatch?.started_at) {
    const quantity =
      side === "source"
        ? Number(activeBatch.unload_quantity ?? 0)
        : (activeBatch.active_unload_destinations ?? [])
            .filter(
              (destination) => String(destination.target_silo_id ?? "") === String(locationId),
            )
            .reduce((total, destination) => total + Number(destination.quantity ?? 0), 0);

    return {
      label: side === "source" ? "Unloading started" : "Loading started",
      timestamp: activeBatch.started_at,
      quantity: quantity > 0 ? quantity : null,
    };
  }

  if (locationKind === "destination") {
    const event = events
      .filter((item) => String(item.unload_silo_id ?? "") === String(locationId))
      .filter((item) => item.status === "unloaded")
      .sort(
        (a, b) =>
          new Date(b.unloaded_at || b.created_at || 0).getTime() -
          new Date(a.unloaded_at || a.created_at || 0).getTime(),
      )[0];
    return {
      label: event ? "Loaded" : null,
      timestamp: event?.unloaded_at || event?.created_at || null,
      quantity: null,
    };
  }

  const historical = getLatestIssueToDryerActivity(events, locationId, "source");
  return { ...historical, quantity: null };
}
