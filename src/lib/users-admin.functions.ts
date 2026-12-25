// Account management for Owners. Every function re-checks on the server that the
// caller is signed in and is an Owner before touching another person's account.
import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { ALL_ROLES, ROLE_LABELS } from "./format";
import { normalizeAllowedTabs } from "./tab-access";
import {
  buildMasterResetBackup,
  createAccount,
  createFirstOwner,
  deleteAccount,
  grantRole,
  revokeRole,
  runMasterReset,
  setAccountPassword,
} from "./users-admin.server";

const emailSchema = z
  .string()
  .trim()
  .min(1, "Username or email required")
  .max(254)
  .transform((raw) => (raw.includes("@") ? raw.toLowerCase() : `${raw.toLowerCase()}@mill.local`))
  .refine((email) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email), "Invalid username/email");
const passwordSchema = z
  .string()
  .min(6, "Password must be at least 6 characters")
  .max(72, "Password must be 72 characters or fewer");
const fullNameSchema = z.string().trim().min(1, "Full name required").max(120);
const roleSchema = z.enum(ALL_ROLES, { message: "Invalid role" });
const idSchema = z.string().uuid();

function parse<T>(schema: z.ZodType<T>, data: unknown): T {
  const result = schema.safeParse(data);
  if (!result.success) throw new Error(result.error.issues[0]?.message ?? "Invalid input");
  return result.data;
}

type OwnerCheckClient = {
  rpc: (
    fn: "is_owner",
    args: { _user_id: string },
  ) => PromiseLike<{ data: boolean | null; error: { message: string } | null }>;
};

async function assertOwner(supabase: OwnerCheckClient, userId: string) {
  const { data, error } = await supabase.rpc("is_owner", { _user_id: userId });
  if (error) {
    console.error("Could not verify Owner access:", error);
    throw new Error("Could not verify Owner access");
  }
  if (data !== true) throw new Error("Owner access required");
}

const createUserSchema = z.object({
  email: emailSchema,
  password: passwordSchema,
  full_name: fullNameSchema,
  role: roleSchema,
  role_name: z.string().trim().max(80, "Role name must be 80 characters or fewer").optional(),
  allowed_tabs: z.array(z.string()).optional(),
});

export const ownerCreateUser = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => parse(createUserSchema, data))
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId);
    return createAccount({
      email: data.email,
      password: data.password,
      full_name: data.full_name,
      role: data.role,
      role_name: data.role_name || ROLE_LABELS[data.role] || data.role,
      allowed_tabs: normalizeAllowedTabs(data.allowed_tabs, data.role),
    });
  });

export const ownerDeleteUser = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => parse(z.object({ user_id: idSchema }), data))
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId);
    if (data.user_id === context.userId) throw new Error("You cannot delete your own account.");
    await deleteAccount(data.user_id);
    return { ok: true };
  });

export const ownerSetUserPassword = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) =>
    parse(z.object({ user_id: idSchema, password: passwordSchema }), data),
  )
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId);
    await setAccountPassword(data.user_id, data.password);
    return { ok: true };
  });

export const ownerGrantRole = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => parse(z.object({ user_id: idSchema, role: roleSchema }), data))
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId);
    await grantRole(data.user_id, data.role);
    return { ok: true };
  });

export const ownerRevokeRole = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((data: unknown) => parse(z.object({ id: idSchema }), data))
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId);
    await revokeRole(data.id);
    return { ok: true };
  });

/**
 * First-time setup. Public on purpose: nobody can be signed in before the first
 * account exists. The server refuses once the mill has an Owner or any account.
 */
export const setupFirstOwner = createServerFn({ method: "POST" })
  .inputValidator((data: unknown) =>
    parse(z.object({ email: emailSchema, password: passwordSchema, full_name: fullNameSchema }), data),
  )
  .handler(async ({ data }) => {
    const account = await createFirstOwner(data);
    return { email: account.email };
  });

export const ownerMasterReset = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .handler(async ({ context }) => {
    await assertOwner(context.supabase, context.userId);
    await runMasterReset();
    return { ok: true };
  });

export const ownerExportBackup = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .handler(async ({ context }) => {
    await assertOwner(context.supabase, context.userId);
    return { sql: await buildMasterResetBackup() };
  });
