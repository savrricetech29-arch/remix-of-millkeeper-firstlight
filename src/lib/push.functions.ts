import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { getVapidKeys, saveSubscription } from "./push.server";

/** The public half of the server's push identity, needed by the browser to subscribe. */
export const getPushPublicKey = createServerFn({ method: "GET" })
  .middleware([requireSupabaseAuth])
  .handler(async () => ({ publicKey: (await getVapidKeys()).publicKey }));

const subscriptionSchema = z.object({
  endpoint: z.string().url().max(2000).startsWith("https://"),
  p256dh: z.string().min(1).max(300),
  auth: z.string().min(1).max(300),
});

export const savePushSubscription = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => subscriptionSchema.parse(data))
  .handler(async ({ data, context }) => {
    await saveSubscription(context.userId, data);
    return { ok: true };
  });
