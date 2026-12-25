import { useEffect, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import type { Session, User } from "@supabase/supabase-js";
import type { AppRole } from "./format";
import { isAppAccessPermission, type AppAccessPermission } from "./tab-access";
export type { AppRole };

export function useSession() {
  const [session, setSession] = useState<Session | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange((_e: unknown, s: Session | null) => {
      setSession(s);
      setLoading(false);
    });
    supabase.auth.getSession().then(({ data }: { data: { session: Session | null } }) => {
      setSession(data.session);
      setLoading(false);
    });
    return () => subscription.unsubscribe();
  }, []);

  return { session, user: session?.user ?? null, loading };
}

export function useRoles(user: User | null) {
  return useQuery({
    queryKey: ["roles", user?.id],
    enabled: !!user,
    queryFn: async (): Promise<AppRole[]> => {
      if (!user) return [];
      const { data, error } = await supabase
        .from("user_roles")
        .select("role")
        .eq("user_id", user.id);
      if (error) throw error;
      return (data ?? []).map((r: { role: string }) => r.role as AppRole);
    },
  });
}

export function useTabPermissions(user: User | null, roles: AppRole[] | undefined) {
  return useQuery({
    queryKey: ["tab-permissions", user?.id, roles],
    enabled: !!user && roles !== undefined,
    queryFn: async (): Promise<AppAccessPermission[]> => {
      if (!user) return [];

      const { data, error } = await supabase
        .from("user_tab_permissions")
        .select("tab_path")
        .eq("user_id", user.id);
      if (error) throw error;
      const permissions = (data ?? []) as Array<{ tab_path: string }>;
      const unknownPermission = permissions.find(
        ({ tab_path }) => !isAppAccessPermission(tab_path),
      );
      if (unknownPermission) {
        throw new Error(`Unknown tab permission: ${unknownPermission.tab_path}`);
      }
      return [...new Set(permissions.map(({ tab_path }) => tab_path as AppAccessPermission))];
    },
    retry: 1,
  });
}

export function can(roles: AppRole[] | undefined, allowed: AppRole[]): boolean {
  if (!roles) return false;
  if (roles.includes("owner")) return true;
  return allowed.some((r) => roles.includes(r));
}
