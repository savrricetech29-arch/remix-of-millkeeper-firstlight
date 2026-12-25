import { createFileRoute } from "@tanstack/react-router";
import { authenticateCronRequest } from "@/integrations/supabase/cron-auth";
import { checkAlarms } from "@/lib/push.server";

// Called every minute by the scheduled job: notifies subscribed devices about
// Dryer and Cooker runs that reached their target time.
export const Route = createFileRoute("/api/public/push/check-alarms")({
  server: {
    handlers: {
      POST: async ({ request }) => {
        const authFailure = await authenticateCronRequest(request);
        if (authFailure) return authFailure;
        try {
          return Response.json(await checkAlarms());
        } catch (error) {
          console.error("Alarm check failed:", error);
          return Response.json({ error: "Alarm check failed" }, { status: 500 });
        }
      },
    },
  },
});
