// Server-only alarm notifications: finds Dryer and Cooker runs that reached their
// target time and notifies every subscribed device once per run.
import { supabaseAdmin } from "@/integrations/supabase/client.server";
import { loadVapidKeys, sendPushNotification, type VapidKeys } from "./web-push.server";

type Alarm = { key: string; title: string; body: string };

export async function getVapidKeys(): Promise<VapidKeys> {
  const seed = process.env["VAPID_KEY_SEED"];
  if (!seed) throw new Error("Alarm notifications are not configured on the server.");
  return loadVapidKeys(seed);
}

function pushSubject() {
  return process.env["VAPID_SUBJECT"] || "mailto:alarms@mill-operations.app";
}

export async function saveSubscription(
  userId: string,
  subscription: { endpoint: string; p256dh: string; auth: string },
) {
  const { error } = await supabaseAdmin
    .from("push_subscriptions")
    .upsert(
      { user_id: userId, ...subscription, updated_at: new Date().toISOString() },
      { onConflict: "endpoint" },
    );
  if (error) throw new Error(error.message);
}

async function broadcast(
  messages: Array<{ title: string; body: string; runId?: string }>,
  only?: { userIds: string[]; url: string },
) {
  if (messages.length === 0) return 0;
  if (only && only.userIds.length === 0) return 0;
  let query = supabaseAdmin.from("push_subscriptions").select("id, endpoint, p256dh, auth");
  if (only) query = query.in("user_id", only.userIds);
  const { data: subscriptions, error } = await query;
  if (error) throw new Error(error.message);
  if (!subscriptions?.length) return 0;

  const keys = await getVapidKeys();
  const subject = pushSubject();
  const expired: string[] = [];
  let sent = 0;
  await Promise.all(
    subscriptions.flatMap((subscription) =>
      messages.map(async (message) => {
        try {
          const result = await sendPushNotification(
            subscription,
            JSON.stringify({ ...message, url: only?.url ?? "/plant" }),
            keys,
            subject,
          );
          if (result.ok) sent += 1;
          else if (result.gone) expired.push(subscription.id);
          else console.error(`Push service answered ${result.status} for an alarm notification`);
        } catch (sendError) {
          console.error("Alarm notification could not be delivered:", sendError);
        }
      }),
    ),
  );
  if (expired.length > 0) {
    await supabaseAdmin
      .from("push_subscriptions")
      .delete()
      .in("id", [...new Set(expired)]);
  }
  return sent;
}

export async function sendToAll(message: { title: string; body: string; runId?: string }) {
  return broadcast([message]);
}

/** Notifies only the Owner accounts' devices; returns how many notifications went out. */
export async function sendToOwners(
  message: { title: string; body: string; runId?: string },
  url: string,
) {
  const { data: owners, error } = await supabaseAdmin
    .from("user_roles")
    .select("user_id")
    .eq("role", "owner");
  if (error) throw new Error(error.message);
  const userIds = [...new Set((owners ?? []).map((row) => row.user_id))];
  return broadcast([message], { userIds, url });
}

export async function checkAlarms(): Promise<{ checked: number; sent: number }> {
  const now = Date.now();
  const reached: Alarm[] = [];
  const isDue = (startedAt: string, targetSeconds: number | null) =>
    targetSeconds != null && now - new Date(startedAt).getTime() >= Number(targetSeconds) * 1000;

  const { data: dryers, error: dryerError } = await supabaseAdmin
    .from("dryer_runs")
    .select("id, started_at, target_duration_seconds")
    .is("ended_at", null)
    .not("target_duration_seconds", "is", null);
  if (dryerError) throw new Error(dryerError.message);
  for (const run of dryers ?? []) {
    if (isDue(run.started_at, run.target_duration_seconds)) {
      reached.push({
        key: `dryer-${run.id}`,
        title: "Dryer target reached",
        body: "A Dryer has reached its target time.",
      });
    }
  }

  const { data: operations, error: cookerError } = await supabaseAdmin
    .from("cooker_operations")
    .select(
      "id, storage_places(type), cooker_runs(id, started_at, ended_at, target_duration_seconds)",
    )
    .eq("status", "cooking");
  if (cookerError) throw new Error(cookerError.message);
  for (const operation of operations ?? []) {
    const place = Array.isArray(operation.storage_places)
      ? operation.storage_places[0]
      : operation.storage_places;
    const equipmentName = place?.type === "boiler" ? "Boiler" : "Cooker";
    for (const run of operation.cooker_runs ?? []) {
      if (!run.ended_at && isDue(run.started_at, run.target_duration_seconds)) {
        reached.push({
          key: `cooker-${run.id}`,
          title: `${equipmentName} target reached`,
          body: `A ${equipmentName} has reached its target time.`,
        });
      }
    }
  }
  if (reached.length === 0) return { checked: 0, sent: 0 };

  // One delivery row per run: an alarm already recorded is never sent twice.
  const { data: delivered, error: deliveredError } = await supabaseAdmin
    .from("push_alarm_deliveries")
    .select("run_key")
    .in(
      "run_key",
      reached.map((alarm) => alarm.key),
    );
  if (deliveredError) throw new Error(deliveredError.message);
  const alreadySent = new Set((delivered ?? []).map((row) => row.run_key));
  const fresh: Alarm[] = [];
  for (const alarm of reached) {
    if (alreadySent.has(alarm.key)) continue;
    const { error } = await supabaseAdmin
      .from("push_alarm_deliveries")
      .insert({ run_key: alarm.key });
    if (!error) fresh.push(alarm);
  }

  const sent = await broadcast(
    fresh.map((alarm) => ({ title: alarm.title, body: alarm.body, runId: alarm.key })),
  );
  return { checked: reached.length, sent };
}
