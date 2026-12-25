// Server-only account management for the Users & Roles page and first-time setup.
import { supabaseAdmin } from "@/integrations/supabase/client.server";
import { ROLE_LABELS, type AppRole } from "./format";
import { getDefaultTabsForRole, type AppAccessPermission } from "./tab-access";

export type NewAccount = {
  email: string;
  password: string;
  full_name: string;
  role: AppRole;
  role_name: string;
  allowed_tabs: AppAccessPermission[];
};

async function removeAccount(userId: string, reason: string) {
  const { error } = await supabaseAdmin.auth.admin.deleteUser(userId);
  if (error) console.error(`Could not roll back account after ${reason}:`, error);
}

export async function createAccount(input: NewAccount): Promise<{ id: string; email: string }> {
  const username = input.email.split("@")[0] ?? input.email;
  const { data: created, error } = await supabaseAdmin.auth.admin.createUser({
    email: input.email,
    password: input.password,
    email_confirm: true,
    user_metadata: { full_name: input.full_name, username, role_name: input.role_name },
  });
  if (error || !created?.user) throw new Error(error?.message || "User creation failed");
  const userId = created.user.id;

  const profile = await supabaseAdmin.from("profiles").upsert(
    {
      id: userId,
      username,
      full_name: input.full_name,
      role_name: input.role_name,
      email: created.user.email ?? input.email,
    },
    { onConflict: "id" },
  );
  if (profile.error) {
    await removeAccount(userId, "profile failure");
    throw new Error(profile.error.message || "Profile creation failed");
  }

  const role = await supabaseAdmin
    .from("user_roles")
    .upsert({ user_id: userId, role: input.role }, { onConflict: "user_id,role" });
  if (role.error) {
    await removeAccount(userId, "role failure");
    throw new Error(role.error.message || "Role assignment failed");
  }

  const tabs = await supabaseAdmin.from("user_tab_permissions").upsert(
    input.allowed_tabs.map((tab_path) => ({ user_id: userId, tab_path })),
    { onConflict: "user_id,tab_path" },
  );
  if (tabs.error) {
    await removeAccount(userId, "tab permission failure");
    throw new Error(tabs.error.message || "Tab access assignment failed");
  }

  return { id: userId, email: created.user.email ?? input.email };
}

export async function deleteAccount(userId: string) {
  const { error } = await supabaseAdmin.auth.admin.deleteUser(userId);
  if (error) throw new Error(error.message);
}

export async function setAccountPassword(userId: string, password: string) {
  const { error } = await supabaseAdmin.auth.admin.updateUserById(userId, { password });
  if (error) throw new Error(error.message);
}

export async function grantRole(userId: string, role: AppRole) {
  const { error } = await supabaseAdmin
    .from("user_roles")
    .upsert({ user_id: userId, role }, { onConflict: "user_id,role" });
  if (error) throw new Error(error.message);
}

export async function revokeRole(roleId: string) {
  const { error } = await supabaseAdmin.from("user_roles").delete().eq("id", roleId);
  if (error) throw new Error(error.message);
}

export async function countOwners(): Promise<number> {
  const { count, error } = await supabaseAdmin
    .from("user_roles")
    .select("id", { count: "exact", head: true })
    .eq("role", "owner");
  if (error) throw new Error(error.message);
  return count ?? 0;
}

/**
 * First-time setup: creates the Owner account, and only while the mill has no
 * Owner and no accounts at all. Every later account is created by an Owner.
 */
export async function createFirstOwner(input: {
  email: string;
  password: string;
  full_name: string;
}): Promise<{ id: string; email: string }> {
  const refusal = "This mill already has an Owner. Ask them to create your account.";
  if ((await countOwners()) > 0) throw new Error(refusal);
  const { data: existing, error: listError } = await supabaseAdmin.auth.admin.listUsers({
    page: 1,
    perPage: 1,
  });
  if (listError) throw new Error(listError.message);
  if (existing.users.length > 0) throw new Error(refusal);

  const account = await createAccount({
    ...input,
    role: "owner",
    role_name: ROLE_LABELS["owner"] ?? "Owner",
    allowed_tabs: getDefaultTabsForRole("owner"),
  });

  // Two setups racing each other must not leave two Owners behind.
  const { data: owners, error: ownersError } = await supabaseAdmin
    .from("user_roles")
    .select("user_id")
    .eq("role", "owner")
    .order("user_id", { ascending: true });
  if (ownersError) throw new Error(ownersError.message);
  if ((owners?.length ?? 0) > 1 && owners?.[0]?.user_id !== account.id) {
    await removeAccount(account.id, "a concurrent first-time setup");
    throw new Error(refusal);
  }
  return account;
}

/** Erases all transactional data. Callers must confirm the Owner first. */
export async function runMasterReset() {
  const { error } = await supabaseAdmin.rpc("master_reset");
  if (error) {
    console.error("Master reset failed:", error);
    throw new Error("Reset failed");
  }
}

/** Builds the full SQL backup. Callers must confirm the Owner first. */
export async function buildMasterResetBackup(): Promise<string> {
  const { data, error } = await supabaseAdmin.rpc("export_master_reset_backup");
  if (error) {
    console.error("Backup export failed:", error);
    throw new Error("Backup failed");
  }
  if (typeof data !== "string" || !data) throw new Error("Backup was empty");
  return data;
}
