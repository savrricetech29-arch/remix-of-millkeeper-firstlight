import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Button } from "@/components/ui/button";
import { Download, Loader2 } from "lucide-react";
import { toast } from "sonner";
import { useLanguage } from "@/lib/language";
import { useServerFn } from "@tanstack/react-start";
import { ownerExportBackup, ownerMasterReset } from "@/lib/users-admin.functions";

export function MasterResetDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (v: boolean) => void;
}) {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [confirm, setConfirm] = useState("");
  const runReset = useServerFn(ownerMasterReset);
  const exportBackup = useServerFn(ownerExportBackup);

  const backup = useMutation({
    mutationFn: async () => {
      const { sql: data } = await exportBackup();
      if (!data) throw new Error("Backup was empty");
      const blob = new Blob([data], { type: "application/sql" });
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url;
      link.download = `mill-operations-backup-${new Date().toISOString().replace(/[:.]/g, "-")}.sql`;
      link.click();
      URL.revokeObjectURL(url);
    },
    onSuccess: () => toast.success("SQL backup downloaded"),
    onError: (e: any) => toast.error(e.message || "Backup failed"),
  });

  const reset = useMutation({
    mutationFn: async () => {
      await runReset();
    },
    onSuccess: () => {
      localStorage.removeItem("plant-batch-ui-numbering-v1");
      toast.success("All data has been reset");
      qc.invalidateQueries({ queryKey: ["parties"], exact: true });
      qc.invalidateQueries({ queryKey: ["truck-owners"], exact: true });
      qc.invalidateQueries();
      setConfirm("");
      onOpenChange(false);
    },
    onError: (e: any) => toast.error(e.message || "Reset failed"),
  });

  return (
    <AlertDialog
      open={open}
      onOpenChange={(v) => {
        if (!v) setConfirm("");
        onOpenChange(v);
      }}
    >
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-destructive">
            Master Reset — Erase Everything
          </AlertDialogTitle>
          <AlertDialogDescription>
            This will permanently delete{" "}
            <b>
              all batches, intakes, procurements, production runs, sales, collections, payments,
              expenses and audit history
            </b>
            , and reset all inventory & opening balances to zero.
            <br />
            <br />
            All silos will be reset (not deleted) with:
            <ul className="list-disc list-inside mt-2 space-y-1 ml-2">
              <li>Quantities set to zero</li>
              <li>Activity status set to HOLDING</li>
              <li>All loading information cleared</li>
            </ul>
            <br />
            User accounts, parties, customers, suppliers and agencies are preserved.
            <br />
            <br />
            Type <b>RESET</b> to confirm.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <div className="py-2">
          <div className="mb-4 flex items-center justify-between gap-3 rounded-md border border-border bg-muted/30 p-3">
            <div>
              <div className="text-sm font-medium">Optional backup</div>
              <div className="text-xs text-muted-foreground">
                Download current data before resetting.
              </div>
            </div>
            <Button
              type="button"
              variant="outline"
              onClick={() => backup.mutate()}
              disabled={backup.isPending || reset.isPending}
            >
              {backup.isPending ? (
                <Loader2 className="mr-2 h-4 w-4 animate-spin" />
              ) : (
                <Download className="mr-2 h-4 w-4" />
              )}
              {backup.isPending ? "Downloading…" : "Download backup"}
            </Button>
          </div>
          <Label className="sr-only">Confirm</Label>
          <Input
            value={confirm}
            onChange={(e) => setConfirm(e.target.value)}
            placeholder="Type RESET"
          />
        </div>
        <AlertDialogFooter>
          <AlertDialogCancel>Cancel</AlertDialogCancel>
          <AlertDialogAction
            disabled={confirm !== "RESET" || reset.isPending}
            onClick={(e) => {
              e.preventDefault();
              reset.mutate();
            }}
            className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
          >
            {reset.isPending ? "Erasing…" : "Erase everything"}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
