// Loosely typed handle on the Lovable Cloud client for the imported Mill Operations
// screens, which were written against an untyped client. New code should import the
// typed client from "@/integrations/supabase/client" instead.
import { supabase as typedSupabase } from "@/integrations/supabase/client";

// eslint-disable-next-line @typescript-eslint/no-explicit-any
export const supabase: any = typedSupabase;

/** The signed-in user's id, or null. */
export async function currentUserId(): Promise<string | null> {
  const { data } = await typedSupabase.auth.getUser();
  return data.user?.id ?? null;
}
