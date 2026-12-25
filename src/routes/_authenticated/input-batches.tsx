import { failIfNotLoaded } from "@/lib/loaded-rows";
import { createFileRoute, useNavigate } from "@tanstack/react-router";
import { processKey, processLabel, processOptions } from "@/lib/processes";
import { useProcesses } from "@/lib/use-processes";
import { useMemo, useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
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
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from "@/components/ui/dialog";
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
import { ton, fmtDateTime } from "@/lib/format";
import { Info } from "lucide-react";
import { toast } from "sonner";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/input-batches")({
  component: InputBatchesPage,
});

function formatLot(item: any) {
  const intakes = Array.isArray(item.paddy_batches?.paddy_intakes)
    ? item.paddy_batches.paddy_intakes
    : item.paddy_batches?.paddy_intakes
      ? [item.paddy_batches.paddy_intakes]
      : [];
  return intakes.find((i: any) => (i?.lot_number || "").trim())?.lot_number?.trim() || "—";
}

function normalizeProcess(value: any) {
  return processKey(value);
}

function buildIssueGroups(items: any[]) {
  const map = new Map<string, any>();
  (items ?? []).forEach((item: any) => {
    const process = normalizeProcess(item.process);
    const issueName = ((item.issue_name || "Input Batch") as string).trim() || "Input Batch";
    const issueKey = `${process}|${issueName.toLocaleLowerCase()}`;
    const existing = map.get(issueKey) ?? {
      process,
      issueName,
      issuedQty: 0,
      usedQty: 0,
      remainingQty: 0,
      lots: new Set<string>(),
      issuedAt: item.issued_at,
      deletedByEmail: item.deleted_by_email || item.deleted_by?.email || item.deleted_by || null,
      deletedAt: item.deleted_at || null,
      deletedAction: item.deleted_action || item.deletedAction || null,
      items: [] as any[],
    };

    existing.issuedQty += Number(item.issued_qty || 0);
    existing.usedQty += Number(item.used_qty || 0);
    existing.remainingQty += Number(item.issued_qty || 0) - Number(item.used_qty || 0);
    if (!existing.issuedAt || new Date(item.issued_at || 0) > new Date(existing.issuedAt || 0)) {
      existing.issuedAt = item.issued_at;
    }

    const lotName = formatLot(item);
    if (lotName && lotName !== "—") existing.lots.add(lotName);
    existing.items.push(item);
    map.set(issueKey, existing);
  });

  return Array.from(map.values());
}

function InputBatchesPage() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const { processes } = useProcesses();
  const [savedProcessTab, setProcessTab] = useState<string>(() =>
    typeof window === "undefined"
      ? ""
      : (window.localStorage.getItem("input-batches:selected-process") ?? ""),
  );
  const [subTab, setSubTab] = useState("issued-manager");
  const [selectedBatchInfo, setSelectedBatchInfo] = useState<any>(null);
  const [editingBatch, setEditingBatch] = useState<any>(null);
  const [editDialogOpen, setEditDialogOpen] = useState(false);
  const [editIssueName, setEditIssueName] = useState("");
  const [editIssuedQty, setEditIssuedQty] = useState("");
  const [editLotNumber, setEditLotNumber] = useState("");
  const [deleteTarget, setDeleteTarget] = useState<any>(null);
  const [deleteDialogOpen, setDeleteDialogOpen] = useState(false);
  const navigate = useNavigate();

  const { data: managerIssued } = useQuery({
    queryKey: ["input-batches-issued-manager"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("paddy_issued_for_production")
        .select(
          "*, paddy_batches(id, batch_number, owner_name, owner_type, paddy_intakes(lot_number)), production_runs!paddy_issued_for_production_id(id, created_at)",
        )
        .or("is_deleted.eq.false,is_deleted.is.null")
        .not("issue_name", "ilike", "MILL BATCH %")
        .order("issued_at", { ascending: false });
      failIfNotLoaded(error, "input-batches");
      return data ?? [];
    },
  });

  const { data: deletedManagerIssued } = useQuery({
    queryKey: ["input-batches-issued-manager-deleted"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("paddy_issued_for_production_delete_actions")
        .select(
          "*, paddy_issued_for_production(*, paddy_batches(id, batch_number, owner_name, owner_type, paddy_intakes(lot_number)), production_runs!paddy_issued_for_production_id(id, created_at))",
        )
        .in("action", ["delete_without_restore", "delete_and_restore_paddy"])
        .order("deleted_at", { ascending: false });
      failIfNotLoaded(error, "input-batches");
      const rows = data ?? [];
      const latestByIssue = new Map<string, any>();
      rows.forEach((row: any) => {
        const issue = row.paddy_issued_for_production;
        if (!issue?.id) return;
        if (latestByIssue.has(issue.id)) return;
        latestByIssue.set(issue.id, {
          ...issue,
          deletedByEmail:
            row.deleted_by_email || row.deleted_by?.email || issue.deleted_by_email || null,
          deletedAt: row.deleted_at || issue.deleted_at || null,
          deletedAction: row.action,
        });
      });
      return Array.from(latestByIssue.values());
    },
  });

  const { data: productionRuns } = useQuery({
    queryKey: ["input-batches-issued-production"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("production_runs")
        .select(
          "*, paddy_issued_for_production!paddy_issued_for_production_id(id, issue_name, issued_at, issued_qty, process), paddy_batches(batch_number, owner_name, paddy_intakes(lot_number))",
        )
        .order("created_at", { ascending: false });
      failIfNotLoaded(error, "input-batches");
      return data ?? [];
    },
  });

  const managerRecords = useMemo(() => buildIssueGroups(managerIssued ?? []), [managerIssued]);
  const deletedRecords = useMemo(
    () => buildIssueGroups(deletedManagerIssued ?? []),
    [deletedManagerIssued],
  );

  const renameInputBatch = useMutation({
    mutationFn: async ({
      item,
      newName,
      newQty,
      newLot,
    }: {
      item: any;
      newName: string;
      newQty: number;
      newLot: string;
    }) => {
      const items = item.items as any[];
      const ids = items.map((record) => record.id);
      const oldTotalQty = items.reduce((sum, record) => sum + Number(record.issued_qty || 0), 0);
      const updatedQuantities = [] as number[];

      if (items.length === 0) throw new Error(t("No input batch records found"));
      if (!Number.isFinite(newQty) || newQty <= 0)
        throw new Error(t("Issued quantity must be a positive number"));
      if (items.some((record) => Number(record.used_qty || 0) > 0)) {
        throw new Error(
          t("Cannot edit an input batch once some paddy has been used in production."),
        );
      }

      if (items.length === 1) {
        updatedQuantities.push(newQty);
      } else {
        let remainder = newQty;
        items.forEach((record, index) => {
          if (index === items.length - 1) {
            updatedQuantities.push(Math.round(remainder * 1000) / 1000);
            return;
          }
          const oldQty = Number(record.issued_qty || 0);
          const nextQty =
            oldTotalQty > 0
              ? Math.round(((newQty * oldQty) / oldTotalQty) * 1000) / 1000
              : Math.round((newQty / items.length) * 1000) / 1000;
          updatedQuantities.push(nextQty);
          remainder -= nextQty;
        });
      }

      const batchUpdates = new Map<string, number>();
      const now = new Date().toISOString();

      for (let index = 0; index < items.length; index++) {
        const record = items[index];
        if (!record?.id) throw new Error(t("Invalid issued batch record"));

        const oldQty = Number(record.issued_qty || 0);
        const newIssuedQty = updatedQuantities[index];
        const delta = oldQty - newIssuedQty;
        if (delta !== 0) {
          batchUpdates.set(record.batch_id, (batchUpdates.get(record.batch_id) || 0) + delta);
        }

        const { error: updateIssueError } = await supabase
          .from("paddy_issued_for_production")
          .update({
            issued_qty: newIssuedQty,
            issue_name: newName.trim(),
            issued_at: now,
          })
          .eq("id", record.id);
        if (updateIssueError) throw updateIssueError;
      }

      for (const [batchId, delta] of batchUpdates.entries()) {
        const batchResult = await supabase
          .from("paddy_batches")
          .select("id, remaining_qtl, status")
          .eq("id", batchId)
          .maybeSingle();
        if (batchResult.error) throw batchResult.error;
        const batch = batchResult.data;
        if (!batch) throw new Error(t("Source batch not found"));

        const currentRemaining = Number(batch.remaining_qtl || 0);
        const newRemaining = currentRemaining + delta;
        if (newRemaining < 0)
          throw new Error(t("Issued quantity cannot exceed available batch quantity"));

        const updatePayload: any = { remaining_qtl: newRemaining };
        if (batch.status === "in_production" && newRemaining > 0) {
          updatePayload.status = "available";
        }
        const { error: updateBatchError } = await supabase
          .from("paddy_batches")
          .update(updatePayload)
          .eq("id", batchId);
        if (updateBatchError) throw updateBatchError;
      }

      const intakeIds = new Set<string>();
      items.forEach((record) => {
        const intakes = Array.isArray(record.paddy_batches?.paddy_intakes)
          ? record.paddy_batches.paddy_intakes
          : record.paddy_batches?.paddy_intakes
            ? [record.paddy_batches.paddy_intakes]
            : [];
        intakes.forEach((intake: any) => {
          if (intake?.id) intakeIds.add(intake.id);
        });
      });

      if (intakeIds.size > 0) {
        const { error: updateLotError } = await supabase
          .from("paddy_intakes")
          .update({ lot_number: newLot.trim() || null })
          .in("id", Array.from(intakeIds));
        if (updateLotError) throw updateLotError;
      }
    },
    onSuccess: () => {
      toast.success(t("Input batch updated"));
      qc.invalidateQueries({ queryKey: ["input-batches-issued-manager"] });
      qc.invalidateQueries({ queryKey: ["batches"] });
      qc.invalidateQueries({ queryKey: ["batches-for-production"] });
      setEditingBatch(null);
      setEditIssueName("");
      setEditIssuedQty("");
      setEditLotNumber("");
    },
    onError: (e: any) => toast.error(e.message),
  });

  const deleteInputBatch = useMutation({
    mutationFn: async ({ item, restore }: { item: any; restore: boolean }) => {
      if (item.items.some((record: any) => Number(record.used_qty || 0) > 0)) {
        throw new Error(
          t("Cannot delete an input batch once some paddy has been used in production."),
        );
      }

      const { data: authUser, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      const currentUserId = authUser?.data?.user?.id ?? null;
      const currentEmail =
        authUser?.data?.user?.email ??
        authUser?.data?.user?.user_metadata?.email ??
        authUser?.data?.user?.id ??
        null;

      if (restore) {
        for (const record of item.items) {
          const batchResult = await supabase
            .from("paddy_batches")
            .select("id, remaining_qtl, status")
            .eq("id", record.batch_id)
            .maybeSingle();
          if (batchResult.error) throw batchResult.error;
          const batch = batchResult.data;
          if (!batch) throw new Error(t("Source batch not found"));

          const newRemaining = Number(batch.remaining_qtl || 0) + Number(record.issued_qty || 0);
          const updatePayload: any = { remaining_qtl: newRemaining };
          if (batch.status === "in_production" && newRemaining > 0) {
            updatePayload.status = "available";
          }

          const { error: updateBatchError } = await supabase
            .from("paddy_batches")
            .update(updatePayload)
            .eq("id", batch.id);
          if (updateBatchError) throw updateBatchError;
        }
      }

      const ids = item.items.map((record: any) => record.id).filter((id: any) => !!id);
      if (ids.length === 0) {
        throw new Error(t("No valid issued batch records found to delete."));
      }
      if (ids.length !== item.items.length) {
        throw new Error(t("Some issued batch records are invalid and cannot be deleted."));
      }

      const deletePayload = {
        is_deleted: !restore,
        deleted_at: restore ? null : new Date().toISOString(),
        deleted_by: restore ? null : currentUserId,
        deleted_by_email: restore ? null : currentEmail,
      };

      const deleteResult = await supabase
        .from("paddy_issued_for_production")
        .update(deletePayload)
        .in("id", ids);
      if (deleteResult.error) throw deleteResult.error;

      const actionResult = await supabase.from("paddy_issued_for_production_delete_actions").insert(
        ids.map((issueId: string) => ({
          paddy_issued_for_production_id: issueId,
          action: restore ? "delete_and_restore_paddy" : "delete_without_restore",
          deleted_by: currentUserId,
          deleted_by_email: currentEmail,
          deleted_at: new Date().toISOString(),
        })),
      );
      if (actionResult.error) throw actionResult.error;
    },
    onSuccess: (_data, variables) => {
      const ids = (variables.item.items as any[]).map((record) => record.id).filter((id) => !!id);

      const removeDeletedIds = (oldData: any) => {
        if (!Array.isArray(oldData)) return oldData;
        return oldData.filter((record) => !ids.includes(record.id));
      };

      qc.setQueryData(["input-batches-issued-manager"], removeDeletedIds);

      toast.success(variables.restore ? "Input batch restored" : "Input batch deleted");
      qc.invalidateQueries(["input-batches-issued-manager"]);
      qc.invalidateQueries(["input-batches-issued-manager-deleted"]);
      qc.invalidateQueries(["input-batches-issued-production"]);
      qc.invalidateQueries(["paddy-issued"]);
      qc.invalidateQueries(["batches"]);
      qc.invalidateQueries();
      setDeleteTarget(null);
    },
    onError: (e: any) => toast.error(e.message),
  });

  const productionGroups = useMemo(() => {
    const map = new Map<string, any>();
    (productionRuns ?? []).forEach((run: any) => {
      const issued = run.paddy_issued_for_production as any;
      if (!issued?.id) return;
      const process = normalizeProcess(issued.process);
      const key = issued.id;
      const existing = map.get(key) ?? {
        process,
        issuedId: key,
        issueName: (issued.issue_name || "Input Batch").trim(),
        issuedAt: issued.issued_at,
        issuedQty: issued.issued_qty ?? 0,
        batchNumber: run.paddy_batches?.batch_number || "—",
        ownerName: run.paddy_batches?.owner_name || "—",
        lots: new Set<string>(),
        totalPaddyUsed: 0,
        productionIssuedAt: null as string | null,
        runCount: 0,
      };

      const lot = formatLot(run);
      if (lot && lot !== "—") existing.lots.add(lot);
      existing.totalPaddyUsed += Number(run.paddy_used_qtl || 0);
      existing.runCount += 1;
      if (
        !existing.productionIssuedAt ||
        new Date(run.created_at) < new Date(existing.productionIssuedAt)
      ) {
        existing.productionIssuedAt = run.created_at;
      }
      map.set(key, existing);
    });
    return Array.from(map.values());
  }, [productionRuns]);

  // Processes in use, plus any switched-off or unlisted process that still has batches.
  const processTabs = processOptions(processes);
  for (const record of [...managerRecords, ...productionGroups, ...deletedRecords]) {
    if (record.process && !processTabs.some((tab) => tab.value === record.process)) {
      processTabs.push({ value: record.process, label: processLabel(record.process) });
    }
  }
  const processTab = processTabs.some((tab) => tab.value === savedProcessTab)
    ? savedProcessTab
    : (processTabs[0]?.value ?? "");

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Input Batches")}
        description={t(
          "Review batches issued to the production manager and batches issued onward to production.",
        )}
      />

      <div className="sm:hidden">
        <div className="mb-4 rounded-2xl border border-border bg-muted/30 p-3">
          <div className="mb-2 text-[11px] font-semibold uppercase tracking-[0.22em] text-muted-foreground">
            {t("Process")}
          </div>
          <Select
            value={processTab}
            onValueChange={(value) => {
              setProcessTab(value);
              if (typeof window !== "undefined") {
                window.localStorage.setItem("input-batches:selected-process", value);
              }
            }}
          >
            <SelectTrigger className="w-full">
              <SelectValue placeholder={t("Process")} />
            </SelectTrigger>
            <SelectContent>
              {processTabs.map((process) => (
                <SelectItem key={process.value} value={process.value}>
                  {process.label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>

        <Tabs value={subTab} onValueChange={setSubTab} className="w-full">
          <TabsList className="flex h-auto min-h-[auto] w-full flex-col items-stretch gap-2 overflow-visible rounded-lg bg-muted p-2">
            <TabsTrigger value="issued-manager" className="h-11 w-full justify-center">
              {t("Issued to Production Manager")}
            </TabsTrigger>
            <TabsTrigger value="issued-production" className="h-11 w-full justify-center">
              {t("Issued to Production")}
            </TabsTrigger>
            <TabsTrigger value="deleted-manager" className="h-11 w-full justify-center">
              {t("Deleted")}
            </TabsTrigger>
          </TabsList>

          <TabsContent value="issued-manager" className="mt-4 w-full space-y-4">
            <div className="space-y-3">
              {managerRecords.filter((item: any) => item.process === processTab).length === 0 && (
                <Card className="rounded-xl border border-border bg-white p-4 shadow-sm">
                  <div className="text-center text-muted-foreground py-6 text-sm">
                    {t("No input batches have been issued to the production manager yet.")}
                  </div>
                </Card>
              )}
              {managerRecords
                .filter((item: any) => item.process === processTab)
                .map((item: any) => (
                  <Card
                    key={`${item.process}-${item.issueName}`}
                    className="rounded-xl border border-border bg-white p-4 shadow-sm"
                  >
                    <div className="mb-3 flex items-start justify-between gap-3">
                      <div>
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Input Batch")}
                        </div>
                        <div className="mt-1 text-base font-semibold text-foreground">
                          {item.issueName}
                        </div>
                      </div>
                      <Button
                        type="button"
                        variant="ghost"
                        size="icon"
                        className="h-8 w-8 p-0 shrink-0"
                        onClick={(event) => {
                          event.stopPropagation();
                          setSelectedBatchInfo(item);
                        }}
                        aria-label={t("{issueName}", { issueName: item.issueName })}
                      >
                        <Info className="h-4 w-4" />
                      </Button>
                    </div>

                    <div className="grid grid-cols-1 gap-2">
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Lot")}
                        </div>
                        <div className="mt-1 text-sm font-medium text-foreground">
                          {item.lots.size > 0 ? Array.from(item.lots).join(", ") : "—"}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Issued")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {ton(item.issuedQty)}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Used")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {ton(item.usedQty)}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Remaining")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {ton(item.remainingQty)}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Issued at")}
                        </div>
                        <div className="mt-1 text-xs text-foreground">
                          {item.issuedAt ? fmtDateTime(item.issuedAt) : "—"}
                        </div>
                      </div>
                    </div>

                    <div className="mt-4 flex justify-end gap-2">
                      <Button
                        size="sm"
                        variant="ghost"
                        onClick={(event) => {
                          event.stopPropagation();
                          setEditingBatch(item);
                          setEditIssueName(item.issueName);
                          setEditIssuedQty(String(item.issuedQty || 0));
                          setEditLotNumber(
                            item.lots.size > 0 ? Array.from(item.lots).join(", ") : "",
                          );
                          setEditDialogOpen(true);
                        }}
                      >
                        {t("Edit")}
                      </Button>
                      <Button
                        size="sm"
                        variant="destructive"
                        onClick={(event) => {
                          event.stopPropagation();
                          setDeleteTarget(item);
                          setDeleteDialogOpen(true);
                        }}
                      >
                        {t("Delete")}
                      </Button>
                    </div>
                  </Card>
                ))}
            </div>
          </TabsContent>

          <TabsContent value="issued-production" className="mt-4 w-full space-y-4">
            <div className="space-y-3">
              {productionGroups.filter((group: any) => group.process === processTab).length ===
                0 && (
                <Card className="rounded-xl border border-border bg-white p-4 shadow-sm">
                  <div className="text-center text-muted-foreground py-6 text-sm">
                    {t("No input batches have been issued to production yet.")}
                  </div>
                </Card>
              )}
              {productionGroups
                .filter((group: any) => group.process === processTab)
                .map((group: any) => (
                  <Card
                    key={`${group.process}-${group.issuedId}`}
                    className="rounded-xl border border-border bg-white p-4 shadow-sm"
                  >
                    <div className="mb-3">
                      <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                        {t("Input Batch")}
                      </div>
                      <div className="mt-1 text-base font-semibold text-foreground">
                        {group.issueName}
                      </div>
                    </div>
                    <div className="grid grid-cols-1 gap-2">
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Lot")}
                        </div>
                        <div className="mt-1 text-sm font-mono text-foreground">
                          {group.lots.size > 0 ? Array.from(group.lots).join(", ") : "—"}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Owner")}
                        </div>
                        <div className="mt-1 text-sm font-medium text-foreground">
                          {group.ownerName}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Paddy used")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {ton(group.totalPaddyUsed)}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Runs")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {group.runCount}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Issued to production")}
                        </div>
                        <div className="mt-1 text-xs text-foreground">
                          {group.productionIssuedAt ? fmtDateTime(group.productionIssuedAt) : "—"}
                        </div>
                      </div>
                    </div>
                  </Card>
                ))}
            </div>
          </TabsContent>

          <TabsContent value="deleted-manager" className="mt-4 w-full space-y-4">
            <div className="space-y-3">
              {deletedRecords.filter((item: any) => item.process === processTab).length === 0 && (
                <Card className="rounded-xl border border-border bg-white p-4 shadow-sm">
                  <div className="text-center text-muted-foreground py-6 text-sm">
                    {t("No deleted input batches yet.")}
                  </div>
                </Card>
              )}
              {deletedRecords
                .filter((item: any) => item.process === processTab)
                .map((item: any) => (
                  <Card
                    key={`${item.process}-${item.issueName}-deleted`}
                    className="rounded-xl border border-border bg-white p-4 shadow-sm"
                  >
                    <div className="mb-3">
                      <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                        {t("Input Batch")}
                      </div>
                      <div className="mt-1 text-base font-semibold text-foreground">
                        {item.issueName}
                      </div>
                    </div>
                    <div className="grid grid-cols-1 gap-2">
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Lot")}
                        </div>
                        <div className="mt-1 text-sm font-mono text-foreground">
                          {item.lots.size > 0 ? Array.from(item.lots).join(", ") : "—"}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Issued")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {ton(item.issuedQty)}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Used")}
                        </div>
                        <div className="mt-1 text-sm font-mono font-semibold text-foreground">
                          {ton(item.usedQty)}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Deleted by")}
                        </div>
                        <div className="mt-1 text-sm text-foreground">
                          {item.deletedByEmail || "Unknown user"}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Action")}
                        </div>
                        <div className="mt-1 text-sm text-foreground">
                          {item.deletedAction === "delete_and_restore_paddy"
                            ? "Delete + restore paddy"
                            : "Delete without restore"}
                        </div>
                      </div>
                      <div className="rounded-lg border border-border bg-muted/30 px-3 py-2">
                        <div className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">
                          {t("Deleted at")}
                        </div>
                        <div className="mt-1 text-xs text-foreground">
                          {item.deletedAt ? fmtDateTime(item.deletedAt) : "—"}
                        </div>
                      </div>
                    </div>
                  </Card>
                ))}
            </div>
          </TabsContent>
        </Tabs>

        {selectedBatchInfo && (
          <div className="mt-4 static">
            <Card className="p-4">
              <div className="mb-3 flex items-center justify-between gap-4">
                <div>
                  <div className="text-sm font-semibold">{t("Input batch info")}</div>
                  <div className="text-sm font-semibold text-foreground">
                    {selectedBatchInfo.issueName}
                  </div>
                </div>
                <Button variant="outline" size="sm" onClick={() => setSelectedBatchInfo(null)}>
                  {t("Close")}
                </Button>
              </div>
              <div className="space-y-3">
                <div className="rounded-lg border border-border bg-muted/30 p-4">
                  <div className="text-xs text-muted-foreground">
                    {t("Lots:")}{" "}
                    {selectedBatchInfo.lots.size > 0
                      ? Array.from(selectedBatchInfo.lots).join(", ")
                      : "—"}
                  </div>
                  <div className="text-xs text-muted-foreground">
                    {t("Issued:")} {ton(selectedBatchInfo.issuedQty)}
                  </div>
                  <div className="text-xs text-muted-foreground">
                    {t("Used:")} {ton(selectedBatchInfo.usedQty)}
                  </div>
                  <div className="text-xs text-muted-foreground">
                    {t("Remaining:")} {ton(selectedBatchInfo.remainingQty)}
                  </div>
                  <div className="text-xs text-muted-foreground">
                    {t("Issued at:")}{" "}
                    {selectedBatchInfo.issuedAt ? fmtDateTime(selectedBatchInfo.issuedAt) : "—"}
                  </div>
                </div>
                <div className="space-y-2">
                  {selectedBatchInfo.items.map((item: any) => (
                    <Button
                      key={item.id}
                      type="button"
                      variant="outline"
                      className="w-full justify-between"
                      onClick={() => {
                        setSelectedBatchInfo(null);
                        if (item.paddy_batches?.id) {
                          navigate({
                            to: "/batches/$batchId",
                            params: { batchId: String(item.paddy_batches.id) },
                          });
                        }
                      }}
                    >
                      <span>{item.paddy_batches?.batch_number || "Paddy batch"}</span>
                      <span className="font-mono">{ton(item.issued_qty)}</span>
                    </Button>
                  ))}
                </div>
              </div>
            </Card>
          </div>
        )}
      </div>

      <div className="hidden sm:block">
        <Tabs value={processTab} onValueChange={setProcessTab} className="w-full">
          <TabsList className="flex h-auto w-full flex-wrap">
            {processTabs.map((process) => (
              <TabsTrigger key={process.value} value={process.value} className="flex-1">
                {process.label}
              </TabsTrigger>
            ))}
          </TabsList>

          {processTabs.map((process) => {
            const filteredManagerRecords = managerRecords.filter(
              (item: any) => item.process === process.value,
            );
            const filteredProductionGroups = productionGroups.filter(
              (group: any) => group.process === process.value,
            );
            const filteredDeletedRecords = deletedRecords.filter(
              (item: any) => item.process === process.value,
            );
            return (
              <TabsContent key={process.value} value={process.value} className="space-y-4">
                <Tabs value={subTab} onValueChange={setSubTab} className="w-full">
                  <TabsList className="grid w-full grid-cols-3">
                    <TabsTrigger value="issued-manager">
                      {t("Issued to Production Manager")}
                    </TabsTrigger>
                    <TabsTrigger value="issued-production">{t("Issued to Production")}</TabsTrigger>
                    <TabsTrigger value="deleted-manager">{t("Deleted")}</TabsTrigger>
                  </TabsList>

                  <TabsContent value="issued-manager" className="space-y-4">
                    <Card className="overflow-x-auto">
                      <Table>
                        <TableHeader>
                          <TableRow>
                            <TableHead>{t("Input Batch")}</TableHead>
                            <TableHead>{t("Lot")}</TableHead>
                            <TableHead className="text-right">{t("Issued")}</TableHead>
                            <TableHead className="text-right">{t("Used")}</TableHead>
                            <TableHead className="text-right">{t("Remaining")}</TableHead>
                            <TableHead>{t("Issued at")}</TableHead>
                            <TableHead />
                          </TableRow>
                        </TableHeader>
                        <TableBody>
                          {filteredManagerRecords.map((item: any) => (
                            <TableRow
                              key={`${item.process}-${item.issueName}`}
                              className="hover:bg-muted/40"
                            >
                              <TableCell className="font-medium flex items-center gap-2">
                                {item.issueName}
                                <Button
                                  type="button"
                                  variant="ghost"
                                  size="icon"
                                  className="h-8 w-8 p-0"
                                  onClick={(event) => {
                                    event.stopPropagation();
                                    setSelectedBatchInfo(item);
                                  }}
                                  aria-label={t("{issueName}", { issueName: item.issueName })}
                                >
                                  <Info className="h-4 w-4" />
                                </Button>
                              </TableCell>
                              <TableCell className="font-mono">
                                {item.lots.size > 0 ? Array.from(item.lots).join(", ") : "—"}
                              </TableCell>
                              <TableCell className="text-right font-mono">
                                {ton(item.issuedQty)}
                              </TableCell>
                              <TableCell className="text-right font-mono">
                                {ton(item.usedQty)}
                              </TableCell>
                              <TableCell className="text-right font-mono">
                                {ton(item.remainingQty)}
                              </TableCell>
                              <TableCell className="text-xs text-muted-foreground">
                                {item.issuedAt ? fmtDateTime(item.issuedAt) : "—"}
                              </TableCell>
                              <TableCell className="text-right">
                                <div className="flex justify-end gap-2">
                                  <Button
                                    size="sm"
                                    variant="ghost"
                                    onClick={(event) => {
                                      event.stopPropagation();
                                      setEditingBatch(item);
                                      setEditIssueName(item.issueName);
                                      setEditIssuedQty(String(item.issuedQty || 0));
                                      setEditLotNumber(
                                        item.lots.size > 0 ? Array.from(item.lots).join(", ") : "",
                                      );
                                      setEditDialogOpen(true);
                                    }}
                                  >
                                    {t("Edit")}
                                  </Button>
                                  <Button
                                    size="sm"
                                    variant="destructive"
                                    onClick={(event) => {
                                      event.stopPropagation();
                                      setDeleteTarget(item);
                                      setDeleteDialogOpen(true);
                                    }}
                                  >
                                    {t("Delete")}
                                  </Button>
                                </div>
                              </TableCell>
                            </TableRow>
                          ))}
                          {filteredManagerRecords.length === 0 && (
                            <TableRow>
                              <TableCell
                                colSpan={7}
                                className="text-center text-muted-foreground py-6 text-sm"
                              >
                                {t(
                                  "No input batches have been issued to the production manager yet.",
                                )}
                              </TableCell>
                            </TableRow>
                          )}
                        </TableBody>
                      </Table>
                    </Card>
                  </TabsContent>

                  <TabsContent value="issued-production" className="space-y-4">
                    <Card className="overflow-x-auto">
                      <Table>
                        <TableHeader>
                          <TableRow>
                            <TableHead>{t("Input Batch")}</TableHead>
                            <TableHead>{t("Lot")}</TableHead>
                            <TableHead>{t("Owner")}</TableHead>
                            <TableHead className="text-right">{t("Paddy used")}</TableHead>
                            <TableHead className="text-right">{t("Runs")}</TableHead>
                            <TableHead>{t("Issued to production")}</TableHead>
                          </TableRow>
                        </TableHeader>
                        <TableBody>
                          {filteredProductionGroups.map((group: any) => (
                            <TableRow
                              key={`${group.process}-${group.issuedId}`}
                              className="hover:bg-muted/40"
                            >
                              <TableCell>{group.issueName}</TableCell>
                              <TableCell className="font-mono">
                                {group.lots.size > 0 ? Array.from(group.lots).join(", ") : "—"}
                              </TableCell>
                              <TableCell>{group.ownerName}</TableCell>
                              <TableCell className="text-right font-mono">
                                {ton(group.totalPaddyUsed)}
                              </TableCell>
                              <TableCell className="text-right font-mono">
                                {group.runCount}
                              </TableCell>
                              <TableCell className="text-xs text-muted-foreground">
                                {group.productionIssuedAt
                                  ? fmtDateTime(group.productionIssuedAt)
                                  : "—"}
                              </TableCell>
                            </TableRow>
                          ))}
                          {filteredProductionGroups.length === 0 && (
                            <TableRow>
                              <TableCell
                                colSpan={6}
                                className="text-center text-muted-foreground py-6 text-sm"
                              >
                                {t("No input batches have been issued to production yet.")}
                              </TableCell>
                            </TableRow>
                          )}
                        </TableBody>
                      </Table>
                    </Card>
                  </TabsContent>

                  <TabsContent value="deleted-manager" className="space-y-4">
                    <Card className="overflow-x-auto">
                      <Table>
                        <TableHeader>
                          <TableRow>
                            <TableHead>{t("Input Batch")}</TableHead>
                            <TableHead>{t("Lot")}</TableHead>
                            <TableHead className="text-right">{t("Issued")}</TableHead>
                            <TableHead className="text-right">{t("Used")}</TableHead>
                            <TableHead>{t("Deleted by")}</TableHead>
                            <TableHead>{t("Action")}</TableHead>
                            <TableHead>{t("Deleted at")}</TableHead>
                          </TableRow>
                        </TableHeader>
                        <TableBody>
                          {filteredDeletedRecords.map((item: any) => (
                            <TableRow
                              key={`${item.process}-${item.issueName}-deleted`}
                              className="hover:bg-muted/40"
                            >
                              <TableCell className="font-medium">{item.issueName}</TableCell>
                              <TableCell className="font-mono">
                                {item.lots.size > 0 ? Array.from(item.lots).join(", ") : "—"}
                              </TableCell>
                              <TableCell className="text-right font-mono">
                                {ton(item.issuedQty)}
                              </TableCell>
                              <TableCell className="text-right font-mono">
                                {ton(item.usedQty)}
                              </TableCell>
                              <TableCell className="text-sm text-muted-foreground">
                                {item.deletedByEmail || "Unknown user"}
                              </TableCell>
                              <TableCell className="text-sm text-muted-foreground">
                                {item.deletedAction === "delete_and_restore_paddy"
                                  ? "Delete + restore paddy"
                                  : "Delete without restore"}
                              </TableCell>
                              <TableCell className="text-xs text-muted-foreground">
                                {item.deletedAt ? fmtDateTime(item.deletedAt) : "—"}
                              </TableCell>
                            </TableRow>
                          ))}
                          {filteredDeletedRecords.length === 0 && (
                            <TableRow>
                              <TableCell
                                colSpan={6}
                                className="text-center text-muted-foreground py-6 text-sm"
                              >
                                {t("No deleted input batches yet.")}
                              </TableCell>
                            </TableRow>
                          )}
                        </TableBody>
                      </Table>
                    </Card>
                  </TabsContent>
                </Tabs>
              </TabsContent>
            );
          })}
        </Tabs>
      </div>

      <Dialog
        open={editDialogOpen}
        onOpenChange={(open) => {
          if (!open) setEditingBatch(null);
          setEditDialogOpen(open);
        }}
      >
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>{t("Edit input batch")}</DialogTitle>
          </DialogHeader>
          <div className="space-y-4">
            <div>
              <Label htmlFor="edit-issue-name">{t("Input batch name")}</Label>
              <Input
                id="edit-issue-name"
                value={editIssueName}
                onChange={(event) => setEditIssueName(event.target.value)}
                className="mt-2"
              />
            </div>
            <div>
              <Label htmlFor="edit-issued-qty">{t("Issued quantity")}</Label>
              <Input
                id="edit-issued-qty"
                type="number"
                step="0.001"
                value={editIssuedQty}
                onChange={(event) => setEditIssuedQty(event.target.value)}
                className="mt-2"
              />
            </div>
            <div>
              <Label htmlFor="edit-lot-number">{t("Lot number")}</Label>
              <Input
                id="edit-lot-number"
                value={editLotNumber}
                onChange={(event) => setEditLotNumber(event.target.value)}
                className="mt-2"
              />
            </div>
          </div>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => {
                setEditingBatch(null);
                setEditDialogOpen(false);
              }}
            >
              {t("Cancel")}
            </Button>
            <Button
              onClick={() => {
                if (!editingBatch) return;
                const newQty = parseFloat(editIssuedQty);
                if (!Number.isFinite(newQty) || newQty <= 0) {
                  toast.error(t("Enter a valid issued quantity"));
                  return;
                }
                renameInputBatch.mutate({
                  item: editingBatch,
                  newName: editIssueName,
                  newQty,
                  newLot: editLotNumber,
                });
              }}
            >
              {t("Save")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog
        open={deleteDialogOpen}
        onOpenChange={(open) => {
          if (!open) setDeleteTarget(null);
          setDeleteDialogOpen(open);
        }}
      >
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>{t("Delete input batch")}</DialogTitle>
          </DialogHeader>
          {deleteTarget ? (
            <div className="space-y-4">
              <p className="text-sm text-muted-foreground">
                {t("This will delete the input batch record for")}{" "}
                <strong>{deleteTarget.issueName}</strong>.
              </p>
              <div className="rounded-lg border border-border bg-muted/30 p-4">
                <div className="text-sm font-semibold">
                  {t("Issued:")} {ton(deleteTarget.issuedQty)}
                </div>
                <div className="text-sm">
                  {t("Remaining:")} {ton(deleteTarget.remainingQty)}
                </div>
                <div className="text-sm">
                  {t("Used:")} {ton(deleteTarget.usedQty)}
                </div>
                <div className="text-sm text-muted-foreground mt-3">
                  {t(
                    "Choose whether to keep the issued quantity removed from inventory, or restore it back to the source batch.",
                  )}
                </div>
              </div>
              <div className="grid gap-2">
                <Button
                  variant="destructive"
                  onClick={() => {
                    deleteInputBatch.mutate({ item: deleteTarget, restore: false });
                    setDeleteDialogOpen(false);
                  }}
                >
                  {t("Delete without restoring paddy")}
                </Button>
                <Button
                  variant="outline"
                  onClick={() => {
                    deleteInputBatch.mutate({ item: deleteTarget, restore: true });
                    setDeleteDialogOpen(false);
                  }}
                >
                  {t("Delete and restore issued paddy to inventory")}
                </Button>
              </div>
            </div>
          ) : (
            <div className="text-sm text-muted-foreground">{t("No input batch selected.")}</div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setDeleteDialogOpen(false)}>
              {t("Cancel")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
