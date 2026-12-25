import { useEffect } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";

export type StorageRecentActivity = {
  eventType: string;
  label: string;
  quantity: number | null;
  unit: string | null;
  timestamp: string;
  workflowType: string;
  workflowId: string | null;
  sourcePlaceId: string | null;
  destinationPlaceId: string | null;
  sourceName: string | null;
  destinationName: string | null;
  metadata: Record<string, unknown>;
};

type StorageActivityEventRow = {
  physical_place_id: string;
  event_type: string;
  workflow_type: string;
  workflow_id: string | null;
  quantity: number | string | null;
  unit: string | null;
  source_place_id: string | null;
  destination_place_id: string | null;
  event_at: string;
  metadata: Record<string, unknown> | null;
};

const EVENT_LABELS: Record<string, string> = {
  loading_started: "Loading Started",
  loaded: "Loaded",
  unloading_started: "Unloading Started",
  unloaded: "Unloaded",
  issued_to_production: "Issued to Production",
  drying_started: "Drying Started",
  drying_completed: "Drying Completed",
  cooking_started: "Cooking Started",
  cooking_completed: "Cooking Completed",
  operation_cancelled: "Operation Cancelled",
};

export const STORAGE_RECENT_ACTIVITY_QUERY_KEY = "storage-recent-activity";

let storageRecentActivityChannelId = 0;

export function storageRecentActivityQueryKey(placeIds: string[]) {
  return [STORAGE_RECENT_ACTIVITY_QUERY_KEY, [...placeIds].sort()];
}

export function useStorageRecentActivity(placeIds: string[]) {
  const queryClient = useQueryClient();
  const normalizedPlaceIds = Array.from(
    new Set((placeIds ?? []).map(String).filter(Boolean)),
  ).sort();
  const placeIdsKey = normalizedPlaceIds.join(",");
  const queryKey = storageRecentActivityQueryKey(normalizedPlaceIds);

  const query = useQuery({
    queryKey,
    enabled: normalizedPlaceIds.length > 0,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("get_latest_storage_activity", {
        place_ids: normalizedPlaceIds,
      });
      if (error) throw error;

      const eventRows = (data ?? []) as StorageActivityEventRow[];
      const relatedPlaceIds = Array.from(
        new Set(
          eventRows
            .flatMap((row) => [row.source_place_id, row.destination_place_id])
            .filter((id): id is string => Boolean(id)),
        ),
      );
      const placeNames = new Map<string, string>();
      if (relatedPlaceIds.length > 0) {
        const { data: places, error: placesError } = await supabase
          .from("storage_places")
          .select("id, name")
          .in("id", relatedPlaceIds);
        if (placesError) throw placesError;
        for (const place of places ?? []) placeNames.set(String(place.id), place.name);
      }

      const activities: Record<string, StorageRecentActivity> = {};
      for (const row of eventRows) {
        activities[String(row.physical_place_id)] = {
          eventType: row.event_type,
          label: EVENT_LABELS[row.event_type] ?? row.event_type,
          quantity: row.quantity == null ? null : Number(row.quantity),
          unit: row.unit,
          timestamp: row.event_at,
          workflowType: row.workflow_type,
          workflowId: row.workflow_id,
          sourcePlaceId: row.source_place_id,
          destinationPlaceId: row.destination_place_id,
          sourceName: row.source_place_id ? (placeNames.get(row.source_place_id) ?? null) : null,
          destinationName: row.destination_place_id
            ? (placeNames.get(row.destination_place_id) ?? null)
            : null,
          metadata: row.metadata ?? {},
        };
      }
      return activities;
    },
  });

  useEffect(() => {
    const effectPlaceIds = placeIdsKey ? placeIdsKey.split(",") : [];
    if (effectPlaceIds.length === 0) return;

    const channelName = `${STORAGE_RECENT_ACTIVITY_QUERY_KEY}-events-${effectPlaceIds.join("-")}-${++storageRecentActivityChannelId}`;
    const channel = supabase
      .channel(channelName)
      .on(
        "postgres_changes",
        { event: "*", schema: "public", table: "storage_activity_events" },
        () => {
          queryClient.invalidateQueries({ queryKey: [STORAGE_RECENT_ACTIVITY_QUERY_KEY] });
        },
      )
      .subscribe();

    return () => {
      void supabase.removeChannel(channel);
    };
  }, [queryClient, placeIdsKey]);

  return {
    ...query,
    activities: query.data ?? {},
  };
}
