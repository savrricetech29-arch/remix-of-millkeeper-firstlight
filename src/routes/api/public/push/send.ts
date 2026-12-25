import { createFileRoute } from "@tanstack/react-router";
import { z } from "zod";
import { sendToAll } from "@/lib/push.server";

const bodySchema = z.object({
  title: z.string().min(1).max(120),
  body: z.string().min(1).max(500),
  runId: z.string().max(120).optional(),
});

async function secretMatches(provided: string | null) {
  const expected = process.env["PUSH_CRON_SECRET"];
  if (!expected || !provided) return false;
  const { createHash, timingSafeEqual } = await import("node:crypto");
  const digest = (value: string) => createHash("sha256").update(value, "utf8").digest();
  return timingSafeEqual(digest(provided), digest(expected));
}

// Sends one notification to every subscribed device. For trusted outside callers
// only: the request must carry the shared secret in the x-push-secret header.
export const Route = createFileRoute("/api/public/push/send")({
  server: {
    handlers: {
      POST: async ({ request }) => {
        if (!(await secretMatches(request.headers.get("x-push-secret")))) {
          return Response.json({ error: "Unauthorized" }, { status: 401 });
        }
        const parsed = bodySchema.safeParse(await request.json().catch(() => null));
        if (!parsed.success) {
          return Response.json({ error: "title and body are required" }, { status: 400 });
        }
        try {
          const { runId, ...message } = parsed.data;
          const sent = await sendToAll(runId ? { ...message, runId } : message);
          return Response.json({ ok: true, sent });
        } catch (error) {
          console.error("Notification send failed:", error);
          return Response.json({ error: "Notification send failed" }, { status: 500 });
        }
      },
    },
  },
});
