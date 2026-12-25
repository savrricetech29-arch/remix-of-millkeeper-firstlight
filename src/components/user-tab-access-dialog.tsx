import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { UserTabsPicker } from "@/components/user-tabs-picker";
import { supabase } from "@/lib/db";
import type { AppRole } from "@/lib/format";
import {
  APP_TAB_PATHS,
  hasAtLeastOneAppTab,
  ISSUE_TO_PRODUCTION_PERMISSION,
  OWNER_ONLY_TAB_PATHS,
  isAppAccessPermission,
  type AppAccessPermission,
} from "@/lib/tab-access";
import { useLanguage } from "@/lib/language";

export function UserTabAccessDialog({
  userId,
  name,
  roles,
  assignedTabs,
}: {
  userId: string;
  name: string;
  roles: AppRole[];
  assignedTabs: AppAccessPermission[];
}) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const [selectedTabs, setSelectedTabs] = useState<AppAccessPermission[]>(assignedTabs);
  const isOwner = roles.includes("owner");
  const saveTabs = useMutation({
    mutationFn: async () => {
      // The database itself checks that the caller is an Owner.
      const { error } = await supabase.rpc("replace_user_tab_permissions", {
        p_user_id: userId,
        p_tab_paths: selectedTabs,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Tab access updated"));
      void queryClient.invalidateQueries({ queryKey: ["all-tab-permissions"] });
      void queryClient.invalidateQueries({ queryKey: ["tab-permissions"] });
      setOpen(false);
    },
    onError: (error: Error) => toast.error(error.message),
  });

  return (
    <Dialog
      open={open}
      onOpenChange={(nextOpen) => {
        if (nextOpen) {
          setSelectedTabs(
            assignedTabs.filter(
              (path) =>
                isAppAccessPermission(path) &&
                (path === ISSUE_TO_PRODUCTION_PERMISSION ||
                  (APP_TAB_PATHS.includes(path) &&
                    (isOwner || !OWNER_ONLY_TAB_PATHS.includes(path)))),
            ),
          );
        }
        setOpen(nextOpen);
      }}
    >
      <DialogTrigger asChild>
        <Button size="sm" variant="outline">
          {t("Edit tabs")}
        </Button>
      </DialogTrigger>
      <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-xl">
        <DialogHeader>
          <DialogTitle>{t("Tab access for {name}", { name })}</DialogTitle>
          <DialogDescription>
            {t("This account can open only the tabs selected here.")}
          </DialogDescription>
        </DialogHeader>
        <UserTabsPicker
          role={isOwner ? "owner" : (roles[0] ?? "procurement_manager")}
          selectedTabs={selectedTabs}
          onChange={setSelectedTabs}
        />
        <DialogFooter>
          <Button
            onClick={() => saveTabs.mutate()}
            disabled={saveTabs.isPending || !hasAtLeastOneAppTab(selectedTabs)}
          >
            {saveTabs.isPending ? t("Saving…") : t("Save tab access")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
