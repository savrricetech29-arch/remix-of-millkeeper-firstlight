import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
  DialogFooter,
} from "@/components/ui/dialog";
import { toast } from "sonner";
import { KeyRound, Trash2, UserPlus } from "lucide-react";
import { ALL_ROLES, ROLE_LABELS, type AppRole } from "@/lib/format";
import { useServerFn } from "@tanstack/react-start";
import {
  ownerCreateUser,
  ownerDeleteUser,
  ownerSetUserPassword,
} from "@/lib/users-admin.functions";
import { UserTabsPicker } from "@/components/user-tabs-picker";
import { UserTabAccessDialog } from "@/components/user-tab-access-dialog";
import {
  hasAtLeastOneAppTab,
  getDefaultTabsForRole,
  isAppAccessPermission,
  type AppAccessPermission,
} from "@/lib/tab-access";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/users")({ component: Page });

function Page() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const createUser = useServerFn(ownerCreateUser);
  const deleteUser = useServerFn(ownerDeleteUser);
  const setUserPassword = useServerFn(ownerSetUserPassword);
  const { data: profiles } = useQuery({
    queryKey: ["profiles"],
    queryFn: async () =>
      loadedRows(await supabase.from("profiles").select("*").order("created_at"), "users"),
  });
  const { data: roles } = useQuery({
    queryKey: ["all-roles"],
    queryFn: async () => loadedRows(await supabase.from("user_roles").select("*"), "users"),
  });
  const {
    data: tabPermissions,
    isError: tabPermissionsError,
    error: tabPermissionsQueryError,
  } = useQuery({
    queryKey: ["all-tab-permissions"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("user_tab_permissions")
        .select("user_id, tab_path");
      if (error) throw error;
      return data;
    },
  });

  const remove = useMutation({
    mutationFn: async (user_id: string) => {
      await deleteUser({ data: { user_id } });
    },
    onSuccess: () => {
      toast.success(t("User deleted"));
      qc.invalidateQueries();
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const [open, setOpen] = useState(false);
  const [form, setForm] = useState({
    full_name: "",
    username: "",
    password: "",
    role: "procurement_manager" as AppRole,
    role_name: ROLE_LABELS.procurement_manager,
    allowed_tabs: getDefaultTabsForRole("procurement_manager"),
  });

  const create = useMutation({
    mutationFn: async () => {
      const u = form.username.trim().toLowerCase();
      const email = u.includes("@") ? u : `${u}@mill.local`;
      await createUser({
        data: {
          full_name: form.full_name,
          email,
          password: form.password,
          role: form.role,
          role_name: form.role_name,
          allowed_tabs: form.allowed_tabs,
        },
      });
    },
    onSuccess: () => {
      toast.success(t("Account created · {username}", { username: form.username }));
      qc.invalidateQueries();
      setOpen(false);
      setForm({
        full_name: "",
        username: "",
        password: "",
        role: "procurement_manager",
        role_name: ROLE_LABELS.procurement_manager,
        allowed_tabs: getDefaultTabsForRole("procurement_manager"),
      });
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const resetPassword = useMutation({
    mutationFn: async (input: { user_id: string; password: string }) => {
      await setUserPassword({ data: input });
    },
    onSuccess: () => toast.success(t("Password updated. Share the new password with the user.")),
    onError: (e: any) => toast.error(t(e.message)),
  });

  const displayName = (email: string) =>
    email?.endsWith("@mill.local") ? email.replace(/@mill\.local$/, "") : email;

  return (
    <div className="max-w-5xl mx-auto">
      <PageHeader
        title={t("Users & Roles")}
        description={t(
          "Owner-only. Create accounts here — team members cannot sign up themselves. Share the username + password with them.",
        )}
        actions={
          <Dialog open={open} onOpenChange={setOpen}>
            <DialogTrigger asChild>
              <Button>
                <UserPlus className="h-4 w-4 mr-2" />
                {t("Create user")}
              </Button>
            </DialogTrigger>
            <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-2xl">
              <DialogHeader>
                <DialogTitle>{t("Create a team member")}</DialogTitle>
              </DialogHeader>
              <form
                onSubmit={(e) => {
                  e.preventDefault();
                  create.mutate();
                }}
                className="space-y-4"
              >
                <div className="space-y-2">
                  <Label>{t("Full name")}</Label>
                  <Input
                    value={form.full_name}
                    onChange={(e) => setForm({ ...form, full_name: e.target.value })}
                    required
                  />
                </div>
                <div className="space-y-2">
                  <Label>{t("Username")}</Label>
                  <Input
                    type="text"
                    autoCapitalize="none"
                    autoCorrect="off"
                    placeholder={t("e.g. sathwik123")}
                    value={form.username}
                    onChange={(e) => setForm({ ...form, username: e.target.value })}
                    pattern="[a-zA-Z0-9_.\-]+"
                    required
                  />
                  <p className="text-xs text-muted-foreground">
                    {t("Letters, numbers, dot, underscore, hyphen. No email needed.")}
                  </p>
                </div>
                <div className="space-y-2">
                  <Label>{t("Temporary password")}</Label>
                  <Input
                    type="text"
                    value={form.password}
                    onChange={(e) => setForm({ ...form, password: e.target.value })}
                    minLength={6}
                    required
                  />
                  <p className="text-xs text-muted-foreground">
                    {t("Min 6 chars. Share this with the user; they can change it later.")}
                  </p>
                </div>
                <div className="space-y-2">
                  <Label>{t("Access role")}</Label>
                  <Select
                    value={form.role}
                    onValueChange={(role: AppRole) =>
                      setForm({
                        ...form,
                        role,
                        role_name: ROLE_LABELS[role],
                        allowed_tabs: getDefaultTabsForRole(role),
                      })
                    }
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {ALL_ROLES.map((r) => (
                        <SelectItem key={r} value={r}>
                          {ROLE_LABELS[r]}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-2">
                  <Label htmlFor="role-name">{t("Role name")}</Label>
                  <Input
                    id="role-name"
                    value={form.role_name}
                    onChange={(event) => setForm({ ...form, role_name: event.target.value })}
                    maxLength={80}
                    required
                  />
                </div>
                <div className="space-y-2">
                  <Label>{t("Tabs this team member can access")}</Label>
                  <UserTabsPicker
                    role={form.role}
                    selectedTabs={form.allowed_tabs}
                    onChange={(allowed_tabs: AppAccessPermission[]) =>
                      setForm({ ...form, allowed_tabs })
                    }
                  />
                </div>
                <DialogFooter>
                  <Button
                    type="submit"
                    disabled={create.isPending || !hasAtLeastOneAppTab(form.allowed_tabs)}
                    className="w-full"
                  >
                    {create.isPending ? t("Creating...") : t("Create account")}
                  </Button>
                </DialogFooter>
              </form>
            </DialogContent>
          </Dialog>
        }
      />
      {tabPermissionsError && (
        <p className="mb-3 text-sm text-destructive" role="alert">
          {t("Could not load tab permissions: {message}", {
            message: tabPermissionsQueryError.message,
          })}
        </p>
      )}
      <Card>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("User")}</TableHead>
              <TableHead>{t("Role Name")}</TableHead>
              <TableHead>{t("Tabs")}</TableHead>
              <TableHead className="w-24"></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {(profiles ?? []).map((p: any) => {
              const userRoles = (roles ?? []).filter((r: any) => r.user_id === p.id);
              const assignedTabs = (
                (tabPermissions ?? []) as Array<{ user_id: string; tab_path: string }>
              )
                .filter((permission) => permission.user_id === p.id)
                .map((permission) => permission.tab_path)
                .filter((path): path is AppAccessPermission => isAppAccessPermission(path));
              const assignedRoles = userRoles.map((userRole: any) => userRole.role as AppRole);
              const roleName =
                typeof p.role_name === "string" && p.role_name.trim()
                  ? p.role_name
                  : assignedRoles.map((role: AppRole) => ROLE_LABELS[role]).join(", ");
              return (
                <TableRow key={p.id}>
                  <TableCell>
                    <div className="font-medium">{p.full_name || "—"}</div>
                    <div className="text-xs text-muted-foreground">{displayName(p.email)}</div>
                  </TableCell>
                  <TableCell>{roleName || "—"}</TableCell>
                  <TableCell>
                    <UserTabAccessDialog
                      userId={p.id}
                      name={p.full_name || displayName(p.email)}
                      roles={assignedRoles}
                      assignedTabs={assignedTabs}
                    />
                  </TableCell>
                  <TableCell>
                    <div className="flex items-center justify-end gap-1">
                    <Button
                      size="icon"
                      variant="ghost"
                      aria-label={t("Set a new password")}
                      title={t("Set a new password")}
                      disabled={resetPassword.isPending}
                      onClick={() => {
                        const password = prompt(
                          t("New password for {user} (at least 6 characters)", {
                            user: displayName(p.email),
                          }),
                        );
                        if (password === null) return;
                        if (password.length < 6) {
                          toast.error(t("Password must be at least 6 characters"));
                          return;
                        }
                        resetPassword.mutate({ user_id: p.id, password });
                      }}
                    >
                      <KeyRound className="h-4 w-4" />
                    </Button>
                    <Button
                      size="icon"
                      variant="ghost"
                      aria-label={t("Delete user")}
                      onClick={() => {
                        if (
                          confirm(
                            t("Delete {user}? This cannot be undone.", {
                              user: displayName(p.email),
                            }),
                          )
                        )
                          remove.mutate(p.id);
                      }}
                    >
                      <Trash2 className="h-4 w-4 text-destructive" />
                    </Button>
                    </div>
                  </TableCell>
                </TableRow>
              );
            })}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}
