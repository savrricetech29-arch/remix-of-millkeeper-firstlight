import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute, Link } from "@tanstack/react-router";
import { defaultProcessKey, processOptions } from "@/lib/processes";
import { useProcesses } from "@/lib/use-processes";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
  DialogFooter,
} from "@/components/ui/dialog";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { ton, fmtDate } from "@/lib/format";
import { ChevronRight, Zap, Plus, Trash2, Search } from "lucide-react";
import { toast } from "sonner";
import { filterBySearch, sortByKey, SortDirection, paginate } from "@/lib/table-utils";
import { TableSortHeader } from "@/components/table-sort-header";
import { PaginationControls } from "@/components/pagination-controls";
// Using simple buttons for these tabs avoids requiring Radix TabsContent
// to be present in the same Root. This prevents accidental all-content
// rendering when pages manage active state themselves.
import { Checkbox } from "@/components/ui/checkbox";
import { useRoles, useSession, useTabPermissions } from "@/lib/auth";
import { useLanguage } from "@/lib/language";
import { GodownBatchesCard } from "@/components/godown-arrival";
import { ISSUE_TO_PRODUCTION_PERMISSION } from "@/lib/tab-access";
import { getBatchStatusMeta } from "@/lib/batch-status";

export const Route = createFileRoute("/_authenticated/batches/")({ component: Page });

function Page() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const { user } = useSession();
  const { data: roles = [] } = useRoles(user);
  const isOwner = roles.includes("owner");
  const { data: allowedAccess } = useTabPermissions(user, roles);
  const canIssueToProduction = allowedAccess?.includes(ISSUE_TO_PRODUCTION_PERMISSION) ?? false;

  const [q, setQ] = useState("");
  const [sortKey, setSortKey] = useState<string | null>(null);
  const [sortDirection, setSortDirection] = useState<SortDirection>(null);
  const [currentPage, setCurrentPage] = useState(1);
  const [mobileSortOpen, setMobileSortOpen] = useState(false);
  const [dialogOpen, setDialogOpen] = useState(false);
  const sortOptions = [
    { value: "batch_number", label: "Batch" },
    { value: "owner_name", label: "Owner" },
    { value: "lot", label: "Lot" },
    { value: "variety", label: "Variety" },
    { value: "net_quantity_qtl", label: "Total" },
    { value: "deduction_qtl", label: "Deduction" },
    { value: "production_request_quantity", label: "Qty Paid" },
    { value: "moisture_pct", label: "Moisture" },
    { value: "location", label: "Location" },
    { value: "status", label: "Status" },
  ];
  const { processes } = useProcesses();
  const processChoices = processOptions(processes);
  const [chosenProcess, setProcessType] = useState<string>("");
  // Nothing picked yet, or the picked process was switched off: use the first one.
  const processType = processChoices.some((option) => option.value === chosenProcess)
    ? chosenProcess
    : defaultProcessKey(processes);
  const [activeLot, setActiveLot] = useState("all");
  const [selectedLot, setSelectedLot] = useState("");
  const [issueQty, setIssueQty] = useState("");

  const { data } = useQuery({
    queryKey: ["batches"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("paddy_batches")
          .select(
            "*, paddy_intakes(deduction_qtl, lot_number, unload_started_at, unload_completed_at, cancelled_at)",
          )
          .order("created_at", { ascending: false }),
        "batches",
      ),
  });

  // Only reads the next name; the number is taken when the issue is saved.
  const { data: nextIssueName } = useQuery({
    queryKey: ["next-input-batch-name"],
    enabled: dialogOpen,
    staleTime: 0,
    queryFn: async () => {
      const { data: name, error } = await supabase.rpc("peek_next_input_batch_name");
      if (error) throw error;
      return typeof name === "string" && name.trim() ? name.trim() : null;
    },
  });

  const getBatchLot = (b: any) => {
    const matchingIntake = Array.isArray(b.paddy_intakes)
      ? (b.paddy_intakes.find((i: any) => (i?.lot_number || "").trim()) ?? null)
      : null;
    return (matchingIntake?.lot_number || "").trim();
  };

  const getBatchDeduction = (b: any) => {
    const intake = Array.isArray(b.paddy_intakes) ? (b.paddy_intakes[0] ?? null) : null;
    return Number(intake?.deduction_qtl ?? 0);
  };

  // Before unloading only the % planned at intake is known; once the truck is
  // weighed, show what was actually deducted and its share of the net weight.
  const batchDeductionLabel = (b: any) => {
    const deduction = getBatchDeduction(b);
    const net = Number(b.net_quantity_qtl ?? 0);
    if (net > 0) return `${ton(deduction)} (${((deduction / net) * 100).toFixed(2)}%)`;
    return b.deduction_pct != null ? `— (${Number(b.deduction_pct).toFixed(2)}%)` : "—";
  };

  const getSelectedLotBatches = () => {
    const allBatches = data ?? [];
    if (!selectedLot) return [];
    return selectedLot === "no-lot"
      ? allBatches.filter((b: any) => !getBatchLot(b) && Number(b.remaining_qtl) > 0)
      : allBatches.filter(
          (b: any) => getBatchLot(b) === selectedLot && Number(b.remaining_qtl) > 0,
        );
  };

  const selectedLotBatches = getSelectedLotBatches();
  const selectedLotVarieties = Array.from(
    new Set(
      selectedLotBatches
        .map((b: any) => (b.variety || "").toString().trim())
        .filter((v: string) => v !== ""),
    ),
  );
  const selectedLotRemaining = selectedLotBatches.reduce(
    (sum: number, b: any) => sum + Number(b.remaining_qtl || 0),
    0,
  );

  const issueToProd = useMutation({
    mutationFn: async () => {
      if (!selectedLot) throw new Error(t("Select a lot to issue"));
      const qtyTon = Number(issueQty);
      if (!qtyTon || qtyTon <= 0) throw new Error(t("Enter a positive issue quantity"));

      const lotBatches = getSelectedLotBatches();
      const totalRemainingTon = lotBatches.reduce(
        (sum: number, b: any) => sum + Number(b.remaining_qtl || 0),
        0,
      );
      if (totalRemainingTon === 0) throw new Error(t("No remaining quantity for the selected lot"));
      if (qtyTon > totalRemainingTon)
        throw new Error(
          t("Cannot issue more than {quantity} remaining for this lot", {
            quantity: ton(totalRemainingTon),
          }),
        );

      // One database step: every batch is reduced and every issue recorded
      // together, so a failure part-way leaves nothing behind.
      const { error } = await supabase.rpc("issue_lot_to_production_manager", {
        p_batch_ids: lotBatches.map((b: any) => b.id),
        p_quantity: qtyTon,
        p_process: processType || null,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Paddy issued to production manager"));
      qc.invalidateQueries({ queryKey: ["batches"] });
      qc.invalidateQueries({ queryKey: ["paddy-issued"] });
      qc.invalidateQueries({ queryKey: ["batches-for-production"] });
      qc.invalidateQueries({ queryKey: ["next-input-batch-name"] });
      setDialogOpen(false);
      setProcessType("");
      setSelectedLot("");
      setIssueQty("");
    },
    onError: (e: any) => toast.error(e.message),
  });

  const lotTabs = Array.from(
    new Set<string>((data ?? []).map((b: any) => String(getBatchLot(b) || "")).filter(Boolean)),
  ).sort((a, b) => a.localeCompare(b));
  const missingLotBatches = (data ?? []).filter((b: any) => !getBatchLot(b));

  const lotSummaries = lotTabs.map((lot) => {
    const lotBatches = (data ?? []).filter((b: any) => getBatchLot(b) === lot);
    const totalQty = lotBatches.reduce(
      (sum: number, b: any) => sum + Number(b.net_quantity_qtl || 0),
      0,
    );
    const usedQty = lotBatches.reduce(
      (sum: number, b: any) =>
        sum + (Number(b.net_quantity_qtl || 0) - Number(b.remaining_qtl || 0)),
      0,
    );
    const remainingQty = lotBatches.reduce(
      (sum: number, b: any) => sum + Number(b.remaining_qtl || 0),
      0,
    );
    return { lot, totalQty, usedQty, remainingQty };
  });

  const rows = (data ?? []).filter((b: any) => {
    const matchesSearch =
      !q ||
      b.batch_number.toLowerCase().includes(q.toLowerCase()) ||
      b.owner_name.toLowerCase().includes(q.toLowerCase()) ||
      (b.variety || "").toLowerCase().includes(q.toLowerCase());
    const batchLot = getBatchLot(b);
    const matchesLot =
      activeLot === "all" || (activeLot === "no-lot" ? !batchLot : batchLot === activeLot);
    return matchesSearch && matchesLot;
  });

  const rowsWithLot = rows.map((b: any) => ({ ...b, lot: getBatchLot(b) }));

  // Sort the rows
  const sortedRows = sortByKey(rowsWithLot, { key: sortKey, direction: sortDirection });

  // Paginate the results
  const pageSize = 15;
  const { items: pageItems, total, totalPages } = paginate(sortedRows, currentPage, pageSize);

  const handleSort = (newKey: string) => {
    if (sortKey === newKey) {
      // Cycle through: asc -> desc -> none
      if (sortDirection === "asc") {
        setSortDirection("desc");
      } else if (sortDirection === "desc") {
        setSortDirection(null);
        setSortKey(null);
      }
    } else {
      setSortKey(newKey);
      setSortDirection("asc");
    }
    setCurrentPage(1); // Reset to first page on sort
  };

  const aggregateSelected = Number(issueQty || 0);

  const statusTone: Record<string, string> = {
    unloading_pending: "bg-success/15 text-success",
    unloading: "bg-accent/20 text-accent-foreground",
    drying: "bg-warning/20 text-warning-foreground",
    completed: "bg-muted text-muted-foreground",
  };

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Paddy Batches")}
        description={
          canIssueToProduction
            ? "All paddy batches. Click 'Issue to Production Manager' to send to production operators."
            : "All paddy batches with current stock and status."
        }
        actions={
          <div className="flex flex-wrap items-start gap-2">
            <Input
              placeholder={t("Search batch / owner / variety")}
              value={q}
              onChange={(e) => setQ(e.target.value)}
              className="w-64"
            />
            <div className="flex flex-col items-start gap-2 sm:items-end">
              {canIssueToProduction && (
                <Dialog
                  open={dialogOpen}
                  onOpenChange={(open) => {
                    setDialogOpen(open);
                    if (open) {
                      // Reset form state and refetch data when opening
                      setSelectedLot("");
                      setIssueQty("");
                      setProcessType("");
                      qc.refetchQueries({ queryKey: ["batches"] });
                    } else {
                      setProcessType("");
                    }
                  }}
                >
                  <DialogTrigger asChild>
                    <Button className="gap-2">
                      <Zap className="h-4 w-4" />
                      {t("Issue to Production Manager")}
                    </Button>
                  </DialogTrigger>
                  <DialogContent className="max-w-2xl max-h-[90vh] overflow-y-auto">
                    <DialogHeader>
                      <DialogTitle>{t("Issue Batches to Production Manager")}</DialogTitle>
                    </DialogHeader>
                    <div className="mb-4">
                      <div className="text-sm text-muted-foreground">{t("Issue")}</div>
                      <div className="mt-1 font-medium" data-testid="next-input-batch-name">
                        {nextIssueName ? `${nextIssueName} - ${fmtDate(new Date())}` : "—"}
                      </div>
                    </div>
                    <div className="space-y-4">
                      <div className="space-y-4">
                        <div className="space-y-2">
                          <Label>{t("Lot")}</Label>
                          <Select
                            value={selectedLot}
                            onValueChange={(value) => setSelectedLot(value)}
                          >
                            <SelectTrigger>
                              <SelectValue placeholder={t("Select lot")} />
                            </SelectTrigger>
                            <SelectContent>
                              {missingLotBatches.length > 0 && (
                                <SelectItem value="no-lot">{t("No Lot")}</SelectItem>
                              )}
                              {lotTabs.map((lot) => (
                                <SelectItem key={lot} value={lot}>
                                  {lot}
                                </SelectItem>
                              ))}
                            </SelectContent>
                          </Select>
                          {selectedLot ? (
                            <div className="text-sm text-muted-foreground">
                              {selectedLotVarieties.length > 0 ? (
                                <>
                                  {t("Varieties in this lot:")} {selectedLotVarieties.join(", ")}
                                </>
                              ) : (
                                <>
                                  {t("Varieties in this lot:")}{" "}
                                  <span className="text-foreground">{t("None listed")}</span>
                                </>
                              )}
                            </div>
                          ) : null}
                        </div>

                        <div className="grid gap-4 sm:grid-cols-[2fr_1fr]">
                          <div className="space-y-2">
                            <Label>{t("Quantity to issue (ton)")}</Label>
                            <Input
                              type="number"
                              step="0.001"
                              min={0}
                              max={selectedLot ? selectedLotRemaining : undefined}
                              value={issueQty}
                              onChange={(e) => setIssueQty(e.target.value)}
                              placeholder={t("Enter quantity in ton")}
                              className="w-full"
                            />
                            {selectedLot && Number(issueQty) > selectedLotRemaining && (
                              <p className="text-sm text-destructive">
                                {t("Cannot issue more than remaining tonnage.")}
                              </p>
                            )}
                          </div>
                          <div className="rounded-lg border border-border bg-background p-3 max-w-[240px]">
                            <div className="text-xs uppercase tracking-wide text-muted-foreground">
                              {t("Remaining quantity")}
                            </div>
                            <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                              {ton(selectedLot ? selectedLotRemaining : 0)}
                            </div>
                          </div>
                        </div>
                      </div>
                    </div>
                    <DialogFooter>
                      <div className="w-full space-y-4">
                        <div className="space-y-2">
                          <Label>{t("Process")}</Label>
                          <Select
                            value={processType}
                            onValueChange={(value) => setProcessType(value)}
                          >
                            <SelectTrigger>
                              <SelectValue placeholder={t("Select process")} />
                            </SelectTrigger>
                            <SelectContent>
                              {processChoices.map((option) => (
                                <SelectItem key={option.value} value={option.value}>
                                  {option.label}
                                </SelectItem>
                              ))}
                            </SelectContent>
                          </Select>
                        </div>
                        <div className="w-full flex items-center justify-end gap-2">
                          <Button variant="outline" onClick={() => setDialogOpen(false)}>
                            {t("Cancel")}
                          </Button>
                          <Button
                            onClick={() => issueToProd.mutate()}
                            disabled={
                              issueToProd.isPending ||
                              !selectedLot ||
                              !(Number(issueQty) > 0) ||
                              Number(issueQty) > selectedLotRemaining + 0.0005
                            }
                          >
                            {issueToProd.isPending ? "Issuing..." : "Issue to Production Manager"}
                          </Button>
                        </div>
                      </div>
                    </DialogFooter>
                  </DialogContent>
                </Dialog>
              )}
              {isOwner && (
                <Button asChild variant="outline" className="gap-2">
                  <Link to="/batches/issued">
                    <Search className="h-4 w-4" />
                    {t("Issued Batches")}
                  </Link>
                </Button>
              )}
            </div>
          </div>
        }
      />
      <div className="mb-4">
        <div className="flex flex-wrap justify-center gap-2 sm:justify-start">
          {
            // local tab button renderer
          }
          <button
            type="button"
            onClick={() => {
              setActiveLot("all");
              setCurrentPage(1);
            }}
            className={
              "inline-flex min-w-[72px] items-center justify-center whitespace-nowrap rounded-md px-3 py-1 text-sm font-medium ring-offset-background cursor-pointer transition-all focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 " +
              (activeLot === "all"
                ? "bg-background text-foreground shadow"
                : "text-muted-foreground")
            }
          >
            {t("All")}
          </button>

          {missingLotBatches.length > 0 && (
            <button
              type="button"
              onClick={() => {
                setActiveLot("no-lot");
                setCurrentPage(1);
              }}
              className={
                "inline-flex min-w-[72px] items-center justify-center whitespace-nowrap rounded-md px-3 py-1 text-sm font-medium ring-offset-background cursor-pointer transition-all focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 " +
                (activeLot === "no-lot"
                  ? "bg-background text-foreground shadow"
                  : "text-muted-foreground")
              }
            >
              {t("No Lot")}
            </button>
          )}

          {lotSummaries.map(({ lot }) => (
            <button
              key={lot}
              type="button"
              onClick={() => {
                setActiveLot(lot);
                setCurrentPage(1);
              }}
              className={
                "inline-flex min-w-[72px] items-center justify-center whitespace-nowrap rounded-md px-3 py-1 text-sm font-medium ring-offset-background cursor-pointer transition-all focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 " +
                (activeLot === lot
                  ? "bg-background text-foreground shadow"
                  : "text-muted-foreground")
              }
            >
              {lot}
            </button>
          ))}
        </div>
      </div>
      {activeLot !== "all" && (
        <div className="mb-4 grid gap-3 md:grid-cols-3">
          {(() => {
            if (activeLot === "no-lot") {
              const totalQty = missingLotBatches.reduce(
                (sum: number, b: any) => sum + Number(b.net_quantity_qtl || 0),
                0,
              );
              const usedQty = missingLotBatches.reduce(
                (sum: number, b: any) =>
                  sum + (Number(b.net_quantity_qtl || 0) - Number(b.remaining_qtl || 0)),
                0,
              );
              const remainingQty = missingLotBatches.reduce(
                (sum: number, b: any) => sum + Number(b.remaining_qtl || 0),
                0,
              );
              return (
                <>
                  <div className="rounded-lg border border-border bg-background p-3">
                    <div className="text-xs uppercase tracking-wide text-muted-foreground">
                      {t("Total Quantity")}
                    </div>
                    <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                      {ton(totalQty)}
                    </div>
                  </div>
                  <div className="rounded-lg border border-border bg-background p-3">
                    <div className="text-xs uppercase tracking-wide text-muted-foreground">
                      {t("Used Quantity")}
                    </div>
                    <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                      {ton(usedQty)}
                    </div>
                  </div>
                  <div className="rounded-lg border border-border bg-background p-3">
                    <div className="text-xs uppercase tracking-wide text-muted-foreground">
                      {t("Remaining Quantity")}
                    </div>
                    <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                      {ton(remainingQty)}
                    </div>
                  </div>
                </>
              );
            }
            const summary = lotSummaries.find((item) => item.lot === activeLot);
            if (!summary) return null;
            return (
              <>
                <div className="rounded-lg border border-border bg-background p-3">
                  <div className="text-xs uppercase tracking-wide text-muted-foreground">
                    {t("Total Quantity")}
                  </div>
                  <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                    {ton(summary.totalQty)}
                  </div>
                </div>
                <div className="rounded-lg border border-border bg-background p-3">
                  <div className="text-xs uppercase tracking-wide text-muted-foreground">
                    {t("Used Quantity")}
                  </div>
                  <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                    {ton(summary.usedQty)}
                  </div>
                </div>
                <div className="rounded-lg border border-border bg-background p-3">
                  <div className="text-xs uppercase tracking-wide text-muted-foreground">
                    {t("Remaining Quantity")}
                  </div>
                  <div className="mt-1 text-lg font-semibold font-mono tabular-nums">
                    {ton(summary.remainingQty)}
                  </div>
                </div>
              </>
            );
          })()}
        </div>
      )}
      <Card>
        <div className="mb-4 sm:hidden">
          <button
            type="button"
            aria-expanded={mobileSortOpen}
            className="w-full rounded-xl border border-border bg-background px-4 py-2 text-left text-sm font-semibold text-foreground shadow-sm transition hover:bg-muted"
            onClick={() => setMobileSortOpen((current) => !current)}
          >
            <span className="flex items-center justify-between gap-3">
              <span>{t("Sort by")}</span>
              <span className="text-[11px] font-bold uppercase tracking-wide text-muted-foreground">
                {mobileSortOpen ? "Hide" : "Show"}
              </span>
            </span>
          </button>

          {mobileSortOpen && (
            <div className="mt-3 rounded-2xl border border-border bg-muted/30 p-3 shadow-sm">
              <div className="mb-2 text-xs font-semibold uppercase tracking-[0.22em] text-muted-foreground">
                {t("Sort by")}
              </div>
              <div className="grid grid-cols-2 gap-2">
                <button
                  type="button"
                  className={
                    "rounded-xl border px-3 py-2 text-left text-sm font-medium transition " +
                    (!sortKey
                      ? "border-primary bg-primary text-primary-foreground shadow-sm"
                      : "border-border bg-background text-foreground hover:bg-muted")
                  }
                  onClick={() => {
                    setSortKey(null);
                    setSortDirection(null);
                    setCurrentPage(1);
                  }}
                >
                  {t("None")}
                </button>
                {sortOptions.map((option) => {
                  const isActive = sortKey === option.value;
                  return (
                    <button
                      key={option.value}
                      type="button"
                      className={
                        "rounded-xl border px-3 py-2 text-left text-sm font-medium transition " +
                        (isActive
                          ? "border-primary bg-primary text-primary-foreground shadow-sm"
                          : "border-border bg-background text-foreground hover:bg-muted")
                      }
                      onClick={() => {
                        if (sortKey === option.value) {
                          setSortDirection((current) => (current === "asc" ? "desc" : "asc"));
                        } else {
                          setSortKey(option.value);
                          setSortDirection("asc");
                        }
                        setCurrentPage(1);
                      }}
                    >
                      <span className="flex items-center justify-between gap-2">
                        <span>{option.label}</span>
                        {isActive && (
                          <span className="text-[10px] font-bold uppercase tracking-wide">
                            {sortDirection === "desc" ? "↓" : "↑"}
                          </span>
                        )}
                      </span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}
        </div>
        <div className="space-y-3 sm:hidden">
          {pageItems.map((b: any) => {
            const payable =
              !isNaN(Number(b.net_quantity_qtl)) && !isNaN(Number(b.deduction_qtl))
                ? Math.max(0, Number(b.net_quantity_qtl) - Number(b.deduction_qtl))
                : Number(b.production_request_quantity ?? 0);
            return (
              <div
                key={b.id}
                role="button"
                tabIndex={0}
                onClick={() => window.location.assign(`/batches/${b.id}`)}
                className="cursor-pointer rounded-2xl border border-border bg-background p-3 shadow-sm transition hover:border-border-foreground hover:bg-muted/40"
              >
                <div className="flex items-center justify-between gap-3">
                  <div className="min-w-0">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Batch")}
                    </div>
                    <div className="text-base font-semibold text-foreground">
                      {b.batch_number || "—"}
                    </div>
                  </div>
                  <div className="flex flex-col items-end gap-2">
                    <Badge variant="secondary" className={getBatchStatusMeta(b).tone}>
                      {getBatchStatusMeta(b).label}
                    </Badge>
                  </div>
                </div>
                <div className="mt-3 grid grid-cols-2 gap-2">
                  <div className="col-span-2 rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Owner")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground">{b.owner_name || "—"}</div>
                  </div>

                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Lot")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground">{b.lot || "—"}</div>
                  </div>
                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Variety")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground">{b.variety || "—"}</div>
                  </div>

                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Total")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground font-mono tabular-nums">
                      {ton(b.net_quantity_qtl)}
                    </div>
                  </div>
                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Deduction")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground font-mono tabular-nums">
                      {batchDeductionLabel(b)}
                    </div>
                  </div>
                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Qty Paid")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground font-mono tabular-nums">
                      {(() => {
                        const deduction = getBatchDeduction(b);
                        const paid = Math.max(0, Number(b.net_quantity_qtl ?? 0) - deduction);
                        return paid > 0 ? ton(paid) : "—";
                      })()}
                    </div>
                  </div>

                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Moisture")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground">
                      {b.moisture_pct ? `${b.moisture_pct}%` : "—"}
                    </div>
                  </div>
                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Location")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground">{b.location || "—"}</div>
                  </div>

                  <div className="rounded-2xl border border-border bg-muted/10 p-3">
                    <div className="text-[10px] uppercase tracking-[0.24em] text-muted-foreground">
                      {t("Status")}
                    </div>
                    <div className="mt-1 font-semibold text-foreground">
                      {getBatchStatusMeta(b).label}
                    </div>
                  </div>
                </div>
              </div>
            );
          })}
          {pageItems.length === 0 && (
            <div className="rounded-2xl border border-border bg-background p-6 text-center text-muted-foreground">
              {t("No batches found.")}
            </div>
          )}
        </div>

        <div className="hidden sm:block">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>
                  <TableSortHeader
                    label={t("Batch")}
                    sortKey="batch_number"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead>
                  <TableSortHeader
                    label={t("Owner")}
                    sortKey="owner_name"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead>
                  <TableSortHeader
                    label={t("Lot")}
                    sortKey="lot"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead>
                  <TableSortHeader
                    label={t("Variety")}
                    sortKey="variety"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead className="text-right">
                  <TableSortHeader
                    label={t("Total")}
                    sortKey="net_quantity_qtl"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead className="text-right">
                  <TableSortHeader
                    label={t("Deduction")}
                    sortKey="deduction_qtl"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead className="text-right">
                  <TableSortHeader
                    label={t("Qty Paid")}
                    sortKey="production_request_quantity"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead>
                  <TableSortHeader
                    label={t("Moisture")}
                    sortKey="moisture_pct"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead>
                  <TableSortHeader
                    label={t("Location")}
                    sortKey="location"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
                <TableHead>
                  <TableSortHeader
                    label={t("Status")}
                    sortKey="status"
                    currentSort={{ key: sortKey, direction: sortDirection }}
                    onSort={handleSort}
                  />
                </TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {pageItems.map((b: any) => (
                <TableRow
                  key={b.id}
                  className="cursor-pointer hover:bg-muted/40"
                  onClick={() => window.location.assign(`/batches/${b.id}`)}
                >
                  <TableCell className="font-mono text-primary">{b.batch_number}</TableCell>
                  <TableCell>
                    {b.owner_name}
                    <div className="text-xs text-muted-foreground capitalize">{b.owner_type}</div>
                  </TableCell>
                  <TableCell className="font-mono text-sm">{b.lot || "—"}</TableCell>
                  <TableCell>{b.variety || "—"}</TableCell>
                  <TableCell className="text-right font-mono tabular-nums">
                    {ton(b.net_quantity_qtl)}
                  </TableCell>
                  <TableCell className="text-right font-mono tabular-nums">
                    {batchDeductionLabel(b)}
                  </TableCell>
                  <TableCell className="text-right font-mono tabular-nums">
                    {(() => {
                      const deduction = getBatchDeduction(b);
                      const paid = Math.max(0, Number(b.net_quantity_qtl ?? 0) - deduction);
                      return paid > 0 ? ton(paid) : "—";
                    })()}
                  </TableCell>
                  <TableCell>{b.moisture_pct ? `${b.moisture_pct}%` : "—"}</TableCell>
                  <TableCell className="text-sm">{b.location || "—"}</TableCell>
                  <TableCell>
                    <Badge variant="secondary" className={getBatchStatusMeta(b).tone}>
                      {getBatchStatusMeta(b).label}
                    </Badge>
                  </TableCell>
                </TableRow>
              ))}
              {pageItems.length === 0 && (
                <TableRow>
                  <TableCell colSpan={10} className="text-center text-muted-foreground py-8">
                    {t("No batches found.")}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </div>
        {totalPages > 1 && (
          <PaginationControls
            currentPage={currentPage}
            totalPages={totalPages}
            total={total}
            itemsPerPage={pageSize}
            onPageChange={setCurrentPage}
          />
        )}
      </Card>
      <GodownBatchesCard product="paddy" />
    </div>
  );
}
