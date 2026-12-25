import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { describeLots, mismatchAlertBody, type MismatchKind } from "./grain-mismatch";
import { sendToOwners } from "./push.server";

const lotSchema = z.object({
  variety: z.string().max(80),
  process: z.string().max(80),
  done: z
    .array(
      z.object({ step: z.enum(["dry", "boil", "steam"]), seconds: z.number().min(0).max(1e8) }),
    )
    .max(40)
    .nullable(),
});

const reportSchema = z.object({
  movement: z.string().min(1).max(60),
  destinationId: z.string().uuid().nullable(),
  destinationName: z.string().min(1).max(80),
  kinds: z
    .array(z.enum(["variety", "process", "process_done"]))
    .min(1)
    .max(3),
  inside: z.array(lotSchema).min(1).max(20),
  incoming: z.array(lotSchema).min(1).max(20),
});

/**
 * Records that someone went ahead with a movement despite a mismatch warning, and
 * alerts the Owner's devices for the kinds of mismatch switched on in Settings.
 */
export const reportGrainMismatch = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => reportSchema.parse(data))
  .handler(async ({ data, context }) => {
    const { supabase, userId } = context;
    const [{ data: profile }, { data: settings }] = await Promise.all([
      supabase.from("profiles").select("full_name, username, email").eq("id", userId).maybeSingle(),
      supabase
        .from("mill_settings")
        .select("alert_variety_mismatch, alert_process_mismatch, alert_process_done_mismatch")
        .eq("id", 1)
        .maybeSingle(),
    ]);
    const operator = String(profile?.full_name || profile?.username || profile?.email || "").trim();
    const kinds = [...new Set(data.kinds)] as MismatchKind[];
    const body = mismatchAlertBody({
      operator,
      destination: data.destinationName,
      kinds,
      enabled: {
        variety: settings?.alert_variety_mismatch ?? true,
        process: settings?.alert_process_mismatch ?? true,
        process_done: settings?.alert_process_done_mismatch ?? true,
      },
      inside: data.inside,
      incoming: data.incoming,
    });

    // The record is written as the signed-in person, so only staff can add one.
    const { data: event, error } = await supabase
      .from("grain_mismatch_events")
      .insert({
        created_by: userId,
        created_by_name: operator,
        movement: data.movement,
        destination_place_id: data.destinationId,
        destination_name: data.destinationName,
        kinds,
        inside: describeLots(data.inside),
        incoming: describeLots(data.incoming),
        notified: body !== null,
      })
      .select("id")
      .single();
    if (error) throw new Error("The mismatch could not be recorded.");

    let sent = 0;
    if (body) {
      try {
        sent = await sendToOwners(
          { title: `Grain mismatch: ${data.destinationName}`, body, runId: `mismatch-${event.id}` },
          "/settings",
        );
      } catch (pushError) {
        console.error("Mismatch alert could not be sent:", pushError);
      }
    }
    return { recorded: true, alerted: body !== null, sent };
  });
