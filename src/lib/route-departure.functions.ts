import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { routeAlertBody } from "./route-departure";
import { sendToOwners } from "./push.server";

const muteSchema = z.object({
  batchIds: z.array(z.string().uuid()).min(1).max(20),
  next: z.enum(["dry", "boil", "steam"]),
  notices: z.array(z.string().min(1).max(300)).min(1).max(20),
});

/**
 * Records that someone went ahead off the planned route and turned off further route
 * warnings for these batches, and alerts the Owner's devices when Settings asks for it.
 */
export const muteRouteWarnings = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => muteSchema.parse(data))
  .handler(async ({ data, context }) => {
    const { supabase, userId } = context;
    const [{ data: profile }, { data: settings }] = await Promise.all([
      supabase.from("profiles").select("full_name, username, email").eq("id", userId).maybeSingle(),
      supabase.from("mill_settings").select("alert_route_departure").eq("id", 1).maybeSingle(),
    ]);
    const operator = String(profile?.full_name || profile?.username || profile?.email || "").trim();
    const body = routeAlertBody({
      operator,
      next: data.next,
      notices: data.notices,
      enabled: settings?.alert_route_departure ?? true,
    });

    // Written as the signed-in person, so only staff can add one.
    const { data: event, error } = await supabase
      .from("route_departure_events")
      .insert({
        created_by: userId,
        created_by_name: operator,
        batch_ids: [...new Set(data.batchIds)],
        next_step: data.next,
        notices: data.notices,
        muted: true,
        notified: body !== null,
      })
      .select("id")
      .single();
    if (error) throw new Error("The route warnings could not be turned off.");

    let sent = 0;
    if (body) {
      try {
        sent = await sendToOwners(
          { title: "Planned route: warnings turned off", body, runId: `route-${event.id}` },
          "/settings",
        );
      } catch (pushError) {
        console.error("Route alert could not be sent:", pushError);
      }
    }
    return { recorded: true, alerted: body !== null, sent };
  });
